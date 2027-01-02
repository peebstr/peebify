import CryptoKit
import Foundation
import Security
import Synchronization

struct Server: Codable, Equatable {
    var url: URL
    var user: String
    var password: String

    enum Failure: LocalizedError {
        case rejected(String), signedOut(String), missing, unexpected
        var errorDescription: String? {
            switch self {
            case .rejected(let message), .signedOut(let message): message
            case .missing: "The server no longer has this."
            case .unexpected: "The server sent a reply Peebify doesn't understand."
            }
        }
    }

    func isOtherAccount(than old: Server) -> Bool { url != old.url || user != old.user }

    /// Navidrome's own API needs the password itself, which plain HTTP would show to others on the network.
    var canSendPassword: Bool { url.scheme?.lowercased() == "https" || url.host() == "127.0.0.1" }

    func endpoint(_ name: String, _ query: [String: String] = [:]) -> URL {
        let salt = UUID().uuidString
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8)).hex
        let account = ["u": user, "t": token, "s": salt, "v": "1.16.1", "c": "Peebify", "f": "json"]
        return url.appending(path: "rest/\(name).view").appending(
            queryItems: account.merging(query) { $1 }.map { URLQueryItem(name: $0, value: $1) }
        )
    }

    func stream(_ track: Track) -> URL { endpoint("stream", ["id": track.id, "format": "raw"]) }

    func ping() async throws { _ = try await call("ping", timeout: 6, alone: true) }

    /// Some mobile networks only let tiny replies like a ping's through, so this one has a normal size.
    func check() async throws {
        _ = try await call("search3", ["query": "", "songCount": "5", "albumCount": "0", "artistCount": "0"], timeout: 6, alone: true)
    }

    /// Covers have their own. There can be many, and iOS only opens a few connections to a server at a time.
    private static let connections = Mutex((calls: URLSession(configuration: .ephemeral), covers: URLSession(configuration: .ephemeral)))
    private static var session: URLSession { connections.withLock { $0.calls } }

    /// After a bad route, stuck requests would hold up the new ones until they time out.
    static func dropConnections() {
        connections.withLock { old in
            old.calls.invalidateAndCancel()
            old.covers.invalidateAndCancel()
            old = (URLSession(configuration: .ephemeral), URLSession(configuration: .ephemeral))
        }
    }

    func libraryVersion() async throws -> String? {
        guard let scan = try await call("getScanStatus", timeout: 6).scanStatus, scan.scanning != true, let last = scan.lastScan else { return nil }
        // Raise the number when tracks save something new, so the library loads again.
        return "6 \(url) \(user) \(last) \(scan.count ?? 0)"
    }

    func libraries() async throws -> [Reply.Library] { try await call("getMusicFolders", timeout: 10).musicFolders?.musicFolder ?? [] }

    func osuName(_ id: String) async throws -> Osu.Name? {
        let replies = try await call("getLyricsBySongId", ["id": id], timeout: 10).lyricsList?.structuredLyrics ?? []
        guard let found = replies.first, found.isBlank, let artist = found.displayArtist, let title = found.displayTitle, !title.isBlank, artist != Osu.various else { return nil }
        func more(_ field: String) -> String? {
            let text = replies.dropFirst().first { $0.isBlank && $0.displayArtist == field }?.displayTitle
            return text == "-" ? "" : text
        }
        return Osu.Name(artist: artist, title: title, source: more("source"), tags: more("tags"))
    }

    func allSongs(in library: Int? = nil) async throws -> [Reply.Song] {
        let page = 500
        var all: [Reply.Song] = []
        while true {
            var query = ["query": "", "songCount": "\(page)", "songOffset": "\(all.count)", "albumCount": "0", "artistCount": "0"]
            query["musicFolderId"] = library.map(String.init)
            let reply = try await call("search3", query)
            let songs = reply.searchResult3?.song ?? []
            all += songs
            if songs.count < page { return all }
        }
    }

    func played(since: Date) async throws -> (songs: [Reply.Song], newest: Date?) {
        let page = 50
        var songs: [Reply.Song] = []
        var newest: Date?
        var offset = 0
        while true {
            let albums = try await call("getAlbumList2", ["type": "recent", "size": "\(page)", "offset": "\(offset)"]).albumList2?.album ?? []
            for album in albums {
                guard let played = album.played, played >= since else { return (songs, newest) }
                newest = newest ?? played
                songs += try await call("getAlbum", ["id": album.id]).album?.song ?? []
            }
            if albums.count < page { return (songs, newest) }
            offset += page
        }
    }

    /// Navidrome's own API, because the Subsonic one only has these names if the server is set to prefer them.
    func latinArtists() async throws -> [String: String] {
        struct Artist: Decodable { let name: String, sortArtistName: String? }
        var list = URLRequest(url: url.appending(path: "api/artist"), timeoutInterval: 30)
        list.setValue("Bearer \(try await webToken())", forHTTPHeaderField: "X-ND-Authorization")
        let artists = try JSONDecoder().decode([Artist].self, from: try await Self.session.data(for: list).0)
        return Dictionary(artists.compactMap { artist in artist.sortArtistName.map { (artist.name, $0) } }) { first, _ in first }
    }

    func favorites() async throws -> Set<String> {
        Set((try await call("getStarred2").starred2?.song ?? []).map(\.id))
    }

    func setFavorite(_ id: String, _ isOn: Bool) async throws {
        _ = try await call(isOn ? "star" : "unstar", ["id": id], timeout: 10)
    }

    func report(_ play: Outbox.Play) async throws {
        _ = try await call("scrobble", ["id": play.id, "time": "\(Int(play.start.timeIntervalSince1970 * 1000))"], timeout: 10)
    }

    func playlists() async throws -> [Reply.Playlist] { try await call("getPlaylists", timeout: 10).playlists?.playlist ?? [] }

    func playlist(_ id: String) async throws -> Reply.Playlist { try await one(call("getPlaylist", ["id": id])) }

    func createPlaylist(_ name: String, comment: String?, songs: [String]) async throws -> Reply.Playlist {
        let new = try await one(call("createPlaylist", form: [("name", name)] + songs.map { ("songId", $0) }))
        guard let comment, !comment.isEmpty else { return new }
        _ = try await call("updatePlaylist", form: [("playlistId", new.id), ("comment", comment)])
        return try await playlist(new.id)
    }

    func replacePlaylist(_ id: String, name: String, comment: String?, songs: [String]) async throws -> Reply.Playlist {
        var change = [("playlistId", id), ("name", name)]
        if let comment { change.append(("comment", comment)) }
        if songs.isEmpty {
            // Navidrome ignores an empty list, so the songs are taken out by position.
            change += try await playlist(id).songs.indices.map { ("songIndexToRemove", "\($0)") }
        } else {
            _ = try await call("createPlaylist", form: [("playlistId", id)] + songs.map { ("songId", $0) })
        }
        _ = try await call("updatePlaylist", form: change)
        return try await playlist(id)
    }

    func deletePlaylist(_ id: String) async throws { _ = try await call("deletePlaylist", ["id": id], timeout: 10) }

    func webToken() async throws -> String {
        guard canSendPassword else { throw Failure.rejected("This needs an https address, because it sends your password.") }
        struct Login: Decodable { let token: String }
        var request = URLRequest(url: url.appending(path: "auth/login"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["username": user, "password": password])
        guard let login = try? JSONDecoder().decode(Login.self, from: try await web(request)) else { throw Failure.rejected("It has no Navidrome web login.") }
        return login.token
    }

    /// Navidrome's own API, because Subsonic has no way to change a cover.
    func setCover(_ playlist: String, _ picture: Data?, token: String) async throws {
        var request = URLRequest(url: url.appending(path: "api/playlist/\(playlist)/image"), timeoutInterval: 60)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "X-ND-Authorization")
        request.httpMethod = picture == nil ? "DELETE" : "POST"
        if let picture {
            let border = UUID().uuidString
            request.setValue("multipart/form-data; boundary=\(border)", forHTTPHeaderField: "Content-Type")
            let head = "--\(border)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n"
            request.httpBody = Data(head.utf8) + picture + Data("\r\n--\(border)--\r\n".utf8)
        }
        _ = try await web(request)
    }

    private func web(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // What a proxy says while the server is off.
        if [502, 503, 504].contains(status) { throw URLError(.cannotConnectToHost) }
        guard status == 200 else {
            throw Failure.rejected(status == 403 ? "It doesn't allow cover uploads." : "It answered with error \(status).")
        }
        return data
    }

    private func one(_ body: Reply.Body) throws -> Reply.Playlist {
        guard let playlist = body.playlist else { throw Failure.unexpected }
        return playlist
    }

    func cover(_ id: String) async throws -> Data {
        let (data, response) = try await Self.connections.withLock { $0.covers }.data(for: URLRequest(url: endpoint("getCoverArt", ["id": id, "size": "1000"]), timeoutInterval: 15))
        guard response.mimeType?.hasPrefix("image/") == true else { throw Failure.unexpected }
        return data
    }

    func artist(_ name: String) async throws -> (info: ArtistInfo, musicBrainzID: String?)? {
        let query = ["query": name, "artistCount": "20", "albumCount": "0", "songCount": "0"]
        guard let found = try await call("search3", query, timeout: 10).searchResult3?.artist?.first(where: { ArtistInfo.isSame($0.name, name) }) else { return nil }
        // The server may have to ask others first.
        let reply = try await call("getArtistInfo2", ["id": found.id, "count": "0"], timeout: 20).artistInfo2
        let text = ArtistInfo.plain(reply?.biography ?? "")
        let isLastFM = reply?.biography?.contains("last.fm/") == true
        var info = ArtistInfo(text: text, textSource: isLastFM ? .init(name: "Last.fm", link: reply?.lastFmUrl.flatMap(URL.init)) : .init(name: "your server"))
        if let link = reply?.largeImageUrl, !link.isEmpty, let url = URL(string: link) {
            // Behind a proxy, the server can get its own address wrong.
            var photo = try? await Online.data(URLRequest(url: url, timeoutInterval: 15))
            if photo == nil, let cover = found.coverArt { photo = try? await self.cover(cover) }
            (info.photo, info.photoSource) = (photo, .init(name: "your server"))
        }
        let id = [found.musicBrainzId, reply?.musicBrainzId].compactMap { $0 }.first { !$0.isEmpty }
        return (info, id)
    }

    func lyrics(_ track: Track) async throws -> Lyrics? {
        let found = try await call("getLyricsBySongId", ["id": track.id, "enhanced": "true"], timeout: 10).lyricsList?.structuredLyrics?.filter { ($0.kind ?? "main") == "main" } ?? []
        return (found.first { $0.synced } ?? found.first)?.asLyrics
    }

    private func call(_ name: String, _ query: [String: String] = [:], form: [(String, String)] = [], timeout: TimeInterval = 30, alone: Bool = false) async throws -> Reply.Body {
        var request = URLRequest(url: endpoint(name, query), timeoutInterval: timeout)
        if !form.isEmpty {
            // A long playlist doesn't fit in an address.
            var parts = URLComponents()
            parts.queryItems = form.map { URLQueryItem(name: $0, value: $1) }
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data((parts.queryWithEscapedPlus ?? "").utf8)
        }
        let session = alone ? URLSession(configuration: .ephemeral) : Self.session
        defer { if alone { session.finishTasksAndInvalidate() } }
        let (data, _) = try await session.data(for: request)
        guard let body = try? JSONDecoder.subsonic.decode(Reply.self, from: data).body else { throw Failure.unexpected }
        if body.error?.code == 70 { throw Failure.missing }
        // Everything is refused then, so it says nothing about this request.
        if let code = body.error?.code, 40...44 ~= code { throw Failure.signedOut(body.error?.message ?? "The server refused your login.") }
        guard body.status == "ok" else { throw Failure.rejected(body.error?.message ?? "The server refused the request.") }
        return body
    }

    struct Reply: Decodable {
        let body: Body
        enum CodingKeys: String, CodingKey { case body = "subsonic-response" }

        struct Body: Decodable {
            let status: String
            let error: Problem?
            let searchResult3: Found?
            let starred2: Songs?
            let scanStatus: Scan?
            let lyricsList: LyricsList?
            let albumList2: Albums?
            let album: Songs?
            let playlists: Lists?
            let playlist: Playlist?
            let artistInfo2: ArtistReply?
            let musicFolders: Libraries?
        }
        struct Libraries: Decodable { let musicFolder: [Library]? }
        struct Library: Decodable { let id: Int, name: String? }
        struct Artist: Decodable { let id, name: String, coverArt, musicBrainzId: String? }
        struct ArtistReply: Decodable { let biography, musicBrainzId, lastFmUrl, largeImageUrl: String? }
        struct Albums: Decodable { let album: [Album]? }
        struct Album: Decodable { let id: String, played: Date? }
        struct Genre: Decodable { let name: String }
        struct Lists: Decodable { let playlist: [Playlist]? }
        struct Playlist: Decodable {
            struct Entry: Decodable { let id: String }
            let id, name: String
            let owner, changed, comment, coverArt: String?
            let readonly: Bool?
            let entry: [Entry]?
            var songs: [String] { (entry ?? []).map(\.id) }
        }
        struct Problem: Decodable { let code: Int?; let message: String? }
        struct Scan: Decodable { let scanning: Bool?; let count: Int?; let lastScan: String? }
        struct Songs: Decodable { let song: [Song]? }
        struct Found: Decodable { let song: [Song]?, artist: [Artist]? }
        struct LyricsList: Decodable { let structuredLyrics: [Text]? }
        struct Text: Decodable {
            struct Line: Decodable { let start: Double?; let value: String }
            struct Cue: Decodable {
                let start, end: Double?
                let value: String
                let byteStart, byteEnd: Int?
            }
            struct Cues: Decodable {
                let index: Int
                let value, agentId: String?
                let end: Double?
                let cue: [Cue]?
            }
            struct Agent: Decodable { let id: String, role: String? }
            let synced: Bool
            let offset: Double?
            let line: [Line]?
            let cueLine: [Cues]?
            let agents: [Agent]?
            let kind, displayArtist, displayTitle: String?
            var isBlank: Bool { (line ?? []).allSatisfy { $0.value.isBlank } }
        }
        struct Credit: Decodable { let name: String }
        struct Song: Decodable {
            let id: String
            let title: String
            let artist, displayAlbumArtist, album, albumId, suffix, coverArt, path: String?
            let discNumber, track, year, duration, bitDepth, samplingRate, bitRate: Int?
            let created, played: Date?
            let playCount: Int?
            let genre: String?
            let genres: [Genre]?
            let artists: [Credit]?
            var plays: Plays? { playCount.flatMap { $0 > 0 ? Plays(count: $0, last: played) : nil } }
        }
    }
}

