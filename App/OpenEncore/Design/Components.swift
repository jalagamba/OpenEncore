import SwiftUI
import OpenEncoreCore

/// A cover, or a drawn one when there is none.
struct Cover: View {
    @Environment(AppModel.self) private var app
    @Environment(Settings.self) private var settings
    let artwork: String?
    let seed: String
    var size: CGFloat?
    var corner: CGFloat = 10
    @State private var image: UIImage?

    init(_ artwork: String?, seed: String, size: CGFloat? = nil, corner: CGFloat = 10) {
        (self.artwork, self.seed, self.size, self.corner) = (artwork, seed, size, corner)
    }
    init(_ track: Track, size: CGFloat? = nil, corner: CGFloat = 10) {
        self.init(track.artwork, seed: track.album.isEmpty ? track.title : track.album, size: size, corner: corner)
    }

    private var pixels: Int { (size ?? 400) <= 64 ? 200 : (size ?? 400) <= 200 ? 600 : 1200 }

    var body: some View {
        let url = app.library.artworkURL(artwork)
        let shown = image ?? app.artwork.cached(url, size: pixels), radius = corner * settings.look.corners
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let shown { Image(uiImage: shown).resizable().scaledToFill() } else { DrawnCover(seed: seed, style: settings.look.stand) }
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .overlay { if radius > 0 { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) } }
            .task(id: artwork) { image = await app.artwork.image(url, size: pixels) }
            .accessibilityHidden(true)
    }
}

/// Artwork for music that has none, drawn and colored by the name, so the same
/// album always gets the same picture.
struct DrawnCover: View {
    let seed: String
    var style = Look.Stand.rings
    /// Overrides the color picked from the name.
    var tone: Double?

    /// Swift's own hash changes every launch; this one doesn't. The last steps
    /// mix the bits, so names that differ by a letter still get unrelated colors.
    private static func hash(_ seed: String) -> UInt64 {
        var h = seed.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        h = (h ^ h >> 33) &* 0xff51_afd7_ed55_8ccd
        h = (h ^ h >> 33) &* 0xc4ce_b9fe_1a85_ec53
        return h ^ h >> 33
    }
    static func hue(_ seed: String) -> Double { Double(hash(seed) >> 40 & 0xffff) / 65536 }

    var body: some View {
        let h = Self.hash(seed), hue = tone ?? Self.hue(seed), second = (hue + 0.13).truncatingRemainder(dividingBy: 1)
        Canvas { context, size in
            let side = min(size.width, size.height), middle = CGPoint(x: size.width / 2, y: size.height / 2)
            let back = Gradient(colors: [Color(hue: hue, saturation: 0.62, brightness: 0.36), Color(hue: hue, saturation: 0.7, brightness: 0.13)])
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(back, startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(hue: second, saturation: 0.45, brightness: 1), Color(hue: hue, saturation: 0.62, brightness: 0.86)]),
                                                             startPoint: CGPoint(x: middle.x - side * 0.4, y: middle.y - side * 0.4), endPoint: CGPoint(x: middle.x + side * 0.4, y: middle.y + side * 0.4))
            switch style {
            case .rings:
                for i in 0..<3 {
                    let turn = Angle.degrees(Double(h >> UInt64(i * 9) & 511) / 512 * 360), gap = Angle.degrees(34 - Double(i) * 6)
                    let ring = Path { $0.addArc(center: middle, radius: side * (0.17 + Double(i) * 0.12), startAngle: turn + gap, endAngle: turn - gap, clockwise: false) }
                    context.stroke(ring, with: ink, style: StrokeStyle(lineWidth: side * 0.06, lineCap: .round))
                }
                let dot = side * 0.05
                context.fill(Path(ellipseIn: CGRect(x: middle.x - dot, y: middle.y - dot, width: dot * 2, height: dot * 2)), with: ink)
            case .levels:
                for i in 0..<7 {
                    let height = side * (0.16 + 0.5 * Double(h >> UInt64(i * 7) & 127) / 127), width = side * 0.066
                    let bar = CGRect(x: middle.x + (Double(i) - 3) * side * 0.108 - width / 2, y: middle.y - height / 2, width: width, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: width / 2), with: ink)
                }
            case .note:
                var note = context.resolve(Image(systemName: "music.note"))
                note.shading = ink
                let width = side * 0.6 * note.size.width / max(note.size.height, 1)
                context.translateBy(x: middle.x, y: middle.y)
                context.rotate(by: .degrees(Double(h & 31) - 15))
                context.draw(note, in: CGRect(x: -width / 2, y: -side * 0.3, width: width, height: side * 0.6))
            case .letter:
                let letter = seed.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "♪"
                var text = context.resolve(Text(letter).font(.system(size: side * 0.58, weight: .black, design: .rounded)))
                text.shading = ink
                context.draw(text, at: middle)
            }
        }
    }
}

