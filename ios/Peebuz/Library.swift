import CryptoKit
import Foundation
import Network
import Observation

@MainActor @Observable
final class Library {
    private(set) var server = Server.saved()
    private(set) var tracks: [Track] = []
    private(set) var albums: [Album] = []
    private(set) var genres: [Genre] = []
    private(set) var isSyncing = false
    private(set) var isOnline = false
    private(set) var favorites = UserDefaults.standard.value(Set<String>.self, for: "favorites") ?? [] {
        didSet { UserDefaults.standard.save(favorites, for: "favorites") }
    }
    private(set) var history: [Played] = []
    var filter = UserDefaults.standard.value(Filter.self, for: "filter") ?? Filter() {
        didSet { UserDefaults.standard.save(filter, for: "filter") }
    }
    private var plays = PlayCounts() {
        didSet { if plays != oldValue { try? JSONEncoder().encode(plays).write(to: Storage.plays, options: .atomic) } }
    }
    var message: String?

    let downloads = Downloads()
    let playlists = Playlists()

    private var remote: [Track] = []
    private var imported: [Track] = []
    private var copies: [String: Track] = [:]
    private var byID: [String: Track] = [:]
    /// By the imported file's path.
    private var edits: [String: Edit] = [:]
    private var albumsByID: [String: Album] = [:]
    @ObservationIgnored private var orders: [Order: [Album]] = [:]
    @ObservationIgnored private var titles: [String: [Track]]?
    @ObservationIgnored private var isSending = false
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var outbox = UserDefaults.standard.value(Outbox.self, for: "outbox") ?? Outbox() {
        didSet { UserDefaults.standard.save(outbox, for: "outbox") }
    }

