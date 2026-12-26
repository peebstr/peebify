import Foundation

struct Track: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var albumID: String
    var disc = 1
    var number = 0
    var duration: Double = 0
    var format: String
    var bitDepth = 0
    var sampleRate = 0
    /// kbps
    var bitRate = 0
    var coverID: String?
    var created: Date?
    var importedPath: String?

    static func isImported(_ id: String) -> Bool { id.hasPrefix("import:") }

    static func importedAlbumID(artist: String, album: String) -> String {
        "import:" + [artist, album].joined(separator: "\u{1F}").lowercased()
    }

    var quality: String {
        var parts = [format]
        if bitDepth > 0 { parts.append("\(bitDepth)-bit") }
        if sampleRate > 0 { parts.append(Self.kHz(sampleRate)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var badge: String {
        guard bitDepth > 0, sampleRate > 0 else { return format }
        return "\(bitDepth)/\(Self.number(sampleRate))"
    }

    static func kHz(_ hertz: Int) -> String { number(hertz) + " kHz" }

    static func number(_ hertz: Int) -> String {
        (Double(hertz) / 1000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX")))
    }

    var matchKey: String {
        [albumArtist, album, title, "\(disc)", "\(number)"].joined(separator: "\u{1F}").lowercased()
    }
}

/// Details you changed for an imported song.
struct Edit: Codable, Equatable {
    var title, artist, album, albumArtist: String
    var disc, number: Int
    var coverID: String?

    init(_ track: Track) {
        (title, artist, album, albumArtist) = (track.title, track.artist, track.album, track.albumArtist)
        (disc, number, coverID) = (track.disc, track.number, track.coverID)
    }

    func applied(to track: Track) -> Track {
        var edited = track
        (edited.title, edited.artist, edited.album) = (title, artist, album)
        edited.albumArtist = albumArtist.isEmpty ? artist : albumArtist
        (edited.disc, edited.number, edited.coverID) = (disc, number, coverID)
        edited.albumID = Track.importedAlbumID(artist: edited.albumArtist, album: album)
        return edited
    }
}

struct Played: Codable, Equatable {
    let track: Track
    let start: Date

    /// Newest first. The same song twice in a row is listed once.
    static func adding(_ track: Track, at start: Date, to history: [Played]) -> [Played] {
        history.first?.track.id == track.id ? history : Array(([Played(track: track, start: start)] + history).prefix(500))
    }
}

struct Album: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let tracks: [Track]

    var coverTrack: Track { tracks[0] }
    var created: Date { tracks.compactMap(\.created).max() ?? .distantPast }

    var badge: String? {
        Set(tracks.map(\.badge)).count == 1 ? tracks[0].badge : nil
    }

    static func group(_ tracks: [Track]) -> [Album] {
        Dictionary(grouping: tracks, by: \.albumID).map { id, tracks in
            let sorted = tracks.sorted {
                ($0.disc, $0.number, $0.title) < ($1.disc, $1.number, $1.title)
            }
            return Album(id: id, title: sorted[0].album, artist: sorted[0].albumArtist, tracks: sorted)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
