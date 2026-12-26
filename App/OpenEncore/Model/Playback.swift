import OpenEncoreAudio

/// How music plays, apart from the equalizer: fades, speed, space and what happens at the end.
struct Playback: Codable, Equatable {
    /// Fading in and out when pausing, playing and skipping.
    enum Softness: String, Choice {
        case off, quick, slow
        var name: String { self == .off ? "Off" : self == .quick ? "Quick" : "Slow" }
        var seconds: Double { self == .off ? 0 : self == .quick ? 0.2 : 0.8 }
    }
    enum SleepFade: String, Choice {
        case short, medium, long
        var seconds: Double { self == .short ? 8 : self == .medium ? 30 : 60 }
        var name: String { self == .long ? "1 minute" : "\(Int(seconds)) seconds" }
    }

    var fade = FadeStyle.smooth
    var gaplessAlbums = false
    var skipsSilence = false
    var softness = Softness.quick
    var speed = 1.0
    var keepsPitch = true
    var room = Room.none
    var roomAmount = 0.4
    var keepsPlaying = false
    var sleepFade = SleepFade.short

    /// Something here changes how every song sounds.
    var colorsSound: Bool { speed != 1 || room != .none }
    static let speeds = 0.5...2.0
}

extension FadeStyle: Choice, @retroactive Identifiable {
    public var id: String { rawValue }
    var name: String {
        switch self {
        case .smooth: "Smooth"
        case .gentle: "Gentle"
        case .silence: "Through silence"
        case .drop: "Drop in"
        case .sweep: "Filter sweep"
        case .echo: "Echo out"
        }
    }
    var detail: String {
        switch self {
        case .smooth: "Even loudness from one song to the next"
        case .gentle: "Dips a little in the middle"
        case .silence: "One song leaves before the next arrives"
        case .drop: "The next song starts at full volume"
        case .sweep: "Bass takes over, then the next song opens up"
        case .echo: "The song stops and its echo carries on"
        }
    }
}

extension Room: Choice, @retroactive Identifiable {
    public var id: String { rawValue }
    var name: String { self == .none ? "None" : rawValue.capitalized }
}
