import Foundation
import OpenEncoreCore

/// The app's view of the core. `revision` changes with every library edit, and
/// screens reload when it does.
@MainActor @Observable
final class Library {
    nonisolated let core: Core
    let dataURL: URL
    private(set) var revision = 0
    var toast: Toast?

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let text: String, symbol: String
    }

    init(dataURL: URL) throws {
        self.dataURL = dataURL
        core = try Core(dataDir: dataURL.path)
    }

    /// Runs a read off the main thread.
    nonisolated func read<T: Sendable>(_ body: @escaping @Sendable (Core) throws -> T) async throws -> T {
        let core = core
        return try await Task.detached(priority: .userInitiated) { try body(core) }.value
    }

    func changed() { revision += 1 }

    func say(_ text: String, _ symbol: String = "checkmark.circle.fill") { toast = Toast(text: text, symbol: symbol) }
    func report(_ error: Error) {
        if error is CancellationError { return }
        say(error.friendly, "exclamationmark.triangle.fill")
    }

    /// Runs an edit, refreshes screens, and reports any failure.
    @discardableResult
    func edit<T>(_ body: (Core) throws -> T) -> T? {
        do {
            let value = try body(core)
            changed()
            return value
        } catch {
            report(error)
            return nil
        }
    }

    func fileURL(_ track: Track) -> URL { dataURL.appendingPathComponent(track.filePath) }

    func artworkURL(_ artwork: String?) -> URL? { artwork.map { dataURL.appendingPathComponent($0) } }

    func toggleLike(_ track: Track) {
        guard let updated = edit({ try $0.setLiked(trackId: track.id, liked: !track.liked) }) else { return }
        say(updated.liked ? "Added to Liked Songs" : "Removed from Liked Songs", updated.liked ? "heart.fill" : "heart")
    }
}
