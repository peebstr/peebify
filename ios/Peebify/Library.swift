import CryptoKit
import Foundation
import Network
import Observation
import SwiftUI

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
    /// Hundreds of short songs, so they only show in their own playlist, in searches and where you put them.
    private(set) var osu: [Track] = []
    private(set) var albums: [Album] = []
    private(set) var counts = ""
    private(set) var genres: [Genre] = []
    private(set) var isSyncing = false
    private(set) var isOnline = false
    /// It answers, but only tiny replies get through.
    private(set) var isClogged = false
    @ObservationIgnored private var hadTrouble = false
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
    private(set) var importing: (done: Int, total: Int)?

    let downloads = Downloads()
    let playlists = Playlists()

    private var remote: [Track] = []
    @ObservationIgnored private var osuNames = (try? JSONDecoder().decode([String: Osu.Name].self, from: Data(contentsOf: Storage.osu))) ?? [:] {
        didSet { try? JSONEncoder().encode(osuNames).write(to: Storage.osu, options: .atomic) }
    }
    private var known = Importer.saved()
    private(set) var duplicates: [(copy: Track, of: String)] = []
    @ObservationIgnored private var scanning: Task<Void, Never>?
    private var copies: [String: Track] = [:]
    private var byID: [String: Track] = [:]
    private var edits: [String: Edit] = [:]
    private var albumsByID: [String: Album] = [:]
    @ObservationIgnored private var orders: [Order: [Album]] = [:]
    private var titles: [String: [Track]] = [:]
    @ObservationIgnored private var indexed: Int?
    private(set) var revision = 0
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
        if importedPath(track) == nil || isBetterOnServer(track), let file = downloads.file(track) { return file }
        return importedFile(track) ?? downloads.file(track)
    }

    private func isBetterOnServer(_ track: Track) -> Bool { copies[track.id].map(track.isBetter) ?? false }

    func needsDownload(_ track: Track) -> Bool {
        !Track.isImported(track.id) && downloads.file(track) == nil && (localFile(track) == nil || isBetterOnServer(track))
    }

    private func importedPath(_ track: Track) -> String? { track.importedPath ?? copies[track.id]?.importedPath }

    func importedFile(_ track: Track) -> URL? {
        guard let path = importedPath(track) else { return nil }
        let file = Storage.imports.appending(path: path)
        return known[path] != nil || FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) ? file : nil
    }

    func asPlayed(_ track: Track) -> Track {
        guard let copy = copies[track.id], !isBetterOnServer(track) || downloads.file(track) == nil else { return track }
        var played = track
        (played.format, played.bitDepth, played.sampleRate, played.bitRate) = (copy.format, copy.bitDepth, copy.sampleRate, copy.bitRate)
        return played
    }

    func isPlayable(_ track: Track) -> Bool { localFile(track) != nil || isOnline && !Track.isImported(track.id) }

    func music(by artist: String) -> (albums: [Album], guest: [Track]) {
        let own = albums.filter { $0.artist == artist }, ids = Set(own.map(\.id))
        let guest = tracks.filter { !ids.contains($0.albumID) && $0.credits.contains(artist) }
        return (Album.newestFirst(own), own.isEmpty && guest.isEmpty ? osu.filter { $0.credits.contains(artist) } : guest)
    }

    func musicBrainzID(ofArtist name: String) -> String? {
        let songs = tracks.lazy.filter { $0.albumArtist == name && $0.importedPath != nil }.prefix(3)
        return songs.compactMap { self.importedFile($0).flatMap(FLACFile.init(url:))?.tags["MUSICBRAINZ_ALBUMARTISTID"] }.compactMap(UUID.init(uuidString:)).first?.uuidString.lowercased()
    }

    func tracks(inGenre name: String) -> [Track] { name == Osu.genre && !osu.isEmpty ? osu : albums.flatMap(\.tracks).filter { $0.genres?.contains(name) ?? false } }

    var favoriteTracks: [Track] { (tracks + osu).filter { favorites.contains($0.id) } }

    func filtered(_ tracks: [Track]) -> [Track] {
        guard filter.isOn else { return tracks }
        let now = Date.now
        return tracks.filter { filter.matches(asPlayed($0), isLocal: localFile($0) != nil, now: now) }
    }

    private func sortedAlbums(by order: Order) -> [Album] {
        // New sort names change the order, but not the albums.
        _ = revision
        let titled = albums
        if let done = orders[order] { return done }
        let sorted = order.sorted(titled)
        orders[order] = sorted
        return sorted
    }

    func filteredAlbums(by order: Order = .title) -> [Album] {
        let sorted = sortedAlbums(by: order)
        guard filter.isOn else { return sorted }
        let ids = Set(filtered(tracks).map(\.albumID))
        return sorted.filter { ids.contains($0.id) }
    }

    var newestAlbums: [Album] { sortedAlbums(by: .newest) }

    func album(of track: Track) -> Album? { byID[track.id].flatMap { albumsByID[$0.albumID] } }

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

    func entries(_ playlist: Playlist) -> [(index: Int, track: Track)] {
        playlist.songs.enumerated().compactMap { index, id in byID[id].map { (index, $0) } }
    }

    func changePlaylists(_ change: (Playlists) -> Void) {
        change(playlists)
        if isOnline { Task { await syncPlaylists() } }
    }

    func setCover(_ playlist: UUID, _ picture: Data?) {
        if let picture {
            guard let id = saveCover(picture) else { return }
            changePlaylists { $0.changeCover(playlist, .chosen(id)) }
        } else {
            changePlaylists { $0.changeCover(playlist, .removed) }
        }
    }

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

    private func send() async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        var (triedFavorites, triedPlays): (Set<String>, Set<Date>) = ([], [])
        while let server {
            do {
                if let (id, isOn) = outbox.favorites.first(where: { !triedFavorites.contains($0.key) }) {
                    do { try await server.setFavorite(id, isOn) } catch Server.Failure.missing {} catch Server.Failure.rejected(let reason) {
                        guard server == self.server else { continue }
                        triedFavorites.insert(id)
                        if outbox.givesUp(onFavorite: id) { gaveUp("the favorite", id, reason) }
                        continue
                    }
                    guard server == self.server else { continue }
                    if outbox.favorites[id] == isOn { outbox.favorites[id] = nil }
                } else if let play = outbox.plays.first(where: { !triedPlays.contains($0.start) }) {
                    do { try await server.report(play) } catch Server.Failure.missing {} catch Server.Failure.rejected(let reason) {
                        guard server == self.server else { continue }
                        triedPlays.insert(play.start)
                        if outbox.givesUp(on: play) { gaveUp("a play", play.id, reason) }
                        continue
                    }
                    guard server == self.server else { continue }
                    outbox.plays.removeAll { $0 == play }
                    plays.add(play.id, at: play.start)
                } else { return }
            } catch { return }
        }
    }

    private func gaveUp(_ what: String, _ id: String, _ reason: String) {
        notice = Notice(title: "Your server refused \(what) of \(byID[id]?.title ?? "a song")", text: reason)
    }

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
        UserDefaults.standard.removeObject(forKey: Osu.libraryKey)
        osuNames = [:]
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
            try await server.check()
            let version = try await server.libraryVersion()
            guard server == self.server else { return }
            (isOnline, isClogged) = (true, false)
            if force || remote.isEmpty || version == nil || version != UserDefaults.standard.string(forKey: "libraryVersion") {
                let songs = try await server.allSongs()
                guard server == self.server else { return }
                var maps: Set<String> = []
                // The library can be gone, or closed to this account.
                if let id = Osu.library { do { maps = Set(try await server.allSongs(in: id).map(\.id)) } catch Server.Failure.missing {} }
                guard server == self.server else { return }
                let found = Osu.tracks(songs, maps: maps)
                UserDefaults.standard.set(found.unnamed > 0, forKey: Osu.lacksNamesKey)
                replaceRemote(with: Osu.named(Self.sharingCovers(found.tracks), osuNames))
                Task { await learnOsuNames(from: server) }
                var counts = PlayCounts(songs: plays.songs.filter { Track.isImported($0.key) })
                for song in songs { counts.songs[song.id] = song.plays }
                counts.seen = songs.compactMap(\.played).max() ?? .distantPast
                plays = counts
                // This login needs the password itself, which plain HTTP would show to others on the network.
                if server.url.scheme == "https", let artists = try? await server.latinArtists(), server == self.server { 
                    LatinSearch.learn(artists)
                    orders = [:]
                    revision += 1
                }
                UserDefaults.standard.set(version, forKey: "libraryVersion")
            }
            await send()
            await refreshPlays(from: server)
            let starred = try await server.favorites()
            guard server == self.server else { return }
            favorites = outbox.merged(server: starred, local: favorites)
            await syncPlaylists()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch let error as Server.Failure {
            isOnline = false
            notice = Notice("Your server refused", error)
        } catch {
            // Tells a server that's off from a bad network.
            await checkServer()
        }
    }

    func checkServer() async {
        guard let server else { return }
        async let answers = (try? await server.ping()) != nil
        let works = (try? await server.check()) != nil
        let isClogged = works ? false : await answers
        guard !Task.isCancelled, server == self.server else { return }
        if works, hadTrouble { Server.dropConnections() }
        (isOnline, self.isClogged, hadTrouble) = (works, isClogged, !works)
    }

    var trouble: String {
        isClogged ? "Your server answers, but music isn't getting through. Try another network, or switch between 5G and LTE."
            : "Can't reach your server. Check your VPN if you use one."
    }

    func signIn(_ new: Server, isSameServer: Bool = false) async throws {
        try await new.ping()
        try new.save()
        if new.url != server?.url { downloads.cancelAll() }
        if let server, new.isOtherAccount(than: server), !(isSameServer && new.user == server.user) { forgetAccount() }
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
            await rescan()
        }
    }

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

    func edit(_ album: Album, title: String, artist: String, cover: Data?) async {
        let id = cover.flatMap(saveCover)
        for track in album.tracks {
            guard let path = track.importedPath else { continue }
            var edit = Edit(track)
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

    func export() async throws -> URL {
        let better = copies.compactMap { id, copy in byID[id].flatMap { copy.isBetter(than: $0) ? copy.importedPath : nil } }
        let paths = Set((tracks + duplicates.map(\.copy)).compactMap(\.importedPath) + better).filter { known[$0] != nil }
        func song(_ track: Track) -> Export.Song { Export.Song(track, file: importedPath(track).flatMap { paths.contains($0) ? $0 : nil }) }

        var export = Export()
        export.playlists = playlists.all.map { list in
            let cover: String? = if case .chosen(let id) = list.coverChange { id } else { nil }
            return Export.List(name: list.name, comment: list.comment, songs: entries(list).map { song($0.track) }, cover: cover)
        }
        export.history = history.map { .init(song: song($0.track), start: $0.start) }
        // The server has the others.
        export.playCounts = plays.songs.compactMap { id, plays in
            Track.isImported(id) ? byID[id].map { .init(song: song($0), plays: plays.count, last: plays.last) } : nil
        }
        export.favorites = favoriteTracks.filter { Track.isImported($0.id) }.map(song)
        export.corrections = edits.sorted { $0.key < $1.key }.map { path, edit in
            .init(file: path, title: edit.title, artist: edit.artist, album: edit.album, albumArtist: edit.albumArtist, disc: edit.disc, number: edit.number, cover: edit.coverID)
        }
        let chosen = playlists.all.compactMap { if case .chosen(let id) = $0.coverChange { id } else { nil } }
        return try await export.write(
            songs: paths.sorted(), covers: Array(Set(edits.values.compactMap(\.coverID) + chosen)).sorted(),
            named: "Peebify \(Date.now.formatted(.iso8601.year().month().day()))"
        )
    }

    /// Only adds, so a second time changes nothing.
    func restore(from folder: URL) async {
        let isOpen = folder.startAccessingSecurityScopedResource()
        defer { if isOpen { folder.stopAccessingSecurityScopedResource() } }
        do {
            importing = (0, 0)
            defer { importing = nil }
            let export = try await Task.detached {
                let export = try Export.read(from: folder)
                // From inside the folder, so every song gets the path and the id it had.
                let songs = (try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "Songs"), includingPropertiesForKeys: nil)) ?? []
                _ = try Importer.copy(songs) { done, total in Task { @MainActor in if self.importing != nil { self.importing = (done, total) } } }
                return export
            }.value
            await rescan()
            await correct(export.corrections, from: folder)
            let missing = add(export, from: folder)
            if missing > 0 {
                notice = Notice(title: "Imported, but \(missing) \(missing == 1 ? "song wasn't" : "songs weren't") found", text: server == nil
                    ? "They were on your server. Connect to it, then import the folder again to add them." : "They aren't in your library. If they come back, import the folder again to add them.")
            } else { say("Import finished") }
        } catch { notice = Notice("Couldn't import", error) }
    }

    private func correct(_ corrections: [Export.Correction], from folder: URL) async {
        var isChanged = false
        for saved in corrections where edits[saved.file] == nil && known[saved.file] != nil {
            let new = Edit(saved, coverID: Export.cover(saved.cover, in: folder).flatMap(saveCover) ?? known[saved.file]?.track.coverID)
            guard new.applied(to: known[saved.file]!.track) != known[saved.file]!.track else { continue }
            edits[saved.file] = new
            isChanged = true
        }
        guard isChanged else { return }
        saveEdits()
        merge()
        await rescan(restoring: nil, isEditing: true)
    }

    private func add(_ export: Export, from folder: URL) -> Int {
        func key(_ title: String, _ artist: String, _ album: String, _ disc: Int, _ number: Int) -> String {
            [title, artist, album, "\(disc)", "\(number)"].joined(separator: "\u{1F}").lowercased()
        }
        let exact = Dictionary(tracks.map { (key($0.title, $0.artist, $0.album, $0.disc, $0.number), $0) }) { first, _ in first }
        let loose = Dictionary(grouping: tracks) { Find.plain($0.title) + "\u{1F}" + Find.plain($0.artist) }
        let ofCopy = Dictionary(copies.compactMap { id, copy in copy.importedPath.map { ($0, id) } }) { first, _ in first }
        var missing: Set<String> = []
        func track(_ song: Export.Song) -> Track? {
            let id = song.file.map { ofCopy[$0] ?? "import:" + $0 }
            let name = key(song.title, song.artist, song.album, song.disc, song.number)
            let found = id.flatMap { byID[$0] } ?? exact[name]
                ?? loose[Find.plain(song.title) + "\u{1F}" + Find.plain(song.artist)]?.first { abs($0.duration - song.seconds) <= 2 }
            if found == nil { missing.insert(name) }
            return found
        }

        let lists = export.playlists.map { ($0, $0.songs.compactMap(track)) }
        changePlaylists { playlists in
            for (list, songs) in lists {
                if let old = playlists.all.first(where: { $0.name == list.name }) {
                    playlists.edit(old.id) { playlist in
                        var previous: String?
                        for song in songs.map(\.id) {
                            if !playlist.songs.contains(song) {
                                playlist.songs.insert(song, at: previous.flatMap { playlist.songs.lastIndex(of: $0) }.map { $0 + 1 } ?? 0)
                            }
                            previous = song
                        }
                    }
                } else {
                    let id = playlists.create(list.name, songs)
                    if let comment = list.comment, !comment.isEmpty { playlists.edit(id) { $0.comment = comment } }
                    if let cover = Export.cover(list.cover, in: folder).flatMap(saveCover) { playlists.changeCover(id, .chosen(cover)) }
                }
            }
        }
        for song in export.favorites.compactMap(track) where !favorites.contains(song.id) { toggleFavorite(song) }

        var counts = plays
        for saved in export.playCounts {
            // The server counts its own.
            guard let song = track(saved.song), Track.isImported(song.id) else { continue }
            let now = counts.songs[song.id]
            counts.songs[song.id] = Plays(count: max(now?.count ?? 0, saved.plays), last: [now?.last, saved.last].compactMap { $0 }.max())
        }
        plays = counts

        func mark(_ id: String, _ start: Date) -> String { "\(id) \(Int(start.timeIntervalSince1970))" }
        let heard = Set(history.map { mark($0.track.id, $0.start) })
        let older = export.history.compactMap { play in track(play.song).map { Played(track: $0, start: play.start) } }.filter { !heard.contains(mark($0.track.id, $0.start)) }
        if !older.isEmpty { saveHistory(Array((history + older).sorted { $0.start > $1.start }.prefix(500))) }
        return missing.count
    }

    func indexTitles() async {
        guard indexed != revision else { return }
        let (now, all) = (revision, tracks)
        let found = await Self.titles(all)
        if now == revision { (titles, indexed) = (found, now) }
    }

    @concurrent private static func titles(_ tracks: [Track]) async -> [String: [Track]] { Dictionary(grouping: tracks) { Find.plain($0.title) } }

    func owned(_ find: Find) -> Track? {
        let place = Find.plain(find.path)
        for title in find.titles {
            let match = titles[title]?.first { track in
                (find.duration == 0 || track.duration == 0 || abs(Double(find.duration) - track.duration) <= 3)
                    && [track.albumArtist, track.artist, track.album].contains { !Find.plain($0).isEmpty && place.contains(Find.plain($0)) }
            }
            if let match { return asPlayed(match) }
        }
        return nil
    }

    func search(_ text: String) -> [Track] {
        let all = tracks + osu, words = text.split(separator: " ")
        let found = Self.search(text, in: all), ids = Set(found.map(\.id))
        return found + all.filter { !ids.contains($0.id) && osuNames[$0.id]?.isTagged(words) == true }
    }

    nonisolated static func search(_ text: String, in tracks: [Track]) -> [Track] {
        let text = text.trimmingCharacters(in: .whitespaces), words = text.split(separator: " ")
        guard !words.isEmpty else { return [] }
        let plain = LatinSearch.plain(text)
        func place(_ track: Track) -> Int {
            if track.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 0 }
            if track.title.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil { return 1 }
            let latin = LatinSearch.latin(track.title)
            if !latin.isEmpty, !plain.isEmpty, (latin + "|").contains("|\(plain)|") { return 0 }
            if !latin.isEmpty, !plain.isEmpty, latin.contains("|\(plain)") { return 1 }
            return LatinSearch.finds(words, in: [track.title]) ? 2 : 3
        }
        let found = Dictionary(grouping: tracks.filter { $0.matches(words) }, by: place)
        return (0...3).flatMap { found[$0] ?? [] }
    }

    func tracks(spoken: String) -> [Track] {
        let words = Self.meaningful(spoken)
        guard !words.isEmpty else { return tracks }
        if ["favorites", "favourites", "favorite", "favourite"].contains(words.lowercased()), !favorites.isEmpty { return favoriteTracks }
        let found = Self.search(spoken, in: tracks + osu)
        let matches = Album.group(found.isEmpty ? Self.search(words, in: tracks + osu) : found).flatMap(\.tracks)
        let isTitle = { (track: Track) in track.title.localizedStandardCompare(words) == .orderedSame }
        return matches.filter(isTitle) + matches.filter { !isTitle($0) }
    }

    nonisolated static func meaningful(_ spoken: String) -> String {
        let filler: Set = ["play", "some", "my", "the", "a", "any", "music", "song", "songs", "album", "by", "from", "in", "on", "peebify"]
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

    private func learnOsuNames(from server: Server) async {
        var names = osuNames
        let songs = remote.filter { $0.genres == [Osu.genre] && $0.albumArtist != Osu.various }
        for isKnown in [false, true] {
            var missed = 0
            for track in songs where (names[track.id] != nil) == isKnown && names[track.id]?.tags == nil {
                guard Osu.showsOriginals, server == self.server else { break }
                if let name = try? await server.osuName(track.id), name != names[track.id] {
                    names[track.id] = name
                    continue
                }
                missed += 1
                // Without the plugin no song has a name, and before 1.2 none has tags.
                if missed == 20, names.values.allSatisfy({ isKnown && $0.tags == nil }) { break }
            }
        }
        guard server == self.server, names != osuNames else { return }
        osuNames = names
        replaceRemote(with: Osu.named(remote, names))
    }

    func showOsuNames() {
        replaceRemote(with: Osu.named(remote, osuNames))
        if let server { Task { await learnOsuNames(from: server) } }
    }

    func showOsu() {
        merge()
        count()
    }

    private func count() {
        let countsOsu = Osu.isCounted && !osu.isEmpty
        let albums = countsOsu ? Album.group(tracks + osu) : albums
        counts = [(Artist.all(in: albums).count, "artist"), (albums.count, "album"), (tracks.count + (countsOsu ? osu.count : 0), "song")]
            .map { "\($0.formatted()) \($1)\($0 == 1 ? "" : "s")" }.joined(separator: " · ")
    }

    private func replaceRemote(with fresh: [Track]) {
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
        let spellings = Genre.spellings(in: merged.tracks)
        let songs = merged.tracks.map { track in
            var song = track
            var seen: Set<String> = []
            song.genres = track.genres?.compactMap { spellings[$0] }.filter { seen.insert($0).inserted }
            return song
        }
        let genresInFilter = Set(filter.genres.map { spellings[$0] ?? $0 })
        if filter.genres != genresInFilter { filter.genres = genresInFilter }
        let maps = !Osu.isApart ? [] : songs.filter { $0.genres == [Osu.genre] }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let music = maps.isEmpty ? songs : songs.filter { $0.genres != [Osu.genre] }
        if tracks != music || osu != maps {
            orders = [:]
            revision += 1
            (tracks, osu) = (music, maps)
            albums = Album.group(tracks)
            albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
            count()
            byID = Dictionary(songs.map { ($0.id, $0) }) { first, _ in first }
            for (copy, id) in unique.others where byID[copy.id] == nil { byID[copy.id] = byID[id] }
            genres = tracks.reduce(into: [String: Int]()) { counts, track in Set(track.genres ?? []).forEach { counts[$0, default: 0] += 1 } }
                .map { Genre(name: $0, count: $1) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        }
        playlists.replace(Dictionary(copies.map { ($1.id, $0) }) { first, _ in first })
    }

    nonisolated static func unique(_ tracks: [Track]) -> (tracks: [Track], others: [(copy: Track, of: String)]) {
        func rank(_ track: Track) -> (Int, Int, Int) { (track.bitDepth, track.sampleRate, track.bitRate) }
        var kept: [Track] = []
        var places: [String: [Int]] = [:]
        var others: [(Track, String)] = []
        for track in tracks {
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
