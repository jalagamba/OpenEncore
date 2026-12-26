import SwiftUI
import OpenEncoreCore

extension Track: @retroactive Identifiable {}
extension Album: @retroactive Identifiable {}
extension Artist: @retroactive Identifiable {}
extension Playlist: @retroactive Identifiable {}
extension MusicCollection: @retroactive Identifiable {}
extension Mix: @retroactive Identifiable {}
extension Genre: @retroactive Identifiable { public var id: String { name.lowercased() } }
extension QueueEntry: @retroactive Identifiable { public var id: UInt64 { entryId } }

extension Track {
    var duration: Double { Double(durationMs) / 1000 }

    var qualityLabel: String {
        var parts = [format.isEmpty ? "Audio" : format]
        if ["FLAC", "WAV", "AIFF"].contains(format), let rate = sampleRate {
            parts.append("\((Double(rate) / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz")
        } else if let kbps = bitrateKbps {
            parts.append("\(kbps) kbps")
        }
        return parts.joined(separator: " · ")
    }

    var albumStub: Album? {
        guard !albumId.isEmpty else { return nil }
        return Album(id: albumId, title: album, artist: albumArtist, artistId: artistId,
                     artwork: artwork, year: year, trackCount: 0, saved: false)
    }
    var artistStub: Artist? {
        guard !artistId.isEmpty else { return nil }
        return Artist(id: artistId, name: artist, artwork: nil, trackCount: 0, saved: false)
    }
}

extension Double {
    /// 3:07, or 1:02:09.
    var clock: String {
        let s = Int(isFinite ? Swift.max(self, 0) : 0)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension UInt64 {
    var bytes: String { Int64(clamping: self).formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

extension Array where Element == Track {
    var lengthLabel: String {
        let minutes = Int(reduce(0) { $0 + $1.duration } / 60)
        let time = minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min"
        return "\(count.counted("track")) · \(time)"
    }
}

extension BinaryInteger {
    /// "1 track", "2 tracks".
    func counted(_ noun: String) -> String { "\(self) \(noun)\(self == 1 ? "" : "s")" }
}

enum Route: Hashable {
    case album(Album)
    case artist(Artist)
    case playlist(Playlist)
    case collection(String)
    case mix(Mix)
    case tracks(title: String, scope: LibraryScope)
    /// The whole library, in this order.
    case sorted(title: String, sort: TrackSort)
    case albums, artists, playlists, genres, collections, duplicates, settings, playback
    case appearance(AppearanceScreen.Page)
}

struct MessageError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Error {
    /// Text fit to show someone.
    var friendly: String {
        guard let core = self as? CoreError else { return localizedDescription }
        switch core {
        case .Database(let m), .Io(let m), .UnreadableAudio(let m), .NotFound(let m), .Invalid(let m): return m
        }
    }
}
