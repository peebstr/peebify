import Foundation

struct Find: Identifiable, Hashable, Codable {
    var user: String
    var path: String
    var size: UInt64
    var bitRate = 0
    var duration = 0
    var sampleRate = 0
    var bitDepth = 0
    var hasSlot = false
    var queued = 0
    /// Bytes a second they usually upload at. Optional so that older saved downloads still load.
    var speed: Int?

    var id: String { user + "\u{1F}" + path }
    var name: String { parts.last ?? path }
    var title: String { (name as NSString).deletingPathExtension.replacing("_", with: " ") }
    var folder: String { parts.dropLast().last ?? "" }
    var folderPath: String { path.lastIndex(of: "\\").map { String(path[..<$0]) } ?? "" }
    var format: String { (name as NSString).pathExtension.uppercased() }
    var isLossless: Bool { ["FLAC", "ALAC", "WAV", "AIFF", "AIF"].contains(format) }

    /// Sizes come from strangers, and iOS crashes when asked to show one that's too large.
    static let largest: UInt64 = 2_000_000_000

    var isPlayable: Bool { size <= Self.largest && Importer.extensions.contains(format.lowercased()) }

    private var parts: [String] { path.split(separator: "\\").map(String.init) }

    var quality: String {
        if bitDepth > 0, sampleRate > 0 { return "\(format) \(bitDepth)/\(Track.number(sampleRate))" }
        return bitRate > 0 ? "\(format) \(bitRate)" : format
    }

    /// Recorded from a record. "LP" alone can be part of an album's name.
    var isVinyl: Bool {
        let words = path.lowercased().split { !$0.isLetter }
        return words.contains("vinyl") || words.contains("needledrop") || (sampleRate > 48000 && words.contains("lp"))
    }

    static func plain(_ text: String) -> String {
        let base = text.replacing(/[\(\[]?\b(feat|ft)\b.*/.ignoresCase(), with: "")
        return String(String.UnicodeScalarView(base.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)))
    }

    var titles: [String] {
        let base = (name as NSString).deletingPathExtension
        let last = base.components(separatedBy: " - ").last ?? base
        return [base, last].flatMap { [$0, $0.replacing(/^\d{1,3}([-.]\d{1,2})?[\s\-._]+/, with: "")] }.map(Self.plain).filter { !$0.isEmpty }
    }

    func isBetter(than track: Track) -> Bool {
        let theirs = isLossless ? (1, bitDepth, sampleRate) : (0, bitRate, 0)
        let isOwnLossless = track.bitDepth > 0
        let own = isOwnLossless ? (1, track.bitDepth, track.sampleRate) : (0, track.bitRate, 0)
        return (isLossless ? bitDepth > 0 : bitRate > 0) && theirs > own
    }

    static func ranked(_ finds: [Find]) -> [Find] {
        func score(_ find: Find) -> (Int, Int, Int, UInt64) {
            find.isLossless ? (1, find.bitDepth, find.sampleRate, find.size) : (0, find.bitRate, find.sampleRate, find.size)
        }
        func hurry(_ find: Find) -> (Int, Int) { (find.hasSlot ? 1 : 0, find.speed ?? 0) }
        // Scored once each, since popular searches bring 20,000 files.
        return finds.map { (find: $0, score: score($0)) }
            .sorted { $0.score == $1.score ? hurry($0.find) > hurry($1.find) : $0.score > $1.score }
            .map(\.find)
    }

    /// Where a download is saved. Names come from strangers, so nothing in them may leave the folder.
    var safePath: String {
        let base = Self.clean((name as NSString).deletingPathExtension)
        let folder = Self.clean(folder)
        return "Soulseek/\(folder.isEmpty ? "Unsorted" : folder)/\(base.isEmpty ? "Untitled" : base).\(Self.clean(format.lowercased()))"
    }

    private static func clean(_ text: String) -> String {
        let kept = text.map { "/:\\".contains($0) || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "_" : $0 }
        var name = String(String(kept).drop { $0 == "." || $0 == " " }.prefix(120))
        // iOS allows 255 bytes, and an ending such as " (2).flac" has to fit too.
        while name.utf8.count > 240 { name.removeLast() }
        return name
    }

    func path(taggedWith tags: [String: String]) -> String {
        func number(_ tag: String) -> Int { tags[tag].flatMap { Int($0.prefix { $0.isNumber }) } ?? 0 }
        let artist = Self.clean(tags["ALBUMARTIST"] ?? tags["ALBUM_ARTIST"] ?? ""), album = Self.clean(tags["ALBUM"] ?? "")
        let title = tags["TITLE"] ?? "", track = number("TRACKNUMBER"), disc = number("DISCNUMBER")
        guard !artist.isEmpty, !album.isEmpty, !title.isBlank, track > 0 else { return safePath }
        let place = (disc > 1 ? "\(disc)-" : "") + (track < 10 ? "0" : "") + "\(track)"
        return "Soulseek/\(artist)/\(album)/\(Self.clean("\(place) - \(title)")).flac"
    }

    /// Moves a finished download into the library and returns its path there. Never replaces a song.
    func store(_ download: URL, in root: URL = Storage.imports) throws -> String {
        let manager = FileManager.default
        let path = path(taggedWith: format == "FLAC" ? FLACFile(url: download)?.tags ?? [:] : [:]) as NSString
        var (place, copy) = (path as String, 1)
        while manager.fileExists(atPath: root.appending(path: place).path(percentEncoded: false)) {
            if Self.isSameSound(download, root.appending(path: place)) {
                try manager.removeItem(at: download)
                return place
            }
            copy += 1
            place = "\(path.deletingPathExtension) (\(copy)).\(path.pathExtension)"
        }
        let target = root.appending(path: place)
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: download, to: target)
        return place
    }

