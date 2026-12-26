import SwiftUI
import OpenEncoreCore

/// The shared layout for albums, playlists and mixes: a full-bleed cover that
/// dissolves into its own colors, then the tracks.
struct Immersive<Art: View, Actions: View, Rows: View>: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    let title: String
    let eyebrow: String
    let detail: String
    let artwork: String?
    var artist: Artist?
    @ViewBuilder let art: Art
    @ViewBuilder let actions: Actions
    @ViewBuilder let rows: Rows
    @State private var palette = Palette.dusk

    private var tinted: Bool { app.settings.look.tintedPages }
    private var shades: Shades { app.shades(scheme) }
    /// The page takes the cover's color unless one was chosen.
    private var accent: RGB { app.settings.look.accent == nil ? palette.accent.readable(on: tinted ? palette.page(scheme)[0] : shades.base) : shades.accent }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    Color.clear.aspectRatio(0.92, contentMode: .fit).overlay { art.scaledToFill() }.clipped()
                        .mask(LinearGradient(stops: [.init(color: .black, location: scheme == .dark ? 0.55 : 0.4), .init(color: .clear, location: scheme == .dark ? 1 : 0.88)], startPoint: .top, endPoint: .bottom))
                        .visualEffect { content, proxy in
                            // Stretches when pulled down.
                            let pull = max(proxy.frame(in: .scrollView).minY, 0)
                            return content.scaleEffect(1 + pull / max(proxy.size.height, 1), anchor: .bottom)
                        }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(eyebrow.uppercased()).font(.caption.weight(.semibold)).kerning(1.4).foregroundStyle(accent.color)
                        Text(title).heading(.largeTitle, strong: true).lineLimit(typeSize.isAccessibilitySize ? 6 : 3).minimumScaleFactor(0.7)
                        if let artist {
                            NavigationLink(value: Route.artist(artist)) {
                                HStack(spacing: 4) { Text(artist.name); Image(systemName: "chevron.right").font(.caption.bold()) }
                            }
                            .buttonStyle(.plain).font(.headline)
                        }
                        if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.primary.opacity(0.75)) }
                    }
                    .padding(.horizontal, 20)
                    .shadow(color: scheme == .dark ? .black.opacity(0.4) : .clear, radius: 8)
                }
                actions.padding(.horizontal, 20).padding(.vertical, 18)
                LazyVStack(spacing: 10) { rows }.padding(.horizontal, 20).padding(.bottom, 32)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background { if tinted { LinearGradient(colors: palette.page(scheme).map(\.color), startPoint: .top, endPoint: .bottom).ignoresSafeArea() } else { Backdrop(0.6) } }
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: artwork) {
            let found = await app.artwork.palette(app.library.artworkURL(artwork)) ?? .dusk
            withAnimation(.easeOut(duration: 0.5)) { palette = found }
        }
        .tint(accent.color)
        .environment(\.onAccent, RGB.black.contrast(accent) > RGB.white.contrast(accent) ? .black : .white)
    }
}

/// Play, shuffle and more, as one piece of glass.
struct PlayActions<Extra: View>: View {
    @Environment(Player.self) private var player
    let tracks: [Track]
    @ViewBuilder let extra: Extra

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button { player.play(tracks, startingAt: 0, shuffle: false) } label: {
                    Label("Play", systemImage: "play.fill").font(.headline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 32)
                }
                .prominent()
                Button { player.play(tracks, shuffle: true) } label: {
                    Label("Shuffle", systemImage: "shuffle").font(.headline).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glass)
                extra
            }
        }
        .disabled(tracks.isEmpty)
        .sensoryFeedback(.impact(weight: .light), trigger: player.currentEntryID)
    }
}

struct GlassIcon: View {
    let label: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.headline).frame(width: 26, height: 32).contentTransition(.symbolEffect(.replace)) }
            .buttonStyle(.glass).accessibilityLabel(label)
    }
}

struct GroupMenu: View {
    @Environment(Player.self) private var player
    @Environment(\.present) private var present
    let tracks: [Track]

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(tracks) }
        Button("Add to Queue", systemImage: "text.append") { player.addToQueue(tracks) }
        Button("Add to Playlist…", systemImage: "text.badge.plus") { present(.addToPlaylist(tracks)) }
    }
}

