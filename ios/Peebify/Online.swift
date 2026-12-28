import Foundation

enum Online {
    /// MusicBrainz slows down apps that don't say who they are.
    static let agent = "Peebify/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0") (https://github.com/peebstr/peebify)"

    static func request(_ url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return request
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
