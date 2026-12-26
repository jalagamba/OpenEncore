import PhotosUI
import SwiftUI
import OpenEncoreCore

/// Every choice about how OpenEncore looks. Changes apply at once, to the whole app.
struct AppearanceScreen: View {
    enum Page: Hashable {
        case main, background, type, lists, player, home, icon
        var title: String {
            switch self {
            case .main: "Appearance"
            case .background: "Background"
            case .type: "Fonts"
            case .lists: "Covers and Lists"
            case .player: "Player"
            case .home: "Home and Tabs"
            case .icon: "App Icon"
            }
        }
    }
    let page: Page

    var body: some View {
        List {
            Group {
                switch page {
                case .main: MainPage()
                case .background: BackgroundPage()
                case .type: TypePage()
                case .lists: ListsPage()
                case .player: PlayerPage()
                case .home: HomePage()
                case .icon: IconPage()
                }
            }
            .listRowBackground(CardFill())
        }
        .scrollContentBackground(.hidden).background { Backdrop() }
        .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Pages

private struct MainPage: View {
    @Environment(AppModel.self) private var app
    @Environment(Settings.self) private var settings
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        @Bindable var settings = settings
        Preview()
        Section("Themes") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Theme.all) { theme in tile(theme.name, theme.look) }
                }
                .padding(.vertical, 4)
            }
            .contentMargins(.horizontal, 16, for: .scrollContent).listRowInsets(.init())
        }
        Section {
            ForEach(settings.savedLooks) { saved in
                Button { settings.apply(saved.look) } label: {
                    HStack(spacing: 12) {
                        Miniature(look: saved.look, screen: .home).frame(width: 34, height: 48)
                        Text(saved.name)
                        Spacer()
                        if saved.look.matches(settings.look) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                .foregroundStyle(.primary)
            }
            .onDelete { settings.savedLooks.remove(atOffsets: $0); app.pruneBackdrops() }
            Button("Save This Look…", systemImage: "plus") { name = ""; naming = true }
        } header: { Text("My looks") } footer: { if !settings.savedLooks.isEmpty { Text("Swipe a look to delete it.") } }

        Section("Color") {
            ChoiceRow("Light or dark", $settings.look.mode)
            VStack(alignment: .leading, spacing: 12) {
                Text("Accent")
                Swatches(selection: $settings.look.accent, colors: Swatches.accents, followsArtwork: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Background")
                Swatches(selection: Binding(get: { settings.look.tint }, set: { settings.look.tint = $0 ?? "000000" }), colors: Swatches.tints)
            }
        }
        Section {
            link(.background, "photo", settings.look.background.name)
            link(.type, "textformat", settings.look.headings.name)
            link(.lists, "square.grid.2x2", "")
            link(.player, "play.circle", settings.look.playerArt.name)
            link(.home, "house", "")
            link(.icon, "app", "")
        }
        Section {
            Button("Reset Appearance", role: .destructive) { withAnimation { settings.apply(Theme.all[0].look) } }
        } footer: { Text("Goes back to Dusk. Your saved looks and Home layout stay.") }
        .alert("Save this look", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") {
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                settings.savedLooks.append(SavedLook(name: trimmed.isEmpty ? "My look" : trimmed, look: settings.look))
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func tile(_ name: String, _ look: Look) -> some View {
        let chosen = look.matches(settings.look)
        return Button { withAnimation(.easeInOut(duration: 0.3)) { settings.apply(look) } } label: {
            VStack(spacing: 8) {
                Miniature(look: look, screen: .home).frame(width: 84, height: 122)
                    .padding(3).overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2.5) }
                Text(name).font(.caption.weight(chosen ? .bold : .regular)).lineLimit(1).minimumScaleFactor(0.4).frame(width: 90)
            }
        }
        .buttonStyle(PressStyle()).accessibilityLabel("\(name) theme").accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func link(_ page: AppearanceScreen.Page, _ symbol: String, _ value: String) -> some View {
        NavigationLink(value: Route.appearance(page)) { Label {
            // With an empty value, LabeledContent would lose its name in VoiceOver.
            if value.isEmpty { Text(page.title) } else { LabeledContent(page.title, value: value) }
        } icon: { Image(systemName: symbol).foregroundStyle(.tint) } }
    }
}

private struct BackgroundPage: View {
    @Environment(AppModel.self) private var app
    @Environment(Settings.self) private var settings
    @State private var picked: PhotosPickerItem?

    var body: some View {
        @Bindable var settings = settings
        let look = settings.look
        Preview()
        Section {
            ForEach(Look.Background.allCases) { kind in
                Button { settings.look.background = kind } label: {
                    HStack(spacing: 14) {
                        Miniature(look: with(kind), screen: .empty).frame(width: 40, height: 40)
                        Text(kind.name)
                        Spacer()
                        if look.background == kind { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                .foregroundStyle(.primary).accessibilityAddTraits(look.background == kind ? .isSelected : [])
            }
        }
        if look.background == .photo {
            Section {
                PhotosPicker(selection: $picked, matching: .images) { Label(look.photo == nil ? "Choose a Photo" : "Choose Another Photo", systemImage: "photo.on.rectangle") }
                LabeledSlider("Blur", $settings.look.photoBlur, 0...50)
                LabeledSlider("Fade", $settings.look.photoFade, 0.2...0.9)
            } footer: { Text("Fading keeps text readable over busy photos. The copy stays on this iPhone.") }
        } else if look.background != .solid {
            Section {
                LabeledSlider("Strength", $settings.look.glow, 0.1...1)
                Toggle("Match the playing cover", isOn: $settings.look.glowMatchesArtwork)
            } footer: { Text(look.glowMatchesArtwork ? "The background picks up color from the cover that's playing." : "The background uses your accent color.") }
        }
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("Color")
                Swatches(selection: Binding(get: { settings.look.tint }, set: { settings.look.tint = $0 ?? "000000" }), colors: Swatches.tints)
            }
            Toggle("Color album pages from their covers", isOn: $settings.look.tintedPages)
        } footer: { Text("Background colors are deepened in dark mode and lightened in light mode, so text stays readable.") }
        .task(id: picked) {
            guard let data = try? await picked?.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
            app.setBackdrop(image)
        }
    }

    private func with(_ kind: Look.Background) -> Look {
        var look = settings.look
        look.background = kind
        return look
    }
}

private struct TypePage: View {
    @Environment(Settings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
        Preview()
        Section("Headings") {
            faces($settings.look.headings, sample: "Good evening")
            ChoiceRow("Weight", $settings.look.headingWeight)
        }
        Section {
            faces($settings.look.text, sample: "Songs, artists and buttons")
        } header: { Text("Everything else") } footer: { Text("Text size follows your iPhone: Settings → Accessibility → Display & Text Size.") }
    }

    private func faces(_ selection: Binding<Look.Typeface>, sample: String) -> some View {
        ForEach(Look.Typeface.allCases) { face in
            Button { selection.wrappedValue = face } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sample).font(.system(.title3, design: face.design, weight: .semibold)).fontDesign(face.design).fontWidth(face.width).lineLimit(1).minimumScaleFactor(0.7)
                        Text(face.name).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selection.wrappedValue == face { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
            }
            .foregroundStyle(.primary).accessibilityAddTraits(selection.wrappedValue == face ? .isSelected : [])
        }
    }
}

private struct ListsPage: View {
    @Environment(Settings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
        Preview()
        Section("Covers") {
            LabeledSlider("Rounded corners", $settings.look.corners, 0...2)
            Stepper("Covers per row: \(settings.look.columns)", value: $settings.look.columns, in: 1...4)
            ChoiceRow("Size on Home", $settings.look.tiles)
        }
        Section("Song lists") {
            ChoiceRow("Spacing", $settings.look.density)
            Toggle("Show covers", isOn: $settings.look.rowCovers)
            Toggle("Show song length", isOn: $settings.look.rowLengths)
        }
        Section("Music without a cover") {
            HStack(spacing: 14) {
                ForEach(Look.Stand.allCases) { stand in
                    let chosen = settings.look.stand == stand
                    Button { settings.look.stand = stand } label: {
                        VStack(spacing: 6) {
                            DrawnCover(seed: "Marigold", style: stand).aspectRatio(1, contentMode: .fit).rounded(12)
                                .padding(3).overlay { RoundedRectangle(cornerRadius: 15 * settings.look.corners, style: .continuous).strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2.5) }
                            Text(stand.name).font(.caption2.weight(chosen ? .bold : .regular)).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.7)
                        }
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel(stand.name).accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        }
        Section("Cards") { ChoiceRow("Fill", $settings.look.cards) }
    }
}

private struct PlayerPage: View {
    @Environment(Settings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
        Preview()
        Section("Artwork") { rows($settings.look.playerArt) }
        Section("Background") { rows($settings.look.playerBackground) }
        Section("Progress") {
            ForEach(Look.ProgressStyle.allCases) { style in
                Button { settings.look.progress = style } label: {
                    HStack(spacing: 16) {
                        Text(style.name).frame(width: 60, alignment: .leading)
                        ProgressTrack(style: style, fraction: 0.45).frame(height: 28)
                        Image(systemName: "checkmark").foregroundStyle(.tint).opacity(settings.look.progress == style ? 1 : 0)
                    }
                }
                .foregroundStyle(.primary).accessibilityLabel(style.name).accessibilityAddTraits(settings.look.progress == style ? .isSelected : [])
            }
        }
        Section("Controls") {
            ChoiceRow("Play button", $settings.look.playButton)
            Toggle("Center the title", isOn: $settings.look.centeredTitles)
        }
        Section { ChoiceRow("Progress", $settings.look.miniProgress) } header: { Text("Mini player") } footer: {
            Text("In the full player, swipe the artwork to change songs and double-tap it to like one.")
        }
    }

    private func rows<C: Choice>(_ selection: Binding<C>) -> some View {
        ForEach(C.allCases) { choice in
            Button { selection.wrappedValue = choice } label: {
                HStack { Text(choice.name); Spacer(); if selection.wrappedValue == choice { Image(systemName: "checkmark").foregroundStyle(.tint) } }
            }
            .foregroundStyle(.primary).accessibilityAddTraits(selection.wrappedValue == choice ? .isSelected : [])
        }
    }
}

private struct HomePage: View {
    @Environment(Settings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
        let layout = settings.layout
        Section {
            TextField("Greeting", text: $settings.layout.greeting, prompt: Text("Good evening"))
            Toggle("Show the date", isOn: $settings.layout.showsDate)
        } header: { Text("Greeting") } footer: { Text("Leave it empty to follow the time of day.") }
        Section("Style") {
            ChoiceRow("Daily mixes", $settings.layout.mixes)
            ChoiceRow("Jump back in", $settings.layout.recents)
        }
        Section {
            ForEach(layout.sections) { section in
                Toggle(section.name, isOn: Binding(get: { !settings.layout.hidden.contains(section) }, set: { shown in
                    settings.layout.hidden.removeAll { $0 == section }
                    if !shown { settings.layout.hidden.append(section) }
                }))
            }
            .onMove { from, to in
                var order = settings.layout.sections
                order.move(fromOffsets: from, toOffset: to)
                settings.layout.order = order
            }
        } header: { Text("Home sections") } footer: { Text("Touch and hold a section, then drag to reorder. Sections appear once there's music to fill them.") }
        Section {
            ForEach(HomeLayout.ExtraTab.allCases) { extra in
                let on = layout.tabs.contains(extra)
                Toggle(isOn: Binding(get: { on }, set: { $0 ? settings.layout.tabs.append(extra) : settings.layout.tabs.removeAll { $0 == extra } })) { Label(extra.name, systemImage: extra.symbol) }
                    .disabled(!on && layout.tabs.count >= HomeLayout.mostTabs)
            }
        } header: { Text("Extra tabs") } footer: { Text("Up to \(HomeLayout.mostTabs), next to Home, Library and Search.") }
        Section { Toggle("Shrink while scrolling", isOn: $settings.layout.shrinksBar) } header: { Text("Tab bar") }
        Section { ChoiceRow("Open on", $settings.layout.start) } footer: { Text("Takes effect the next time OpenEncore starts.") }
        Section { Button("Reset Home and Tabs", role: .destructive) { withAnimation { settings.layout = HomeLayout() } } }
    }
}

private struct IconPage: View {
    @Environment(Library.self) private var library
    @State private var current: String?
    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 20) {
                ForEach(AppIcon.allCases) { icon in
                    let chosen = icon.alternate == current
                    Button { choose(icon) } label: {
                        VStack(spacing: 8) {
                            Image(icon.preview).resizable().frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 16, style: .continuous))
                                .padding(4).overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2.5) }
                            Text(icon.name).font(.caption.weight(chosen ? .bold : .regular))
                        }
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("\(icon.name) icon").accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(.vertical, 10)
        } footer: { Text("Changes the icon on your Home Screen.") }
        .onAppear { current = UIApplication.shared.alternateIconName }
    }
    private func choose(_ icon: AppIcon) {
        guard icon.alternate != current else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(icon.alternate)
                current = icon.alternate
            } catch { library.report(error) }
        }
    }
}

