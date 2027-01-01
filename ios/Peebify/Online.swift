import Foundation

enum Online {
    /// MusicBrainz slows down apps that don't say who they are.
    static let agent = "Peebify/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0") (https://github.com/peebstr/peebify)"

    static func request(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

/// Its terms allow keeping what the API returns, with a link back. An app in an app store needs a paid key.
enum AudioDB {
    static let home = URL(string: "https://www.theaudiodb.com")!

    static func get<Reply: Decodable>(_ type: Reply.Type, _ page: String, _ query: (name: String, value: String)) async throws -> Reply {
        // 123 is the key it gives everyone. It allows 30 requests a minute.
        var parts = URLComponents(string: "https://www.theaudiodb.com/api/v1/json/123/\(page).php")!
        parts.queryItems = [URLQueryItem(name: query.name, value: query.value)]
        parts.percentEncodedQuery = parts.queryWithEscapedPlus
        return try JSONDecoder().decode(type, from: try await Online.data(URLRequest(url: parts.url!, timeoutInterval: 15)))
    }
}

actor Pace {
    private let gap: Duration
    private var next = ContinuousClock.now

    init(_ gap: Duration) { self.gap = gap }

    func wait() async throws {
        let turn = max(.now, next)
        next = turn + gap
        try await Task.sleep(until: turn)
    }
}

extension URLComponents {
    /// It leaves "+" alone, and servers read that as a space.
    var queryWithEscapedPlus: String? { percentEncodedQuery?.replacing("+", with: "%2B") }
}
