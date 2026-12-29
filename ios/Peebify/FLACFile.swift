import Foundation

struct FLACFile {
    private(set) var sampleRate = 0
    private(set) var bitDepth = 0
    private(set) var duration = 0.0
    private(set) var tags: [String: String] = [:]
    private(set) var artists: [String] = []
    private(set) var picture: Data?

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        var reader = Reader(data: data)
        if data.starts(with: Data("ID3".utf8)) {
            guard reader.skip(6), let size = reader.bytes(4) else { return nil }
            guard reader.skip(size.reduce(0) { $0 << 7 | Int($1 & 0x7F) }) else { return nil }
        }
        guard reader.bytes(4) == Data("fLaC".utf8) else { return nil }

        var last = false
        while !last {
            guard let header = reader.uint(4), let block = reader.bytes(Int(header & 0xFFFFFF)) else { break }
            last = header >> 31 == 1
            switch header >> 24 & 0x7F {
            case 0: readStreamInfo(block)
            case 4: readTags(block)
            case 6: readPicture(block)
            default: break
            }
        }
        guard sampleRate > 0 else { return nil }
    }

    private mutating func readStreamInfo(_ block: Data) {
        var reader = Reader(data: block)
        // Bits: 20 sample rate, 3 channels, 5 depth, 36 sample count.
        guard reader.skip(10), let high = reader.uint(4), let low = reader.uint(4) else { return }
        sampleRate = Int(high >> 12)
        bitDepth = Int(high >> 4 & 0x1F) + 1
        let samples = UInt64(high & 0xF) << 32 | UInt64(low)
        if sampleRate > 0 { duration = Double(samples) / Double(sampleRate) }
    }

    private mutating func readTags(_ block: Data) {
        var reader = Reader(data: block)
        guard let vendor = reader.uint(4, littleEndian: true), reader.skip(Int(vendor)),
              let count = reader.uint(4, littleEndian: true) else { return }
        for _ in 0..<count {
            guard let length = reader.uint(4, littleEndian: true), let bytes = reader.bytes(Int(length)) else { return }
            let pair = String(decoding: bytes, as: UTF8.self).split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let key = pair[0].uppercased()
            // Joined, "Tyler, The Creator" would look like two.
            if key == "ARTISTS" { artists.append(String(pair[1])) }
            tags[key] = tags[key].map { "\($0), \(pair[1])" } ?? String(pair[1])
        }
    }

    private mutating func readPicture(_ block: Data) {
        var reader = Reader(data: block)
        guard let kind = reader.uint(4), picture == nil || kind == 3,
              let mime = reader.uint(4), reader.skip(Int(mime)),
              let description = reader.uint(4), reader.skip(Int(description) + 16),
              let length = reader.uint(4), let bytes = reader.bytes(Int(length)) else { return }
        picture = bytes
    }

    struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ count: Int) -> Data? {
            guard count >= 0, count <= data.count - offset else { return nil }
            defer { offset += count }
            let start = data.startIndex + offset
            return Data(data[start..<start + count])
        }

        mutating func skip(_ count: Int) -> Bool {
            guard count >= 0, count <= data.count - offset else { return false }
            offset += count
            return true
        }

        mutating func uint(_ count: Int, littleEndian: Bool = false) -> UInt32? {
            guard let bytes = bytes(count) else { return nil }
            return (littleEndian ? Data(bytes.reversed()) : bytes).reduce(0) { $0 << 8 | UInt32($1) }
        }
    }
}
