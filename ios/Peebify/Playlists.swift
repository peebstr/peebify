import Foundation
import Observation

struct Playlist: Codable, Equatable, Identifiable {
    enum CoverChange: Codable, Equatable { case chosen(String), removed }

    struct Content: Codable, Equatable {
        var name: String
        var songs: [String]
        var comment: String?

        static func == (one: Self, other: Self) -> Bool { one.name == other.name && one.songs == other.songs && one.comment ?? "" == other.comment ?? "" }
    }

    struct Clash: Codable, Equatable { let theirs: Content, version: String? }
    enum Choice { case phone, server, both }

    var id = UUID()
    var name: String
    var songs: [String]
    var serverID: String?
    var version: String?
    var isUnsent = true
    var isReadOnly = false
    var comment: String?
    /// The server only gets a description that was written here, so an older one can't replace its own.
    var isCommentUnsent: Bool?
    var coverID: String?
    /// What the server called its cover the last time. The name has a fingerprint of the picture in it.
    var serverCover: String?
    var coverChange: CoverChange?
    /// The server doesn't say whether it made the cover itself, so this only knows about covers chosen here.
    var hasOwnCover: Bool?
    /// Without the last state both sides agreed on, an added song looks the same as one removed on the other side.
    var base: Content?
    var clash: Clash?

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

    var content: Content { Content(name: name, songs: serverSongs, comment: comment) }

    mutating func take(_ theirs: Content) {
        (name, comment) = (theirs.name, theirs.comment)
        songs = Self.merged(server: theirs.songs, local: songs)
    }

    static func mergedUnlessClashing(base: Content, mine: Content, theirs: Content) -> Content? {
        func pick(_ base: String, _ mine: String, _ theirs: String) -> String? { mine == base || mine == theirs ? theirs : theirs == base ? mine : nil }
        guard let name = pick(base.name, mine.name, theirs.name), let comment = pick(base.comment ?? "", mine.comment ?? "", theirs.comment ?? ""),
              let songs = merge(base: base.songs, mine: mine.songs, theirs: theirs.songs) else { return nil }
        return Content(name: name, songs: songs, comment: comment)
    }

