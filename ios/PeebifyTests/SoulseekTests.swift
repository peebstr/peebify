import AVFoundation
import Network
import XCTest
@testable import Peebify

@MainActor
private final class FakeServer {
    private var users: [String: (link: Link, port: UInt32)] = [:]
    private var listener: NWListener?
    private(set) var counts: [String: (folders: UInt32, files: UInt32)] = [:]
    /// Pretends direct connections to these users fail, by giving out a dead port.
    var unreachable: Set<String> = []
    private(set) var callbacks = 0
    private(set) var searches: [String] = []

    func drop(_ user: String) { users.removeValue(forKey: user)?.link.close() }

    func start() async throws -> UInt16 {
        let listener = try NWListener(using: .tcp)
        self.listener = listener
        listener.newConnectionHandler = { connection in Task { @MainActor in try? await self.serve(Link(connection)) } }
        listener.start(queue: .main)
        while (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        return listener.port!.rawValue
    }

    func port(of user: String) -> UInt16 { UInt16(users[user]?.port ?? 0) }

    func message(_ text: String, to user: String) async throws {
        var packet = Packet(22)
        packet.add(UInt32(1))
        packet.add(UInt32(1_700_000_000))
        packet.add("nosy")
        packet.add(text)
        packet.add(true)
        try await users[user]?.link.send(packet.framed)
    }

    private func serve(_ link: Link) async throws {
        try await link.open()
        var user = ""
        while true {
            var message = try await link.message()
            switch try message.u32() {
            case 1:
                user = try message.string()
                var reply = Packet(1)
                let isRight = try message.string() == "right"
                reply.add(isRight)
                reply.add(isRight ? "Welcome" : "INVALIDPASS")
                if isRight { users[user] = (link, 0) }
                try await link.send(reply.framed)
            case 2: users[user]?.port = try message.u32()
            case 3:
                let other = try message.string()
                let isOnline = users[other] != nil
                var reply = Packet(3)
                reply.add(other)
                reply.add(isOnline ? UInt32(0x7F00_0001) : 0)
                reply.add(unreachable.contains(other) ? 1 : users[other]?.port ?? 0)
                try await link.send(reply.framed)
            case 18:
                let (token, other, kind) = (try message.u32(), try message.string(), try message.string())
                callbacks += 1
                var call = Packet(18)
                call.add(user)
                call.add(kind)
                call.add(UInt32(0x7F00_0001))
                call.add(users[user]?.port ?? 0)
                call.add(token)
                call.add(false)
                try await users[other]?.link.send(call.framed)
            case 26:
                _ = try message.u32()
                searches.append(try message.string())
            case 35: counts[user] = (try message.u32(), try message.u32())
            default: break
            }
        }
    }
}

@MainActor
final class SoulseekTests: XCTestCase {
    private let folder = "Test-\(UUID().uuidString)"

    override func tearDown() async throws {
        Keychain.forget("soulseek")
        try? FileManager.default.removeItem(at: Storage.soulseek)
        for key in ["soulseekServer", "soulseekSharing", "soulseekMessages"] { UserDefaults.standard.removeObject(forKey: key) }
        for name in [folder, "Soulseek/\(folder)"] { try? FileManager.default.removeItem(at: Storage.imports.appending(path: name)) }
    }

    private func until(_ what: String, _ seconds: Double = 15, _ check: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 20) where !check() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssert(check(), "Never happened: \(what)")
    }

