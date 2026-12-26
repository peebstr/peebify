import Foundation

/// Song details from the free database Picard uses. Asked only when you tap the button.
enum MusicBrainz {
    struct Match: Identifiable, Equatable {
        var id: String { "\(release)/\(disc)/\(number)" }
        let title, artist, album, albumArtist, release, year: String
        let disc, number: Int
        let duration: Double
    }

    struct Busy: LocalizedError { var errorDescription: String? { "MusicBrainz is busy. Try again in a moment." } }

    private struct Reply: Decodable {
        struct Credit: Decodable { let name: String, joinphrase: String? }
        struct Song: Decodable { let number: String? }
        struct Medium: Decodable { let position: Int?, track: [Song]? }
        struct Group: Decodable {
            let kind: String?, extras: [String]?
            enum CodingKeys: String, CodingKey { case kind = "primary-type", extras = "secondary-types" }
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

    static func find(title: String, artist: String, duration: Double) async throws -> [Match] {
        func quoted(_ text: String) -> String { "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
        var query = "recording:" + quoted(title)
        if !artist.isEmpty, artist != "Unknown Artist" { query += " AND artist:" + quoted(artist) }
        var parts = URLComponents(string: "https://musicbrainz.org/ws/2/recording")!
        parts.queryItems = [.init(name: "query", value: query), .init(name: "fmt", value: "json"), .init(name: "limit", value: "50")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        let request = URLRequest(url: parts.url!, timeoutInterval: 15)
        var (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 503 {
            try await Task.sleep(for: .seconds(2))
            (data, response) = try await URLSession.shared.data(for: request)
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try matches(data, duration: duration)
        case 503: throw Busy()
        default: throw URLError(.badServerResponse)
        }
    }

    /// The same length first, then official albums, then the oldest.
    static func matches(_ data: Data, duration: Double) throws -> [Match] {
        func name(_ credit: [Reply.Credit]?) -> String { (credit ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined() }
        var found: [(match: Match, order: (Int, Int, String))] = []
        for song in try JSONDecoder().decode(Reply.self, from: data).recordings {
            let length = (song.length ?? 0) / 1000
            for release in song.releases ?? [] {
                let medium = release.media?.first
                let match = Match(
                    title: song.title, artist: name(song.credit), album: release.title,
                    albumArtist: release.credit.map(name) ?? name(song.credit), release: release.id, year: String((release.date ?? "").prefix(4)),
                    disc: medium?.position ?? 1, number: medium?.track?.first?.number.flatMap { Int($0) } ?? 0, duration: length
                )
                let isRightLength = duration > 0 && length > 0 && abs(length - duration) <= 3
                let isAlbum = release.status == "Official" && release.group?.kind == "Album" && (release.group?.extras ?? []).isEmpty
                found.append((match, (isRightLength ? 0 : 1, isAlbum ? 0 : 1, match.year.isEmpty ? "9999" : match.year)))
            }
        }
        // Dozens of pressings of one album look the same here.
        var seen: Set<String> = []
        return found.sorted { $0.order < $1.order }.map(\.match)
            .filter { seen.insert([$0.title, $0.artist, $0.album, "\($0.disc)", "\($0.number)"].joined(separator: "\u{1F}").lowercased()).inserted }
    }

    static func cover(_ release: String) async -> Data? {
        guard let url = URL(string: "https://coverartarchive.org/release/\(release)/front-500"),
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
