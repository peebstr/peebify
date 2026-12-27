import Foundation
import Network

/// Some mobile networks only have IPv6, and reach IPv4 addresses by putting a prefix in front (NAT64).
/// Soulseek gives out other people's addresses as IPv4, so without this nobody can be reached there.
enum Translation {
    /// The network's prefix, or nil when it doesn't need one. Nothing is sent to the address used to ask.
    @concurrent static func prefix() async -> Data? {
        // iOS translates by itself, but maybe not while a VPN adds an IPv4 address. The network's own answer still has it then.
        resolve("1.1.1.1", AF_UNSPEC, AI_DEFAULT).lazy.compactMap { prefix(in: $0, of: [1, 1, 1, 1]) }.first
            ?? resolve("ipv4only.arpa", AF_INET6, 0).lazy.compactMap { prefix(in: $0, of: [192, 0, 0, 170]) ?? prefix(in: $0, of: [192, 0, 0, 171]) }.first
    }

    // shortcut: only 96-bit prefixes, read the others in RFC 6052 if a network turns up that uses them
    static func prefix(in address: Data, of known: [UInt8]) -> Data? {
        // ::ffff:1.2.3.4 is IPv4 in disguise, not a translation.
        guard address.count == 16, Array(address.suffix(4)) == known, Array(address.prefix(12)) != Array(repeating: 0, count: 10) + [255, 255] else { return nil }
        return Data(address.prefix(12))
    }

    static func host(_ address: String, _ prefix: Data?) -> String {
        guard let prefix, let old = IPv4Address(address), !old.isLoopback, let new = IPv6Address(prefix + old.rawValue) else { return address }
        return "\(new)"
    }

    /// Which kinds of address each network interface has, such as "pdp_ip0 IPv6". The path's own flags for this can be wrong.
    static func interfaces() -> String {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return "unknown" }
        defer { freeifaddrs(first) }
        var found: [String: Set<String>] = [:]
        for item in sequence(first: first, next: { $0?.pointee.ifa_next }).prefix(while: { $0 != nil }) {
            guard let item, let address = item.pointee.ifa_addr, item.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: item.pointee.ifa_name)
            if address.pointee.sa_family == AF_INET { found[name, default: []].insert("IPv4") }
            if address.pointee.sa_family == AF_INET6 {
                let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Data($0) } }
                // Every interface has a link-local one, which doesn't reach the internet.
                if IPv6Address(bytes)?.isLinkLocal == false { found[name, default: []].insert("IPv6") }
            }
        }
        return found.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.sorted().joined(separator: "+"))" }.joined(separator: ", ")
    }

    private static func resolve(_ name: String, _ family: Int32, _ flags: Int32) -> [Data] {
        var hints = addrinfo()
        (hints.ai_family, hints.ai_flags, hints.ai_socktype) = (family, flags, SOCK_STREAM)
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &first) == 0 else { return [] }
        defer { freeaddrinfo(first) }
        return sequence(first: first) { $0?.pointee.ai_next }.prefix { $0 != nil }.compactMap { item in
            guard let item, item.pointee.ai_family == AF_INET6, let address = item.pointee.ai_addr else { return nil }
            return address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Data($0) } }
        }
    }
}