    func testTwoClientsShareAFile() async throws {
        let server = FakeServer()
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")

        let album = Storage.imports.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let song = album.appending(path: "\(folder).caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let noise = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 20))
        noise.frameLength = noise.frameCapacity
        for index in 0..<Int(noise.frameLength) { noise.floatChannelData![0][index] = .random(in: -0.1...0.1) }
        try AVAudioFile(forWriting: song, settings: format.settings).write(from: noise)

        let library = Library()
        await library.rescan()
        let (sharer, taker) = (Soulseek(library: library), Soulseek(library: Library()))
        defer { sharer.disconnect(); taker.disconnect() }

        taker.signIn(.init(user: "taker", password: "wrong"))
        try await until("a wrong password is refused") { if case .failed = taker.status { true } else { false } }
        taker.signIn(.init(user: "taker", password: "right"))
        sharer.signIn(.init(user: "sharer", password: "right"))
        try await until("both sign in") { taker.status == .online && sharer.status == .online }

        try await until("nothing shared yet") { server.counts["sharer"]?.files == 0 }
        sharer.isSharing = true
        try await until("the server hears about shared songs") { server.counts["sharer"]?.files ?? 0 > 0 }

        let visitor = Link(host: "127.0.0.1", port: server.port(of: "sharer"))
        defer { visitor.close() }
        try await visitor.open()
        var hello = Packet()
        hello.add(UInt8(1))
        hello.add("nosy")
        hello.add("P")
        hello.add(UInt32(0))
        try await visitor.send(hello.framed)
        try await visitor.send(Packet(4).framed)
        var listing = try await visitor.message()
        XCTAssertEqual(try listing.u32(), 5)
        var shared = Unpacker(try Zlib.expand(listing.rest))
        XCTAssertEqual(try shared.u32(), server.counts["sharer"]?.folders)
        try await server.message("Please share more files", to: "taker")
        try await until("the message arrives") { taker.messages.first?.text == "Please share more files" }

        let track = try XCTUnwrap(library.tracks.first { $0.title == folder })
        let path = "Music\\\(track.albumArtist)\\\(track.album)\\\(folder).caf"
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: song.path)[.size] as? UInt64)
        let find = Find(user: "sharer", path: path, size: size)

        let opened = try await taker.browse("sharer", folder: find.folderPath)
        XCTAssertEqual(opened.start, find.folderPath)
        XCTAssertEqual(opened.files(in: opened.start).map(\.id), [find.id])
        let everything = try await taker.browse("sharer")
        XCTAssertEqual(everything.folders(in: ""), ["Music"])
        XCTAssertEqual(everything.files(in: find.folderPath).first?.size, size)

        taker.download(Find(user: "sharer", path: "Music\\private.flac", size: 1))
        try await until("an unshared file is refused") { taker.downloads.first?.state == .failed("File not shared.") }
        taker.download(Find(user: "nobody", path: "a\\b.flac", size: 1))
        try await until("an offline user is reported") { taker.downloads.first?.state == .failed("They're offline.") }

