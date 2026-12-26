import AVFoundation
import XCTest
@testable import OpenEncoreAudio

/// Emits a constant value, so a join or blend is visible in the samples.
final class ConstantSource: PCMSource {
    let value: Float, total: Int
    var at = 0
    var cancelled = false
    init(_ value: Float, frames: Int) { (self.value, total) = (value, frames) }
    var frameCount: Int64? { Int64(total) }
    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        let n = min(frames, total - at)
        for i in 0..<max(n, 0) { left[i] = value; right[i] = value }
        at += max(n, 0)
        return max(n, 0)
    }
    func seek(to frame: Int64) { at = min(Int(frame), total) }
    func cancel() { cancelled = true }
}

/// A steady tone, so a click shows up as a jump.
final class ToneSource: PCMSource {
    let hertz: Float, total: Int
    var at = 0
    init(_ hertz: Float, frames: Int) { (self.hertz, total) = (hertz, frames) }
    var frameCount: Int64? { Int64(total) }
    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        let n = max(min(frames, total - at), 0)
        for i in 0..<n {
            left[i] = Float(0.9 * sin(Double(at + i) * 2 * .pi * Double(hertz) / 44_100))
            right[i] = left[i]
        }
        at += n
        return n
    }
    func seek(to frame: Int64) { at = min(Int(frame), total) }
    func cancel() {}
}

final class RisingSource: PCMSource {
    var at = 0
    var frameCount: Int64? { 6_000_000 }
    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        for i in 0..<frames {
            let t = Double(at + i) / 44_100
            left[i] = Float(0.5 * sin(2 * .pi * (200 * t + 20 * t * t)))
            right[i] = left[i]
        }
        at += frames
        return frames
    }
    func seek(to frame: Int64) { at = Int(frame) }
    func cancel() {}
}

/// Music with silence around it.
final class PaddedSource: PCMSource {
    let before: Int, music: Int, after: Int
    var at = 0
    init(before: Int, music: Int, after: Int) { (self.before, self.music, self.after) = (before, music, after) }
    var frameCount: Int64? { Int64(before + music + after) }
    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) throws -> Int {
        let n = max(min(frames, before + music + after - at), 0)
        for i in 0..<n {
            left[i] = (before..<before + music).contains(at + i) ? 0.5 : 0
            right[i] = left[i]
        }
        at += n
        return n
    }
    func seek(to frame: Int64) { at = Int(frame) }
    func cancel() {}
}

final class MixerTests: XCTestCase {
    func render(_ mixer: Mixer, _ count: Int, chunk: Int = 1000) throws -> (samples: [Float], marks: [Mixer.Mark], status: Mixer.Status) {
        var out: [Float] = [], marks: [Mixer.Mark] = []
        while out.count < count {
            var l = [Float](repeating: 0, count: chunk), r = l
            let x = try mixer.render(chunk, left: &l, right: &r)
            for m in x.marks where marks.last?.token != m.token { marks.append(.init(offset: out.count + m.offset, token: m.token, trackFrame: m.trackFrame)) }
            XCTAssertEqual(l, r)
            out += l[0..<x.frames]
            if x.status != .playing { return (out, marks, x.status) }
        }
        return (out, marks, .playing)
    }

    func testGaplessJoinIsSampleExact() throws {
        let m = Mixer()
        m.start(Deck(token: 1, source: ConstantSource(0.25, frames: 12_345)))
        m.setUpcoming(.deck(Deck(token: 2, source: ConstantSource(0.5, frames: 5_000))))
        let r = try render(m, 12_345 + 4_000)
        XCTAssertEqual(r.samples[12_344], 0.25)
        XCTAssertEqual(r.samples[12_345], 0.5)
        XCTAssertEqual(r.marks.map(\.offset), [0, 12_345])
        m.setUpcoming(.none)
        XCTAssertEqual(try render(m, 99_999).status, .finished)
    }

