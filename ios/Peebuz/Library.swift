import Foundation
import Observation

@MainActor @Observable
final class Library {
    private(set) var server = Server.saved()
    private(set) var tracks: [Track] = []
    private(set) var albums: [Album] = []
    private(set) var isSyncing = false
    private(set) var isOnline = false
    var message: String?

    let downloads = Downloads()

    private var remote: [Track] = []
    private var imported: [Track] = []
    private var copies: [String: String] = [:]

    init() {
        if let data = try? Data(contentsOf: Storage.library), let saved = try? JSONDecoder().decode([Track].self, from: data) {
            remote = saved
            merge()
        }
    }

    func localFile(_ track: Track) -> URL? {
        if let path = track.importedPath ?? copies[track.id] { return Storage.imports.appending(path: path) }
        return downloads.file(track)
    }

    func isPlayable(_ track: Track) -> Bool { localFile(track) != nil || isOnline }

    func refresh() async {
        imported = await Task.detached { await Importer.scan() }.value
        merge()
        await sync()
    }

    /// Siri can start the app without showing it, which skips the usual refresh.
    func wake() async {
        if imported.isEmpty {
            imported = await Task.detached { await Importer.scan() }.value
            merge()
        }
        if !isOnline { await checkServer() }
        if tracks.isEmpty { await sync() }
    }

    func sync() async {
        guard let server, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let fresh = try await server.allTracks()
            // The account can change mid-request.
            guard server == self.server else { return }
            isOnline = true
            replaceRemote(with: fresh)
        } catch is CancellationError {
        } catch let error as Server.Failure {
            isOnline = false
            message = error.localizedDescription
        } catch {
            // The server is off.
            isOnline = false
        }
    }

    func checkServer() async {
        guard let server else { return }
        isOnline = (try? await server.ping()) != nil
    }

    func signIn(_ new: Server) async throws {
        try await new.ping()
        try new.save()
        if new.url != server?.url { downloads.cancelAll() }
        server = new
        isOnline = true
        Task { await sync() }
    }

    func signOut() {
        Server.forget()
        downloads.cancelAll()
        server = nil
        isOnline = false
        replaceRemote(with: [])
    }

    func importFiles(_ urls: [URL]) async {
        do {
            let count = try await Task.detached { try Importer.copy(urls) }.value
            message = count == 0 ? "No new audio files found." : "Imported \(count) \(count == 1 ? "file" : "files")."
        } catch { message = "Import failed: \(error.localizedDescription)" }
        imported = await Task.detached { await Importer.scan() }.value
        merge()
    }

    func search(_ text: String) -> [Track] {
        let words = text.split(separator: " ")
        guard !words.isEmpty else { return [] }
        return tracks.filter { track in
            let line = [track.title, track.artist, track.album].joined(separator: " ")
            return words.allSatisfy { line.localizedStandardContains($0) }
        }
    }

    /// Everything for "some music", otherwise matches with exact titles first and albums in order.
    func tracks(spoken: String) -> [Track] {
        let words = Self.meaningful(spoken)
        guard !words.isEmpty else { return tracks }
        let found = search(spoken)
        let matches = Album.group(found.isEmpty ? search(words) : found).flatMap(\.tracks)
        let isTitle = { (track: Track) in track.title.localizedStandardCompare(words) == .orderedSame }
        return matches.filter(isTitle) + matches.filter { !isTitle($0) }
    }

    nonisolated static func meaningful(_ spoken: String) -> String {
        let filler: Set = ["play", "some", "my", "the", "a", "any", "music", "song", "songs", "album", "by", "from", "in", "on", "peebuz"]
        return spoken.split(separator: " ").filter { !filler.contains($0.lowercased()) }.joined(separator: " ")
    }

    private func replaceRemote(with fresh: [Track]) {
        // Downloaded tracks stay even if the server drops them.
        let ids = Set(fresh.map(\.id))
        remote = fresh + remote.filter { !ids.contains($0.id) && downloads.file($0) != nil }
        do { try JSONEncoder().encode(remote).write(to: Storage.library, options: .atomic) }
        catch { message = "Couldn't save the library: \(error.localizedDescription)" }
        merge()
    }

    private func merge() {
        let merged = Self.merge(remote: remote, imported: imported)
        copies = merged.copies
        tracks = merged.tracks
        albums = Album.group(tracks)
    }

    nonisolated static func merge(remote: [Track], imported: [Track]) -> (tracks: [Track], copies: [String: String]) {
        let byKey = Dictionary(remote.map { ($0.matchKey, $0.id) }, uniquingKeysWith: { first, _ in first })
        var copies: [String: String] = [:]
        var extra: [Track] = []
        for track in imported {
            if let id = byKey[track.matchKey], copies[id] == nil { copies[id] = track.importedPath } else { extra.append(track) }
        }
        return (remote + extra, copies)
    }
}