extension Server.Reply.Text {
    var asLyrics: Lyrics? {
        guard let line, !isBlank else { return nil }
        func seconds(_ start: Double) -> Double { max(0, (start - (offset ?? 0)) / 1000) }
        let backing = Set((agents ?? []).filter { $0.role == "bg" }.map(\.id))
        return Lyrics(lines: line.enumerated().map { place, row in
            let next = line.dropFirst(place + 1).first?.start
            func words(_ cues: Cues?) -> [Lyrics.Word] {
                let cues = cues?.cue ?? []
                return Lyrics.words(cues.enumerated().map { place, cue in
                    // Cues from TTML leave out the space between words.
                    let isApart = cues.dropFirst(place + 1).first?.byteStart.flatMap { start in cue.byteEnd.map { start > $0 + 1 } } == true
                    return (seconds(cue.start ?? row.start ?? 0), cue.value + (isApart ? " " : ""))
                })
            }
            let all = synced ? (cueLine ?? []).filter { $0.index == place } : []
            let leads = all.filter { !backing.contains($0.agentId ?? "") }
            let background = all.filter { backing.contains($0.agentId ?? "") }.compactMap { cues -> Lyrics.Line? in
                let words = words(cues)
                guard let first = words.first else { return nil }
                // Navidrome uses the next line's start when the file has no end.
                return Lyrics.Line(time: first.time, text: words.map(\.text).joined(), words: words, end: cues.cue?.last?.end.flatMap { $0 == next ? nil : seconds($0) })
            }
            let echo = background.map(\.text).joined(separator: " ")
            // Each singer can have cues of their own for part of a line.
            let splits = !background.isEmpty && (leads.count == 1 || leads.isEmpty && row.value.hasSuffix(echo))
            let cues = splits ? leads.first : leads.first { $0.value == row.value }
            // With background vocals, the line ends when they do.
            let end = (splits ? cues?.cue?.last?.end : cues?.end).flatMap { end in next.flatMap { end < $0 ? seconds(end) : nil } }
            let sung = words(cues)
            let text = !sung.isEmpty ? sung.map(\.text).joined() : splits ? row.value.dropLast(echo.count).trimmingCharacters(in: .whitespaces) : row.value
            return Lyrics.Line(time: synced ? seconds(row.start ?? 0) : nil, text: text, words: sung.isEmpty ? nil : sung, end: sung.isEmpty ? nil : end, background: splits ? background : nil)
        })
    }
}

