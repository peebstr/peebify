import Foundation

/// shortcut: readings are the usual ones, so a word sung another way is wrong unless the lyrics give its reading. Use bigger dictionaries if that happens too often.
struct Romanizer {
    static let key = "romanizesLyrics"

    /// Arabic and Hebrew are left out, because they don't write most vowels.
    private enum Script { case plain, vowelless, eastAsian, korean, cyrillic, greek, armenian, indic, other }

    private let isJapanese: Bool
    private let cyrillic: String

    @concurrent static func lines(_ lyrics: Lyrics) async -> [Lyrics.Line?] {
        let song = Romanizer(song: lyrics.lines.flatMap { [$0] + ($0.background ?? []) }.map(\.text).joined(separator: "\n"))
        return lyrics.lines.map(song.reading)
    }

    private func reading(_ line: Lyrics.Line) -> Lyrics.Line? {
        let own = self.line(line.text).map { reading in Lyrics.Line(text: reading, words: line.words.map { words($0, in: Array(reading)) }) }
        let background = line.background?.map(reading)
        guard let background, background.contains(where: { $0 != nil }) else { return own }
        var result = own ?? Lyrics.Line(text: "")
        result.background = background.map { $0 ?? Lyrics.Line(text: "") }
        return result
    }

    /// Sounds change where syllables meet, so the reading of the whole line is cut up instead of reading each word.
    /// shortcut: a word split between two times can be cut a letter or two off. Align the readings if that shows.
    private func words(_ words: [Lyrics.Word], in reading: [Character]) -> [Lyrics.Word] {
        var source = "", start = 0
        return words.enumerated().map { place, word in
            source += word.text
            let read = line(source) ?? source.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
            let end = place == words.count - 1 ? reading.count : min(max(read.count, start), reading.count)
            defer { start = end }
            return Lyrics.Word(time: word.time, text: String(reading[start..<end]))
        }
    }

    init(song: String) {
        // Kanji alone could be Chinese.
        isJapanese = song.contains(/[ぁ-ゖァ-ヺ]/)
        let letters = Set(song.lowercased())
        func has(_ some: String) -> Bool { !letters.isDisjoint(with: some) }
        cyrillic = has("ў") ? "Belarusian" : has("іїєґ") ? "Ukrainian" : has("ѓќѕ") ? "Macedonian" : has("ђјљњћџ") ? "Serbian"
            : has("ъ") && !has("ыэё") ? "Bulgarian" : "Russian"
    }