struct AlbumScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State var album: Album
    @State private var tracks: [Track] = []

    var body: some View {
        let shown = tracks.first?.artwork ?? album.artwork
        Immersive(title: album.title, eyebrow: "Album", detail: detail, artwork: shown,
                  artist: album.artistId.isEmpty ? nil : Artist(id: album.artistId, name: album.artist, artwork: nil, trackCount: 0, saved: false)) {
            Cover(shown, seed: album.title, corner: 0)
        } actions: {
            PlayActions(tracks: tracks) {
                GlassIcon(label: album.saved ? "Remove from favorites" : "Save to favorites", symbol: album.saved ? "heart.fill" : "heart") {
                    album.saved.toggle()
                    library.edit { try $0.setAlbumSaved(albumId: album.id, saved: album.saved) }
                }
                .sensoryFeedback(.success, trigger: album.saved) { $1 }
            }
        } rows: {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                TrackRow(track: track, leading: .number(Int(track.trackNo ?? UInt32(i + 1)))) { player.play(tracks, startingAt: i) }
            }
        }
        .toolbar { Menu { GroupMenu(tracks: tracks); CollectionMenu(kind: .album, refID: album.id) } label: { Image(systemName: "ellipsis") }.accessibilityLabel("More") }
        .task(id: library.revision) {
            let id = album.id
            tracks = (try? await library.read { try $0.tracks(scope: .album(id: id), sort: .natural) }) ?? tracks
            if let known = try? await library.read({ try $0.albums().first { $0.id == id } }) { album = known }
        }
    }

    private var detail: String { [album.year.map(String.init), tracks.isEmpty ? nil : tracks.lengthLabel].compactMap(\.self).joined(separator: " · ") }
}

struct PlaylistScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State var playlist: Playlist
    @State private var tracks: [Track] = []
    @State private var editing = false
    @State private var renaming = false
    @State private var deleting = false
    @State private var name = ""

    private var arts: [String] {
        var seen = Set<String>()
        return tracks.compactMap(\.artwork).filter { seen.insert($0).inserted }.prefix(4).map(\.self)
    }

    var body: some View {
        Immersive(title: playlist.name, eyebrow: "Playlist", detail: tracks.isEmpty ? "" : tracks.lengthLabel, artwork: arts.first) {
            Mosaic(artworks: arts, seed: playlist.name, corner: 0)
        } actions: {
            PlayActions(tracks: tracks) { EmptyView() }
        } rows: {
            if tracks.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "music.note.list", description: Text("Use “Add to Playlist” from any track's menu."))
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, track in
                TrackRow(track: track, playlistID: playlist.id, onRemove: { remove(track) }) { player.play(tracks, startingAt: i) }
            }
        }
        .toolbar {
            Menu {
                GroupMenu(tracks: tracks)
                CollectionMenu(kind: .playlist, refID: playlist.id)
                Section {
                    Button("Reorder and Remove…", systemImage: "arrow.up.arrow.down") { editing = true }.disabled(tracks.isEmpty)
                    Button("Rename…", systemImage: "pencil") { name = playlist.name; renaming = true }
                    Button("Delete Playlist", systemImage: "trash", role: .destructive) { deleting = true }
                }
            } label: { Image(systemName: "ellipsis") }.accessibilityLabel("More")
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Save") {
                if library.edit({ try $0.renamePlaylist(id: playlist.id, name: name) }) != nil { playlist.name = name.trimmingCharacters(in: .whitespaces) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(playlist.name)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                if library.edit({ try $0.deletePlaylist(id: playlist.id) }) != nil { dismiss() }
            }
        } message: { Text("The tracks stay in your library.") }
        .sheet(isPresented: $editing) { ReorderSheet(playlist: playlist, tracks: tracks) }
        .task(id: library.revision) { await load() }
    }

    private func load() async {
        let id = playlist.id
        tracks = (try? await library.read { try $0.tracks(scope: .playlist(id: id), sort: .natural) }) ?? tracks
    }
    private func remove(_ track: Track) {
        let ids = tracks.filter { $0.id != track.id }.map(\.id)
        library.edit { try $0.setPlaylistTracks(id: playlist.id, trackIds: ids) }
    }
}

