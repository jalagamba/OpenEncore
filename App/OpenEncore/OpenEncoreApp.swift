import SwiftUI
import UIKit
import OpenEncoreCore

/// Everything the screens share, built once at launch.
@MainActor @Observable
final class AppModel {
    let library: Library
    let settings: Settings
    let artwork = ArtworkStore()
    let player: Player
    let importer: Importer
    /// The colors of the cover that's playing.
    var palette = Palette.dusk

    /// Tests pass their own folder.
    init(data: URL = .applicationSupportDirectory.appending(path: "OpenEncore", directoryHint: .isDirectory)) throws {
        library = try Library(dataURL: data)
        settings = Settings(core: library.core)
        player = Player(library: library, settings: settings, artwork: artwork)
        importer = Importer(library: library, settings: settings)
    }

    func shades(_ scheme: ColorScheme) -> Shades { Shades(settings.look, palette, scheme) }

    // MARK: Background photo

    private var backdrops: URL { library.dataURL.appending(path: "Backdrops", directoryHint: .isDirectory) }
    func backdropURL(_ name: String?) -> URL? { name.map { backdrops.appending(path: $0) } }

    func setBackdrop(_ image: UIImage) {
        let name = "\(UUID().uuidString).jpg"
        do {
            try FileManager.default.createDirectory(at: backdrops, withIntermediateDirectories: true)
            try image.jpeg(side: 1600).write(to: backdrops.appending(path: name))
        } catch { return library.report(error) }
        settings.look.photo = name
        settings.look.background = .photo
        pruneBackdrops()
    }

    /// Deletes photos that neither the current look nor a saved one uses.
    func pruneBackdrops() {
        let used = Set(([settings.look] + settings.savedLooks.map(\.look)).compactMap(\.photo))
        for file in (try? FileManager.default.contentsOfDirectory(at: backdrops, includingPropertiesForKeys: nil)) ?? [] where !used.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

@main
struct OpenEncoreApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var launch = Result { try AppModel() }

    var body: some Scene {
        WindowGroup {
            switch launch {
            case .success(let app):
                RootView()
                    .modifier(Shared(app: app))
                    .onOpenURL { app.importer.start([$0], removeInbox: true) }
                    .onChange(of: phase) { if phase != .active { app.player.savePosition() } }
            case .failure(let error):
                ContentUnavailableView {
                    Label("OpenEncore couldn't open your library", systemImage: "externaldrive.badge.exclamationmark")
                } description: { Text(error.friendly) } actions: {
                    Button("Try again") { launch = Result { try AppModel() } }.buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct RootView: View {
    enum Tab: Hashable { case home, library, search, extra(HomeLayout.ExtraTab) }

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Importer.self) private var importer
    @State private var tab: Tab?
    @State private var showPlayer = false
    @State private var paths: [Tab: [Route]] = [:]
    @Namespace private var playerSpace

    /// Opens on `tab`, or on the one chosen in Appearance.
    init(tab: Tab? = nil) { _tab = State(initialValue: tab) }

    private var selected: Tab { tab ?? (app.settings.layout.start == .library ? .library : app.settings.layout.start == .search ? .search : .home) }

    var body: some View {
        TabView(selection: Binding(get: { selected }, set: { tab = $0 })) {
            SwiftUI.Tab("Home", systemImage: "house.fill", value: Tab.home) { stack(.home) { HomeScreen() } }
            SwiftUI.Tab("Library", systemImage: "square.stack.fill", value: Tab.library) { stack(.library) { LibraryScreen() } }
            ForEach(app.settings.layout.tabs) { extra in
                SwiftUI.Tab(extra == .liked ? "Liked" : extra.name, systemImage: extra.symbol, value: Tab.extra(extra)) {
                    stack(.extra(extra)) {
                        switch extra {
                        case .playlists: PlaylistsScreen()
                        case .albums: AlbumsScreen()
                        case .artists: ArtistsScreen()
                        case .liked: TracksScreen(title: "Liked songs", scope: .liked)
                        }
                    }
                }
            }
            SwiftUI.Tab("Search", systemImage: "magnifyingglass", value: Tab.search, role: .search) { stack(.search) { SearchScreen() } }
        }
        .tabBarMinimizeBehavior(app.settings.layout.shrinksBar ? .onScrollDown : .never)
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer { showPlayer = true }.matchedTransitionSource(id: "player", in: playerSpace)
        }
        .fullScreenCover(isPresented: $showPlayer) {
            NowPlayingScreen { route in
                showPlayer = false
                open(route)
            }
            .modifier(SheetHost())
            .overlay(alignment: .top) { ToastView() }
            .navigationTransition(.zoom(sourceID: "player", in: playerSpace))
        }
        .environment(\.openRoute) { open($0) }
        .modifier(SheetHost())
        .sheet(isPresented: Binding(get: { importer.report != nil }, set: { if !$0 { importer.dismiss() } })) { ImportSheet() }
        .overlay(alignment: .top) { ToastView() }
        .task { if ProcessInfo.processInfo.arguments.contains("-openPlayer") { showPlayer = player.current != nil } }
        .task(id: player.current?.artwork) {
            let palette = await app.artwork.palette(app.library.artworkURL(player.current?.artwork)) ?? .dusk
            withAnimation(.easeInOut(duration: 0.8)) { app.palette = palette }
        }
        .onChange(of: app.settings.layout.tabs) { _, tabs in if case .extra(let shown) = tab, !tabs.contains(shown) { tab = .home } }
    }

    private func open(_ route: Route) { paths[selected, default: []].append(route) }

    private func stack(_ tab: Tab, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack(path: Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })) {
            content().navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .overlay { BottomFade() }
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .album(let album): AlbumScreen(album: album)
        case .artist(let artist): ArtistScreen(artist: artist)
        case .playlist(let playlist): PlaylistScreen(playlist: playlist)
        case .collection(let id): CollectionScreen(id: id)
        case .mix(let mix): MixScreen(mix: mix)
        case .tracks(let title, let scope): TracksScreen(title: title, scope: scope)
        case .sorted(let title, let sort): TracksScreen(title: title, scope: .all, sort: sort)
        case .albums: AlbumsScreen()
        case .artists: ArtistsScreen()
        case .playlists: PlaylistsScreen()
        case .genres: GenresScreen()
        case .collections: CollectionsScreen()
        case .duplicates: DuplicatesScreen()
        case .settings: SettingsScreen()
        case .playback: PlaybackScreen()
        case .appearance(let page): AppearanceScreen(page: page)
        }
    }
}