    func testCrossfadeOverlapsTheTailAndKeepsPower() throws {
        let m = Mixer()
        m.crossfadeFrames = 44_100
        m.start(Deck(token: 1, source: ConstantSource(0.5, frames: 100_000)))
        m.setUpcoming(.deck(Deck(token: 2, source: ConstantSource(0.5, frames: 100_000))))
        let r = try render(m, 150_000)
        XCTAssertEqual(r.marks.last, .init(offset: 100_000 - 44_100, token: 2, trackFrame: 0))
        XCTAssertEqual(r.samples[55_000], 0.5)
        XCTAssertEqual(r.samples[100_000 - 22_050], 0.5 * Float(2).squareRoot(), accuracy: 0.001)
        XCTAssertEqual(r.samples[100_001], 0.5)
        m.setUpcoming(.none)
        XCTAssertEqual(r.samples.count + (try render(m, 999_999).samples.count), 200_000 - 44_100)
    }

    /// Every style starts on the first song alone, ends on the second alone, and never clicks or clips.
    func testEveryFadeStyleHandsOverCleanly() throws {
        let (fade, length) = (88_200, 200_000)
        var middles: Set<Int> = []
        for style in FadeStyle.allCases {
            XCTAssertEqual(style.gains(0).out, 1, accuracy: 0.001, style.rawValue)
            XCTAssertEqual(style.gains(1).in, 1, accuracy: 0.001, style.rawValue)
            XCTAssertEqual(style.gains(0).in, 0, accuracy: 0.001, style.rawValue)
            XCTAssertEqual(style.gains(1).out, 0, accuracy: 0.001, style.rawValue)
            let m = Mixer()
            (m.crossfadeFrames, m.fadeStyle) = (fade, style)
            m.start(Deck(token: 1, source: ToneSource(220, frames: length)))
            m.setUpcoming(.deck(Deck(token: 2, source: ToneSource(330, frames: length))))
            let r = try render(m, length + 50_000).samples
            let whole = 2 * Float.pi * 330 * 0.9 / 44_100
            for i in 1..<r.count { XCTAssertLessThan(abs(r[i] - r[i - 1]), whole * 2.5, "\(style) clicks at \(i)") }
            XCTAssertLessThanOrEqual(r.map(abs).max()!, 1, style.rawValue)
            func level(_ range: Range<Int>) -> Float { (r[range].reduce(0) { $0 + $1 * $1 } / Float(range.count)).squareRoot() }
            XCTAssertEqual(level(50_000..<100_000), 0.636, accuracy: 0.01, style.rawValue)
            XCTAssertEqual(level(length + 1_000..<length + 45_000), 0.636, accuracy: 0.01, style.rawValue)
            middles.insert(Int(level(length - fade / 2 - 2_000..<length - fade / 2 + 2_000) * 100))
        }
        XCTAssertGreaterThanOrEqual(middles.count, 4, "the styles should sound different: \(middles)")
    }

    func testAnAlbumCanStayGaplessInsideACrossfade() throws {
        let m = Mixer()
        m.crossfadeFrames = 44_100
        m.start(Deck(token: 1, source: ConstantSource(0.25, frames: 100_000)))
        m.setUpcoming(.deck(Deck(token: 2, source: ConstantSource(0.5, frames: 50_000), blends: false)))
        let r = try render(m, 120_000)
        XCTAssertEqual([r.samples[99_999], r.samples[100_000]], [0.25, 0.5])
    }

    func testSilenceAtTheEndsIsLeftOut() throws {
        let m = Mixer()
        m.looksForSilence = true
        let first = Deck(token: 1, source: PaddedSource(before: 30_000, music: 60_000, after: 90_000), trims: true)
        let second = Deck(token: 2, source: PaddedSource(before: 50_000, music: 40_000, after: 0), trims: true)
        try first.prepare()
        try second.prepare()
        XCTAssertEqual(first.frame, 30_000, "the position still matches the file")
        m.start(first)
        m.setUpcoming(.deck(second))
        let r = try render(m, 90_000)
        XCTAssertEqual(r.marks.map(\.offset), [0, 64_410], "a tenth of a second is kept")
        XCTAssertEqual(r.samples[64_410], 0.5)
        let silent = Deck(token: 3, source: PaddedSource(before: 40_000, music: 0, after: 0), trims: true)
        try silent.prepare()
        XCTAssertEqual(silent.frame, 0, "a silent track isn't skipped through")
    }