struct ReorderSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    @State var tracks: [Track]

    var body: some View {
        NavigationStack {
            List {
                ForEach(tracks) { t in
                    HStack(spacing: 12) {
                        Cover(t, size: 40, corner: 7)
                        VStack(alignment: .leading) { Text(t.title).lineLimit(1); Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                .onMove { tracks.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { tracks.remove(atOffsets: $0) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(playlist.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        library.edit { try $0.setPlaylistTracks(id: playlist.id, trackIds: tracks.map(\.id)) }
                        dismiss()
                    }
                }
            }
        }
    }
}

struct MixScreen: View {
    @Environment(Player.self) private var player
    let mix: Mix
    var body: some View {
        let arts = Array(NSOrderedSet(array: mix.tracks.compactMap(\.artwork)).array.compactMap { $0 as? String }.prefix(4))
        Immersive(title: mix.title, eyebrow: "Daily mix", detail: "\(mix.subtitle)\n\(mix.tracks.lengthLabel)", artwork: arts.first) {
            Mosaic(artworks: arts, seed: mix.title, corner: 0)
        } actions: { PlayActions(tracks: mix.tracks) { EmptyView() } } rows: {
            ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { player.play(mix.tracks, startingAt: i) } }
        }
        .toolbar { Menu { GroupMenu(tracks: mix.tracks) } label: { Image(systemName: "ellipsis") }.accessibilityLabel("More") }
    }
}

struct ArtistScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State var artist: Artist
    @State private var tracks: [Track] = []
    @State private var albums: [Album] = []
    @State private var showAll = false

    var body: some View {
        let art = artist.artwork ?? albums.first?.artwork ?? tracks.first?.artwork
        Immersive(title: artist.name, eyebrow: "Artist", detail: "", artwork: art) { Cover(art, seed: artist.name, corner: 0) } actions: {
            PlayActions(tracks: tracks) {
                GlassIcon(label: artist.saved ? "Unfollow" : "Follow", symbol: artist.saved ? "heart.fill" : "heart") {
                    artist.saved.toggle()
                    library.edit { try $0.setArtistSaved(artistId: artist.id, saved: artist.saved) }
                }
            }
        } rows: {
            if !tracks.isEmpty {
                Text("Tracks").heading(.title2).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(Array(tracks.prefix(showAll ? tracks.count : 6).enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { player.play(tracks, startingAt: i) } }
                if tracks.count > 6, !showAll { Button("Show all \(tracks.count)") { withAnimation { showAll = true } }.buttonStyle(.glass) }
            }
            if !albums.isEmpty {
                Text("Albums").heading(.title2).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 14)
                CoverGrid { ForEach(albums) { AlbumCard(album: $0, width: nil) } }
            }
        }
        .task(id: library.revision) { await load() }
    }

    private func load() async {
        let id = artist.id
        async let mine = library.read { (try $0.tracks(scope: .artist(id: id), sort: .natural), try $0.artistAlbums(artistId: id), try $0.artists().first { $0.id == id }) }
        guard let (t, a, known) = try? await mine else { return }
        (tracks, albums, artist.saved) = (t, a, known?.saved ?? false)
    }
}

/// Files an album or playlist into custom collections.
struct CollectionMenu: View {
    @Environment(Library.self) private var library
    let kind: CollectionItemKind
    let refID: String

    var body: some View {
        let all = (try? library.core.collections()) ?? []
        Menu("Collections", systemImage: "tray.full") {
            ForEach(all) { c in
                let has = kind == .album ? c.albums.contains { $0.id == refID } : c.playlists.contains { $0.id == refID }
                Button(c.name, systemImage: has ? "checkmark" : "tray") {
                    library.edit { try $0.setCollectionItem(id: c.id, kind: kind, refId: refID, present: !has) }
                    library.say(has ? "Removed from “\(c.name)”" : "Added to “\(c.name)”", "tray.full")
                }
            }
            if all.isEmpty { Text("Create one in Library › Collections") }
        }
    }
}
