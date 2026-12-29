import CryptoKit
import Foundation

struct Lyrics: Codable, Hashable {
    struct Word: Codable, Hashable {
        var time: Double
        /// With the space after it, which syllables don't have.
        var text: String
    }

    struct Line: Codable, Hashable {
        var time: Double?
        var text: String
        var words: [Word]?
    }

    var lines: [Line]
    var lacksWords: Bool?
    var isSynced: Bool { lines.first?.time != nil }
    var hasWords: Bool { lines.contains { $0.words != nil } }

    init(lines: [Line]) { self.lines = lines }

    init(text: String) {
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var offset = 0.0
        var timed: [Line] = []
        for row in rows {
            if let tag = row.firstMatch(of: #/^\[offset:\s*([+-]?\d+)\]/#.ignoresCase()) { offset = (Double(tag.1) ?? 0) / 1000 }
            guard let stamps = row.prefixMatch(of: #/(?:\[\d+:\d+(?:[.:]\d+)?\]\s*)+/#) else { continue }
            let rest = String(row[stamps.range.upperBound...])
            let words = Self.words(rest), times = stamps.output.matches(of: #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#)
            let text = words.isEmpty ? rest.replacing(#/<\d+:\d+(?:[.:]\d+)?>\s*/#, with: "") : words.map(\.text).joined()
            for stamp in times {
                // Word times are only right for one of the places a repeated line is sung.
                timed.append(Line(time: Self.seconds(stamp.1, stamp.2, stamp.3), text: text, words: words.isEmpty || times.count > 1 ? nil : words))
            }
        }
        if timed.isEmpty {
            let plain = rows.filter { $0.wholeMatch(of: #/\[[a-zA-Z#]+:.*\]/#) == nil }.joined(separator: "\n")
            lines = plain.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                .map { Line(text: String($0)) }
        } else {
            // A positive offset means the lyrics show sooner.
            lines = timed.map { line in
                Line(time: max(0, line.time! - offset), text: line.text, words: line.words?.map { Word(time: max(0, $0.time - offset), text: $0.text) })
            }.sorted { $0.time! < $1.time! }
        }
    }

    private static func seconds(_ minutes: Substring, _ seconds: Substring, _ fraction: Substring?) -> Double {
        (Double(minutes) ?? 0) * 60 + (Double(seconds) ?? 0) + (fraction.flatMap { Double("0.\($0)") } ?? 0)
    }

    private static func words(_ text: String) -> [Word] {
        guard text.hasPrefix("<") else { return [] }
        var words = text.matches(of: #/<(\d+):(\d+)(?:[.:](\d+))?>([^<]*)/#).compactMap { match -> Word? in
            let word = match.4.trimmingCharacters(in: .whitespaces)
            return word.isEmpty ? nil : Word(time: seconds(match.1, match.2, match.3), text: word + (match.4.last?.isWhitespace == true ? " " : ""))
        }
        if let last = words.indices.last { words[last].text = words[last].text.trimmingCharacters(in: .whitespaces) }
        return words
    }

    func index(at time: Double) -> Int? { lines.lastIndex { ($0.time ?? .infinity) <= time } }
}

extension Lyrics {
    static let onlineKey = "onlineLyrics"

    private static func file(for track: Track) -> URL {
        Storage.lyrics.appending(path: SHA256.hash(data: Data(track.id.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    func save(for track: Track) throws { try JSONEncoder().encode(self).write(to: Self.file(for: track), options: .atomic) }

    static func ofAnotherLength(_ track: Track) async -> LRCLIB.Offer? {
        guard UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true, track.duration >= 1 else { return nil }
        return try? await LRCLIB.ofAnotherLength(track)
    }

    @concurrent static func find(_ track: Track, file: URL?, server: Server?, again: Bool = false) async throws -> Lyrics? {
        let saved = Self.file(for: track)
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

    /// The same lyrics with a time for each word, or nil if there's nothing better.
    @concurrent static func timed(_ lyrics: Lyrics?, for track: Track) async -> Lyrics? {
        guard lyrics?.hasWords != true, lyrics?.lacksWords != true, lyrics?.lines.isEmpty != true, track.duration >= 1,
              UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true, let key = Paxsenix.key else { return nil }
        let found: Lyrics?
        do { found = try await Paxsenix.lyrics(track, like: lyrics, key: key) } catch { return nil }
        if let better = found, better.hasWords || lyrics?.isSynced != true {
            try? better.save(for: track)
            return better
        }
        if var lyrics {
            lyrics.lacksWords = true
            try? lyrics.save(for: track)
        }
        return nil
    }

    private static func embedded(in file: URL) -> Lyrics? {
        guard let tags = FLACFile(url: file)?.tags else { return nil }
        let found = ["SYNCEDLYRICS", "LYRICS", "UNSYNCEDLYRICS"].compactMap { tags[$0] }.map(Lyrics.init(text:)).filter { !$0.lines.isEmpty }
        return found.first(where: \.isSynced) ?? found.first
    }
}

enum LRCLIB {
    struct Record: Decodable {
        let trackName, artistName: String?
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
        if let first, first.isSynced || first.lines.isEmpty { return first }
        guard track.duration >= 1 else { return first }
        do { return better(first, best(try await fetch([Record].self, "search", song) ?? [], duration: track.duration)) }
        catch {
            if let first { return first }
            throw error
        }
    }

    struct Offer: Equatable { let lyrics: Lyrics, duration: Double }

    static func ofAnotherLength(_ track: Track) async throws -> Offer? {
        offer(try await fetch([Record].self, "search", ["track_name": track.title, "artist_name": track.artist]) ?? [], for: track)
    }

    /// The most common length is usually the album's.
    static func offer(_ records: [Record], for track: Track) -> Offer? {
        let same = records.compactMap { record -> Offer? in
            guard let length = record.duration, let lyrics = record.lyrics, !lyrics.lines.isEmpty, let title = record.trackName, let artist = record.artistName,
                  Find.plain(title) == Find.plain(track.title), isBy(track.artist, artist) else { return nil }
            return Offer(lyrics: lyrics, duration: length)
        }
        func votes(_ offer: Offer) -> (Int, Int) { (same.count { abs($0.duration - offer.duration) <= 2 }, offer.lyrics.isSynced ? 1 : 0) }
        return same.max { votes($0) < votes($1) }
    }

    /// Guests are written in many ways, so only the first artist counts.
    static func isBy(_ mine: String, _ theirs: String) -> Bool {
        func folded(_ text: String) -> String {
            text.replacing(/[\(\[]?\b(feat|ft)\b.*/.ignoresCase(), with: "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
        }
        func starts(_ long: String, _ short: String) -> Bool {
            !short.isEmpty && long.hasPrefix(short) && long.dropFirst(short.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
        }
        let (mine, theirs) = (folded(mine), folded(theirs))
        return starts(mine, theirs) || starts(theirs, mine)
    }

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
        let (data, response) = try await URLSession.shared.data(for: Online.request(parts.url!, timeout: 15))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(type, from: data)
    }
}