        taker.download(find)
        try await until("the file arrives") { taker.downloads.first { $0.id == find.id }?.state == .done }
        let copy = Storage.imports.appending(path: find.safePath)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: song))
        let reopened = Soulseek(library: library)
        XCTAssertEqual(reopened.downloads.first { $0.id == find.id }?.state, .done)
        try await until("the upload is counted") { sharer.sentCount == 1 && sharer.uploads.isEmpty }
        try FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    func testRefusesChangedFilesAndSecondTransfers() async throws {
        let server = FakeServer()
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let taker = Soulseek(library: Library())
        defer { taker.disconnect() }
        taker.signIn(.init(user: "taker", password: "right"))
        try await until("it signs in") { taker.status == .online && server.port(of: "taker") > 0 }

        func connect(_ kind: String) async throws -> Link {
            let link = Link(host: "127.0.0.1", port: server.port(of: "taker"))
            try await link.open()
            var hello = Packet()
            hello.add(UInt8(1))
            hello.add("sender")
            hello.add(kind)
            hello.add(UInt32(0))
            try await link.send(hello.framed)
            return link
        }
        let sender = try await connect("P")
        defer { sender.close() }
        try await sender.send(Packet(15).framed)
        _ = try await sender.message()

        let find = Find(user: "sender", path: "x\\\(folder)\\song.mp3", size: 1000)
        func offer(_ token: UInt32, size: UInt64) async throws -> Bool {
            var offer = Packet(40)
            offer.add(UInt32(1))
            offer.add(token)
            offer.add(find.path)
            offer.add(size)
            try await sender.send(offer.framed)
            while true {
                var reply = try await sender.message()
                guard try reply.u32() == 41 else { continue }
                XCTAssertEqual(try reply.u32(), token)
                return try reply.bool()
            }
        }
        for (token, size) in [(UInt32(1), UInt64.max), (2, 50_000_000)] {
            taker.download(find)
            let isAccepted = try await offer(token, size: size)
            XCTAssertFalse(isAccepted)
            XCTAssertEqual(taker.downloads.first?.state, .failed("This file has changed. Search for it again."))
            XCTAssertEqual(taker.downloads.first?.find.size, 1000)
        }

        taker.download(find)
        for token in [UInt32(3), 4] {
            let isAccepted = try await offer(token, size: 2000)
            XCTAssert(isAccepted)
        }
        func transfer(_ token: UInt32) async throws -> Link {
            let link = try await connect("F")
            var start = Packet()
            start.add(token)
            try await link.send(start.data)
            return link
        }
        let first = try await transfer(3)
        _ = try await first.read(8)
        try await first.send(Data(repeating: 1, count: 1500))
        try await until("the first transfer runs") { taker.downloads.first?.state == .running }
        let second = try await transfer(4)
        do {
            _ = try await second.read(8)
            XCTFail("A second transfer of the same file was accepted")
        } catch {}
        let third = try await offer(5, size: 2000)
        XCTAssertFalse(third)
        try await first.send(Data(repeating: 1, count: 500))
        try await until("the file arrives") { taker.downloads.first?.state == .done }
        XCTAssertEqual(try Data(contentsOf: Storage.imports.appending(path: find.safePath)), Data(repeating: 1, count: 2000))
    }

    func testStrangersCantFloodThePhone() async throws {
        let server = FakeServer()
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let app = Soulseek(library: Library())
        defer { app.disconnect() }
        app.signIn(.init(user: "taker", password: "right"))
        try await until("it signs in") { app.status == .online && server.port(of: "taker") > 0 }

        func visit(_ user: String?) async throws -> Link {
            let link = Link(host: "127.0.0.1", port: server.port(of: "taker"))
            try await link.open()
            guard let user else { return link }
            var hello = Packet()
            hello.add(UInt8(1))
            hello.add(user)
            hello.add("P")
            hello.add(UInt32(0))
            try await link.send(hello.framed)
            return link
        }
        func answers(_ link: Link) async -> Bool {
            do {
                try await link.send(Packet(15).framed)
                return try await link.message().rest.count > 0
            } catch { return false }
        }
        let silent = try await visit(nil)
        var visitors: [Link] = []
        for number in 0..<300 { visitors.append(try await visit("visitor \(number)")) }
        try await Task.sleep(for: .seconds(2))
        var served = 0
        for link in visitors where await answers(link) { served += 1 }
        XCTAssert((150...250).contains(served), "\(served) of 300 were let in")

        let loud = try XCTUnwrap(visitors.first)
        var header = Packet()
        header.add(UInt32(1_000_001))
        try await loud.send(header.data)
        let isLoudServed = await answers(loud)
        XCTAssertFalse(isLoudServed)

        let closed = expectation(description: "Someone who never says hello is sent away")
        Task {
            _ = try? await silent.read(1)
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 15)
        visitors.forEach { $0.close() }
        try await Task.sleep(for: .seconds(1))
        let next = try await visit("next")
        let isNextServed = await answers(next)
        XCTAssert(isNextServed, "Places are free again once visitors leave")
        next.close()
    }

    /// Phones are often behind a router, so the other side has to connect instead.
    func testReachesSomeoneBehindARouter() async throws {
        let server = FakeServer()
        server.unreachable = ["sharer"]
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let (sharer, taker) = (Soulseek(library: Library()), Soulseek(library: Library()))
        defer { sharer.disconnect(); taker.disconnect() }
        taker.signIn(.init(user: "taker", password: "right"))
        sharer.signIn(.init(user: "sharer", password: "right"))
        try await until("both sign in") { taker.status == .online && sharer.status == .online }
        for name in ["one", "two", "three"] { taker.download(Find(user: "sharer", path: "Music\\\(name).flac", size: 1)) }
        try await until("they connect back and answer") { taker.downloads.allSatisfy { $0.state == .failed("File not shared.") } }
        XCTAssertEqual(server.callbacks, 1)
    }

    func testASearchSurvivesConnectingAndDrops() async throws {
        let server = FakeServer()
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let client = Soulseek(library: Library())
        defer { client.disconnect() }
        client.signIn(.init(user: "taker", password: "right"))
        XCTAssertNotEqual(client.status, .online)
        let searching = Task { await client.search("anything") }
        try await until("the search is sent once connected") { server.searches == ["anything"] }
        try await until("signed in") { client.status == .online }
        server.drop("taker")
        try await until("the search is sent again") { server.searches == ["anything", "anything"] }
        XCTAssertTrue(client.isSearching)
        client.disconnect()
        XCTAssertFalse(client.isSearching)
        searching.cancel()
    }

    func testDownloadsResumeAfterReconnecting() async throws {
        let server = FakeServer()
        server.unreachable = ["sharer"]
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let (sharer, taker) = (Soulseek(library: Library()), Soulseek(library: Library()))
        defer { sharer.disconnect(); taker.disconnect() }
        taker.signIn(.init(user: "taker", password: "right"))
        sharer.signIn(.init(user: "sharer", password: "right"))
        try await until("both sign in") { taker.status == .online && sharer.status == .online }
        taker.download(Find(user: "sharer", path: "Music\\private.flac", size: 1))
        taker.reconnect()
        XCTAssertEqual(taker.downloads.first?.state, .failed("Disconnected"))
        try await until("it is asked for again") { taker.downloads.first?.state == .failed("File not shared.") }
        XCTAssertEqual(taker.status, .online)
    }

    func testInterruptedDownloadsAreKeptForLater() throws {
        let find = Find(user: "sharer", path: "Music\\a.flac", size: 1)
        try JSONEncoder().encode([Soulseek.Download(find: find, state: .running)]).write(to: Storage.soulseek)
        XCTAssertEqual(Soulseek(library: Library()).downloads.first?.state, .failed("Disconnected"))
    }

    func testASilentServerIsGivenUpOn() async throws {
        let listener = try NWListener(using: .tcp)
        var held: [Link] = []
        listener.newConnectionHandler = { connection in
            Task { @MainActor in
                let link = Link(connection)
                held.append(link)
                try? await link.open()
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel() }
        while (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        UserDefaults.standard.set("127.0.0.1:\(listener.port!.rawValue)", forKey: "soulseekServer")
        let client = Soulseek(library: Library())
        defer { client.disconnect() }
        client.signIn(.init(user: "taker", password: "right"))
        try await until("a second try", 25) { held.count == 2 }
    }

    func testAddressesAreTranslatedOnIPv6Networks() {
        let start: [UInt8] = [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0]
        let prefix = Translation.prefix(in: Data(start + [192, 0, 0, 170]), of: [192, 0, 0, 170])
        XCTAssertEqual(prefix, Data(start))
        XCTAssertEqual(IPv6Address(Translation.host("192.0.2.1", prefix))?.rawValue, Data(start + [192, 0, 2, 1]))
        XCTAssertEqual(Translation.host("192.0.2.1", nil), "192.0.2.1")
        XCTAssertEqual(Translation.host("127.0.0.1", prefix), "127.0.0.1")
        // An IPv4 address in disguise, and one that isn't the answer to the question.
        XCTAssertNil(Translation.prefix(in: Data([UInt8](repeating: 0, count: 10) + [255, 255, 1, 1, 1, 1]), of: [1, 1, 1, 1]))
        XCTAssertNil(Translation.prefix(in: Data(start + [1, 2, 3, 4]), of: [1, 1, 1, 1]))
    }

    func testCollectsSearchResults() async throws {
        let server = FakeServer()
        UserDefaults.standard.set("127.0.0.1:\(try await server.start())", forKey: "soulseekServer")
        let client = Soulseek(library: Library())
        defer { client.disconnect() }
        client.signIn(.init(user: "taker", password: "right"))
        try await until("sign in") { client.status == .online && server.port(of: "taker") > 0 }
        let searching = Task { await client.search("anything") }
        try await until("the search starts") { client.isSearching }
        for (user, bits) in [("one", 16), ("two", 24)] {
            var body = Packet()
            body.add(user)
            body.add(client.searchToken)
            body.add(UInt32(1))
            Find.add(name: "a\\b\\\(user).flac", size: 5, attributes: [(4, 48000), (5, bits)], to: &body)
            body.add(true)
            body.add(UInt32(1))
            body.add(UInt32(0))
            let link = Link(host: "127.0.0.1", port: server.port(of: "taker"))
            try await link.open()
            var hello = Packet()
            hello.add(UInt8(1))
            hello.add(user)
            hello.add("P")
            hello.add(UInt32(0))
            try await link.send(hello.framed)
            let packed = Zlib.compress(body.data)
            var reply = Packet()
            reply.add(UInt32(packed.count + 4))
            reply.add(UInt32(9))
            try await link.send(reply.data + packed)
        }
        try await until("both results show, best first") { client.finds.map(\.user) == ["two", "one"] }
        client.disconnect()
        XCTAssert(client.log.last?.contains("2 files from 2 people") == true, client.log.joined(separator: "\n"))
        XCTAssertFalse(client.log.contains { $0.contains("anything") || $0.contains("taker") })
        searching.cancel()
    }
}