// MARK: Pieces

private struct ChoiceRow<C: Choice>: View {
    let label: String
    @Binding var selection: C
    init(_ label: String, _ selection: Binding<C>) { (self.label, _selection) = (label, selection) }
    var body: some View {
        Picker(label, selection: $selection) { ForEach(C.allCases) { Text($0.name).tag($0) } }
    }
}

private struct LabeledSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    init(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) { (self.label, _value, self.range) = (label, value, range) }
    var body: some View {
        let percent = Int(((value - range.lowerBound) / (range.upperBound - range.lowerBound) * 100).rounded())
        VStack(alignment: .leading) {
            LabeledContent(label, value: "\(percent)%")
            Slider(value: $value, in: range) { Text(label) }.accessibilityValue("\(percent) percent")
        }
    }
}

/// Ready-made colors, then any color at all.
private struct Swatches: View {
    static let accents = [("Ember", "FF8F66"), ("Red", "FF5A52"), ("Rose", "FF7A9C"), ("Orchid", "F08CF0"), ("Violet", "B899FF"), ("Sky", "6FB8FF"), ("Lagoon", "5CD6CC"),
                          ("Mint", "6FE3B0"), ("Lime", "B9E25C"), ("Gold", "F5C96B"), ("Sand", "D9C3A0"), ("White", "F2F2F2")]
    static let tints = [("Dusk", "292545"), ("Black", "000000"), ("Graphite", "4A4A50"), ("Navy", "1F3A66"), ("Teal", "0E5A66"), ("Forest", "2A5C36"), ("Olive", "565A2A"),
                        ("Espresso", "5C3A22"), ("Wine", "6A2438"), ("Plum", "5A2A6A"), ("Peach", "FFB38A"), ("Pink", "FF9EC4")]
    @Binding var selection: String?
    let colors: [(name: String, hex: String)]
    var followsArtwork = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 8)], spacing: 10) {
            if followsArtwork {
                dot("Match artwork", chosen: selection == nil, AnyShapeStyle(AngularGradient(colors: [.orange, .pink, .purple, .blue, .teal, .green, .yellow, .orange], center: .center))) { selection = nil }
            }
            ForEach(colors, id: \.hex) { c in dot(c.name, chosen: selection == c.hex, AnyShapeStyle((RGB(hex: c.hex) ?? .black).color)) { selection = c.hex } }
            ColorPicker("Any color", selection: Binding(get: { (RGB(hex: selection) ?? .white).color }, set: { selection = RGB($0).hex }), supportsOpacity: false)
                .labelsHidden().frame(width: 40, height: 40)
        }
    }

    private func dot(_ name: String, chosen: Bool, _ fill: AnyShapeStyle, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle().fill(fill).overlay { Circle().strokeBorder(.primary.opacity(0.18), lineWidth: 1) }.padding(5)
                .overlay { if chosen { Circle().strokeBorder(.primary, lineWidth: 2.5) } }
                .frame(width: 40, height: 40).contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Home and the player side by side, as they'll look.
private struct Preview: View {
    @Environment(Settings.self) private var settings
    var body: some View {
        HStack(spacing: 18) {
            Miniature(look: settings.look, screen: .home)
            Miniature(look: settings.look, screen: .player)
        }
        .frame(height: 232).frame(maxWidth: .infinity)
        .listRowBackground(Color.clear).listRowInsets(.init(top: 0, leading: 0, bottom: 4, trailing: 0))
        .accessibilityElement().accessibilityLabel("Preview of Home and the player")
    }
}

/// A small drawing of a screen in any look, at any size.
struct Miniature: View {
    enum Screen { case home, player, empty }
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var current
    let look: Look
    let screen: Screen

    var body: some View {
        let own = look.mode.scheme ?? current
        let scheme = screen == .player && look.playerBackground != .theme ? .dark : own
        let shades = Shades(look, app.palette, scheme)
        GeometryReader { g in
            let u = min(g.size.width / 100, g.size.height / 100)
            ZStack {
                switch screen {
                case .empty: backdrop(shades, scheme)
                case .home:
                    backdrop(shades, scheme)
                    home(shades, u).padding(u * 9)
                case .player:
                    playerBackdrop(shades, scheme)
                    player(shades, u, g.size).padding(u * 9)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipShape(.rect(cornerRadius: min(u * 16, 18), style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: min(u * 16, 18), style: .continuous).strokeBorder(.primary.opacity(0.15), lineWidth: 1) }
        }
        .aspectRatio(screen == .empty ? 1 : 0.66, contentMode: .fit)
        .environment(\.colorScheme, scheme)
        .accessibilityHidden(true)
    }

    private func backdrop(_ shades: Shades, _ scheme: ColorScheme) -> some View {
        var small = look
        small.photoBlur = look.photoBlur / 5
        return BackdropFill(look: small, shades: shades, light: scheme == .light, photo: app.artwork.cached(app.backdropURL(look.photo), size: 1600))
    }

    @ViewBuilder private func playerBackdrop(_ shades: Shades, _ scheme: ColorScheme) -> some View {
        switch look.playerBackground {
        case .theme: backdrop(shades, scheme)
        case .black: Color.black
        case .colors: LinearGradient(colors: [app.palette.top.color, app.palette.bottom.color], startPoint: .top, endPoint: .bottom)
        case .blur: ZStack { Color.black; DrawnCover(seed: "Preview", style: look.stand, tone: 0.9).blur(radius: 14, opaque: true).opacity(0.6) }
        }
    }

    private func art(_ seed: String, _ side: CGFloat, _ corner: CGFloat) -> some View {
        DrawnCover(seed: seed, style: look.stand).frame(width: side, height: side).clipShape(.rect(cornerRadius: corner * look.corners, style: .continuous))
    }

    private func home(_ shades: Shades, _ u: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: u * 7) {
            Text("Evening").font(.system(size: u * 17, weight: look.headingWeight.weight(strong: true), design: look.headings.design))
                .fontDesign(look.headings.design).fontWidth(look.headings.width).lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(.primary)
            HStack(spacing: u * 5) { art("Tide", u * 38, u * 6); art("Marigold", u * 38, u * 6) }
            VStack(alignment: .leading, spacing: u * (look.density == .compact ? 3 : look.density == .regular ? 5 : 7.5)) {
                ForEach(["Lamp", "Orbit", "Ferry"], id: \.self) { name in
                    HStack(spacing: u * 5) {
                        if look.rowCovers { art(name, u * (look.density == .compact ? 9 : 12), u * 2.5) }
                        VStack(alignment: .leading, spacing: u * 2) {
                            Capsule().fill(name == "Lamp" ? shades.accent.color : Color.primary.opacity(0.75)).frame(width: u * 40, height: u * 3)
                            Capsule().fill(Color.primary.opacity(0.35)).frame(width: u * 26, height: u * 2.5)
                        }
                        Spacer(minLength: 0)
                        if look.rowLengths { Capsule().fill(Color.primary.opacity(0.35)).frame(width: u * 7, height: u * 2.5) }
                    }
                }
            }
            .padding(u * 4).background(shades.card(look.cards), in: .rect(cornerRadius: u * 6 * look.corners, style: .continuous)).padding(-u * 1)
            Spacer(minLength: 0)
        }
        .clipped()
    }

    private func player(_ shades: Shades, _ u: CGFloat, _ size: CGSize) -> some View {
        VStack(spacing: u * 6) {
            switch look.playerArt {
            case .cover: art("Preview", u * 74, u * 9).padding(.top, u * 7)
            case .circle:
                DrawnCover(seed: "Preview", style: look.stand).clipShape(.circle).padding(u * 5)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.2), lineWidth: u * 2) }
                    .overlay { Circle().trim(from: 0, to: 0.45).stroke(shades.accent.color, lineWidth: u * 2).rotationEffect(.degrees(-90)).padding(u) }
                    .frame(width: u * 74, height: u * 74).padding(.top, u * 7)
            case .cassette:
                ZStack {
                    RoundedRectangle(cornerRadius: u * 5, style: .continuous).fill(Color(white: 0.14))
                    DrawnCover(seed: "Preview", style: look.stand).frame(width: u * 70, height: u * 34).clipShape(.rect(cornerRadius: u * 2)).offset(y: -u * 4)
                    HStack(spacing: u * 12) { ForEach(0..<2) { _ in Circle().strokeBorder(Color(white: 0.9), lineWidth: u * 3).frame(width: u * 11) } }
                        .padding(.horizontal, u * 5).padding(.vertical, u * 2).background(Color(white: 0.06), in: .capsule).offset(y: -u * 3)
                }
                .frame(width: u * 80, height: u * 51).frame(height: u * 74).padding(.top, u * 7)
            case .record:
                ZStack {
                    Circle().fill(Color(white: 0.07)).overlay { Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1) }
                    Circle().strokeBorder(.white.opacity(0.1), lineWidth: 1).padding(u * 7)
                    Circle().strokeBorder(.white.opacity(0.1), lineWidth: 1).padding(u * 13)
                    DrawnCover(seed: "Preview", style: look.stand).frame(width: u * 35, height: u * 35).clipShape(.circle)
                }
                .frame(width: u * 74, height: u * 74).padding(.top, u * 7)
            case .full:
                DrawnCover(seed: "Preview", style: look.stand).frame(width: size.width, height: size.width)
                    .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .padding(-u * 9).frame(width: u * 82, height: u * 81)
            }
            VStack(alignment: look.centeredTitles ? .center : .leading, spacing: u * 2) {
                Text("Night Ferry").font(.system(size: u * 11, weight: look.headingWeight.weight(strong: true), design: look.headings.design))
                    .fontDesign(look.headings.design).fontWidth(look.headings.width).lineLimit(1).minimumScaleFactor(0.5)
                Capsule().fill(Color.primary.opacity(0.4)).frame(width: u * 30, height: u * 3)
            }
            .frame(maxWidth: .infinity, alignment: look.centeredTitles ? .center : .leading)
            ProgressTrack(style: look.progress, fraction: 0.45).frame(width: 164, height: 28).scaleEffect(u * 0.5).frame(width: u * 82, height: u * 9)
            HStack(spacing: u * 11) {
                Image(systemName: "backward.fill").font(.system(size: u * 9))
                Image(systemName: "pause.fill").font(.system(size: u * 11)).frame(width: u * 24, height: u * 24)
                    .foregroundStyle(look.playButton == .filled || look.playButton == .square ? shades.onAccent.color : Color.primary)
                    .background(look.playButton == .filled ? shades.accent.color : look.playButton == .glass ? shades.accent.color.opacity(0.3) : .clear, in: .circle)
                    .background(look.playButton == .square ? shades.accent.color : .clear, in: .rect(cornerRadius: u * 6 * look.corners, style: .continuous))
                    .overlay { if look.playButton == .outline { Circle().strokeBorder(shades.accent.color, lineWidth: max(u, 1)) } }
                Image(systemName: "forward.fill").font(.system(size: u * 9))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary).tint(shades.accent.color)
    }
}
