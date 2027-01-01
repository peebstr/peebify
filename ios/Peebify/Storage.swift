import CryptoKit
import UIKit

enum Storage {
    static let imports = URL.documentsDirectory
    static let downloads = folder("Downloads")
    static let artwork = folder("Artwork")
    static let lyrics = folder("Lyrics")
    static let artists = folder("Artists")
    static let incoming = folder("Incoming")
    static let queue = URL.applicationSupportDirectory.appending(path: "queue.json")
    static let history = URL.applicationSupportDirectory.appending(path: "history.json")
    static let soulseek = URL.applicationSupportDirectory.appending(path: "soulseek.json")
    static let plays = URL.applicationSupportDirectory.appending(path: "plays.json")
    static let playlists = URL.applicationSupportDirectory.appending(path: "playlists.json")
    static let edits = URL.applicationSupportDirectory.appending(path: "edits.json")
    static let known = URL.applicationSupportDirectory.appending(path: "imported.json")
    static let osu = URL.applicationSupportDirectory.appending(path: "osu.json")
    static let library = URL.applicationSupportDirectory.appending(path: "library.json")

    static func original(_ path: String) -> URL {
        let name = SHA256.hash(data: Data(path.utf8)).hex
        return URL.applicationSupportDirectory.appending(path: "Originals/" + name)
    }

    static func temporary(_ type: String) -> URL { FileManager.default.temporaryDirectory.appending(path: "Peebify-\(UUID().uuidString).\(type)") }

    /// What's left if iOS closed the app in the middle of something. URLSession names its unfinished files itself.
    static func clearTemporary(_ names: [String] = ["Peebify-", "CFNetworkDownload_"]) {
        for file in (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        where names.contains(where: file.lastPathComponent.hasPrefix) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Subsonic puts a login token in every address, and iOS would keep the addresses on disk.
    static func stopCaching() {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        let folder = URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "")
        for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    private static func folder(_ name: String) -> URL {
        var url = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    /// The next save would overwrite a file that can't be read, so it's moved to where the Files app shows it.
    static func load<Value: Decodable>(_ type: Value.Type, from file: URL, name: String) -> (value: Value?, problem: String?) {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return (nil, nil) }
        do { return (try JSONDecoder().decode(type, from: Data(contentsOf: file)), nil) } catch {
            let kept = "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(Int(Date.now.timeIntervalSince1970)).json"
            do { try FileManager.default.moveItem(at: file, to: imports.appending(path: kept)) }
            catch { return (nil, "Your \(name) couldn't be read, and the file couldn't be set aside: \(error.localizedDescription)") }
            return (nil, "Your \(name) couldn't be read. The file is kept as \(kept) in Peebify's folder in the Files app.")
        }
    }

    static func artworkFile(_ coverID: String) -> URL {
        artwork.appending(path: coverID.replacing("/", with: "_"))
    }
}

extension Storage {
    struct Usage {
        struct Song: Identifiable {
            let track: Track
            let size: Int
            var id: String { track.id }
        }
        var imported = 0, downloaded = 0, covers = 0, unfinished = 0, free = 0
        var songs: [Song] = []
    }

    @concurrent static func usage(_ files: [(Track, URL)]) async -> Usage {
        func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        func total(_ folder: URL) -> Int {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            return (files?.allObjects as? [URL] ?? []).reduce(0) { $0 + size($1) }
        }
        let free = try? imports.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return Usage(
            imported: total(imports), downloaded: total(downloads), covers: total(artwork), unfinished: total(incoming), free: Int(free ?? 0),
            songs: files.map { .init(track: $0, size: size($1)) }.sorted { $0.size > $1.size }
        )
    }

    static func clearIncoming() {
        for file in (try? FileManager.default.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension UIImage {
    @concurrent nonisolated static func cover(from photo: Data) async -> Data? {
        guard let image = UIImage(data: photo) else { return nil }
        let side = min(image.size.width, image.size.height), scale = min(1000, side) / side
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        return UIGraphicsImageRenderer(size: CGSize(width: side * scale, height: side * scale), format: format).jpegData(withCompressionQuality: 0.9) { _ in
            image.draw(in: CGRect(
                x: (side - image.size.width) / 2 * scale, y: (side - image.size.height) / 2 * scale,
                width: image.size.width * scale, height: image.size.height * scale
            ))
        }
    }
}

@MainActor
enum Artwork {
    private static let cache = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 100_000_000
        return cache
    }()
    private static var loading: [String: Task<Data?, Never>] = [:]

    static func ready(_ coverID: String?, points: CGFloat) -> UIImage? {
        coverID.flatMap { cache.object(forKey: "\($0)@\(Int(points))" as NSString) }
    }

    static func image(_ coverID: String?, points: CGFloat, server: Server?) async -> UIImage? {
        guard let coverID else { return nil }
        let key = "\(coverID)@\(Int(points))" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let data = await data(coverID, server: server), let full = UIImage(data: data) else { return nil }
        let pixels = points * 3
        let scale = min(1, pixels / max(full.size.width, full.size.height, 1))
        let size = CGSize(width: full.size.width * scale, height: full.size.height * scale)
        guard let image = await full.byPreparingThumbnail(ofSize: size) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(size.width * size.height) * 4)
        return image
    }

    @discardableResult
    static func data(_ coverID: String, server: Server?) async -> Data? {
        if let running = loading[coverID] { return await running.value }
        let task = Task.detached { () -> Data? in
            let file = Storage.artworkFile(coverID)
            if let saved = try? Data(contentsOf: file) { return saved }
            guard let data = try? await server?.cover(coverID) else { return nil }
            try? data.write(to: file, options: .atomic)
            return data
        }
        loading[coverID] = task
        defer { loading[coverID] = nil }
        return await task.value
    }
}

extension Sequence<UInt8> {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
