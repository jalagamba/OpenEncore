import AVFoundation
import SwiftUI
import OpenEncoreAudio
import OpenEncoreCore
import XCTest
@testable import OpenEncore

// MARK: Real audio files, made here

func toneData(_ ext: String, _ format: AudioFormatID, seconds: Double, pitch: Float = 440) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
    defer { try? FileManager.default.removeItem(at: url) }
    var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2]
    if format == kAudioFormatLinearPCM { settings[AVLinearPCMBitDepthKey] = 16 }
    do {
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * 44_100))!
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = 0.1 * sin(Float(i) * 2 * .pi * pitch / 44_100) } }
        try file.write(from: buffer)
    }
    return try Data(contentsOf: url)
}

/// A silent but valid MP3 with ID3v2.3 tags and a cover.
func mp3Data(title: String, artist: String, album: String, track: Int, seconds: Double, cover: Data?) -> Data {
    func frame(_ id: String, _ body: Data) -> Data { Data(id.utf8) + withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) } + Data([0, 0]) + body }
    func text(_ id: String, _ s: String) -> Data { frame(id, Data([1, 0xFF, 0xFE]) + s.data(using: .utf16LittleEndian)!) }
    var tags = text("TIT2", title) + text("TPE1", artist) + text("TALB", album) + text("TRCK", "\(track)") + text("TCON", "Ambient") + text("TYER", "2021")
    if let cover { tags += frame("APIC", Data([0]) + Data("image/png".utf8) + Data([0, 3, 0]) + cover) }
    let n = tags.count
    var out = Data("ID3".utf8) + Data([3, 0, 0, UInt8(n >> 21 & 127), UInt8(n >> 14 & 127), UInt8(n >> 7 & 127), UInt8(n & 127)]) + tags
    // MPEG-1 Layer III, 128 kbps, 44.1 kHz: 417-byte frames of 1152 samples.
    let silence = Data([0xFF, 0xFB, 0x90, 0x64]) + Data(count: 413)
    for _ in 0..<Int(seconds * 44_100 / 1152) { out += silence }
    return out
}

@MainActor func coverData(_ color: UIColor) -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 64, height: 64)) }
}

@MainActor
final class AppTests: XCTestCase {
    /// The app's real objects over a private folder.
    struct Rig {
        let root: URL, library: Library, settings: OpenEncore.Settings, player: Player, importer: Importer
        @MainActor init(_ root: URL) throws {
            self.root = root
            library = try Library(dataURL: root.appendingPathComponent("data"))
            settings = Settings(core: library.core)
            player = Player(library: library, settings: settings, artwork: ArtworkStore())
            importer = Importer(library: library, settings: settings)
        }
        func tracks(_ scope: LibraryScope = .all) throws -> [Track] { try library.core.tracks(scope: scope, sort: .title) }
    }

