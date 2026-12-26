import SwiftUI
import OpenEncoreCore

struct EqualizerPreset: Identifiable {
    let name: String
    let gains: [Float]
    var id: String { name }
    static let all: [EqualizerPreset] = [
        .init(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]), .init(name: "Bass lift", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        .init(name: "Bass cut", gains: [-6, -5, -3, -1, 0, 0, 0, 0, 0, 0]), .init(name: "Vocal", gains: [-3, -2, -1, 1, 3, 4, 3, 2, 0, -1]),
        .init(name: "Bright", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]), .init(name: "Warm", gains: [3, 3, 2, 2, 1, 0, -1, -2, -3, -3]),
        .init(name: "Late night", gains: [3, 2, 1, 0, 1, 2, 2, 1, 0, -2]), .init(name: "Rock", gains: [4, 3, 2, 0, -1, -1, 1, 3, 4, 4]),
        .init(name: "Pop", gains: [-1, 0, 1, 2, 3, 3, 2, 1, 0, -1]), .init(name: "Hip-hop", gains: [6, 5, 2, 1, -1, -1, 1, 0, 2, 3]),
        .init(name: "Electronic", gains: [5, 4, 1, 0, -2, 1, 0, 1, 4, 5]), .init(name: "Acoustic", gains: [3, 3, 2, 1, 1, 1, 2, 3, 2, 1]),
        .init(name: "Classical", gains: [3, 2, 1, 0, -1, -1, 0, 2, 3, 3]), .init(name: "Small speaker", gains: [-8, -5, 2, 4, 3, 1, 1, 2, 2, 0]),
        .init(name: "Spoken word", gains: [-8, -6, -3, 0, 2, 4, 4, 2, -1, -3]),
    ]
}

/// Preferences, kept in the same on-device database as the library.
@MainActor @Observable
final class Settings {
    @ObservationIgnored private let core: Core

    var look: Look { didSet { if look != oldValue { save("look", look.json) } } }
    var savedLooks: [SavedLook] { didSet { save("looks", savedLooks.json) } }
    var layout: HomeLayout { didSet { if layout != oldValue { save("layout", layout.json) } } }
    var playback: Playback { didSet { if playback != oldValue { save("playback", playback.json) } } }
    var crossfade: Double { didSet { save("crossfade", crossfade) } }
    var equalizerOn: Bool { didSet { save("eq.on", equalizerOn) } }
    var equalizerGains: [Float] { didSet { save("eq.gains", equalizerGains.map { String($0) }.joined(separator: ",")) } }
    var folderPlaylists: Bool { didSet { save("import.folderPlaylists", folderPlaylists) } }

    init(core: Core) {
        self.core = core
        func read(_ key: String) -> String? { (try? core.setting(key: key)) ?? nil }
        look = read("look").map { Look.reading($0, over: Look()) } ?? Theme.all[0].look
        savedLooks = read("looks").flatMap { try? JSONDecoder().decode([SavedLook].self, from: Data($0.utf8)) } ?? []
        layout = HomeLayout.reading(read("layout"), over: HomeLayout())
        playback = Playback.reading(read("playback"), over: Playback())
        crossfade = read("crossfade").flatMap(Double.init) ?? 0
        equalizerOn = read("eq.on") == "true"
        let gains = (read("eq.gains") ?? "").split(separator: ",").compactMap { Float($0) }
        equalizerGains = gains.count == 10 ? gains : EqualizerPreset.all[0].gains
        folderPlaylists = read("import.folderPlaylists") == "true"
    }

    private func save(_ key: String, _ value: some CustomStringConvertible) { try? core.setSetting(key: key, value: value.description) }

    /// Applies a whole look, keeping your photo within reach.
    func apply(_ new: Look) {
        let photo = new.photo ?? look.photo
        look = new
        look.photo = photo
    }
}
