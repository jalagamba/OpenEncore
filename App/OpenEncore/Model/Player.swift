import AVFoundation
import MediaPlayer
import SwiftUI
import OpenEncoreAudio
import OpenEncoreCore

/// Connects the queue (Rust), the audio engine, the system's playback controls
/// and the interface.
@MainActor @Observable
final class Player {
    enum SleepTimer: Equatable {
        case off, endOfTrack
        case at(Date)
    }

    private(set) var queue: QueueSnapshot
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    /// Refreshed a few times a second while playing.
    private(set) var elapsed = 0.0
    private(set) var sleepTimer = SleepTimer.off

    var current: Track? { queue.currentIndex.flatMap { queue.entries.indices.contains(Int($0)) ? queue.entries[Int($0)].track : nil } }
    var currentEntryID: UInt64? { queue.currentIndex.flatMap { queue.entries.indices.contains(Int($0)) ? queue.entries[Int($0)].entryId : nil } }
    var upNext: [QueueEntry] { queue.currentIndex.map { Array(queue.entries.dropFirst(Int($0) + 1)) } ?? queue.entries }
    var duration: Double { current?.duration ?? 0 }

    @ObservationIgnored let engine = AudioEngine()
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let artwork: ArtworkStore

    @ObservationIgnored private var tokens: [Int: QueueEntry] = [:]
    @ObservationIgnored private var lastToken = 0
    @ObservationIgnored private var activeToken: Int?
    /// The engine holds nothing: after launch, or when the queue has ended.
    @ObservationIgnored private var needsLoad = true
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var listened = 0.0
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private var resumeAfterInterruption = false
    @ObservationIgnored private var ticker: Timer?

    init(library: Library, settings: Settings, artwork: ArtworkStore) {
        self.library = library
        self.settings = settings
        self.artwork = artwork
        queue = (try? library.core.queue()) ?? QueueSnapshot(entries: [], currentIndex: nil, shuffle: false, repeat: .off, positionMs: 0)
        elapsed = Double(queue.positionMs) / 1000
        engine.delegate = self
        applySound()
        engine.activateSession = {
            let session = AVAudioSession.sharedInstance()
            do {
                if session.category != .playback { try session.setCategory(.playback, mode: .default, policy: .longFormAudio) }
                try session.setActive(true)
            } catch { throw MessageError("Another app is using audio right now.") }
        }
        observeSession()
        installRemoteCommands()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        updateNowPlaying()
    }

    /// Hands every sound setting to the engine.
    func applySound() {
        engine.setEqualizer(gains: settings.equalizerGains, enabled: settings.equalizerOn)
        let playback = settings.playback
        engine.setCrossfade(settings.crossfade, style: playback.fade)
        engine.setTrimsSilence(playback.skipsSilence)
        engine.setSpeed(Float(playback.speed), keepsPitch: playback.keepsPitch)
        engine.setRoom(playback.room, amount: Float(playback.roomAmount))
        engine.setSoftness(playback.softness.seconds)
    }

    // MARK: Starting music

    func play(_ tracks: [Track], startingAt index: Int? = nil, shuffle: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        finishListening(completed: false)
        // Tapping a track plays that one first even when shuffled.
        guard let snapshot = attempt({ try $0.queueSet(trackIds: tracks.map(\.id), start: index.map(UInt32.init), shuffle: shuffle) }) else { return }
        queue = snapshot
        failures = 0
        loadCurrent(at: 0, play: true)
    }

    func playNext(_ tracks: [Track]) {
        let wasEmpty = queue.entries.isEmpty
        guard changeQueue({ try $0.queuePlayNext(trackIds: tracks.map(\.id)) }) else { return }
        library.say(tracks.count == 1 ? "Playing next" : "\(tracks.count) tracks playing next", "text.line.first.and.arrowtriangle.forward")
        if wasEmpty { needsLoad = true; elapsed = 0; updateNowPlaying() }
    }

    func addToQueue(_ tracks: [Track]) {
        let wasEmpty = queue.entries.isEmpty
        guard changeQueue({ try $0.queueAppend(trackIds: tracks.map(\.id)) }) else { return }
        library.say(tracks.count == 1 ? "Added to queue" : "\(tracks.count) tracks added to queue", "text.append")
        if wasEmpty { needsLoad = true; elapsed = 0; updateNowPlaying() }
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        if needsLoad { return loadCurrent(at: elapsed, play: true) }
        isPlaying = true
        lastTick = Date()
        engine.play()
        updateNowPlaying()
    }