    var root: URL!
    var rig: Rig!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        rig = try Rig(root)
    }
    override func tearDown() async throws {
        rig.player.engine.stop()
        rig = nil
        try? FileManager.default.removeItem(at: root)
    }

    func waitUntil(_ what: String, timeout: Double = 8, _ condition: () throws -> Bool) async rethrows {
        let end = Date().addingTimeInterval(timeout)
        while try !condition() {
            guard Date() < end else { return XCTFail("Timed out: \(what)") }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func importTones(_ names: [(String, Double)]) async throws -> [Track] {
        let folder = root.appendingPathComponent("in-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, (name, seconds)) in names.enumerated() { try toneData("wav", kAudioFormatLinearPCM, seconds: seconds, pitch: 300 + Float(i) * 90).write(to: folder.appendingPathComponent("\(name).wav")) }
        rig.importer.start([folder])
        await rig.importer.finish()
        return try rig.tracks()
    }

    // MARK: Import

    func testImportsAFolderWithTagsCoversPlaylistsAndDuplicates() async throws {
        let music = root.appendingPathComponent("My Music"), disc = music.appendingPathComponent("Disc")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        let one = mp3Data(title: "Première", artist: "Zoë", album: "Lüfte", track: 1, seconds: 3, cover: coverData(.systemTeal))
        try one.write(to: disc.appendingPathComponent("a.mp3"))
        try one.write(to: disc.appendingPathComponent("copy of a.mp3"))
        try toneData("flac", kAudioFormatFLAC, seconds: 2).write(to: music.appendingPathComponent("02 - Otto - Kiesel.flac"))
        try toneData("m4a", kAudioFormatMPEG4AAC, seconds: 2, pitch: 200).write(to: music.appendingPathComponent("Plain.m4a"))
        try Data("not audio".utf8).write(to: music.appendingPathComponent("broken.mp3"))
        try Data("#EXTM3U\nPlain.m4a\nDisc/a.mp3\ngone.mp3\n".utf8).write(to: music.appendingPathComponent("Evening.m3u8"))

        rig.importer.start([music])
        await rig.importer.finish()
        let report = try XCTUnwrap(rig.importer.report)
        XCTAssertEqual(report.added, 3)
        XCTAssertEqual(report.duplicates, 1)
        XCTAssertEqual(report.playlists, ["Evening"])
        XCTAssertEqual(Set(report.failures.map(\.name)), ["broken.mp3", "Evening.m3u8"])

        let tracks = try rig.tracks()
        XCTAssertEqual(tracks.map(\.title), ["Kiesel", "Plain", "Première"])
        XCTAssertEqual(tracks.map(\.format), ["FLAC", "M4A", "MP3"])
        let tagged = tracks[2]
        XCTAssertEqual([tagged.artist, tagged.album, tagged.genre], ["Zoë", "Lüfte", "Ambient"])
        XCTAssertEqual(tagged.year, 2021)
        XCTAssertEqual(tagged.duration, 3, accuracy: 0.1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.library.artworkURL(tagged.artwork)!.path))
        let palette = await ArtworkStore().palette(rig.library.artworkURL(tagged.artwork))
        XCTAssertNotNil(palette)
        let list = try rig.library.core.playlists()[0]
        XCTAssertEqual(try rig.library.core.tracks(scope: .playlist(id: list.id), sort: .natural).map(\.title), ["Plain", "Première"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: disc.appendingPathComponent("a.mp3").path), "originals stay")
    }

    func testFolderPlaylistOption() async throws {
        rig.settings.folderPlaylists = true
        _ = try await importTones([("B", 0.5), ("A", 0.6)])
        XCTAssertEqual(try rig.library.core.playlists().map(\.trackCount), [2])
    }

    // MARK: Playback

    func testPlaysImportedMusicThroughTheQueue() async throws {
        let tracks = try await importTones([("A", 1.2), ("B", 1.2), ("C", 30)])
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        await waitUntil("A plays") { rig.player.isPlaying && rig.player.elapsed > 0.2 }
        XCTAssertEqual(rig.player.current?.title, "A")
        await waitUntil("rolls into B") { rig.player.current?.title == "B" }
        await waitUntil("rolls into C") { rig.player.current?.title == "C" && rig.player.elapsed > 0.2 }
        XCTAssertEqual(try rig.library.core.recentlyPlayed(limit: 5).map(\.title).sorted(), ["A", "B"], "finished tracks are in history")
        rig.player.seek(to: 20)
        await waitUntil("seeks") { rig.player.elapsed > 20.2 && rig.player.elapsed < 24 }
        rig.player.pause()
        XCTAssertFalse(rig.player.isPlaying)
    }

    func testRepeatOneAndTheEndOfTheQueue() async throws {
        let tracks = try await importTones([("A", 0.8), ("B", 0.8)])
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        rig.player.cycleRepeat()
        rig.player.cycleRepeat()
        XCTAssertEqual(rig.player.queue.repeat, .one)
        await waitUntil("A repeats") { (try? rig.library.core.track(id: tracks[0].id).playCount) ?? 0 >= 2 }
        XCTAssertEqual(rig.player.current?.title, "A")
        rig.player.cycleRepeat()
        rig.player.next()
        XCTAssertEqual(rig.player.current?.title, "B")
        await waitUntil("stops at the end") { !rig.player.isPlaying }
        rig.player.togglePlay()
        await waitUntil("and plays again") { rig.player.isPlaying && rig.player.elapsed > 0.1 }
    }

    func testQueueAndPositionSurviveARelaunch() async throws {
        let tracks = try await importTones([("A", 30), ("B", 30), ("C", 30)])
        rig.player.play(tracks, startingAt: 1, shuffle: false)
        rig.player.seek(to: 12)
        await waitUntil("plays") { rig.player.elapsed > 12.2 }
        rig.player.pause()
        let left = rig.player.elapsed
        rig.player.engine.stop()

        rig = try Rig(root)
        XCTAssertEqual(rig.player.current?.title, "B")
        XCTAssertEqual(rig.player.elapsed, left, accuracy: 0.3)
        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertEqual(rig.player.upNext.map(\.track.title), ["C"])
        rig.player.resume()
        await waitUntil("resumes in place") { rig.player.elapsed > left + 0.2 && rig.player.elapsed < left + 3 }
    }

    func testReorderingAndDeletingWhilePlaying() async throws {
        let tracks = try await importTones([("A", 1.5), ("B", 5), ("C", 5)])
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        await waitUntil("plays") { rig.player.elapsed > 0.1 }
        rig.player.moveUpNext(from: [1], to: 0)
        XCTAssertEqual(rig.player.upNext.map(\.track.title), ["C", "B"])
        await waitUntil("follows the new order") { rig.player.current?.title == "C" }
        rig.player.delete(tracks[2])
        XCTAssertFalse(rig.player.isPlaying)
        XCTAssertEqual(try rig.tracks().map(\.title), ["A", "B"])
    }

    /// With "Keep playing" on, a finished queue carries on with something else from the library.
    func testKeepPlayingAddsMoreWhenTheQueueEnds() async throws {
        let tracks = try await importTones([("A", 1), ("B", 20), ("C", 20)])
        rig.settings.playback.keepsPlaying = true
        rig.player.play([tracks[0]], startingAt: 0, shuffle: false)
        await waitUntil("moves on") { rig.player.isPlaying && rig.player.current?.title != "A" }
        XCTAssertEqual(Set(rig.player.queue.entries.map(\.track.title)), ["A", "B", "C"])

        rig.settings.playback.keepsPlaying = false
        rig.player.play([tracks[0]], startingAt: 0, shuffle: false)
        await waitUntil("starts") { rig.player.isPlaying && rig.player.current?.title == "A" }
        await waitUntil("stops") { !rig.player.isPlaying }
        XCTAssertEqual(rig.player.queue.entries.count, 1)
    }

    /// A crossfade starts the next song early, except inside an album that should stay gapless.
    func testGaplessAlbumsIgnoreTheCrossfade() async throws {
        rig.settings.crossfade = 3
        for style in FadeStyle.allCases {
            rig.settings.playback.fade = style
            rig.player.applySound()
        }
        let folder = root.appendingPathComponent("album")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, (name, seconds)) in [("A", 4.0), ("B", 20)].enumerated() {
            try mp3Data(title: name, artist: "Juno Hale", album: "One", track: i + 1, seconds: seconds, cover: nil).write(to: folder.appendingPathComponent("\(name).mp3"))
        }
        rig.importer.start([folder])
        await rig.importer.finish()
        let tracks = try rig.tracks()
        XCTAssertEqual(tracks.map(\.title), ["A", "B"])
        XCTAssertFalse(tracks[0].albumId.isEmpty)
        for gapless in [false, true] {
            rig.settings.playback.gaplessAlbums = gapless
            let start = Date()
            rig.player.play(tracks, startingAt: 0, shuffle: false)
            await waitUntil("A plays") { rig.player.current?.title == "A" && rig.player.elapsed > 0.05 }
            await waitUntil("B follows") { rig.player.current?.title == "B" }
            let took = Date().timeIntervalSince(start)
            if gapless { XCTAssertGreaterThan(took, 3.5) } else { XCTAssertLessThan(took, 3) }
        }
    }

    func testPlaybackSettingsAreRememberedAndUsed() async throws {
        rig.settings.playback = Playback(fade: .echo, softness: .off, speed: 2, room: .hall, keepsPlaying: true)
        let playback = rig.settings.playback
        rig = try Rig(root)
        XCTAssertEqual(rig.settings.playback, playback)
        XCTAssertEqual(Playback.reading(#"{"fade":"kazoo"}"#, over: Playback()), Playback())
        XCTAssertEqual(Playback.reading(#"{"speed":0.75}"#, over: Playback()).speed, 0.75)

        let tracks = try await importTones([("A", 60)])
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        await waitUntil("plays") { rig.player.elapsed > 0.1 }
        let from = rig.player.engine.position
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(rig.player.engine.position - from, 4, accuracy: 0.8)
    }

    func testSleepTimerAtEndOfTrack() async throws {
        let tracks = try await importTones([("A", 1.2), ("B", 5)])
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        rig.player.setSleepTimer(.endOfTrack)
        await waitUntil("stops") { !rig.player.isPlaying }
        XCTAssertEqual(rig.player.current?.title, "B", "ready to continue")
        XCTAssertEqual(rig.player.sleepTimer, .off)
    }

    func testAMissingFileIsExplainedAndSkipped() async throws {
        let tracks = try await importTones([("Gone", 5), ("Here", 10)])
        try FileManager.default.removeItem(at: rig.library.fileURL(tracks[0]))
        rig.player.play(tracks, startingAt: 0, shuffle: false)
        await waitUntil("skips to the next") { rig.player.current?.title == "Here" && rig.player.elapsed > 0.1 }
        XCTAssertTrue(rig.library.toast?.text.contains("“Gone” is missing") ?? false)
    }

    // MARK: Appearance

    func testLooksAreRemembered() throws {
        XCTAssertEqual(rig.settings.look, Theme.all[0].look)
        XCTAssertEqual(Shades(rig.settings.look, .dusk, .dark).base, .black, "starts out black")
        rig.settings.apply(Theme.all.first { $0.name == "Neon" }!.look)
        rig.settings.look.corners = 0.4
        rig.settings.savedLooks = [SavedLook(name: "Mine", look: rig.settings.look)]
        rig.settings.layout.tabs = [.artists, .liked]
        rig.settings.layout.hidden = [.mixes]
        let (look, layout) = (rig.settings.look, rig.settings.layout)
        rig = try Rig(root)
        XCTAssertEqual(rig.settings.look, look)
        XCTAssertEqual(rig.settings.layout, layout)
        XCTAssertEqual(rig.settings.savedLooks.map(\.name), ["Mine"])

        // A section added later goes where it belongs, not to the end.
        var old = HomeLayout()
        old.order = [.genres, .recent]
        XCTAssertEqual(Set(old.sections), Set(HomeLayout.Section.allCases))
        XCTAssertEqual(old.sections.count, HomeLayout.Section.allCases.count)
        XCTAssertEqual(old.sections.first, .shortcuts)

        // Saved before some options existed, or damaged.
        XCTAssertEqual(Look.reading(#"{"corners":2}"#, over: Look()).corners, 2)
        XCTAssertEqual(Look.reading(#"{"mode":"plaid"}"#, over: Look()), Look())
    }

    /// Albums without a cover get colors from all around the wheel, and keep them.
    func testPlaceholderColorsAreSpreadOutAndStable() {
        let hues = (1...240).map { DrawnCover.hue("local-album:\($0)") }
        let slices = Dictionary(grouping: hues) { Int($0 * 12) }.mapValues(\.count)
        XCTAssertEqual(slices.count, 12)
        XCTAssertLessThan(slices.values.max()!, 45, "\(slices)")
        XCTAssertEqual(DrawnCover.hue("Night Ferry"), DrawnCover.hue("Night Ferry"))
    }

    /// Whatever colors are picked, accent text and button labels stay legible.
    func testEveryColorChoiceIsReadable() {
        let picks = ["000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "123456", "808080"]
        for scheme in [ColorScheme.dark, .light] {
            for look in Theme.all.map(\.look) + picks.flatMap({ a in picks.map { t in var l = Look(); (l.accent, l.tint) = (a, t); return l } }) {
                let s = Shades(look, .dusk, scheme), text = scheme == .dark ? RGB.white : .black
                XCTAssertGreaterThanOrEqual(s.accent.contrast(s.base), 4.5)
                XCTAssertGreaterThanOrEqual(s.onAccent.contrast(s.accent), 4.5)
                XCTAssertGreaterThanOrEqual(text.contrast(s.base), 9, "\(look.tint) \(scheme)")
            }
        }
        XCTAssertEqual(RGB(hex: "FF8F66")?.hex, "FF8F66")
        let c = RGB(0.2, 0.5, 0.9).hsb, back = RGB(hue: c.h, saturation: c.s, brightness: c.b)
        XCTAssertEqual([back.r, back.g, back.b].map { ($0 * 1000).rounded() }, [200, 500, 900])
    }
}
