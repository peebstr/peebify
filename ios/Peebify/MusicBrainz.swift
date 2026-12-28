import Foundation

enum MusicBrainz {
    struct Match: Identifiable, Equatable {
        var id: String { "\(release)/\(disc)/\(number)" }
        let title, artist, album, albumArtist, release, year: String
        let disc, number: Int
        let duration: Double
        var group: String?
    }

    struct Busy: LocalizedError { var errorDescription: String? { "MusicBrainz is busy. Try again in a moment." } }

    private struct Reply: Decodable {
        struct Credit: Decodable { let name: String, joinphrase: String? }
        struct Place: Decodable { let number: String? }
        struct Medium: Decodable {
            let position, count, offset: Int?, track: [Place]?
            enum CodingKeys: String, CodingKey { case position, track, count = "track-count", offset = "track-offset" }
        }
        struct Group: Decodable {
            let id, kind: String?, extras: [String]?
            enum CodingKeys: String, CodingKey { case id, kind = "primary-type", extras = "secondary-types" }
        }
        struct Release: Decodable {
            let id, title: String
            let status, date: String?
            let credit: [Credit]?, group: Group?, media: [Medium]?
            enum CodingKeys: String, CodingKey { case id, title, status, date, media, credit = "artist-credit", group = "release-group" }
        }
        struct Recording: Decodable {
            let title: String
            let length: Double?
            let credit: [Credit]?, releases: [Release]?
            enum CodingKeys: String, CodingKey { case title, length, releases, credit = "artist-credit" }
        }
        let recordings: [Recording]
    }

    private struct FullRelease: Decodable {
        struct Medium: Decodable { let position: Int?, tracks: [Track]? }
        struct Recording: Decodable { let id: String }
        struct Track: Decodable {
            let title: String
            let position: Int?, length: Double?, credit: [Reply.Credit]?, recording: Recording
            enum CodingKeys: String, CodingKey { case title, position, length, recording, credit = "artist-credit" }
        }
        let id, title: String
        let date: String?, credit: [Reply.Credit]?, group: Reply.Group?, media: [Medium]
        enum CodingKeys: String, CodingKey { case id, title, date, media, credit = "artist-credit", group = "release-group" }
    }

    struct Song {
        var title, artist, album: String
        var disc = 1, number = 0, trackCount = 0
        var duration: Double = 0
        var recording: String?, release: String?

        init(title: String, artist: String, album: String, disc: Int, number: Int, duration: Double, tags: [String: String] = [:]) {
            self.title = title
            self.artist = artist == "Unknown Artist" ? "" : artist
            self.album = album == "Imported" ? "" : album
            (self.disc, self.number, self.duration) = (disc, number, duration)
            let total = tags["TRACKTOTAL"] ?? tags["TOTALTRACKS"] ?? tags["TRACKNUMBER"].flatMap { $0.split(separator: "/").dropFirst().first.map(String.init) }
            trackCount = total.flatMap { Int($0) } ?? 0
            func id(_ tag: String) -> String? { tags[tag].flatMap { UUID(uuidString: $0)?.uuidString.lowercased() } }
            (recording, release) = (id("MUSICBRAINZ_TRACKID"), id("MUSICBRAINZ_ALBUMID"))
        }
    }

    static func exact(_ song: Song) async throws -> Match? {
        guard let release = song.release,
              let data = try await get("release/\(release)", [.init(name: "inc", value: "recordings+artist-credits+release-groups")]) else { return nil }
        return try match(inRelease: data, for: song)
    }

    static func match(inRelease data: Data, for song: Song) throws -> Match? {
        let release = try JSONDecoder().decode(FullRelease.self, from: data)
        guard song.album.isEmpty || similarity(release.title, song.album) > 0.5 else { return nil }
        let places = release.media.flatMap { medium in (medium.tracks ?? []).map { (disc: medium.position ?? 1, track: $0) } }
        // Recordings get merged on MusicBrainz, so an id can be out of date.
        guard let place = places.first(where: { $0.track.recording.id == song.recording })
            ?? places.first(where: { $0.disc == song.disc && $0.track.position == song.number && similarity($0.track.title, song.title) > 0.5 }) else { return nil }
        return Match(
            title: place.track.title, artist: name(place.track.credit), album: release.title, albumArtist: name(release.credit),
            release: release.id, year: String((release.date ?? "").prefix(4)), disc: place.disc, number: place.track.position ?? 0,
            duration: (place.track.length ?? 0) / 1000, group: release.group?.id
        )
    }

    static func find(_ song: Song) async throws -> [Match] {
        try await get("recording", [.init(name: "query", value: query(song)), .init(name: "limit", value: "50")]).map { try matches($0, for: song) } ?? []
    }

