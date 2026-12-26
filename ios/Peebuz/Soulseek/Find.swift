import Foundation

/// A file another user offers.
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

    var isPlayable: Bool { Importer.extensions.contains(format.lowercased()) }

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

    /// Letters and digits only, without guests, so different spellings match.
    static func plain(_ text: String) -> String {
        let base = text.replacing(/[\(\[]?\b(feat|ft)\b.*/.ignoresCase(), with: "")
        return String(String.UnicodeScalarView(base.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)))
    }

    /// What the song may be called, going by the file's name.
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

    /// Best quality first, then the larger file, then whoever can send it now, then the faster one.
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
        func clean(_ text: String) -> String {
            let kept = text.map { "/:\\".contains($0) || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } ? "_" : $0 }
            return String(String(kept).drop { $0 == "." || $0 == " " }.prefix(120))
        }
        let base = clean((name as NSString).deletingPathExtension)
        let folder = clean(folder)
        return "Soulseek/\(folder.isEmpty ? "Unsorted" : folder)/\(base.isEmpty ? "Untitled" : base).\(clean(format.lowercased()))"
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

    /// Reads a search reply that has been unpacked. Keeps only files Peebuz can play.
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

/// Files from one person's folder.
struct FindGroup: Identifiable {
    let best: Find
    var finds: [Find]
    var id: String { Self.key(best) }

    private static func key(_ find: Find) -> String { find.user + "\u{1F}" + find.folderPath }

    /// Keeps the order of the best file in each folder.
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

/// How fast a download is going, over the last few seconds.
struct Meter {
    private static let window = 5.0
    private var points: [(time: Date, bytes: UInt64)] = []

    mutating func add(_ bytes: UInt64, at time: Date = .now) {
        // One older point stays, to measure the full window from.
        while points.count > 1, time.timeIntervalSince(points[1].time) > Self.window { points.removeFirst() }
        points.append((time, bytes))
    }

    /// Bytes a second. Falls to zero when nothing arrives any more.
    func speed(at now: Date = .now) -> Double? {
        guard let first = points.first, let last = points.last, points.count > 1 else { return nil }
        guard now.timeIntervalSince(last.time) < Self.window else { return 0 }
        return Double(last.bytes - first.bytes) / max(now.timeIntervalSince(first.time), 0.25)
    }
}

/// The songs on this iPhone, as other users see them.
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
