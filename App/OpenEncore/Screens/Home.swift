import SwiftUI
import OpenEncoreCore

struct HomeScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var local: Local?
    @State private var showImport = false

    struct Local: Sendable {
        var recent: [Track], mixes: [Mix], picks: [Track], albums: [Album], genres: [Genre], often: [Track], added: [Track], artists: [Artist], isEmpty: Bool

        init(_ core: Core) throws {
            let all = try core.tracks(scope: .all, sort: .mostPlayed)
            isEmpty = all.isEmpty
            recent = try core.recentlyPlayed(limit: 20)
            mixes = try core.dailyMixes()
            picks = try core.recommendations(limit: 16)
            albums = try core.favoriteAlbums(limit: 16)
            genres = try core.genres()
            often = Array(all.prefix(5).filter { $0.playCount > 1 })
            // One card for each album, newest first.
            var seen: Set<String> = []
            added = Array(all.sorted { $0.addedAt > $1.addedAt }.filter { seen.insert($0.albumId.isEmpty ? $0.id : $0.albumId).inserted }.prefix(16))
            let plays = all.reduce(into: [String: Int]()) { $0[$1.artistId, default: 0] += Int($1.playCount) }
            artists = Array(try core.artists().sorted { plays[$0.id, default: 0] > plays[$1.id, default: 0] }.prefix(16))
        }
    }

    private var greeting: String {
        let own = app.settings.layout.greeting.trimmingCharacters(in: .whitespaces)
        if !own.isEmpty { return own }
        return switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Late night"
        }
    }

    var body: some View {
        let layout = app.settings.layout
        ScrollView {
            LazyVStack(spacing: 32) {
                if let local {
                    if local.isEmpty { welcome } else {
                        ForEach(layout.sections.filter { !layout.hidden.contains($0) }) { shelf($0, local) }
                    }
                }
            }
            .padding(.top, 14).padding(.bottom, 28)
        }
        .scrollEdgeEffectHidden(true, for: .top)
        // Fades the page itself out below the greeting, whatever the background is.
        .mask {
            GeometryReader { g in
                let bar = g.safeAreaInsets.top
                VStack(spacing: 0) {
                    Color.clear.frame(height: max(bar - 8, 0))
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                    Color.black
                }
                .ignoresSafeArea()
            }
        }
        .background { Backdrop() }
        .navigationTitle(greeting)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            // Stands in for the title. Removing it instead makes the pages opened from here lose the heading typeface.
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            // Beside the settings button, and still there after scrolling.
            ToolbarItem(placement: .topBarLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    if layout.showsDate { Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                    Text(greeting).heading(.title, strong: true).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                }
                .fixedSize(horizontal: greeting.count < 18, vertical: true).dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) { NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }.tint(.primary).accessibilityLabel("Settings") }
        }
        .task(id: library.revision) { local = try? await library.read { try Local($0) } }
        .modifier(ImportPicker(isPresented: $showImport))
    }

    private var columns: [GridItem] { typeSize.isAccessibilitySize ? [GridItem()] : [GridItem(spacing: 10), GridItem()] }

    /// Sections with nothing in them yet stay out of the way.
    @ViewBuilder private func shelf(_ section: HomeLayout.Section, _ local: Local) -> some View {
        let scale = app.settings.look.tiles.scale, layout = app.settings.layout
        switch section {
        case .shortcuts: shortcuts
        case .recent where !local.recent.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name)
                recents(local.recent, layout.recents, scale)
            }
        case .mixes where !local.mixes.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name)
                Shelf {
                    ForEach(local.mixes) { mix in
                        NavigationLink(value: Route.mix(mix)) {
                            if layout.mixes == .wide { WideMix(mix: mix, scale: scale) } else { MixCard(mix: mix, side: 216 * scale) }
                        }
                        .buttonStyle(PressStyle())
                        .overlay(alignment: .bottomTrailing) {
                            Button { player.play(mix.tracks) } label: {
                                Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.black).frame(width: 44, height: 44).background(.white, in: .circle)
                            }
                            .buttonStyle(PressStyle()).padding(12).accessibilityLabel("Play \(mix.title)")
                        }
                    }
                }
            }
        case .often where !local.often.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, route: .sorted(title: "Most played", sort: .mostPlayed))
                VStack(spacing: 0) {
                    ForEach(Array(local.often.enumerated()), id: \.element.id) { i, t in
                        Button { player.play(local.often, startingAt: i) } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").heading(.title3, strong: true).monospacedDigit().foregroundStyle(.tint).frame(minWidth: 24)
                                line(t)
                                Text(t.playCount.counted("play")).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8).contentShape(.rect)
                        }
                        .buttonStyle(PressStyle()).contextMenu { TrackMenu(track: t) }
                    }
                }
                .padding(.vertical, 6).card(20).padding(.horizontal, 20)
            }
        case .added where !local.added.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, route: .sorted(title: "Recently added", sort: .recentlyAdded))
                Shelf {
                    ForEach(local.added) { t in
                        if let album = t.albumStub { AlbumCard(album: album) } else { trackCard(t, scale) { player.play([t]) } }
                    }
                }
            }
        case .picks where !local.picks.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, subtitle: "From your library")
                Shelf { ForEach(Array(local.picks.enumerated()), id: \.element.id) { i, t in trackCard(t, scale) { player.play(local.picks, startingAt: i) } } }
            }
        case .artists where !local.artists.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, route: .artists)
                Shelf {
                    ForEach(local.artists) { a in
                        NavigationLink(value: Route.artist(a)) {
                            VStack(spacing: 8) {
                                Cover(a.artwork, seed: a.name, size: 104 * scale, corner: 0).clipShape(.circle)
                                Text(a.name).font(.footnote.weight(.semibold)).lineLimit(1)
                            }
                            .frame(width: 104 * scale)
                        }
                        .buttonStyle(PressStyle())
                    }
                }
            }
        case .albums where !local.albums.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, route: .albums)
                Shelf { ForEach(local.albums) { AlbumCard(album: $0) } }
            }
        case .genres where !local.genres.isEmpty:
            VStack(spacing: 12) {
                SectionHeader(title: section.name, route: .genres)
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(local.genres.prefix(6)) { g in
                        NavigationLink(value: Route.tracks(title: g.name, scope: .genre(name: g.name))) { GenreTile(genre: g) }.buttonStyle(PressStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        default: EmptyView()
        }
    }

    // MARK: Pieces

    private var shortcuts: some View {
        LazyVGrid(columns: Array(repeating: GridItem(spacing: 10), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 10) {
            Button {
                guard let all = try? library.core.tracks(scope: .all, sort: .natural) else { return }
                player.play(all, shuffle: true)
            } label: { shortcut("Shuffle", "shuffle") }.accessibilityLabel("Shuffle everything")
            NavigationLink(value: Route.tracks(title: "Liked songs", scope: .liked)) { shortcut("Liked", "heart.fill") }
            NavigationLink(value: Route.sorted(title: "Recently added", sort: .recentlyAdded)) { shortcut("Newest", "sparkles") }
            NavigationLink(value: Route.sorted(title: "Most played", sort: .mostPlayed)) { shortcut("Top songs", "chart.bar.fill") }
        }
        .buttonStyle(PressStyle()).padding(.horizontal, 20)
    }

    private func shortcut(_ name: String, _ symbol: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.tint).frame(height: 26)
            Text(name).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 13).padding(.horizontal, 4).card(18).contentShape(.rect)
    }

    @ViewBuilder private func recents(_ tracks: [Track], _ style: HomeLayout.Recents, _ scale: Double) -> some View {
        switch style {
        case .tiles:
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(tracks.prefix(6).enumerated()), id: \.element.id) { i, t in
                    Button { player.play(tracks, startingAt: i) } label: {
                        HStack(spacing: 10) {
                            Cover(t, size: 56, corner: 0)
                            Text(t.title).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if player.current?.id == t.id { PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.tint).padding(.trailing, 10) }
                        }
                        .card(14)
                    }
                    .buttonStyle(PressStyle()).contextMenu { TrackMenu(track: t) }
                }
            }
            .padding(.horizontal, 20)
        case .covers:
            Shelf { ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in trackCard(t, scale) { player.play(tracks, startingAt: i) } } }
        case .list:
            VStack(spacing: 0) {
                ForEach(Array(tracks.prefix(5).enumerated()), id: \.element.id) { i, t in
                    Button { player.play(tracks, startingAt: i) } label: { line(t).padding(.horizontal, 14).padding(.vertical, 8).contentShape(.rect) }
                        .buttonStyle(PressStyle()).contextMenu { TrackMenu(track: t) }
                }
            }
            .padding(.vertical, 6).card(20).padding(.horizontal, 20)
        }
    }

    private func line(_ t: Track) -> some View {
        HStack(spacing: 12) {
            Cover(t, size: 44, corner: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if player.current?.id == t.id { PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.tint) }
        }
    }

    private func trackCard(_ t: Track, _ scale: Double, play: @escaping () -> Void) -> some View {
        Button(action: play) { Card(title: t.title, subtitle: t.artist, width: 148 * scale) { Cover(t, size: 148 * scale, corner: 14) } }
            .buttonStyle(PressStyle()).contextMenu { TrackMenu(track: t) }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            DrawnCover(seed: "OpenEncore", style: app.settings.look.stand, tone: 0.72).frame(height: 190).rounded(24).accessibilityHidden(true)
            Text("Add your own music.").heading(.title, strong: true)
            Text("Bring in songs from Files, iCloud Drive or AirDrop. They're copied onto this iPhone and never need a connection.").foregroundStyle(.secondary)
            ImportMenu(showPicker: $showImport) { Label("Import Music", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 34) }.prominent()
            NavigationLink(value: Route.appearance(.main)) { Label("Choose a Look", systemImage: "paintpalette").font(.headline).frame(maxWidth: .infinity, minHeight: 34) }.buttonStyle(.glass)
        }
        .padding(.horizontal, 20)
    }
}

