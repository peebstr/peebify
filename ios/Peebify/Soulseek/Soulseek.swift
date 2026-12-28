import CryptoKit
import Foundation
import Network
import Observation
import UIKit

@MainActor @Observable
final class Soulseek {
    enum Status: Equatable { case off, connecting, online, failed(String) }

    struct Account: Codable, Equatable { var user, password: String }

    struct Message: Codable, Identifiable {
        let id: UInt32
        let user, text: String
        let date: Date
    }

    struct Download: Identifiable, Codable {
        enum State: Equatable, Codable { case waiting(Int?), running, done, failed(String) }
        var find: Find
        var state = State.waiting(nil)
        var received: UInt64 = 0
        var date = Date.now
        var verdict: Inspector.Verdict?
        var meter = Meter()
        var id: String { find.id }
        var isActive: Bool { if case .waiting = state { true } else { state == .running } }

        private enum CodingKeys: CodingKey { case find, state, received, date, verdict }
    }

    struct Upload: Identifiable {
        let id = UUID()
        let user, path: String
        var isRunning = false
    }

    private(set) var status = Status.off
    private(set) var account = Keychain.load(Account.self, "soulseek")
    private(set) var finds: [Find] = []
    private(set) var groups: [FindGroup] = []
    private(set) var fresher: (finds: [Find], groups: [FindGroup])?
    @ObservationIgnored private var isHolding = false
    nonisolated static let mostShown = 2000
    private(set) var isRejected = false
    private(set) var isSearching = false
    private(set) var downloads = Soulseek.savedDownloads() {
        didSet { if oldValue.map(\.state) != downloads.map(\.state) { saveDownloads() } }
    }
    private(set) var uploads: [Upload] = []
    private(set) var sentCount = 0
    private(set) var sharedCount = 0
    private(set) var messages = UserDefaults.standard.value([Message].self, for: "soulseekMessages") ?? []
    var unread = 0
    var isSharing = UserDefaults.standard.bool(forKey: "soulseekSharing") {
        didSet {
            UserDefaults.standard.set(isSharing, forKey: "soulseekSharing")
            Task { await updateShares() }
        }
    }

    @ObservationIgnored var keeper: DownloadKeeper?
    var wanted = UserDefaults.standard.value(Wanted.self, for: "soulseekWanted") ?? Wanted() {
        didSet {
            UserDefaults.standard.save(wanted, for: "soulseekWanted")
            Task { await show(now: true) }
        }
    }
    private(set) var recent = UserDefaults.standard.stringArray(forKey: "soulseekRecent") ?? [] {
        didSet { UserDefaults.standard.set(recent, forKey: "soulseekRecent") }
    }

    struct Wanted: Codable, Equatable {
        var lossless = false, ready = false
        func matches(_ find: Find) -> Bool { (!lossless || find.isLossless) && (!ready || find.hasSlot) }
    }

    @ObservationIgnored private let library: Library
    @ObservationIgnored private var server: Link?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var network: String?
    @ObservationIgnored private var peers: [String: Link] = [:]
    @ObservationIgnored private var reaching: [String: Task<Link, Error>] = [:]
    @ObservationIgnored private var dialing: Set<UInt32> = []
    @ObservationIgnored private var onlineSince = ContinuousClock.now
    @ObservationIgnored private var transfers: [String: Link] = [:]
    @ObservationIgnored private var addresses = Waiters<String, (host: String, port: UInt16)>()
    @ObservationIgnored private var pierced = Waiters<UInt32, Link>()
    @ObservationIgnored private var answers = Waiters<String, Void>()
    @ObservationIgnored private var catalogs = Waiters<String, Catalog>()
    @ObservationIgnored private var expected: [String: String] = [:]
    @ObservationIgnored private var shares = Shares()
    @ObservationIgnored private var token = UInt32.random(in: 1...1_000_000)
    @ObservationIgnored private(set) var searchToken: UInt32 = 0
    @ObservationIgnored private var question: Packet?
    @ObservationIgnored private var found: [Find] = []
    @ObservationIgnored private var heard = ContinuousClock.now
    private static let enough = 20_000
    @ObservationIgnored private var visitors = 0
    /// People with search results who couldn't connect here. Popular searches bring thousands.
    @ObservationIgnored private var callers: [Caller] = []

    @ObservationIgnored private var prefix: Data?
    /// What the connection did, to find out why something failed. No names, addresses or searches, so it can be shared.
    private(set) var log: [String] = []
    @ObservationIgnored private var tally = Tally()

