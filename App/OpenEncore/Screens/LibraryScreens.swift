import SwiftUI
import OpenEncoreCore

struct LibraryScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var counts: [Int] = [0, 0, 0, 0, 0]
    @State private var recent: [Album] = []
    @State private var showImport = false

    var body: some View {
        List {
            Section {
                row("Liked songs", "heart.fill", counts[0], .tracks(title: "Liked songs", scope: .liked))
                row("All tracks", "music.note", counts[1], .tracks(title: "All tracks", scope: .all))
            }
            Section {
                row("Playlists", "music.note.list", counts[2], .playlists)
                row("Albums", "square.stack.fill", counts[3], .albums)
                row("Artists", "music.mic", counts[4], .artists)
                row("Genres", "guitars.fill", nil, .genres)
                row("Collections", "tray.full.fill", nil, .collections)
            }
            if !recent.isEmpty {
                Section {
                    CoverGrid { ForEach(recent) { AlbumCard(album: $0, width: nil) } }
                        .navigationLinkIndicatorVisibility(.hidden)
                        // Clear of the section's own rounded corners.
                        .listRowInsets(.init(top: 12, leading: 6, bottom: 20, trailing: 6)).listRowBackground(Color.clear)
                } header: { Text("Albums").heading(.title2).foregroundStyle(.primary).textCase(nil).padding(.leading, -10) }
            }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop(0.6) }
        .navigationTitle("Library")
        .toolbar { ImportMenu(showPicker: $showImport) { Label("Import", systemImage: "plus") } }
        .modifier(ImportPicker(isPresented: $showImport))
        .task(id: library.revision) {
            guard let loaded = try? await library.read({ c in
                (try [.liked, .all].map { try c.tracks(scope: $0, sort: .natural).count } + [c.playlists().count, c.albums().count, c.artists().count], try c.albums())
            }) else { return }
            (counts, recent) = (loaded.0, Array(loaded.1.prefix(12)))
        }
    }

    private func row(_ title: String, _ symbol: String, _ count: Int?, _ route: Route) -> some View {
        NavigationLink(value: route) {
            Label { HStack { Text(title); Spacer(); if let count { Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit() } } } icon: { Image(systemName: symbol).foregroundStyle(.tint) }
        }
        .listRowBackground(CardFill())
    }
}

/// Both ways in. The system picker can't open an app's own folder, so that has its own choice.
struct ImportMenu<Content: View>: View {
    @Environment(AppModel.self) private var app
    @Binding var showPicker: Bool
    @ViewBuilder let label: Content
    var body: some View {
        Menu {
            Button("Choose Files or Folders", systemImage: "folder") { showPicker = true }
            Button("Everything in the OpenEncore Folder", systemImage: "tray.and.arrow.down") { app.importer.importSharedFolder() }
        } label: { label }
    }
}

/// Presents the system file picker, for files or whole folders.
struct ImportPicker: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var isPresented: Bool
    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: Importer.pickerTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.importer.start(urls)
            case .failure(let error): app.library.report(error)
            }
        }
    }
}

