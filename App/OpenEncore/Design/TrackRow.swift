import SwiftUI
import OpenEncoreCore

/// One track in a list. Tapping it plays; the menu holds everything else.
struct TrackRow: View {
    enum Leading { case cover, number(Int) }

    @Environment(Player.self) private var player
    @Environment(Settings.self) private var settings
    let track: Track
    var leading = Leading.cover
    var playlistID: String?
    var onRemove: (() -> Void)?
    let play: () -> Void

    private var isCurrent: Bool { player.current?.id == track.id }

    var body: some View {
        let look = settings.look
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    switch leading {
                    case .cover where look.rowCovers:
                        Cover(track, size: look.density.cover, corner: 8).overlay {
                            if isCurrent {
                                Color.black.opacity(0.55).rounded(8)
                                PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.white)
                            }
                        }
                    case .cover:
                        if isCurrent { PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.tint) }
                    case .number(let n):
                        Group {
                            if isCurrent { PlayingBars(isPlaying: player.isPlaying).foregroundStyle(.tint) } else {
                                Text(n, format: .number).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .frame(minWidth: 26)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.body).foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)).lineLimit(1)
                        Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if track.liked { Image(systemName: "heart.fill").font(.caption).foregroundStyle(.tint).accessibilityLabel("Liked") }
                    if look.rowLengths {
                        Text(track.duration.clock).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel("\(Int(track.duration) / 60) minutes \(Int(track.duration) % 60) seconds")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)

            Menu { TrackMenu(track: track, playlistID: playlistID, onRemove: onRemove) } label: {
                Image(systemName: "ellipsis").font(.body).frame(width: 36, height: 44).contentShape(.rect)
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("More for \(track.title)")
        }
        .padding(.vertical, look.density.padding)
        .contextMenu { TrackMenu(track: track, playlistID: playlistID, onRemove: onRemove) }
    }

}

/// Every action for a track. Only what applies to it is offered.
struct TrackMenu: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.openRoute) private var openRoute
    @Environment(\.present) private var present
    let track: Track
    var playlistID: String?
    var onRemove: (() -> Void)?

    var body: some View {
        Section {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([track]) }
            Button("Add to Queue", systemImage: "text.append") { player.addToQueue([track]) }
            Button("Start a Mix", systemImage: "wand.and.stars") { startMix() }
        }
        Section {
            Button(track.liked ? "Remove from Liked" : "Like", systemImage: track.liked ? "heart.slash" : "heart") {
                library.toggleLike(track)
                player.refreshQueue()
            }
            Button("Add to Playlist…", systemImage: "text.badge.plus") { present(.addToPlaylist([track])) }
            if let onRemove { Button("Remove from Playlist", systemImage: "minus.circle", action: onRemove) }
        }
        Section {
            if let album = track.albumStub { Button("Go to Album", systemImage: "square.stack") { openRoute(.album(album)) } }
            if let artist = track.artistStub { Button("Go to Artist", systemImage: "music.mic") { openRoute(.artist(artist)) } }
        }
        Section {
            Button("Edit Info…", systemImage: "pencil") { present(.edit(track)) }
            Button("Delete from Library", systemImage: "trash", role: .destructive) { present(.delete(track)) }
        }
    }

    private func startMix() {
        do {
            let mix = try library.core.mixFrom(trackId: track.id, limit: 40)
            guard mix.count > 1 else { return library.say("Not enough similar music in your library yet", "wand.and.stars") }
            player.play(mix, startingAt: 0, shuffle: false)
        } catch { library.report(error) }
    }
}

// MARK: Sheets and navigation reachable from any menu

enum Sheet: Identifiable {
    case addToPlaylist([Track]), edit(Track), delete(Track)
    var id: String {
        switch self {
        case .addToPlaylist(let t): "add\(t.first?.id ?? "")"
        case .edit(let t): "edit\(t.id)"
        case .delete(let t): "delete\(t.id)"
        }
    }
}

extension EnvironmentValues {
    @Entry var openRoute: (Route) -> Void = { _ in }
    @Entry var present: (Sheet) -> Void = { _ in }
}

/// Presents what menus ask for. Applied to the root and to full-screen covers.
struct SheetHost: ViewModifier {
    @Environment(Player.self) private var player
    @State private var sheet: Sheet?
    @State private var deleting: Track?

    func body(content: Content) -> some View {
        content
            .environment(\.present) { request in
                if case .delete(let track) = request { deleting = track } else { sheet = request }
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .addToPlaylist(let tracks): AddToPlaylistSheet(tracks: tracks)
                case .edit(let track): EditTrackSheet(track: track)
                case .delete: EmptyView()
                }
            }
            .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { track in
                Button("Delete", role: .destructive) { player.delete(track) }
            } message: { _ in Text("This removes the copy in OpenEncore, including from playlists. Your original file isn't touched.") }
    }
}

struct AddToPlaylistSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let tracks: [Track]
    @State private var name = ""
    @State private var playlists: [Playlist] = []

    var body: some View {
        NavigationStack {
            List {
                Section("New playlist") {
                    HStack {
                        TextField("Name", text: $name).submitLabel(.done).onSubmit(create)
                        Button("Create", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("Your playlists") {
                    if playlists.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(playlists) { p in
                        Button { add(p.id, p.name) } label: {
                            HStack(spacing: 12) {
                                Mosaic(artworks: p.artworks, seed: p.name, size: 44, corner: 8)
                                VStack(alignment: .leading) {
                                    Text(p.name)
                                    Text(p.trackCount.counted("track")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .navigationTitle(tracks.count == 1 ? "Add to playlist" : "Add \(tracks.count) tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
            .task { playlists = (try? library.core.playlists()) ?? [] }
        }
        .presentationDetents([.medium, .large])
    }

    private func create() {
        guard let id = library.edit({ try $0.createPlaylist(name: name) }) else { return }
        add(id, name.trimmingCharacters(in: .whitespaces))
    }
    private func add(_ id: String, _ name: String) {
        guard let count = library.edit({ try $0.addToPlaylist(id: id, trackIds: tracks.map(\.id)) }) else { return }
        library.say(count == 0 ? "Already in “\(name)”" : "Added to “\(name)”", "text.badge.checkmark")
        dismiss()
    }
}
