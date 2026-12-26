import AVFoundation
import MediaPlayer
import XCTest
@testable import Peebuz

final class PeebuzTests: XCTestCase {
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
        let data = flac(rate: 96000, bits: 24, samples: 96000 * 90, tags: ["title=Gece", "ARTIST=A", "ARTIST=B"], picture: [1, 2, 3])
        let file = try XCTUnwrap(FLACFile(data: data))
        XCTAssertEqual(file.sampleRate, 96000)
        XCTAssertEqual(file.bitDepth, 24)
        XCTAssertEqual(file.duration, 90)
        XCTAssertEqual(file.tags["TITLE"], "Gece")
        XCTAssertEqual(file.tags["ARTIST"], "A, B")
        XCTAssertEqual(file.picture, Data([1, 2, 3]))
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
        {"subsonic-response":{"status":"ok","searchResult3":{"song":[{"id":"x","title":"T","artist":"A","displayAlbumArtist":"AA",
        "album":"B","albumId":"b","suffix":"flac","track":3,"duration":200,"bitDepth":24,"samplingRate":96000,"bitRate":2900,
        "coverArt":"mf-x","created":"2026-12-26T12:05:34.757123456+05:30"}]}}}
        """
        let song = try XCTUnwrap(JSONDecoder.subsonic.decode(Server.Reply.self, from: Data(json.utf8)).body.searchResult3?.song?.first)
        XCTAssertEqual(song.asTrack.quality, "FLAC · 24-bit · 96 kHz")
        XCTAssertEqual(song.asTrack.albumArtist, "AA")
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

        XCTAssertEqual(try Importer.copy([album], to: root), 1)
        XCTAssertEqual(try Importer.copy([album], to: root), 0)
        let tracks = await Importer.scan(root)
        XCTAssertEqual(tracks.map(\.title), ["One"])
        XCTAssertEqual(tracks.first?.number, 1)
        XCTAssertEqual(tracks.first?.importedPath, "Album/1.flac")
    }

    func testReadsLRC() {
        let lyrics = Lyrics(text: "[ar:A]\r\n[offset:500]\n[00:12.50]<00:12.50>One <00:13.00>two\n[00:05.0][01:05]Chorus\n[00:20.123]\n")
        XCTAssertEqual(lyrics.lines, [
            .init(time: 4.5, text: "Chorus"), .init(time: 12, text: "One two"), .init(time: 19.623, text: ""), .init(time: 64.5, text: "Chorus"),
        ])
        XCTAssertNil(lyrics.index(at: 4))
        XCTAssertEqual(lyrics.index(at: 12), 1)
        XCTAssertEqual(lyrics.index(at: 500), 3)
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

    func testDecodesServerLyrics() throws {
        let json = """
        {"subsonic-response":{"status":"ok","lyricsList":{"structuredLyrics":[{"lang":"eng","synced":true,"offset":-100,
        "line":[{"start":0,"value":"a"},{"start":2000,"value":"b"}]}]}}}
        """
        let text = try JSONDecoder.subsonic.decode(Server.Reply.self, from: Data(json.utf8)).body.lyricsList?.structuredLyrics?.first
        XCTAssertEqual(text?.asLyrics?.lines, [.init(time: 0.1, text: "a"), .init(time: 2.1, text: "b")])
    }

    func testSpokenFiller() {
        XCTAssertEqual(Library.meaningful("some music from Peebuz"), "")
        XCTAssertEqual(Library.meaningful("Karma Police by Radiohead"), "Karma Police Radiohead")
    }

    func testServerFavoritesKeepUnsentChangesAndImports() {
        let outbox = Outbox(favorites: ["added": true, "removed": false])
        XCTAssertEqual(
            outbox.merged(server: ["kept", "removed"], local: ["added", "gone", "import:a.flac"]),
            ["kept", "added", "import:a.flac"]
        )
    }

    func testCountsAsPlayed() {
        XCTAssertEqual(Player.countsAsPlayed(200), 100)
        XCTAssertEqual(Player.countsAsPlayed(3600), 240)
        XCTAssertEqual(Player.countsAsPlayed(0), 240)
    }

    func testHistorySkipsTheSameSongTwiceInARow() {
        var history: [Played] = []
        for id in ["1", "1", "2", "1"] { history = Played.adding(track(id), at: .now, to: history) }
        XCTAssertEqual(history.map(\.track.id), ["1", "2", "1"])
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
}
