import Foundation

/// Folders another user shares. Files are only read when a folder is opened, since some people share hundreds of thousands.
final class Catalog: Hashable, Sendable {
    private struct Entry { let path: String, files: Data, count: Int }

    let user: String
    private let entries: [String: Entry]
    private let children: [String: [String]]

    /// Reads an unpacked list: the number of folders, then each folder with its files.
    init(user: String, _ data: inout Unpacker) throws {
        var entries: [String: Entry] = [:]
        var children: [String: Set<String>] = [:]
        for _ in 0..<(try data.u32()) {
            let path = try data.string()
            let count = Int(try data.u32())
            let files = data.rest
            for _ in 0..<count { try Find.skip(&data) }
            let parts = path.split(separator: "\\")
            guard !parts.isEmpty, parts.count <= 64 else { continue }
            var key = parts.joined(separator: "\\")
            entries[key] = Entry(path: path, files: files, count: count)
            for length in (0..<parts.count).reversed() {
                let parent = parts.prefix(length).joined(separator: "\\")
                guard children[parent, default: []].insert(key).inserted else { break }
                key = parent
            }
        }
        self.user = user
        self.entries = entries
        self.children = children.mapValues { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    }

    static func name(_ folder: String) -> String { folder.split(separator: "\\").last.map(String.init) ?? "" }

    func folders(in folder: String) -> [String] { children[folder] ?? [] }
    func count(in folder: String) -> Int { entries[folder]?.count ?? 0 }

    /// Only files Peebuz can play.
    func files(in folder: String) -> [Find] {
        guard let entry = entries[folder] else { return [] }
        var data = Unpacker(entry.files)
        return (0..<entry.count).compactMap { _ in
            guard var find = try? Find.read(&data, user: user) else { return nil }
            find.path = entry.path + "\\" + find.path
            return find.isPlayable ? find : nil
        }
    }

    /// The first folder with a choice to make.
    var start: String {
        var folder = ""
        while count(in: folder) == 0, folders(in: folder).count == 1 { folder = folders(in: folder)[0] }
        return folder
    }

    static func == (one: Catalog, other: Catalog) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
