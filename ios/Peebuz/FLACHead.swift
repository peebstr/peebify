import Foundation

/// Everything in a FLAC file before the sound. Blocks that aren't edited are written back as they were.
struct FLACHead {
    enum Failure: LocalizedError {
        case unreadable, tooLarge, copyDiffers, otherSong

        var errorDescription: String? {
            switch self {
            case .unreadable: "The file's tags are damaged."
            case .tooLarge: "The cover is too large for a FLAC file."
            case .copyDiffers: "The new copy didn't match the file, so the file was left alone."
            case .otherSong: "The file was replaced since you edited it."
            }
        }
    }

    /// Some files start with an ID3 tag.
    private let prefix: Data
    private var blocks: [(kind: UInt8, body: Data)] = []
    /// Where the sound starts in the file this was read from.
    let size: Int

    /// Stricter than `FLACFile`, because a mistake here would damage the song.
    init(_ data: Data) throws {
        var reader = FLACFile.Reader(data: data)
        if data.starts(with: Data("ID3".utf8)) {
            guard reader.skip(6), let size = reader.bytes(4), reader.skip(size.reduce(0) { $0 << 7 | Int($1 & 0x7F) }) else { throw Failure.unreadable }
        }
        prefix = Data(data.prefix(reader.offset))
        guard reader.bytes(4) == Data("fLaC".utf8) else { throw Failure.unreadable }
        var last = false
        while !last {
            guard let header = reader.uint(4), let body = reader.bytes(Int(header & 0xFFFFFF)) else { throw Failure.unreadable }
            last = header >> 31 == 1
            blocks.append((UInt8(header >> 24 & 0x7F), body))
        }
        size = reader.offset
        guard blocks[0].kind == 0 else { throw Failure.unreadable }
    }

    /// Includes a checksum of the sound, so it tells songs apart.
    var streamInfo: Data { blocks[0].body }

