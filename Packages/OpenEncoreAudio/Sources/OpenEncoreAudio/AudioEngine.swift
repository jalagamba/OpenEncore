import AVFoundation

public struct EngineItem {
    /// Unique per load, so repeating a track is distinguishable from replaying it.
    public let token: Int
    /// False joins it to the track before without a crossfade.
    public let blends: Bool
    public let open: () throws -> PCMSource

    public init(token: Int, blends: Bool = true, open: @escaping () throws -> PCMSource) {
        (self.token, self.blends, self.open) = (token, blends, open)
    }
}

/// A space the music can be placed in.
public enum Room: String, CaseIterable, Codable, Sendable {
    case none, studio, club, hall, cathedral
    fileprivate var preset: AVAudioUnitReverbPreset {
        switch self {
        case .none, .studio: .smallRoom
        case .club: .largeRoom2
        case .hall: .largeHall
        case .cathedral: .cathedral
        }
    }
}

public protocol AudioEngineDelegate: AnyObject {
    /// This item is now what's heard.
    func audioEngine(_ engine: AudioEngine, didStart token: Int)
    /// Time to choose what follows; answer with `setNext`.
    func audioEngineNeedsNext(_ engine: AudioEngine, after token: Int)
    func audioEngineDidFinish(_ engine: AudioEngine)
    func audioEngine(_ engine: AudioEngine, didFail error: Error, token: Int)
    func audioEngine(_ engine: AudioEngine, isBuffering: Bool)
}

/// Plays decks through player → speed → equalizer → room → output.
///
/// `control` owns playback state and never blocks. `decode` owns the mixer and
/// may wait on a slow file; cancelling a source always frees it. A
/// generation number discards audio decoded for something the user has left.
public final class AudioEngine: @unchecked Sendable {
    public weak var delegate: AudioEngineDelegate?
    /// Runs off the main thread just before output starts, because activating
    /// the audio session can take a moment.
    public var activateSession: (() throws -> Void)?

    private struct Chunk {
        let buffer: AVAudioPCMBuffer
        let marks: [Mixer.Mark]
    }
    private struct Segment { let at: Int64; let token: Int; let trackFrame: Int64 }

    private static let chunkFrames = 8192
    private static let chunksAhead = 7

    private let control = DispatchQueue(label: "openencore.audio.control", qos: .userInteractive)
    private let decode = DispatchQueue(label: "openencore.audio.decode", qos: .userInteractive)
    private let loader = DispatchQueue(label: "openencore.audio.loader", qos: .userInitiated, attributes: .concurrent)

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var speed = AVAudioUnitTimePitch()
    private var eq = AVAudioUnitEQ(numberOfBands: 10)
    private var reverb = AVAudioUnitReverb()

    // Owned by `decode`.
    private let mixer = Mixer()
    private var askedNextFor: Int?

    // Owned by `control`.
    private var generation = 0
    private var nextRequest = 0
    private var pending: [(id: Int, chunk: Chunk)] = []
    private var chunkID = 0
    private var scheduled: Int64 = 0
    private var segments: [Segment] = []
    private var heardToken: Int?
    private var rendering = false
    private var starved = false
    private var finished = false
    private var loadedToken: Int?
    private var wantsPlay = false
    private var nodeRunning = false
    private var buffering = false
    private var lastPosition = 0.0
    private var openSource: PCMSource?
    /// Set from `load` until the deck is in place.
    private var loading: EngineItem?
    private var timer: DispatchSourceTimer?
    private var eqGains = [Float](repeating: 0, count: 10)
    private var eqOn = false
    private var rate: Float = 1
    private var keepsPitch = true
    private var room = Room.none
    private var roomAmount: Float = 0
    private var trims = false
    private var volume: Float = 1
    /// Seconds to fade when pausing, playing and skipping.
    private var softness = 0.0
    /// The part of the volume that fades move, 0 to 1.
    private var level: Float = 1
    private var ramp: DispatchSourceTimer?
    /// Fade in when output next starts.
    private var fadeIn = false
    /// A load held back while what's playing fades out.
    private var waiting: (item: EngineItem, seconds: Double, play: Bool)?
    /// Core Audio reports "played back" only for real output devices.
    private var offline = false

