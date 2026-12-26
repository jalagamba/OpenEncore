import SwiftUI
import UIKit
import OpenEncoreCore

extension EnvironmentValues {
    /// The color for text and symbols on top of the accent.
    @Entry var onAccent = Color.black
}

/// Hands the shared objects and the look to everything inside.
struct Shared: ViewModifier {
    let app: AppModel
    func body(content: Content) -> some View {
        content
            .modifier(Styled(app: app))
            .environment(app).environment(app.library).environment(app.settings).environment(app.player).environment(app.importer)
            .preferredColorScheme(app.settings.look.mode.scheme)
    }
}

private struct Styled: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let app: AppModel
    func body(content: Content) -> some View {
        let look = app.settings.look, shades = app.shades(scheme)
        content
            .tint(shades.accent.color).environment(\.onAccent, shades.onAccent.color)
            .fontDesign(look.text.design).fontWidth(look.text.width)
            .onChange(of: [look.headings.rawValue, look.headingWeight.rawValue], initial: true) { TitleBar.style(look) }
    }
}

/// Navigation titles are UIKit's, so the heading typeface is handed to it.
@MainActor
enum TitleBar {
    static func style(_ look: Look) {
        func font(_ style: UIFont.TextStyle, _ size: CGFloat, strong: Bool) -> UIFont {
            let weight: UIFont.Weight = switch look.headingWeight {
            case .light: strong ? .regular : .light
            case .medium: strong ? .semibold : .medium
            case .bold: strong ? .bold : .semibold
            case .heavy: strong ? .black : .heavy
            }
            let base = UIFont.systemFont(ofSize: size, weight: weight, width: look.headings == .wide ? .expanded : look.headings == .narrow ? .condensed : .standard)
            let design: UIFontDescriptor.SystemDesign = look.headings == .serif ? .serif : look.headings == .rounded ? .rounded : look.headings == .mono ? .monospaced : .default
            let font = design == .default ? base : base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
            return UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: size * 1.5)
        }
        let large = [NSAttributedString.Key.font: font(.largeTitle, 34, strong: true)], inline = [NSAttributedString.Key.font: font(.headline, 17, strong: false)]
        func apply(_ bar: UINavigationBar) { (bar.largeTitleTextAttributes, bar.titleTextAttributes) = (large, inline) }
        apply(UINavigationBar.appearance())
        // The appearance proxy only reaches bars made later.
        func visit(_ view: UIView) {
            if let bar = view as? UINavigationBar { apply(bar) }
            view.subviews.forEach(visit)
        }
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).forEach(visit)
    }
}

private struct Heading: ViewModifier {
    @Environment(Settings.self) private var settings
    let style: Font.TextStyle
    let strong: Bool
    func body(content: Content) -> some View {
        let look = settings.look
        content
            .font(.system(style, design: look.headings.design, weight: look.headingWeight.weight(strong: strong)))
            .fontDesign(look.headings.design).fontWidth(look.headings.width)
    }
}

private struct Rounded: ViewModifier {
    @Environment(Settings.self) private var settings
    let radius: CGFloat
    func body(content: Content) -> some View { content.clipShape(.rect(cornerRadius: radius * settings.look.corners, style: .continuous)) }
}

/// The filled button for a screen's main action.
private struct Prominent: ViewModifier {
    @Environment(\.onAccent) private var onAccent
    func body(content: Content) -> some View { content.buttonStyle(.glassProminent).foregroundStyle(onAccent) }
}

extension View {
    /// The chosen heading typeface, scaled with Dynamic Type.
    func heading(_ style: Font.TextStyle, strong: Bool = false) -> some View { modifier(Heading(style: style, strong: strong)) }
    /// Rounds corners by the chosen amount.
    func rounded(_ radius: CGFloat) -> some View { modifier(Rounded(radius: radius)) }
    func card(_ radius: CGFloat = 18) -> some View { background { CardFill() }.rounded(radius) }
    func prominent() -> some View { modifier(Prominent()) }
}

struct CardFill: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    var body: some View { app.shades(scheme).card(app.settings.look.cards) }
}

