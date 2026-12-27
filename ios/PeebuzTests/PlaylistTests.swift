import XCTest
@testable import Peebuz

/// The ones that sync need the servers `test.sh` starts, and are skipped without them.
@MainActor
final class PlaylistTests: XCTestCase {
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var playlists: Playlists!
    /// The phone's own account. Used directly, it stands for another app that changes something.
    private var server: Server!
    /// Real song ids.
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

    func testChangesOnBothSidesAreBothKept() async throws {
        try await connect()
        let mix = try await server.createPlaylist("Mix", comment: nil, songs: [a])
        try await sync()
        playlists.add([track(b)], to: playlists.all[0].id)
        _ = try await server.replacePlaylist(mix.id, name: "Mix", comment: nil, songs: [a, c])
        try await sync()
        XCTAssertEqual(playlists.all.map(\.name), ["Mix", "Mix (iPhone)"])
        XCTAssertEqual(playlists.all.map(\.songs), [[a, c], [a, b]])
        let there = try await onServer()
        XCTAssertEqual(there.count, 2)

        // The change arrived, but its reply was lost.
        playlists.edit(playlists.all[0].id) { $0.songs.append(d) }
        _ = try await server.replacePlaylist(mix.id, name: "Mix", comment: nil, songs: [a, c, d])
        try await sync()
        XCTAssertEqual(playlists.all.count, 2)
        XCTAssertFalse(playlists.all.contains(where: \.isUnsent))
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
    private func waitForCover(_ list: String, otherThan old: String? = nil) async throws -> String {
        for _ in 0..<60 {
            if let cover = try await server.playlist(list).coverArt, cover.contains("_"), cover != old { return cover }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw URLError(.timedOut)
    }

    func testCoversSyncBothWays() async throws {
        try await connect()
        let list = try await server.createPlaylist("Mix", comment: nil, songs: [a]).id
        let automatic = try? await waitForCover(list)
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

        // Another app picks a cover.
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