    public static let bandFrequencies: [Float] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    public init() {
        build()
        observe()
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    deinit { timer?.cancel() }

    private func build() {
        for node in [player, speed, eq, reverb] { engine.attach(node) }
        connect()
        for (band, frequency) in zip(eq.bands, Self.bandFrequencies) {
            band.filterType = .parametric
            band.frequency = frequency
            band.bandwidth = 1
            band.bypass = false
        }
        applyEqualizer()
        applySpeed()
        applyRoom()
        applyVolume()
    }

    private func connect() {
        let chain = [player, speed, eq, reverb, engine.mainMixerNode]
        for (from, to) in zip(chain, chain.dropFirst()) { engine.connect(from, to: to, format: WorkingFormat.audio) }
    }

    private func observe() {
        let center = NotificationCenter.default
        // The output changed (headphones, AirPlay): the engine has stopped itself.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            self?.control.async {
                guard let self, note.object as? AVAudioEngine === self.engine else { return }
                self.restartOutput()
            }
        }
        #if os(iOS)
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) { [weak self] _ in
            self?.control.async {
                guard let self else { return }
                self.engine = AVAudioEngine()
                self.player = AVAudioPlayerNode()
                self.speed = AVAudioUnitTimePitch()
                self.eq = AVAudioUnitEQ(numberOfBands: 10)
                self.reverb = AVAudioUnitReverb()
                self.build()
                self.restartOutput()
            }
        }
        #endif
    }

    // MARK: Transport

    /// Replaces whatever is playing, after fading it out if that's asked for.
    public func load(_ item: EngineItem, at seconds: Double = 0, play: Bool) {
        control.async { [self] in
            guard softness > 0, nodeRunning, wantsPlay, play else { return replace(with: item, at: seconds, play: play) }
            let fading = waiting != nil
            waiting = (item, seconds, play)
            publishPosition()
            if !fading { fade(to: 0, over: min(softness, 0.5)) { [self] in replaceWithWaiting() } }
        }
    }

    private func replaceWithWaiting() {
        if let next = waiting { replace(with: next.item, at: next.seconds, play: next.play) }
    }

    /// Only on `control`.
    private func replace(with item: EngineItem, at seconds: Double, play: Bool) {
        waiting = nil
        endFade()
        fadeIn = true
        do {
            generation += 1
            nextRequest += 1
            let gen = generation
            openSource?.cancel()
            openSource = nil
            flush()
            loading = item
            loadedToken = item.token
            heardToken = nil
            lastPosition = seconds
            wantsPlay = play
            starved = false
            finished = false
            rendering = true // Holds off rendering until the deck is in place.
            setBuffering(true)
            publishPosition()
            let current = mixerCurrentSource, trims = trims
            current?.cancel()
            loader.async { [self] in
                do {
                    let source = try item.open()
                    let live: Bool = control.sync {
                        guard gen == generation else { return false }
                        openSource = source
                        return true
                    }
                    guard live else { return source.cancel() }
                    let deck = Deck(token: item.token, source: source, blends: item.blends, trims: trims)
                    try deck.prepare(at: Int64(seconds * WorkingFormat.sampleRate))
                    decode.async { [self] in
                        guard control.sync(execute: { gen == generation }) else { return source.cancel() }
                        mixer.start(deck)
                        askedNextFor = nil
                        control.async { [self] in
                            guard gen == generation else { return }
                            mixerCurrentSource = source
                            openSource = nil
                            loading = nil
                            rendering = false
                            renderMore()
                        }
                    }
                } catch {
                    control.async { [self] in
                        guard gen == generation else { return }
                        loading = nil
                        rendering = false
                        finished = true
                        wantsPlay = false
                        setBuffering(false)
                        notify { $0.audioEngine($1, didFail: error, token: item.token) }
                    }
                }
            }
        }
    }
    /// Mirrors the mixer's deck so `control` can cancel a blocked read.
    private var mixerCurrentSource: PCMSource?

    /// Chooses what follows. Nil means playback ends with the current track.
    /// Replaces an earlier choice unless the blend into it has already begun.
    public func setNext(_ item: EngineItem?) {
        control.async { [self] in
            nextRequest += 1
            let (request, gen, trims) = (nextRequest, generation, trims)
            func place(_ upcoming: Mixer.Upcoming, cancel: PCMSource?) {
                decode.async { [self] in
                    guard control.sync(execute: { request == nextRequest && gen == generation }),
                          mixer.setUpcoming(upcoming) else { cancel?.cancel(); return }
                    control.async { [self] in
                        starved = false
                        renderMore()
                    }
                }
            }
            guard let item else { return place(.none, cancel: nil) }
            loader.async { [self] in
                do {
                    let source = try item.open()
                    let deck = Deck(token: item.token, source: source, blends: item.blends, trims: trims)
                    try deck.prepare()
                    place(.deck(deck), cancel: source)
                } catch {
                    control.async { [self] in
                        guard request == nextRequest, gen == generation else { return }
                        notify { $0.audioEngine($1, didFail: error, token: item.token) }
                    }
                }
            }
        }
    }

    /// Forgets the chosen next track, so the delegate is asked again.
    public func invalidateNext() {
        control.async { [self] in
            nextRequest += 1
            decode.async { [self] in
                if mixer.setUpcoming(.unknown) { askedNextFor = nil }
                control.async { [self] in
                    starved = false
                    renderMore()
                }
            }
        }
    }

    public func play() {
        control.async { [self] in
            if waiting != nil {
                waiting?.play = true
                return
            }
            wantsPlay = true
            // Still fading out from a pause: turn around.
            if nodeRunning { fade(to: 1, over: softness) } else { fadeIn = true }
            startNodeIfReady()
            renderMore()
            publishPosition()
        }
    }

    /// `now` skips the fade, for when headphones are unplugged.
    public func pause(now: Bool = false) {
        control.async { [self] in
            if let next = waiting { return replace(with: next.item, at: next.seconds, play: false) }
            wantsPlay = false
            if now || softness == 0 || !nodeRunning { return halt() }
            fade(to: 0, over: softness) { [self] in halt() }
        }
    }

    private func halt() {
        endFade()
        lastPosition = positionNow()
        if nodeRunning {
            player.pause()
            nodeRunning = false
        }
        engine.pause()
        publishPosition()
    }

    public func stop() {
        control.async { [self] in
            waiting = nil
            endFade()
            generation += 1
            openSource?.cancel()
            openSource = nil
            mixerCurrentSource?.cancel()
            mixerCurrentSource = nil
            flush()
            wantsPlay = false
            loading = nil
            loadedToken = nil
            heardToken = nil
            finished = true
            rendering = false
            setBuffering(false)
            engine.stop()
            decode.async { [self] in mixer.start(nil) }
        }
    }

    public func seek(to seconds: Double) {
        control.async { [self] in
            if waiting != nil {
                waiting?.seconds = seconds
                return publishPosition()
            }
            // Still opening: begin again from the new place.
            if let loading { return replace(with: loading, at: seconds, play: wantsPlay) }
            guard let token = heardToken ?? loadedToken else { return }
            generation += 1
            let gen = generation
            flush()
            lastPosition = seconds
            rendering = true
            starved = false
            finished = false
            setBuffering(true)
            publishPosition()
            decode.async { [self] in
                let result = Result { try mixer.seek(token: token, to: Int64(seconds * WorkingFormat.sampleRate)) }
                if mixer.needsUpcoming { askedNextFor = nil }
                let source = mixer.current?.source
                control.async { [self] in
                    guard gen == generation else { return }
                    mixerCurrentSource = source
                    rendering = false
                    if case .failure(let error) = result {
                        setBuffering(false)
                        notify { $0.audioEngine($1, didFail: error, token: token) }
                    } else { renderMore() }
                }
            }
        }
    }

    // MARK: Sound

    public func setEqualizer(gains: [Float], enabled: Bool) {
        control.async { [self] in
            eqGains = gains
            eqOn = enabled
            applyEqualizer()
        }
    }

    private func applyEqualizer() {
        for (band, gain) in zip(eq.bands, eqGains) { band.gain = gain }
        // Make room for the largest boost so loud passages don't clip.
        eq.globalGain = -max(eqGains.max() ?? 0, 0)
        eq.bypass = !eqOn
    }

    public func setCrossfade(_ seconds: Double, style: FadeStyle = .smooth) {
        decode.async { [self] in
            mixer.crossfadeFrames = Int(seconds * WorkingFormat.sampleRate)
            mixer.fadeStyle = style
        }
    }

    /// Applies to tracks opened from now on.
    public func setTrimsSilence(_ on: Bool) {
        control.async { [self] in
            trims = on
            decode.async { [self] in mixer.looksForSilence = on }
        }
    }

    /// Without `keepsPitch` the pitch follows the speed, like a record.
    public func setSpeed(_ rate: Float, keepsPitch: Bool) {
        control.async { [self] in
            (self.rate, self.keepsPitch) = (min(max(rate, 0.5), 2), keepsPitch)
            applySpeed()
            publishPosition()
        }
    }

    private func applySpeed() {
        speed.rate = rate
        speed.pitch = keepsPitch ? 0 : 1200 * log2(rate)
        speed.bypass = rate == 1
    }

    /// `amount` is 0 to 1.
    public func setRoom(_ room: Room, amount: Float) {
        control.async { [self] in
            (self.room, roomAmount) = (room, amount)
            applyRoom()
        }
    }

    private func applyRoom() {
        reverb.loadFactoryPreset(room.preset)
        reverb.wetDryMix = room == .none ? 0 : min(max(roomAmount, 0), 1) * 60
        reverb.bypass = room == .none
    }

    /// Fades pausing, playing and skipping over `seconds`; 0 does them at once.
    public func setSoftness(_ seconds: Double) {
        control.async { [self] in softness = seconds }
    }

    /// Used by the sleep timer to fade out.
    public func setVolume(_ volume: Float) {
        control.async { [self] in
            self.volume = volume
            applyVolume()
        }
    }

    private func applyVolume() { engine.mainMixerNode.outputVolume = volume * level * level }
    /// For tests.
    var outputVolume: Float { control.sync { engine.mainMixerNode.outputVolume } }

    private func fade(to target: Float, over seconds: Double, then done: (() -> Void)? = nil) {
        ramp?.cancel()
        ramp = nil
        let step = seconds > 0 ? Float(0.01 / seconds) : 1
        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now(), repeating: 0.01, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            level = level < target ? min(level + step, target) : max(level - step, target)
            applyVolume()
            if level == target {
                ramp?.cancel()
                ramp = nil
                done?()
            }
        }
        ramp = timer
        timer.resume()
    }

    private func endFade() {
        ramp?.cancel()
        ramp = nil
        level = 1
        applyVolume()
    }

    // MARK: State

    /// Never waits for the engine, so the interface can read it freely.
    public var position: Double {
        if offline { return control.sync { positionNow() } }
        let p = clock.withLock { published }
        return p.running ? p.position + min(ProcessInfo.processInfo.systemUptime - p.at, 0.3) * p.rate : p.position
    }
    private let clock = NSLock()
    private var published = (position: 0.0, at: 0.0, running: false, rate: 1.0)

    private func publishPosition() {
        let now = (position: positionNow(), at: ProcessInfo.processInfo.systemUptime, running: nodeRunning && waiting == nil, rate: Double(rate))
        clock.withLock { published = now }
    }

    private func positionNow() -> Double {
        if let waiting { return waiting.seconds }
        guard nodeRunning, let sample = playedSample(), let s = segments.last(where: { $0.at <= sample }) else { return lastPosition }
        return Double(s.trackFrame + min(sample, scheduled) - s.at) / WorkingFormat.sampleRate
    }

    private func playedSample() -> Int64? {
        // Right after starting, the render time can exist without being valid yet, and converting it then raises an exception.
        guard nodeRunning, let render = player.lastRenderTime, render.isSampleTimeValid || render.isHostTimeValid,
              let time = player.playerTime(forNodeTime: render), time.isSampleTimeValid else { return nil }
        return max(time.sampleTime, 0)
    }

    private func notify(_ body: @escaping (AudioEngineDelegate, AudioEngine) -> Void) {
        DispatchQueue.main.async { [self] in delegate.map { body($0, self) } }
    }

    private func setBuffering(_ value: Bool) {
        guard value != buffering else { return }
        buffering = value
        notify { $0.audioEngine($1, isBuffering: value) }
    }

    // MARK: Rendering

    private func renderMore() {
        guard !rendering, !starved, !finished, pending.count < Self.chunksAhead else { return }
        rendering = true
        let gen = generation
        decode.async { [self] in
            let buffer = AVAudioPCMBuffer(pcmFormat: WorkingFormat.audio, frameCapacity: AVAudioFrameCount(Self.chunkFrames))!
            let (l, r) = (buffer.floatChannelData![0], buffer.floatChannelData![1])
            l.update(repeating: 0, count: Self.chunkFrames)
            r.update(repeating: 0, count: Self.chunkFrames)
            let result = Result { try mixer.render(Self.chunkFrames, left: l, right: r) }
            var ask: Int?
            if mixer.needsUpcoming, let token = mixer.current?.token, askedNextFor != token {
                askedNextFor = token
                ask = token
            }
            let source = mixer.current?.source
            let token = mixer.current?.token ?? 0
            control.async { [self] in
                guard gen == generation else { return }
                rendering = false
                mixerCurrentSource = source
                if let ask { notify { $0.audioEngineNeedsNext($1, after: ask) } }
                switch result {
                case .success(let out):
                    if out.frames > 0 {
                        buffer.frameLength = AVAudioFrameCount(out.frames)
                        schedule(Chunk(buffer: buffer, marks: out.marks))
                    }
                    if out.status == .waitingForNext { starved = true }
                    if out.status == .finished { finished = true }
                    startNodeIfReady()
                    finishIfDone()
                    renderMore()
                case .failure(let error):
                    finished = true
                    setBuffering(false)
                    notify { $0.audioEngine($1, didFail: error, token: token) }
                }
            }
        }
    }

    private func schedule(_ chunk: Chunk) {
        chunkID += 1
        let id = chunkID
        pending.append((id, chunk))
        // If output ran dry its clock carried on, so this chunk starts later than planned.
        if let sample = playedSample(), sample > scheduled { scheduled = sample }
        for m in chunk.marks {
            segments.append(Segment(at: scheduled + Int64(m.offset), token: m.token, trackFrame: m.trackFrame))
        }
        scheduled += Int64(chunk.buffer.frameLength)
        player.scheduleBuffer(chunk.buffer, completionCallbackType: offline ? .dataRendered : .dataPlayedBack) { [weak self] _ in
            self?.control.async { self?.played(id) }
        }
    }

    private func played(_ id: Int) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        if pending.count == 1 { lastPosition = positionNow() }
        pending.removeFirst(i + 1)
        if let sample = playedSample(), let keep = segments.lastIndex(where: { $0.at <= sample }), keep > 0 {
            announce(segments[keep].token)
            segments.removeFirst(keep)
        }
        if pending.isEmpty {
            if !finished, wantsPlay {
                // Ran dry: wait for a cushion before resuming.
                stopNode()
                setBuffering(true)
            }
            finishIfDone()
        }
        renderMore()
    }

    /// The last audio can run out before or after the mixer reports the end.
    private func finishIfDone() {
        guard finished, pending.isEmpty, wantsPlay else { return }
        if waiting != nil { return replaceWithWaiting() }
        stopNode()
        wantsPlay = false
        setBuffering(false)
        engine.pause()
        notify { $0.audioEngineDidFinish($1) }
    }

    private func announce(_ token: Int) {
        guard token != heardToken else { return }
        heardToken = token
        notify { $0.audioEngine($1, didStart: token) }
    }

    private func tick() {
        publishPosition()
        guard nodeRunning else { return }
        lastPosition = positionNow()
        if let sample = playedSample(), let s = segments.last(where: { $0.at <= sample }) { announce(s.token) }
    }

    private func startNodeIfReady() {
        guard !nodeRunning, !pending.isEmpty, pending.count >= 3 || finished || starved else { return }
        setBuffering(false)
        if let first = segments.first { announce(first.token) }
        guard wantsPlay else { return }
        do {
            if !engine.isRunning {
                try activateSession?()
                engine.prepare()
                try engine.start()
            }
            if fadeIn, softness > 0 {
                level = 0
                applyVolume()
                fade(to: 1, over: softness)
            }
            fadeIn = false
            player.play()
            nodeRunning = true
        } catch {
            wantsPlay = false
            notify { [token = heardToken ?? 0] in $0.audioEngine($1, didFail: error, token: token) }
        }
    }

    /// Stopping the node restarts its clock, so the timeline restarts too.
    private func stopNode() {
        player.stop()
        nodeRunning = false
        segments.removeAll()
        scheduled = 0
    }

    private func flush() {
        pending.removeAll()
        stopNode()
    }

    /// Reschedules audio that was decoded but not yet heard.
    private func restartOutput() {
        lastPosition = positionNow()
        let sample = playedSample() ?? 0
        let heard = segments.last(where: { $0.at <= sample })
        var start = scheduled - pending.reduce(0) { $0 + Int64($1.chunk.buffer.frameLength) }
        let chunks = pending.map(\.chunk)
        var resume = heard.map { Mixer.Mark(offset: 0, token: $0.token, trackFrame: $0.trackFrame + max(start - $0.at, 0)) }
        engine.stop()
        flush()
        connect()
        for c in chunks {
            var marks = c.marks
            if let r = resume, marks.first?.offset != 0 { marks.insert(r, at: 0) }
            resume = nil
            start += Int64(c.buffer.frameLength)
            schedule(Chunk(buffer: c.buffer, marks: marks))
        }
        startNodeIfReady()
        renderMore()
    }

    // MARK: Offline rendering, for tests

    /// Runs the graph without audio hardware. Call before playing.
    public func enableOfflineRendering(maxFrames: AVAudioFrameCount) throws {
        try control.sync {
            try engine.enableManualRenderingMode(.offline, format: WorkingFormat.audio, maximumFrameCount: maxFrames)
            offline = true
        }
    }

    public func renderOffline(into buffer: AVAudioPCMBuffer, frames: AVAudioFrameCount) throws {
        _ = try control.sync { try engine.renderOffline(frames, to: buffer) }
    }
    /// Running, with enough decoded that a large block won't run it dry.
    public var isReadyToRender: Bool { control.sync { nodeRunning && (pending.count >= 3 || finished || starved) } }
}