/// The app's backdrop, in the chosen style.
struct Backdrop: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    var strength = 1.0
    @State private var photo: UIImage?

    init(_ strength: Double = 1) { self.strength = strength }

    var body: some View {
        let look = app.settings.look, url = app.backdropURL(look.photo)
        BackdropFill(look: look, shades: app.shades(scheme), light: scheme == .light, strength: strength, photo: photo ?? app.artwork.cached(url, size: 1600))
            .ignoresSafeArea()
            .task(id: look.photo) { photo = look.background == .photo ? await app.artwork.image(url, size: 1600) : nil }
            .accessibilityHidden(true)
    }
}

/// Fades the page into its own background behind the tab bar and mini player,
/// so titles and covers don't show through them.
struct BottomFade: View {
    var body: some View {
        GeometryReader { g in
            // Everything up to the top of the bars, and a little above for the fade itself.
            let edges = g.safeAreaInsets, height = edges.bottom + 34
            Backdrop().frame(width: g.size.width, height: g.size.height + edges.top + edges.bottom).mask(alignment: .bottom) {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.6), location: 18 / height), .init(color: .black, location: 34 / height)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: height)
            }
            .offset(y: -edges.top)
        }
        .ignoresSafeArea(.keyboard)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Draws a backdrop from explicit values, so previews can show any look.
struct BackdropFill: View {
    let look: Look
    let shades: Shades
    let light: Bool
    var strength = 1.0
    var photo: UIImage?

    var body: some View {
        let base = shades.base, amount = look.glow * strength * (light ? 0.55 : 1)
        let glow = base.mix(shades.glow, amount), warm = base.mix(shades.accent, amount * (light ? 0.45 : 0.28))
        ZStack(alignment: .top) {
            base.color
            switch look.background {
            case .solid: EmptyView()
            case .glow:
                LinearGradient(colors: [glow.color, base.mix(shades.glow, amount / 3).color, base.color], startPoint: .top, endPoint: .bottom).frame(maxHeight: 460)
            case .gradient:
                LinearGradient(colors: [glow.color, base.mix(shades.glow, amount * 0.35).color, warm.color], startPoint: .topLeading, endPoint: .bottomTrailing)
            case .aurora:
                MeshGradient(width: 3, height: 3, points: [[0, 0], [0.5, 0], [1, 0], [0, 0.35], [0.62, 0.3], [1, 0.5], [0, 1], [0.4, 1], [1, 1]],
                             colors: [base, glow, warm, warm, base.mix(glow, 0.7), base, base, warm.mix(base, 0.4), glow.mix(base, 0.35)].map(\.color))
            case .spotlight:
                EllipticalGradient(colors: [glow.color, base.mix(shades.glow, amount * 0.4).color, base.color], center: .init(x: 0.5, y: -0.05), endRadiusFraction: 0.75)
            case .horizon:
                LinearGradient(stops: [.init(color: base.color, location: 0), .init(color: base.mix(shades.glow, amount * 0.3).color, location: 0.45), .init(color: warm.color, location: 1)], startPoint: .top, endPoint: .bottom)
            case .photo:
                if let photo {
                    Color.clear.overlay { Image(uiImage: photo).resizable().scaledToFill().blur(radius: look.photoBlur, opaque: true) }.clipped()
                    base.color.opacity(look.photoFade)
                }
            }
        }
    }
}

/// A grid of covers with the chosen number per row.
struct CoverGrid<Content: View>: View {
    @Environment(Settings.self) private var settings
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Added for screens whose covers are smaller.
    var extra = 0
    @ViewBuilder let content: Content
    var body: some View {
        let count = max(settings.look.columns + extra - (typeSize.isAccessibilitySize ? 1 : 0), 1)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: count > 2 ? 12 : 16, alignment: .top), count: count), spacing: 20) { content }
    }
}

extension UIImage {
    /// A copy no larger than `side`, for storing.
    func jpeg(side: CGFloat) -> Data {
        let scale = min(1, side / max(size.width, size.height)), target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.88) { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
