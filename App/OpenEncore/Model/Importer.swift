import AVFoundation
import UniformTypeIdentifiers
import OpenEncoreAudio
import OpenEncoreCore

/// Copies audio you choose into the library.
@MainActor @Observable
final class Importer {
    struct Failure: Identifiable, Sendable {
        let id = UUID()
        let name: String, reason: String
    }
    struct Report: Sendable {
        var added = 0, duplicates = 0
        var playlists: [String] = []
        var failures: [Failure] = []
        var total = 0, done = 0
        var current = ""
    }

    private(set) var report: Report?
    private(set) var isRunning = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let settings: Settings

    nonisolated static let audioExtensions: Set<String> = ["mp3", "aac", "m4a", "m4b", "mp4", "flac", "wav", "wave", "aif", "aiff", "aifc", "caf"]
    nonisolated static let playlistExtensions: Set<String> = ["m3u", "m3u8", "pls"]
    static let pickerTypes: [UTType] = [.audio, .folder, .m3uPlaylist] + ["m3u8", "pls", "flac"].compactMap { UTType(filenameExtension: $0) }

    init(library: Library, settings: Settings) {
        self.library = library
        self.settings = settings
    }

    func cancel() { task?.cancel() }
    func dismiss() { if !isRunning { report = nil } }

    /// Files shared through the Files app or a Mac land in the app's folder.
    func importSharedFolder() {
        let documents = URL.documentsDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        if items.isEmpty {
            library.say("The OpenEncore folder is empty", "folder")
        } else { start(items) }
    }

    func start(_ urls: [URL], removeInbox: Bool = false) {
        guard !urls.isEmpty else { return }
        let previous = task
        isRunning = true
        let (core, folderPlaylists) = (library.core, settings.folderPlaylists)
        task = Task {
            await previous?.value
            report = Report()
            isRunning = true
            await Self.run(urls, core: core, folderPlaylists: folderPlaylists) { report in
                await MainActor.run { self.report = report }
            }
            if removeInbox { for u in urls where u.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: u) } }
            isRunning = false
            library.changed()
        }
    }

    /// Waits for the current import; used by tests.
    func finish() async { await task?.value }

    @concurrent
    private nonisolated static func run(_ urls: [URL], core: Core, folderPlaylists: Bool, update: @Sendable (Report) async -> Void) async {
        var report = Report()
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        var audio: [URL] = [], lists: [URL] = [], folders: [URL] = []
        func sort(_ url: URL) {
            let ext = realExtension(url)
            if audioExtensions.contains(ext) { audio.append(url) } else if playlistExtensions.contains(ext) { lists.append(url) }
        }
        for url in urls {
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            guard isFolder.boolValue else {
                if audioExtensions.union(playlistExtensions).contains(realExtension(url)) { sort(url) } else {
                    report.failures.append(Failure(name: url.lastPathComponent, reason: "Not a supported audio or playlist file"))
                }
                continue
            }
            folders.append(url)
            // Hidden files matter here: iCloud keeps undownloaded ones as ".name.icloud".
            let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey])
            while let file = walk?.nextObject() as? URL {
                if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true { sort(file) }
            }
        }
        audio.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        report.total = audio.count + lists.count

        var imported: [ImportedFile] = []
        for url in audio {
            if Task.isCancelled { break }
            report.current = url.deletingPathExtension().lastPathComponent
            await update(report)
            do {
                let result = try importOne(url, core: core)
                imported.append(ImportedFile(originalPath: realPath(url), trackId: result.track.id))
                if result.duplicate { report.duplicates += 1 } else { report.added += 1 }
            } catch { report.failures.append(Failure(name: url.lastPathComponent, reason: error.friendly)) }
            report.done += 1
        }
        for url in lists where !Task.isCancelled {
            report.current = url.lastPathComponent
            await update(report)
            do {
                let data = try coordinatedRead(url) { try Data(contentsOf: $0) }
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                let result = try core.importPlaylist(name: url.lastPathComponent, contents: text, files: imported)
                if result.matched == 0 {
                    try core.deletePlaylist(id: result.playlistId)
                    report.failures.append(Failure(name: url.lastPathComponent, reason: "None of its tracks were in this import. Import the folder that holds both."))
                } else {
                    report.playlists.append(url.deletingPathExtension().lastPathComponent)
                    if !result.missing.isEmpty { report.failures.append(Failure(name: url.lastPathComponent, reason: "Not found: \(result.missing.count.counted("listed track"))")) }
                }
            } catch { report.failures.append(Failure(name: url.lastPathComponent, reason: error.friendly)) }
            report.done += 1
        }
        if folderPlaylists, !Task.isCancelled {
            for folder in folders {
                let inside = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/") }
                let ids = imported.filter { inside($0.originalPath) }.map(\.trackId)
                guard !ids.isEmpty, let id = try? core.createPlaylist(name: folder.lastPathComponent) else { continue }
                try? core.setPlaylistTracks(id: id, trackIds: ids)
                report.playlists.append(folder.lastPathComponent)
            }
        }
        report.current = ""
        await update(report)
    }

    /// "song.mp3" for iCloud's ".song.mp3.icloud" placeholder.
    private nonisolated static func realPath(_ url: URL) -> String {
        guard url.pathExtension == "icloud", url.lastPathComponent.hasPrefix(".") else { return url.path }
        return url.deletingLastPathComponent().appendingPathComponent(String(url.deletingPathExtension().lastPathComponent.dropFirst())).path
    }
    private nonisolated static func realExtension(_ url: URL) -> String { (realPath(url) as NSString).pathExtension.lowercased() }

    /// Coordinated access makes iCloud Drive download the file first.
    private nonisolated static func coordinatedRead<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let real = URL(fileURLWithPath: realPath(url))
        var coordination: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: real, options: .withoutChanges, error: &coordination) { ready in
            result = Result { try body(ready) }
        }
        if let coordination { throw coordination }
        return try result!.get()
    }

    private nonisolated static func importOne(_ url: URL, core: Core) throws -> ImportResult {
        let name = (realPath(url) as NSString).lastPathComponent
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(realExtension(url))")
        defer { try? FileManager.default.removeItem(at: staged) }
        try coordinatedRead(url) { try FileManager.default.copyItem(at: $0, to: staged) }
        // Never add something this iPhone can't play (or a DRM-protected file).
        _ = try DecodedSource(url: staged)
        return try core.importFile(stagedPath: staged.path, originalName: name)
    }
}