    private static func isSameSound(_ one: URL, _ other: URL) -> Bool {
        if FileManager.default.contentsEqual(atPath: one.path(percentEncoded: false), andPath: other.path(percentEncoded: false)) { return true }
        func sound(_ file: URL) -> (checksum: Data, size: Int)? {
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped), let head = try? FLACHead(data) else { return nil }
            return (head.streamInfo.suffix(16), data.count - head.size)
        }
        // An encoder that skips the checksum leaves zeros. The size tells a cut off file from a whole one.
        guard let (one, other) = sound(one).flatMap({ one in sound(other).map { (one, $0) } }) else { return false }
        return one == other && one.checksum.contains { $0 != 0 }
    }

    static func add(name: String, size: UInt64, attributes: [(UInt32, Int)], to packet: inout Packet) {
        packet.add(UInt8(1))
        packet.add(name)
        packet.add(size)
        packet.add("")
        packet.add(UInt32(attributes.count))
        for (code, value) in attributes {
            packet.add(code)
            packet.add(UInt32(clamping: value))
        }
    }

    static func read(_ data: inout Unpacker, user: String) throws -> Find {
        _ = try data.u8()
        var find = Find(user: user, path: try data.string(), size: try data.u64())
        _ = try data.string()
        for _ in 0..<(try data.u32()) {
            let (code, value) = (try data.u32(), Int(try data.u32()))
            switch code {
            case 0: find.bitRate = value
            case 1: find.duration = value
            case 4: find.sampleRate = value
            case 5: find.bitDepth = value
            default: break
            }
        }
        if find.bitRate == 0, find.duration > 0 { find.bitRate = Int(clamping: find.size / UInt64(find.duration) / 125) }
        return find
    }

    static func skip(_ data: inout Unpacker) throws {
        _ = try data.u8()
        _ = try data.bytes(Int(try data.u32()))
        _ = try data.u64()
        _ = try data.bytes(Int(try data.u32()))
        _ = try data.bytes(Int(try data.u32()) * 8)
    }

    static func reply(_ data: Data) throws -> (token: UInt32, finds: [Find]) {
        var data = Unpacker(data)
        let user = try data.string()
        let token = try data.u32()
        var finds: [Find] = []
        for _ in 0..<(try data.u32()) {
            let find = try read(&data, user: user)
            if find.isPlayable { finds.append(find) }
        }
        let hasSlot = try data.bool()
        let speed = Int(try data.u32())
        let queued = Int(try data.u32())
        for index in finds.indices { (finds[index].hasSlot, finds[index].speed, finds[index].queued) = (hasSlot, speed, queued) }
        return (token, finds)
    }
}