    func bytes() throws -> Data {
        var data = prefix + Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            guard block.body.count <= 0xFFFFFF else { throw Failure.tooLarge }
            data.append(block.kind | (index == blocks.count - 1 ? 0x80 : 0))
            data.append(Self.big(block.body.count).dropFirst())
            data.append(block.body)
        }
        return data
    }

    /// `others` are tags that say the same in another form, and would be wrong afterwards.
    mutating func set(_ name: String, _ value: String, dropping others: Set<String> = []) throws {
        let index = blocks.firstIndex { $0.kind == 4 }
        var reader = FLACFile.Reader(data: index.map { blocks[$0].body } ?? Self.little(0) + Self.little(0))
        guard let length = reader.uint(4, littleEndian: true), let vendor = reader.bytes(Int(length)),
              let count = reader.uint(4, littleEndian: true) else { throw Failure.unreadable }
        var tags: [Data] = []
        for _ in 0..<count {
            guard let length = reader.uint(4, littleEndian: true), let tag = reader.bytes(Int(length)) else { throw Failure.unreadable }
            tags.append(tag)
        }
        func key(_ tag: Data) -> String { String(decoding: tag.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self).uppercased() }
        let place = tags.firstIndex { key($0) == name } ?? tags.count
        if !value.isEmpty { tags.insert(Data("\(name)=\(value)".utf8), at: place) }
        tags = tags.enumerated().filter { !value.isEmpty && $0.offset == place || key($0.element) != name && !others.contains(key($0.element)) }.map(\.element)
        let body = tags.reduce(Self.little(vendor.count) + vendor + Self.little(tags.count)) { $0 + Self.little($1.count) + $1 }
        if let index { blocks[index].body = body } else { blocks.insert((4, body), at: 1) }
    }

    mutating func setCover(_ picture: Data) {
        let mime = picture.first == 0x89 ? "image/png" : picture.starts(with: Data("GIF".utf8)) ? "image/gif" : "image/jpeg"
        // The sizes are only hints, and 0 means unknown.
        let body = Self.big(3) + Self.big(mime.utf8.count) + Data(mime.utf8) + Self.big(0) + Data(count: 16) + Self.big(picture.count) + picture
        blocks.removeAll { $0.kind == 6 && $0.body.prefix(4) == Self.big(3) }
        blocks.insert((6, body), at: (blocks.firstIndex { $0.kind == 4 } ?? 0) + 1)
    }

    private static func little(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
    private static func big(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
}

extension FLACHead {
    /// Writes what differs from `track`, which is how the file reads now. The first time, the old head is kept in `backup`.
    static func write(_ edit: Edit, to file: URL, reading track: Track, backup: URL) throws {
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let old = try FLACHead(data)
        guard let tags = FLACFile(data: data)?.tags else { throw Failure.unreadable }
        let new = edit.applied(to: track)
        var head = old
        if new.title != track.title { try head.set("TITLE", new.title, dropping: ["TITLESORT"]) }
        if new.artist != track.artist { try head.set("ARTIST", new.artist, dropping: ["ARTISTS", "ARTISTSORT", "ARTISTSSORT"]) }
        if new.album != track.album { try head.set("ALBUM", new.album, dropping: ["ALBUMSORT"]) }
        // Without this tag, the artist counts.
        if new.albumArtist != tags["ALBUMARTIST"] ?? tags["ALBUM_ARTIST"] ?? new.artist {
            try head.set("ALBUMARTIST", new.albumArtist, dropping: ["ALBUM_ARTIST", "ALBUM ARTIST", "ALBUMARTISTS", "ALBUMARTISTSORT", "ALBUMARTISTSSORT"])
        }
        // "3/12" keeps its total.
        func number(_ value: Int, _ tag: String) -> String { value > 0 ? "\(value)" + (tags[tag]?.drop { $0 != "/" } ?? "") : "" }
        if new.number != track.number { try head.set("TRACKNUMBER", number(new.number, "TRACKNUMBER")) }
        if new.disc != track.disc { try head.set("DISCNUMBER", number(new.disc, "DISCNUMBER")) }
        if let id = new.coverID, id != track.coverID { head.setCover(try Data(contentsOf: Storage.artworkFile(id))) }

        let bytes = try head.bytes(), before = data.prefix(old.size)
        guard bytes != before else { return }
        // A backup of another song that had this name is no use.
        if (try? FLACHead(Data(contentsOf: backup)))?.streamInfo != old.streamInfo {
            try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try before.write(to: backup, options: .atomic)
        }
        try replace(file, data, from: old.size, with: bytes)
    }

    /// Makes the file what it was before the first edit.
    static func restore(_ file: URL, from backup: URL) throws {
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let head = try FLACHead(data), saved = try Data(contentsOf: backup)
        guard try FLACHead(saved).streamInfo == head.streamInfo else {
            try FileManager.default.removeItem(at: backup)
            throw Failure.otherSong
        }
        try replace(file, data, from: head.size, with: saved)
        try FileManager.default.removeItem(at: backup)
    }

    /// Writes a copy, checks it, then swaps it in, so a crash can't leave half a song.
    private static func replace(_ file: URL, _ data: Data, from start: Int, with head: Data) throws {
        let sound = data.dropFirst(start)
        // Every FLAC frame starts like this. Anything else means the tags were misread.
        guard sound.count > 1, sound[sound.startIndex] == 0xFF, sound[sound.startIndex + 1] & 0xFC == 0xF8 else { throw Failure.unreadable }
        let manager = FileManager.default
        let copy = manager.temporaryDirectory.appending(path: UUID().uuidString + ".flac")
        defer { try? manager.removeItem(at: copy) }
        try head.write(to: copy)
        let handle = try FileHandle(forWritingTo: copy)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: sound)
        try handle.synchronize()
        let written = try Data(contentsOf: copy, options: .alwaysMapped)
        guard written.prefix(head.count) == head, written.dropFirst(head.count) == sound else { throw Failure.copyDiffers }
        // "Recently added" goes by this date.
        let created = try manager.attributesOfItem(atPath: file.path(percentEncoded: false))[.creationDate]
        _ = try manager.replaceItemAt(file, withItemAt: copy)
        if let created { try? manager.setAttributes([.creationDate: created], ofItemAtPath: file.path(percentEncoded: false)) }
    }
}