extension Server.Reply.Song {
    var asTrack: Track {
        Track(
            id: id, title: title, artist: artist ?? "Unknown Artist", album: album ?? "Unknown Album",
            albumArtist: displayAlbumArtist ?? artist ?? "Unknown Artist", albumID: albumId ?? id,
            disc: discNumber ?? 1, number: track ?? 0, duration: Double(duration ?? 0), format: (suffix ?? "").uppercased(),
            bitDepth: bitDepth ?? 0, sampleRate: samplingRate ?? 0, bitRate: bitRate ?? 0,
            coverID: coverArt, created: created, genres: genres?.map(\.name) ?? Track.genres(genre),
            year: year.flatMap { $0 > 0 ? $0 : nil }, artists: artists.flatMap { $0.isEmpty ? nil : $0.map(\.name) }
        )
    }
}

extension JSONDecoder {
    static let subsonic: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // The ISO 8601 parser rejects Navidrome's nanoseconds.
            let seconds = text.replacing(#/\.\d+/#, with: "")
            return (try? Date(seconds, strategy: .iso8601)) ?? .distantPast
        }
        return decoder
    }()
}

extension Server {
    static func saved() -> Server? { Keychain.load(Server.self, "server") }
    func save() throws { try Keychain.save(self, "server") }
    static func forget() { Keychain.forget("server") }
}

enum Keychain {
    private static func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Peebify", kSecAttrAccount: name]
    }

    static func load<Value: Decodable>(_ type: Value.Type, _ name: String) -> Value? {
        var result: CFTypeRef?
        SecItemCopyMatching(item(name).merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        return (result as? Data).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func save(_ value: some Encodable, _ name: String) throws {
        forget(name)
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(value),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(item(name).merging(attributes) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func forget(_ name: String) { SecItemDelete(item(name) as CFDictionary) }
}
