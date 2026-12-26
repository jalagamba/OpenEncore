import SwiftUI
import OpenEncoreCore
import XCTest
@testable import OpenEncore

/// Puts the real interface on screen over a small library, to catch screens
/// that build fine but show nothing usable.
@MainActor
final class ScreenTests: XCTestCase {
    var root: URL!
    var app: AppModel!
    var window: UIWindow!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "screens-\(UUID().uuidString)")
        app = try AppModel(data: root.appending(path: "data"))
    }
    override func tearDown() async throws {
        app.player.engine.stop()
        window?.isHidden = true
        (window, app) = (nil, nil)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    /// Two albums by two artists, with covers, plays and a playlist.
    @discardableResult
    func fill() async throws -> [Track] {
        let folder = root.appending(path: "in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let albums: [(String, String, [UIColor], [String])] = [
            ("Harbour Lights", "Juno Hale", [.systemOrange, .systemIndigo], ["Tidewater", "A Small Lamp", "Northbound", "Glasshouse"]),
            ("Slow Weather", "Marlow Pine", [.systemTeal, .systemBlue], ["Marigold", "Open Window", "Second Sleep", "Paper Boats"]),
        ]
        for (album, artist, colors, titles) in albums {
            let cover = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).pngData { c in
                c.cgContext.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors.map(\.cgColor) as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: 300, y: 300), options: [])
            }
            for (i, title) in titles.enumerated() {
                try mp3Data(title: title, artist: artist, album: album, track: i + 1, seconds: 180, cover: cover).write(to: folder.appending(path: "\(title).mp3"))
            }
        }
        app.importer.start([folder])
        await app.importer.finish()
        app.importer.dismiss()
        let tracks = try app.library.core.tracks(scope: .all, sort: .title)
        for t in tracks.prefix(5) { _ = try app.library.core.recordPlay(trackId: t.id, listenedMs: 60_000, completed: true) }
        _ = try app.library.core.addToPlaylist(id: app.library.core.createPlaylist(name: "Night Drive"), trackIds: tracks.prefix(6).map(\.id))
        return tracks
    }

    // MARK: Helpers

    func show(_ view: some View, size: DynamicTypeSize = .large, screen: CGSize? = nil) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window?.isHidden = true
        window = UIWindow(windowScene: scene)
        if let screen { window.frame = CGRect(origin: .zero, size: screen) }
        window.rootViewController = UIHostingController(rootView: view.dynamicTypeSize(size).modifier(Shared(app: app)))
        window.makeKeyAndVisible()
    }

    /// Attaches a picture to the results, and to SCREENSHOTS when that folder is given.
    @discardableResult
    func capture(_ name: String, after seconds: Double = 1) async throws -> UIImage {
        try await Task.sleep(for: .seconds(seconds))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let shot = XCTAttachment(image: image)
        (shot.name, shot.lifetime) = (name, .keepAlways)
        add(shot)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] { try image.pngData()!.write(to: URL(filePath: folder).appending(path: "\(name).png")) }
        return image
    }

    func find<V: UIView>(_ type: V.Type, in view: UIView, where matches: @escaping (V) -> Bool = { _ in true }) -> V? {
        if let v = view as? V, matches(v) { return v }
        return view.subviews.lazy.compactMap { self.find(type, in: $0, where: matches) }.first
    }

    /// The mode the interface is really drawn in.
    var style: UIUserInterfaceStyle { find(UINavigationBar.self, in: window)?.traitCollection.userInterfaceStyle ?? .unspecified }

    // MARK: Tests

    /// Automatic has to let go of a mode that was forced before it.
    func testAutomaticFollowsTheSystemAgain() async throws {
        // The scene, not the screen: the app hosting these tests has its own look.
        let system = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene).traitCollection.userInterfaceStyle
        app.settings.look.mode = system == .dark ? .light : .dark
        try show(RootView(tab: .library))
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertNotEqual(style, system)
        app.settings.look.mode = .automatic
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertEqual(style, system)
    }

    /// Adding and removing tabs must not disturb the page that's open.
    func testTabsCanChangeWhileAPageIsOpen() async throws {
        try show(RootView(tab: .library))
        try await Task.sleep(for: .seconds(0.5))
        app.settings.layout.tabs = [.artists, .liked]
        try await Task.sleep(for: .seconds(0.5))
        let bar = try XCTUnwrap(find(UITabBar.self, in: window))
        XCTAssertEqual(bar.items?.count, 5)
        app.settings.layout.tabs = []
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertEqual(find(UITabBar.self, in: window)?.items?.count, 3)
        XCTAssertNotNil(find(UINavigationBar.self, in: window))
    }

    func testSearchHasAFieldAndFindsMusic() async throws {
        try await fill()
        try show(RootView(tab: .search))
        try await capture("search-idle")
        let field = try XCTUnwrap(find(UISearchTextField.self, in: window) { $0.window != nil && !$0.isHidden && $0.bounds.width > 100 }, "The Search tab has no search field")
        field.becomeFirstResponder()
        field.insertText("juno")
        try await capture("search-results", after: 2)
    }

    func testAnEmptyLibraryInvitesYouIn() async throws {
        try show(RootView())
        try await capture("home-empty")
        app.settings.look.mode = .light
        try await capture("home-empty-light")
    }

    /// The mini player and tab bar over a page full of covers, at the top and scrolled.
    func testHomeWhileMusicPlays() async throws {
        let tracks = try await fill()
        app.player.play(tracks, startingAt: 0)
        app.player.seek(to: 70)
        for mode in [Look.Mode.dark, .light] {
            app.settings.look.mode = mode
            try show(RootView())
            try await capture("home-playing-\(mode)", after: 1.5)
            for y in [330.0, 760, 1200] {
                let page = try XCTUnwrap(find(UIScrollView.self, in: window) { $0.contentSize.height > 1000 && $0.contentSize.width < 500 }, "Home doesn't scroll")
                page.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await capture("home-playing-\(mode)-\(Int(y))", after: 0.6)
            }
        }
        // The other ways to lay it out.
        app.settings.layout.mixes = .square
        app.settings.layout.recents = .list
        app.settings.look.miniProgress = .line
        try show(RootView())
        try await capture("home-list")
        app.settings.layout.recents = .covers
        app.settings.look.stand = .levels
        try show(RootView(tab: .library))
        try await capture("library-playing")
    }

    func testSoundScreen() async throws {
        app.settings.crossfade = 6
        app.settings.playback.speed = 1.25
        app.settings.playback.room = .hall
        try show(NavigationStack { PlaybackScreen() }, screen: CGSize(width: 402, height: 2000))
        try await capture("sound")
        app.settings.look.mode = .light
        try show(NavigationStack { PlaybackScreen() }, size: .accessibility3)
        try await capture("sound-large-text")
        try show(NavigationStack { EqualizerScreen() })
        try await capture("equalizer")
    }

    /// Each way of drawing the artwork, progress and play button.
    func testPlayerOptions() async throws {
        app.player.play(try await fill(), startingAt: 0)
        app.player.seek(to: 70)
        let buttons = Look.PlayButtonStyle.allCases, bars = Look.ProgressStyle.allCases
        for (i, art) in Look.PlayerArt.allCases.enumerated() {
            app.settings.look.playerArt = art
            app.settings.look.playButton = buttons[i % buttons.count]
            app.settings.look.progress = bars[i % bars.count]
            try show(NowPlayingScreen { _ in })
            try await capture("player-\(art)")
        }
    }

    /// Every theme on the two screens it changes most.
    func testThemes() async throws {
        let tracks = try await fill()
        app.player.play(tracks, startingAt: 0)
        app.player.seek(to: 70)
        var pages: Set<Data> = []
        for theme in Theme.all {
            app.settings.apply(theme.look)
            try show(RootView())
            let page = try await capture("theme-\(theme.name)-home")
            pages.insert(page.pngData()!)
            XCTAssertEqual(style, theme.look.mode == .light ? .light : .dark, "\(theme.name) has the wrong mode")
            try show(NowPlayingScreen { _ in })
            try await capture("theme-\(theme.name)-player")
        }
        XCTAssertEqual(pages.count, Theme.all.count)
    }

    func testAppearancePages() async throws {
        try await fill()
        app.settings.savedLooks = [SavedLook(name: "Late trains", look: Theme.all[6].look)]
        let pages: [(String, AppearanceScreen.Page)] = [("main", .main), ("background", .background), ("type", .type), ("lists", .lists), ("player", .player), ("home", .home), ("icon", .icon)]
        for (name, page) in pages {
            try show(NavigationStack { AppearanceScreen(page: page) })
            try await capture("appearance-\(name)")
        }
        app.settings.apply(Theme.all.first { $0.name == "Daybreak" }!.look)
        try show(NavigationStack { AppearanceScreen(page: .main) })
        try await capture("appearance-main-light")
        for icon in AppIcon.allCases { XCTAssertNotNil(UIImage(named: icon.preview), icon.name) }
    }

    func testPhotoBackgroundIsStoredAndCleanedUp() async throws {
        try await fill()
        func photo(_ color: UIColor) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1600)).image { c in
                color.setFill(); c.fill(CGRect(x: 0, y: 0, width: 900, height: 1600))
                UIColor.systemYellow.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 150, y: 250, width: 600, height: 600))
            }
        }
        app.setBackdrop(photo(.systemPurple))
        let first = try XCTUnwrap(app.backdropURL(app.settings.look.photo))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        app.settings.savedLooks = [SavedLook(name: "Keeps it", look: app.settings.look)]
        try show(RootView())
        try await capture("photo-home")
        app.setBackdrop(photo(.systemGreen))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "a saved look still uses it")
        app.settings.savedLooks = []
        app.pruneBackdrops()
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    }

    /// The typeface choice reaches UIKit's titles too, including bars already on screen.
    func testHeadingFontReachesNavigationTitles() async throws {
        try show(RootView(tab: .library))
        try await Task.sleep(for: .seconds(0.6))
        app.settings.look.headings = .mono
        try await Task.sleep(for: .seconds(0.6))
        let bar = try XCTUnwrap(find(UINavigationBar.self, in: window))
        let font = try XCTUnwrap(bar.largeTitleTextAttributes?[.font] as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), font.fontName)
        try await capture("library-mono-title", after: 0.3)
    }

    func testLibraryAlbumArtistAndPlaylist() async throws {
        let tracks = try await fill()
        for mode in [Look.Mode.dark, .light] {
            app.settings.look.mode = mode
            try show(RootView(tab: .library))
            try await capture("library-\(mode)")
            try show(NavigationStack { RouteView(route: .album(tracks[0].albumStub!)) })
            try await capture("album-\(mode)")
            try show(NavigationStack { RouteView(route: .artist(tracks[0].artistStub!)) })
            try await capture("artist-\(mode)")
            try show(NavigationStack { RouteView(route: .tracks(title: "All tracks", scope: .all)) })
            try await capture("tracks-\(mode)")
        }
        try show(NavigationStack { SettingsScreen() })
        try await capture("settings-light")
    }

    func testSmallestiPhoneAndLargestText() async throws {
        let se = CGSize(width: 375, height: 667)
        app.player.play(try await fill(), startingAt: 0)
        for art in Look.PlayerArt.allCases {
            app.settings.look.playerArt = art
            try show(NowPlayingScreen { _ in }, screen: se)
            try await capture("player-small-\(art)")
        }
        app.settings.look.playerArt = .cover
        try show(NowPlayingScreen { _ in }, size: .accessibility3)
        try await capture("player-large-text")
        try show(RootView(), size: .accessibility3)
        try await capture("home-large-text")
        try show(NavigationStack { AppearanceScreen(page: .main) }, size: .accessibility3)
        try await capture("appearance-large-text")
        try show(NavigationStack { AppearanceScreen(page: .lists) }, screen: se)
        try await capture("appearance-small")
    }
}
