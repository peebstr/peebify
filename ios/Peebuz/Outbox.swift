import Foundation

/// Favorites and plays the server hasn't been told about yet.
struct Outbox: Codable, Equatable {
    struct Play: Codable, Equatable {
        let id: String
        let start: Date
    }

    var favorites: [String: Bool] = [:]
    var plays: [Play] = []

    var isEmpty: Bool { favorites.isEmpty && plays.isEmpty }

    /// The server's favorites, with unsent changes and imported files kept as they are here.
    func merged(server: Set<String>, local: Set<String>) -> Set<String> {
        let changed = favorites.filter { $0.value }.keys
        return server.filter { favorites[$0] == nil }.union(changed).union(local.filter(Track.isImported))
    }
}

extension UserDefaults {
    func value<Value: Decodable>(_ type: Value.Type, for key: String) -> Value? {
        data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func save(_ value: some Encodable, for key: String) { set(try? JSONEncoder().encode(value), forKey: key) }
}
