import Foundation
import zlib

/// Soulseek's format: little-endian numbers, and strings with their length in front.
struct Packet {
    private(set) var data = Data()

    init() {}
    init(_ code: UInt32) { add(code) }

    mutating func add(_ value: UInt8) { data.append(value) }
    mutating func add(_ value: Bool) { data.append(value ? 1 : 0) }
    mutating func add(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func add(_ value: String) {
        add(UInt32(value.utf8.count))
        data.append(contentsOf: value.utf8)
    }

    var framed: Data {
        var frame = Packet()
        frame.add(UInt32(data.count))
        return frame.data + data
    }
}

/// Everything here comes from strangers, so every read is checked.
struct Unpacker {
    struct Malformed: LocalizedError { var errorDescription: String? { "The other side sent something unreadable." } }

    private let data: Data
    private var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var rest: Data { data[offset...] }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= data.endIndex - offset else { throw Malformed() }
        defer { offset += count }
        return data[offset..<offset + count]
    }

    mutating func u8() throws -> UInt8 { try bytes(1).first! }
    mutating func bool() throws -> Bool { try u8() != 0 }
    mutating func u32() throws -> UInt32 { UInt32(try number(4)) }
    mutating func u64() throws -> UInt64 { try number(8) }

    mutating func string() throws -> String {
        let raw = try bytes(Int(try u32()))
        // shortcut: a name that isn't UTF-8 is sent back as UTF-8, keep the original bytes if such downloads get refused
        return String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
    }

    private mutating func number(_ size: Int) throws -> UInt64 {
        try bytes(size).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}

enum Zlib {
    static func compress(_ data: Data) -> Data {
        var size = compressBound(uLong(data.count))
        var out = Data(count: Int(size))
        let status = out.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                zlib.compress(target.bindMemory(to: Bytef.self).baseAddress, &size, source.bindMemory(to: Bytef.self).baseAddress, uLong(data.count))
            }
        }
        return status == Z_OK ? out.prefix(Int(size)) : Data()
    }

    /// The limit stops a tiny message from unpacking into gigabytes.
    static func expand(_ data: Data, limit: Int = 32_000_000, onlyStart: Bool = false) throws -> Data {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Unpacker.Malformed() }
        defer { inflateEnd(&stream) }
        var input = [UInt8](data)
        var chunk = [UInt8](repeating: 0, count: 65536)
        var out = Data()
        let inputCount = input.count
        try input.withUnsafeMutableBufferPointer { source in
            stream.next_in = source.baseAddress
            stream.avail_in = uInt(inputCount)
            var status = Z_OK
            while status != Z_STREAM_END {
                let written = chunk.withUnsafeMutableBufferPointer { target in
                    stream.next_out = target.baseAddress
                    stream.avail_out = uInt(target.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return target.count - Int(stream.avail_out)
                }
                guard status == Z_OK || status == Z_STREAM_END, written > 0 || status == Z_STREAM_END,
                      out.count + written <= limit else { throw Unpacker.Malformed() }
                out.append(contentsOf: chunk.prefix(written))
                if onlyStart { return }
            }
        }
        return out
    }
}
