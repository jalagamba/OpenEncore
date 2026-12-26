import SwiftUI

/// A color the app can measure and adjust, stored as "RRGGBB".
struct RGB: Hashable {
    var r, g, b: Double

    init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }
    init?(hex: String?) {
        guard let hex, hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self.init(Double(v >> 16) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255)
    }
    init(_ color: Color) {
        let c = color.resolve(in: EnvironmentValues())
        func clamp(_ x: Float) -> Double { min(max(Double(x), 0), 1) }
        self.init(clamp(c.red), clamp(c.green), clamp(c.blue))
    }
    init(hue: Double, saturation s: Double, brightness v: Double) {
        func channel(_ n: Double) -> Double {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        self.init(channel(5), channel(3), channel(1))
    }

    var color: Color { Color(red: r, green: g, blue: b) }
    var hex: String { String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    var hsb: (h: Double, s: Double, b: Double) {
        let (high, low) = (max(r, g, b), min(r, g, b)), d = high - low
        guard d > 0 else { return (0, 0, high) }
        let h = high == r ? (g - b) / d : high == g ? 2 + (b - r) / d : 4 + (r - g) / d
        return ((h / 6 + 1).truncatingRemainder(dividingBy: 1), d / high, high)
    }

    func mix(_ other: RGB, _ t: Double) -> RGB { RGB(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t) }

    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
    func contrast(_ other: RGB) -> Double { (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05) }

    /// The nearest shade that can be read as text on `background`.
    func readable(on background: RGB, ratio: Double = 4.5) -> RGB {
        let end = RGB.white.contrast(background) > RGB.black.contrast(background) ? RGB.white : .black
        for step in 0...20 {
            let shade = mix(end, Double(step) / 20)
            if shade.contrast(background) >= ratio { return shade }
        }
        return end
    }

    static let white = RGB(1, 1, 1), black = RGB(0, 0, 0)
}

/// Something picked from a short list in Appearance.
protocol Choice: CaseIterable, Identifiable, Codable, Hashable, RawRepresentable where RawValue == String, AllCases == [Self] { var name: String { get } }
extension Choice {
    var id: String { rawValue }
    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// Everything about how OpenEncore looks. Themes are ready-made values of this.
struct Look: Codable, Equatable {
    enum Mode: String, Choice {
        case dark, light, automatic
        var scheme: ColorScheme? { self == .dark ? .dark : self == .light ? .light : nil }
    }
    enum Background: String, Choice { case glow, gradient, aurora, spotlight, horizon, solid, photo }
    enum Typeface: String, Choice {
        case serif, standard, rounded, mono, wide, narrow
        var design: Font.Design { self == .serif ? .serif : self == .rounded ? .rounded : self == .mono ? .monospaced : .default }
        var width: Font.Width { self == .wide ? .expanded : self == .narrow ? .condensed : .standard }
    }
    enum HeadingWeight: String, Choice {
        case light, medium, bold, heavy
        /// `strong` is for the largest headings.
        func weight(strong: Bool) -> Font.Weight {
            switch self {
            case .light: strong ? .regular : .light
            case .medium: strong ? .semibold : .medium
            case .bold: strong ? .bold : .semibold
            case .heavy: strong ? .black : .heavy
            }
        }
    }
    enum Cards: String, Choice {
        case none, soft, strong
    }
    enum Density: String, Choice {
        case compact, regular, roomy
        var cover: CGFloat { self == .compact ? 38 : self == .regular ? 48 : 60 }
        var padding: CGFloat { self == .compact ? -3 : self == .regular ? 0 : 5 }
    }
    enum Tiles: String, Choice {
        case small, medium, large
        var scale: CGFloat { self == .small ? 0.78 : self == .medium ? 1 : 1.3 }
    }
    enum PlayerArt: String, Choice {
        case cover, circle, record, cassette, full
        var name: String {
            switch self {
            case .cover: "Cover"
            case .circle: "Circle with progress"
            case .record: "Spinning record"
            case .cassette: "Cassette"
            case .full: "Edge to edge"
            }
        }
    }
    enum PlayerBackground: String, Choice {
        case colors, blur, theme, black
        var name: String { self == .colors ? "Cover colors" : self == .blur ? "Blurred cover" : self == .theme ? "Same as the app" : "Black" }
    }
    enum ProgressStyle: String, Choice { case bar, thick, line, wave, blocks }
    enum PlayButtonStyle: String, Choice { case glass, filled, square, outline, plain }
    /// What stands in for a missing cover.
    enum Stand: String, Choice {
        case rings, levels, note, letter
        var name: String { self == .rings ? "Record rings" : self == .levels ? "Sound levels" : self == .note ? "Music note" : "First letter" }
    }
    /// How the mini player shows how far along the song is.
    enum MiniProgress: String, Choice {
        case ring, line, none
        var name: String { self == .ring ? "Ring" : self == .line ? "Line" : "Hidden" }
    }

    var mode = Mode.dark
    /// Nil follows the artwork.
    var accent: String?
    /// The chosen background color, before it's deepened or lightened to suit the mode.
    var tint = "292545"
    var background = Background.glow
    var glow = 0.75
    var glowMatchesArtwork = true
    var photo: String?
    var photoBlur = 14.0
    var photoFade = 0.55

    var headings = Typeface.serif
    var headingWeight = HeadingWeight.bold
    var text = Typeface.standard

    /// Scales every corner radius: 0 is square.
    var corners = 1.0
    var cards = Cards.soft
    var density = Density.regular
    var rowCovers = true
    var rowLengths = true
    var tiles = Tiles.medium
    var columns = 2
    var tintedPages = true
    var stand = Stand.rings

    var playerArt = PlayerArt.cover
    var playerBackground = PlayerBackground.colors
    var progress = ProgressStyle.bar
    var playButton = PlayButtonStyle.glass
    var centeredTitles = false
    var miniProgress = MiniProgress.ring

    /// The page color, kept dark or light enough for text whatever was picked.
    func base(_ scheme: ColorScheme) -> RGB {
        let c = (RGB(hex: tint) ?? .black).hsb
        return scheme == .dark ? RGB(hue: c.h, saturation: c.s, brightness: c.b * 0.28) : RGB(hue: c.h, saturation: c.s * 0.13, brightness: 0.96 + c.b * 0.04)
    }

    /// The same theme, whichever photo is stored with it.
    func matches(_ other: Look) -> Bool {
        var other = other
        if background != .photo { other.photo = photo }
        return self == other
    }
}

/// The colors a look comes to, given what's playing and light or dark.
struct Shades: Equatable {
    let base, accent, onAccent, glow: RGB

    init(_ look: Look, _ palette: Palette, _ scheme: ColorScheme) {
        base = look.base(scheme)
        let chosen = RGB(hex: look.accent) ?? palette.accent
        accent = chosen.readable(on: base)
        onAccent = RGB.black.contrast(accent) > RGB.white.contrast(accent) ? .black : .white
        let source = look.glowMatchesArtwork ? palette : Palette(tint: chosen)
        glow = scheme == .dark ? source.top : source.accent
    }

    /// Cards are lifted: lighter than the page, unless it's already near white.
    func card(_ cards: Look.Cards) -> Color {
        if cards == .none { return .clear }
        let soft = cards == .soft
        if RGB.white.contrast(base) > 4.5 { return .white.opacity(soft ? 0.07 : 0.15) }
        return RGB.white.contrast(base) > 1.12 ? .white.opacity(soft ? 0.5 : 0.8) : .black.opacity(soft ? 0.04 : 0.09)
    }
}

struct Theme: Identifiable {
    let name: String
    let look: Look
    var id: String { name }

    private static func make(_ name: String, _ change: (inout Look) -> Void) -> Theme {
        var look = Look()
        change(&look)
        return Theme(name: name, look: look)
    }

    /// The first is what the app starts with.
    static let all: [Theme] = [
        make("Midnight") { $0.tint = "000000"; $0.background = .solid; $0.headings = .standard; $0.playerBackground = .black },
        make("Dusk") { _ in },
        make("Daybreak") { $0.mode = .light; $0.accent = "E8603C"; $0.tint = "FFB38A"; $0.background = .gradient; $0.glowMatchesArtwork = false; $0.playerBackground = .theme },
        make("Paper") {
            $0.mode = .light; $0.accent = "7A4B2A"; $0.tint = "E8D9B8"; $0.background = .solid; $0.cards = .none; $0.corners = 0.3
            $0.text = .serif; $0.headingWeight = .medium; $0.playerBackground = .theme; $0.progress = .line; $0.playButton = .plain; $0.centeredTitles = true; $0.tintedPages = false
        },
        make("Lagoon") {
            $0.accent = "5CE0D0"; $0.tint = "0E5A66"; $0.background = .aurora; $0.glowMatchesArtwork = false; $0.headings = .rounded; $0.text = .rounded
            $0.corners = 1.7; $0.progress = .wave
        },
        make("Record Room") {
            $0.accent = "F0B45A"; $0.tint = "5C3A22"; $0.background = .gradient; $0.glowMatchesArtwork = false; $0.playerArt = .record; $0.playerBackground = .theme
            $0.playButton = .filled; $0.centeredTitles = true; $0.progress = .line
        },
        make("Neon") {
            $0.accent = "FF4FC3"; $0.tint = "000000"; $0.background = .aurora; $0.glowMatchesArtwork = false; $0.glow = 0.9; $0.headings = .wide; $0.headingWeight = .heavy
            $0.playerArt = .full; $0.playButton = .filled; $0.progress = .wave
        },
        make("Forest") {
            $0.accent = "A8D672"; $0.tint = "2A5C36"; $0.background = .gradient; $0.glowMatchesArtwork = false; $0.density = .roomy; $0.headingWeight = .medium
        },
        make("Mono") {
            $0.accent = "F2F2F2"; $0.tint = "3A3A3C"; $0.background = .solid; $0.headings = .mono; $0.headingWeight = .medium; $0.text = .mono; $0.corners = 0
            $0.density = .compact; $0.columns = 3; $0.tiles = .small; $0.playerBackground = .theme; $0.progress = .line; $0.playButton = .plain; $0.tintedPages = false
        },
        make("Blossom") {
            $0.mode = .light; $0.accent = "D4497F"; $0.tint = "FF9EC4"; $0.background = .aurora; $0.glowMatchesArtwork = false; $0.headings = .rounded; $0.text = .rounded
            $0.corners = 1.8; $0.playerBackground = .theme; $0.playButton = .filled; $0.progress = .wave; $0.centeredTitles = true
        },
        make("Sundown") {
            $0.accent = "FF9A5A"; $0.tint = "7A2A4A"; $0.background = .horizon; $0.glowMatchesArtwork = false; $0.headings = .standard; $0.headingWeight = .heavy
            $0.playerArt = .circle; $0.playerBackground = .theme; $0.playButton = .filled; $0.centeredTitles = true; $0.progress = .thick
        },
        make("Mixtape") {
            $0.accent = "FFC24A"; $0.tint = "1E5A5E"; $0.background = .solid; $0.headings = .narrow; $0.headingWeight = .heavy; $0.corners = 0.6
            $0.playerArt = .cassette; $0.playerBackground = .theme; $0.playButton = .square; $0.progress = .blocks; $0.stand = .levels
        },
        make("Stage") {
            $0.accent = "9FB4FF"; $0.tint = "10131F"; $0.background = .spotlight; $0.glowMatchesArtwork = false; $0.glow = 0.9; $0.headings = .wide; $0.headingWeight = .bold
            $0.playerArt = .circle; $0.playButton = .outline; $0.progress = .line; $0.centeredTitles = true; $0.stand = .note
        },
        make("Ink") {
            $0.mode = .light; $0.accent = "111111"; $0.tint = "D8D8D8"; $0.background = .solid; $0.headings = .standard; $0.headingWeight = .heavy; $0.corners = 0.4
            $0.playerBackground = .theme; $0.playButton = .square; $0.progress = .thick; $0.tintedPages = false; $0.stand = .letter
        },
    ]
}

/// A look you saved under a name.
struct SavedLook: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var look: Look
}

/// What Home and the tab bar show, separate from the look so themes leave it alone.
struct HomeLayout: Codable, Equatable {
    enum Section: String, Choice {
        case shortcuts, mixes, recent, often, added, picks, artists, albums, genres
        var name: String {
            switch self {
            case .shortcuts: "Shortcuts"
            case .recent: "Jump back in"
            case .often: "On repeat"
            case .added: "New in your library"
            case .artists: "Your artists"
            case .mixes: "Daily mixes"
            case .picks: "Picked for you"
            case .albums: "Favorite albums"
            case .genres: "Your genres"
            }
        }
    }
    enum ExtraTab: String, Choice {
        case playlists, albums, artists, liked
        var name: String { self == .liked ? "Liked songs" : rawValue.capitalized }
        var symbol: String { self == .playlists ? "music.note.list" : self == .albums ? "square.stack" : self == .artists ? "music.mic" : "heart.fill" }
    }
    enum Start: String, Choice { case home, library, search }
    enum Mixes: String, Choice { case wide, square }
    enum Recents: String, Choice { case tiles, covers, list }

    var order = Section.allCases
    var hidden: [Section] = []
    /// Empty follows the time of day.
    var greeting = ""
    var showsDate = true
    var start = Start.home
    var mixes = Mixes.wide
    var recents = Recents.tiles
    /// Shrinks the tab bar and mini player while scrolling down.
    var shrinksBar = true
    var tabs: [ExtraTab] = [.playlists]
    static let mostTabs = 2

    /// Every section once. Ones added by a later version go where they'd normally be.
    var sections: [Section] {
        var all = order
        for (i, section) in Section.allCases.enumerated() where !all.contains(section) { all.insert(section, at: min(i, all.count)) }
        return all
    }
}

/// The Home Screen icon.
enum AppIcon: String, Choice {
    case black, dusk, midnight, daybreak, lagoon, forest, blossom, mono, vinyl, headphones, cassette, keys, levels
    /// The name iOS knows it by; the standard one has none.
    var alternate: String? { self == .black ? nil : "AppIcon-\(name)" }
    var preview: String { "Icon-\(name)" }
}

extension Decodable where Self: Encodable {
    /// Reads saved JSON over the defaults, so options added later don't discard what was saved.
    static func reading(_ json: String?, over fallback: Self) -> Self {
        guard let json, let saved = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let data = try? JSONEncoder().encode(fallback), var all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return fallback }
        all.merge(saved) { $1 }
        return (try? JSONSerialization.data(withJSONObject: all)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? fallback
    }
}

extension Encodable {
    var json: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
}
