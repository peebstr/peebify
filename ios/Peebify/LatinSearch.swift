import Foundation
import Synchronization

/// shortcut: the first search reads every title that isn't in Latin letters. Do it when the library loads if that gets slow.
enum LatinSearch {
    private static let key = "latinArtists"
    private static let known = Mutex((artists: UserDefaults.standard.value([String: String].self, for: key) ?? [:], read: [String: String](), sorting: [String: String]()))

    static func learn(_ artists: [String: String]) {
        let artists = artists.filter { !$0.key.isEmpty && !isPlain($0.key) }
        UserDefaults.standard.save(artists, for: key)
        known.withLock { $0 = (artists, [:], [:]) }
    }

    static func finds(_ words: [Substring], in fields: [String]) -> Bool {
        let line = fields.joined(separator: " ")
        if words.allSatisfy(line.localizedStandardContains) { return true }
        let latin = fields.map(latin).joined(separator: " ")
        guard latin.contains(where: { $0 != " " }) else { return false }
        return words.allSatisfy { word in
            let plain = plain(String(word))
            return line.localizedStandardContains(word) || !plain.isEmpty && latin.contains(plain)
        }
    }

    static func sortName(_ name: String) -> String {
        if let found = known.withLock({ $0.sorting[name] }) { return found }
        var sorting = name
        // A sort name like "Ocean, Frank" would put artists in Latin letters where nobody looks.
        if Romanizer(song: name).line(name) != nil {
            let given = known.withLock { $0.artists[name] } ?? name
            sorting = Romanizer(song: name).line(given) ?? given
        } else if name.lowercased().hasPrefix("the "), name.count > 4 {
            sorting = String(name.dropFirst(4))
        }
        known.withLock { $0.sorting[name] = sorting }
        return sorting
    }

    static func sorted<Item>(_ items: [Item], byArtist name: (Item) -> String) -> [(item: Item, sortName: String)] {
        items.map { ($0, sortName(name($0)), name($0)) }
            .sorted {
                let order = $0.1.localizedStandardCompare($1.1)
                return order == .orderedSame ? $0.2 < $1.2 : order == .orderedAscending
            }
            .map { ($0.0, $0.1) }
    }

    /// Every reading, each starting with "|".
    static func latin(_ text: String) -> String {
        guard !isPlain(text) else { return "" }
        if let read = known.withLock({ $0.read[text] }) { return read }
        let artists = known.withLock { $0.artists }.filter { text.contains($0.key) }.values
        // Kanji alone could be Japanese or Chinese.
        let readings = ["の", text].compactMap { Romanizer(song: $0).line(text) }
        let read = Set((artists + readings).map(plain)).filter { !$0.isEmpty }.sorted().map { "|" + $0 }.joined()
        known.withLock { $0.read[text] = read }
        return read
    }

    /// "Yōko", "Youko" and "Yoko" are the same name, and nobody agrees where the spaces go.
    static func plain(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber })
            .replacing("ou", with: "o").replacing(/([aeiou])\1+/) { $0.1 }
    }

    private static func isPlain(_ text: String) -> Bool { text.utf8.allSatisfy { $0 < 0x80 } }
}
