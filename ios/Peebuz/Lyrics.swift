import CryptoKit
import Foundation

struct Lyrics: Codable, Hashable {
    struct Line: Codable, Hashable {
        var time: Double?
        var text: String
    }

    /// Empty for an instrumental.
    var lines: [Line]
    var isSynced: Bool { lines.first?.time != nil }

    init(lines: [Line]) { self.lines = lines }

    /// Reads LRC, or plain text when nothing has a timestamp.
    init(text: String) {
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var offset = 0.0
        var timed: [Line] = []
        for row in rows {
            if let tag = row.firstMatch(of: #/^\[offset:\s*([+-]?\d+)\]/#.ignoresCase()) { offset = (Double(tag.1) ?? 0) / 1000 }
            guard let stamps = row.prefixMatch(of: #/(?:\[\d+:\d+(?:[.:]\d+)?\]\s*)+/#) else { continue }
            let words = row[stamps.range.upperBound...].replacing(#/<\d+:\d+(?:[.:]\d+)?>\s*/#, with: "")
            for stamp in stamps.output.matches(of: #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#) {
                let fraction = stamp.3.flatMap { Double("0.\($0)") } ?? 0
                timed.append(Line(time: (Double(stamp.1) ?? 0) * 60 + (Double(stamp.2) ?? 0) + fraction, text: String(words)))
            }
        }
        if timed.isEmpty {
            let plain = rows.filter { $0.wholeMatch(of: #/\[[a-zA-Z#]+:.*\]/#) == nil }.joined(separator: "\n")
            lines = plain.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                .map { Line(text: String($0)) }
        } else {
            // A positive offset means the lyrics show sooner.
            lines = timed.map { Line(time: max(0, $0.time! - offset), text: $0.text) }.sorted { $0.time! < $1.time! }
        }
    }

    func index(at time: Double) -> Int? { lines.lastIndex { ($0.time ?? .infinity) <= time } }
}

extension Lyrics {
    static let onlineKey = "onlineLyrics"

    /// Prefers synced lyrics over plain ones, and your own over LRCLIB's. Nil when nobody has any.
    /// `again` ignores saved lyrics, unless nothing else turns up.
    @concurrent static func find(_ track: Track, file: URL?, server: Server?, again: Bool = false) async throws -> Lyrics? {
        let name = SHA256.hash(data: Data(track.id.utf8)).map { String(format: "%02x", $0) }.joined()
        let saved = Storage.lyrics.appending(path: name + ".json")
        let old = (try? Data(contentsOf: saved)).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
        if let old, !again { return old }

        var own = file.flatMap(embedded)
        if own?.isSynced != true, track.importedPath == nil, let found = try? await server?.lyrics(track), own == nil || found.isSynced {
            own = found
        }
        var result = own
        if own?.isSynced != true {
            guard UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true else { return own ?? old }
            do {
                if let found = try await LRCLIB.lyrics(track), own == nil || found.isSynced { result = found }
            } catch {
                if let own { return own }
                throw error
            }
        }
        if let result { try? JSONEncoder().encode(result).write(to: saved, options: .atomic) }
        return result ?? old
    }

    private static func embedded(in file: URL) -> Lyrics? {
        guard let tags = FLACFile(url: file)?.tags else { return nil }
        let found = ["SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS"].compactMap { tags[$0] }.map(Lyrics.init(text:)).filter { !$0.lines.isEmpty }
        return found.first(where: \.isSynced) ?? found.first
    }
}

enum LRCLIB {
    struct Record: Decodable {
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics, syncedLyrics: String?

        var lyrics: Lyrics? {
            if let text = syncedLyrics ?? plainLyrics, !text.isEmpty { return Lyrics(text: text) }
            return instrumental == true ? Lyrics(lines: []) : nil
        }
    }

    static func lyrics(_ track: Track) async throws -> Lyrics? {
        let song = ["track_name": track.title, "artist_name": track.artist]
        var exact = song.merging(["album_name": track.album]) { $1 }
        if track.duration >= 1 { exact["duration"] = "\(Int(track.duration.rounded()))" }
        let first = try await fetch(Record.self, "get", exact)?.lyrics
        // Empty lines are an instrumental, which has nothing better to look for.
        if let first, first.isSynced || first.lines.isEmpty { return first }
        guard track.duration >= 1 else { return first }
        do { return better(first, best(try await fetch([Record].self, "search", song) ?? [], duration: track.duration)) }
        catch {
            if let first { return first }
            throw error
        }
    }

    /// The exact match, unless only the other one is synced.
    static func better(_ exact: Lyrics?, _ other: Lyrics?) -> Lyrics? { exact == nil || other?.isSynced == true ? other : exact }

    /// The length has to match, or a live version or remix would slip in.
    static func best(_ records: [Record], duration: Double) -> Lyrics? {
        let found = records.filter { abs(($0.duration ?? -10) - duration) <= 2 }.compactMap(\.lyrics)
        return found.first(where: \.isSynced) ?? found.first
    }

    private static func fetch<Value: Decodable>(_ type: Value.Type, _ path: String, _ query: [String: String]) async throws -> Value? {
        var parts = URLComponents(string: "https://lrclib.net/api/\(path)")!
        parts.queryItems = query.map { URLQueryItem(name: $0, value: $1) }
        // URLComponents leaves "+" alone, and servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: parts.url!, timeoutInterval: 15))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(type, from: data)
    }
}
