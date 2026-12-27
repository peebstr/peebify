import Foundation
import Observation

struct Playlist: Codable, Equatable, Identifiable {
    enum CoverChange: Codable, Equatable { case chosen(String), removed }

    var id = UUID()
    var name: String
    /// Track ids, including songs only this phone has.
    var songs: [String]
    var serverID: String?
    /// The server's time of the last change, as the server wrote it.
    var version: String?
    var isUnsent = true
    var isReadOnly = false
    var comment: String?
    /// The server only gets a description that was written here, so an older one can't replace its own.
    var isCommentUnsent: Bool?
    var coverID: String?
    /// What the server called its cover the last time. The name has a fingerprint of the picture in it.
    var serverCover: String?
    /// Waits here until the server has it.
    var coverChange: CoverChange?
    /// The server doesn't say whether it made the cover itself, so this only knows about covers chosen here.
    var hasOwnCover: Bool?

    /// Nil shows the first song's cover.
    var shownCover: String? {
        switch coverChange {
        case .chosen(let id): id
        case .removed: nil
        case nil: coverID
        }
    }

    /// The server works out a cover's name some time after it changed. Until then the name is old or has no fingerprint.
    mutating func adopt(cover: String?) {
        guard cover != serverCover, cover?.contains("_") ?? true else { return }
        (serverCover, coverID) = (cover, cover)
    }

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

    @discardableResult func create(_ name: String, _ tracks: [Track] = []) -> UUID {
        let new = Playlist(name: name, songs: tracks.map(\.id))
        saved.all.append(new)
        return new.id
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
        if edited.comment != saved.all[index].comment { edited.isCommentUnsent = true }
        edited.isUnsent = true
        saved.all[index] = edited
    }

    /// Doesn't count as an edit, because it can't clash with one on the server.
    func changeCover(_ id: UUID, _ change: Playlist.CoverChange) {
        guard self[id]?.isReadOnly == false else { return }
        update(id) { ($0.coverChange, $0.hasOwnCover) = (change, change != .removed) }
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
                // A new playlist has no description on the server yet.
                let comment = playlist.isCommentUnsent == true || playlist.serverID == nil ? playlist.comment : nil
                let reply = if let id = playlist.serverID { try await server.replacePlaylist(id, name: playlist.name, comment: comment, songs: songs) }
                    else { try await server.createPlaylist(playlist.name, comment: comment, songs: songs) }
                guard isCurrent() else { return }
                sent.insert(reply.id)
                if self[playlist.id] == nil {
                    // Deleted while it was being sent.
                    saved.deleted.insert(reply.id)
                    needsAnotherPass = true
                }
                update(playlist.id) {
                    ($0.serverID, $0.version) = (reply.id, reply.changed)
                    $0.isCommentUnsent = $0.comment != playlist.comment
                    if $0.comment == playlist.comment { $0.comment = reply.comment }
                    $0.isUnsent = $0.name != playlist.name || $0.songs != playlist.songs || $0.isCommentUnsent == true
                }
            } catch Server.Failure.rejected(let reason) {
                guard isCurrent() else { return }
                problem = "\(playlist.name): \(reason)"
                update(playlist.id) { ($0.isUnsent, $0.isCommentUnsent, $0.version) = (false, nil, nil) }
            }
        }

        for there in listed.values where !sent.contains(there.id) {
            let mine = saved.all.first { $0.serverID == there.id }
            if let mine {
                // These come with the list, and a cover can change without a new date.
                update(mine.id) {
                    $0.adopt(cover: there.coverArt)
                    if $0.isCommentUnsent != true { $0.comment = there.comment }
                }
            }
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
                var new = Playlist(name: full.name, songs: full.songs, serverID: full.id, version: full.changed, isUnsent: false, isReadOnly: isReadOnly, comment: full.comment)
                new.adopt(cover: full.coverArt)
                saved.all.append(new)
            }
        }
        let gone = saved.all.filter { !$0.isUnsent && $0.serverID.map { listed[$0] == nil && !sent.contains($0) } ?? false }.map(\.id)
        if !gone.isEmpty { saved.all.removeAll { gone.contains($0.id) } }
        try await sendCovers(server, isCurrent)
    }

    private func sendCovers(_ server: Server, _ isCurrent: () -> Bool) async throws {
        var token: String?
        for playlist in saved.all {
            guard let id = playlist.serverID, let change = playlist.coverChange else { continue }
            var picture: Data?
            if case .chosen(let cover) = change {
                picture = try? Data(contentsOf: Storage.artworkFile(cover))
                // Without the picture there is nothing to send, now or later.
                guard picture != nil else { update(playlist.id) { $0.coverChange = nil }; continue }
            }
            do {
                let login = if let token { token } else { try await server.webToken() }
                token = login
                try await server.setCover(id, picture, token: login)
            } catch Server.Failure.rejected(let reason) {
                guard isCurrent() else { return }
                // The picture stays on the phone.
                problem = "Couldn't change the cover of \(playlist.name) on the server: \(reason)"
            }
            // The new cover moved the date, which would look like someone else's change.
            let now = try? await server.playlist(id)
            guard isCurrent() else { return }
            update(playlist.id) {
                $0.coverID = $0.coverChange == .removed ? nil : playlist.shownCover
                if $0.coverChange == change { $0.coverChange = nil }
                if let now, now.name == playlist.name, now.songs == playlist.serverSongs { $0.version = now.changed }
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let index = saved.all.firstIndex(where: { $0.id == id }) else { return }
        var changed = saved.all[index]
        change(&changed)
        if changed != saved.all[index] { saved.all[index] = changed }
    }
}