struct FindGroup: Identifiable {
    let best: Find
    var finds: [Find]
    var id: String { Self.key(best) }

    private static func key(_ find: Find) -> String { find.user + "\u{1F}" + find.folderPath }

    static func grouped(_ ranked: [Find]) -> [FindGroup] {
        var places: [String: Int] = [:]
        var groups: [FindGroup] = []
        for find in ranked {
            if let place = places[key(find)] { groups[place].finds.append(find) } else {
                places[key(find)] = groups.count
                groups.append(FindGroup(best: find, finds: [find]))
            }
        }
        for index in groups.indices { groups[index].finds.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return groups
    }
}

struct Meter {
    private static let window = 5.0
    private var points: [(time: Date, bytes: UInt64)] = []

    mutating func add(_ bytes: UInt64, at time: Date = .now) {
        while points.count > 1, time.timeIntervalSince(points[1].time) > Self.window { points.removeFirst() }
        points.append((time, bytes))
    }

    func speed(at now: Date = .now) -> Double? {
        guard let first = points.first, let last = points.last, points.count > 1 else { return nil }
        guard now.timeIntervalSince(last.time) < Self.window else { return 0 }
        return Double(last.bytes - first.bytes) / max(now.timeIntervalSince(first.time), 0.25)
    }
}

struct Shares: Sendable {
    struct File: Sendable {
        let url: URL
        let size: UInt64
        let attributes: [(UInt32, Int)]
    }

    private(set) var folders: [String: [String: File]] = [:]
    var count: Int { folders.values.reduce(0) { $0 + $1.count } }

    init() {}

    init(_ songs: [(track: Track, url: URL)]) {
        func clean(_ text: String) -> String { text.replacing("\\", with: "_").replacing("/", with: "_") }
        for (track, url) in songs {
            guard let size = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? UInt64 else { continue }
            let folder = "Music\\\(clean(track.albumArtist))\\\(clean(track.album))"
            let number = track.number > 0 ? String(format: "%02d ", track.number) : ""
            var name = "\(number)\(clean(track.title)).\(url.pathExtension.lowercased())"
            if folders[folder]?[name] != nil { name = "\(track.disc)-\(folders[folder]!.count) \(name)" }
            let duration: [(UInt32, Int)] = [(1, Int(track.duration))]
            folders[folder, default: [:]][name] = File(
                url: url, size: size,
                attributes: track.bitDepth > 0 ? duration + [(4, track.sampleRate), (5, track.bitDepth)] : [(0, track.bitRate)] + duration
            )
        }
    }

    func file(_ path: String) -> File? {
        guard let cut = path.lastIndex(of: "\\") else { return nil }
        return folders[String(path[..<cut])]?[String(path[path.index(after: cut)...])]
    }

    var listing: Packet {
        var packet = Packet()
        packet.add(UInt32(folders.count))
        for folder in folders.keys.sorted() { add(folder, to: &packet) }
        packet.add(UInt32(0))
        packet.add(UInt32(0))
        return packet
    }

    func listing(of folder: String, token: UInt32) -> Packet {
        var packet = Packet()
        packet.add(token)
        packet.add(folder)
        packet.add(UInt32(folders[folder] == nil ? 0 : 1))
        if folders[folder] != nil { add(folder, to: &packet) }
        return packet
    }

    private func add(_ folder: String, to packet: inout Packet) {
        let files = folders[folder] ?? [:]
        packet.add(folder)
        packet.add(UInt32(files.count))
        for (name, file) in files.sorted(by: { $0.key < $1.key }) {
            Find.add(name: name, size: file.size, attributes: file.attributes, to: &packet)
        }
    }
}