    private struct Tally {
        var asked = 0, reached = 0, came = 0, answered = 0, largest = 0
        var failures: [String: Int] = [:]
    }

    private struct Caller { let user, kind, host: String, port: UInt16, token: UInt32 }

    init(library: Library) {
        self.library = library
        monitor.pathUpdateHandler = { [weak self] path in
            // A VPN's interface stays the same when Wi-Fi changes to mobile data.
            let name = path.status == .satisfied ? path.availableInterfaces.first { $0.type != .other }?.name ?? "other" : ""
            let kinds = path.availableInterfaces.map { "\($0.name) (\($0.type))" }.joined(separator: ", ")
            let text = "Network: \(kinds.isEmpty ? "none" : kinds). Addresses: \(Translation.interfaces())"
            Task { @MainActor in
                self?.note(text)
                self?.networkChanged(to: name)
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    private func note(_ text: String) {
        log.append("\(Date.now.formatted(.dateTime.hour().minute().second())) \(text)")
        if log.count > 300 { log.removeFirst(100) }
    }

    func signIn(_ new: Account) {
        signOut()
        isRejected = false
        account = new
        connect()
    }

    func signOut() {
        disconnect()
        Keychain.forget("soulseek")
        account = nil
        messages = []
        UserDefaults.standard.save(messages, for: "soulseekMessages")
    }

    func connect() {
        guard let account, status != .online, status != .connecting else { return }
        running?.cancel()
        dropConnections()
        running = Task {
            var pause = 2.0
            var usesSpare = false
            while !Task.isCancelled {
                status = .connecting
                do {
                    try await session(account, usesSpare: usesSpare)
                } catch let error as Refused {
                    status = .failed(error.text)
                    note("Refused: \(error.text)")
                    break
                } catch {
                    guard !Task.isCancelled else { return }
                    if status == .online { pause = 2 } else { usesSpare.toggle() }
                    status = .failed(error.localizedDescription)
                    note("Lost the server: \(Link.reason(error))")
                }
                guard !Task.isCancelled else { return }
                dropConnections()
                try? await Task.sleep(for: .seconds(pause))
                pause = min(pause * 2, 60)
            }
            guard !Task.isCancelled else { return }
            dropConnections()
            running = nil
        }
    }

    private func networkChanged(to name: String) {
        let old = network
        network = name
        if let old, old != name, !name.isEmpty { reconnect() }
    }

    /// Connections don't survive a move between Wi-Fi and mobile data.
    func reconnect() {
        guard running != nil else { return }
        status = .off
        connect()
    }

    func disconnect() {
        running?.cancel()
        running = nil
        dropConnections()
        stopSearching()
        status = .off
    }

    private struct Refused: Error { let text: String }

    private func dropConnections() {
        server?.close()
        server = nil
        listener?.cancel()
        listener = nil
        peers.values.forEach { $0.close() }
        peers = [:]
        reaching = [:]
        transfers.values.forEach { $0.close() }
        transfers = [:]
        expected = [:]
        uploads = []
        callers = []
        let closed = Link.Closed()
        addresses.failAll(closed)
        pierced.failAll(closed)
        answers.failAll(closed)
        catalogs.failAll(closed)
        for index in downloads.indices where downloads[index].isActive { downloads[index].state = Self.disconnected }
        activityChanged()
    }

    private static let disconnected = Download.State.failed("Disconnected")

    private func session(_ account: Account, usesSpare: Bool) async throws {
        // The server answers on both ports, and some networks block one.
        let usual = "server.slsknet.org:\(usesSpare ? 2416 : 2242)"
        let address = (UserDefaults.standard.string(forKey: "soulseekServer") ?? usual).split(separator: ":")
        let link = Link(host: String(address[0]), port: UInt16(address.last ?? "") ?? 2242)
        server = link
        prefix = nil
        note("Connecting to port \(address.last ?? "")")
        let translating = Task {
            let found = await Translation.prefix()
            guard !Task.isCancelled, server === link else { return }
            prefix = found
            note(found == nil ? "IPv4 addresses are used as they are" : "IPv4 addresses are translated to IPv6")
        }
        defer { translating.cancel() }
        try await link.open()
        note("Reached the server over \(link.usesIPv6 ? "IPv6" : "IPv4")")
        let limit = Task {
            try await Task.sleep(for: .seconds(15))
            link.close()
        }
        defer { limit.cancel() }

        var login = Packet(1)
        login.add(account.user)
        login.add(account.password)
        // 177 is the number set aside for clients in development.
        login.add(UInt32(177))
        login.add(Insecure.MD5.hash(data: Data((account.user + account.password).utf8)).map { String(format: "%02x", $0) }.joined())
        login.add(UInt32(1))
        try await link.send(login.framed)

        while !Task.isCancelled {
            var message = try await link.message()
            let code = try message.u32()
            if code == 1 {
                isRejected = !(try message.bool())
                guard !isRejected else { throw Refused(text: Self.explain(try message.string())) }
                try Keychain.save(account, "soulseek")
                let own = try? await listen()
                let port = own ?? 2234
                note(own == nil ? "Signed in, but can't take connections" : "Signed in, taking connections on port \(port)")
                var wait = Packet(2)
                wait.add(UInt32(port))
                try await link.send(wait.framed)
                var online = Packet(28)
                online.add(UInt32(2))
                try await link.send(online.framed)
                limit.cancel()
                status = .online
                onlineSince = .now
                if let question { tell(question) }
                downloads.filter { $0.state == Self.disconnected }.forEach { download($0.find) }
                await updateShares()
            } else {
                do { try handle(code, &message) } catch is Unpacker.Malformed {}
            }
        }
    }

    private static func explain(_ reason: String) -> String {
        switch reason {
        case "INVALIDPASS": "That name is taken, or the password is wrong."
        case "INVALIDUSERNAME": "That name can't be used."
        case "EMPTYPASSWORD": "Enter a password."
        case "INVALIDVERSION": "The server no longer accepts this version of Peebify."
        default: "The server refused: \(reason)"
        }
    }

    private func handle(_ code: UInt32, _ message: inout Unpacker) throws {
        switch code {
        case 3:
            let user = try message.string()
            let (address, port) = (try message.u32(), try message.u32())
            if address == 0 || port == 0 { addresses.finish(user, .failure(Offline())) }
            else { addresses.finish(user, .success((Self.host(address), UInt16(truncatingIfNeeded: port)))) }
        case 18:
            let (user, kind) = (try message.string(), try message.string())
            let (address, port, token) = (try message.u32(), try message.u32(), try message.u32())
            guard kind != "D" else { return }
            if isSearching { tally.asked += 1 }
            let caller = Caller(user: user, kind: kind, host: Self.host(address), port: UInt16(truncatingIfNeeded: port), token: token)
            if isBusy(with: user) || kind == "F" {
                Task { await callBack(caller) }
            } else if callers.count < 10_000 {
                callers.append(caller)
                heard = .now
                callNext()
            }
        case 22:
            let (id, time) = (try message.u32(), try message.u32())
            let new = Message(id: id, user: try message.string(), text: try message.string(), date: Date(timeIntervalSince1970: Double(time)))
            if !messages.contains(where: { $0.id == id && $0.user == new.user }) {
                messages = Array(([new] + messages).prefix(200))
                UserDefaults.standard.save(messages, for: "soulseekMessages")
                unread += 1
            }
            var received = Packet(23)
            received.add(id)
            tell(received)
        case 41:
            throw Refused(text: "Signed in with this name somewhere else.")
        case 1001:
            let token = try message.u32()
            if !dialing.contains(token) { pierced.finish(token, .failure(Unreachable())) }
        default: break
        }
    }

    private struct Offline: LocalizedError { var errorDescription: String? { "They're offline." } }
    private struct Unreachable: LocalizedError { var errorDescription: String? { "Couldn't connect to them" } }
    private struct Silent: LocalizedError { var errorDescription: String? { "The server didn't answer" } }

    private static func host(_ address: UInt32) -> String { [24, 16, 8, 0].map { "\(address >> $0 & 255)" }.joined(separator: ".") }

    private func tell(_ packet: Packet) {
        guard let server else { return }
        Task { try? await server.send(packet.framed) }
    }

    private func nextToken() -> UInt32 {
        token &+= 1
        return token
    }

    private static let visitorLimit = 150

    private func listen() async throws -> UInt16 {
        do { return try await listen(on: 2234) } catch { return try await listen(on: .any) }
    }

    private func listen(on port: NWEndpoint.Port) async throws -> UInt16 {
        let listener = try NWListener(using: Link.parameters, on: port)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in await self?.greet(Link(connection)) }
        }
        return try await withCheckedThrowingContinuation { waiting in
            nonisolated(unsafe) var isDone = false
            listener.stateUpdateHandler = { [weak listener] state in
                guard !isDone else { return }
                switch state {
                case .ready:
                    isDone = true
                    waiting.resume(returning: listener?.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    isDone = true
                    listener?.cancel()
                    waiting.resume(throwing: error)
                case .cancelled:
                    isDone = true
                    waiting.resume(throwing: Link.Closed())
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    private func greet(_ link: Link) async {
        guard visitors < Self.visitorLimit + 100 else { return link.close() }
        let isFull = visitors >= Self.visitorLimit + 50
        visitors += 1
        defer { visitors -= 1 }
        do {
            try await link.open()
            var hello = try await hurry(link) { try await link.message { 10_000 } }
            switch try hello.u8() {
            case 0: if !pierced.finish(try hello.u32(), .success(link)) { link.close() }
            case 1:
                let (user, kind) = (try hello.string(), try hello.string())
                guard !isFull || isBusy(with: user) else { return link.close() }
                if isSearching { tally.came += 1 }
                if kind == "P" { adopt(link, user) } else if kind == "F" { await receive(link, from: user) } else { link.close() }
            default: link.close()
            }
        } catch { link.close() }
    }

    private func hurry<Value>(_ link: Link, _ work: () async throws -> Value) async throws -> Value {
        let timer = Task {
            try await Task.sleep(for: .seconds(10))
            link.close()
        }
        defer { timer.cancel() }
        return try await work()
    }

    /// Waiting in someone's queue can take hours without a word, so only strangers are sent away.
    private func closeWhenSilent(_ link: Link, _ user: String, hasSpoken: () -> Bool) async throws {
        while true {
            try await Task.sleep(for: .seconds(5))
            if link.silence > .seconds(hasSpoken() ? 60 : 10), !isBusy(with: user) { return link.close() }
        }
    }

    private func callNext() {
        while visitors < Self.visitorLimit, !callers.isEmpty {
            let caller = callers.removeLast()
            visitors += 1
            Task {
                visitors -= 1
                await callBack(caller)
            }
        }
    }

    private func isBusy(with user: String) -> Bool {
        downloads.contains { $0.find.user == user && $0.isActive } || uploads.contains { $0.user == user }
            || catalogs.isWaiting { $0.hasPrefix(user + "\u{1F}") }
    }

    private func callBack(_ caller: Caller) async {
        visitors += 1
        defer {
            visitors -= 1
            callNext()
        }
        let (user, kind, token) = (caller.user, caller.kind, caller.token)
        let link = Link(host: Translation.host(caller.host, prefix), port: caller.port)
        do {
            try await link.open(within: isBusy(with: user) ? 10 : 5)
            var hello = Packet()
            hello.add(UInt8(0))
            hello.add(token)
            try await link.send(hello.framed)
            tally.reached += 1
            if kind == "P" { adopt(link, user) } else { await receive(link, from: user) }
        } catch {
            link.close()
            tally.failures[Link.reason(error), default: 0] += 1
            var failed = Packet(1001)
            failed.add(token)
            failed.add(user)
            tell(failed)
        }
    }

    /// Other clients close a second connection from the same person, so everything shares one.
    private func reach(_ user: String, _ kind: String) async throws -> Link {
        guard kind == "P" else { return try await open(user, kind) }
        if let link = peers[user] { return link }
        if let task = reaching[user] { return try await task.value }
        let task = Task {
            let link = try await open(user, kind)
            adopt(link, user)
            return link
        }
        reaching[user] = task
        defer { if reaching[user] == task { reaching[user] = nil } }
        return try await task.value
    }

    private func open(_ user: String, _ kind: String) async throws -> Link {
        var ask = Packet(3)
        ask.add(user)
        let address: (host: String, port: UInt16)
        do {
            address = try await addresses.wait(for: user, seconds: 10) { tell(ask) }
        } catch is Waiters<String, (host: String, port: UInt16)>.TimedOut {
            // The server always answers this, so the connection is dead.
            if ContinuousClock.now - onlineSince > .seconds(30) { reconnect() }
            throw Silent()
        }
        let token = nextToken()
        var call = Packet(18)
        call.add(token)
        call.add(user)
        call.add(kind)
        // If their network blocks us, ask them to connect here instead.
        // Nicotine+ ignores this for up to 20 seconds after sending search results.
        let asking = Task { [call] in
            try await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                tell(call)
                try await Task.sleep(for: .seconds(5))
            }
        }
        defer { asking.cancel() }
        do {
            return try await pierced.wait(for: token, seconds: 25) {
                dialing.insert(token)
                Task {
                    let direct = Link(host: Translation.host(address.host, prefix), port: address.port)
                    var hello = Packet()
                    hello.add(UInt8(1))
                    hello.add(account?.user ?? "")
                    hello.add(kind)
                    hello.add(UInt32(0))
                    do {
                        try await direct.open()
                        guard pierced.isWaiting({ $0 == token }) else { throw Link.Closed() }
                        try await direct.send(hello.framed)
                        if !pierced.finish(token, .success(direct)) { direct.close() }
                        note("Reached someone directly")
                    } catch {
                        direct.close()
                        note("Couldn't reach someone directly: \(Link.reason(error))")
                    }
                    dialing.remove(token)
                }
            }
        } catch is Waiters<UInt32, Link>.TimedOut {
            note("They couldn't connect here either")
            throw Unreachable()
        }
    }

    private func adopt(_ link: Link, _ user: String) {
        peers[user] = link
        visitors += 1
        var hasSpoken = false
        let watch = Task { try await closeWhenSilent(link, user) { hasSpoken } }
        Task {
            defer {
                watch.cancel()
                visitors -= 1
                callNext()
            }
            do {
                while true {
                    var message = try await link.message { catalogs.isWaiting { $0.hasPrefix(user + "\u{1F}") } ? 32_000_000 : 1_000_000 }
                    hasSpoken = true
                    let code = try message.u32()
                    try await answer(code, &message, link, user)
                }
            } catch {
                link.close()
                if error is Link.TooLarge { note("Someone sent too much at once") }
                guard peers[user] === link else { return }
                peers[user] = nil
                catalogs.failAll(error) { $0.hasPrefix(user + "\u{1F}") }
            }
        }
    }

    private func answer(_ code: UInt32, _ message: inout Unpacker, _ link: Link, _ user: String) async throws {
        switch code {
        case 4:
            try await link.send(await Self.pack(5, shares.listing))
        case 5:
            let key = user + "\u{1F}"
            guard catalogs.isWaiting({ $0 == key }) else { return }
            catalogs.finish(key, .success(try await Self.catalog(message.rest, user: user)))
        case 37:
            guard catalogs.isWaiting({ $0.hasPrefix(user + "\u{1F}") }) else { return }
            let (folder, catalog) = try await Self.folder(message.rest, user: user)
            catalogs.finish(user + "\u{1F}" + folder, .success(catalog))
        case 9:
            let (mine, size) = (searchToken, message.rest.count)
            if isSearching, found.count < Self.enough, let finds = try await Self.finds(message.rest, for: mine), mine == searchToken, isSearching {
                found += finds
                tally.answered += 1
                tally.largest = max(tally.largest, size)
                heard = .now
            }
            // Hundreds of these stay open otherwise.
            if !isBusy(with: user) { throw Link.Closed() }
        case 15:
            var info = Packet(16)
            info.add("Peebify, a music player for iPhone. Online while the app is open.")
            info.add(false)
            info.add(UInt32(Self.slots))
            info.add(UInt32(uploads.count))
            info.add(uploads.count < Self.slots)
            try await link.send(info.framed)
        case 36:
            let (token, folder) = (try message.u32(), try message.string())
            try await link.send(await Self.pack(37, shares.listing(of: folder, token: token)))
        case 40:
            let (direction, token, path) = (try message.u32(), try message.u32(), try message.string())
            var reply = Packet(41)
            reply.add(token)
            if direction == 0 {
                reply.add(false)
                reply.add(shares.file(path) == nil ? "File not shared." : "Queued")
                try await link.send(reply.framed)
                try await queueUpload(path, user, link)
            } else if let index = downloads.firstIndex(where: { $0.find.user == user && $0.find.path == path && $0.isActive }) {
                let size = try message.u64()
                let problem: String? = if transfers[downloads[index].id] != nil { "Already sending" }
                    else if size > min(downloads[index].find.size + Self.growth, Find.largest) { "File changed" } else { nil }
                if problem == nil {
                    if size > 0 { downloads[index].find.size = size }
                    expected["\(user)\u{1F}\(token)"] = downloads[index].id
                } else if transfers[downloads[index].id] == nil {
                    downloads[index].state = .failed("This file has changed. Search for it again.")
                    activityChanged()
                }
                reply.add(problem == nil)
                if let problem { reply.add(problem) }
                try await link.send(reply.framed)
            } else {
                reply.add(false)
                reply.add("Cancelled")
                try await link.send(reply.framed)
            }
        case 41:
            let token = try message.u32()
            let isAllowed = try message.bool()
            let reason = isAllowed ? "" : (try? message.string()) ?? ""
            answers.finish("\(user)\u{1F}\(token)", isAllowed ? .success(()) : .failure(Refused(text: reason)))
        case 43: try await queueUpload(try message.string(), user, link)
        case 44:
            let (path, place) = (try message.string(), Int(try message.u32()))
            update(user, path) { if case .waiting = $0.state { $0.state = .waiting(place) } }
        case 46:
            let path = try message.string()
            update(user, path) { if $0.isActive { $0.state = .failed("Their upload failed") } }
        case 50:
            let (path, reason) = (try message.string(), try message.string())
            update(user, path) { if $0.isActive { $0.state = .failed(reason) } }
        case 51:
            let path = try message.string()
            guard let place = uploads.firstIndex(where: { $0.user == user && $0.path == path }) else { return }
            var reply = Packet(44)
            reply.add(path)
            reply.add(UInt32(place + 1))
            try await link.send(reply.framed)
        default: break
        }
    }

    @concurrent private static func pack(_ code: UInt32, _ body: Packet) async -> Data {
        var frame = Packet()
        let packed = Zlib.compress(body.data)
        frame.add(UInt32(packed.count + 4))
        frame.add(code)
        return frame.data + packed
    }

    @concurrent private static func finds(_ data: Data, for token: UInt32) async throws -> [Find]? {
        var start = Unpacker(try Zlib.expand(data, onlyStart: true))
        _ = try start.string()
        guard try start.u32() == token else { return nil }
        return try Find.reply(Zlib.expand(data, limit: 8_000_000)).finds
    }

    func browse(_ user: String, folder: String = "") async throws -> Catalog {
        guard status == .online else { throw Link.Closed() }
        let link = try await reach(user, "P")
        var ask = Packet(folder.isEmpty ? 4 : 36)
        if !folder.isEmpty {
            ask.add(nextToken())
            ask.add(folder)
        }
        let data = ask.framed
        return try await catalogs.wait(for: user + "\u{1F}" + folder, seconds: folder.isEmpty ? 120 : 30) {
            Task { try? await link.send(data) }
        }
    }

    @concurrent private static func catalog(_ data: Data, user: String) async throws -> Catalog {
        var data = Unpacker(try Zlib.expand(data, limit: 128_000_000))
        return try Catalog(user: user, &data)
    }

    @concurrent private static func folder(_ data: Data, user: String) async throws -> (String, Catalog) {
        var data = Unpacker(try Zlib.expand(data))
        _ = try data.u32()
        return (try data.string(), try Catalog(user: user, &data))
    }

    func search(_ text: String) async {
        let words = text.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty, account != nil else { return }
        recent = Array(([words] + recent.filter { $0.localizedCaseInsensitiveCompare(words) != .orderedSame }).prefix(10))
        if isSearching { stopSearching() }
        tally = Tally()
        note("Search started")
        let mine = nextToken()
        searchToken = mine
        (finds, groups, found, callers, isSearching) = ([], [], [], [], true)
        (fresher, isHolding) = (nil, false)
        var packet = Packet(26)
        packet.add(mine)
        packet.add(words)
        question = packet
        if status == .online { tell(packet) } else { connect() }
        var (ranked, online, offline) = (0, 0, 0)
        heard = .now
        // Answers to an earlier search can hold these up, so listen until it goes quiet.
        while online < 60, offline < 60, ContinuousClock.now - heard < .seconds(15), found.count < Self.enough {
            try? await Task.sleep(for: .seconds(1))
            guard searchToken == mine, isSearching else { return }
            if status == .online {
                online += 1
            } else {
                offline += 1
                heard = .now
            }
            if found.count != ranked {
                ranked = found.count
                await show()
            }
        }
        if searchToken == mine { stopSearching() }
    }

    private func stopSearching() {
        if isSearching {
            let failures = tally.failures.sorted { $0.value > $1.value }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            note("Search ended: \(found.count) files from \(tally.answered) people. \(tally.asked) asked to be called, \(tally.reached) reached, \(tally.came) came here. Largest answer: \(tally.largest / 1000) KB. Failed: \(failures.isEmpty ? "none" : failures)")
        }
        question = nil
        isSearching = false
        callers = []
    }

    func forgetSearches() { recent = [] }

    func hold() { if !groups.isEmpty { isHolding = true } }

    func showFresher() {
        if let fresher { (finds, groups) = fresher }
        fresher = nil
    }

    private func show(now: Bool = false) async {
        let (token, wanted) = (searchToken, wanted)
        let ranked = await Self.rank(found, wanted)
        guard token == searchToken, wanted == self.wanted else { return }
        if isHolding, !now { fresher = ranked } else { (finds, groups, fresher) = (ranked.0, ranked.1, nil) }
    }

    @concurrent private static func rank(_ finds: [Find], _ wanted: Wanted) async -> ([Find], [FindGroup]) {
        let ranked = Array(Find.ranked(wanted == Wanted() ? finds : finds.filter(wanted.matches)).prefix(mostShown))
        return (ranked, FindGroup.grouped(ranked))
    }

    func download(_ find: Find) {
        if let index = downloads.firstIndex(where: { $0.id == find.id }) {
            guard !downloads[index].isActive, downloads[index].state != .done else { return }
            downloads[index].state = .waiting(nil)
        } else {
            downloads.insert(Download(find: find), at: 0)
            if downloads.count > 500, let old = downloads.lastIndex(where: { !$0.isActive }) { downloads.remove(at: old) }
        }
        activityChanged()
        Task {
            do {
                let link = try await reach(find.user, "P")
                for code: UInt32 in [43, 51] {
                    var ask = Packet(code)
                    ask.add(find.path)
                    try await link.send(ask.framed)
                }
            } catch { update(find.user, find.path) { if $0.isActive { $0.state = .failed(error.localizedDescription) } } }
        }
    }

    private static func savedDownloads() -> [Download] {
        guard let data = try? Data(contentsOf: Storage.soulseek), var saved = try? JSONDecoder().decode([Download].self, from: data) else { return [] }
        for index in saved.indices where saved[index].isActive || saved[index].state == .failed("Interrupted") { saved[index].state = disconnected }
        return checked(saved.filter(\.find.isPlayable))
    }

    private static let gone = Download.State.failed("No longer on this iPhone")

    var failures: [Download] {
        downloads.filter { if case .failed = $0.state { $0.state != Self.gone } else { false } }
    }

    func retryFailures() { failures.reversed().forEach { download($0.find) } }

    func deleteFromPhone(_ tracks: [Track]) async {
        for track in tracks {
            for copy in library.duplicates where copy.of == track.id { library.deleteFromPhone(copy.copy) }
            library.deleteFromPhone(track)
        }
        await library.rescan()
        checkFiles()
        await updateShares()
    }

    private static func checked(_ downloads: [Download]) -> [Download] {
        downloads.map { download in
            let file = Storage.imports.appending(path: download.find.safePath)
            guard download.state == .done, !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return download }
            var missing = download
            missing.state = gone
            missing.verdict = nil
            return missing
        }
    }

    func checkFiles() { downloads = Self.checked(downloads) }

    private func saveDownloads() {
        try? JSONEncoder().encode(downloads).write(to: Storage.soulseek, options: .atomic)
    }

    func clearFinished() { downloads.removeAll { $0.state == .done } }

    func cancel(_ download: Download) {
        downloads.removeAll { $0.id == download.id }
        transfers.removeValue(forKey: download.id)?.close()
        try? FileManager.default.removeItem(at: Self.partial(download.find))
        activityChanged()
    }

    private func update(_ user: String, _ path: String, _ change: (inout Download) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.find.user == user && $0.find.path == path }) else { return }
        change(&downloads[index])
        activityChanged()
    }

    private func activityChanged() {
        keeper?.update(downloads)
        // Without the background task, iOS stops transfers when the screen locks.
        let staysAwake = downloads.contains(where: \.isActive) && keeper?.isRunning != true
        if UIApplication.shared.isIdleTimerDisabled != staysAwake { UIApplication.shared.isIdleTimerDisabled = staysAwake }
    }

    private static func partial(_ find: Find) -> URL {
        let name = SHA256.hash(data: Data(find.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return Storage.incoming.appending(path: name)
    }

    private func receive(_ link: Link, from user: String) async {
        defer { link.close() }
        guard var header = try? await Unpacker(hurry(link) { try await link.read(4) }), let token = try? header.u32(),
              let id = expected.removeValue(forKey: "\(user)\u{1F}\(token)"), transfers[id] == nil,
              let find = downloads.first(where: { $0.id == id && $0.isActive })?.find else { return }
        transfers[id] = link
        defer { if transfers[id] === link { transfers[id] = nil } }
        update(user, find.path) { ($0.state, $0.meter) = (.running, Meter()) }
        do {
            try await Self.save(link, to: Self.partial(find), size: find.size) { [weak self] received in
                guard let self, downloads.contains(where: { $0.id == id }) else { return false }
                update(user, find.path) {
                    $0.received = received
                    $0.meter.add(received)
                }
                return true
            }
            let target = Storage.imports.appending(path: find.safePath)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: Self.partial(find))
            } else {
                try FileManager.default.moveItem(at: Self.partial(find), to: target)
            }
            update(user, find.path) { $0.state = .done }
            if find.isLossless {
                Task {
                    guard let verdict = try? await Inspector.check(target) else { return }
                    update(user, find.path) { $0.verdict = verdict }
                    saveDownloads()
                }
            }
            await library.rescan()
            await updateShares()
        } catch where transfers[id] !== link {
            // Cancelled, and perhaps started again since.
        } catch is NWError {
            // A lost network often ends the file before the server connection.
            update(user, find.path) { if $0.isActive { $0.state = Self.disconnected } }
        } catch {
            update(user, find.path) { if $0.isActive { $0.state = .failed(error.localizedDescription) } }
        }
    }

    @concurrent private static func save(_ link: Link, to file: URL, size: UInt64, progress: @MainActor (UInt64) -> Bool) async throws {
        if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var received = try handle.seekToEnd()
        if received > size {
            try handle.truncate(atOffset: 0)
            received = 0
        }
        var offset = Packet()
        offset.add(received)
        try await link.send(offset.data)
        var shown = ContinuousClock.now
        while received < size {
            let data = try await link.some(Int(min(size - received, 262_144)))
            try handle.write(contentsOf: data)
            received += UInt64(data.count)
            if ContinuousClock.now - shown > .milliseconds(250) || received == size {
                shown = .now
                guard await progress(received) else { throw CancellationError() }
            }
        }
    }

    private static let slots = 2
    /// New tags or a cover make a file a little larger than the search result said. More could fill the phone.
    private static let growth: UInt64 = 20_000_000

    func updateShares() async {
        let songs = isSharing ? library.tracks.compactMap { track in library.localFile(track).map { (library.asPlayed(track), $0) } } : []
        shares = await Self.collect(songs)
        sharedCount = shares.count
        guard status == .online else { return }
        var counts = Packet(35)
        counts.add(UInt32(shares.folders.count))
        counts.add(UInt32(shares.count))
        tell(counts)
    }

    @concurrent private static func collect(_ songs: [(Track, URL)]) async -> Shares { Shares(songs) }

    private func queueUpload(_ path: String, _ user: String, _ link: Link) async throws {
        guard shares.file(path) != nil, uploads.filter({ $0.user == user }).count < 50 else {
            var denied = Packet(50)
            denied.add(path)
            denied.add(shares.file(path) == nil ? "File not shared." : "Too many files")
            return try await link.send(denied.framed)
        }
        guard !uploads.contains(where: { $0.user == user && $0.path == path }) else { return }
        uploads.append(Upload(user: user, path: path))
        startUploads()
    }

    private func startUploads() {
        while uploads.count(where: \.isRunning) < Self.slots, let index = uploads.firstIndex(where: { !$0.isRunning }) {
            uploads[index].isRunning = true
            let upload = uploads[index]
            Task {
                await send(upload)
                uploads.removeAll { $0.id == upload.id }
                startUploads()
            }
        }
    }

    private func send(_ upload: Upload) async {
        guard let file = shares.file(upload.path) else { return }
        do {
            let link = try await reach(upload.user, "P")
            let token = nextToken()
            var offer = Packet(40)
            offer.add(UInt32(1))
            offer.add(token)
            offer.add(upload.path)
            offer.add(file.size)
            let data = offer.framed
            try await answers.wait(for: "\(upload.user)\u{1F}\(token)", seconds: 30) {
                Task { try? await link.send(data) }
            }
            let transfer = try await reach(upload.user, "F")
            defer { transfer.close() }
            try await Self.send(file, token, over: transfer)
            sentCount += 1
        } catch {
            guard let link = peers[upload.user] else { return }
            var failed = Packet(46)
            failed.add(upload.path)
            try? await link.send(failed.framed)
        }
    }

    @concurrent private static func send(_ file: Shares.File, _ token: UInt32, over link: Link) async throws {
        var start = Packet()
        start.add(token)
        try await link.send(start.data)
        var reply = Unpacker(try await link.read(8))
        let offset = try reply.u64()
        guard offset <= file.size else { throw Unpacker.Malformed() }
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        while let data = try handle.read(upToCount: 131_072), !data.isEmpty { try await link.send(data) }
        // The other side closes the connection once it has everything.
        _ = try? await link.some(1)
    }
}
