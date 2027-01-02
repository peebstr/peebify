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
        var end: Double?
        var background: [Line]?

        var isSung: Bool { background != nil || text.contains { $0.isLetter || $0.isNumber } }
        var isBreak: Bool { !isSung && end != nil }
        // shortcut: without an end these seconds are a guess, so a break can start early or late. Measure the singing if that happens too often.
        var sungUntil: Double { end ?? words?.last.map { $0.time + 2 } ?? (time ?? 0) + 4 }

        func moved(by seconds: Double) -> Line {
            func move(_ time: Double) -> Double { max(0, time + seconds) }
            return Line(time: time.map(move), text: text, words: words?.map { Word(time: move($0.time), text: $0.text) }, end: end.map(move), background: background?.map { $0.moved(by: seconds) })
        }
    }

    var lines: [Line]
    var lacksWords: Bool?
    // Missing in files saved by older versions, which put background vocals in brackets at the end of the line.
    var splitsBackground: Bool?
    var isSynced: Bool { lines.first?.time != nil }
    var hasWords: Bool { lines.contains { $0.words != nil } }
    var hasBackground: Bool { lines.contains { $0.background != nil } }
    var mayHideBackground: Bool { splitsBackground != true && !hasBackground && lines.contains { $0.words != nil && $0.text.hasSuffix(")") } }

    init(lines: [Line]) { self.lines = lines }

    init(text: String) {
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var offset = 0.0
        var timed: [Line] = []
        var latest: (start: Double, copies: Range<Int>)?
        for row in rows {
            if let tag = row.firstMatch(of: #/^\[offset:\s*([+-]?\d+)\]/#.ignoresCase()) { offset = (Double(tag.1) ?? 0) / 1000 }
            if let latest, let tag = row.wholeMatch(of: #/\[bg:(.*)\]/#) {
                var line = Self.line(tag.1.trimmingCharacters(in: .whitespaces), from: latest.start)
                guard !line.text.isEmpty else { continue }
                line.time = line.words?.first?.time ?? line.time
                for copy in latest.copies { timed[copy].background = (timed[copy].background ?? []) + [line.moved(by: timed[copy].time! - latest.start)] }
                continue
            }
            guard let stamps = row.prefixMatch(of: #/(?:\[\d+:\d+(?:[.:]\d+)?\]\s*)+/#) else { continue }
            let rest = String(row[stamps.range.upperBound...])
            let times = stamps.output.matches(of: #/\[(\d+):(\d+)(?:[.:](\d+))?\]/#).map { Self.seconds($0.1, $0.2, $0.3) }
            let line = Self.line(rest, from: times[0])
            latest = (times[0], timed.count..<timed.count + times.count)
            timed += times.map { line.moved(by: $0 - times[0]) }
        }
        if timed.isEmpty {
            let plain = rows.filter { $0.wholeMatch(of: #/\[[a-zA-Z#]+:.*\]/#) == nil }.joined(separator: "\n")
            lines = plain.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
                .map { Line(text: String($0)) }
        } else {
            // A positive offset means the lyrics show sooner.
            lines = timed.map { $0.moved(by: -offset) }.sorted { $0.time! < $1.time! }
        }
    }

    private static func line(_ text: String, from start: Double) -> Line {
        let words = words(text, from: start)
        guard !words.isEmpty else { return Line(time: start, text: text.replacing(#/<\d+:\d+(?:[.:]\d+)?>\s*/#, with: "")) }
        let end = text.firstMatch(of: #/<(\d+):(\d+)(?:[.:](\d+))?>\s*$/#).map { seconds($0.1, $0.2, $0.3) }
        return Line(time: start, text: words.map(\.text).joined(), words: words, end: end)
    }

    private static func seconds(_ minutes: Substring, _ seconds: Substring, _ fraction: Substring?) -> Double {
        (Double(minutes) ?? 0) * 60 + (Double(seconds) ?? 0) + (fraction.flatMap { Double("0.\($0)") } ?? 0)
    }

    private static func words(_ text: String, from start: Double) -> [Word] {
        let stamps = text.matches(of: #/<(\d+):(\d+)(?:[.:](\d+))?>([^<]*)/#)
        guard let first = stamps.first else { return [] }
        // Some files name the singer there.
        let opening = text[..<first.range.lowerBound].replacing(#/^\s*v\d+:/#, with: "")
        return words([(start, String(opening))] + stamps.map { (seconds($0.1, $0.2, $0.3), String($0.4)) })
    }

    static func words(_ parts: [(time: Double, text: String)]) -> [Word] {
        var words: [Word] = []
        for part in parts {
            let text = part.text.trimmingCharacters(in: .whitespaces)
            if part.text.first?.isWhitespace == true, let last = words.last, !last.text.hasSuffix(" ") { words[words.count - 1].text += " " }
            if !text.isEmpty { words.append(Word(time: part.time, text: text + (part.text.last?.isWhitespace == true ? " " : ""))) }
        }
        if let last = words.indices.last { words[last].text = words[last].text.trimmingCharacters(in: .whitespaces) }
        return words
    }

    func withBreaks() -> Lyrics {
        guard isSynced else { return self }
        let shortest = 10.0
        var result: [Line] = [], sungUntil = 0.0, backgroundUntil = 0.0
        for (place, line) in lines.enumerated() {
            guard let time = line.time else { continue }
            if line.isSung {
                if result.last?.isBreak != true, place == 0 || lines[place - 1].isSung, time - sungUntil > shortest { result.append(Line(time: sungUntil, text: "", end: time)) }
                result.append(line)
                backgroundUntil = max(backgroundUntil, line.background?.map(\.sungUntil).max() ?? 0)
                sungUntil = max(sungUntil, line.sungUntil, backgroundUntil)
            } else if result.last?.isBreak != true {
                let next = lines[place...].first(where: \.isSung)?.time
                // Some files end every line with an empty one.
                if let next, next - time < 3 { continue }
                let quiet = max(time, backgroundUntil)
                result.append(next.map { $0 - quiet > shortest } == true ? Line(time: quiet, text: "", end: next) : line)
            }
        }
        var copy = self
        copy.lines = result
        return copy
    }

    func index(at time: Double) -> Int? { lines.lastIndex { ($0.time ?? .infinity) <= time } }

    func background(at time: Double) -> Set<Line> {
        let fadeIn = 0.5
        return Set(lines.flatMap { $0.background ?? [] }.filter { $0.words != nil && ($0.time ?? .infinity) - fadeIn <= time && time < $0.sungUntil })
    }
}

extension Lyrics {
    static let onlineKey = "onlineLyrics"

    private static func file(for track: Track) -> URL {
        Storage.lyrics.appending(path: SHA256.hash(data: Data(track.id.utf8)).hex + ".json")
    }

    func save(for track: Track) throws {
        var copy = self
        copy.splitsBackground = true
        try JSONEncoder().encode(copy).write(to: Self.file(for: track), options: .atomic)
    }

    static func ofAnotherLength(_ track: Track) async -> LRCLIB.Offer? {
        guard UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true, track.duration >= 1 else { return nil }
        return try? await LRCLIB.ofAnotherLength(track)
    }

    @concurrent static func find(_ track: Track, file: URL?, server: Server?, again: Bool = false) async throws -> Lyrics? {
        let old = (try? Data(contentsOf: Self.file(for: track))).flatMap { try? JSONDecoder().decode(Lyrics.self, from: $0) }
        if let old, !again { return old }

        var own = file.flatMap(embedded), missedServer = false
        // The copy on the server can have got better lyrics since the download.
        if own?.isSynced != true || again && own?.hasBackground != true, track.importedPath == nil {
            do {
                if let found = try await server?.lyrics(track), own == nil || found.hasWords || found.isSynced && own?.isSynced != true { own = found }
            } catch { missedServer = true }
        }
        if let old, old.hasWords, own?.hasWords != true {
            guard track.duration >= 1, UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true, let key = Paxsenix.key else { return old }
            do {
                let found = try await Paxsenix.lyrics(track, like: own ?? old, key: key)
                if let found, found.hasWords {
                    try? found.save(for: track)
                    return found
                }
                if !missedServer { try? old.save(for: track) }
            } catch {}
            return old
        }
        var result = own
        if own?.isSynced != true {
            guard UserDefaults.standard.object(forKey: onlineKey) as? Bool ?? true else { return own ?? old }
            do {
                if let found = try await LRCLIB.lyrics(track), own == nil || found.isSynced { result = found }
            } catch {
                if let own { return own }
                if let found = await timed(nil, for: track) { return found }
                throw error
            }
        }
        try? result?.save(for: track)
        return result ?? old
    }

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
        return found.first(where: \.hasWords) ?? found.first(where: \.isSynced) ?? found.first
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
        parts.percentEncodedQuery = parts.queryWithEscapedPlus
        let (data, response) = try await URLSession.shared.data(for: Online.request(parts.url!, timeout: 15))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(type, from: data)
    }
}