    /// `now` stops without a fade, for when the output has gone away.
    func pause(now: Bool = false) {
        engine.pause(now: now)
        isPlaying = false
        savePosition()
        updateNowPlaying()
    }

    func next() {
        finishListening(completed: false)
        failures = 0
        advance()
    }

    /// Restarts the track first, like a CD player; a second press goes back.
    func previous() {
        if elapsed > 3 { return seek(to: 0) }
        guard let entry = attempt({ try $0.queuePeekPrevious() }) ?? nil else { return }
        if entry.entryId == currentEntryID { return seek(to: 0) }
        jump(to: entry.entryId)
    }

    func jump(to entryID: UInt64) {
        finishListening(completed: false)
        failures = 0
        move(to: entryID)
    }

    func seek(to seconds: Double) {
        let target = min(max(seconds, 0), max(duration - 0.5, 0))
        elapsed = target
        if !needsLoad { engine.seek(to: target) }
        savePosition()
        updateNowPlaying()
    }

    private func advance() {
        guard let entry = whatFollows(nil, unattended: false) else { return stopAtEnd() }
        move(to: entry.entryId)
    }

    /// The next song, adding more from the library when the queue has run out and that's asked for.
    private func whatFollows(_ entry: UInt64?, unattended: Bool) -> QueueEntry? {
        func peek() -> QueueEntry? { (try? library.core.queuePeekNext(after: entry, unattended: unattended)) ?? nil }
        if let next = peek() { return next }
        guard settings.playback.keepsPlaying, let last = current else { return nil }
        let queued = Set(queue.entries.map(\.track.id))
        var more = ((try? library.core.recommendations(limit: 40)) ?? []).filter { !queued.contains($0.id) }
        if more.isEmpty { more = ((try? library.core.tracks(scope: .all, sort: .natural)) ?? []).filter { $0.id != last.id }.shuffled() }
        guard !more.isEmpty, let snapshot = try? library.core.queueAppend(trackIds: more.prefix(20).map(\.id)) else { return nil }
        queue = snapshot
        return peek()
    }

    private func move(to entryID: UInt64) {
        guard let snapshot = attempt({ try $0.queueJump(entryId: entryID) }) else { return }
        queue = snapshot
        loadCurrent(at: 0, play: true)
    }

    private func stopAtEnd() {
        engine.stop()
        isPlaying = false
        isBuffering = false
        needsLoad = true
        elapsed = 0
        savePosition()
        updateNowPlaying()
    }

    private func loadCurrent(at seconds: Double, play: Bool) {
        guard let index = queue.currentIndex, queue.entries.indices.contains(Int(index)) else { return }
        let entry = queue.entries[Int(index)]
        elapsed = seconds
        listened = 0
        lastTick = Date()
        needsLoad = false
        isPlaying = play
        tokens.removeAll()
        let item = makeItem(entry)
        activeToken = item.token
        engine.setVolume(1)
        engine.load(item, at: seconds, play: play)
        savePosition()
        updateNowPlaying()
    }

    private func makeItem(_ entry: QueueEntry, after previous: QueueEntry? = nil) -> EngineItem {
        lastToken += 1
        tokens[lastToken] = entry
        let (url, title) = (library.fileURL(entry.track), entry.track.title)
        let sameAlbum = !entry.track.albumId.isEmpty && entry.track.albumId == previous?.track.albumId
        return EngineItem(token: lastToken, blends: !(settings.playback.gaplessAlbums && sameAlbum)) {
            guard FileManager.default.fileExists(atPath: url.path) else { throw MessageError("The file for “\(title)” is missing.") }
            return try DecodedSource(url: url)
        }
    }

    // MARK: Queue editing

    @discardableResult
    private func changeQueue(_ body: (Core) throws -> QueueSnapshot) -> Bool {
        guard let snapshot = attempt(body) else { return false }
        queue = snapshot
        engine.invalidateNext()
        return true
    }

    func toggleShuffle() {
        let on = !queue.shuffle
        changeQueue { try $0.queueSetShuffle(on: on) }
        MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType = on ? .items : .off
    }