    func line(_ text: String) -> String? {
        var parts: [(script: Script, text: String)] = []
        for character in text.precomposedStringWithCanonicalMapping {
            let script = Self.script(character)
            if parts.last?.script == script { parts[parts.count - 1].text.append(character) } else { parts.append((script, String(character))) }
        }
        guard parts.contains(where: { $0.script != .plain }), !parts.contains(where: { $0.script == .vowelless }) else { return nil }
        var result = ""
        for part in parts {
            var source = part.text
            if part.script == .eastAsian {
                // How a number is read depends on the word after it.
                while let last = result.last, last.isNumber { source.insert(result.removeLast(), at: source.startIndex) }
            }
            if let last = result.last, let next = source.first {
                let isWord = last.isLetter || last.isNumber
                let ends = "!?！？…)」』）".contains(last)
                if part.script == .plain ? next.isLetter || next.isNumber || Self.opening.contains(next) : isWord || part.script == .eastAsian && ends { result += " " }
            }
            result += latin(source, part.script)
        }
        for (mark, plain) in ["、": ", ", "，": ", ", "。": ". "] { result.replace(mark, with: plain) }
        return result.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static let opening = "(（「『〈《【［[“"

    private static func script(_ character: Character) -> Script {
        switch character.unicodeScalars.first!.value {
        case 0x30FB: .plain
        case 0x3005, 0x3041...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x3FFFF: .eastAsian
        case 0xAC00...0xD7A3: .korean
        case 0x0400...0x052F: .cyrillic
        case 0x0370...0x03FF, 0x1F00...0x1FFF: .greek
        case 0x0530...0x058F: .armenian
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC: .vowelless
        case 0x0900...0x0DFF: .indic
        case 0x0E00...0x10FF, 0x1200...0x139F, 0x1780...0x18AF: .other
        default: .plain
        }
    }

    private func latin(_ text: String, _ script: Script) -> String {
        func transform(_ name: String) -> String { text.applyingTransform(StringTransform(name), reverse: false) ?? text }
        switch script {
        case .plain, .vowelless: return text
        case .eastAsian where isJapanese: return Self.japanese(text)
        case .eastAsian:
            // iOS finds the words better in simplified characters, and has no usual reading for 妳. It writes "ü" as "v".
            return Self.words(transform("Hant-Hans").replacing("妳", with: "你"), "zh-Hans").map(\.latin).joined(separator: " ")
                .replacingOccurrences(of: "v", with: "ü", options: .literal).precomposedStringWithCanonicalMapping
        case .korean: return Self.korean(text)
        case .cyrillic:
            return transform("\(cyrillic)-Latin/BGN").replacing(/yë|ë/, with: "yo").replacing(/Yë|Ë/, with: "Yo").replacing(/[ʹʺ’]/, with: "")
                .replacing(/\bY([AEOU])\b/) { "Y" + $0.1.lowercased() }
        case .greek: return transform("Greek-Latin/BGN")
        case .armenian: return transform("Armenian-Latin/BGN").replacing("’", with: "")
        case .indic: return Self.indic(transform("Any-Latin"), dropsLastVowel: text.unicodeScalars.first!.value < 0x0B00)
        case .other: return transform("Any-Latin").folding(options: .diacriticInsensitive, locale: nil).replacing(/[ʼ’]/, with: "")
        }
    }

    private static func words(_ text: String, _ language: String) -> [(word: String, latin: String)] {
        // Without kana nearby, iOS reads kanji as Chinese.
        let source = (language == "ja" ? text + "\nの" : text) as NSString
        let tokens = CFStringTokenizerCreate(nil, source, CFRangeMake(0, source.length), kCFStringTokenizerUnitWordBoundary, Locale(identifier: language) as CFLocale)
        var result: [(String, String)] = []
        while CFStringTokenizerAdvanceToNextToken(tokens) != [] {
            let range = CFStringTokenizerGetCurrentTokenRange(tokens)
            guard range.location < (text as NSString).length else { break }
            let word = source.substring(with: NSRange(location: range.location, length: range.length))
            result.append((word, CFStringTokenizerCopyCurrentTokenAttribute(tokens, kCFStringTokenizerAttributeLatinTranscription) as? String ?? word))
        }
        return result
    }

    static func particleStarts(in text: String) -> Set<Int> {
        var place = 0
        return Set(words(text, "ja").compactMap { word, _ in
            defer { place += word.utf16.count }
            return ["は", "へ", "を", "が", "の", "に", "も", "と", "で", "や", "か", "ね", "よ", "から", "まで", "より", "だけ", "しか", "さえ"].contains(word) ? place : nil
        })
    }

    private static func japanese(_ text: String) -> String {
        var result = "", previous = "", doubles = false
        for (word, reading) in words(text, "ja") {
            var latin = particles[word] ?? reading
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

    private static let particles = ["は": "wa", "へ": "e", "を": "o", "私": "watashi", "こんにちは": "konnichiwa", "こんばんは": "konbanwa"]
    private static let endings: Set = ["て", "た", "てる", "てた", "たい", "たら", "たり", "ちゃ", "ら", "れ", "れる", "られ", "られる", "ます", "まし", "ませ"]

    /// Hindi and its neighbours write a last "a" they don't say, which southern scripts do say.
    private static func indic(_ latin: String, dropsLastVowel: Bool) -> String {
        var latin = latin.replacing(/['’ʼ]/, with: "").replacing("ch", with: "chh").replacing(/c(?!h)/, with: "ch").replacing(/[śṣ]/, with: "sh").replacing("m\u{310}", with: "n").replacing(/[ṁṃ]/, with: "n")
        if dropsLastVowel { latin.replace(/([aeiouāīūēō]\p{L}*[^aeiouāīūēō\s])a\b/) { $0.1 } }
        return latin.folding(options: .diacriticInsensitive, locale: nil)
    }

    /// The official romanization, which follows the sound: iOS's own goes letter by letter.
    private static func korean(_ text: String) -> String {
        let syllables = text.unicodeScalars.map { Int($0.value) - 0xAC00 }
        var result = "", onset = ""
        for (place, syllable) in syllables.enumerated() {
            let (vowel, end) = (syllable / 28 % 21, syllable % 28)
            result += (place == 0 ? onsets[syllable / 588] : onset) + vowels[vowel]
            guard place + 1 < syllables.count else { return result + ends[end] }
            let next = syllables[place + 1]
            onset = onsets[next / 588]
            var coda = ends[end]
            if onset.isEmpty {
                (coda, onset) = links[end]
                if next / 28 % 21 == 20, ["d", "t"].contains(onset) { onset = onset == "d" ? "j" : "ch" }
            } else if [6, 15, 27].contains(end), let strong = ["g": "k", "d": "t", "j": "ch", "s": "ss"][onset] {
                onset = strong
            } else if ["n", "m", "r"].contains(onset) {
                if onset == "r", coda == "n" || coda == "l" { (coda, onset) = ("l", "l") }
                else if onset == "r", !coda.isEmpty { onset = "n" }
                else if onset == "n", coda == "l" { onset = "l" }
                coda = ["k": "ng", "t": "n", "p": "m"][coda] ?? coda
            }
            result += coda
        }
        return result
    }

    private static let onsets = ["g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h"]
    private static let vowels = ["a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i"]
    private static let ends = ["", "k", "k", "k", "n", "n", "n", "t", "l", "k", "m", "l", "l", "l", "p", "l", "m", "p", "p", "t", "t", "ng", "t", "t", "k", "t", "p", ""]
    /// What stays and what moves over when the next syllable starts with a vowel.
    private static let links = [
        ("", ""), ("", "g"), ("", "kk"), ("k", "s"), ("", "n"), ("n", "j"), ("", "n"), ("", "d"), ("", "r"), ("l", "g"), ("l", "m"), ("l", "b"), ("l", "s"), ("l", "t"),
        ("l", "p"), ("", "r"), ("", "m"), ("", "b"), ("p", "s"), ("", "s"), ("", "ss"), ("ng", ""), ("", "j"), ("", "ch"), ("", "k"), ("", "t"), ("", "p"), ("", ""),
    ]
}
