import SwiftUI

struct Export: Codable, Sendable {
    struct Song: Codable, Sendable {
        let title, artist, album: String
        let disc, number: Int
        let seconds: Double
        var file: String?

        init(_ track: Track, file: String?) {
            (title, artist, album) = (track.title, track.artist, track.album)
            (disc, number, seconds, self.file) = (track.disc, track.number, track.duration, file)
        }
    }

    struct List: Codable, Sendable { let name: String, comment: String?, songs: [Song], cover: String? }
    struct Play: Codable, Sendable { let song: Song, start: Date }
    struct Count: Codable, Sendable { let song: Song, plays: Int, last: Date? }
    struct Correction: Codable, Sendable { let file, title, artist, album, albumArtist: String, disc, number: Int, cover: String? }

    static let file = "Peebify.json"

    var playlists: [List] = []
    var history: [Play] = []
    var playCounts: [Count] = []
    var favorites: [Song] = []
    var corrections: [Correction] = []

    static func isIn(_ folder: URL) -> Bool {
        let isOpen = folder.startAccessingSecurityScopedResource()
        defer { if isOpen { folder.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: folder.appending(path: file).path(percentEncoded: false))
    }

    static func read(from folder: URL) throws -> Export {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Export.self, from: Data(contentsOf: folder.appending(path: file)))
    }

    /// The file could be from anyone, and a cover's name becomes a path.
    static func cover(_ id: String?, in folder: URL) -> Data? {
        guard let id, id.wholeMatch(of: /[a-z]+-[0-9a-f]+/) != nil else { return nil }
        return try? Data(contentsOf: folder.appending(path: "Covers/\(id).jpg"))
    }

    /// The songs are links, so exporting many of them needs no room for a second copy.
    @concurrent func write(songs: [String], covers: [String], named name: String, from root: URL = Storage.imports) async throws -> URL {
        let manager = FileManager.default
        let folder = Storage.temporary("export").appending(path: name, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for path in songs {
            let target = folder.appending(path: "Songs/" + path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.linkItem(at: root.appending(path: path), to: target)
        }
        for id in covers {
            try manager.createDirectory(at: folder.appending(path: "Covers"), withIntermediateDirectories: true)
            try? manager.copyItem(at: Storage.artworkFile(id), to: folder.appending(path: "Covers/\(id).jpg"))
        }
        if !playlists.isEmpty { try manager.createDirectory(at: folder.appending(path: "Playlists"), withIntermediateDirectories: true) }
        for (number, list) in playlists.enumerated() {
            let file = folder.appending(path: "Playlists/\(number + 1) \(list.name.replacing(/[\/:\\]/, with: "_").prefix(60)).m3u8")
            try Data(Self.m3u(list).utf8).write(to: file)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: folder.appending(path: Self.file))
        return folder
    }

    static func m3u(_ list: List) -> String {
        func line(_ text: String) -> String { text.split(whereSeparator: \.isNewline).joined(separator: " ") }
        return (["#EXTM3U", "#PLAYLIST:" + line(list.name)] + list.songs.flatMap { song in
            let name = line("\(song.artist) - \(song.title)")
            return song.file.map { ["#EXTINF:\(Int(song.seconds.rounded())),\(name)", "../Songs/" + $0] } ?? ["# On your server: " + name]
        }).joined(separator: "\n") + "\n"
    }
}

struct ExportButton: View {
    @Environment(Library.self) private var library
    @State private var folder: URL?
    @State private var isPreparing = false
    @State private var isSaving = false

    var body: some View {
        Button(isPreparing ? "Preparing…" : "Export songs and data") {
            isPreparing = true
            Task {
                defer { isPreparing = false }
                do { (folder, isSaving) = (try await library.export(), true) } catch { library.notice = Notice("Couldn't export", error) }
            }
        }
        .disabled(isPreparing).tint(.blue)
        .fileMover(isPresented: $isSaving, file: folder) { result in
            clear()
            switch result {
            case .success: library.say("Exported")
            case .failure(let error): library.notice = Notice("Couldn't export", error)
            }
        } onCancellation: { clear() }
    }

    private func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        folder = nil
    }
}