    private static func merge(base: [String], mine: [String], theirs: [String]) -> [String]? {
        if mine == base || mine == theirs { return theirs }
        if theirs == base { return mine }
        let (old, here, there) = (Set(base), Set(mine), Set(theirs))
        // Copies of a song can't be told apart.
        guard old.count == base.count, here.count == mine.count, there.count == theirs.count else { return nil }
        let movedHere = mine.filter(old.contains) != base.filter(here.contains), movedThere = theirs.filter(old.contains) != base.filter(there.contains)
        let removedHere = old.subtracting(here), removedThere = old.subtracting(there)
        guard !(movedHere && movedThere), !(movedHere && !removedThere.isEmpty), !(movedThere && !removedHere.isEmpty) else { return nil }
        let (lead, other) = movedHere ? (mine, theirs) : (theirs, mine)
        var result = lead.filter { !removedHere.contains($0) && !removedThere.contains($0) }
        var previous: String?
        for song in other {
            if !old.contains(song), !result.contains(song) { result.insert(song, at: previous.flatMap(result.firstIndex).map { $0 + 1 } ?? 0) }
            if result.contains(song) { previous = song }
        }
        return result
    }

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
        let loaded = Storage.load(Saved.self, from: file, name: "playlists")
        saved = loaded.value ?? Saved()
        problem = loaded.problem
        // Playlists saved before 0.7 have no base.
        for index in saved.all.indices where saved.all[index].base == nil && saved.all[index].serverID != nil && !saved.all[index].isUnsent {
            saved.all[index].base = saved.all[index].content
        }
    }

    var all: [Playlist] { saved.all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    subscript(id: UUID) -> Playlist? { saved.all.first { $0.id == id } }

    @discardableResult func create(_ name: String, _ tracks: [Track] = []) -> UUID {
        let new = Playlist(name: name, songs: tracks.map(\.id))
        saved.all.append(new)
        return new.id
    }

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

    func changeCover(_ id: UUID, _ change: Playlist.CoverChange) {
        guard self[id]?.isReadOnly == false else { return }
        update(id) { ($0.coverChange, $0.hasOwnCover) = (change, change != .removed) }
    }

    func delete(_ id: UUID) {
        guard let playlist = self[id] else { return }
        if let serverID = playlist.serverID { saved.deleted.insert(serverID) }
        saved.all.removeAll { $0.id == id }
    }

    func settle(_ id: UUID, _ choice: Playlist.Choice) {
        guard let clash = self[id]?.clash else { return }
        update(id) {
            $0.clash = nil
            switch choice {
            case .phone: ($0.base, $0.version, $0.isCommentUnsent) = (clash.theirs, clash.version, true)
            case .server:
                $0.take(clash.theirs)
                ($0.base, $0.version, $0.isUnsent, $0.isCommentUnsent) = (clash.theirs, clash.version, false, nil)
            case .both:
                $0.name += " (iPhone)"
                ($0.serverID, $0.base, $0.version, $0.isCommentUnsent) = (nil, nil, nil, true)
            }
        }
    }

    func replace(_ ids: [String: String]) {
        for playlist in saved.all where playlist.songs.contains(where: { ids[$0] != nil }) {
            edit(playlist.id) { $0.songs = $0.songs.map { ids[$0] ?? $0 } }
        }
    }

    func forgetServer() {
        saved = Saved(all: saved.all.filter { $0.serverID == nil })
    }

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
            if let id = playlist.serverID {
                if listed[id] == nil {
                    playlist.serverID = nil
                    update(playlist.id) { $0.clash = nil }
                } else if listed[id]?.changed != playlist.version {
                    let there = try await server.playlist(id)
                    guard isCurrent() else { return }
                    // It may have changed here meanwhile.
                    guard let now = self[playlist.id] else { continue }
                    let theirs = Playlist.Content(name: there.name, songs: there.songs, comment: there.comment)
                    if now.content != theirs {
                        guard let merged = now.base.flatMap({ Playlist.mergedUnlessClashing(base: $0, mine: now.content, theirs: theirs) }) else {
                            if now.clash == nil { problem = "\(now.name) was changed here and on your server. Open it to choose which to keep." }
                            update(playlist.id) { $0.clash = .init(theirs: theirs, version: there.changed) }
                            continue
                        }
                        update(playlist.id) {
                            $0.take(merged)
                            ($0.base, $0.version, $0.isCommentUnsent, $0.clash) = (theirs, there.changed, true, nil)
                        }
                    }
                    playlist = self[playlist.id] ?? playlist
                }
            }
            let songs = playlist.serverSongs
            if playlist.serverID == nil, songs.isEmpty { continue }
            do {
                let comment = playlist.isCommentUnsent == true || playlist.serverID == nil ? playlist.comment : nil
                let reply = if let id = playlist.serverID { try await server.replacePlaylist(id, name: playlist.name, comment: comment, songs: songs) }
                    else { try await server.createPlaylist(playlist.name, comment: comment, songs: songs) }
                guard isCurrent() else { return }
                sent.insert(reply.id)
                if self[playlist.id] == nil {
                    saved.deleted.insert(reply.id)
                    needsAnotherPass = true
                }
                update(playlist.id) {
                    ($0.serverID, $0.version, $0.clash) = (reply.id, reply.changed, nil)
                    $0.base = .init(name: playlist.name, songs: songs, comment: reply.comment)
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
                    $0.base = .init(name: full.name, songs: full.songs, comment: full.comment)
                }
            } else if !saved.deleted.contains(there.id) {
                var new = Playlist(name: full.name, songs: full.songs, serverID: full.id, version: full.changed, isUnsent: false, isReadOnly: isReadOnly, comment: full.comment)
                new.adopt(cover: full.coverArt)
                new.base = new.content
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
                guard picture != nil else { update(playlist.id) { $0.coverChange = nil }; continue }
            }
            do {
                let login = if let token { token } else { try await server.webToken() }
                token = login
                try await server.setCover(id, picture, token: login)
            } catch Server.Failure.rejected(let reason) {
                guard isCurrent() else { return }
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