    func testWaitsForTheNextTrackThenContinues() throws {
        let m = Mixer()
        m.start(Deck(token: 1, source: ConstantSource(0.1, frames: 1_500)))
        let r = try render(m, 9_999)
        XCTAssertEqual(r.status, .waitingForNext)
        XCTAssertEqual(r.samples.count, 1_500)
        m.setUpcoming(.deck(Deck(token: 2, source: ConstantSource(0.2, frames: 1_500))))
        XCTAssertEqual(try render(m, 1_000).samples.first, 0.2)
    }

    func testSeekReturnsToATrackThatIsStillAudible() throws {
        let m = Mixer()
        m.start(Deck(token: 1, source: ConstantSource(0.1, frames: 5_000)))
        m.setUpcoming(.deck(Deck(token: 2, source: ConstantSource(0.2, frames: 9_000))))
        _ = try render(m, 6_000)
        XCTAssertEqual(m.current?.token, 2)
        try m.seek(token: 1, to: 4_000)
        let r = try render(m, 3_000)
        XCTAssertEqual(r.samples[999], 0.1)
        XCTAssertEqual(r.samples[1_000], 0.2)
        XCTAssertEqual(r.marks.last?.trackFrame, 0)
    }

    func testReplacingNextCancelsTheOldOne() {
        let m = Mixer(), old = ConstantSource(0, frames: 9)
        m.start(Deck(token: 1, source: ConstantSource(0, frames: 9)))
        m.setUpcoming(.deck(Deck(token: 2, source: old)))
        m.setUpcoming(.none)
        XCTAssertTrue(old.cancelled)
    }
}

/// Real encoded files, written with Core Audio.
func makeTone(_ ext: String, format: AudioFormatID, seconds: Double, rate: Double = 44_100, channels: Int = 2) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
    var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
    if format == kAudioFormatLinearPCM { settings[AVLinearPCMBitDepthKey] = 16 }
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let frames = AVAudioFrameCount(seconds * rate)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
    buffer.frameLength = frames
    for c in 0..<channels { for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(rate)) } }
    try file.write(from: buffer)
    return url
}

func readAll(_ s: PCMSource) throws -> (l: [Float], r: [Float]) {
    var l: [Float] = [], r: [Float] = []
    var a = [Float](repeating: 0, count: 4096), b = a
    while true {
        let n = try s.read(4096, left: &a, right: &b)
        if n == 0 { return (l, r) }
        l += a[0..<n]; r += b[0..<n]
    }
}

func level(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1))).squareRoot() }

final class DecoderTests: XCTestCase {
    func testDecodesFormatsRatesAndMono() throws {
        let cases: [(String, AudioFormatID, Double, Int)] = [
            ("wav", kAudioFormatLinearPCM, 44_100, 2), ("m4a", kAudioFormatMPEG4AAC, 44_100, 2), ("m4a", kAudioFormatAppleLossless, 48_000, 2),
            ("flac", kAudioFormatFLAC, 96_000, 2), ("aiff", kAudioFormatLinearPCM, 22_050, 1),
        ]
        for (ext, format, rate, channels) in cases {
            let s = try DecodedSource(url: makeTone(ext, format: format, seconds: 2, rate: rate, channels: channels))
            let (l, r) = try readAll(s)
            XCTAssertEqual(Double(l.count), 88_200, accuracy: 1_500, "\(ext) \(rate)")
            XCTAssertEqual(level(l[20_000..<60_000]), 0.3535, accuracy: 0.02, "\(ext) left")
            XCTAssertEqual(level(r[20_000..<60_000]), 0.3535, accuracy: 0.02, "\(ext) right")
            try s.seek(to: 44_100)
            XCTAssertEqual(Double(try readAll(s).l.count), 44_100, accuracy: 1_500, "\(ext) after seek")
        }
    }

    func testRejectsNonAudio() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("x.mp3")
        try Data("nope".utf8).write(to: url)
        XCTAssertThrowsError(try DecodedSource(url: url))
    }
}

/// Drives the whole engine through AVAudioEngine's offline renderer.
final class EngineTests: XCTestCase, AudioEngineDelegate {
    var engine: AudioEngine!
    var started: [Int] = [], asked: [Int] = [], failed: [Int] = [], finished = false
    var next: [Int: EngineItem] = [:]

    func audioEngine(_ e: AudioEngine, didStart token: Int) { started.append(token) }
    func audioEngineNeedsNext(_ e: AudioEngine, after token: Int) { asked.append(token); e.setNext(next[token]) }
    func audioEngineDidFinish(_ e: AudioEngine) { finished = true }
    func audioEngine(_ e: AudioEngine, didFail error: Error, token: Int) { failed.append(token) }
    func audioEngine(_ e: AudioEngine, isBuffering: Bool) {}

