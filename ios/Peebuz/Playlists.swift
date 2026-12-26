import Foundation
import Observation

struct Playlist: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    /// Track ids, including songs only this phone has.
    var songs: [String]
    var serverID: String?
    /// The server's time of the last change, as the server wrote it.
    var version: String?
    var isUnsent = true
    var isReadOnly = false

    var serverSongs: [String] { songs.filter { !Track.isImported($0) } }

    /// The server's order. Songs it can't have stay behind the song they followed.
    static func merged(server: [String], local: [String]) -> [String] {
        var result = server
        var previous: String?
        for song in local {
            if Track.isImported(song) {
                result.insert(song, at: previous.flatMap { result.lastIndex(of: $0) }.map { $0 + 1 } ?? 0)
                previous = song
            } else if result.contains(song) {
                previous = song
            }
        }
        return result
    }
}

@MainActor @Observable
final class Playlists {
    private struct Saved: Codable {
        var all: [Playlist] = []
        var deleted: Set<String> = []
    }

    private var saved: Saved {
        didSet {
            do { try JSONEncoder().encode(saved).write(to: file, options: .atomic) }
            catch { problem = "Couldn't save the playlists: \(error.localizedDescription)" }
        }
    }
    var problem: String?
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var needsAnotherPass = false

    init(file: URL = Storage.playlists) {
        self.file = file
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    var all: [Playlist] { saved.all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    subscript(id: UUID) -> Playlist? { saved.all.first { $0.id == id } }

    func create(_ name: String, _ tracks: [Track] = []) {
        saved.all.append(Playlist(name: name, songs: tracks.map(\.id)))
    }

    /// Skips songs already in it.
    func add(_ tracks: [Track], to id: UUID) {
        edit(id) { playlist in playlist.songs += tracks.map(\.id).filter { !playlist.songs.contains($0) } }
    }

    func edit(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let index = saved.all.firstIndex(where: { $0.id == id }), !saved.all[index].isReadOnly else { return }
        var edited = saved.all[index]
        change(&edited)
        guard edited != saved.all[index] else { return }
        edited.isUnsent = true
        saved.all[index] = edited
    }

    func delete(_ id: UUID) {
        guard let playlist = self[id] else { return }
        if let serverID = playlist.serverID { saved.deleted.insert(serverID) }
        saved.all.removeAll { $0.id == id }
    }

    /// For imported files that turned out to be songs the server has.
    func replace(_ ids: [String: String]) {
        for playlist in saved.all where playlist.songs.contains(where: { ids[$0] != nil }) {
            edit(playlist.id) { $0.songs = $0.songs.map { ids[$0] ?? $0 } }
        }
    }

    func forgetServer() {
        saved = Saved(all: saved.all.filter { $0.serverID == nil })
    }

    /// `isCurrent` turns false when the account changes, and everything after that is dropped.
    func sync(with server: Server, while isCurrent: () -> Bool) async throws {
        needsAnotherPass = true
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        while needsAnotherPass, isCurrent() {
            needsAnotherPass = false
            try await pass(server, isCurrent)
        }
    }

    private func pass(_ server: Server, _ isCurrent: () -> Bool) async throws {
        for id in saved.deleted {
            do { try await server.deletePlaylist(id) } catch Server.Failure.missing {} catch Server.Failure.rejected(let reason) { problem = reason }
            guard isCurrent() else { return }
            saved.deleted.remove(id)
        }
        let listed = Dictionary(try await server.playlists().map { ($0.id, $0) }) { first, _ in first }
        guard isCurrent() else { return }
        var sent: Set<String> = []

        for playlist in saved.all where playlist.isUnsent {
            var playlist = playlist
            let songs = playlist.serverSongs
            if let id = playlist.serverID {
                if listed[id] == nil {
                    playlist.serverID = nil
                } else if listed[id]?.changed != playlist.version, try await server.playlist(id).songs != songs {
                    // Changed here and there: keep both.
                    guard isCurrent() else { return }
                    playlist.serverID = nil
                    playlist.name += " (iPhone)"
                    update(playlist.id) { ($0.serverID, $0.name) = (nil, playlist.name) }
                }
            }
            if playlist.serverID == nil, songs.isEmpty { continue }
            do {
                let reply = if let id = playlist.serverID { try await server.replacePlaylist(id, name: playlist.name, songs: songs) }
                    else { try await server.createPlaylist(playlist.name, songs: songs) }
                guard isCurrent() else { return }
                sent.insert(reply.id)
                if self[playlist.id] == nil {
                    // Deleted while it was being sent.
                    saved.deleted.insert(reply.id)
                    needsAnotherPass = true
                }
                update(playlist.id) {
                    ($0.serverID, $0.version) = (reply.id, reply.changed)
                    $0.isUnsent = $0.name != playlist.name || $0.songs != playlist.songs
                }
            } catch Server.Failure.rejected(let reason) {
                guard isCurrent() else { return }
                problem = "\(playlist.name): \(reason)"
                update(playlist.id) { ($0.isUnsent, $0.version) = (false, nil) }
            }
        }

        for there in listed.values where !sent.contains(there.id) {
            let mine = saved.all.first { $0.serverID == there.id }
            let isReadOnly = there.readonly ?? (there.owner.map { $0.lowercased() != server.user.lowercased() } ?? false)
            // Smart playlists change without a new date.
            if let mine, mine.isUnsent || (!isReadOnly && there.changed != nil && there.changed == mine.version) { continue }
            let full: Server.Reply.Playlist
            do { full = try await server.playlist(there.id) } catch Server.Failure.missing { continue }
            guard isCurrent() else { return }
            if let mine {
                update(mine.id) {
                    guard !$0.isUnsent else { return }
                    $0.songs = Playlist.merged(server: full.songs, local: $0.songs)
                    ($0.name, $0.version, $0.isReadOnly) = (full.name, full.changed, isReadOnly)
                }
            } else if !saved.deleted.contains(there.id) {
                saved.all.append(Playlist(name: full.name, songs: full.songs, serverID: full.id, version: full.changed, isUnsent: false, isReadOnly: isReadOnly))
            }
        }
        let gone = saved.all.filter { !$0.isUnsent && $0.serverID.map { listed[$0] == nil && !sent.contains($0) } ?? false }.map(\.id)
        if !gone.isEmpty { saved.all.removeAll { gone.contains($0.id) } }
    }

    private func update(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let index = saved.all.firstIndex(where: { $0.id == id }) else { return }
        var changed = saved.all[index]
        change(&changed)
        if changed != saved.all[index] { saved.all[index] = changed }
    }
}
