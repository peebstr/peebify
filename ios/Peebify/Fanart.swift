import Foundation

enum Fanart {
    struct Reply: Decodable {
        struct Picture: Decodable { let url: String, likes: String? }
        let artistthumb: [Picture]?

        var best: URL? { artistthumb?.max { Int($0.likes ?? "") ?? 0 < Int($1.likes ?? "") ?? 0 }.flatMap { URL(string: $0.url) } }
    }

    static let home = URL(string: "https://fanart.tv")!
    static let service = KeyService(
        name: "fanart.tv", slot: "fanart", home: home,
        about: "Optional. Adds artist photos from fanart.tv, which gets this key and the artist's MusicBrainz id when your server has no photo. You can get a key on their website. It's kept in this iPhone's keychain."
    ) { key in
        // Any artist will do.
        _ = try await artist("f4a31f0a-51dd-4fa7-986d-3095c40c5ed9", key: key)
    }
    static var key: String? { service.key }

    /// In a header, because addresses end up in logs and errors.
    static func request(_ id: String, key: String, header: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://webservice.fanart.tv/v3.2/music")!.appending(path: id), timeoutInterval: 15)
        request.setValue(key, forHTTPHeaderField: header)
        return request
    }

    static func artist(_ id: String, key: String) async throws -> Reply? {
        // It has personal keys and project keys, and doesn't tell which one this is.
        for header in ["client-key", "api-key"] {
            let (data, response) = try await URLSession.shared.data(for: request(id, key: key, header: header))
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return try JSONDecoder().decode(Reply.self, from: data)
            case 404: return nil
            case 401, 403: continue
            default: throw URLError(.badServerResponse)
            }
        }
        throw KeyService.Refused(name: service.name)
    }

    static func photo(_ id: String, key: String) async throws -> Data? {
        guard let url = try await artist(id, key: key)?.best else { return nil }
        return try await Online.data(URLRequest(url: url, timeoutInterval: 15))
    }
}
