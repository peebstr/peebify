import Foundation

/// shortcut: readings are the usual ones, so a word sung another way is wrong. Use a bigger dictionary if that happens too often.
enum Romaji {
    static let key = "romaji"

    /// Only songs with kana, because kanji alone could be Chinese.
    @concurrent static func lines(_ lyrics: Lyrics) async -> [String?] {
        guard lyrics.lines.contains(where: { $0.text.contains(/[ぁ-ゖァ-ヺ]/) }) else { return [] }
        return lyrics.lines.map { line($0.text) }
    }

    static func line(_ text: String) -> String? {
        var result = "", rest = text[...]
        // English on the same line makes iOS split the Japanese in the wrong places.
        while let run = rest.firstMatch(of: /[0-9０-９]*[ぁ-ゖァ-ヺー々\p{Script=Han}]+/) {
            result += rest[..<run.range.lowerBound]
            if let last = result.last, !last.isWhitespace, !opening.contains(last), !"\"'".contains(last) { result += " " }
            result += romanized(String(run.output))
            rest = rest[run.range.upperBound...]
            if let next = rest.first, next.isLetter || next.isNumber || opening.contains(next) { result += " " }
        }
        guard rest.startIndex != text.startIndex else { return nil }
        return (result + rest).replacing("、", with: ", ").replacing("。", with: ". ").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func romanized(_ run: String) -> String {
        // Without kana nearby, iOS reads kanji as Chinese.
        let source = run + "\nの" as NSString
        let words = CFStringTokenizerCreate(nil, source, CFRangeMake(0, source.length), kCFStringTokenizerUnitWordBoundary, Locale(identifier: "ja") as CFLocale)
        var result = "", previous = "", doubles = false
        while CFStringTokenizerAdvanceToNextToken(words) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(words)
            guard range.location < (run as NSString).length else { break }
            let word = source.substring(with: NSRange(location: range.location, length: range.length))
            var latin = whole[word] ?? CFStringTokenizerCopyCurrentTokenAttribute(words, kCFStringTokenizerAttributeLatinTranscription) as? String ?? word
            let joins = doubles || latin.hasPrefix("~") || endings.contains(word) || word == "ない" && previous.contains(/\p{Script=Han}/)
                || ["で", "だ"].contains(word) && previous.contains(/\p{Script=Han}ん$/)
                || word == "は" && ["こんにち", "こんばん"].contains(previous)
            if !joins, !result.isEmpty { result += " " }
            if doubles, let first = latin.first, !"aeioun~".contains(first) { result.append(latin.hasPrefix("ch") ? "t" : first) }
            doubles = latin.hasSuffix("~tsu")
            if doubles { latin.removeLast(4) }
            result += latin
            previous = word
        }
        // iOS writes a small kana as "~" and its sound: "te~i" is "ti".
        return result.replacing(/\bu~(?=[aeioāēīō])/, with: "w").replacing(/[aeiou]~(?=[aeiouyāēīōū])/, with: "")
            .replacing("~", with: "").replacing("n'n", with: "nn").replacing("dz", with: "z")
    }

    private static let opening = "(（「『〈《【［[“"
    private static let whole = ["は": "wa", "へ": "e", "を": "o", "私": "watashi", "こんにちは": "konnichiwa", "こんばんは": "konbanwa"]
    private static let endings: Set = ["て", "た", "てる", "てた", "たい", "たら", "たり", "ちゃ", "ら", "れ", "れる", "られ", "られる", "ます", "まし", "ませ"]
}
