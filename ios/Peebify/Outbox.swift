import Foundation

struct Outbox: Codable, Equatable {
    struct Play: Codable, Equatable {
        let id: String
        let start: Date
        var refusals: Int?
    }

    var favorites: [String: Bool] = [:]
    var plays: [Play] = []

    private var refusedFavorites: [String: Int]?

    init(favorites: [String: Bool] = [:], plays: [Play] = []) { (self.favorites, self.plays) = (favorites, plays) }

    /// A busy server can refuse something once.
    mutating func givesUp(on play: Play) -> Bool {
        guard let place = plays.firstIndex(of: play) else { return false }
        plays[place].refusals = (play.refusals ?? 0) + 1
        guard plays[place].refusals! >= 3 else { return false }
        plays.remove(at: place)
        return true
    }

    mutating func givesUp(onFavorite id: String) -> Bool {
        let count = (refusedFavorites?[id] ?? 0) + 1
        guard count >= 3 else {
            refusedFavorites = (refusedFavorites ?? [:]).merging([id: count]) { $1 }
            return false
        }
        refusedFavorites?[id] = nil
        favorites[id] = nil
        return true
    }

    var isEmpty: Bool { favorites.isEmpty && plays.isEmpty }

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
