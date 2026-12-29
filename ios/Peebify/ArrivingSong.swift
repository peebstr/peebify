import AVFoundation
import Synchronization
import UniformTypeIdentifiers

final class ArrivingSong: NSObject, @unchecked Sendable {
    private enum State { case idle, arriving, done, failed(Error) }
    private struct Changed: LocalizedError { let errorDescription: String? = "The song changed on the server." }
    private struct Busy: Error {}

    let file: URL
    private let request: URLRequest
    private let queue = DispatchQueue(label: "com.peebify.song")
    private let state = Mutex(State.idle)
    // Everything below is only touched on the queue.
    private(set) var task: URLSessionDataTask?
    private var handle: FileHandle?
    private(set) var received = 0
    private var total: Int?
    private var version: String?
    private var attempts = 0
    private let lastData = Mutex(ContinuousClock.now)
    private static let pauses = [1, 2, 4, 8, 12, 20]
    private var problem: Error?
    private var isCancelled = false
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var waiting: [CheckedContinuation<Void, Error>] = []

    init(_ track: Track, from server: Server) {
        file = Storage.temporary(track.format.lowercased())
        var request = URLRequest(url: server.stream(track), timeoutInterval: 20)
        // Compressed, its size would be unknown.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        self.request = request
    }

    var isDone: Bool { state.withLock { if case .done = $0 { true } else { false } } }
    var isArriving: Bool { state.withLock { if case .arriving = $0 { true } else { false } } }

    var hasGivenUp: Bool { state.withLock { if case .failed = $0 { true } else { false } } }

    var silence: Duration { ContinuousClock.now - lastData.withLock { $0 } }

    func startOrResume() {
        queue.async { [self] in
            guard !isCancelled, !isDone else { return }
            if let stuck = task {
                guard silence > .seconds(5), attempts < Self.pauses.count else { return }
                attempts += 1
                task = nil
                stuck.cancel()
            } else if !isArriving { attempts = 0 }
            connect()
        }
    }

    func cancel() {
        queue.async { [self] in
            guard !isCancelled else { return }
            isCancelled = true
            task?.cancel()
            end(.failed(CancellationError()))
            try? FileManager.default.removeItem(at: file)
        }
    }

    func finished() async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                switch state.withLock({ $0 }) {
                case .done: continuation.resume()
                case .failed(let error): continuation.resume(throwing: error)
                case .idle, .arriving: waiting.append(continuation)
                }
            }
        }
    }

    func item() -> AVPlayerItem {
        // iOS only asks the app for the bytes of addresses it doesn't know.
        let asset = AVURLAsset(url: URL(string: "peebify://song")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return AVPlayerItem(asset: asset)
    }

    private func connect() {
        state.withLock { $0 = .arriving }
        lastData.withLock { $0 = .now }
        problem = nil
        var request = request
        if received > 0 {
            request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range")
            if let version { request.setValue(version, forHTTPHeaderField: "If-Range") }
        }
        let calls = OperationQueue()
        calls.underlyingQueue = queue
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: calls)
        task = session.dataTask(with: request)
        task?.resume()
        session.finishTasksAndInvalidate()
    }

    private func end(_ result: State) {
        state.withLock { $0 = result }
        task = nil
        let (requests, waiting) = (requests, waiting)
        (self.requests, self.waiting) = ([], [])
        if case .failed(let error) = result {
            requests.forEach { $0.finishLoading(with: error) }
            waiting.forEach { $0.resume(throwing: error) }
        } else {
            self.requests = requests
            requests.forEach(feed)
            waiting.forEach { $0.resume() }
        }
    }

    private func startOver() {
        try? handle?.truncate(atOffset: 0)
        (received, total, version) = (0, nil, nil)
    }

    private func feed(_ request: AVAssetResourceLoadingRequest) {
        guard requests.contains(where: { $0 === request }) else { return }
        guard let total else { return }
        if let information = request.contentInformationRequest {
            (information.contentType, information.contentLength, information.isByteRangeAccessSupported) = (UTType(filenameExtension: file.pathExtension)?.identifier, Int64(total), true)
        }
        if let data = request.dataRequest {
            let from = Int(data.currentOffset)
            let end = data.requestsAllDataToEndOfResource ? total : min(total, Int(data.requestedOffset) + data.requestedLength)
            if from < end {
                let count = min(received, end) - from
                guard count > 0, let reader = try? FileHandle(forReadingFrom: file) else { return }
                defer { try? reader.close() }
                guard (try? reader.seek(toOffset: UInt64(from))) != nil, let piece = try? reader.read(upToCount: min(count, 262_144)) else { return }
                data.respond(with: piece)
                // In turns, so iOS can say it has enough before the whole song is in memory.
                return queue.async { [self] in feed(request) }
            }
        }
        request.finishLoading()
        requests.removeAll { $0 === request }
    }
}

extension ArrivingSong: AVAssetResourceLoaderDelegate {
    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if case .failed(let error) = state.withLock({ $0 }) {
            request.finishLoading(with: error)
            return true
        }
        requests.append(request)
        feed(request)
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) { requests.removeAll { $0 === request } }
}

extension ArrivingSong: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: task === dataTask && accepts(response) ? .allow : .cancel) } }
    }

    private func accepts(_ response: URLResponse) -> Bool {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard Downloads.isAudio(response) else {
            // What a proxy says while the server is off.
            problem = [502, 503, 504].contains(status) ? Busy() : Downloads.NotAudio()
            return false
        }
        if received > 0, status != 206 {
            problem = Changed()
            startOver()
            return false
        }
        if received == 0 {
            total = response.expectedContentLength > 0 ? Int(response.expectedContentLength) : nil
            let headers = response as? HTTPURLResponse
            version = headers?.value(forHTTPHeaderField: "ETag") ?? headers?.value(forHTTPHeaderField: "Last-Modified")
        }
        return true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isCancelled, task === dataTask else { return }
        lastData.withLock { $0 = .now }
        do {
            if handle == nil {
                guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                handle = try FileHandle(forWritingTo: file)
            }
            try handle?.seek(toOffset: UInt64(received))
            try handle?.write(contentsOf: data)
        } catch {
            problem = error
            return dataTask.cancel()
        }
        received += data.count
        attempts = 0
        requests.forEach(feed)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isCancelled, self.task === task else { return }
        self.task = nil
        if error == nil, received > 0, total == nil || received == total {
            total = received
            try? handle?.close()
            return end(.done)
        }
        if let problem, !(problem is Busy) { return end(.failed(problem)) }
        guard attempts < Self.pauses.count else { return end(.failed(error ?? URLError(.networkConnectionLost))) }
        queue.asyncAfter(deadline: .now() + .seconds(Self.pauses[attempts])) { [self] in
            if self.task == nil, !isCancelled, isArriving { connect() }
        }
        attempts += 1
    }
}
