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
    var bitRate = 0
    var coverID: String?
    var created: Date?
    var importedPath: String?
    var genres: [String]?
    var year: Int?
    var artists: [String]?
    var source: String?

    static func year(_ text: String?) -> Int? { text.flatMap { Int($0.prefix(4)) }.flatMap { $0 > 0 ? $0 : nil } }

    static func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    var isHiRes: Bool { bitDepth >= 24 || bitDepth > 0 && sampleRate > 48000 }

    /// Splits "Rock; Pop" the way Navidrome does.
    static func genres(_ text: String?) -> [String]? {
        text?.split(whereSeparator: ";/,".contains).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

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

    func quality(playedAt rate: Int, showsHigher: Bool) -> String {
        guard rate > 0, sampleRate > 0, rate < sampleRate || showsHigher && rate > sampleRate else { return quality }
        return quality.replacing(Self.kHz(sampleRate), with: "\(Self.number(sampleRate)) → \(Self.kHz(rate))")
    }

    var badge: String {
        guard bitDepth > 0, sampleRate > 0 else { return format }
        return "\(bitDepth)/\(Self.number(sampleRate))"
    }

    func matches(_ words: [Substring]) -> Bool { LatinSearch.finds(words, in: [title, artist, album, albumArtist, source ?? ""]) }

    var mainArtist: String {
        let rest = artist.dropFirst(albumArtist.count).first
        return !albumArtist.isEmpty && artist.hasPrefix(albumArtist) && rest?.isLetter != true ? albumArtist : artist
    }

    var credits: [String] { artists ?? [mainArtist] }

    static func kHz(_ hertz: Int) -> String { number(hertz) + " kHz" }

    static func number(_ hertz: Int) -> String {
        (Double(hertz) / 1000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// The same file can have slightly different bit rates here and on the server.
    func isBetter(than other: Track) -> Bool {
        guard bitDepth > 0 || other.bitDepth > 0 else { return Double(bitRate) > Double(other.bitRate) * 1.1 }
        return (bitDepth, sampleRate) > (other.bitDepth, other.sampleRate)
    }

    var matchKey: String {
        [albumArtist, album, title, "\(disc)", "\(number)"].joined(separator: "\u{1F}").lowercased()
    }
}

struct Edit: Codable, Equatable {
    var title, artist, album, albumArtist: String
    var disc, number: Int
    var coverID: String?

    init(_ saved: Export.Correction, coverID: String?) {
        (title, artist, album, albumArtist) = (saved.title, saved.artist, saved.album, saved.albumArtist)
        (disc, number, self.coverID) = (saved.disc, saved.number, coverID)
    }

    init(_ track: Track) {
        (title, artist, album, albumArtist) = (track.title, track.artist, track.album, track.albumArtist)
        (disc, number, coverID) = (track.disc, track.number, track.coverID)
    }

    func applied(to track: Track) -> Track {
        var edited = track
        if artist != track.artist { edited.artists = nil }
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

    static func adding(_ track: Track, at start: Date, to history: [Played]) -> [Played] {
        history.first?.track.id == track.id ? history : Array(([Played(track: track, start: start)] + history).prefix(500))
    }
}

enum Order: String, CaseIterable {
    case title = "Title", artist = "Artist", newest = "Recently added"

    func sorted(_ albums: [Album]) -> [Album] {
        switch self {
        case .title: albums
        case .artist: LatinSearch.sorted(albums, byArtist: \.artist).map(\.item)
        case .newest: albums.map { ($0, $0.created) }.sorted { $0.1 > $1.1 }.map(\.0)
        }
    }

    func parts(_ tracks: [Track]) -> (tracks: [Track], parts: [Part]) {
        guard self != .newest else {
            let sorted = tracks.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            return (sorted, [Part(letter: "", range: sorted.indices)])
        }
        if self == .artist {
            let sorted = LatinSearch.sorted(tracks, byArtist: \.albumArtist)
            return (sorted.map(\.item), Part.split(sorted.map(\.sortName)))
        }
        let sorted = tracks.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return (sorted, Part.split(sorted.map(\.title)))
    }

    struct Part: Identifiable, Equatable {
        let letter: String
        var range: Range<Int>
        var id: Int { range.lowerBound }

        static func split(_ names: [String]) -> [Part] {
            names.enumerated().reduce(into: []) { parts, name in
                let first = name.element.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased().first ?? "#"
                let letter = first.isLetter ? String(first) : "#"
                if parts.last?.letter == letter {
                    parts[parts.count - 1].range = parts[parts.count - 1].range.lowerBound..<name.offset + 1
                } else {
                    parts.append(Part(letter: letter, range: name.offset..<name.offset + 1))
                }
            }
        }
    }
}

struct Genre: Hashable {
    let name: String, count: Int

    static func key(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func spellings(in tracks: [Track]) -> [String: String] {
        let counts = tracks.reduce(into: [String: Int]()) { counts, track in (track.genres ?? []).forEach { counts[$0, default: 0] += 1 } }
        var names: [String: String] = [:]
        for same in Dictionary(grouping: counts.keys, by: { key($0).isEmpty ? $0 : key($0) }).values {
            let usual = same.min { (-counts[$0]!, $0) < (-counts[$1]!, $1) }!
            for name in same { names[name] = usual }
        }
        return names
    }
}

struct Artist: Identifiable {
    var id: String { name }
    let name: String
    let albums: [Album]
    let songs: [Track]

    static func all(in albums: [Album], withEveryGuest: Bool = false) -> [Artist] {
        let own = Dictionary(grouping: albums, by: \.artist), tracks = albums.flatMap(\.tracks)
        var guests: [String: [Track]] = [:]
        for track in tracks { for name in Set(track.credits) where own[name] == nil { guests[name, default: []].append(track) } }
        if !withEveryGuest {
            let first = Set(tracks.compactMap(\.credits.first))
            guests = guests.filter { first.contains($0.key) }
        }
        let artists = own.map { Artist(name: $0, albums: $1, songs: []) } + guests.map { Artist(name: $0, albums: [], songs: $1) }
        return LatinSearch.sorted(artists, byArtist: \.name).map(\.item)
    }

    var details: String {
        if albums.isEmpty { return "Appears on \(songs.count) \(songs.count == 1 ? "song" : "songs")" }
        return "\(albums.count) \(albums.count == 1 ? "album" : "albums")"
    }
}

struct Album: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let artist: String
    let tracks: [Track]

    var coverTrack: Track { tracks[0] }

    static func distinct(_ albums: some Sequence<Album>, limit: Int) -> [Album] {
        var (seen, found): (Set<String>, [Album]) = ([], [])
        for album in albums where seen.insert(album.id).inserted {
            found.append(album)
            if found.count == limit { break }
        }
        return found
    }

    var year: Int? { tracks.lazy.compactMap(\.year).first }

    static func newestFirst(_ albums: [Album]) -> [Album] { albums.sorted { ($0.year ?? 0) > ($1.year ?? 0) } }

    var created: Date { tracks.compactMap(\.created).max() ?? .distantPast }

    var typical: Track {
        let counts = Dictionary(grouping: tracks, by: \.badge).mapValues(\.count)
        return tracks.max { counts[$0.badge]! < counts[$1.badge]! } ?? tracks[0]
    }

    var details: String {
        [year.map(String.init), tracks.details].compactMap { $0 }.joined(separator: " · ")
    }

    var discs: [Range<Int>] {
        Dictionary(grouping: tracks.indices) { tracks[$0].disc }.values.map { $0.min()!..<$0.max()! + 1 }.sorted { $0.lowerBound < $1.lowerBound }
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

extension [Track] {
    var details: String {
        let minutes = Duration.seconds(Swift.max(60, reduce(0) { $0 + $1.duration })).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return "\(count) \(count == 1 ? "song" : "songs") · \(minutes)"
    }
}