/// Four covers in a grid, or one when that's all there is.
struct Mosaic: View {
    let artworks: [String]
    let seed: String
    var size: CGFloat?
    var corner: CGFloat = 10

    var body: some View {
        if artworks.count >= 4 {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { cell(0); cell(1) }
                GridRow { cell(2); cell(3) }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .rounded(corner)
        } else { Cover(artworks.first, seed: seed, size: size, corner: corner) }
    }
    private func cell(_ i: Int) -> some View { Cover(artworks[i], seed: seed, size: size.map { $0 / 2 }, corner: 0) }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var route: Route?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let route {
                NavigationLink(value: route) {
                    HStack(spacing: 5) {
                        Text(title).heading(.title2)
                        Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            } else { Text(title).heading(.title2) }
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
        }
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }
}

/// A horizontal shelf.
struct Shelf<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) { content }.scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }
}

struct Card<Art: View>: View {
    let title: String
    let subtitle: String
    var width: CGFloat? = 148
    @ViewBuilder let art: Art

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            art
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: width)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// An album to tap: a fixed size on a shelf, or as wide as its place in a grid.
struct AlbumCard: View {
    @Environment(Settings.self) private var settings
    let album: Album
    var width: CGFloat? = 148
    var body: some View {
        let width = width.map { $0 * settings.look.tiles.scale }
        NavigationLink(value: Route.album(album)) {
            Card(title: album.title, subtitle: album.artist, width: width) { Cover(album.artwork, seed: album.title, size: width, corner: 14) }
        }
        .buttonStyle(PressStyle())
    }
}

/// Shrinks slightly while held.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

/// The bars beside the track that's playing.
struct PlayingBars: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3) { i in
                    Capsule().frame(width: 3, height: isPlaying && !reduceMotion ? 5 + 9 * abs(sin(t * (2.6 + Double(i) * 0.9) + Double(i))) : [7, 12, 9][i])
                }
            }
            .frame(width: 16, height: 14, alignment: .bottom)
        }
        .accessibilityLabel(isPlaying ? "Now playing" : "Paused")
    }
}

struct ToastView: View {
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast = library.toast {
                Label(toast.text, systemImage: toast.symbol)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                    .padding(.horizontal, 20).padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .id(toast.id)
                    .onTapGesture { library.toast = nil }
                    .task(id: toast.id) {
                        AccessibilityNotification.Announcement(toast.text).post()
                        try? await Task.sleep(for: .seconds(toast.text.count > 45 ? 4.5 : 2.4))
                        if library.toast?.id == toast.id { library.toast = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: library.toast)
    }
}

/// Loads something, and shows it, a spinner, or what went wrong.
struct Loader<Value, Content: View>: View {
    let id: AnyHashable
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var error: String?
    @State private var attempt = 0

    init(id: some Hashable, load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        (self.id, self.load, self.content) = (AnyHashable(id), load, content)
    }

    var body: some View {
        Group {
            if let value { content(value) } else if let error {
                ContentUnavailableView {
                    Label("Couldn't load this", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("Try again") { attempt += 1 }.buttonStyle(.glass)
                }
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .task(id: [id, AnyHashable(attempt)]) {
            error = nil
            do { value = try await load() } catch is CancellationError {} catch {
                self.error = error.friendly
            }
        }
    }
}
