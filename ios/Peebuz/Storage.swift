import UIKit

enum Storage {
    static let imports = URL.documentsDirectory
    static let downloads = folder("Downloads")
    static let artwork = folder("Artwork")
    static let lyrics = folder("Lyrics")
    static let incoming = folder("Incoming")
    static let queue = URL.applicationSupportDirectory.appending(path: "queue.json")
    static let history = URL.applicationSupportDirectory.appending(path: "history.json")
    static let soulseek = URL.applicationSupportDirectory.appending(path: "soulseek.json")
    static let library = URL.applicationSupportDirectory.appending(path: "library.json")

    private static func folder(_ name: String) -> URL {
        var url = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    static func artworkFile(_ coverID: String) -> URL {
        artwork.appending(path: coverID.replacing("/", with: "_"))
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