    func cycleRepeat() { setRepeat(queue.repeat == .off ? .all : queue.repeat == .all ? .one : .off) }

    private func setRepeat(_ mode: RepeatMode) {
        changeQueue { try $0.queueSetRepeat(mode: mode) }
        MPRemoteCommandCenter.shared().changeRepeatModeCommand.currentRepeatType = mode == .off ? .off : mode == .all ? .all : .one
    }

    /// Offsets are within `upNext`, as `onMove` reports them.
    func moveUpNext(from offsets: IndexSet, to destination: Int) {
        guard let source = offsets.first else { return }
        let base = Int(queue.currentIndex ?? 0) + 1
        let target = destination > source ? destination - 1 : destination
        changeQueue { try $0.queueMove(from: UInt32(base + source), to: UInt32(base + target)) }
    }

    func removeFromQueue(_ ids: [UInt64]) { for id in ids where id != currentEntryID { changeQueue { try $0.queueRemove(entryId: id) } } }
    func clearUpNext() { changeQueue { try $0.queueClearUpcoming() } }

    /// Deletes a library track, stopping it first if it's playing.
    func delete(_ track: Track) {
        let wasCurrent = current?.id == track.id
        if wasCurrent { stopAtEnd() }
        guard let snapshot = library.edit({ try $0.deleteTrack(trackId: track.id) }) else { return }
        queue = snapshot
        engine.invalidateNext()
        if wasCurrent { updateNowPlaying() }
        library.say("Deleted “\(track.title)”", "trash")
    }

    /// Re-reads track details after an edit or like.
    func refreshQueue() {
        guard let snapshot = try? library.core.queue() else { return }
        queue = snapshot
        updateNowPlaying()
    }

    private func attempt<T>(_ body: (Core) throws -> T) -> T? {
        do { return try body(library.core) } catch { library.report(error); return nil }
    }

    // MARK: Sleep timer

    func setSleepTimer(_ timer: SleepTimer) {
        let endedAtTrack = sleepTimer == .endOfTrack || timer == .endOfTrack
        sleepTimer = timer
        engine.setVolume(1)
        if endedAtTrack { engine.invalidateNext() }
    }

    // MARK: Time keeping

    private func tick() {
        guard isPlaying else { return }
        let now = Date()
        if !isBuffering { listened += min(now.timeIntervalSince(lastTick), 1) }
        lastTick = now
        elapsed = min(engine.position, duration > 0 ? duration : .infinity)
        if now.timeIntervalSince(lastSave) > 5 { savePosition() }
        if case .at(let end) = sleepTimer {
            let left = end.timeIntervalSince(now), fade = settings.playback.sleepFade.seconds
            if left <= 0 {
                sleepTimer = .off
                pause()
                engine.setVolume(1)
            } else if left < fade { engine.setVolume(Float(left / fade)) }
        }
    }

    func savePosition() {
        lastSave = Date()
        try? library.core.queueSavePosition(positionMs: UInt64(max(elapsed, 0) * 1000))
    }

    private func finishListening(completed: Bool) {
        guard let track = current, listened > 0 else { return }
        let ms = UInt64(listened * 1000)
        listened = 0
        if (try? library.core.recordPlay(trackId: track.id, listenedMs: ms, completed: completed)) == true { library.changed() }
    }

    // MARK: Audio session

