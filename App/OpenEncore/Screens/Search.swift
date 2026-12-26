import SwiftUI
import OpenEncoreCore

struct SearchScreen: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", tracks = "Tracks", artists = "Artists", albums = "Albums", playlists = "Playlists"
        var id: String { rawValue }
    }
    private static let empty = SearchResults(tracks: [], albums: [], artists: [], playlists: [])

    @Environment(\.onAccent) private var onAccent
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var found = Self.empty
    /// What `found` answers, so "no results" never flashes while typing.
    @State private var answered = ""
    @State private var recents: [String] = []

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if trimmed.isEmpty { idle } else { results }
            }
            .padding(.vertical, 12)
        }
        .background { Backdrop(0.6) }
        // Inline, so the field stays put when it gets the keyboard.
        .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums")
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .autocorrectionDisabled()
        .scrollDismissesKeyboard(.immediately)
        .onSubmit(of: .search) { remember() }
        .task(id: "\(library.revision)|\(trimmed)") {
            let q = trimmed
            let results = q.isEmpty ? Self.empty : (try? await library.read { try $0.search(query: q, limit: 50) }) ?? Self.empty
            if !Task.isCancelled { (found, answered) = (results, q) }
            recents = (try? library.core.recentSearches()) ?? []
        }
    }

    @ViewBuilder private var idle: some View {
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Recent").heading(.title2)
                    Spacer()
                    Button("Clear") { try? library.core.clearRecentSearches(); withAnimation { recents = [] } }.font(.subheadline)
                }
                ForEach(recents, id: \.self) { r in
                    Button { query = r } label: { Label(r, systemImage: "clock.arrow.circlepath").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
        if recents.isEmpty {
            ContentUnavailableView("Search your library", systemImage: "magnifyingglass", description: Text("Find songs, artists, albums and playlists. Small typos are fine."))
        }
    }

    @ViewBuilder private var results: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Filter.allCases) { f in
                        Button(f.rawValue) { withAnimation(.snappy) { filter = f } }
                            .font(.subheadline.weight(.medium)).padding(.horizontal, 15).padding(.vertical, 9)
                            .foregroundStyle(filter == f ? AnyShapeStyle(onAccent) : AnyShapeStyle(.primary))
                            .background { if filter == f { Capsule().fill(.tint) } }
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(filter == f ? .isSelected : [])
                    }
                }
            }
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .sensoryFeedback(.selection, trigger: filter)

        if !isEmpty(found) { matches(found) } else if answered == trimmed { ContentUnavailableView.search(text: trimmed) }
    }

    private func isEmpty(_ r: SearchResults) -> Bool {
        switch filter {
        case .all: r.tracks.isEmpty && r.albums.isEmpty && r.artists.isEmpty && r.playlists.isEmpty
        case .tracks: r.tracks.isEmpty
        case .artists: r.artists.isEmpty
        case .albums: r.albums.isEmpty
        case .playlists: r.playlists.isEmpty
        }
    }

    @ViewBuilder private func matches(_ r: SearchResults) -> some View {
        let all = filter == .all
        VStack(alignment: .leading, spacing: 16) {
            if all || filter == .artists, !r.artists.isEmpty {
                VStack(spacing: 10) {
                    ForEach(r.artists.prefix(all ? 2 : 50)) { a in
                        NavigationLink(value: Route.artist(a)) { line(a.name, "Artist") { Cover(a.artwork, seed: a.name, size: 48, corner: 24) } }.buttonStyle(.plain).simultaneousGesture(TapGesture().onEnded(remember))
                    }
                }
                .padding(.horizontal, 20)
            }
            if all || filter == .tracks, !r.tracks.isEmpty {
                VStack(spacing: 10) {
                    ForEach(Array(r.tracks.prefix(all ? 6 : 50).enumerated()), id: \.element.id) { i, t in TrackRow(track: t) { remember(); player.play(r.tracks, startingAt: i) } }
                }
                .padding(.horizontal, 20)
            }
            if all || filter == .albums, !r.albums.isEmpty {
                if all { Shelf { ForEach(r.albums) { AlbumCard(album: $0, width: 132) } } } else {
                    CoverGrid { ForEach(r.albums) { AlbumCard(album: $0, width: nil) } }.padding(.horizontal, 20)
                }
            }
            if all || filter == .playlists, !r.playlists.isEmpty {
                VStack(spacing: 10) {
                    ForEach(r.playlists.prefix(all ? 3 : 50)) { p in
                        NavigationLink(value: Route.playlist(p)) { line(p.name, p.trackCount.counted("track")) { Mosaic(artworks: p.artworks, seed: p.name, size: 48, corner: 8) } }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func line(_ title: String, _ subtitle: String, @ViewBuilder art: () -> some View) -> some View {
        HStack(spacing: 12) {
            art()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.primary).contentShape(.rect)
    }

    private func remember() {
        try? library.core.addRecentSearch(query: trimmed)
        recents = (try? library.core.recentSearches()) ?? []
    }
}
