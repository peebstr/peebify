import Foundation
import Observation

@MainActor @Observable
final class Downloads: NSObject {
    /// Whether downloads may use mobile data or a hotspot.
    enum MobileData: String { case ask, allowed, refused }

    private(set) var saved: Set<String> = []
    private(set) var active: Set<String> = []
    /// From 0 to 1, by name. Missing until the server says how big the file is.
    private var progress: [String: Double] = [:]
    var failure: Notice?
    var isOnMobileData = false
    var mobileData = MobileData(rawValue: UserDefaults.standard.string(forKey: "mobileData") ?? "") ?? .ask {
        didSet {
            UserDefaults.standard.set(mobileData.rawValue, forKey: "mobileData")
            if mobileData != oldValue { applyRule() }
        }
    }
    /// Downloads that need an answer about mobile data first.
    var asking: (tracks: [Track], server: Server)?
    var isWaitingForWiFi: Bool { isOnMobileData && mobileData != .allowed }
    /// What to look up lyrics for once the file is here. shortcut: forgotten if iOS closes the app first, then the lyrics are looked up when opened.
    @ObservationIgnored private var expected: [String: (track: Track, server: Server)] = [:]
    @ObservationIgnored private var lyrics: Task<Void, Never>?

    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: "com.peebuz.downloads")
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    override init() {
        super.init()
        saved = Set((try? FileManager.default.contentsOfDirectory(atPath: Storage.downloads.path(percentEncoded: false))) ?? [])
        session.getAllTasks { tasks in
            let names = tasks.compactMap(\.taskDescription)
            Task { @MainActor in self.active.formUnion(names) }
        }
    }

    nonisolated static func name(_ track: Track) -> String { "\(track.id).\(track.format.lowercased())" }

    func file(_ track: Track) -> URL? {
        let name = Self.name(track)
        return saved.contains(name) ? Storage.downloads.appending(path: name) : nil
    }

    private struct NotAudio: LocalizedError { let errorDescription: String? = "The server didn't send the audio file." }

    /// Subsonic sends errors as JSON or XML with status 200.
    nonisolated private static func isAudio(_ response: URLResponse?) -> Bool {
        let type = response?.mimeType ?? ""
        return (response as? HTTPURLResponse)?.statusCode == 200
            && (type.hasPrefix("audio/") || ["application/ogg", "application/octet-stream"].contains(type))
    }

    /// A song's file outside the library. Whoever asks deletes it.
    @concurrent nonisolated static func temporaryFile(_ track: Track, from server: Server, onMobileData: Bool) async throws -> URL {
        var request = URLRequest(url: server.stream(track))
        request.allowsCellularAccess = onMobileData
        request.allowsExpensiveNetworkAccess = onMobileData
        let location: URL, response: URLResponse
        do { (location, response) = try await URLSession.shared.download(for: request) } catch {
            // URLSession keeps the part it has, to resume later. Nothing else here downloads this way.
            Storage.clearTemporary(["CFNetworkDownload_"])
            throw error
        }
        defer { try? FileManager.default.removeItem(at: location) }
        guard isAudio(response) else { throw NotAudio() }
        // Reading it depends on the file extension.
        let file = Storage.temporary(track.format.lowercased())
        try FileManager.default.moveItem(at: location, to: file)
        return file
    }

    func isActive(_ track: Track) -> Bool { active.contains(Self.name(track)) }

    /// How much of these songs is downloaded, from 0 to 1.
    func progress(_ tracks: [Track]) -> Double {
        guard !tracks.isEmpty else { return 0 }
        return tracks.reduce(0) { $0 + (file($1) != nil ? 1 : progress[Self.name($1)] ?? 0) } / Double(tracks.count)
    }

    func start(_ tracks: [Track], from server: Server) {
        if isOnMobileData, mobileData == .ask { return asking = (tracks, server) }
        for track in tracks where file(track) == nil && !isActive(track) {
            let task = session.downloadTask(with: request(server.stream(track)))
            expected[Self.name(track)] = (track, server)
            task.taskDescription = Self.name(track)
            active.insert(Self.name(track))
            task.resume()
            if let cover = track.coverID { Task { await Artwork.data(cover, server: server) } }
        }
    }

    /// The answer is kept for the next time.
    func answer(_ choice: MobileData, for asked: (tracks: [Track], server: Server)) {
        mobileData = choice
        start(asked.tracks, from: asked.server)
    }

    /// iOS holds a download back until a network it may use comes along.
    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = mobileData == .allowed
        request.allowsExpensiveNetworkAccess = mobileData == .allowed
        return request
    }

    /// A download keeps the rule it started with, so the ones under way start over with the new one.
    private func applyRule() {
        session.getAllTasks { tasks in
            Task { @MainActor in
                for task in tasks {
                    guard let name = task.taskDescription, let old = task.originalRequest, let url = old.url,
                          old.allowsExpensiveNetworkAccess != (self.mobileData == .allowed) else { continue }
                    // Without a name, the end of the old one goes unnoticed.
                    task.taskDescription = nil
                    task.cancel()
                    self.progress[name] = nil
                    let new = self.session.downloadTask(with: self.request(url))
                    new.taskDescription = name
                    new.resume()
                }
            }
        }
    }

    /// The file is here by now, so its own tags come first. One at a time, as LRCLIB asks.
    private func findLyrics(_ name: String) {
        guard let (track, server) = expected.removeValue(forKey: name) else { return }
        lyrics = Task { [last = lyrics] in
            await last?.value
            _ = try? await Lyrics.find(track, file: file(track), server: server)
        }
    }

    func remove(_ tracks: [Track]) {
        for track in tracks {
            guard let file = file(track) else { continue }
            do {
                try FileManager.default.removeItem(at: file)
                saved.remove(Self.name(track))
            } catch { failure = Notice("Couldn't remove the download", error) }
        }
    }

    func cancel(_ tracks: [Track]) {
        let names = Set(tracks.map(Self.name))
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription.map(names.contains) == true { task.cancel() }
        }
    }

    func cancelAll() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }
}

extension Downloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let name = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let done = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated {
            // Every change redraws the rows that show it.
            if done - (progress[name] ?? 0) >= 0.01 { progress[name] = done }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let name = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        var problem: String?
        if Self.isAudio(response) {
            // The temporary file is deleted when this method returns.
            let target = Storage.downloads.appending(path: name)
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)
            } catch { problem = error.localizedDescription }
        } else {
            problem = NotAudio().localizedDescription
        }
        MainActor.assumeIsolated {
            if let problem { failure = Notice(title: "Couldn't download", text: problem) } else {
                saved.insert(name)
                findLyrics(name)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            if let name = task.taskDescription {
                active.remove(name)
                progress[name] = nil
                expected[name] = nil
            }
            if let error, (error as? URLError)?.code != .cancelled { failure = Notice("Couldn't download", error) }
        }
    }
}
