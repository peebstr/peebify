import AVFoundation
import CryptoKit
import MediaPlayer
import XCTest
@testable import Peebify

final class PeebifyTests: XCTestCase {
    private func block(_ kind: UInt8, _ body: [UInt8], last: Bool = false) -> [UInt8] {
        [kind | (last ? 0x80 : 0), UInt8(body.count >> 16), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)] + body
    }

    private func little(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> ($0 * 8) & 0xFF) } }
    private func big(_ value: Int) -> [UInt8] { little(value).reversed() }

    private func flac(rate: Int, bits: Int, samples: Int, tags: [String] = [], picture: [UInt8] = []) -> Data {
        let packed = UInt64(rate) << 44 | UInt64(1) << 41 | UInt64(bits - 1) << 36 | UInt64(samples)
        let info = [UInt8](repeating: 0, count: 10) + (0..<8).map { UInt8(packed >> (56 - $0 * 8) & 0xFF) } + [UInt8](repeating: 0, count: 16)
        let comment = little(3) + Array("abc".utf8) + little(tags.count) + tags.flatMap { little($0.utf8.count) + Array($0.utf8) }
        let art = big(3) + big(9) + Array("image/png".utf8) + big(0) + [UInt8](repeating: 0, count: 16) + big(picture.count) + picture
        return Data(Array("fLaC".utf8) + block(0, info) + block(4, comment) + block(6, art, last: true))
    }

    private func track(_ id: String, title: String = "Song", number: Int = 1, path: String? = nil) -> Track {
        Track(id: id, title: title, artist: "A", album: "B", albumArtist: "A", albumID: "b", number: number, format: "FLAC", importedPath: path)
    }

    func testReadsStreamInfoTagsAndPicture() throws {
        let data = flac(rate: 96000, bits: 24, samples: 96000 * 90, tags: ["title=Gece", "ARTIST=A", "ARTIST=B", "ARTISTS=A, Jr", "artists=B"], picture: [1, 2, 3])
        let file = try XCTUnwrap(FLACFile(data: data))
        XCTAssertEqual(file.sampleRate, 96000)
        XCTAssertEqual(file.bitDepth, 24)
        XCTAssertEqual(file.duration, 90)
        XCTAssertEqual(file.tags["TITLE"], "Gece")
        XCTAssertEqual(file.tags["ARTIST"], "A, B")
        XCTAssertEqual(file.artists, ["A, Jr", "B"])
        XCTAssertEqual(file.picture, Data([1, 2, 3]))
    }

    func testAReissueKeepsItsOriginalYear() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, tags) in ["reissue": ["DATE=2023-11-03", "ORIGINALDATE=2012-11-13"], "empty": ["DATE=2023", "ORIGINALDATE="], "plain": ["DATE=2023"]] {
            try flac(rate: 44100, bits: 16, samples: 44100, tags: tags).write(to: root.appending(path: name + ".flac"))
        }
        let years = await Importer.scan(root).mapValues(\.track.year)
        XCTAssertEqual(years, ["reissue.flac": 2012, "empty.flac": 2023, "plain.flac": 2023])
    }

    func testSkipsAnID3TagBeforeTheStream() {
        let tag = Array("ID3".utf8) + [4, 0, 0, 0, 0, 1, 0] + [UInt8](repeating: 0, count: 128)
        XCTAssertEqual(FLACFile(data: Data(tag) + flac(rate: 44100, bits: 16, samples: 1))?.bitDepth, 16)
    }

    func testDamagedFilesNeverCrash() {
        let data = flac(rate: 48000, bits: 24, samples: 10, tags: ["TITLE=x"], picture: [1])
        for length in 0..<data.count { _ = FLACFile(data: data.prefix(length)) }
        XCTAssertNil(FLACFile(data: Data("not a flac".utf8)))
    }

    func testQualityText() {
        var track = track("1")
        track.bitDepth = 24
        track.sampleRate = 48000
        XCTAssertEqual(track.quality, "FLAC · 24-bit · 48 kHz")
        XCTAssertEqual(track.badge, "24/48")
        track.bitDepth = 16
        track.sampleRate = 44100
        XCTAssertEqual(track.quality, "FLAC · 16-bit · 44.1 kHz")
        track.format = "OPUS"
        track.bitDepth = 0
        XCTAssertEqual(track.quality, "OPUS · 44.1 kHz")
        XCTAssertEqual(track.badge, "OPUS")
    }

    func testAnImportedCopyIsListedOnce() {
        let merged = Library.merge(
            remote: [track("1"), track("2", title: "Other", number: 2)],
            imported: [track("i1", path: "a.flac"), track("i2", title: "Only here", path: "b.flac")]
        )
        XCTAssertEqual(merged.tracks.map(\.id), ["1", "2", "i2"])
        XCTAssertEqual(merged.copies.mapValues(\.importedPath), ["1": "a.flac"])
    }

    func testDecodesANavidromeSong() throws {
        let json = """
        {"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"x","title":"T","artist":"A","artists":[{"id":"1","name":"Ode, Jr"},{"id":"2","name":"Rune"}],"displayAlbumArtist":"AA",
        "album":"B","albumId":"b","suffix":"flac","track":3,"duration":200,"bitDepth":24,"samplingRate":96000,"bitRate":2900,
        "coverArt":"mf-x","created":"2026-12-26T12:05:34.757123456+05:30"}]}}}
        """
        let song = try XCTUnwrap(JSONDecoder.subsonic.decode(Server.Reply.self, from: Data(json.utf8)).body.searchResult3?.song?.first)
        XCTAssertEqual(song.asTrack.quality, "FLAC · 24-bit · 96 kHz")
        XCTAssertEqual(song.asTrack.albumArtist, "AA")
        XCTAssertEqual(song.asTrack.credits, ["Ode, Jr", "Rune"])
        XCTAssertEqual(song.asTrack.created, try Date("2026-12-26T06:35:34Z", strategy: .iso8601))
    }

    func testImportKeepsFoldersAndSkipsRepeats() async throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let album = base.appending(path: "in/Album", directoryHint: .isDirectory)
        let root = base.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try flac(rate: 48000, bits: 24, samples: 48000, tags: ["TITLE=One", "TRACKNUMBER=1/9"]).write(to: album.appending(path: "1.flac"))
        try Data("notes".utf8).write(to: album.appending(path: "notes.txt"))

        var steps: [[Int]] = []
        XCTAssertEqual(try Importer.copy([album], to: root) { steps.append([$0, $1]) }, 1)
        XCTAssertEqual(steps, [[0, 1], [1, 1]])
        XCTAssertEqual(try Importer.copy([album], to: root), 0)
        let tracks = await Importer.scan(root).values.map(\.track)
        XCTAssertEqual(tracks.map(\.title), ["One"])
        XCTAssertEqual(tracks.first?.number, 1)
        XCTAssertEqual(tracks.first?.importedPath, "Album/1.flac")

        let first = await Importer.scan(root)
        let old = try XCTUnwrap(first["Album/1.flac"])
        var marked = old.track
        marked.title = "Remembered"
        let known = ["Album/1.flac": Importer.Known(track: marked, size: old.size, modified: old.modified), "gone.flac": old]
        let again = await Importer.scan(root, known: known)
        XCTAssertEqual(again.mapValues(\.track.title), ["Album/1.flac": "Remembered"])
        let saved = try JSONDecoder().decode(Importer.Index.self, from: JSONEncoder().encode(Importer.Index(files: again)))
        let reopened = await Importer.scan(root, known: saved.files)
        XCTAssertEqual(reopened["Album/1.flac"]?.track.title, "Remembered")
        try flac(rate: 48000, bits: 24, samples: 48000, tags: ["TITLE=Changed"]).write(to: root.appending(path: "Album/1.flac"))
        let changed = await Importer.scan(root, known: known)
        XCTAssertEqual(changed["Album/1.flac"]?.track.title, "Changed")
        XCTAssertEqual(try Importer.copy([album], to: root), 0, "only its tags were edited")
        try (flac(rate: 48000, bits: 24, samples: 48000) + Data([1])).write(to: root.appending(path: "Album/1.flac"))
        XCTAssertEqual(try Importer.copy([album], to: root), 1, "another song with the same name")
    }

    func testSearchFindsSongsByAlbumArtist() {
        let track = Track(id: "1", title: "Song", artist: "Guest", album: "Sampler", albumArtist: "Various Artists", albumID: "b", format: "FLAC")
        XCTAssert(track.matches(["various", "sampler"]))
        XCTAssert(track.matches(["guest"]))
        XCTAssertFalse(track.matches(["various", "other"]))
    }

    @MainActor func testGreetsByTheHour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let words = [4, 5, 11, 12, 16, 17, 23].map { HomeView.greeting(at: Date(timeIntervalSince1970: Double($0) * 3600), in: calendar) }
        XCTAssertEqual(words, ["Good evening", "Good morning", "Good morning", "Good afternoon", "Good afternoon", "Good evening", "Good evening"])
    }

    func testGoToArtistFollowsTheSong() {
        func main(_ artist: String, on albumArtist: String) -> String {
            Track(id: "1", title: "T", artist: artist, album: "B", albumArtist: albumArtist, albumID: "b", format: "FLAC").mainArtist
        }
        XCTAssertEqual(main("Ode feat. Rune", on: "Ode"), "Ode")
        XCTAssertEqual(main("Ode, Rune", on: "Ode"), "Ode")
        XCTAssertEqual(main("Odette", on: "Ode"), "Odette")
        XCTAssertEqual(main("Rune", on: "Various Artists"), "Rune")
        XCTAssertEqual(main("Rune", on: ""), "Rune")
    }

    @MainActor func testSelectionKeepsTheOrderYouPicked() {
        let selection = Selection()
        let (a, b, c) = (track("a"), track("b"), track("c"))
        selection.start(with: c)
        selection.toggle(a)
        selection.toggle(b)
        selection.toggle(a)
        selection.add([a, b, c])
        XCTAssertEqual(selection.tracks.map(\.id), ["c", "b", "a"])
        selection.stop()
        XCTAssert(!selection.isOn && selection.tracks.isEmpty && !selection.contains(a))
    }

    @MainActor func testMobileDataIsAskedAboutOnce() {
        let before = UserDefaults.standard.string(forKey: "mobileData")
        addTeardownBlock { UserDefaults.standard.set(before, forKey: "mobileData") }
        UserDefaults.standard.removeObject(forKey: "mobileData")
        let downloads = Downloads()
        let server = Server(url: URL(string: "http://127.0.0.1:1")!, user: "u", password: "p")
        downloads.isOnMobileData = true
        downloads.start([track("mobile-test")], from: server)
        XCTAssertEqual(downloads.asking?.tracks.map(\.id), ["mobile-test"])
        XCTAssert(downloads.active.isEmpty)
        downloads.asking = nil
        downloads.answer(.refused, for: ([], server))
        downloads.start([], from: server)
        XCTAssertNil(downloads.asking)
        XCTAssert(downloads.isWaitingForWiFi)
        XCTAssertEqual(Downloads.MobileData(rawValue: UserDefaults.standard.string(forKey: "mobileData")!), .refused)
    }

    func testReadsArtists() throws {
        func reply(_ json: String) throws -> ArtistInfo.Reply { try JSONDecoder().decode(ArtistInfo.Reply.self, from: Data(json.utf8)) }
        let bjork = try reply(#"{"artists":[{"strArtist":"Bjork","strMusicBrainzID":"AB","strBiography":"Singer","strArtistThumb":null}]}"#)
        XCTAssertEqual(ArtistInfo.best(bjork, name: "björk", id: nil)?.strBiography, "Singer")
        XCTAssertNotNil(ArtistInfo.best(bjork, name: "björk", id: "ab"))
        XCTAssertNil(ArtistInfo.best(bjork, name: "björk", id: "cd"), "someone else with the same name")
        XCTAssertNil(ArtistInfo.best(bjork, name: "Bjorn", id: nil))
        XCTAssertNotNil(ArtistInfo.best(bjork, id: "ab"))
        XCTAssertNil(ArtistInfo.best(bjork, id: "cd"))
        XCTAssertNil(ArtistInfo.best(try reply(#"{"artists":null}"#), name: "x", id: nil))
    }

    func testArtistSourcesFillEachOthersGaps() throws {
        let server = ArtistInfo.Source(name: "your server")
        let own = "From the server. " + String(repeating: "More. ", count: 20)
        var info = ArtistInfo(text: own, textSource: server)
        info.fill(from: ArtistInfo(text: "Other", photo: Data([1]), textSource: .audioDB, photoSource: .audioDB))
        XCTAssertEqual(info, ArtistInfo(text: own, photo: Data([1]), textSource: server, photoSource: .audioDB))
        var note = ArtistInfo(text: "E2E English biography provider 1796660138509", textSource: server)
        note.fill(from: ArtistInfo(text: "Short", textSource: .audioDB))
        XCTAssertEqual(note.textSource, server, "nothing better")
        note.fill(from: ArtistInfo(text: String(repeating: "Real. ", count: 20), textSource: .audioDB))
        XCTAssertEqual(note.textSource, .audioDB)
        note.fill(from: ArtistInfo(text: String(repeating: "Longer. ", count: 50), textSource: server))
        XCTAssertEqual(note.textSource, .audioDB, "the first real one stays")
        XCTAssertEqual(ArtistInfo.plain(#"Tom &amp; <b>Ann</b> &quot;live&quot;. <a target="_blank" href="https://www.last.fm/x">Read more on Last.fm</a>."#), "Tom & Ann \"live\".")
    }

    func testTheFanartKeyStaysSecret() async throws {
        let key = "secret-\(UUID().uuidString)"
        for header in ["client-key", "api-key"] {
            let request = Fanart.request("some-id", key: key, header: header)
            XCTAssertEqual(request.value(forHTTPHeaderField: header), key)
            XCTAssertEqual(request.url?.absoluteString, "https://webservice.fanart.tv/v3.2/music/some-id")
        }
        XCTAssertFalse(KeyService.Refused(name: "fanart.tv").localizedDescription.contains(key))
        let old = Fanart.key
        defer { if let old { try? Keychain.save(old, "fanart") } else { Keychain.forget("fanart") } }
        try Keychain.save(key, "fanart")
        XCTAssertEqual(Fanart.key, key)
        XCTAssertFalse(UserDefaults.standard.dictionaryRepresentation().values.contains { "\($0)".contains(key) })
        Keychain.forget("fanart")
        XCTAssertNil(Fanart.key)

        let reply = #"{"name":"A","artistthumb":[{"id":"1","url":"https://x/1.jpg","likes":"2"},{"id":"2","url":"https://x/2.jpg","likes":"10"}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Fanart.Reply.self, from: Data(reply.utf8)).best?.absoluteString, "https://x/2.jpg")
        XCTAssertNil(try JSONDecoder().decode(Fanart.Reply.self, from: Data(#"{"name":"A"}"#.utf8)).best)
    }

    func testANewFanartKeyFetchesSavedArtistsAgain() throws {
        let old = Fanart.key
        defer { if let old { try? Keychain.save(old, "fanart") } else { Keychain.forget("fanart") } }
        Keychain.forget("fanart")
        var info = ArtistInfo(text: "Text", photo: Data([1]), photoSource: .audioDB, fetched: .now)
        XCTAssertFalse(info.isOutdated)
        try Keychain.save("key", "fanart")
        XCTAssertTrue(info.isOutdated)
        info.askedFanart = true
        XCTAssertFalse(info.isOutdated)
        info.fetched = .now - 31 * 86400
        XCTAssertTrue(info.isOutdated)
        info.fetched = .now - 29 * 86400
        XCTAssertFalse(info.isOutdated)
        (info.askedFanart, info.photoSource) = (nil, .init(name: "your server"))
        XCTAssertFalse(info.isOutdated, "the server's photo comes first")
    }

    func testArtistsSavedByOlderVersionsAreFetchedAgain() throws {
        let name = "Test-\(UUID().uuidString)"
        let file = Storage.artists.appending(path: SHA256.hash(data: Data(name.lowercased().utf8)).hex + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"text":"Old","photo":"AQ=="}"#.utf8).write(to: file)
        let old = try XCTUnwrap(ArtistInfo.saved(name))
        XCTAssertTrue(old.isOutdated)
        XCTAssertEqual([old.textSource, old.photoSource], [.audioDB, .audioDB])
        XCTAssertEqual(old.text, "Old")
    }

    @MainActor func testKeepsAnOldArtistWhenNothingAnswers() async throws {
        let name = "Test-\(UUID().uuidString)"
        let file = Storage.artists.appending(path: SHA256.hash(data: Data(name.lowercased().utf8)).hex + ".json")
        UserDefaults.standard.set(false, forKey: ArtistInfo.onlineKey)
        defer {
            UserDefaults.standard.removeObject(forKey: ArtistInfo.onlineKey)
            try? FileManager.default.removeItem(at: file)
        }
        try Data(#"{"text":"Old","photo":"AQ=="}"#.utf8).write(to: file)
        let off = Server(url: URL(string: "http://127.0.0.1:9")!, user: "me", password: "p")
        let info = await ArtistInfo.fetch(name, from: off, musicBrainzID: nil)
        XCTAssertEqual(info?.text, "Old")
        XCTAssertEqual(info?.photoSource, .audioDB)
    }

    func testDuplicatesAreListedOnce() {
        func copy(_ id: String, rate: Int, seconds: Double = 100, artist: String = "A") -> Track {
            Track(id: id, title: "T", artist: artist, album: "B", albumArtist: artist, albumID: "b", duration: seconds, format: "FLAC", bitDepth: 16, sampleRate: rate, importedPath: id)
        }
        let found = Library.unique([copy("cd", rate: 44100), copy("live", rate: 44100, seconds: 200), copy("hd", rate: 96000), copy("cd2", rate: 44100, seconds: 101)])
        XCTAssertEqual(found.tracks.map(\.id), ["hd", "live"])
        XCTAssertEqual(found.others.map(\.copy.id), ["cd", "cd2"])
        XCTAssertEqual(found.others.map(\.of), ["hd", "hd"])
        XCTAssertEqual(Library.unique([copy("1", rate: 1, artist: "Unknown Artist"), copy("2", rate: 1, artist: "Unknown Artist")]).tracks.count, 2)
    }

    func testReadsLRC() {
        let lyrics = Lyrics(text: "[ar:A]\r\n[offset:500]\n[00:12.50]<00:12.50>One <00:13.00>two\n[00:05.0][01:05]Chorus\n[00:20.123]\n")
        XCTAssertEqual(lyrics.lines, [
            .init(time: 4.5, text: "Chorus"), .init(time: 12, text: "One two", words: [.init(time: 12, text: "One "), .init(time: 12.5, text: "two")]), .init(time: 19.623, text: ""), .init(time: 64.5, text: "Chorus"),
        ])
        XCTAssertNil(lyrics.index(at: 4))
        XCTAssertEqual(lyrics.index(at: 12), 1)
        XCTAssertEqual(lyrics.index(at: 500), 3)
        XCTAssertEqual(Lyrics(text: "[00:01.00] <00:01.00>Take  <00:01.50>off<00:02.00>").lines, [
            .init(time: 1, text: "Take off", words: [.init(time: 1, text: "Take "), .init(time: 1.5, text: "off")], end: 2),
        ])
        XCTAssertEqual(Lyrics(text: "[00:01.00][00:09.00]<00:01.00>Again <00:01.50>now").lines[1].words?.map(\.time), [9, 9.5])
        XCTAssertEqual(Lyrics(text: "[00:05.00]<00:05.00>").lines, [.init(time: 5, text: "")])
        for text in ["[00:01.00]v1: <00:01.00>Hel<00:01.50>lo <00:02.00>you", "[00:01.00]Hel<00:01.50>lo<00:02.00> you<00:03.00>"] {
            let line = Lyrics(text: text).lines[0]
            XCTAssertEqual(line.text, "Hello you")
            XCTAssertEqual(line.words, [.init(time: 1, text: "Hel"), .init(time: 1.5, text: "lo "), .init(time: 2, text: "you")])
        }
    }

    func testShowsLongBreaks() {
        func breaks(_ text: String) -> [[Double]] { Lyrics(text: text).withBreaks().lines.filter(\.isBreak).map { [$0.time!, $0.end!] } }
        XCTAssertEqual(breaks("[00:12.00]One\n[00:26.00]Two\n[00:42.00]Three\n[02:00.00]"), [[0, 12], [30, 42]], "lines without an end get 4 seconds")
        XCTAssertEqual(breaks("[00:01.00]<00:01.00>One <00:03.00>two\n[00:16.00]Two"), [[5, 16]])
        XCTAssertEqual(breaks("[00:01.00]<00:01.00>One<00:02.00>\n[00:13.00]Two"), [[2, 13]])
        XCTAssertEqual(breaks("[00:01.00]One\n[00:03.00]\n[00:04.00]♪\n[00:20.00]Two\n[00:22.00]\n[00:30.00]Three"), [[3, 20]])
        XCTAssertEqual(breaks("[00:00.00] ...\n[00:10.50]One"), [[0, 10.5]])
        XCTAssertEqual(Lyrics(text: "[00:01.00]One\n[00:03.00]\n[00:06.00]Two").withBreaks(), Lyrics(text: "[00:01.00]One\n[00:03.00]\n[00:06.00]Two"))
        XCTAssertEqual(Lyrics(text: "[00:01.00]One\n[00:04.00]\n[00:04.10]Two\n[00:06.00]\n[00:20.00]Three").withBreaks().lines.map(\.text), ["One", "Two", "", "Three"])
        XCTAssertEqual(Lyrics(text: "Plain\n\nwords").withBreaks(), Lyrics(text: "Plain\n\nwords"))
    }

    func testReadsWordTimes() throws {
        func lyrics(_ type: String) throws -> Lyrics? {
            let json = """
            {"type":"\(type)","content":[{"timestamp":1000,"text":[{"text":"비밀이","timestamp":1000,"part":true},{"text":"야","timestamp":1500,"part":false},{"text":"oh","timestamp":2000,"part":false}],
            "backgroundText":[{"text":"la","timestamp":1800,"part":false},{"text":"la","timestamp":2100,"endtime":4000,"part":false}]}]}
            """
            return try JSONDecoder().decode(Paxsenix.Reply.self, from: Data(json.utf8)).lyrics
        }
        let line = try XCTUnwrap(lyrics("Syllable")?.lines.first)
        XCTAssertEqual(line.text, "비밀이야 oh")
        XCTAssertEqual(line.words?.map(\.time), [1, 1.5, 2])
        XCTAssertEqual(line.background, [.init(time: 1.8, text: "la la", words: [.init(time: 1.8, text: "la "), .init(time: 2.1, text: "la")], end: 4)])
        XCTAssertEqual(try lyrics("Line")?.lines[0].background, [.init(time: 1, text: "la la", end: 4)])
        XCTAssertEqual(line.words?.map(\.text).joined(), line.text)
        XCTAssertNil(try XCTUnwrap(lyrics("Line")).lines[0].words)
        XCTAssertNil(try lyrics("None"))
        XCTAssertEqual(try JSONDecoder().decode(Lyrics.self, from: Data(#"{"lines":[{"time":1,"text":"saved before"}]}"#.utf8)), Lyrics(text: "[00:01.00]saved before"))
    }

    func testBackgroundVocalsKeepTheirOwnTimes() async {
        let lyrics = Lyrics(text: "[bg:<00:01.00>lost]\n[00:10.00]<00:10.00>Main<00:11.00>\n[bg:<00:10.80>사<00:11.10>랑 <00:11.50>oh<00:14.40>]\n[00:12.00]<00:12.00>Next<00:13.00>\n[00:24.00]End")
        let vocals = Lyrics.Line(time: 10.8, text: "사랑 oh", words: [.init(time: 10.8, text: "사"), .init(time: 11.1, text: "랑 "), .init(time: 11.5, text: "oh")], end: 14.4)
        XCTAssertEqual(lyrics.lines.map(\.background), [[vocals], nil, nil])
        XCTAssertEqual(lyrics.lines[0].text, "Main")
        XCTAssertEqual(lyrics.index(at: 14), 1)
        XCTAssertEqual(lyrics.background(at: 10.2), [])
        XCTAssertEqual(lyrics.background(at: 10.4), [vocals], "fades in before the first word")
        XCTAssertEqual(lyrics.background(at: 14), [vocals], "goes on during the next line")
        XCTAssertEqual(lyrics.background(at: 14.4), [])
        XCTAssertEqual(lyrics.withBreaks().lines.filter(\.isBreak).count, 0, "the vocals end less than 10 seconds before the last line")
        XCTAssertEqual(lyrics.readings.shown, lyrics)
        let latin = await Romanizer.lines(lyrics)
        XCTAssertEqual(latin.map { $0?.background?.map(\.text) }, [["sarang oh"], nil, nil])
        let moved = Lyrics(text: "[offset:+500]\n[00:01.00][00:09.00]<00:01.00>Again\n[bg:<00:02.00>oh<00:03.00>]")
        XCTAssertEqual(moved.lines.map { $0.background?.first?.time }, [1.5, 9.5])
        XCTAssertEqual(moved.lines.map { $0.background?.first?.end }, [2.5, 10.5])
    }

    func testSavedLyricsAreAskedForBackgroundVocalsOnce() async throws {
        let id = "Test-\(UUID().uuidString)", song = track(id)
        let file = Storage.lyrics.appending(path: SHA256.hash(data: Data(id.utf8)).hex + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"lines":[{"time":1,"text":"Hey (oh)","words":[{"time":1,"text":"Hey "},{"time":1.5,"text":"(oh)"}]}]}"#.utf8).write(to: file)
        let old = try await Lyrics.find(song, file: nil, server: nil)
        XCTAssertEqual(old?.mayHideBackground, true)
        try old?.save(for: song)
        let marked = try await Lyrics.find(song, file: nil, server: nil)
        XCTAssertEqual(marked?.mayHideBackground, false)
        XCTAssertEqual(marked?.lines, old?.lines)
        XCTAssertFalse(Lyrics(text: "[00:01.00]Hey (oh)").mayHideBackground)
    }

    func testDecodesServerBackgroundVocals() throws {
        // From Navidrome 0.66: LRC, then TTML.
        let lrc = #"{"kind":"main","synced":true,"agents":[{"id":"main","role":"main"},{"id":"__nd_bg__|main","role":"bg"}],"line":[{"start":10000,"value":"Main words background"},{"start":12000,"value":"No end (ooh)"},{"start":30000,"value":"Plain lead bg only"}],"cueLine":[{"index":0,"end":14400,"value":"Main words","agentId":"main","cue":[{"start":10000,"end":10500,"byteStart":0,"byteEnd":4,"value":"Main "},{"start":10500,"end":11200,"byteStart":5,"byteEnd":9,"value":"words"}]},{"index":0,"end":14400,"value":"background","agentId":"__nd_bg__|main","cue":[{"start":10800,"end":11100,"byteStart":0,"byteEnd":3,"value":"back"},{"start":11100,"end":14400,"byteStart":4,"byteEnd":9,"value":"ground"}]},{"index":1,"end":30000,"value":"No end","agentId":"main","cue":[{"start":12000,"end":12500,"byteStart":0,"byteEnd":2,"value":"No "},{"start":12500,"end":30000,"byteStart":3,"byteEnd":5,"value":"end"}]},{"index":1,"end":30000,"value":"(ooh)","agentId":"__nd_bg__|main","cue":[{"start":12800,"end":30000,"byteStart":0,"byteEnd":4,"value":"(ooh)"}]},{"index":2,"end":32000,"value":"Plain lead bg only","agentId":"__nd_bg__|main","cue":[{"start":31000,"end":31500,"byteStart":11,"byteEnd":13,"value":"bg "},{"start":31500,"end":32000,"byteStart":14,"byteEnd":17,"value":"only"}]}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Server.Reply.Text.self, from: Data(lrc.utf8)).asLyrics?.lines, [
            .init(time: 10, text: "Main words", words: [.init(time: 10, text: "Main "), .init(time: 10.5, text: "words")], end: 11.2,
                  background: [.init(time: 10.8, text: "background", words: [.init(time: 10.8, text: "back"), .init(time: 11.1, text: "ground")], end: 14.4)]),
            .init(time: 12, text: "No end", words: [.init(time: 12, text: "No "), .init(time: 12.5, text: "end")],
                  background: [.init(time: 12.8, text: "(ooh)", words: [.init(time: 12.8, text: "(ooh)")])]),
            .init(time: 30, text: "Plain lead", background: [.init(time: 31, text: "bg only", words: [.init(time: 31, text: "bg "), .init(time: 31.5, text: "only")], end: 32)]),
        ])
        let ttml = #"{"kind":"main","synced":true,"agents":[{"id":"v1","role":"main"},{"id":"__nd_bg__|v1","role":"bg"}],"line":[{"start":10000,"value":"Main words (back)"},{"start":20000,"value":"(only bg)"}],"cueLine":[{"index":0,"value":"Main words","agentId":"v1","cue":[{"start":10000,"end":10500,"byteStart":0,"byteEnd":3,"value":"Main"},{"start":10500,"end":11200,"byteStart":5,"byteEnd":9,"value":"words"}]},{"index":0,"value":"(back)","agentId":"__nd_bg__|v1","cue":[{"start":10800,"end":14400,"byteStart":0,"byteEnd":5,"value":"(back)"}]},{"index":1,"value":"(only bg)","agentId":"__nd_bg__|v1","cue":[{"start":20000,"end":21000,"byteStart":0,"byteEnd":4,"value":"(only"},{"start":21000,"end":22000,"byteStart":6,"byteEnd":8,"value":"bg)"}]}]}"#
        let lines = try XCTUnwrap(JSONDecoder().decode(Server.Reply.Text.self, from: Data(ttml.utf8)).asLyrics?.lines)
        XCTAssertEqual(lines.map(\.text), ["Main words", ""])
        XCTAssertEqual(lines.map { $0.background?.map(\.text) }, [["(back)"], ["(only bg)"]])
    }

    func testWordTimesNeedTheSameRecording() throws {
        var mine = track("1", title: "여행")
        (mine.artist, mine.duration) = ("BOL4 feat. B", 221)
        func match(_ title: String, _ artist: String, _ seconds: Double) throws -> Bool? {
            let json = #"[{"trackId":1,"trackName":"\#(title)","artistName":"\#(artist)","trackTimeMillis":\#(seconds * 1000)}]"#
            return Paxsenix.match(try JSONDecoder().decode([Paxsenix.Song].self, from: Data(json.utf8)), mine)?.isSure
        }
        XCTAssertEqual(try match("여행", "BOL4", 220), true)
        XCTAssertEqual(try match("Travel", "BOL4", 220), false, "the lyrics have to agree")
        XCTAssertNil(try match("여행", "BOL4", 170), "sped up")
        XCTAssertNil(try match("Travel", "Someone", 221))
        XCTAssertTrue(Paxsenix.isSame(Lyrics(text: "저 오늘 떠나요\n공항으로"), Lyrics(text: "[00:01.00]저 오늘 떠나요 공항으로")))
        XCTAssertFalse(Paxsenix.isSame(Lyrics(text: "저 오늘 떠나요"), Lyrics(text: "다른 노래 가사")))
    }

    func testThePaxsenixKeyStaysSecret() {
        let request = Paxsenix.request("5", key: "secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(request.url?.absoluteString, "https://api.paxsenix.org/lyrics/applemusic?id=5")
        XCTAssertFalse(KeyService.Refused(name: "Paxsenix").localizedDescription.contains("secret"))
    }

    func testReadsJapanese() async {
        for (text, romaji) in [
            ("残酷な天使のように 少年よ神話になれ", "zankoku na tenshi no you ni shounen yo shinwa ni nare"),
            ("今日は学校へ行って、東京を見た", "kyou wa gakkou e itte, toukyou o mita"),
            ("言っちゃった", "itchatta"), ("死んで", "shinde"), ("夢 希望", "yume kibou"), ("こんにちは", "konnichiwa"), ("あっ!", "a!"),
            ("パーティー ウィンク ヴァイオリン", "pātī winku vaiorin"), ("Don't stop 止まらない (oh yeah)", "Don't stop tomaranai (oh yeah)"),
            ("Rising Hope 届け!", "Rising Hope todoke!"), ("3人で「夢」を見ている。", "3 nin de 「yume」 o mite iru."), ("気づいたら続く", "kizuitara tsuzuku"),
        ] { XCTAssertEqual(Romanizer(song: "の").line(text), romaji) }
        let mixed = await Romanizer.lines(Lyrics(text: "夢\nOh yeah\n\n空へ\n사랑"))
        XCTAssertEqual(mixed.map { $0?.text }, ["yume", nil, nil, "sora e", "sarang"])
        for (parts, latin) in [
            (["비밀이", "야 ", "독", "립"], ["bimiri", "ya", " don", "gnip"]), (["Oh ", "my ", "사랑", "이"], ["Oh", " my", " sarang", "i"]),
            (["今日", "は", "学校", "へ"], ["kyou", " wa", " gakkou", " e"]), (["월", "요", "일"], ["wor", "yo", "il"]),
        ] {
            let words = parts.enumerated().map { Lyrics.Word(time: Double($0), text: $1) }
            let line = await Romanizer.lines(Lyrics(lines: [.init(time: 0, text: parts.joined(), words: words)]))[0]
            XCTAssertEqual(line?.words?.map(\.text), latin)
            XCTAssertEqual(line?.words?.map(\.time), words.map(\.time))
        }
    }

    func testReadsChosenKanjiReadings() async {
        for (text, shown, romaji) in [
            ("たとえ未来《あす》が", "たとえ未来が", "tatoe asu ga"), ("時間(とき)が現在（いま）を", "時間が現在を", "toki ga ima o"),
            ("交響｜曲《うた》", "交響曲", "koukyou uta"), ("運命《さだめ》は", "運命は", "sadame wa"), ("｜取り引き《とりひき》は", "取り引きは", "torihiki wa"),
            ("永遠《とわ》が", "永遠が", "towa ga"), ("葉《は》が", "葉が", "ha ga"), ("思《おも》い", "思い", "omoi"), ("転《ころ》がる", "転がる", "korogaru"),
        ] {
            let (kanji, kana) = Lyrics(text: text).readings
            XCTAssertEqual(kanji.lines.map(\.text), [shown])
            let line = await Romanizer.lines(kana)[0]
            XCTAssertEqual(line?.text, romaji)
        }
        for text in ["夏の空 (ラララ)", "愛(ラララ)", "愛(ああー)", "空(そらそらそ)", "空 (そら)", "夢 (oh yeah)", "노래《제목》", "歌《曲》", "Привет (да)", "Plain (words)"] {
            let lyrics = Lyrics(text: "[00:01.00]<00:01.00>\(text) <00:02.00>la<00:03.00>\n[00:04.00]\(text)")
            XCTAssertEqual(lyrics.readings.shown, lyrics)
            XCTAssertEqual(lyrics.readings.sung, lyrics)
        }
    }

    func testTimedWordsKeepTheirTimesWithoutReadings() async {
        let lyrics = Lyrics(text: "[00:08.46]<00:08.46>たとえ<00:08.84>未来《あす》が <00:09.38>永遠《とわ》<00:09.92>が<00:10.46>")
        let (shown, sung) = lyrics.readings
        XCTAssertEqual(shown.lines[0].words?.map(\.text), ["たとえ", "未来が ", "永遠", "が"])
        for line in [shown.lines[0], sung.lines[0]] {
            XCTAssertEqual(line.words?.map(\.time), lyrics.lines[0].words?.map(\.time))
            XCTAssertEqual(line.words?.map(\.text).joined(), line.text)
            XCTAssertEqual([line.time, line.end], [8.46, 10.46])
        }
        let latin = await Romanizer.lines(sung)[0]
        XCTAssertEqual(latin?.words?.map(\.text), ["tatoe", " asu ga", " towa", " ga"])
    }

    func testReadsOtherScripts() {
        for (text, latin) in [
            ("사랑해 널 이 느낌 이대로", "saranghae neol i neukkim idaero"), ("보고 싶다 같이 걸을래", "bogo sipda gachi georeullae"),
            ("한국말 좋아 없어 읽다 독립 설날 신라 종로 좋다", "hangungmal joa eopseo ikda dongnip seollal silla jongno jota"),
            ("Oh my love 있어줘", "Oh my love isseojwo"), ("사랑".decomposedStringWithCanonicalMapping, "sarang"),
            ("月亮代表我的心", "yuèliàng dàibiǎo wǒ de xīn"), ("還是會，等妳的勇氣", "háishì huì, děng nǐ de yǒngqì"),
            ("Я люблю тебя, счастье моё", "Ya lyublyu tebya, schastye moyo"), ("что-то", "chto-to"), ("Ти моя їжа", "Ty moya yizha"), ("Обичам те, ъгъл", "Obicham te, ŭgŭl"),
            ("Σ' αγαπώ μπορώ", "S' agapó boró"), ("तुम ही हो मेरी आशिकी", "tum hi ho meri ashiki"), ("न चाँद", "na chand"), ("गहराई", "gaharai"), ("女人", "nǚrén"), ("Déjà vu ñ ß", nil), ("أنا بحبك", nil), ("אני", nil),
        ] as [(String, String?)] { XCTAssertEqual(Romanizer(song: text).line(text), latin) }
    }

    func testReadsPlainLyrics() {
        let lyrics = Lyrics(text: "[ti:Song]\nOne\n\nTwo\n")
        XCTAssertEqual(lyrics.lines.map(\.text), ["One", "", "Two"])
        XCTAssertFalse(lyrics.isSynced)
        XCTAssertNil(lyrics.index(at: 10))
    }

    func testLRCLIBMatchNeedsTheSameLength() throws {
        let json = """
        [{"duration":264,"plainLyrics":"live","syncedLyrics":"[00:01.00]live"},{"duration":200.4,"plainLyrics":"plain","syncedLyrics":null},
        {"duration":201,"plainLyrics":"x","syncedLyrics":"[00:01.00]right"}]
        """
        let records = try JSONDecoder().decode([LRCLIB.Record].self, from: Data(json.utf8))
        XCTAssertEqual(LRCLIB.best(records, duration: 200)?.lines.first?.text, "right")
        XCTAssertNil(LRCLIB.best(records, duration: 230))
    }

    func testOffersLyricsOfAnotherLength() throws {
        func record(_ length: Double, _ text: String, title: String = "911 / Mr. Lonely", artist: String = "Tyler, The Creator, Frank Ocean", synced: Bool = true) -> String {
            #"{"trackName":"\#(title)","artistName":"\#(artist)","duration":\#(length),"plainLyrics":"\#(text)","syncedLyrics":\#(synced ? "\"[00:01.00]\(text)\"" : "null")}"#
        }
        func offer(_ records: [String], artist: String = "Tyler, The Creator ft. Frank Ocean & Steve Lacy") throws -> LRCLIB.Offer? {
            let song = Track(id: "1", title: "911 / Mr. Lonely", artist: artist, album: "", albumArtist: "", albumID: "", duration: 154, format: "FLAC")
            return LRCLIB.offer(try JSONDecoder().decode([LRCLIB.Record].self, from: Data("[\(records.joined(separator: ","))]".utf8)), for: song)
        }
        let found = try offer([record(80, "short"), record(256, "plain", synced: false), record(255, "album", title: "911 / Mr. Lonely (feat. Frank Ocean)"), record(598, "long")])
        XCTAssertEqual(found?.duration, 255)
        XCTAssertEqual(found?.lyrics.lines.map(\.text), ["album"])
        XCTAssertNil(try offer([record(256, "x", title: "911")]))
        XCTAssertNil(try offer([record(256, "x", artist: "Tyler Childers")]))
        XCTAssertNil(try offer([record(256, "x", artist: "Madonna")], artist: "M"), "only the start of another name")
        XCTAssertNotNil(try offer([record(256, "x", artist: "M & Friends")], artist: "M"))
        XCTAssertNil(try offer([]))
    }

    func testAcceptedLyricsAreKept() async throws {
        let id = "Test-\(UUID().uuidString)"
        let song = track(id)
        let file = Storage.lyrics.appending(path: SHA256.hash(data: Data(id.utf8)).hex + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        try Lyrics(text: "[00:01.00]未来《あす》が").save(for: song)
        let found = try await Lyrics.find(song, file: nil, server: nil)
        XCTAssertEqual(found?.lines.map(\.text), ["未来《あす》が"])
    }

    @MainActor func testTellsIOSWhatPlayWouldContinue() throws {
        let song = track("import:restored", title: "Restored", path: "restored.wav")
        let queue = try? Data(contentsOf: Storage.queue), place = UserDefaults.standard.data(forKey: "place")
        defer {
            try? queue?.write(to: Storage.queue) ?? FileManager.default.removeItem(at: Storage.queue)
            UserDefaults.standard.set(place, forKey: "place")
        }
        let tracks = String(decoding: try JSONEncoder().encode([song]), as: UTF8.self)
        try Data(#"{"queue":\#(tracks),"ordered":\#(tracks)}"#.utf8).write(to: Storage.queue)
        UserDefaults.standard.set(Data(#"{"id":"import:restored","index":0,"time":42,"isShuffled":false,"repeats":"off"}"#.utf8), forKey: "place")
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let player = Player(library: Library())
        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Restored")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 42)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertFalse(player.isOn)
        XCTAssertNil(player.source, "queues saved before 0.8.0 have none")
        let redraws = expectation(description: "the seek bar hears of a seek while paused")
        withObservationTracking { XCTAssertEqual(player.time, 42) } onChange: { redraws.fulfill() }
        player.previous()
        wait(for: [redraws], timeout: 1)
        XCTAssertEqual(player.time, 0)
    }

    @MainActor func testRemembersWhatItPlaysFrom() async throws {
        let queue = try? Data(contentsOf: Storage.queue), place = UserDefaults.standard.data(forKey: "place")
        defer {
            try? queue?.write(to: Storage.queue) ?? FileManager.default.removeItem(at: Storage.queue)
            UserDefaults.standard.set(place, forKey: "place")
        }
        let name = "source-\(UUID().uuidString).wav", file = Storage.imports.appending(path: name)
        try FileManager.default.copyItem(at: noise(rate: 44100), to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let library = Library(), player = Player(library: library), song = track("import:" + name, path: name)
        player.play([song], from: .mix(.forgotten), bySiri: true)
        player.toggle()
        player.playLast([song])
        XCTAssertEqual(player.source.flatMap(library.page)?.name, "Forgotten")
        var restored: Player?
        for _ in 0..<100 where restored?.queue.count != 2 {
            try await Task.sleep(for: .milliseconds(50))
            restored = Player(library: library)
        }
        XCTAssertEqual(restored?.source.flatMap(library.page)?.name, "Forgotten")
        player.play([song], bySiri: true)
        player.toggle()
        XCTAssertNil(player.source)
    }

    func testSyncedLyricsBeatAnExactPlainMatch() {
        let (plain, synced) = (Lyrics(text: "words"), Lyrics(text: "[00:01.00]words"))
        XCTAssertEqual(LRCLIB.better(plain, synced), synced)
        XCTAssertEqual(LRCLIB.better(plain, Lyrics(text: "other")), plain)
        XCTAssertEqual(LRCLIB.better(plain, nil), plain)
        XCTAssertEqual(LRCLIB.better(nil, plain), plain)
    }

    func testDecodesServerLyrics() throws {
        let json = """
        {"subsonic-response":{"status":"ok","lyricsList":{"structuredLyrics":[{"lang":"eng","synced":true,"offset":-100,
        "line":[{"start":0,"value":"a"},{"start":2000,"value":"b"}]}]}}}
        """
        let text = try JSONDecoder.subsonic.decode(Server.Reply.self, from: Data(json.utf8)).body.lyricsList?.structuredLyrics?.first
        XCTAssertEqual(text?.asLyrics?.lines, [.init(time: 0.1, text: "a"), .init(time: 2.1, text: "b")])
        let timed = #"{"kind":"main","synced":true,"offset":500,"line":[{"start":1000,"value":"Take  off"},{"start":3000,"value":"Both"}],"cueLine":[{"index":0,"value":"Take  off","cue":[{"start":1000,"value":"Take  "},{"start":1500,"value":"off"}]},{"index":1,"value":"Bo","cue":[{"start":3000,"value":"Bo"}]}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Server.Reply.Text.self, from: Data(timed.utf8)).asLyrics?.lines, [
            .init(time: 0.5, text: "Take off", words: [.init(time: 0.5, text: "Take "), .init(time: 1, text: "off")]), .init(time: 2.5, text: "Both"),
        ])
    }

    func testNamesOsuSongsAfterTheirFolder() throws {
        func song(_ id: String, _ path: String, _ title: String, _ seconds: Int, _ cover: String = "al-1") -> String {
            let folder = path.split(separator: "/").dropLast().last ?? ""
            return #"{"id":"\#(id)","title":"\#(title)","artist":"[Unknown Artist]","album":"[Unknown Album]","albumId":"\#(folder)","coverArt":"\#(cover)","duration":\#(seconds),"suffix":"mp3","path":"\#(path)"}"#
        }
        let json = "[" + [
            song("1", "/maps/1053509 ViViD - HIKARI (TV Size) [no video]/audio.mp3", "audio", 90),
            song("2", "/maps/545351 Suzuki Konomi - Redo [no video]/audio.mp3", "audio", 90),
            song("3", "/maps/456524 Suzuki Konomi - Redo/redo.mp3", "Redo", 259),
            song("4", "/maps/43701 Various Artists - Jump Training/V2.mp3", "V2", 131, "mf-4"),
            song("5", "/maps/43701 Various Artists - Jump Training/shinsekai.mp3", "shinsekai", 95),
            song("6", "[Unknown Artist]/[Unknown Album]/audio.mp3", "audio", 90),
            song("7", "/Music/1053509 ViViD - HIKARI/audio.mp3", "audio", 90),
        ].joined(separator: ",") + "]"
        let songs = try JSONDecoder.subsonic.decode([Server.Reply.Song].self, from: Data(json.utf8))
        let (tracks, unnamed) = Osu.tracks(songs, maps: ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(unnamed, 1)
        XCTAssertEqual(tracks.map(\.id), ["1", "3", "4", "5", "6", "7"])
        XCTAssertEqual(tracks.map(\.title), ["HIKARI (TV Size)", "Redo", "V2", "shinsekai", "audio", "audio"])
        XCTAssertEqual(tracks.prefix(4).map(\.artist), ["ViViD", "Suzuki Konomi", "Various Artists", "Various Artists"])
        XCTAssertEqual(tracks.map(\.genres), [["osu!"], ["osu!"], ["osu!"], ["osu!"], ["osu!"], nil])
        XCTAssertEqual(Library.sharingCovers(tracks)[2...3].map(\.coverID), ["mf-4", nil])
        let named = Osu.named(tracks, ["1": .init(artist: "ViViD", title: "光", source: "ナルト"), "7": .init(artist: "x", title: "x")], originals: true)
        XCTAssertEqual([named[0].title, named[0].album, named[5].title], ["光", "HIKARI (TV Size)", "audio"])
        XCTAssertEqual(["naruto", "ナルト", "hikari"].map { Library.search($0, in: named).first?.id }, ["1", "1", "1"])
        let tagged = Osu.Name(artist: "Co shu Nie", title: "asphyxia", tags: "コシュニエ tokyo ghoul re alexis")
        XCTAssertEqual(["tokyo ghoul", "Ghoul asph", "xis", "", "naruto"].map { tagged.isTagged($0.split(separator: " ")) }, [true, true, false, false, false])
        XCTAssertEqual(["ghoul", "asphyxia", "nothing"].map { Library.search($0, in: tracks, names: ["1": tagged]).map(\.id) }, [["1"], ["1"], []])
        XCTAssertEqual(Osu.named(named, ["1": .init(artist: "ViViD", title: "光")], originals: false), tracks)
        XCTAssertEqual(Osu.tracks(songs, maps: []).tracks, songs.map(\.asTrack))
    }

    func testSpokenFiller() {
        XCTAssertEqual(Library.meaningful("some music from Peebify"), "")
        XCTAssertEqual(Library.meaningful("Karma Police by Radiohead"), "Karma Police Radiohead")
    }

    func testServerFavoritesKeepUnsentChangesAndImports() {
        let outbox = Outbox(favorites: ["added": true, "removed": false])
        XCTAssertEqual(
            outbox.merged(server: ["kept", "removed"], local: ["added", "gone", "import:a.flac"]),
            ["kept", "added", "import:a.flac"]
        )
    }

    func testARefusedPlayDoesntHoldUpTheRest() throws {
        let (bad, good) = (Outbox.Play(id: "bad", start: .distantPast), Outbox.Play(id: "good", start: .now))
        var outbox = Outbox(favorites: ["bad": true, "good": false], plays: [bad, good])
        for isLast in [false, false, true] {
            XCTAssertEqual(outbox.givesUp(on: outbox.plays[0]), isLast)
            XCTAssertEqual(outbox.givesUp(onFavorite: "bad"), isLast)
            outbox = try JSONDecoder().decode(Outbox.self, from: JSONEncoder().encode(outbox))
        }
        XCTAssertEqual(outbox.plays.map(\.id), ["good"])
        XCTAssertEqual(outbox.favorites, ["good": false])
        let old = #"{"favorites":{"a":true},"plays":[{"id":"p","start":0}]}"#
        XCTAssertEqual(try JSONDecoder().decode(Outbox.self, from: Data(old.utf8)).plays.map(\.id), ["p"])
    }

    func testCountsAsPlayed() {
        XCTAssertEqual(Player.countsAsPlayed(200), 100)
        XCTAssertEqual(Player.countsAsPlayed(3600), 240)
        XCTAssertEqual(Player.countsAsPlayed(0), 240)
    }

    func testAnAlbumSharesOneCover() {
        var tracks = [track("1", number: 2), track("2", number: 1), track("3")]
        for index in tracks.indices { tracks[index].coverID = "mf-\(index + 1)" }
        tracks[2].albumID = "other"
        XCTAssertEqual(Library.sharingCovers(tracks).map(\.coverID), ["mf-2", "mf-2", "mf-3"])
    }

    func testHistorySkipsTheSameSongTwiceInARow() {
        var history: [Played] = []
        for id in ["1", "1", "2", "1"] { history = Played.adding(track(id), at: .now, to: history) }
        XCTAssertEqual(history.map(\.track.id), ["1", "2", "1"])
    }

    private func song(_ id: String, _ title: String, artist: String = "A", disc: Int = 1, number: Int = 0, bits: Int = 16, year: Int? = nil) -> Track {
        Track(id: id, title: title, artist: artist, album: "Album", albumArtist: artist, albumID: "x", disc: disc, number: number, duration: 90,
              format: "FLAC", bitDepth: bits, sampleRate: 44100, created: Date(timeIntervalSince1970: Double(id.count)), year: year)
    }

    func testSongListsAreIndexedByLetter() {
        let songs = [song("1", "beta"), song("22", "Älpha"), song("333", "99 Ways"), song("4444", "alpha 2")]
        let titles = Order.title.parts(songs)
        XCTAssertEqual(titles.parts.map(\.letter), ["#", "A", "B"])
        XCTAssertEqual(titles.parts.map(\.range), [0..<1, 1..<3, 3..<4])
        XCTAssertEqual(titles.tracks.last?.title, "beta")
        XCTAssertEqual(Order.newest.parts(songs).tracks.map(\.id), ["4444", "333", "22", "1"])
        XCTAssertEqual(Order.title.parts([]).parts, [])
    }

    func testAlbumDetails() throws {
        let songs = [song("a", "1", disc: 2, number: 1, bits: 24), song("b", "2", disc: 1, number: 2, year: 2020), song("c", "3", disc: 1, number: 1)]
        let album = try XCTUnwrap(Album.group(songs).first)
        XCTAssertEqual(album.discs, [0..<2, 2..<3])
        let other = Album(id: "y", title: "", artist: "", tracks: songs)
        XCTAssertEqual(Album.distinct([album, album, other, album].lazy.map { $0 }, limit: 5).map(\.id), ["x", "y"])
        XCTAssertEqual(Album.distinct([album, other], limit: 1).map(\.id), ["x"])
        XCTAssertEqual(album.typical.badge, "16/44.1")
        XCTAssertTrue(album.details.hasPrefix("2020 · 3 songs · "), album.details)
        XCTAssertEqual(["2020-02-19", "1999", "", "0000", "May"].map(Track.year), [2020, 1999, nil, nil, nil])
    }

    func testSoulseekResultsAreGroupedByFolder() {
        let ranked = [("one", "m\\X\\2.flac"), ("two", "m\\X\\1.flac"), ("one", "m\\X\\1.flac"), ("one", "m\\Y\\1.flac")].map { Find(user: $0, path: $1, size: 1) }
        let groups = FindGroup.grouped(ranked)
        XCTAssertEqual(groups.map(\.best), [ranked[0], ranked[1], ranked[3]])
        XCTAssertEqual(groups[0].finds.map(\.title), ["1", "2"])
        XCTAssertEqual(Set(groups.map(\.id)).count, 3)
    }

    func testBigLibrariesSortQuickly() {
        let songs = (0..<10_000).map { song("\($0)", "Song \($0 * 7919 % 10_000)", artist: "Artist \($0 % 500)") }
        let start = ContinuousClock.now
        XCTAssertEqual(Order.title.parts(songs).tracks.count, 10_000)
        print("SORTED 10000 IN", ContinuousClock.now - start)
    }

    @MainActor func testSeekingNeverShowsTheOldPosition() async throws {
        let name = "seek-\(UUID().uuidString).caf"
        let file = Storage.imports.appending(path: name)
        defer { try? FileManager.default.removeItem(at: file) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000 * 60))
        silence.frameLength = silence.frameCapacity
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: silence)

        let player = Player(library: Library())
        player.play([track("import:" + name, path: name)], bySiri: true)
        for _ in 0..<100 where player.time < 0.5 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(player.time, 0.5)
        for goal in [40.0, 10] {
            player.seek(to: goal)
            for _ in 0..<50 {
                let shown = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1
                XCTAssert(goal...goal + 3 ~= player.time, "Player shows \(player.time)")
                XCTAssert(goal...goal + 3 ~= shown, "Lock screen shows \(shown)")
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(player.time, goal, "Playback stopped after seeking")
        }
        player.toggle()
    }

    func testShowsTheOutputRateOnlyWhenItIsLower() {
        let track = Track(id: "1", title: "T", artist: "A", album: "B", albumArtist: "A", albumID: "b", format: "FLAC", bitDepth: 24, sampleRate: 96000)
        XCTAssertEqual(track.quality(playedAt: 48000, showsHigher: false), "FLAC · 24-bit · 96 → 48 kHz")
        XCTAssertEqual(track.quality(playedAt: 44100, showsHigher: false), "FLAC · 24-bit · 96 → 44.1 kHz")
        XCTAssertEqual(track.quality(playedAt: 96000, showsHigher: false), track.quality)
        XCTAssertEqual(track.quality(playedAt: 192000, showsHigher: false), track.quality)
        XCTAssertEqual(track.quality(playedAt: 0, showsHigher: false), track.quality)
        XCTAssertEqual(track.quality(playedAt: 192000, showsHigher: true), "FLAC · 24-bit · 96 → 192 kHz")
        XCTAssertEqual(track.quality(playedAt: 96000, showsHigher: true), track.quality)
    }

    func testRowsKeepTheirIDWhenMoved() {
        func ids(_ names: [String]) -> [String] { Listed.all(names.map { song($0, $0) }).map(\.id) }
        XCTAssertEqual(Set(ids(["a", "b", "a", "c"])), Set(ids(["c", "a", "b", "a"])))
        XCTAssertEqual(Set(ids(["a", "a", "a"])).count, 3)
        XCTAssertEqual(ids(["b", "a"]), ids(["a", "b"]).reversed())
    }

    @MainActor func testUndoPutsSongsBackInTheQueue() async throws {
        let name = "undo-\(UUID().uuidString).wav"
        let file = Storage.imports.appending(path: name)
        try FileManager.default.copyItem(at: noise(rate: 44100), to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let library = Library(), player = Player(library: library)
        player.play([track("import:" + name, path: name), song("a", "A"), song("b", "B"), song("c", "C")], bySiri: true)
        player.toggle()
        player.dequeue([1, 3])
        XCTAssertEqual(player.queue.dropFirst().map(\.id), ["b"])
        library.toast?.undo?()
        XCTAssertEqual(player.queue.dropFirst().map(\.id), ["a", "b", "c"])
        player.moveToTop(3)
        XCTAssertEqual(player.queue.dropFirst().map(\.id), ["c", "a", "b"])
        player.moveToTop(1)
        XCTAssertEqual(player.queue.dropFirst().map(\.id), ["c", "a", "b"])
        player.playNow(song("b", "B"))
        XCTAssertFalse(player.isPlayingAdded, "it was already in the queue")
        player.playNow(song("x", "X"))
        XCTAssertTrue(player.isPlayingAdded)
        player.jump(to: 0)
        XCTAssertFalse(player.isPlayingAdded)
        player.dequeue([1])
        player.play([player.queue[0]], bySiri: true)
        XCTAssertNil(library.toast, "Undo is for the old queue")
        player.toggle()
    }

    @MainActor func testStopsAfterTheLastSong() async throws {
        let name = "end-\(UUID().uuidString).wav"
        let file = Storage.imports.appending(path: name)
        try FileManager.default.copyItem(at: noise(rate: 44100), to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let player = Player(library: Library())
        let song = track("import:" + name, path: name)
        player.play([song, song], bySiri: true)
        for _ in 0..<100 where player.time < 0.3 { try await Task.sleep(for: .milliseconds(50)) }
        player.remove(at: [1])
        player.seek(to: 7)
        for _ in 0..<100 where player.isPlaying { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isBuffering)
        XCTAssertEqual(player.time, 0)
        XCTAssertEqual(player.current, song)

        player.resume()
        for _ in 0..<100 where player.time < 0.3 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssert(0.3..<3 ~= player.time, "Play starts the song again")

        player.playNext([song])
        player.seek(to: 7)
        for _ in 0..<100 where player.index == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(player.index, 1)
        for _ in 0..<100 where player.time < 0.3 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(player.isPlaying)
        player.toggle()
    }

    private func soulseekReply(_ files: [(path: String, size: UInt64, attributes: [(UInt32, Int)])]) -> Data {
        var packet = Packet()
        packet.add("someone")
        packet.add(UInt32(7))
        packet.add(UInt32(files.count))
        for file in files { Find.add(name: file.path, size: file.size, attributes: file.attributes, to: &packet) }
        packet.add(true)
        packet.add(UInt32(1000))
        packet.add(UInt32(3))
        return packet.data
    }

    func testReadsAndRanksSoulseekResults() throws {
        let data = soulseekReply([
            ("a\\Album\\1.mp3", 9_000_000, [(0, 320), (1, 200)]), ("a\\Album\\2.flac", 30_000_000, [(1, 200), (4, 44100), (5, 16)]),
            ("a\\Album\\3.flac", 90_000_000, [(1, 200), (4, 96000), (5, 24)]), ("a\\Album\\4.flac", 99_000_000, [(1, 200), (4, 96000), (5, 24)]),
            ("a\\Album\\cover.jpg", 1, []),
        ])
        let reply = try Find.reply(Zlib.expand(Zlib.compress(data)))
        XCTAssertEqual(reply.token, 7)
        XCTAssertEqual(Find.ranked(reply.finds).map(\.name), ["4.flac", "3.flac", "2.flac", "1.mp3"])
        XCTAssertEqual(Find.ranked(reply.finds)[0].quality, "FLAC 24/96")
        XCTAssertEqual(reply.finds[0].quality, "MP3 320")
        XCTAssertTrue(reply.finds[0].hasSlot)
        XCTAssertEqual(reply.finds[0].speed, 1000)

        let same = [("slow", true, 10), ("fast", true, 900), ("busy", false, 5000)].map {
            Find(user: $0.0, path: "1.flac", size: 1, bitDepth: 16, hasSlot: $0.1, speed: $0.2)
        }
        XCTAssertEqual(Find.ranked(same).map(\.user), ["fast", "slow", "busy"])
    }

    func testDownloadSpeed() throws {
        let start = Date.now
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        var meter = Meter()
        XCTAssertNil(meter.speed(at: start))
        // An earlier try left 1 MB, which must not count.
        for second in 0...20 { meter.add(1_000_000 + UInt64(second) * 1000, at: at(Double(second))) }
        XCTAssertEqual(try XCTUnwrap(meter.speed(at: at(20))), 1000, accuracy: 1)
        for second in 21...30 { meter.add(1_020_000 + UInt64(second - 20) * 5000, at: at(Double(second))) }
        XCTAssertEqual(try XCTUnwrap(meter.speed(at: at(30))), 5000, accuracy: 1)
        XCTAssertEqual(meter.speed(at: at(36)), 0)

        // Saved by a version that didn't know about speed.
        let old = #"{"find":{"user":"u","path":"a\\b.flac","size":1,"bitRate":0,"duration":0,"sampleRate":0,"bitDepth":0,"hasSlot":true,"queued":0},"state":{"done":{}},"received":1,"date":0}"#
        XCTAssertEqual(try JSONDecoder().decode(Soulseek.Download.self, from: Data(old.utf8)).state, .done)
    }

    func testDamagedSoulseekMessagesNeverCrash() throws {
        let data = soulseekReply([("a\\b.flac", 1, [(1, 200)])])
        for length in 0..<data.count { XCTAssertThrowsError(try Find.reply(data.prefix(length))) }
        let packed = Zlib.compress(data)
        for length in 0..<packed.count { XCTAssertThrowsError(try Zlib.expand(packed.prefix(length))) }
        XCTAssertThrowsError(try Zlib.expand(Zlib.compress(Data(count: 1_000_000)), limit: 999_999))
    }

    func testImpossibleSizesAreIgnored() throws {
        let sizes: [UInt64] = [.max, UInt64(Int64.max) + 1, Find.largest + 1, Find.largest]
        let reply = try Find.reply(soulseekReply(sizes.map { ("a\\b.flac", $0, []) }))
        XCTAssertEqual(reply.finds.map(\.size), [Find.largest])
        XCTAssertEqual(Find.largest.formatted(.byteCount(style: .file)), "2 GB")
    }

    func testAddressesAreNotKeptOnDisk() {
        XCTAssertEqual(URLCache.shared.diskCapacity, 0)
        XCTAssertEqual(URLCache.shared.memoryCapacity, 0)
    }

    func testSoulseekDownloadsStayInTheirFolder() {
        func path(_ remote: String) -> String { Find(user: "u", path: remote, size: 1).safePath }
        XCTAssertEqual(path("@@x\\Artist\\Album\\01 Song.FLAC"), "Soulseek/Album/01 Song.flac")
        XCTAssertEqual(path("..\\..\\..\\x.flac"), "Soulseek/Unsorted/x.flac")
        XCTAssertEqual(path("a\\../../etc\\../../x.flac"), "Soulseek/_.._etc/_.._x.flac")
        XCTAssertEqual(path(".flac"), "Soulseek/Unsorted/flac.")
    }

    func testSoulseekDownloadsAreFiledByTags() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let all = ["ALBUMARTIST=Artist", "ALBUM=Album", "TRACKNUMBER=1/9", "TITLE=Intro"]
        func store(_ tags: [String], sound: UInt8 = 1, length: Int = 50, remote: String = "Rip\\CD1\\01 Intro.flac") throws -> String {
            let download = URL.temporaryDirectory.appending(path: UUID().uuidString)
            var data = flac(rate: 44100, bits: 16, samples: 44100, tags: tags)
            // The checksum of the sound is the end of the first block.
            data.replaceSubrange(26..<42, with: [UInt8](repeating: sound, count: 16))
            try (data + Data(repeating: 9, count: length)).write(to: download)
            let path = try Find(user: "u", path: remote, size: 1).moveIntoLibrary(download, in: root)
            XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
            XCTAssert(FileManager.default.fileExists(atPath: root.appending(path: path).path(percentEncoded: false)), path)
            return path
        }
        XCTAssertEqual(try store(all), "Soulseek/Artist/Album/01 - Intro.flac")
        XCTAssertEqual(try store(all + ["GENRE=Rock"]), "Soulseek/Artist/Album/01 - Intro.flac", "the same sound is kept once")
        XCTAssertEqual(try store(all, sound: 2), "Soulseek/Artist/Album/01 - Intro (2).flac")
        XCTAssertEqual(try store(all, sound: 2), "Soulseek/Artist/Album/01 - Intro (2).flac")
        XCTAssertEqual(try store(all, length: 80), "Soulseek/Artist/Album/01 - Intro (3).flac", "one of them is cut off")
        XCTAssertEqual(try store(all + ["DISCNUMBER=2"]), "Soulseek/Artist/Album/2-01 - Intro.flac")
        XCTAssertEqual(try store(["ALBUMARTIST=../..", "ALBUM=a/../b", "TRACKNUMBER=12", "TITLE=../x"]), "Soulseek/_../a_.._b/12 - .._x.flac")

        XCTAssertEqual(try store(Array(all.dropFirst())), "Soulseek/CD1/01 Intro.flac")
        XCTAssertEqual(try store(Array(all.dropLast()), sound: 2), "Soulseek/CD1/01 Intro (2).flac", "another album's first disc")
        XCTAssertEqual(try store(["ALBUMARTIST=...", "ALBUM=A", "TRACKNUMBER=1", "TITLE=T"], sound: 3), "Soulseek/CD1/01 Intro (3).flac")
        XCTAssertEqual(try store(all, sound: 0, remote: "a\\x.flac"), "Soulseek/Artist/Album/01 - Intro (4).flac")
        XCTAssertEqual(try store(all, sound: 0, length: 50, remote: "a\\x.flac"), "Soulseek/Artist/Album/01 - Intro (4).flac", "the very same file")
        let long = try store(["ALBUMARTIST=A", "ALBUM=B", "TRACKNUMBER=1", "TITLE=" + String(repeating: "\u{6B4C}", count: 200)])
        XCTAssertLessThanOrEqual((long as NSString).lastPathComponent.utf8.count, 255)
    }

    func testReadsAnotherUsersFolders() throws {
        var packet = Packet()
        packet.add(UInt32(3))
        for (folder, files) in [("Music\\B\\Two", ["1.flac", "cover.jpg"]), ("Music\\A 10", []), ("Music\\A 9", ["x.mp3"])] {
            packet.add(folder)
            packet.add(UInt32(files.count))
            for file in files { Find.add(name: file, size: 5, attributes: [(1, 10)], to: &packet) }
        }
        var data = Unpacker(packet.data)
        let catalog = try Catalog(user: "u", &data)
        XCTAssertEqual(catalog.start, "Music")
        XCTAssertEqual(catalog.folders(in: "Music").map(Catalog.name), ["A 9", "A 10", "B"])
        XCTAssertEqual(catalog.files(in: "Music\\B\\Two").map(\.path), ["Music\\B\\Two\\1.flac"])
        for length in 0..<packet.data.count {
            var cut = Unpacker(packet.data.prefix(length))
            XCTAssertThrowsError(try Catalog(user: "u", &cut))
        }
    }

    func testMarksVinyl() {
        func isVinyl(_ folder: String, _ rate: Int) -> Bool { Find(user: "u", path: folder + "\\1.flac", size: 1, sampleRate: rate, bitDepth: 24).isVinyl }
        XCTAssertTrue(isVinyl("Album (2020) LP", 192000))
        XCTAssertTrue(isVinyl("Album [Vinyl]", 44100))
        XCTAssertFalse(isVinyl("The Marshall Mathers LP", 44100))
        XCTAssertFalse(isVinyl("Album HD", 96000))
    }

    private func noise(rate: Double, through lower: Double? = nil, bits: Int = 24) throws -> URL {
        func buffer(_ rate: Double, _ frames: Int) -> AVAudioPCMBuffer {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            return AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        }
        let source = buffer(lower ?? rate, Int((lower ?? rate) * 8))
        source.frameLength = source.frameCapacity
        for index in 0..<Int(source.frameLength) { source.floatChannelData![0][index] = .random(in: -0.2...0.2) }
        var output = source
        if lower != nil {
            output = buffer(rate, Int(rate * 8))
            let converter = AVAudioConverter(from: source.format, to: output.format)!
            converter.sampleRateConverterQuality = .max
            nonisolated(unsafe) var isUsed = false
            converter.convert(to: output, error: nil) { _, status in
                status.pointee = isUsed ? .endOfStream : .haveData
                defer { isUsed = true }
                return isUsed ? nil : source
            }
        }
        if bits == 16 { for index in 0..<Int(output.frameLength) { output.floatChannelData![0][index] = (output.floatChannelData![0][index] * 32768).rounded() / 32768 } }
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 24]
        try AVAudioFile(forWriting: url, settings: settings).write(from: output)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testQualityCheck() async throws {
        let real = try await Inspector.check(noise(rate: 96000)), plain = try await Inspector.check(noise(rate: 44100))
        XCTAssertEqual([real, plain], [.fine, .fine])
        guard case .inflated(let top) = try await Inspector.check(noise(rate: 96000, through: 44100)) else { return XCTFail("missed an inflated file") }
        XCTAssertEqual(Double(top), 22000, accuracy: 2000)
        guard case .lossy(let stop) = try await Inspector.check(noise(rate: 44100, through: 32000)) else { return XCTFail("missed a cut at 16 kHz") }
        XCTAssertEqual(Double(stop), 16000, accuracy: 1000)
        let padded = try await Inspector.check(noise(rate: 44100, bits: 16))
        XCTAssertEqual(padded, .padded)
        let broken = URL.temporaryDirectory.appending(path: "broken.flac")
        try Data("fLaC nonsense".utf8).write(to: broken)
        do { _ = try await Inspector.check(broken); XCTFail("read a broken file") } catch {}
    }

    func testQualityCheckHearsBothChannels() async throws {
        func stereo(_ left: URL?, _ right: URL) throws -> URL {
            let files = try [left, right].map { try $0.map { try AVAudioFile(forReading: $0) } }
            let source = try XCTUnwrap(files[1]), rate = source.fileFormat.sampleRate
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let both = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(source.length)))
            both.frameLength = both.frameCapacity
            for (channel, file) in files.enumerated() {
                let samples = both.floatChannelData![channel]
                guard let file, let one = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: both.frameCapacity) else {
                    for index in 0..<Int(both.frameLength) { samples[index] = 0 }
                    continue
                }
                try file.read(into: one)
                samples.update(from: one.floatChannelData![0], count: Int(one.frameLength))
            }
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24]
            try AVAudioFile(forWriting: url, settings: settings).write(from: both)
            addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            return url
        }
        func isLossy(_ url: URL) async throws -> Bool { if case .lossy = try await Inspector.check(url) { true } else { false } }
        let normal = try await Inspector.check(stereo(noise(rate: 44100), noise(rate: 44100)))
        XCTAssertEqual(normal, .fine)
        let fake = try await isLossy(stereo(noise(rate: 44100, through: 32000), noise(rate: 44100, through: 32000)))
        XCTAssertTrue(fake)
        let fakeBesideSilence = try await isLossy(stereo(nil, noise(rate: 44100, through: 32000)))
        XCTAssertTrue(fakeBesideSilence, "the silent left channel hid it")
        let normalBesideSilence = try await Inspector.check(stereo(nil, noise(rate: 44100)))
        XCTAssertEqual(normalBesideSilence, .fine)
        let padded = try await Inspector.check(stereo(noise(rate: 44100, bits: 16), noise(rate: 44100, bits: 16)))
        XCTAssertEqual(padded, .padded)
        let halfPadded = try await Inspector.check(stereo(noise(rate: 44100, bits: 16), noise(rate: 44100)))
        XCTAssertEqual(halfPadded, .fine, "the right channel really has 24 bits")
    }

    func testFindsACoverByIdOnly() async throws {
        var asked: [String] = []
        func cover(group: String? = "g", release: Data? = nil, edition: Data? = nil, audioDB: Data? = nil, fails: Bool = false) async -> Data? {
            asked = []
            let match = MusicBrainz.Match(title: "", artist: "", album: "", albumArtist: "", release: "r", year: "", disc: 1, number: 1, duration: 0, group: group)
            return await MusicBrainz.cover(match) { shelf, id in
                asked.append("\(shelf.rawValue) \(id)")
                if fails { throw URLError(.timedOut) }
                return shelf == .release ? release : edition
            } audioDB: { asked.append("audiodb \($0)"); return audioDB }
        }
        var found = await cover(release: Data([1]), edition: Data([2]), audioDB: Data([3]))
        XCTAssertEqual(found, Data([1]))
        XCTAssertEqual(asked, ["release r"])
        found = await cover(edition: Data([2]), audioDB: Data([3]))
        XCTAssertEqual(found, Data([2]))
        found = await cover(audioDB: Data([3]))
        XCTAssertEqual(found, Data([3]))
        XCTAssertEqual(asked, ["release r", "release-group g", "audiodb g"])
        found = await cover(group: nil, audioDB: Data([3]))
        XCTAssertNil(found)
        found = await cover(audioDB: Data([3]), fails: true)
        XCTAssertNil(found, "a failure doesn't mean there is no cover")
        XCTAssertEqual(asked, ["release r"])
    }

    func testSaysWhoItIsOnline() throws {
        let agent = try XCTUnwrap(Online.request(URL(string: "https://example.com")!, timeout: 1).value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNotNil(agent.wholeMatch(of: /Peebify\/\d+\.\d+\.\d+ \(https:\/\/github\.com\/peebstr\/peebify\)/), agent)
    }

    func testAsksAtMostOnceASecond() async throws {
        let pace = Pace(.milliseconds(200)), start = ContinuousClock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { try await pace.wait() } }
            try await group.waitForAll()
        }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(600))
    }

    func testReadsMusicBrainzMatches() throws {
        let json = """
        {"recordings": [
          {"title": "Song", "length": 300000, "artist-credit": [{"name": "A"}], "releases": [{"id": "live", "title": "Live", "status": "Official"}]},
          {"title": "Song", "length": 200500, "artist-credit": [{"name": "A", "joinphrase": " feat. "}, {"name": "B"}], "releases": [
            {"id": "hits", "title": "Hits", "status": "Official", "date": "2001", "release-group": {"primary-type": "Album", "secondary-types": ["Compilation"]}},
            {"id": "album", "title": "Album", "status": "Official", "date": "2005-01-02", "release-group": {"id": "group", "primary-type": "Album"},
             "media": [{"position": 2, "track": [{"number": "7"}]}]},
            {"id": "again", "title": "Album", "status": "Official", "date": "2009", "release-group": {"primary-type": "Album"},
             "media": [{"position": 2, "track": [{"number": "7"}]}]}]}]}
        """
        let matches = try MusicBrainz.matches(Data(json.utf8), for: .init(title: "Song", artist: "A", album: "Imported", disc: 1, number: 0, duration: 200))
        XCTAssertEqual(matches.map(\.release), ["album", "hits", "live"])
        XCTAssertEqual(matches[0].artist, "A feat. B")
        XCTAssertEqual(matches[0].group, "group")
        XCTAssertEqual([matches[0].disc, matches[0].number], [2, 7])
        let onHits = try MusicBrainz.matches(Data(json.utf8), for: .init(title: "Song", artist: "A", album: "Hits", disc: 1, number: 0, duration: 200))
        XCTAssertEqual(onHits.first?.release, "hits", "the album it came from wins")
        XCTAssertEqual(try MusicBrainz.matches(Data(json.utf8), for: .init(title: "Zebra", artist: "Q", album: "", disc: 1, number: 0, duration: 0)), [])
    }

    private func made(_ title: String, _ artist: String, album: String = "Album", by albumArtist: String? = nil) -> Track {
        Track(id: UUID().uuidString, title: title, artist: artist, album: album, albumArtist: albumArtist ?? artist, albumID: album, format: "FLAC")
    }

    @MainActor
    func testSearchPutsTheBestTitlesFirst() {
        let songs = [made("Other", "Blue Band"), made("Kind of Blue", "A"), made("Blue Train", "B"), made("Blüe", "C"), made("Red", "D")]
        XCTAssertEqual(Library.search(" blue ", in: songs).map(\.title), ["Blüe", "Blue Train", "Kind of Blue", "Other"])
        XCTAssertEqual(Library.search("  ", in: songs), [])
    }

    @MainActor
    func testSearchFindsOtherScriptsInLatinLetters() async {
        LatinSearch.learn(["米津玄師": "Yonezu, Kenshi", "さユり": "Sayuri", "LiSA": "LiSA"])
        defer { LatinSearch.learn([:]) }
        let songs = [made("春雷", "米津玄師", album: "BOOTLEG"), made("遥か彼方", "A"), made("指望遠鏡(アニメ)", "B"), made("残酷な天使のテーゼ", "高橋洋子"), made("사랑해", "C"),
                     made("レイメイ", "さユり×D"), made("Haruka", "E")]
        func found(_ text: String) -> [String] { Library.search(text, in: songs).map(\.title) }
        for (text, title) in [
            ("shunrai", "春雷"), ("chunlei", "春雷"), ("kenshi yonezu", "春雷"), ("yonezu shunrai", "春雷"), ("harukakanata", "遥か彼方"), ("bouenkyou", "指望遠鏡(アニメ)"),
            ("teze", "残酷な天使のテーゼ"), ("yoko takahashi", "残酷な天使のテーゼ"), ("Saranghae", "사랑해"), ("sayuri", "レイメイ"), ("春", "春雷"), ("米津 shunrai", "春雷"),
        ] { XCTAssertEqual(found(text), [title], text) }
        XCTAssertEqual(found("haruka"), ["Haruka", "遥か彼方"])
        XCTAssertEqual(found("!"), [])
        let all = await SearchFound.find("yonezu", tracks: songs, albums: Album.group(songs))
        XCTAssertEqual(all.artists.map(\.name), ["米津玄師"])
        XCTAssertEqual(all.albums.count, 1)
    }

    func testSearchFindsAlbumsAndArtists() async {
        let tracks = [track("1", title: "Night"), track("2", title: "Other")]
        let found = await SearchFound.find("b", tracks: tracks, albums: Album.group(tracks))
        XCTAssertEqual([found.albums.count, found.artists.count, found.songs.count], [1, 0, 2])
        let night = await SearchFound.find("night", tracks: tracks, albums: Album.group(tracks))
        XCTAssertEqual(night.songs.map(\.id), ["1"])
        XCTAssertTrue(night.albums.isEmpty)
    }

    func testListsGuestsAmongTheArtists() {
        let albums = Album.group([
            made("1", "Zoe"), made("2", "Zoe feat. Al"), made("3", "Guest", album: "Mix", by: "Various Artists"), made("4", "Zoe", album: "Mix", by: "Various Artists"),
        ].map { var song = $0; if song.title == "2" { song.albumArtist = "Zoe" }; return song })
        let artists = Artist.all(in: albums)
        XCTAssertEqual(artists.map(\.name), ["Guest", "Various Artists", "Zoe"])
        XCTAssertEqual(artists.map(\.details), ["Appears on 1 song", "1 album", "1 album"])

        var both = made("5", "Zoe feat. Al", album: "Duets", by: "Zoe")
        both.artists = ["Zoe", "Al"]
        let more = albums + Album.group([both])
        XCTAssertEqual(Artist.all(in: more).map(\.name), ["Guest", "Various Artists", "Zoe"], "guests would flood the list")
        XCTAssertEqual(Artist.all(in: more, withEveryGuest: true).map(\.name), ["Al", "Guest", "Various Artists", "Zoe"])
        var edit = Edit(both)
        XCTAssertEqual(edit.applied(to: both).credits, ["Zoe", "Al"])
        edit.artist = "Zoe"
        XCTAssertEqual(edit.applied(to: both).credits, ["Zoe"])
    }

    func testSortsArtistsByTheirLatinNames() {
        let names = ["The Weeknd", "Zoe", "さユり", "Frank Ocean", "Кино", "THE ORAL CIGARETTES", "Tyler, The Creator"]
        let albums = Album.group(names.map { made($0, $0, album: $0, by: $0) })
        let sorted = ["Frank Ocean", "Кино", "THE ORAL CIGARETTES", "さユり", "Tyler, The Creator", "The Weeknd", "Zoe"]
        XCTAssertEqual(Artist.all(in: albums).map(\.name), sorted)
        XCTAssertEqual(Order.artist.sorted(albums).map(\.artist), sorted)
        let songs = Order.artist.parts(albums.flatMap(\.tracks))
        XCTAssertEqual(songs.tracks.map(\.artist), sorted)
        XCTAssertEqual(songs.parts.map(\.letter), ["F", "K", "O", "S", "T", "W", "Z"])
    }

    func testMergesSpellingsOfAGenre() {
        let songs = [["Hip Hop", "J-Pop"], ["Hip Hop"], ["Hip-Hop"], ["hip hop", "R&B"], ["J-POP"], ["!"], ["?"]].enumerated().map { index, genres in
            var song = made("\(index)", "A")
            song.genres = genres
            return song
        }
        XCTAssertEqual(Genre.spellings(in: songs), [
            "Hip Hop": "Hip Hop", "Hip-Hop": "Hip Hop", "hip hop": "Hip Hop", "J-Pop": "J-POP", "J-POP": "J-POP", "R&B": "R&B", "!": "!", "?": "?",
        ])
    }

    @MainActor
    func testKeepsTheQueueWhenNothingCanPlay() {
        let library = Library(), player = Player(library: library)
        let before = player.queue.map(\.id)
        for shuffled in [false, true] {
            player.play([made("Not here", "A")], shuffled: shuffled)
            XCTAssertEqual(player.queue.map(\.id), before)
            XCTAssertNotNil(library.toast)
            library.toast = nil
        }
    }

    func testLooksUpByTagsAndIDs() throws {
        let (recording, release) = (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        var song = MusicBrainz.Song(title: "What? (a+b)", artist: "Unknown Artist", album: "Album", disc: 1, number: 3, duration: 201,
                                    tags: ["TRACKNUMBER": "3/12", "MUSICBRAINZ_TRACKID": recording, "MUSICBRAINZ_ALBUMID": release])
        XCTAssertEqual(MusicBrainz.query(song), #"recording:(What\? \(a\+b\)) release:(Album) tnum:(3) tracks:(12) qdur:(100)"#)
        XCTAssertNil(MusicBrainz.Song(title: "", artist: "", album: "", disc: 1, number: 0, duration: 0, tags: ["MUSICBRAINZ_ALBUMID": "x/../y"]).release)
        let json = """
        {"id": "\(release)", "title": "Album", "date": "2005-01-02", "artist-credit": [{"name": "A"}], "media": [
          {"position": 1, "tracks": [{"title": "Other", "position": 3, "recording": {"id": "o"}}]},
          {"position": 2, "tracks": [{"title": "What?", "position": 1, "length": 200000, "artist-credit": [{"name": "A"}], "recording": {"id": "\(recording)"}}]}]}
        """
        let match = try XCTUnwrap(MusicBrainz.match(inRelease: Data(json.utf8), for: song))
        XCTAssertEqual([match.disc, match.number], [2, 1])
        song.recording = "merged"
        XCTAssertNil(try MusicBrainz.match(inRelease: Data(json.utf8), for: song), "another song in its place")
        (song.disc, song.number) = (2, 1)
        XCTAssertEqual(try MusicBrainz.match(inRelease: Data(json.utf8), for: song)?.title, "What?")
        song.album = "Elsewhere"
        XCTAssertNil(try MusicBrainz.match(inRelease: Data(json.utf8), for: song))
    }

    @MainActor
    func testEditingFindingAndDeletingASong() async throws {
        let folder = "Test-\(UUID().uuidString)"
        let file = Storage.imports.appending(path: folder + "/raw.wav")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: noise(rate: 44100), to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let library = Library()
        await library.rescan()
        let raw = try XCTUnwrap(library.tracks.first { $0.importedPath == folder + "/raw.wav" })
        var edit = Edit(raw)
        (edit.title, edit.artist, edit.album, edit.albumArtist) = ("Beyoncé \(folder)", "Some Artist", "Album", "")
        await library.edit(raw, edit)

        let reopened = Library()
        await reopened.rescan()
        let edited = try XCTUnwrap(reopened.tracks.first { $0.id == raw.id })
        XCTAssertEqual([edited.title, edited.albumArtist], [edit.title, "Some Artist"])
        XCTAssertTrue(reopened.isEdited(edited))

        func find(_ path: String, _ seconds: Int = 8, bits: Int = 24, rate: Int = 96000) -> Find {
            Find(user: "u", path: path, size: 1, duration: seconds, sampleRate: rate, bitDepth: bits)
        }
        let better = find("Music\\some artist - x\\01-03 - beyonce \(folder.lowercased()) (feat. Z).flac")
        await reopened.indexTitles()
        XCTAssertEqual(reopened.owned(better)?.id, raw.id)
        XCTAssertTrue(better.isBetter(than: edited))
        XCTAssertFalse(find("x", bits: 16, rate: 44100).isBetter(than: edited))
        XCTAssertNil(reopened.owned(find("Music\\Some Artist\\Beyonce \(folder).flac", 60)), "a different length is another version")
        XCTAssertNil(reopened.owned(find("Music\\Other\\Beyonce \(folder).flac")), "a cover by someone else")

        let usage = await Storage.usage([(edited, file)])
        XCTAssertGreaterThan(usage.songs[0].size, 1_000_000)
        reopened.deleteFromPhone(edited)
        await reopened.rescan()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        XCTAssertFalse(reopened.tracks.contains { $0.id == raw.id })
        XCTAssertFalse(reopened.isEdited(edited))
    }

    @MainActor func testEditsAreWrittenIntoFLACFiles() async throws {
        let folder = "Test-\(UUID().uuidString)"
        let file = Storage.imports.appending(path: folder + "/a.flac"), broken = Storage.imports.appending(path: folder + "/b.flac")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let sound = Data([0xFF, 0xF8] + (0..<5000).map { UInt8($0 % 251) })
        let tags = ["title=Old \(folder)", "ARTIST=A", "ARTIST=B", "ARTISTSORT=Z", "ALBUM=X", "TRACKNUMBER=1/9", "LYRICS=la=la", "MUSICBRAINZ_TRACKID=m"]
        let original = flac(rate: 44100, bits: 16, samples: 44100, tags: tags, picture: [1, 2, 3]) + sound
        try original.write(to: file)
        let cut = flac(rate: 44100, bits: 16, samples: 44100, tags: ["TITLE=Cut \(folder)"])
        try cut.write(to: broken)
        let added = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.creationDate: added], ofItemAtPath: file.path(percentEncoded: false))

        let library = Library()
        await library.rescan()
        func song(_ library: Library, _ name: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.importedPath == "\(folder)/\(name).flac" }) }
        var edit = Edit(try song(library, "a"))
        // As long as the old title, so the size doesn't give the change away.
        (edit.title, edit.artist, edit.number) = ("New \(folder)", "C", 3)
        await library.edit(try song(library, "a"), edit, cover: Data([0x89, 9]))
        XCTAssertNil(library.notice)

        let data = try Data(contentsOf: file)
        let written = try XCTUnwrap(FLACFile(data: data))
        XCTAssertEqual(written.tags, ["TITLE": edit.title, "ARTIST": "C", "ALBUM": "X", "TRACKNUMBER": "3/9", "LYRICS": "la=la", "MUSICBRAINZ_TRACKID": "m", "ALBUMARTIST": "A, B"])
        XCTAssertEqual(written.picture, Data([0x89, 9]))
        XCTAssertEqual(data.suffix(sound.count), sound)
        XCTAssertEqual(try FLACHead(data).size, data.count - sound.count)

        let reopened = Library()
        await reopened.rescan()
        let edited = try song(reopened, "a")
        XCTAssertEqual([edited.title, edited.artist, edited.albumArtist, "\(edited.number)"], [edit.title, "C", "A, B", "3"])
        XCTAssertEqual(edited.created, added)
        XCTAssertTrue(reopened.isEdited(edited))

        edit = Edit(edited)
        edit.album = "Second edit"
        await reopened.edit(edited, edit)
        await reopened.edit(try song(reopened, "a"), nil)
        XCTAssertEqual(try Data(contentsOf: file), original, "undoing goes back to before the first edit")
        XCTAssertEqual(try song(reopened, "a").title, "Old \(folder)")
        XCTAssertFalse(reopened.isEdited(edited))

        edit = Edit(try song(reopened, "b"))
        edit.title = "Fixed \(folder)"
        await reopened.edit(try song(reopened, "b"), edit)
        XCTAssertEqual(try Data(contentsOf: broken), cut, "a file that can't be written is left alone")
        XCTAssertEqual(try song(reopened, "b").title, edit.title)
        XCTAssertNotNil(reopened.notice)
    }

    @MainActor func testExportsWhatIsOnlyOnThePhone() async throws {
        let name = "Test-\(UUID().uuidString)"
        let folder = Storage.imports.appending(path: name)
        let saved = [Storage.library, Storage.playlists, Storage.history].map { ($0, try? Data(contentsOf: $0)) }
        defer {
            for (file, data) in saved { try? data?.write(to: file) ?? FileManager.default.removeItem(at: file) }
            try? FileManager.default.removeItem(at: folder)
            Server.forget()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func song(_ title: String, bits: Int = 16) -> Data { flac(rate: 44100, bits: bits, samples: 44100, tags: ["TITLE=\(title) \(name)", "ARTIST=A", "ALBUM=B", "TRACKNUMBER=1"]) }
        try song("Only here").write(to: folder.appending(path: "only.flac"))
        try song("On both").write(to: folder.appending(path: "both.flac"))
        try song("Better here", bits: 24).write(to: folder.appending(path: "better.flac"))
        var remote = [track("s1", title: "On both \(name)"), track("s2", title: "Better here \(name)"), track("s3", title: "Server \(name)")]
        for index in remote.indices { (remote[index].bitDepth, remote[index].sampleRate) = (16, 44100) }
        try JSONEncoder().encode(remote).write(to: Storage.library)
        try JSONEncoder().encode([Played(track: remote[2], start: Date(timeIntervalSince1970: 0))]).write(to: Storage.history)
        try Server(url: URL(string: "https://secret-host.example")!, user: "secret-user", password: "secret-word").save()

        let library = Library()
        await library.rescan()
        let only = "import:\(name)/only.flac"
        library.playlists.create("Mix/1", library.tracks.filter { [only, "s3"].contains($0.id) })
        let exported = try await library.export()
        defer { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
        let files = Set(FileManager.default.enumerator(atPath: exported.path)!.allObjects.compactMap { $0 as? String })
        XCTAssertTrue(files.isSuperset(of: ["Songs/\(name)/only.flac", "Songs/\(name)/better.flac", "Peebify.json"]))
        XCTAssertFalse(files.contains("Songs/\(name)/both.flac"), "the server has it")
        XCTAssertEqual(try Data(contentsOf: exported.appending(path: "Songs/\(name)/only.flac")), song("Only here"))

        let inside = folder.appending(path: "Peebify export"), count = library.tracks.count
        try FileManager.default.copyItem(at: exported, to: inside)
        await library.rescan()
        XCTAssertEqual(library.tracks.count, count, "an export saved in the app's own folder is listed again")
        XCTAssertTrue(library.duplicates.allSatisfy { $0.copy.importedPath?.contains("Peebify export") != true })
        let again = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: again) }
        XCTAssertGreaterThanOrEqual(try Importer.copy([exported], to: again), 2, "its songs can be imported again")

        let list = try XCTUnwrap(files.first { $0.hasSuffix("Mix_1.m3u8") })
        let text = try String(contentsOf: exported.appending(path: list), encoding: .utf8)
        XCTAssertTrue(text.contains("#EXTINF:1,A - Only here \(name)\n../Songs/\(name)/only.flac\n"), text)
        XCTAssertTrue(text.contains("# On your server: A - Server \(name)\n"), text)

        let json = try String(contentsOf: exported.appending(path: "Peebify.json"), encoding: .utf8)
        XCTAssertTrue(json.contains("1970-01-01T00:00:00Z"))
        for file in files where !file.hasSuffix(".flac") {
            let text = (try? String(contentsOf: exported.appending(path: file), encoding: .utf8)) ?? ""
            for secret in ["secret-host", "secret-user", "secret-word"] { XCTAssertFalse(text.contains(secret), "\(file) has \(secret)") }
        }
    }

    @MainActor func testAnExportCanBeImported() async throws {
        let name = "Test-\(UUID().uuidString)", folder = Storage.imports.appending(path: name)
        let files = [Storage.library, Storage.playlists, Storage.history, Storage.plays, Storage.edits]
        let saved = files.map { ($0, try? Data(contentsOf: $0)) }, favorites = UserDefaults.standard.data(forKey: "favorites")
        func clear() {
            for file in files + [folder] { try? FileManager.default.removeItem(at: file) }
            for key in ["favorites", "outbox"] { UserDefaults.standard.removeObject(forKey: key) }
            // With a login left by another test, plays would also wait to be sent.
            Server.forget()
        }
        defer {
            clear()
            for (file, data) in saved { try? data?.write(to: file) }
            UserDefaults.standard.set(favorites, forKey: "favorites")
        }
        clear()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try flac(rate: 44100, bits: 16, samples: 44100, tags: ["TITLE=Only \(name)", "ARTIST=A", "ALBUM=B", "TRACKNUMBER=1"]).write(to: folder.appending(path: "only.flac"))
        try FileManager.default.copyItem(at: noise(rate: 44100), to: folder.appending(path: "raw.wav"))
        let remote = track("s1", title: "Server \(name)")
        try JSONEncoder().encode([remote]).write(to: Storage.library)

        let first = Library()
        await first.rescan()
        let only = "import:\(name)/only.flac", raw = "import:\(name)/raw.wav"
        func song(_ library: Library, _ id: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.id == id }) }
        var edit = Edit(try song(first, raw))
        (edit.title, edit.artist) = ("Corrected", "Someone")
        await first.edit(try song(first, raw), edit, cover: Data([1, 2]))
        let list = first.playlists.create("Mix \(name)", [try song(first, only), remote, try song(first, raw)])
        first.playlists.edit(list) { $0.comment = "Text" }
        first.setCover(list, Data([3]))
        first.toggleFavorite(try song(first, only))
        first.played(try song(first, only), since: Date(timeIntervalSince1970: 1000.5))
        first.played(remote, since: Date(timeIntervalSince1970: 2000))
        let exported = try await first.export()
        defer { try? FileManager.default.removeItem(at: exported.deletingLastPathComponent()) }
        XCTAssertTrue(Export.isIn(exported))
        XCTAssertFalse(Export.isIn(folder))

        clear()
        try JSONEncoder().encode([remote]).write(to: Storage.library)
        let second = Library()
        await second.rescan()
        XCTAssertFalse(second.tracks.contains { $0.id == only })
        for _ in 0..<2 {
            await second.restore(from: exported)
            XCTAssertNil(second.notice)
            XCTAssertEqual(try song(second, only).title, "Only \(name)")
            XCTAssertEqual([try song(second, raw).title, try song(second, raw).artist], ["Corrected", "Someone"])
            XCTAssertEqual(try Data(contentsOf: Storage.artworkFile(try XCTUnwrap(song(second, raw).coverID))), Data([1, 2]))
            let lists = second.playlists.all.filter { $0.name == "Mix \(name)" }
            XCTAssertEqual(lists.map(\.songs), [[only, "s1", raw]])
            XCTAssertEqual(lists.first?.comment, "Text")
            XCTAssertEqual(try Data(contentsOf: Storage.artworkFile(try XCTUnwrap(lists.first?.shownCover))), Data([3]))
            XCTAssertTrue(second.favorites.contains(only))
            XCTAssertEqual(second.history.map(\.track.id), ["s1", only])
            XCTAssertEqual(second.tracks(in: .mostPlayed).map(\.id), [only])
        }

        // What changed since stays, and what is missing comes back in its place.
        let there = try XCTUnwrap(second.playlists.all.first { $0.name == "Mix \(name)" }).id
        second.playlists.edit(there) { $0.songs = ["s1", "import:new"] }
        await second.restore(from: exported)
        XCTAssertEqual(second.playlists[there]?.songs, [only, "s1", raw, "import:new"])

        try Data("[]".utf8).write(to: Storage.library)
        let offline = Library()
        await offline.rescan()
        await offline.restore(from: exported)
        XCTAssertEqual(offline.notice?.title, "Imported, but 1 song wasn't found")
    }

    func testAnExportFromAStrangerStaysInItsPlace() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Covers"), withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appending(path: "secret.jpg"))
        try Data([2]).write(to: folder.appending(path: "Covers/edit-0a.jpg"))
        XCTAssertNil(Export.cover("../secret", in: folder))
        XCTAssertEqual(Export.cover("edit-0a", in: folder), Data([2]))
        let old = #"{"playlists":[{"name":"P","songs":[]}],"history":[],"playCounts":[],"favorites":[],"corrections":[]}"#
        try Data(old.utf8).write(to: folder.appending(path: Export.file))
        XCTAssertEqual(try Export.read(from: folder).playlists.map(\.name), ["P"], "made by 0.7.0")
    }

    @MainActor func testTheBetterCopyPlays() async throws {
        let name = "Test-\(UUID().uuidString)"
        let imported = Storage.imports.appending(path: name + ".flac"), downloaded = Storage.downloads.appending(path: name + ".flac")
        let saved = try? Data(contentsOf: Storage.library)
        defer {
            try? saved?.write(to: Storage.library) ?? FileManager.default.removeItem(at: Storage.library)
            for file in [imported, downloaded] { try? FileManager.default.removeItem(at: file) }
        }
        func open(serverBits: Int, isDownloaded: Bool) async throws -> (library: Library, song: Track) {
            try flac(rate: 44100, bits: 16, samples: 44100, tags: ["TITLE=\(name)", "ARTIST=A", "ALBUM=B", "TRACKNUMBER=1"]).write(to: imported)
            var song = track(name, title: name)
            (song.bitDepth, song.sampleRate, song.bitRate) = (serverBits, 44100, 900)
            try JSONEncoder().encode([song]).write(to: Storage.library)
            if isDownloaded { try Data([1]).write(to: downloaded) } else { try? FileManager.default.removeItem(at: downloaded) }
            let library = Library()
            await library.rescan()
            XCTAssertEqual(library.tracks.filter { $0.title == name }.map(\.id), [name])
            return (library, song)
        }
        var (library, song) = try await open(serverBits: 24, isDownloaded: false)
        XCTAssertEqual(library.localFile(song), imported, "a copy on the phone beats streaming")
        XCTAssertEqual(library.asPlayed(song).bitDepth, 16)
        XCTAssertTrue(library.needsDownload(song))

        for bits in [16, 8] {
            (library, song) = try await open(serverBits: bits, isDownloaded: true)
            XCTAssertEqual(library.localFile(song), imported)
            XCTAssertFalse(library.needsDownload(song))
        }

        (library, song) = try await open(serverBits: 24, isDownloaded: true)
        XCTAssertEqual(library.localFile(song), downloaded)
        XCTAssertEqual(library.importedFile(song), imported, "editing and sharing are about the import")
        XCTAssertEqual(library.asPlayed(song).bitDepth, 24)
        XCTAssertFalse(library.needsDownload(song))
        library.deleteFromPhone(song)
        XCTAssertFalse([imported, downloaded].contains { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })

        var (mp3, other) = (track("1"), track("2"))
        (mp3.bitRate, other.bitRate) = (320, 315)
        XCTAssertFalse(mp3.isBetter(than: other))
        other.bitRate = 128
        XCTAssertTrue(mp3.isBetter(than: other))
        other.bitDepth = 16
        XCTAssertFalse(mp3.isBetter(than: other))
        XCTAssertTrue(other.isBetter(than: mp3))
    }

    func testClearsOnlyItsOwnTemporaryFiles() throws {
        let other = FileManager.default.temporaryDirectory.appending(path: "Other-\(UUID().uuidString)")
        let files = [Storage.temporary("flac"), FileManager.default.temporaryDirectory.appending(path: "CFNetworkDownload_\(UUID().uuidString).tmp"), other]
        for file in files { try Data([1]).write(to: file) }
        defer { try? FileManager.default.removeItem(at: other) }
        Storage.clearTemporary()
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }, [false, false, true])
    }

    func testFilters() {
        func track(_ bits: Int, _ rate: Int, _ genres: [String]? = nil, days: Double? = nil) -> Track {
            Track(id: "t", title: "", artist: "", album: "", albumArtist: "", albumID: "", format: "", bitDepth: bits, sampleRate: rate,
                  created: days.map { Date.now.addingTimeInterval(-$0 * 86400) }, genres: genres)
        }
        let cd = track(16, 44100, ["Jazz", "Pop"], days: 3), hiRes = track(24, 48000, days: 20), high = track(16, 96000), mp3 = track(0, 44100)
        func matching(_ change: (inout Filter) -> Void, isLocal: Bool = true) -> [Bool] {
            var filter = Filter()
            change(&filter)
            return [cd, hiRes, high, mp3].map { filter.matches($0, isLocal: isLocal) }
        }
        XCTAssertEqual(matching { _ in }, [true, true, true, true])
        XCTAssertEqual(matching { $0.quality = .lossless }, [true, true, true, false])
        XCTAssertEqual(matching { $0.quality = .hiRes }, [false, true, true, false])
        XCTAssertEqual(matching { $0.quality = .lossy }, [false, false, false, true])
        XCTAssertEqual(matching { $0.genres = ["Pop", "Rock"] }, [true, false, false, false])
        XCTAssertEqual(matching { $0.added = .week }, [true, false, false, false])
        XCTAssertEqual(matching { $0.added = .month }, [true, true, false, false])
        XCTAssertEqual(matching({ $0.place = .server }, isLocal: false), [true, true, true, true])
        XCTAssertEqual(matching({ $0.place = .phone }, isLocal: false), [false, false, false, false])
        XCTAssertEqual(matching { $0.quality = .hiRes; $0.genres = ["Jazz"] }, [false, false, false, false])
        XCTAssertEqual(Track.genres("Rock; Pop/R&B, "), ["Rock", "Pop", "R&B"])
    }

    func testMixes() {
        let now = Date.now
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400) }
        let tracks = ["old", "new", "loved", "dusty"].enumerated().map { index, id in
            Track(id: id, title: id, artist: "", album: "", albumArtist: "", albumID: "", format: "", created: ago(Double(10 - index)))
        }
        var plays = PlayCounts()
        for day in [1, 5, 100, 200] { plays.add("loved", at: ago(Double(day))) }
        for day in [300, 100, 200] { plays.add("dusty", at: ago(Double(day))) }
        XCTAssertEqual(plays.songs["dusty"], Plays(count: 3, last: ago(100)))
        func ids(_ mix: Mix) -> [String] { mix.tracks(from: tracks, plays: plays.songs, now: now).map(\.id) }
        XCTAssertEqual(ids(.mostPlayed), ["loved", "dusty"])
        XCTAssertEqual(ids(.forgotten), ["dusty"])
        XCTAssertEqual(ids(.neverPlayed), ["new", "old"])
    }

    func testDecodesPlaysAndGenres() throws {
        let json = #"{"id": "1", "title": "S", "playCount": 2, "played": "2026-12-26T23:26:25.558+05:30", "genres": [{"name": "Jazz"}]}"#
        let song = try JSONDecoder.subsonic.decode(Server.Reply.Song.self, from: Data(json.utf8))
        XCTAssertEqual(song.plays, Plays(count: 2, last: try Date("2026-12-26T17:56:25Z", strategy: .iso8601)))
        XCTAssertEqual(song.asTrack.genres, ["Jazz"])
    }
}
