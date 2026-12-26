import AVFoundation
import CryptoKit
import Foundation

enum Importer {
    static let extensions: Set = ["flac", "mp3", "m4a", "aac", "alac", "wav", "aif", "aiff", "caf", "opus", "ogg"]

    static func copy(_ sources: [URL], to root: URL = Storage.imports) throws -> Int {
        var added = 0
        for source in sources {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let parent = source.deletingLastPathComponent().path(percentEncoded: false)
            for file in audioFiles(under: source) {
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
        return added
    }

    // shortcut: every launch reads every imported file's header again, cache by modification date past a few thousand files
    static func scan(_ root: URL = Storage.imports) async -> [Track] {
        var tracks: [Track] = []
        for file in audioFiles(under: root) {
            let path = String(file.resolvingSymlinksInPath().path(percentEncoded: false)
                .trimmingPrefix(root.resolvingSymlinksInPath().path(percentEncoded: false)))
            tracks.append(await read(file, path: path))
        }
        return tracks
    }

    private static func audioFiles(under url: URL) -> [URL] {
        guard url.hasDirectoryPath else { return extensions.contains(url.pathExtension.lowercased()) ? [url] : [] }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return (files?.allObjects as? [URL] ?? []).filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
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
        track.album = tags["ALBUM"] ?? track.album
        track.albumArtist = tags["ALBUMARTIST"] ?? tags["ALBUM_ARTIST"] ?? ""
        track.number = tags["TRACKNUMBER"].flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        track.disc = tags["DISCNUMBER"].flatMap { Int($0.prefix { $0.isNumber }) } ?? 1
        track.genres = Track.genres(tags["GENRE"])
        track.year = Track.year(tags["DATE"] ?? tags["YEAR"])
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
