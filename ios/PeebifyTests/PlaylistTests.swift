import AVFoundation
import XCTest
@testable import Peebify

/// The ones that sync need the servers `test.sh` starts, and are skipped without them.
@MainActor
final class PlaylistTests: XCTestCase {
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var playlists: Playlists!
    /// The phone's own account. Used directly, it stands for another app that changes something.
    private var server: Server!
    private var a = "", b = "", c = "", d = ""

    override func setUp() async throws { playlists = Playlists(file: file) }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }

    private func connect(_ variable: String = "NAVIDROME") async throws {
        guard let url = ProcessInfo.processInfo.environment[variable].flatMap(URL.init(string:)) else { throw XCTSkip("Run ios/test.sh") }
        server = Server(url: url, user: "me", password: "p")
        for user in ["me", "owner"] {
            let account = Server(url: url, user: user, password: "p")
            for list in try await account.playlists() where list.owner == user { try await account.deletePlaylist(list.id) }
        }
        let songs = try await server.allSongs().map(\.id).sorted()
        (a, b, c, d) = (songs[0], songs[1], songs[2], songs[3])
    }

    private func sync() async throws { try await playlists.sync(with: server) { true } }

    private func failToSync() async {
        let off = Server(url: URL(string: "http://127.0.0.1:9")!, user: "me", password: "p")
        do { try await playlists.sync(with: off) { true }; XCTFail("should fail") } catch {}
    }

    private func onServer() async throws -> [Server.Reply.Playlist] {
        var all: [Server.Reply.Playlist] = []
        for list in try await server.playlists() { all.append(try await server.playlist(list.id)) }
        return all
    }

    private func track(_ id: String) -> Track {
        Track(id: id, title: id, artist: "", album: "", albumArtist: "", albumID: "", format: "FLAC")
    }

    func testPausingStopsReconnecting() async throws {
        try await connect()
        let library = Library(), player = Player(library: library)
        defer { player.pause(); library.signOut() }
        try await library.signIn(server)
        for stop in [{ player.toggle() }, { player.pause() }, { player.next() }] {
            // The server answers, but it can't send a song it doesn't have.
            player.play([track("missing")], bySiri: true)
            for _ in 0..<800 where !player.isReconnecting { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(player.isReconnecting)
            stop()
            XCTAssertFalse(player.isReconnecting)
            try await Task.sleep(for: .seconds(2.5))
            XCTAssertFalse(player.isOn, "It started again by itself")
            XCTAssertNil(player.failure)
        }
        player.resume()
        for _ in 0..<200 where !player.isOn { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(player.isOn, "Play has to work after a pause")
    }

    private func flac(_ rate: Int) async throws -> Track {
        let found = try await server.allSongs().map(\.asTrack).first { $0.format == "FLAC" && $0.sampleRate == rate }
        return try XCTUnwrap(found)
    }

    private func arrived() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("Peebify-") && $0.hasSuffix(".flac") })
    }

    private func until(_ what: String, _ check: () -> Bool) async throws {
        for _ in 0..<750 where !check() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssert(check(), "Never happened: \(what)")
    }

    func testAStreamedFLACIsDownloadedOnce() async throws {
        try await connect()
        let before = arrived()
        func files() -> Int { arrived().subtracting(before).count }
        let library = Library(), player = Player(library: library)
        defer { player.pause(); library.signOut() }
        try await library.signIn(server)

        for rate in [44100, 192_000] {
            let song = try await flac(rate)
            player.play([song], bySiri: true)
            try await until("\(rate) plays while it arrives") { player.isPlaying && player.time > 1 }
            XCTAssertEqual(files(), 1)
            player.seek(to: 40)
            XCTAssertEqual(player.time, 40)
            try await until("it plays on from there") { player.isPlaying && player.time > 40.5 && player.time < 45 }
            player.seek(to: 20)
            try await until("it jumps again") { player.isPlaying && player.time > 20.5 && player.time < 25 }
            player.pause()
            try await until("it pauses") { !player.isOn }
            player.seek(to: 30)
            try await Task.sleep(for: .seconds(1))
            XCTAssertFalse(player.isOn, "Jumping while paused started it")
            XCTAssertEqual(player.time, 30)
            player.resume()
            try await until("it plays from there") { player.isPlaying && player.time > 30.5 && player.time < 35 }
            XCTAssertEqual(files(), 1)
        }

        let found = try await server.allSongs().map(\.asTrack).first { $0.format != "FLAC" }
        let other = try XCTUnwrap(found)
        player.play([try await flac(44100), try await flac(192_000), other], bySiri: true)
        try await until("the next song arrives too") { player.time > 1 && files() == 2 }
        player.next()
        try await until("the next song plays, and the last one is deleted") { player.isPlaying && player.time > 1 && files() == 1 }
        player.next()
        try await until("nothing is left behind") { files() == 0 }
    }

    func testMobileDataOnlyDownloadsForAJump() async throws {
        try await connect()
        let before = arrived(), song = try await flac(44100)
        let library = Library(), player = Player(library: library)
        defer { player.pause(); library.signOut() }
        try await library.signIn(server)
        // The first look at the network would undo this.
        try await until("the network is known") { library.hasNetwork }
        library.downloads.isOnMobileData = true
        player.play([song], bySiri: true)
        try await until("it streams") { player.isPlaying && player.time > 1 }
        XCTAssertEqual(arrived(), before)
        player.seek(to: 40)
        try await until("it plays on from there") { player.isPlaying && player.time > 40.5 && player.time < 45 }
        XCTAssertEqual(arrived().subtracting(before).count, 1)
    }

    private func setSpeed(_ speed: String) async throws { _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:48544/\(speed)")!) }

    private func seconds(_ count: Int, _ check: () -> Bool = { false }) async throws {
        for _ in 0..<count * 10 where !check() { try await Task.sleep(for: .milliseconds(100)) }
    }

    /// Mobile data is the plain stream, without a file.
    private func slowPlayer() async throws -> (library: Library, player: Player, song: Track) {
        try await connect("NAVIDROME_SLOW")
        try await setSpeed("0")
        let song = try await flac(44100), library = Library(), player = Player(library: library)
        try await library.signIn(server)
        try await until("the network is known") { library.hasNetwork }
        library.downloads.isOnMobileData = true
        return (library, player, song)
    }

    func testASlowStreamIsNotCutOff() async throws {
        let (library, player, song) = try await slowPlayer()
        defer { player.pause(); library.signOut() }
        // The song needs about 90,000 bytes a second.
        try await setSpeed("30000")
        player.play([song], bySiri: true)
        var waits = 0
        for _ in 0..<60 where waits <= 12 {
            try await Task.sleep(for: .seconds(1))
            waits = player.isBuffering ? waits + 1 : 0
            XCTAssertFalse(player.isReconnecting, "It gave up on a slow stream")
        }
        XCTAssertGreaterThan(waits, 12, "It never waited long enough to tell")
        // Nothing arrives any more, but the connection stays open.
        try await setSpeed("1")
        try await seconds(60) { player.isReconnecting }
        XCTAssertTrue(player.isReconnecting, "It never noticed the dead stream")
        try await setSpeed("0")
        try await seconds(20) { player.isPlaying && !player.isBuffering && !player.isReconnecting }
        XCTAssertTrue(player.isPlaying && !player.isReconnecting, "It didn't go on")
    }

    private func playUntilTheServerIsGone() async throws -> (library: Library, player: Player) {
        let (library, player, song) = try await slowPlayer()
        player.retries = [1]
        try await setSpeed("30000")
        player.play([song], bySiri: true)
        try await seconds(40) { player.time > 1 }
        try await setSpeed("off")
        try await seconds(60) { player.failure != nil }
        XCTAssertEqual(player.failure, "Can't reach your server. Check your VPN if you use one.")
        XCTAssertTrue(player.isOn)
        return (library, player)
    }

    func testGoesOnWhenTheServerIsBack() async throws {
        let (library, player) = try await playUntilTheServerIsGone()
        defer { player.pause(); library.signOut() }
        let place = player.time
        try await setSpeed("0")
        try await seconds(25) { player.isPlaying && !player.isReconnecting && player.time > place + 0.5 }
        XCTAssertNil(player.failure)
        XCTAssertGreaterThan(player.time, place)
        XCTAssertLessThan(player.time, place + 20)
    }

    func testStaysQuietIfHeadphonesLeaveWhileTheServerIsGone() async throws {
        let (library, player) = try await playUntilTheServerIsGone()
        defer { player.pause(); library.signOut() }
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        try await seconds(1)
        XCTAssertFalse(player.isOn)
        XCTAssertNil(player.failure)
        try await setSpeed("0")
        await library.checkServer()
        XCTAssertTrue(library.isOnline)
        try await seconds(3)
        XCTAssertFalse(player.isOn, "It started although it was stopped")
    }

    func testGetsArtistNamesFromNavidrome() async throws {
        try await connect()
        _ = try await server.latinArtists()
    }

    func testGoesOnWhenMoreThanTinyRepliesGetThrough() async throws {
        try await connect("NAVIDROME_SLOW")
        try await setSpeed("0")
        let song = try await flac(44100), library = Library(), player = Player(library: library)
        defer { player.pause(); library.signOut() }
        try await library.signIn(server)
        try await until("the library is here") { library.hasNetwork && !library.isSyncing && library.tracks.contains { $0.id == song.id } }
        for isMobile in [false, true] {
            library.downloads.isOnMobileData = isMobile
            try await setSpeed("tiny")
            try await server.ping()
            player.play([isMobile ? try await other(than: song, in: library) : song], bySiri: true)
            try await seconds(40) { player.failure != nil }
            XCTAssertTrue(library.isClogged)
            XCTAssertFalse(library.isOnline, "A ping isn't enough")
            XCTAssertEqual(player.failure, library.trouble)
            try await setSpeed("0")
            try await seconds(30) { player.isPlaying && !player.isReconnecting && player.time > 0.5 }
            XCTAssertGreaterThan(player.time, 0.5, "It didn't go on by itself")
            XCTAssertTrue(library.isOnline)
            XCTAssertFalse(library.isClogged)
            player.pause()
        }
    }

    private func other(than song: Track, in library: Library) async throws -> Track { try XCTUnwrap(library.tracks.first { $0.format == "FLAC" && $0.id != song.id }) }

    func testAnArrivingSongGoesOnAfterADrop() async throws {
        try await connect()
        let track = try await flac(192_000)
        let (whole, _) = try await URLSession.shared.data(from: server.stream(track))
        let song = ArrivingSong(track, from: server)
        defer { song.cancel() }
        song.startOrResume()
        while song.received == 0 { await Task.yield() }
        song.task?.cancel()
        let atDrop = song.received
        XCTAssertLessThan(atDrop, whole.count, "It arrived too fast to interrupt")
        try await song.finished()
        XCTAssertEqual(try Data(contentsOf: song.file), whole)

        let missing = ArrivingSong(self.track("missing"), from: server)
        missing.startOrResume()
        do { try await missing.finished(); XCTFail("An error isn't a song") } catch {}
    }

    func testAServerCanMoveToANewAddress() async throws {
        try await connect()
        let library = Library()
        defer { library.signOut() }
        try await library.signIn(server)
        var id: UUID!
        library.changePlaylists { id = $0.create("Moved", [track(a), track("import:x")]) }
        for _ in 0..<200 where library.playlists[id]?.serverID == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(library.playlists[id]?.serverID)

        let port = try XCTUnwrap(server.url.port)
        let moved = Server(url: URL(string: "http://localhost:\(port)")!, user: "me", password: "p")
        try await library.signIn(moved, isSameServer: true)
        XCTAssertEqual(library.server, moved)
        XCTAssertEqual(library.playlists[id]?.songs, [a, "import:x"])
        try await library.signIn(server)
        XCTAssertNil(library.playlists[id], "another server starts without them")
    }

    func testLoadsTheNewServerWhenChangedDuringASync() async throws {
        try await connect("NAVIDROME_SLOW")
        try await setSpeed("0")
        let old = server!, library = Library()
        defer { library.signOut() }
        try await connect()
        try await setSpeed("3000")
        UserDefaults.standard.removeObject(forKey: "libraryVersion")
        try await library.signIn(old)
        try await until("the old server is loading") { library.isSyncing }
        try await library.signIn(server)
        XCTAssertTrue(library.isSyncing, "the old server is still loading")
        try await setSpeed("0")
        try await until("the new server is loaded") { library.hasSynced && !library.isSyncing }
        XCTAssertEqual(UserDefaults.standard.string(forKey: "libraryVersion")?.contains(server.url.absoluteString), true)
    }

    func testServerOrderKeepsPhoneOnlySongsInPlace() {
        XCTAssertEqual(Playlist.merged(server: ["b", "a", "c"], local: ["import:0", "a", "import:1", "import:2", "b"]),
                       ["import:0", "b", "a", "import:1", "import:2", "c"])
        XCTAssertEqual(Playlist.merged(server: ["b"], local: ["a", "import:1", "b"]), ["import:1", "b"])
    }

    func testChangesReachTheServer() async throws {
        try await connect()
        playlists.create("Rock + Röll & co", [a, "import:x", b].map(track))
        let id = try XCTUnwrap(playlists.all.first?.id)
        await failToSync()
        playlists = Playlists(file: file)
        try await sync()
        let there = try await onServer()
        XCTAssertEqual(there.map(\.name), ["Rock + Röll & co"])
        XCTAssertEqual(there.map(\.songs), [[a, b]])
        XCTAssertEqual(playlists[id]?.songs, [a, "import:x", b])

        playlists.add([track(b), track(c)], to: id)
        playlists.edit(id) { $0.name = "Quiet" }
        try await sync()
        let changed = try await onServer()
        XCTAssertEqual(changed.map(\.id), there.map(\.id))
        XCTAssertEqual(changed.map(\.songs), [[a, b, c]])
        XCTAssertEqual(changed.map(\.name), ["Quiet"])

        try await sync()
        let same = try await onServer()
        XCTAssertEqual(same.map(\.changed), changed.map(\.changed), "nothing to send")

        playlists.edit(id) { $0.songs = ["import:x"] }
        try await sync()
        let emptied = try await onServer()
        XCTAssertEqual(emptied.map(\.songs), [[]])
        XCTAssertEqual(playlists[id]?.songs, ["import:x"])

        playlists.delete(id)
        try await sync()
        let left = try await onServer()
        XCTAssertTrue(left.isEmpty)
        XCTAssertTrue(playlists.all.isEmpty)
    }

    func testServerChangesReachThePhone() async throws {
        try await connect()
        let mine = try await server.createPlaylist("Mine", comment: nil, songs: [a, b])
        let owner = Server(url: server.url, user: "owner", password: "p")
        let theirs = try await owner.createPlaylist("Theirs", comment: nil, songs: [c])
        _ = try await URLSession.shared.data(from: owner.endpoint("updatePlaylist", ["playlistId": theirs.id, "public": "true"]))
        try await sync()
        XCTAssertEqual(playlists.all.map(\.name), ["Mine", "Theirs"])
        let (first, second) = (playlists.all[0].id, playlists.all[1].id)
        playlists.add([track(d)], to: second)
        XCTAssertEqual(playlists[second]?.songs, [c], "read only")

        _ = try await server.replacePlaylist(mine.id, name: "Renamed", comment: nil, songs: [b, a])
        _ = try await owner.replacePlaylist(theirs.id, name: "Theirs", comment: nil, songs: [d])
        try await sync()
        XCTAssertEqual(playlists[first]?.name, "Renamed")
        XCTAssertEqual(playlists[first]?.songs, [b, a])
        XCTAssertEqual(playlists[second]?.songs, [d])

        try await server.deletePlaylist(mine.id)
        try await sync()
        XCTAssertNil(playlists[first])
    }

    func testMergesChangesThatDontClash() {
        func merge(_ mine: String, _ theirs: String, base: String = "abcd") -> String? {
            func content(_ songs: String) -> Playlist.Content { .init(name: "N", songs: songs.map(String.init)) }
            return Playlist.mergedUnlessClashing(base: content(base), mine: content(mine), theirs: content(theirs))?.songs.joined()
        }
        XCTAssertEqual(merge("abcdx", "abcdy"), "abcdxy")
        XCTAssertEqual(merge("xabcd", "abcyd"), "xabcyd")
        XCTAssertEqual(merge("abcdx", "abcdx"), "abcdx", "both added the same song")
        XCTAssertEqual(merge("abcdxy", "yabcd"), "yabcdx")
        XCTAssertEqual(merge("abd", "abcdy"), "abdy", "removed here, added there")
        XCTAssertEqual(merge("abcdx", "bcd"), "bcdx")
        XCTAssertEqual(merge("bcd", "abc"), "bc")
        XCTAssertEqual(merge("dcba", "abcdy"), "dycba", "moved here, added there")
        XCTAssertEqual(merge("abcdx", "badc"), "badxc")
        XCTAssertEqual(merge("", "abcdy"), "y")
        XCTAssertNil(merge("bacd", "abdc"), "both moved songs")
        XCTAssertNil(merge("abd", "cabd"), "removed here, moved there")
        XCTAssertNil(merge("abcdx", "abcda"), "copies of a song")

        func content(_ name: String, _ comment: String?) -> Playlist.Content { .init(name: name, songs: ["a"], comment: comment) }
        XCTAssertEqual(Playlist.mergedUnlessClashing(base: content("N", nil), mine: content("Mine", ""), theirs: content("N", "Text")), content("Mine", "Text"))
        XCTAssertNil(Playlist.mergedUnlessClashing(base: content("N", nil), mine: content("Mine", nil), theirs: content("Theirs", nil)))
        XCTAssertNil(Playlist.mergedUnlessClashing(base: content("N", nil), mine: content("N", "x"), theirs: content("N", "y")))
    }

    func testAdditionsOnBothSidesAreMerged() async throws {
        try await connect()
        let mix = try await server.createPlaylist("Mix", comment: nil, songs: [a])
        try await sync()
        let id = playlists.all[0].id
        playlists.add([track("import:x"), track(b)], to: id)
        _ = try await server.replacePlaylist(mix.id, name: "Better mix", comment: "Text", songs: [a, c])
        playlists = Playlists(file: file)
        try await sync()
        XCTAssertNil(playlists.problem)
        XCTAssertEqual(playlists.all.map(\.name), ["Better mix"])
        XCTAssertEqual(playlists[id]?.songs, [a, "import:x", b, c])
        XCTAssertEqual(playlists[id]?.comment, "Text")
        let there = try await onServer()
        XCTAssertEqual(there.map(\.songs), [[a, b, c]])
        XCTAssertEqual(there.map(\.comment), ["Text"])

        // The change arrived, but its reply was lost.
        playlists.edit(id) { $0.songs.append(d) }
        _ = try await server.replacePlaylist(mix.id, name: "Better mix", comment: "Text", songs: [a, b, c, d])
        try await sync()
        XCTAssertEqual(playlists.all.count, 1)
        XCTAssertFalse(playlists.all.contains(where: \.isUnsent))
    }

    func testAsksWhenBothSidesChangedTheSame() async throws {
        try await connect()
        for choice in [Playlist.Choice.phone, .server, .both] {
            let mix = try await server.createPlaylist("Mix", comment: nil, songs: [a, b, c])
            try await sync()
            let id = try XCTUnwrap(playlists.all.first { $0.serverID == mix.id }?.id)
            playlists.edit(id) { $0.songs = [c, a, b, "import:x"] }
            _ = try await server.replacePlaylist(mix.id, name: "Mix", comment: nil, songs: [b, a, c])
            for _ in 0..<2 {
                try await sync()
                XCTAssertNotNil(playlists.problem)
                XCTAssertEqual(playlists[id]?.songs, [c, a, b, "import:x"])
                XCTAssertEqual(playlists[id]?.clash?.theirs.songs, [b, a, c])
                let there = try await server.playlist(mix.id)
                XCTAssertEqual(there.songs, [b, a, c], "Nothing is sent before you choose")
                playlists = Playlists(file: file)
                playlists.problem = "seen"
            }
            playlists.settle(id, choice)
            try await sync()
            let there = try await onServer()
            switch choice {
            case .phone:
                XCTAssertEqual(there.map(\.songs), [[c, a, b]])
                XCTAssertEqual(playlists.all.map(\.songs), [[c, a, b, "import:x"]])
            case .server:
                XCTAssertEqual(there.map(\.songs), [[b, a, c]])
                XCTAssertEqual(playlists.all.map(\.songs), [[b, "import:x", a, c]])
            case .both:
                XCTAssertEqual(Set(there.map(\.name)), ["Mix", "Mix (iPhone)"])
                XCTAssertEqual(playlists.all.map(\.name), ["Mix", "Mix (iPhone)"])
                XCTAssertEqual(playlists.all.map(\.songs), [[b, a, c], [c, a, b, "import:x"]])
            }
            XCTAssertFalse(playlists.all.contains { $0.isUnsent || $0.clash != nil })
            for list in there { try await server.deletePlaylist(list.id) }
            try await sync()
            XCTAssertTrue(playlists.all.isEmpty)
        }
    }

    func testAWrongPasswordLosesNothing() async throws {
        try await connect()
        playlists.create("Unsent", [track(a)])
        let wrong = Server(url: server.url, user: "me", password: "wrong")
        do {
            try await playlists.sync(with: wrong) { true }
            XCTFail("It was let in")
        } catch Server.Failure.signedOut {}
        XCTAssertTrue(playlists.all[0].isUnsent)
        XCTAssertNil(playlists.problem)
        try await sync()
        let there = try await onServer()
        XCTAssertEqual(there.map(\.name), ["Unsent"])
    }

    func testPlaysAndFavoritesReachTheServer() async throws {
        try await connect()
        let library = Library()
        defer { library.signOut() }
        try await library.signIn(server)
        for _ in 0..<200 where !library.tracks.contains(where: { $0.id == a }) || library.isSyncing { try await Task.sleep(for: .milliseconds(50)) }
        let song = try XCTUnwrap(library.tracks.first { $0.id == a })
        let wasFavorite = library.favorites.contains(a)
        library.toggleFavorite(song)
        library.played(song, since: .now)
        var plays = 0
        for _ in 0..<100 {
            let favorites = try await server.favorites()
            plays = try await server.allSongs().first { $0.id == a }?.playCount ?? 0
            if favorites.contains(a) != wasFavorite, plays > 0 {
                let recent = try await server.played(since: .now - 3600).songs
                XCTAssertTrue(recent.contains { $0.id == a && $0.playCount == plays })
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("They never arrived")
    }

    func testPlaylistsWithoutABaseAsk() async throws {
        try await connect()
        let mix = try await server.createPlaylist("Mix", comment: nil, songs: [a, b])
        let old = #"{"all":[{"id":"\#(UUID().uuidString)","name":"Mix","songs":["\#(a)"],"serverID":"\#(mix.id)","version":"old","isUnsent":true,"isReadOnly":false}],"deleted":[]}"#
        try Data(old.utf8).write(to: file)
        playlists = Playlists(file: file)
        try await sync()
        XCTAssertEqual(playlists.all.map(\.songs), [[a]])
        XCTAssertEqual(playlists.all[0].clash?.theirs.songs, [a, b])
    }

    func testDescriptionsSyncBothWays() async throws {
        try await connect()
        playlists.create("New", [track(a)])
        let id = playlists.all[0].id
        playlists.edit(id) { $0.comment = "Line 1\nä + b & c" }
        try await sync()
        let made = try await onServer()
        XCTAssertEqual(made.map(\.comment), ["Line 1\nä + b & c"])
        XCTAssertEqual(playlists[id]?.isUnsent, false)

        // Written on the server while the phone had another change waiting.
        playlists.edit(id) { $0.name = "Renamed" }
        _ = try await server.replacePlaylist(made[0].id, name: "New", comment: "From the server", songs: [a])
        try await sync()
        let both = try await onServer()
        XCTAssertEqual(both.map(\.comment), ["From the server"])
        XCTAssertEqual(both.map(\.name), ["Renamed"])
        XCTAssertEqual(playlists[id]?.comment, "From the server")

        playlists.edit(id) { $0.comment = "" }
        try await sync()
        let cleared = try await onServer()
        XCTAssertEqual(cleared.map { $0.comment ?? "" }, [""])
    }

    private func picture(_ color: UIColor) throws -> String {
        let id = "test-\(UUID().uuidString)"
        let size = CGSize(width: 300, height: 300)
        try UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { color.setFill(); $0.fill(CGRect(origin: .zero, size: size)) }
            .write(to: Storage.artworkFile(id))
        addTeardownBlock { try? FileManager.default.removeItem(at: Storage.artworkFile(id)) }
        return id
    }

    /// The server names a new cover some time after it got it.
    private func waitForCover(_ list: String, otherThan old: String? = nil, tries: Int = 60) async throws -> String {
        for _ in 0..<tries {
            if let cover = try await server.playlist(list).coverArt, cover.contains("_"), cover != old { return cover }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw URLError(.timedOut)
    }

    func testCoversSyncBothWays() async throws {
        try await connect()
        let list = try await server.createPlaylist("Mix", comment: nil, songs: [a]).id
        let automatic = try? await waitForCover(list, tries: 6)
        try await sync()
        let id = playlists.all[0].id
        XCTAssertEqual(playlists[id]?.shownCover, automatic)

        let red = try picture(.red)
        playlists.changeCover(id, .chosen(red))
        await failToSync()
        XCTAssertEqual(playlists[id]?.shownCover, red)
        playlists = Playlists(file: file)
        try await sync()
        XCTAssertNil(playlists.problem)
        XCTAssertNil(playlists[id]?.coverChange)
        XCTAssertEqual(playlists[id]?.shownCover, red, "the server has no name for it yet")

        playlists.edit(id) { $0.songs.append(b) }
        try await sync()
        XCTAssertEqual(playlists.all.count, 1, "the upload must not look like someone else's change")
        let uploaded = try await waitForCover(list, otherThan: automatic)
        try await sync()
        XCTAssertEqual(playlists[id]?.shownCover, uploaded)

        let blue = try Data(contentsOf: Storage.artworkFile(try picture(.blue)))
        try await server.setCover(list, blue, token: try await server.webToken())
        let replaced = try await waitForCover(list, otherThan: uploaded)
        try await sync()
        XCTAssertEqual(playlists[id]?.shownCover, replaced)

        playlists.changeCover(id, .removed)
        try await sync()
        XCTAssertNil(playlists[id]?.shownCover)
        for _ in 0..<60 {
            guard try await server.playlist(list).coverArt == replaced else { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let left = try await server.playlist(list).coverArt
        XCTAssertNotEqual(left, replaced)

        playlists.changeCover(id, .chosen("gone"))
        try await sync()
        XCTAssertNil(playlists[id]?.coverChange, "a lost picture must not stop every sync")
    }

    func testKeepsACoverTheServerRefuses() async throws {
        try await connect("NAVIDROME_WITHOUT_COVERS")
        playlists.create("Mix", [track(a)])
        let id = playlists.all[0].id, red = try picture(.red)
        playlists.changeCover(id, .chosen(red))
        try await sync()
        XCTAssertNotNil(playlists.problem)
        XCTAssertEqual(playlists[id]?.shownCover, red, "the phone keeps it")
        XCTAssertNil(playlists[id]?.coverChange, "and doesn't ask again every time")
    }

    func testOpensPlaylistsSavedByOlderVersions() throws {
        let old = #"{"all":[{"id":"\#(UUID().uuidString)","name":"Old","songs":["a"],"isUnsent":false,"isReadOnly":false}],"deleted":[]}"#
        try Data(old.utf8).write(to: file)
        XCTAssertEqual(Playlists(file: file).all.map(\.name), ["Old"])
    }

    func testUnreadablePlaylistsAreSetAside() throws {
        let damaged = Data(#"{"all":[{"name":"Mine""#.utf8)
        try damaged.write(to: file)
        let before = Set(try FileManager.default.contentsOfDirectory(at: Storage.imports, includingPropertiesForKeys: nil))
        let opened = Playlists(file: file)
        let kept = Set(try FileManager.default.contentsOfDirectory(at: Storage.imports, includingPropertiesForKeys: nil)).subtracting(before)
        defer { kept.forEach { try? FileManager.default.removeItem(at: $0) } }
        XCTAssertNotNil(opened.problem)
        opened.create("New")
        XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [damaged])
        XCTAssertNil(Playlists(file: file).problem)
    }

    func testThePasswordIsNotSentOverPlainHTTP() async throws {
        let open = Server(url: URL(string: "http://192.0.2.1")!, user: "me", password: "p")
        do {
            _ = try await open.webToken()
            XCTFail("it was sent")
        } catch Server.Failure.rejected {}
        XCTAssertTrue(Server(url: URL(string: "https://192.0.2.1")!, user: "me", password: "p").canSendPassword)
    }

    func testPhoneOnlyPlaylistsStayAndMatchLater() async throws {
        try await connect()
        playlists.create("Local", [track("import:x")])
        try await sync()
        let none = try await onServer()
        XCTAssertTrue(none.isEmpty)
        let other = try await server.createPlaylist("Server", comment: nil, songs: [a])
        try await sync()
        XCTAssertEqual(playlists.all.count, 2)
        playlists.forgetServer()
        XCTAssertEqual(playlists.all.map(\.name), ["Local"])
        playlists.replace(["import:x": b])
        try await server.deletePlaylist(other.id)
        try await sync()
        let there = try await onServer()
        XCTAssertEqual(there.map(\.songs), [[b]])
    }
}