    init() {
        if let data = try? Data(contentsOf: Storage.library), let saved = try? JSONDecoder().decode([Track].self, from: data) {
            remote = saved
            merge()
        }
        if let data = try? Data(contentsOf: Storage.edits), let saved = try? JSONDecoder().decode([String: Edit].self, from: data) {
            edits = saved
        }
        if let data = try? Data(contentsOf: Storage.history), let saved = try? JSONDecoder().decode([Played].self, from: data) {
            history = saved
        }
        if let data = try? Data(contentsOf: Storage.plays), let saved = try? JSONDecoder().decode(PlayCounts.self, from: data) {
            plays = saved
        } else {
            var counts = PlayCounts()
            for play in history where Track.isImported(play.track.id) { counts.add(play.track.id, at: play.start) }
            plays = counts
        }
        network.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkChanged(isUp: path.status == .satisfied) }
        }
        network.start(queue: .main)
    }

    func localFile(_ track: Track) -> URL? {
        if let path = track.importedPath ?? copies[track.id]?.importedPath { return Storage.imports.appending(path: path) }
        return downloads.file(track)
    }

    /// An imported copy can have another format than the server's file.
    func asPlayed(_ track: Track) -> Track {
        guard let copy = copies[track.id] else { return track }
        var played = track
        (played.format, played.bitDepth, played.sampleRate, played.bitRate) = (copy.format, copy.bitDepth, copy.sampleRate, copy.bitRate)
        return played
    }

    func isPlayable(_ track: Track) -> Bool { localFile(track) != nil || isOnline }

    var favoriteTracks: [Track] { tracks.filter { favorites.contains($0.id) } }

    func filtered(_ tracks: [Track]) -> [Track] {
        guard filter.isOn else { return tracks }
        let now = Date.now
        return tracks.filter { filter.matches(asPlayed($0), isLocal: localFile($0) != nil, now: now) }
    }

    private func sortedAlbums(by order: Order) -> [Album] {
        // Read first, so a view that asks is updated when the albums change.
        let titled = albums
        if let done = orders[order] { return done }
        let sorted = order.sorted(titled)
        orders[order] = sorted
        return sorted
    }

    /// Whole albums with at least one song that matches.
    func filteredAlbums(by order: Order = .title) -> [Album] {
        let sorted = sortedAlbums(by: order)
        guard filter.isOn else { return sorted }
        let ids = Set(filtered(tracks).map(\.albumID))
        return sorted.filter { ids.contains($0.id) }
    }

    var newestAlbums: [Album] { sortedAlbums(by: .newest) }

    func album(of track: Track) -> Album? { byID[track.id].flatMap { albumsByID[$0.albumID] } }

    /// The albums you last played something from.
    func recentAlbums(_ limit: Int = 12) -> [Album] {
        Album.distinct(history.lazy.compactMap { self.album(of: $0.track) }, limit: limit)
    }

    func tracks(in mix: Mix) -> [Track] {
        var counts = plays
        for play in outbox.plays { counts.add(play.id, at: play.start) }
        return mix.tracks(from: albums.flatMap(\.tracks), plays: counts.songs)
    }

    func toggleFavorite(_ track: Track) {
        let isOn = favorites.insert(track.id).inserted
        if !isOn { favorites.remove(track.id) }
        guard !Track.isImported(track.id) else { return }
        outbox.favorites[track.id] = isOn
        Task { await send() }
    }

    /// The songs of a playlist that are in the library, with their place in it.
    func entries(_ playlist: Playlist) -> [(index: Int, track: Track)] {
        playlist.songs.enumerated().compactMap { index, id in byID[id].map { (index, $0) } }
    }

    func changePlaylists(_ change: (Playlists) -> Void) {
        change(playlists)
        if isOnline { Task { await syncPlaylists() } }
    }

    /// Whatever fails is sent the next time.
    private func syncPlaylists() async {
        guard let server else { return }
        try? await playlists.sync(with: server) { server == self.server }
        if let problem = playlists.problem { (message, playlists.problem) = (problem, nil) }
    }

    func played(_ track: Track, since start: Date) {
        let updated = Played.adding(track, at: start, to: history)
        if updated != history { saveHistory(updated) }
        if Track.isImported(track.id) { return plays.add(track.id, at: start) }
        guard server != nil else { return }
        outbox.plays.append(.init(id: track.id, start: start))
        Task { await send() }
    }

    /// Whatever fails stays in the outbox for the next try.
    private func send() async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        while let server, !outbox.isEmpty {
            do {
                if let (id, isOn) = outbox.favorites.first {
                    do { try await server.setFavorite(id, isOn) } catch Server.Failure.missing {}
                    guard server == self.server else { continue }
                    if outbox.favorites[id] == isOn { outbox.favorites[id] = nil }
                } else if let play = outbox.plays.first {
                    do { try await server.report(play) } catch Server.Failure.missing {}
                    guard server == self.server else { continue }
                    outbox.plays.removeFirst()
                    plays.add(play.id, at: play.start)
                }
            } catch { return }
        }
    }

    /// Plays from other apps. Servers without this keep the counts from the last full load.
    private func refreshPlays(from server: Server) async {
        guard let seen = plays.seen, let found = try? await server.played(since: seen), server == self.server, !found.songs.isEmpty else { return }
        var counts = plays
        for song in found.songs { counts.songs[song.id] = song.plays }
        counts.seen = found.newest ?? seen
        plays = counts
    }

    private func saveHistory(_ new: [Played]) {
        history = new
        do { try JSONEncoder().encode(new).write(to: Storage.history, options: .atomic) }
        catch { message = "Couldn't save the history: \(error.localizedDescription)" }
    }

    private func forgetAccount() {
        saveHistory(history.filter { Track.isImported($0.track.id) })
        outbox = Outbox()
        favorites = favorites.filter(Track.isImported)
        playlists.forgetServer()
        plays = PlayCounts(songs: plays.songs.filter { Track.isImported($0.key) })
    }

    /// Covers Tailscale going up or down too.
    private func networkChanged(isUp: Bool) {
        check?.cancel()
        guard isUp else { return isOnline = false }
        check = Task {
            await checkServer()
            if isOnline {
                await send()
                await syncPlaylists()
            }
        }
    }

    func refresh(force: Bool = false) async {
        imported = await Task.detached { await Importer.scan() }.value
        merge()
        await sync(force: force)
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

    func sync(force: Bool = false) async {
        guard let server, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let version = try await server.libraryVersion()
            // The account can change mid-request.
            guard server == self.server else { return }
            isOnline = true
            if force || remote.isEmpty || version == nil || version != UserDefaults.standard.string(forKey: "libraryVersion") {
                let songs = try await server.allSongs()
                guard server == self.server else { return }
                replaceRemote(with: Self.sharingCovers(songs.map(\.asTrack)))
                var counts = PlayCounts(songs: plays.songs.filter { Track.isImported($0.key) })
                for song in songs { counts.songs[song.id] = song.plays }
                counts.seen = songs.compactMap(\.played).max() ?? .distantPast
                plays = counts
                UserDefaults.standard.set(version, forKey: "libraryVersion")
            }
            await send()
            await refreshPlays(from: server)
            let starred = try await server.favorites()
            guard server == self.server else { return }
            favorites = outbox.merged(server: starred, local: favorites)
            await syncPlaylists()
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
        let isUp = (try? await server.ping()) != nil
        if !Task.isCancelled, server == self.server { isOnline = isUp }
    }

    func signIn(_ new: Server) async throws {
        try await new.ping()
        try new.save()
        if new.url != server?.url { downloads.cancelAll() }
        if let server, new.url != server.url || new.user != server.user { forgetAccount() }
        server = new
        isOnline = true
        Task { await sync() }
    }

    func signOut() {
        Server.forget()
        forgetAccount()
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
        await rescan()
    }

    func rescan() async {
        imported = await Task.detached { await Importer.scan() }.value
        merge()
    }

    func isEdited(_ track: Track) -> Bool { track.importedPath.map { edits[$0] != nil } ?? false }

    func edit(_ track: Track, _ edit: Edit?, cover: Data? = nil) {
        guard let path = track.importedPath else { return }
        var edit = edit
        if let cover {
            let id = "edit-" + SHA256.hash(data: cover).prefix(12).map { String(format: "%02x", $0) }.joined()
            do {
                try cover.write(to: Storage.artworkFile(id), options: .atomic)
                edit?.coverID = id
            } catch { message = "Couldn't save the cover: \(error.localizedDescription)" }
        }
        edits[path] = edit
        saveEdits()
        merge()
    }

    private func saveEdits() {
        do { try JSONEncoder().encode(edits).write(to: Storage.edits, options: .atomic) }
        catch { message = "Couldn't save the details: \(error.localizedDescription)" }
    }

    /// Call `rescan` afterwards.
    func deleteFromPhone(_ track: Track) {
        if let path = track.importedPath ?? copies[track.id]?.importedPath {
            do {
                try FileManager.default.removeItem(at: Storage.imports.appending(path: path))
                if edits.removeValue(forKey: path) != nil { saveEdits() }
            } catch { message = "Couldn't delete \(track.title): \(error.localizedDescription)" }
        }
        downloads.remove([track])
    }

    func checkQuality(_ track: Track) async {
        guard let file = localFile(track) else { return }
        do { message = "\(track.title)\n\(try await Inspector.check(file).text)" }
        catch { message = "iOS can't read this file well enough to check it." }
    }

    /// The song a stranger's file seems to be, if you have it.
    func owned(_ find: Find) -> Track? {
        if titles == nil { titles = Dictionary(grouping: tracks) { Find.plain($0.title) } }
        let place = Find.plain(find.path)
        for title in find.titles {
            let match = titles?[title]?.first { track in
                (find.duration == 0 || track.duration == 0 || abs(Double(find.duration) - track.duration) <= 3)
                    && [track.albumArtist, track.artist, track.album].contains { !Find.plain($0).isEmpty && place.contains(Find.plain($0)) }
            }
            if let match { return asPlayed(match) }
        }
        return nil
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
        if ["favorites", "favourites", "favorite", "favourite"].contains(words.lowercased()), !favorites.isEmpty { return favoriteTracks }
        let found = search(spoken)
        let matches = Album.group(found.isEmpty ? search(words) : found).flatMap(\.tracks)
        let isTitle = { (track: Track) in track.title.localizedStandardCompare(words) == .orderedSame }
        return matches.filter(isTitle) + matches.filter { !isTitle($0) }
    }

    nonisolated static func meaningful(_ spoken: String) -> String {
        let filler: Set = ["play", "some", "my", "the", "a", "any", "music", "song", "songs", "album", "by", "from", "in", "on", "peebuz"]
        return spoken.split(separator: " ").filter { !filler.contains($0.lowercased()) }.joined(separator: " ")
    }

    /// Navidrome gives every song its own cover, which would download an album's picture once per song.
    nonisolated static func sharingCovers(_ tracks: [Track]) -> [Track] {
        var covers: [String: String] = [:]
        for album in Album.group(tracks) { covers[album.id] = album.coverTrack.coverID }
        return tracks.map { track in
            var shared = track
            shared.coverID = covers[track.albumID] ?? track.coverID
            return shared
        }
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
        let edited = imported.map { track in track.importedPath.flatMap { edits[$0] }?.applied(to: track) ?? track }
        let merged = Self.merge(remote: remote, imported: edited)
        if copies != merged.copies { copies = merged.copies }
        // Every return to the app ends up here, usually with nothing new.
        if tracks != merged.tracks {
            (titles, orders) = (nil, [:])
            tracks = merged.tracks
            albums = Album.group(tracks)
            albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
            byID = Dictionary(tracks.map { ($0.id, $0) }) { first, _ in first }
            genres = tracks.reduce(into: [String: Int]()) { counts, track in Set(track.genres ?? []).forEach { counts[$0, default: 0] += 1 } }
                .map { Genre(name: $0, count: $1) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        }
        playlists.replace(Dictionary(copies.map { ($1.id, $0) }) { first, _ in first })
    }

    nonisolated static func merge(remote: [Track], imported: [Track]) -> (tracks: [Track], copies: [String: Track]) {
        let byKey = Dictionary(remote.map { ($0.matchKey, $0.id) }, uniquingKeysWith: { first, _ in first })
        var copies: [String: Track] = [:]
        var extra: [Track] = []
        for track in imported {
            if let id = byKey[track.matchKey], copies[id] == nil { copies[id] = track } else { extra.append(track) }
        }
        return (remote + extra, copies)
    }
}