struct TracksScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.present) private var present
    let title: String
    let scope: LibraryScope
    @State private var sort: TrackSort
    @State private var tracks: [Track]?
    @State private var filter = ""
    @State private var showImport = false

    init(title: String, scope: LibraryScope, sort: TrackSort = .natural) {
        (self.title, self.scope) = (title, scope)
        _sort = State(initialValue: sort)
    }

    var body: some View {
        let shown = (tracks ?? []).filter { filter.isEmpty || "\($0.title) \($0.artist) \($0.album)".localizedStandardContains(filter) }
        List {
            if let tracks {
                if tracks.isEmpty { empty.listRowBackground(Color.clear).listRowSeparator(.hidden) } else {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(tracks.lengthLabel).font(.subheadline).foregroundStyle(.secondary)
                        PlayActions(tracks: shown) { EmptyView() }
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t) { player.play(shown, startingAt: i) }
                            .listRowBackground(Color.clear).listRowInsets(.init(top: 5, leading: 20, bottom: 5, trailing: 12))
                            .swipeActions(edge: .leading) { Button("Queue", systemImage: "text.append") { player.addToQueue([t]) }.tint(.indigo) }
                            .swipeActions(edge: .trailing) {
                                Button("Delete", systemImage: "trash") { present(.delete(t)) }.tint(.red)
                            }
                    }
                }
            } else { ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background { Backdrop(0.6) }
        .navigationTitle(title)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter")
        .toolbar {
            Menu("Options", systemImage: "arrow.up.arrow.down") {
                Picker("Sort", selection: $sort) {
                    Text("Default").tag(TrackSort.natural)
                    Text("Title").tag(TrackSort.title)
                    Text("Artist").tag(TrackSort.artist)
                    Text("Recently added").tag(TrackSort.recentlyAdded)
                    Text("Most played").tag(TrackSort.mostPlayed)
                }
            }
        }
        .modifier(ImportPicker(isPresented: $showImport))
        .task(id: "\(library.revision)\(sort)") {
            let (scope, sort) = (scope, sort)
            tracks = (try? await library.read { try $0.tracks(scope: scope, sort: sort) }) ?? tracks
        }
    }

    @ViewBuilder private var empty: some View {
        switch scope {
        case .liked: ContentUnavailableView("No liked songs", systemImage: "heart", description: Text("Tap the heart on anything you want to keep close."))
        case .all: ContentUnavailableView { Label("No music yet", systemImage: "music.note") } description: { Text("Import MP3, AAC, M4A, FLAC, WAV or AIFF files you own.") } actions: { ImportMenu(showPicker: $showImport) { Text("Import Music") }.prominent() }
        default: ContentUnavailableView("Nothing here", systemImage: "music.note")
        }
    }
}

struct AlbumsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var savedOnly = false
    var body: some View {
        ScrollView {
            Loader(id: library.revision) { try await library.read { try $0.albums() } } content: { albums in
                let shown = albums.filter { !savedOnly || $0.saved }
                if shown.isEmpty { ContentUnavailableView(savedOnly ? "No favorite albums" : "No albums", systemImage: "square.stack") }
                CoverGrid { ForEach(shown) { AlbumCard(album: $0, width: nil) } }.padding(20)
            }
        }
        .background { Backdrop(0.6) }
        .navigationTitle("Albums")
        .toolbar { Toggle("Favorites only", systemImage: "heart", isOn: $savedOnly) }
    }
}

struct ArtistsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    var body: some View {
        ScrollView {
            Loader(id: library.revision) { try await library.read { try $0.artists() } } content: { artists in
                if artists.isEmpty { ContentUnavailableView("No artists", systemImage: "music.mic") }
                CoverGrid(extra: 1) {
                    ForEach(artists) { a in
                        NavigationLink(value: Route.artist(a)) {
                            VStack(spacing: 8) {
                                Cover(a.artwork, seed: a.name, corner: 200)
                                Text(a.name).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                            }
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(20)
            }
        }
        .background { Backdrop(0.6) }
        .navigationTitle("Artists")
    }
}

struct GenresScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Loader(id: library.revision) { try await library.read { try $0.genres() } } content: { genres in
                    if genres.isEmpty { Text("Genres from your music's tags appear here.").foregroundStyle(.secondary) }
                    CoverGrid(extra: 1) {
                        ForEach(genres) { g in
                            NavigationLink(value: Route.tracks(title: g.name, scope: .genre(name: g.name))) { Card(title: g.name, subtitle: g.trackCount.counted("track"), width: nil) { Cover(g.artwork, seed: g.name, corner: 14) } }.buttonStyle(PressStyle())
                        }
                    }
                }
            }
            .padding(20)
        }
        .background { Backdrop(0.6) }
        .navigationTitle("Genres")
    }
}

