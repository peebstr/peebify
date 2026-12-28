import Foundation
import Network
import Synchronization

final class Link: @unchecked Sendable {
    struct Closed: LocalizedError { var errorDescription: String? { "The connection closed." } }
    struct TimedOut: LocalizedError { var errorDescription: String? { "No answer." } }
    struct TooLarge: LocalizedError { var errorDescription: String? { "They sent too much at once." } }
    struct NoMobileData: LocalizedError { var errorDescription: String? { "Mobile data is off for Peebify in the Settings app." } }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.peebify.link")
    private let lastActive = Mutex(ContinuousClock.now)
    var silence: Duration { ContinuousClock.now - lastActive.withLock { $0 } }

    init(_ connection: NWConnection) { self.connection = connection }

    /// Notices a dead connection within about a minute. The system's own limits take over ten.
    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 30
        tcp.connectionTimeout = 10
        return NWParameters(tls: nil, tcp: tcp)
    }

    convenience init(host: String, port: UInt16) {
        self.init(NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any, using: Self.parameters))
    }

    func open(within seconds: Double = 10) async throws {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) var isDone = false
            connection.stateUpdateHandler = { [connection] state in
                guard !isDone else { return }
                switch state {
                case .ready:
                    isDone = true
                    waiting.resume()
                case .failed(let error), .waiting(let error):
                    isDone = true
                    let isDenied = connection.currentPath?.unsatisfiedReason == .cellularDenied
                    connection.cancel()
                    waiting.resume(throwing: isDenied ? NoMobileData() : error)
                case .cancelled:
                    isDone = true
                    waiting.resume(throwing: Closed())
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + seconds) { [connection] in
                guard !isDone else { return }
                isDone = true
                connection.cancel()
                waiting.resume(throwing: TimedOut())
            }
        }
    }

    func some(_ limit: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { waiting in
            connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { [self] data, _, _, error in
                lastActive.withLock { $0 = .now }
                if let data, !data.isEmpty { waiting.resume(returning: data) } else { waiting.resume(throwing: error ?? Closed()) }
            }
        }
    }

    func read(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count { data += try await some(min(count - data.count, 262_144)) }
        return data
    }

    func message(limit: @MainActor () -> Int = { 32_000_000 }) async throws -> Unpacker {
        var header = Unpacker(try await read(4))
        let size = Int(try header.u32())
        guard size <= (await limit()) else { throw TooLarge() }
        return Unpacker(try await read(size))
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { [self] error in
                lastActive.withLock { $0 = .now }
                if let error { waiting.resume(throwing: error) } else { waiting.resume() }
            })
        }
    }

    func close() { connection.cancel() }

    var usesIPv6: Bool { if case .hostPort(.ipv6, _) = connection.currentPath?.remoteEndpoint { true } else { false } }

    static func reason(_ error: Error) -> String {
        if case .posix(let code) = error as? NWError { String(cString: strerror(code.rawValue)) } else { error.localizedDescription }
    }
}

@MainActor
final class Waiters<Key: Hashable, Value> {
    struct TimedOut: LocalizedError { var errorDescription: String? { "They didn't answer." } }

    private var waiting: [Key: [Int: CheckedContinuation<Value, Error>]] = [:]
    private var last = 0

    func wait(for key: Key, seconds: Double, after start: () -> Void) async throws -> Value {
        last += 1
        let id = last
        return try await withCheckedThrowingContinuation { continuation in
            waiting[key, default: [:]][id] = continuation
            start()
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                waiting[key]?.removeValue(forKey: id)?.resume(throwing: TimedOut())
            }
        }
    }

    @discardableResult
    func finish(_ key: Key, _ result: Result<Value, Error>) -> Bool {
        guard let found = waiting.removeValue(forKey: key), !found.isEmpty else { return false }
        found.values.forEach { $0.resume(with: result) }
        return true
    }

    func isWaiting(_ matches: (Key) -> Bool) -> Bool { waiting.keys.contains(where: matches) }

    func failAll(_ error: Error, where matches: (Key) -> Bool = { _ in true }) {
        waiting.keys.filter(matches).forEach { finish($0, .failure(error)) }
    }
}