    override func setUpWithError() throws {
        engine = AudioEngine()
        engine.delegate = self
        try engine.enableOfflineRendering(maxFrames: 4096)
    }

    func item(_ token: Int, _ value: Float, _ seconds: Double) -> EngineItem {
        EngineItem(token: token) { ConstantSource(value, frames: Int(seconds * 44_100)) }
    }

    /// Pulls audio, letting the queues and the main thread keep up.
    func pull(_ seconds: Double) throws -> [Float] {
        var out: [Float] = []
        let buffer = AVAudioPCMBuffer(pcmFormat: WorkingFormat.audio, frameCapacity: 4096)!
        while Double(out.count) < seconds * 44_100, !finished {
            let deadline = Date().addingTimeInterval(1)
            while !engine.isReadyToRender, !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
            guard engine.isReadyToRender else { break }
            try engine.renderOffline(into: buffer, frames: 4096)
            out += Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: 4096))
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        return out
    }

    func testPlaysThroughTracksAndFinishes() throws {
        next[1] = item(2, 0.5, 1)
        engine.load(item(1, 0.25, 1), play: true)
        let out = try pull(5)
        XCTAssertEqual(started, [1, 2])
        XCTAssertTrue(finished)
        XCTAssertTrue(failed.isEmpty)
        let a = out.firstIndex { $0 > 0.2 }!, b = out.firstIndex { $0 > 0.45 }!
        XCTAssertEqual(b - a, 44_100, accuracy: 2, "no gap between tracks")
    }

    func testPauseSeekAndPosition() throws {
        engine.load(item(1, 0.25, 60), at: 10, play: true)
        _ = try pull(1)
        XCTAssertEqual(engine.position, 11, accuracy: 0.3)
        engine.pause()
        XCTAssertFalse(engine.isReadyToRender)
        XCTAssertEqual(engine.position, 11, accuracy: 0.3)
        engine.seek(to: 40)
        engine.play()
        _ = try pull(0.5)
        XCTAssertEqual(engine.position, 40.5, accuracy: 0.3)
        XCTAssertEqual(started, [1])
    }

    func testSeekWhileATrackIsStillOpening() throws {
        engine.load(item(1, 0.25, 60), play: true)
        _ = try pull(0.5)
        let slow = EngineItem(token: 2) { Thread.sleep(forTimeInterval: 0.2); return ConstantSource(0.5, frames: 60 * 44_100) }
        engine.load(slow, play: true)
        engine.seek(to: 30)
        let out = try pull(0.5)
        XCTAssertEqual(started, [1, 2])
        XCTAssertEqual(out.last!, 0.5, accuracy: 0.01)
        XCTAssertEqual(engine.position, 30.5, accuracy: 0.3)
    }

    func testLoadingAnotherTrackDropsTheFirst() throws {
        engine.load(item(1, 0.25, 60), play: true)
        _ = try pull(0.5)
        engine.load(item(2, 0.5, 60), play: true)
        _ = engine.position
        let out = try pull(1)
        XCTAssertEqual(started, [1, 2])
        XCTAssertEqual(out.last!, 0.5, accuracy: 0.01)
        XCTAssertLessThan(engine.position, 1.6)
    }

    func testReplacingNextAndFailedItems() throws {
        next[1] = item(2, 0.5, 1)
        engine.load(item(1, 0.25, 3), play: true)
        _ = try pull(0.5)
        next[1] = item(3, 0.75, 1)
        engine.invalidateNext()
        _ = try pull(9)
        XCTAssertEqual(started, [1, 3])

        finished = false
        engine.load(EngineItem(token: 9) { throw AudioSourceError.unsupported(0) }, play: true)
        _ = try pull(0.2)
        XCTAssertEqual(failed, [9])
    }

    /// The tone rises 40 Hz a second, so its pitch says which part of the track is heard.
    func testThePositionMatchesWhatsHeardAtAnySpeed() throws {
        engine.load(EngineItem(token: 1) { RisingSource() }, play: true)
        for rate in [Float(1), 1.5, 1, 0.7] {
            engine.setSpeed(rate, keepsPitch: true)
            _ = try pull(1)
            let from = engine.position, heard = try pull(0.5), to = engine.position
            XCTAssertEqual(pitch(heard[...]), 200 + 40 * (from + to) / 2, accuracy: 12, "at \(rate)")
            XCTAssertGreaterThan(to, from)
        }
    }

    /// Cycles a second, from the middle distance between upward crossings, so a
    /// moment of silence on a busy machine doesn't count.
    func pitch(_ x: ArraySlice<Float>) -> Double {
        let rises = x.indices.dropFirst().filter { x[$0 - 1] <= 0 && x[$0] > 0 }
        let gaps = zip(rises, rises.dropFirst()).map { $1 - $0 }.sorted(), middle = gaps[gaps.count / 4..<gaps.count * 3 / 4]
        return 44_100 * Double(middle.count) / Double(middle.reduce(0, +))
    }

    func testPitchFollowsSpeedOnlyWhenAsked() throws {
        let tone = try makeTone("wav", format: kAudioFormatLinearPCM, seconds: 20)
        engine.load(EngineItem(token: 1) { try DecodedSource(url: tone) }, play: true)
        engine.setSpeed(0.8, keepsPitch: true)
        XCTAssertEqual(pitch(try pull(3).suffix(44_100)), 440, accuracy: 12)
        engine.setSpeed(0.8, keepsPitch: false)
        XCTAssertEqual(pitch(try pull(3).suffix(44_100)), 352, accuracy: 12)
    }

    func testARoomRingsOnAfterTheMusic() throws {
        engine.setRoom(.hall, amount: 1)
        engine.load(EngineItem(token: 1) { PaddedSource(before: 0, music: 44_100, after: 88_200) }, play: true)
        let wet = level(try pull(2).suffix(20_000))
        engine.setRoom(.none, amount: 1)
        engine.load(EngineItem(token: 2) { PaddedSource(before: 0, music: 44_100, after: 88_200) }, play: true)
        _ = engine.position
        let dry = level(try pull(2).suffix(20_000))
        XCTAssertGreaterThan(wet, 0.0005)
        XCTAssertLessThan(dry, 0.0001)
    }

    func testPausingAndSkippingFadeWhenAsked() throws {
        engine.setSoftness(0.2)
        engine.load(item(1, 0.25, 60), at: 5, play: true)
        _ = try pull(1)
        wait(0.3)
        XCTAssertEqual(engine.outputVolume, 1)
        engine.pause()
        wait(0.1)
        XCTAssertTrue(engine.isReadyToRender, "still fading")
        XCTAssertTrue((0.01..<0.9).contains(engine.outputVolume), "\(engine.outputVolume)")
        wait(0.3)
        XCTAssertFalse(engine.isReadyToRender)
        // Changing your mind halfway carries on.
        engine.play()
        wait(0.3)
        engine.pause()
        engine.play()
        wait(0.4)
        XCTAssertTrue(engine.isReadyToRender)
        XCTAssertEqual(engine.outputVolume, 1)
        // A skip shows the new song's position straight away, and the last request wins.
        engine.load(item(2, 0.5, 60), play: true)
        engine.load(item(3, 0.75, 60), at: 20, play: true)
        XCTAssertEqual(engine.position, 20, accuracy: 0.01)
        wait(0.4)
        XCTAssertEqual(started, [1, 3])
        // Pulling out headphones can't wait for a fade.
        engine.pause(now: true)
        XCTAssertFalse(engine.isReadyToRender)
    }
    private func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testEqualizerChangesLevelOnlyWhenOn() throws {
        let tone = try makeTone("wav", format: kAudioFormatLinearPCM, seconds: 10)
        engine.setEqualizer(gains: [0, 0, 0, 0, -12, 0, 0, 0, 0, 0], enabled: false)
        engine.load(EngineItem(token: 1) { try DecodedSource(url: tone) }, play: true)
        let flat = level(try pull(1).suffix(20_000))
        engine.setEqualizer(gains: [0, 0, 0, 0, -12, 0, 0, 0, 0, 0], enabled: true)
        let cut = level(try pull(1).suffix(20_000))
        XCTAssertEqual(flat, 0.3535, accuracy: 0.02)
        XCTAssertLessThan(cut, flat * 0.5)
    }
}