struct PlaylistsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        ScrollView {
            Loader(id: library.revision) { try await library.read { try $0.playlists() } } content: { playlists in
                if playlists.isEmpty {
                    ContentUnavailableView { Label("No playlists", systemImage: "music.note.list") } description: { Text("Create one here, or import an M3U or PLS file with its music.") } actions: { Button("New Playlist") { naming = true }.buttonStyle(.glass) }
                }
                CoverGrid {
                    ForEach(playlists) { p in
                        NavigationLink(value: Route.playlist(p)) { Card(title: p.name, subtitle: p.trackCount.counted("track"), width: nil) { Mosaic(artworks: p.artworks, seed: p.name, corner: 14) } }.buttonStyle(PressStyle())
                    }
                }
                .padding(20)
            }
        }
        .background { Backdrop(0.6) }
        .navigationTitle("Playlists")
        .toolbar { Button("New playlist", systemImage: "plus") { name = ""; naming = true } }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { library.edit { try $0.createPlaylist(name: name) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct CollectionsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var naming = false
    @State private var name = ""
    @State private var collections: [MusicCollection] = []
    var body: some View {
        List {
            if collections.isEmpty {
                ContentUnavailableView { Label("No collections", systemImage: "tray.full") } description: { Text("Group albums and playlists however you like: a trip, a season, a mood.") } actions: { Button("New Collection") { naming = true }.buttonStyle(.glass) }
                    .listRowBackground(Color.clear)
            }
            ForEach(collections) { c in
                NavigationLink(value: Route.collection(c.id)) {
                    HStack(spacing: 12) {
                        Mosaic(artworks: c.albums.compactMap(\.artwork) + c.playlists.flatMap(\.artworks), seed: c.name, size: 52, corner: 10)
                        VStack(alignment: .leading) { Text(c.name).font(.headline); Text("\(c.albums.count.counted("album")), \(c.playlists.count.counted("playlist"))").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .listRowBackground(CardFill())
            }
            .onDelete { for i in $0 { let id = collections[i].id; library.edit { try $0.deleteCollection(id: id) } } }
        }
        .scrollContentBackground(.hidden).background { Backdrop(0.6) }
        .navigationTitle("Collections")
        .toolbar { Button("New collection", systemImage: "plus") { name = ""; naming = true } }
        .alert("New collection", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { library.edit { try $0.createCollection(name: name) } }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: library.revision) { collections = (try? library.core.collections()) ?? [] }
    }
}

struct CollectionScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    let id: String
    @State private var collection: MusicCollection?
    var body: some View {
        ScrollView {
            if let c = collection {
                if c.albums.isEmpty, c.playlists.isEmpty { ContentUnavailableView("Empty collection", systemImage: "tray", description: Text("Open an album or playlist and choose Collections from its menu.")) }
                CoverGrid {
                    ForEach(c.albums) { a in AlbumCard(album: a, width: nil).contextMenu { remove(.album, a.id) } }
                    ForEach(c.playlists) { p in
                        NavigationLink(value: Route.playlist(p)) { Card(title: p.name, subtitle: "Playlist", width: nil) { Mosaic(artworks: p.artworks, seed: p.name, corner: 14) } }.buttonStyle(PressStyle()).contextMenu { remove(.playlist, p.id) }
                    }
                }
                .padding(20)
            }
        }
        .background { Backdrop(0.6) }
        .navigationTitle(collection?.name ?? "")
        .task(id: library.revision) { collection = (try? library.core.collections())?.first { $0.id == id } }
    }
    private func remove(_ kind: CollectionItemKind, _ ref: String) -> some View {
        Button("Remove from Collection", systemImage: "minus.circle") { library.edit { try $0.setCollectionItem(id: id, kind: kind, refId: ref, present: false) } }
    }
}

struct DuplicatesScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.present) private var present
    var body: some View {
        List {
            Section { Text("Identical files are never imported twice. These are different files that look like the same recording. The best quality is listed first.").font(.footnote).foregroundStyle(.secondary) }.listRowBackground(Color.clear)
            Loader(id: library.revision) { try await library.read { try $0.duplicates() } } content: { groups in
                if groups.isEmpty { ContentUnavailableView("No duplicates", systemImage: "checkmark.circle").listRowBackground(Color.clear) }
                ForEach(groups, id: \.first?.id) { group in
                    Section(group[0].title) {
                        ForEach(group) { t in
                            HStack {
                                Cover(t, size: 40, corner: 7)
                                VStack(alignment: .leading) { Text(t.artist).lineLimit(1); Text("\(t.qualityLabel) · \(t.duration.clock)").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Button("Delete", systemImage: "trash", role: .destructive) { present(.delete(t)) }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).background { Backdrop() }
        .navigationTitle("Duplicates")
    }
}
