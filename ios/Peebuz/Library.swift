import CryptoKit
import Foundation
import Network
import Observation
import SwiftUI

/// Something to tell you about, wherever you are in the app.
struct Notice {
    let title: String
    var text = ""

    init(title: String, text: String = "") { (self.title, self.text) = (title, text) }
    init(_ title: String, _ error: Error) { self.init(title: title, text: error.localizedDescription) }
}

@MainActor @Observable
final class Library {
    private(set) var server = Server.saved()
    private(set) var tracks: [Track] = []
    private(set) var albums: [Album] = []
    private(set) var genres: [Genre] = []
    private(set) var isSyncing = false
    private(set) var isOnline = false
    /// False until the first try to load the library has ended, well or badly.
    private(set) var hasSynced = false
    private(set) var hasNetwork = false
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
    var notice: Notice?
    var toast: Toast?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    /// Files copied so far while importing.
    private(set) var importing: (done: Int, total: Int)?

    let downloads = Downloads()
    let playlists = Playlists()

    private var remote: [Track] = []
    /// Songs in the Documents folder, by path.
    private var known = Importer.saved()
    /// Other copies of a song that's already listed, and the song they belong to.
    private(set) var duplicates: [(copy: Track, of: String)] = []
    @ObservationIgnored private var scanning: Task<Void, Never>?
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
        }
        if let data = try? Data(contentsOf: Storage.edits), let saved = try? JSONDecoder().decode([String: Edit].self, from: data) {
            edits = saved
        }
        merge()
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
            Task { @MainActor in self?.networkChanged(isUp: path.status == .satisfied, isExpensive: path.isExpensive) }
        }
        network.start(queue: .main)
    }

    func localFile(_ track: Track) -> URL? {
        if let path = importedPath(track) {
            let file = Storage.imports.appending(path: path)
            // A file the scan hasn't reached yet can still play. A deleted one can't.
            return known[path] != nil || FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
        }
        return downloads.file(track)
    }

    private func importedPath(_ track: Track) -> String? { track.importedPath ?? copies[track.id]?.importedPath }

    /// The song's file, if it was imported or came from Soulseek.
    func importedFile(_ track: Track) -> URL? { importedPath(track) == nil ? nil : localFile(track) }

    /// An imported copy can have another format than the server's file.
    func asPlayed(_ track: Track) -> Track {
        guard let copy = copies[track.id] else { return track }
        var played = track
        (played.format, played.bitDepth, played.sampleRate, played.bitRate) = (copy.format, copy.bitDepth, copy.sampleRate, copy.bitRate)
        return played
    }

    func isPlayable(_ track: Track) -> Bool { localFile(track) != nil || isOnline && !Track.isImported(track.id) }

    /// An artist's albums, newest first, and their songs on other people's.
    func music(by artist: String) -> (albums: [Album], guest: [Track]) {
        let own = albums.filter { $0.artist == artist }, ids = Set(own.map(\.id))
        return (Album.newestFirst(own), tracks.filter { $0.mainArtist == artist && !ids.contains($0.albumID) })
    }

    func tracks(inGenre name: String) -> [Track] { albums.flatMap(\.tracks).filter { $0.genres?.contains(name) ?? false } }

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

    /// Nil goes back to the automatic cover.
    func setCover(_ playlist: UUID, _ picture: Data?) {
        if let picture {
            guard let id = saveCover(picture) else { return }
            changePlaylists { $0.changeCover(playlist, .chosen(id)) }
        } else {
            changePlaylists { $0.changeCover(playlist, .removed) }
        }
    }

    /// Whatever fails is sent the next time.
    private func syncPlaylists() async {
        guard let server else { return }
        try? await playlists.sync(with: server) { server == self.server }
        if let problem = playlists.problem { (notice, playlists.problem) = (Notice(title: "Playlists", text: problem), nil) }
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
        catch { notice = Notice("Couldn't save the history", error) }
    }

    private func forgetAccount() {
        saveHistory(history.filter { Track.isImported($0.track.id) })
        outbox = Outbox()
        favorites = favorites.filter(Track.isImported)
        playlists.forgetServer()
        plays = PlayCounts(songs: plays.songs.filter { Track.isImported($0.key) })
    }

    /// Covers a VPN going up or down too.
    private func networkChanged(isUp: Bool, isExpensive: Bool) {
        hasNetwork = isUp
        downloads.isOnMobileData = isUp && isExpensive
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
        await rescan()
        await sync(force: force)
    }

    /// Siri can start the app without showing it, which skips the usual refresh.
    func wake() async {
        if known.isEmpty { await rescan() }
        if !isOnline { await checkServer() }
        if tracks.isEmpty { await sync() }
    }

    func sync(force: Bool = false) async {
        guard let server, !isSyncing else { return }
        isSyncing = true
        defer { (isSyncing, hasSynced) = (false, true) }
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
            notice = Notice("Your server refused", error)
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
        (isOnline, hasSynced) = (true, false)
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
            importing = (0, 0)
            defer { importing = nil }
            let count = try await Task.detached {
                try Importer.copy(urls) { done, total in Task { @MainActor in if self.importing != nil { self.importing = (done, total) } } }
            }.value
            await rescan()
            say(count == 0 ? "No new audio files found" : "Imported \(count) \(count == 1 ? "file" : "files")")
        } catch {
            notice = Notice("Couldn't import", error)
            // Some files may have made it.
            await rescan()
        }
    }

    /// With something to undo, it stays a little longer.
    func say(_ text: String, isProblem: Bool = false, undo: (() -> Void)? = nil) {
        let new = Toast(text: text, undo: undo)
        toast = new
        UINotificationFeedbackGenerator().notificationOccurred(isProblem ? .warning : .success)
        AccessibilityNotification.Announcement(text).post()
        hiding?.cancel()
        // VoiceOver needs time to get to the button.
        hiding = Task {
            try? await Task.sleep(for: .seconds(undo == nil ? isProblem ? 4 : 2 : UIAccessibility.isVoiceOverRunning ? 15 : 5))
            if !Task.isCancelled { toast = nil }
        }
    }

    /// Also writes waiting edits into FLAC files. One at a time, so an older scan can't undo a newer one.
    func rescan() async { await rescan(restoring: nil, isEditing: false) }

    private func rescan(restoring path: String?, isEditing: Bool) async {
        let last = scanning
        let task = Task {
            await last?.value
            let old = known
            var problem: Error?
            if let path {
                do { try await Task.detached { try FLACHead.restore(Storage.imports.appending(path: path), from: Storage.original(path)) }.value }
                catch { problem = error }
            }
            var found = await Task.detached { await Importer.scan(known: old) }.value
            let waiting = edits.filter { found[$0.key]?.track.format == "FLAC" }
            if !waiting.isEmpty {
                let read = found
                let result = await Task.detached { Self.write(waiting, read) }.value
                problem = problem ?? result.problem
                found = await Task.detached { await Importer.scan(known: read) }.value
                // The file has it now, unless you changed it again in the meantime.
                for path in result.done where edits[path] == waiting[path] { edits[path] = nil }
                if !result.done.isEmpty { saveEdits() }
            }
            if isEditing, let problem { notice = Notice("Couldn't change the file", problem) }
            guard found != old || !waiting.isEmpty else { return }
            known = found
            merge()
            await Task.detached { try? JSONEncoder().encode(Importer.Index(files: found)).write(to: Storage.known, options: .atomic) }.value
        }
        scanning = task
        await task.value
    }

    /// What can't be written stays an edit, which only Peebuz shows.
    nonisolated private static func write(_ edits: [String: Edit], _ known: [String: Importer.Known]) -> (done: [String], problem: Error?) {
        var done: [String] = []
        var problem: Error?
        for (path, edit) in edits {
            guard let track = known[path]?.track else { continue }
            do {
                try FLACHead.write(edit, to: Storage.imports.appending(path: path), reading: track, backup: Storage.original(path))
                done.append(path)
            } catch { problem = error }
        }
        return (done, problem)
    }

    func isEdited(_ track: Track) -> Bool {
        track.importedPath.map { edits[$0] != nil || FileManager.default.fileExists(atPath: Storage.original($0).path(percentEncoded: false)) } ?? false
    }

    /// Without an edit, the song gets its first details back.
    func edit(_ track: Track, _ edit: Edit?, cover: Data? = nil) async {
        guard let path = track.importedPath else { return }
        var edit = edit
        if let id = cover.flatMap(saveCover) { edit?.coverID = id }
        let restores = edit == nil && FileManager.default.fileExists(atPath: Storage.original(path).path(percentEncoded: false))
        edits[path] = edit
        saveEdits()
        merge()
        await rescan(restoring: restores ? path : nil, isEditing: true)
    }

    /// Changes what the imported songs of an album share.
    func edit(_ album: Album, title: String, artist: String, cover: Data?) async {
        let id = cover.flatMap(saveCover)
        for track in album.tracks {
            guard let path = track.importedPath else { continue }
            var edit = Edit(track)
            // Songs by the album's artist follow its new name. Guests keep theirs.
            if track.artist == album.artist { edit.artist = artist }
            (edit.album, edit.albumArtist) = (title, artist)
            if let id { edit.coverID = id }
            edits[path] = edit
        }
        saveEdits()
        merge()
        await rescan(restoring: nil, isEditing: true)
    }

    private func saveCover(_ cover: Data) -> String? {
        let id = "edit-" + SHA256.hash(data: cover).prefix(12).map { String(format: "%02x", $0) }.joined()
        do {
            try cover.write(to: Storage.artworkFile(id), options: .atomic)
            return id
        } catch {
            notice = Notice("Couldn't save the cover", error)
            return nil
        }
    }

    private func saveEdits() {
        do { try JSONEncoder().encode(edits).write(to: Storage.edits, options: .atomic) }
        catch { notice = Notice("Couldn't save the details", error) }
    }

    /// Call `rescan` afterwards.
    func deleteFromPhone(_ track: Track) {
        if let path = importedPath(track) {
            do {
                try FileManager.default.removeItem(at: Storage.imports.appending(path: path))
                try? FileManager.default.removeItem(at: Storage.original(path))
                if edits.removeValue(forKey: path) != nil { saveEdits() }
            } catch { notice = Notice("Couldn't delete \(track.title)", error) }
        }
        downloads.remove([track])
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

    func search(_ text: String) -> [Track] { Self.search(text, in: tracks) }

    static func search(_ text: String, in tracks: [Track]) -> [Track] {
        let text = text.trimmingCharacters(in: .whitespaces), words = text.split(separator: " ")
        guard !words.isEmpty else { return [] }
        // Songs called that first, then those that start with it or have it in the title, then the artists' and albums' songs.
        func place(_ track: Track) -> Int {
            if track.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 0 }
            if track.title.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil { return 1 }
            return words.allSatisfy(track.title.localizedStandardContains) ? 2 : 3
        }
        let found = Dictionary(grouping: tracks.filter { $0.matches(words) }, by: place)
        return (0...3).flatMap { found[$0] ?? [] }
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
        catch { notice = Notice("Couldn't save the library", error) }
        merge()
    }

    private func merge() {
        let edited = known.sorted { $0.key < $1.key }.map { path, file in edits[path]?.applied(to: file.track) ?? file.track }
        let unique = Self.unique(edited)
        let merged = Self.merge(remote: remote, imported: unique.tracks)
        if !unique.others.isEmpty || !duplicates.isEmpty { duplicates = unique.others }
        for (copy, id) in unique.others where favorites.contains(copy.id) {
            favorites.remove(copy.id)
            favorites.insert(id)
        }
        if copies != merged.copies { copies = merged.copies }
        // Every return to the app ends up here, usually with nothing new.
        if tracks != merged.tracks {
            (titles, orders) = (nil, [:])
            tracks = merged.tracks
            albums = Album.group(tracks)
            albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
            byID = Dictionary(tracks.map { ($0.id, $0) }) { first, _ in first }
            // Playlists and the history may name a copy that's no longer listed.
            for (copy, id) in unique.others where byID[copy.id] == nil { byID[copy.id] = byID[id] }
            genres = tracks.reduce(into: [String: Int]()) { counts, track in Set(track.genres ?? []).forEach { counts[$0, default: 0] += 1 } }
                .map { Genre(name: $0, count: $1) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        }
        playlists.replace(Dictionary(copies.map { ($1.id, $0) }) { first, _ in first })
    }

    /// Lists the best copy of a song that's there more than once.
    nonisolated static func unique(_ tracks: [Track]) -> (tracks: [Track], others: [(copy: Track, of: String)]) {
        func rank(_ track: Track) -> (Int, Int, Int) { (track.bitDepth, track.sampleRate, track.bitRate) }
        var kept: [Track] = []
        var places: [String: [Int]] = [:]
        var others: [(Track, String)] = []
        for track in tracks {
            // Without tags, two songs can look the same.
            let place = track.artist == "Unknown Artist" ? nil : places[track.matchKey]?.first { abs(kept[$0].duration - track.duration) <= 2 }
            guard let place else {
                places[track.matchKey, default: []].append(kept.count)
                kept.append(track)
                continue
            }
            let isBetter = rank(track) > rank(kept[place])
            others.append((isBetter ? kept[place] : track, ""))
            if isBetter { kept[place] = track }
        }
        let owners = others.map { copy, _ in
            (copy, places[copy.matchKey]!.map { kept[$0] }.min { abs($0.duration - copy.duration) < abs($1.duration - copy.duration) }!.id)
        }
        return (kept, owners)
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
