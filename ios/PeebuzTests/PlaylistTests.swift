import XCTest
@testable import Peebuz

/// Answers playlist requests the way Navidrome 0.66 does.
private final class FakeNavidrome: URLProtocol {
    struct List { var name: String, songs: [String], changed: Int, isReadOnly = false }
    nonisolated(unsafe) static var lists: [String: List] = [:]
    nonisolated(unsafe) static var clock = 0
    nonisolated(unsafe) static var isDown = false
    nonisolated(unsafe) static var calls: [String] = []

    static func put(_ id: String, _ name: String, _ songs: [String], isReadOnly: Bool = false) {
        clock += 1
        lists[id] = List(name: name, songs: songs, changed: clock, isReadOnly: isReadOnly)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "fake.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard !Self.isDown else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        var parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        var items = parts.queryItems ?? []
        if let stream = request.httpBodyStream {
            stream.open()
            var body = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: 4096), count > 0 { body.append(contentsOf: buffer[..<count]) }
            parts.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            items += parts.queryItems ?? []
        }
        func values(_ name: String) -> [String] { items.filter { $0.name == name }.compactMap(\.value) }
        func describe(_ id: String) -> [String: Any] {
            let list = Self.lists[id]!
            return ["id": id, "name": list.name, "changed": "\(list.changed)", "readonly": list.isReadOnly, "entry": list.songs.map { ["id": $0] }]
        }
        let call = request.url!.deletingPathExtension().lastPathComponent
        Self.calls.append(call)
        let id = (values("playlistId") + values("id")).first
        var reply: [String: Any] = ["status": "ok"]
        if let id, Self.lists[id] == nil {
            reply = ["status": "failed", "error": ["code": 70, "message": "not found"]]
        } else {
            switch call {
            case "getPlaylists": reply["playlists"] = ["playlist": Self.lists.keys.map { describe($0).filter { $0.key != "entry" } }]
            case "getPlaylist": reply["playlist"] = describe(id!)
            case "deletePlaylist": Self.lists[id!] = nil
            case "createPlaylist":
                let target = id ?? "new\(Self.clock)"
                Self.put(target, values("name").first ?? Self.lists[target]!.name, values("songId").isEmpty ? Self.lists[target]?.songs ?? [] : values("songId"))
                reply["playlist"] = describe(target)
            default:
                let removed = Set(values("songIndexToRemove").compactMap { Int($0) })
                let kept = Self.lists[id!]!.songs.enumerated().filter { !removed.contains($0.offset) }.map(\.element)
                Self.put(id!, values("name").first ?? Self.lists[id!]!.name, kept)
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["subsonic-response": reply]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class PlaylistTests: XCTestCase {
    private let server = Server(url: URL(string: "http://fake.test")!, user: "me", password: "p")
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var playlists: Playlists!

    override func setUp() async throws {
        URLProtocol.registerClass(FakeNavidrome.self)
        (FakeNavidrome.lists, FakeNavidrome.isDown) = ([:], false)
        playlists = Playlists(file: file)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(FakeNavidrome.self)
        try? FileManager.default.removeItem(at: file)
    }

    private func sync() async throws { try await playlists.sync(with: server) { true } }

    private func track(_ id: String) -> Track {
        Track(id: id, title: id, artist: "", album: "", albumArtist: "", albumID: "", format: "FLAC")
    }

    func testServerOrderKeepsPhoneOnlySongsInPlace() {
        XCTAssertEqual(Playlist.merged(server: ["b", "a", "c"], local: ["import:0", "a", "import:1", "import:2", "b"]),
                       ["import:0", "b", "a", "import:1", "import:2", "c"])
        XCTAssertEqual(Playlist.merged(server: ["b"], local: ["a", "import:1", "b"]), ["import:1", "b"])
    }

    func testChangesReachTheServer() async throws {
        playlists.create("Rock + Röll & co", ["a", "import:x", "b"].map(track))
        let id = try XCTUnwrap(playlists.all.first?.id)
        FakeNavidrome.isDown = true
        do { try await sync(); XCTFail("should fail") } catch {}
        FakeNavidrome.isDown = false
        playlists = Playlists(file: file)
        try await sync()
        let made = try XCTUnwrap(FakeNavidrome.lists.first)
        XCTAssertEqual(made.value.name, "Rock + Röll & co")
        XCTAssertEqual(made.value.songs, ["a", "b"])
        XCTAssertEqual(playlists[id]?.songs, ["a", "import:x", "b"])

        playlists.add([track("b"), track("c")], to: id)
        playlists.edit(id) { $0.name = "Quiet" }
        try await sync()
        XCTAssertEqual(FakeNavidrome.lists[made.key]?.songs, ["a", "b", "c"])
        XCTAssertEqual(FakeNavidrome.lists[made.key]?.name, "Quiet")

        FakeNavidrome.calls = []
        try await sync()
        XCTAssertEqual(FakeNavidrome.calls, ["getPlaylists"], "nothing changed")

        playlists.edit(id) { $0.songs = ["import:x"] }
        try await sync()
        XCTAssertEqual(FakeNavidrome.lists[made.key]?.songs, [])
        XCTAssertEqual(playlists[id]?.songs, ["import:x"])

        playlists.delete(id)
        try await sync()
        XCTAssertTrue(FakeNavidrome.lists.isEmpty)
        XCTAssertTrue(playlists.all.isEmpty)
    }

    func testServerChangesReachThePhone() async throws {
        FakeNavidrome.put("1", "Mine", ["a", "b"])
        FakeNavidrome.put("2", "Smart", ["c"], isReadOnly: true)
        try await sync()
        XCTAssertEqual(playlists.all.map(\.name), ["Mine", "Smart"])
        let mine = playlists.all[0].id, smart = playlists.all[1].id
        playlists.add([track("z")], to: smart)
        XCTAssertEqual(playlists[smart]?.songs, ["c"], "read only")

        FakeNavidrome.put("1", "Renamed", ["b", "a"])
        FakeNavidrome.lists["2"]?.songs = ["d"]
        try await sync()
        XCTAssertEqual(playlists[mine]?.name, "Renamed")
        XCTAssertEqual(playlists[mine]?.songs, ["b", "a"])
        XCTAssertEqual(playlists[smart]?.songs, ["d"])

        FakeNavidrome.lists["1"] = nil
        try await sync()
        XCTAssertNil(playlists[mine])
    }

    func testChangesOnBothSidesAreBothKept() async throws {
        FakeNavidrome.put("1", "Mix", ["a"])
        try await sync()
        playlists.add([track("phone")], to: playlists.all[0].id)
        FakeNavidrome.put("1", "Mix", ["a", "server"])
        try await sync()
        XCTAssertEqual(playlists.all.map(\.name), ["Mix", "Mix (iPhone)"])
        XCTAssertEqual(playlists.all.map(\.songs), [["a", "server"], ["a", "phone"]])
        XCTAssertEqual(FakeNavidrome.lists.count, 2)

        // The change arrived, but its reply was lost.
        playlists.edit(playlists.all[0].id) { $0.songs.append("x") }
        FakeNavidrome.put("1", "Mix", ["a", "server", "x"])
        try await sync()
        XCTAssertEqual(playlists.all.count, 2)
        XCTAssertFalse(playlists.all.contains(where: \.isUnsent))
    }

    func testPhoneOnlyPlaylistsStayAndMatchLater() async throws {
        playlists.create("Local", [track("import:x")])
        try await sync()
        XCTAssertTrue(FakeNavidrome.lists.isEmpty)
        FakeNavidrome.put("1", "Server", ["a"])
        try await sync()
        playlists.forgetServer()
        XCTAssertEqual(playlists.all.map(\.name), ["Local"])
        playlists.replace(["import:x": "x"])
        FakeNavidrome.lists = [:]
        try await sync()
        XCTAssertEqual(FakeNavidrome.lists.values.map(\.songs), [["x"]])
    }
}