    private func observeSession() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began {
                    self.resumeAfterInterruption = self.isPlaying
                    if self.isPlaying { self.pause(now: true) }
                } else if type == .ended {
                    if self.resumeAfterInterruption, options.contains(.shouldResume) { self.resume() }
                    self.resumeAfterInterruption = false
                }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Unplugging headphones must never switch to the speaker.
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { if self?.isPlaying == true { self?.pause(now: true) } }
        }
    }

    // MARK: Lock screen and remote controls

    private func installRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player, MPRemoteCommandEvent) -> Bool) {
            command.isEnabled = true
            command.addTarget { [weak self] event in
                nonisolated(unsafe) let event = event
                let act = { MainActor.assumeIsolated { self.map { action($0, event) } ?? false } }
                // Always on the main thread in practice, but nothing documents it.
                return (Thread.isMainThread ? act() : DispatchQueue.main.sync(execute: act)) ? .success : .noActionableNowPlayingItem
            }
        }
        on(c.playCommand) { p, _ in p.resume(); return p.current != nil }
        on(c.pauseCommand) { p, _ in p.pause(); return true }
        on(c.togglePlayPauseCommand) { p, _ in p.togglePlay(); return p.current != nil }
        on(c.nextTrackCommand) { p, _ in p.next(); return true }
        on(c.previousTrackCommand) { p, _ in p.previous(); return true }
        on(c.changePlaybackPositionCommand) { p, e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return false }
            p.seek(to: e.positionTime)
            return true
        }
        on(c.changeRepeatModeCommand) { p, e in
            guard let e = e as? MPChangeRepeatModeCommandEvent else { return false }
            p.setRepeat(e.repeatType == .one ? .one : e.repeatType == .all ? .all : .off)
            return true
        }
        on(c.changeShuffleModeCommand) { p, e in
            guard let e = e as? MPChangeShuffleModeCommandEvent else { return false }
            if (e.shuffleType != .off) != p.queue.shuffle { p.toggleShuffle() }
            return true
        }
        c.likeCommand.localizedTitle = "Favorite"
        on(c.likeCommand) { p, _ in
            guard let track = p.current else { return false }
            p.library.toggleLike(track)
            p.refreshQueue()
            return true
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let track = current else { return center.nowPlayingInfo = nil }
        MPRemoteCommandCenter.shared().likeCommand.isActive = track.liked
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist, MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying && !isBuffering ? settings.playback.speed : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        let url = library.artworkURL(track.artwork)
        if let image = artwork.cached(url, size: 600) {
            info[MPMediaItemPropertyArtwork] = Self.mediaArtwork(image)
        } else if url != nil {
            Task {
                guard await artwork.image(url, size: 600) != nil, current?.id == track.id else { return }
                updateNowPlaying()
            }
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// The system calls the closure on its own queue, so it can't be main-actor code.
    private nonisolated static func mediaArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}

// The engine calls its delegate on the main queue.
extension Player: @preconcurrency AudioEngineDelegate {
    func audioEngine(_ engine: AudioEngine, didStart token: Int) {
        guard let entry = tokens[token], token != activeToken else { return }
        // The engine rolled into the next track by itself.
        finishListening(completed: true)
        activeToken = token
        tokens = tokens.filter { $0.key >= token }
        failures = 0
        elapsed = 0
        if let snapshot = attempt({ try $0.queueJump(entryId: entry.entryId) }) { queue = snapshot }
        savePosition()
        updateNowPlaying()
    }

    func audioEngineNeedsNext(_ engine: AudioEngine, after token: Int) {
        guard let entry = tokens[token] else { return }
        if sleepTimer == .endOfTrack { return engine.setNext(nil) }
        engine.setNext(whatFollows(entry.entryId, unattended: true).map { makeItem($0, after: entry) })
    }

    func audioEngineDidFinish(_ engine: AudioEngine) {
        finishListening(completed: true)
        if sleepTimer == .endOfTrack {
            sleepTimer = .off
            if let next = (try? library.core.queuePeekNext(after: nil, unattended: true)) ?? nil,
               let snapshot = attempt({ try $0.queueJump(entryId: next.entryId) }) { queue = snapshot }
            return stopAtEnd()
        }
        // Something should follow but couldn't be prepared: try it in the open,
        // so a failure is explained and skipped.
        if let next = whatFollows(nil, unattended: true) { return move(to: next.entryId) }
        stopAtEnd()
    }

    func audioEngine(_ engine: AudioEngine, didFail error: Error, token: Int) {
        // A failed upcoming track is dealt with when the current one ends.
        guard token == activeToken else { return engine.setNext(nil) }
        library.report(error)
        failures += 1
        let more = (try? library.core.queuePeekNext(after: nil, unattended: false)) ?? nil
        if let more, more.entryId != currentEntryID, failures < 4, isPlaying {
            move(to: more.entryId)
        } else {
            let position = elapsed
            stopAtEnd()
            elapsed = position
            savePosition()
        }
    }

    func audioEngine(_ engine: AudioEngine, isBuffering: Bool) {
        self.isBuffering = isBuffering
        updateNowPlaying()
    }
}
