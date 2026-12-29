import AVFoundation
import CryptoKit
import Foundation

enum Importer {
    static let extensions: Set = ["flac", "mp3", "m4a", "aac", "alac", "wav", "aif", "aiff", "caf", "opus", "ogg"]

    static func copy(_ sources: [URL], to root: URL = Storage.imports, progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }) throws -> Int {
        let scoped = sources.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        let found = sources.map { ($0.deletingLastPathComponent().path(percentEncoded: false), Array(audioFiles(under: $0))) }
        let total = found.reduce(0) { $0 + $1.1.count }
        var (added, done) = (0, 0)
        for (parent, files) in found {
            for file in files {
                progress(done, total)
                done += 1
                let relative = file.path(percentEncoded: false).trimmingPrefix(parent)
                var target = root.appending(path: String(relative))
                if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                    if FileManager.default.contentsEqual(
                        atPath: file.path(percentEncoded: false), andPath: target.path(percentEncoded: false)
                    ) { continue }
                    target = target.deletingPathExtension()
                        .appendingPathExtension(UUID().uuidString.prefix(8) + "." + file.pathExtension)
                }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: file, to: target)
                added += 1
            }
        }
        progress(total, total)
        return added
    }

    struct Known: Codable, Equatable {
        let track: Track
        let size: Int
        let modified: Date
    }

    /// Raise the number when tracks save something new, so every file is read again.
    struct Index: Codable {
        static let current = 3
        var version = Self.current
        var files: [String: Known]
    }

    static func saved() -> [String: Known] {
        guard let data = try? Data(contentsOf: Storage.known), let index = try? JSONDecoder().decode(Index.self, from: data),
              index.version == Index.current else { return [:] }
        return index.files
    }

    static func scan(_ root: URL = Storage.imports, known: [String: Known] = [:]) async -> [String: Known] {
        var found: [String: Known] = [:]
        let base = root.resolvingSymlinksInPath().path(percentEncoded: false)
        for file in audioFiles(under: root, skippingExports: true) {
            let path = String(file.resolvingSymlinksInPath().path(percentEncoded: false).trimmingPrefix(base))
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let (size, modified) = (values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
            if let old = known[path], old.size == size, abs(old.modified.timeIntervalSince(modified)) < 0.01, hasCover(old.track) {
                found[path] = old
            } else {
                found[path] = Known(track: await read(file, path: path), size: size, modified: modified)
            }
        }
        return found
    }

    private static func hasCover(_ track: Track) -> Bool {
        track.coverID.map { FileManager.default.fileExists(atPath: Storage.artworkFile($0).path(percentEncoded: false)) } ?? true
    }

    private static func audioFiles(under url: URL, skippingExports: Bool = false) -> [URL] {
        guard url.hasDirectoryPath else { return extensions.contains(url.pathExtension.lowercased()) ? [url] : [] }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var found: [URL] = []
        while let file = files?.nextObject() as? URL {
            // iOS suggests this folder for an export, and its songs would all be listed twice.
            if skippingExports, file.hasDirectoryPath, FileManager.default.fileExists(atPath: file.appending(path: Export.file).path(percentEncoded: false)) {
                files?.skipDescendants()
            } else if extensions.contains(file.pathExtension.lowercased()) { found.append(file) }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func read(_ file: URL, path: String) async -> Track {
        var track = Track(
            id: "import:" + path, title: file.deletingPathExtension().lastPathComponent, artist: "Unknown Artist",
            album: "Imported", albumArtist: "", albumID: "", format: file.pathExtension.uppercased(), importedPath: path
        )
        track.created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
        let picture = if let flac = FLACFile(url: file) { fill(&track, from: flac) } else { await fill(&track, from: file) }
        if track.albumArtist.isEmpty { track.albumArtist = track.artist }
        track.albumID = Track.importedAlbumID(artist: track.albumArtist, album: track.album)
        if track.duration > 0, track.bitRate == 0, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            track.bitRate = Int(Double(size) * 8 / track.duration / 1000)
        }
        if let picture {
            let id = "import-" + SHA256.hash(data: picture).prefix(12).map { String(format: "%02x", $0) }.joined()
            let target = Storage.artworkFile(id)
            if !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                try? picture.write(to: target, options: .atomic)
            }
            track.coverID = id
        }
        return track
    }

    private static func fill(_ track: inout Track, from flac: FLACFile) -> Data? {
        let tags = flac.tags
        track.title = tags["TITLE"] ?? track.title
        track.artist = tags["ARTIST"] ?? track.artist
        track.artists = flac.artists.isEmpty ? nil : flac.artists
        track.album = tags["ALBUM"] ?? track.album
        track.albumArtist = tags["ALBUMARTIST"] ?? tags["ALBUM_ARTIST"] ?? ""
        track.number = tags["TRACKNUMBER"].flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        track.disc = tags["DISCNUMBER"].flatMap { Int($0.prefix { $0.isNumber }) } ?? 1
        track.genres = Track.genres(tags["GENRE"])
        track.year = ["ORIGINALDATE", "ORIGINALYEAR", "DATE", "YEAR"].lazy.compactMap { Track.year(tags[$0]) }.first
        track.duration = flac.duration
        track.sampleRate = flac.sampleRate
        track.bitDepth = flac.bitDepth
        return flac.picture
    }

    private static func fill(_ track: inout Track, from file: URL) async -> Data? {
        let asset = AVURLAsset(url: file)
        track.duration = (try? await asset.load(.duration).seconds).flatMap { $0.isFinite ? $0 : nil } ?? 0
        if let format = try? await asset.loadTracks(withMediaType: .audio).first?.load(.formatDescriptions).first?.audioStreamBasicDescription {
            track.sampleRate = Int(format.mSampleRate)
            track.bitDepth = Int(format.mBitsPerChannel)
            if format.mFormatID == kAudioFormatAppleLossless {
                track.format = "ALAC"
                track.bitDepth = [1: 16, 2: 20, 3: 24, 4: 32][format.mFormatFlags] ?? 0
            }
        }
        let details = (try? await asset.load(.metadata)) ?? []
        for name in [AVMetadataIdentifier.id3MetadataContentType, .iTunesMetadataUserGenre] where track.genres == nil {
            track.genres = Track.genres(try? await AVMetadataItem.metadataItems(from: details, filteredByIdentifier: name).first?.load(.stringValue))
        }
        for name in [AVMetadataIdentifier.id3MetadataRecordingTime, .id3MetadataYear, .iTunesMetadataReleaseDate] where track.year == nil {
            track.year = Track.year(try? await AVMetadataItem.metadataItems(from: details, filteredByIdentifier: name).first?.load(.stringValue))
        }
        var picture: Data?
        for item in (try? await asset.load(.commonMetadata)) ?? [] {
            switch item.commonKey {
            case .commonKeyTitle: track.title = (try? await item.load(.stringValue)) ?? track.title
            case .commonKeyArtist: track.artist = (try? await item.load(.stringValue)) ?? track.artist
            case .commonKeyAlbumName: track.album = (try? await item.load(.stringValue)) ?? track.album
            case .commonKeyArtwork: picture = try? await item.load(.dataValue)
            default: break
            }
        }
        return picture
    }
}