    static func query(_ song: Song) -> String {
        func escaped(_ text: String) -> String { text.replacing(/[+\-&|!(){}\[\]^"~*?:\\\/]/) { "\\" + $0.output } }
        return [
            ("recording", song.title), ("artist", song.artist), ("release", song.album),
            ("tnum", song.number > 0 ? "\(song.number)" : ""), ("tracks", song.trackCount > 0 ? "\(song.trackCount)" : ""),
            // MusicBrainz counts lengths in steps of 2 seconds here.
            ("qdur", song.duration > 0 ? "\(Int(song.duration / 2))" : ""),
        ].filter { !$0.1.isEmpty }.map { "\($0):(\(escaped($1)))" }.joined(separator: " ")
    }

    /// It allows one request a second, and refuses all of them after that.
    private static let pace = Pace(.seconds(1))

    private static func get(_ path: String, _ items: [URLQueryItem]) async throws -> Data? {
        var parts = URLComponents(string: "https://musicbrainz.org/ws/2/" + path)!
        parts.queryItems = items + [.init(name: "fmt", value: "json")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        let request = Online.request(parts.url!, timeout: 15)
        // Most searches are refused when all its users together ask too much.
        for _ in 0..<15 {
            try await pace.wait()
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return data
            case 404: return nil
            case 429, 502, 503, 504: continue
            default: throw URLError(.badServerResponse)
            }
        }
        throw Busy()
    }

    private static func name(_ credit: [Reply.Credit]?) -> String { (credit ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined() }

    static func matches(_ data: Data, for song: Song) throws -> [Match] {
        var found: [(match: Match, score: Double)] = []
        for recording in try JSONDecoder().decode(Reply.self, from: data).recordings {
            let length = (recording.length ?? 0) / 1000
            for release in recording.releases ?? [] {
                let medium = release.media?.first
                let match = Match(
                    title: recording.title, artist: name(recording.credit), album: release.title,
                    albumArtist: release.credit.map(name) ?? name(recording.credit), release: release.id, year: String((release.date ?? "").prefix(4)),
                    disc: medium?.position ?? 1,
                    // Vinyl has numbers like "A1".
                    number: medium?.track?.first?.number.flatMap { Int($0) } ?? medium?.offset.map { $0 + 1 } ?? 0, duration: length, group: release.group?.id
                )
                let isAlbum = release.status == "Official" && release.group?.kind == "Album" && (release.group?.extras ?? []).isEmpty
                let sameTitle = similarity(song.title, match.title)
                // MusicBrainz also sends songs that only share a word.
                guard sameTitle > 0.4 else { continue }
                // Close to Picard's weights. What the song doesn't say counts for nothing.
                var parts = [(sameTitle, 13.0), (isAlbum ? 1 : 0, 3)]
                if !song.artist.isEmpty { parts.append((similarity(song.artist, match.artist), 6)) }
                if !song.album.isEmpty { parts.append((similarity(song.album, match.album), 10)) }
                if song.number > 0 { parts.append((song.number == match.number ? 1 : 0, 3)) }
                if song.trackCount > 0 { parts.append((song.trackCount == medium?.count ? 1 : 0, 3)) }
                if song.duration > 0 { parts.append((length > 0 ? max(0, 1 - abs(length - song.duration) / 30) : 0.5, 10)) }
                found.append((match, parts.reduce(0) { $0 + $1.0 * $1.1 } / parts.reduce(0) { $0 + $1.1 }))
            }
        }
        var seen: Set<String> = []
        func year(_ match: Match) -> String { match.year.isEmpty ? "9999" : match.year }
        return found.filter { $0.score >= 0.5 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : year($0.match) < year($1.match) }.map(\.match)
            .filter { seen.insert([$0.title, $0.artist, $0.album, "\($0.disc)", "\($0.number)"].joined(separator: "\u{1F}").lowercased()).inserted }
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        func plain(_ text: String) -> [Character] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
        }
        let (a, b) = (plain(a), plain(b))
        guard a != b else { return 1 }
        func pairs(_ text: [Character]) -> Set<String> { Set(zip(text, text.dropFirst()).map { String([$0, $1]) }) }
        let (left, right) = (pairs(a), pairs(b))
        return left.isEmpty || right.isEmpty ? 0 : 2 * Double(left.intersection(right).count) / Double(left.count + right.count)
    }

    enum Shelf: String { case release, group = "release-group" }

    /// By id only, because a wrong cover is worse than none.
    static func cover(_ match: Match) async -> Data? {
        await cover(match, archive: archived) { group in
            struct Reply: Decodable {
                struct Album: Decodable { let strMusicBrainzID, strAlbumThumb: String? }
                let album: [Album]?
            }
            let albums = try await AudioDB.get(Reply.self, "album-mb", ("i", group)).album
            guard let link = albums?.first(where: { $0.strMusicBrainzID == group })?.strAlbumThumb, let url = URL(string: link) else { return nil }
            return try await Online.data(URLRequest(url: url, timeoutInterval: 20))
        }
    }

    static func cover(_ match: Match, archive: (Shelf, String) async throws -> Data?, audioDB: (String) async throws -> Data?) async -> Data? {
        do {
            if let own = try await archive(.release, match.release) { return own }
            guard let group = match.group else { return nil }
            if let other = try await archive(.group, group) { return other }
            return try await audioDB(group)
        } catch { return nil }
    }

    private static func archived(_ shelf: Shelf, _ id: String) async throws -> Data? {
        let request = Online.request(URL(string: "https://coverartarchive.org/\(shelf.rawValue)/\(id)/front-500")!, timeout: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }
}