extension Mix {
    /// Different covers from the mix, in order.
    func covers(_ count: Int) -> [Track] {
        var seen: Set<String> = []
        return Array(tracks.filter { seen.insert($0.artwork ?? "\($0.album)/\($0.artist)").inserted }.prefix(count))
    }
    /// The first few artists in it.
    var who: String {
        var seen: Set<String> = []
        return tracks.map(\.artist).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(3).joined(separator: ", ")
    }
}

/// A mix as a wide card: its first cover blurred behind a fan of three.
struct WideMix: View {
    let mix: Mix
    let scale: Double

    var body: some View {
        let covers = mix.covers(3), size = CGSize(width: 312 * scale, height: 176 * scale), side = 104 * scale
        ZStack(alignment: .topLeading) {
            Color.clear.overlay {
                Group { if let first = covers.first { Cover(first, size: size.width, corner: 0) } else { Cover(nil, seed: mix.title, size: size.width, corner: 0) } }
                    .blur(radius: 34, opaque: true).saturation(1.3)
            }
            .clipped().allowsHitTesting(false)
            // White text stays legible over any cover.
            LinearGradient(colors: [.black.opacity(0.62), .black.opacity(0.32)], startPoint: .leading, endPoint: .trailing)
            ZStack {
                ForEach(Array(covers.enumerated().reversed()), id: \.offset) { i, t in
                    Cover(t, size: side * (1 - Double(i) * 0.12), corner: 12)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                        .rotationEffect(.degrees(Double(i) * 9)).offset(x: Double(i) * side * 0.2, y: Double(i) * 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 18).padding(.trailing, covers.count > 1 ? 50 * scale : 20)
            VStack(alignment: .leading, spacing: 3) {
                Spacer(minLength: 0)
                Text(mix.title).heading(.title2, strong: true).lineLimit(2)
                Text(mix.who).font(.caption).opacity(0.85).lineLimit(1)
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 5)
            .padding(16).padding(.trailing, 52)
        }
        .frame(width: size.width, height: size.height).rounded(24).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct MixCard: View {
    let mix: Mix
    let side: CGFloat
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Mosaic(artworks: mix.covers(4).compactMap(\.artwork), seed: mix.title, size: side, corner: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(mix.title).heading(.title2, strong: true).lineLimit(2)
                Text(mix.who).font(.caption).opacity(0.8).lineLimit(2)
            }
            .foregroundStyle(.white).padding(14).padding(.trailing, 46)
        }
        .frame(width: side, height: side).rounded(20)
        .accessibilityElement(children: .combine)
    }
}

/// A genre in its own color, with a cover tucked into the corner.
struct GenreTile: View {
    let genre: Genre
    var body: some View {
        let hue = DrawnCover.hue(genre.name.lowercased())
        VStack(alignment: .leading, spacing: 2) {
            Text(genre.name).font(.headline).lineLimit(2)
            Text(genre.trackCount.counted("track")).font(.caption).opacity(0.85)
        }
        .foregroundStyle(.white).padding(14).padding(.trailing, 56)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.62, brightness: 0.56), Color(hue: (hue + 0.07).truncatingRemainder(dividingBy: 1), saturation: 0.72, brightness: 0.34)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .overlay(alignment: .bottomTrailing) {
            Cover(genre.artwork, seed: genre.name, size: 62, corner: 8).shadow(color: .black.opacity(0.35), radius: 6).rotationEffect(.degrees(18)).offset(x: 12, y: 10)
        }
        .rounded(18)
        .accessibilityElement(children: .combine)
    }
}
