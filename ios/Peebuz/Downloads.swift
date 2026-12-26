import Foundation
import Observation

@MainActor @Observable
final class Downloads: NSObject {
    private(set) var saved: Set<String> = []
    private(set) var active: Set<String> = []
    var failure: String?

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

    func isActive(_ track: Track) -> Bool { active.contains(Self.name(track)) }

    func start(_ tracks: [Track], from server: Server) {
        for track in tracks where file(track) == nil && !isActive(track) {
            let task = session.downloadTask(with: server.stream(track))
            task.taskDescription = Self.name(track)
            active.insert(Self.name(track))
            task.resume()
            if let cover = track.coverID { Task { await Artwork.data(cover, server: server) } }
        }
        // One at a time, as LRCLIB asks.
        Task { for track in tracks { _ = try? await Lyrics.find(track, file: nil, server: server) } }
    }

    func remove(_ tracks: [Track]) {
        for track in tracks {
            guard let file = file(track) else { continue }
            do {
                try FileManager.default.removeItem(at: file)
                saved.remove(Self.name(track))
            } catch { failure = error.localizedDescription }
        }
    }

    func cancelAll() {
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }
}

extension Downloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let name = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        let type = response?.mimeType ?? ""
        // Subsonic sends errors as JSON or XML with status 200.
        let isAudio = type.hasPrefix("audio/") || ["application/ogg", "application/octet-stream"].contains(type)
        var problem: String?
        if response?.statusCode == 200, isAudio {
            // The temporary file is deleted when this method returns.
            let target = Storage.downloads.appending(path: name)
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)
            } catch { problem = error.localizedDescription }
        } else {
            problem = "The server didn't send the audio file."
        }
        MainActor.assumeIsolated {
            if let problem { failure = problem } else { saved.insert(name) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            if let name = task.taskDescription { active.remove(name) }
            if let error, (error as? URLError)?.code != .cancelled { failure = "Download failed: \(error.localizedDescription)" }
        }
    }
}
