import Foundation

enum Paxsenix {
    struct Song: Decodable {
        let trackId: Int
        let trackName, artistName: String?
        let trackTimeMillis: Double?
    }

    struct Reply: Decodable {
        struct Part: Decodable {
            let text: String
            let timestamp, endtime: Double?
            let part: Bool?
        }
        struct Line: Decodable {
            let text: [Part]
            let backgroundText: [Part]?
            let timestamp, endtime: Double?
        }
        let type: String?
        let content: [Line]?

        var lyrics: Lyrics? {
            guard type == "Syllable" || type == "Line", let content, !content.isEmpty else { return nil }
            let lines = content.compactMap { line -> Lyrics.Line? in
                guard let start = line.timestamp else { return nil }
                func sung(_ parts: [Part], until end: Double?) -> Lyrics.Line {
                    let words = Self.words(parts, from: start)
                    return Lyrics.Line(time: start / 1000, text: words.map(\.text).joined(), words: type == "Syllable" && !words.isEmpty ? words : nil, end: end.map { $0 / 1000 })
                }
                var lead = sung(line.text, until: line.endtime)
                if let parts = line.backgroundText, !parts.isEmpty {
                    var background = sung(parts, until: parts.last?.endtime)
                    background.time = background.words?.first?.time ?? background.time
                    lead.background = [background]
                }
                return lead
            }
            return lines.isEmpty ? nil : Lyrics(lines: lines.sorted { $0.time! < $1.time! })
        }

        private static func words(_ parts: [Part], from start: Double) -> [Lyrics.Word] {
            parts.enumerated().map { place, part in
                Lyrics.Word(time: (part.timestamp ?? start) / 1000, text: part.text + (part.part == true || place == parts.count - 1 ? "" : " "))
            }
        }
    }

    static let service = KeyService(
        name: "Paxsenix", slot: "paxsenix", home: URL(string: "https://api.paxsenix.org/dashboard")!,
        warning: "Paxsenix is unofficial and could stop working at any time.",
        about: "Optional. Highlights lyrics word by word when Apple Music has the times. If Paxsenix stops working, lyrics already saved stay, and other songs are highlighted line by line. Apple gets the song's title and artist, and Paxsenix gets this key and the song's Apple Music id. You can get a free key on their website. It's kept in this iPhone's keychain."
    ) { key in
        // NewJeans, Ditto. Any song with word times will do.
        guard try await lyrics("1657231962", key: key)?.hasWords == true else { throw URLError(.cannotParseResponse) }
    }
    static var key: String? { service.key }

    // The key allows 25 requests a minute, and iTunes about 20.
    private static let pace = Pace(.seconds(3))

    /// In a header, because addresses end up in logs and errors.
    static func request(_ id: String, key: String) -> URLRequest {
        var request = Online.request(URL(string: "https://api.paxsenix.org/lyrics/applemusic")!.appending(queryItems: [URLQueryItem(name: "id", value: id)]), timeout: 20)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    private static func lyrics(_ id: String, key: String) async throws -> Lyrics? {
        let (data, response) = try await URLSession.shared.data(for: request(id, key: key))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(Reply.self, from: data).lyrics
        case 404: return nil
        case 401, 403: throw KeyService.Refused(name: service.name)
        default: throw URLError(.badServerResponse)
        }
    }

    /// Throws when it couldn't ask, so that it's asked again next time.
    static func lyrics(_ track: Track, like known: Lyrics?, key: String) async throws -> Lyrics? {
        struct Songs: Decodable { let results: [Song] }
        try await pace.wait()
        let artist = track.artist.replacing(/[\(\[]?\b(feat|ft)\b.*/.ignoresCase(), with: "")
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [.init(name: "term", value: "\(track.title) \(artist)"), .init(name: "entity", value: "song"), .init(name: "limit", value: "10")]
        parts.percentEncodedQuery = parts.queryWithEscapedPlus
        let songs = try JSONDecoder().decode(Songs.self, from: try await Online.data(Online.request(parts.url!, timeout: 15))).results
        guard let (song, isSure) = match(songs, track), isSure || known != nil, let found = try await lyrics(String(song.trackId), key: key),
              isSure || known.map({ isSame(found, $0) }) == true else { return nil }
        return found
    }

    /// Apple writes many Korean and Japanese names in Latin letters, so one name is enough if the lyrics agree.
    static func match(_ songs: [Song], _ track: Track) -> (song: Song, isSure: Bool)? {
        let title = Find.plain(track.title)
        let scored = songs.filter { abs(($0.trackTimeMillis ?? -10000) / 1000 - track.duration) <= 2 }.map { song in
            (song, (Find.plain(song.trackName ?? "") == title ? 1 : 0) + (LRCLIB.isBy(track.artist, song.artistName ?? "") ? 1 : 0))
        }
        guard let best = scored.map(\.1).max(), best > 0, let found = scored.first(where: { $0.1 == best }) else { return nil }
        return (found.0, best == 2)
    }

    static func isSame(_ one: Lyrics, _ other: Lyrics) -> Bool {
        func words(_ lyrics: Lyrics) -> Set<String> {
            Set(lyrics.lines.flatMap { [$0] + ($0.background ?? []) }.flatMap { $0.text.split(separator: " ") }.map { Find.plain(String($0)) }.filter { !$0.isEmpty })
        }
        let (one, other) = (words(one), words(other))
        return !one.isEmpty && Double(one.intersection(other).count) >= Double(min(one.count, other.count)) * 0.5
    }
}
