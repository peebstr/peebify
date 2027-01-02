import Foundation

extension Lyrics {
    var readings: (shown: Lyrics, sung: Lyrics) {
        let both = lines.map(\.readings)
        var shown = self, sung = self
        shown.lines = both.map(\.shown)
        sung.lines = both.map(\.sung)
        return (shown, sung)
    }
}

private extension Lyrics.Line {
    var readings: (shown: Self, sung: Self) {
        var (shown, sung) = ownReadings
        let both = background?.map(\.readings)
        shown.background = both?.map(\.shown)
        sung.background = both?.map(\.sung)
        return (shown, sung)
    }

    var ownReadings: (shown: Self, sung: Self) {
        let texts = words?.map(\.text) ?? [text]
        let found = texts.map(Self.chosen(in:))
        guard found.contains(where: { !$0.isEmpty }) else { return (self, self) }
        var shown: [String] = [], sung: [String] = []
        for (text, readings) in zip(texts, found) {
            var kanji = "", rest = text.startIndex
            for reading in readings {
                kanji += text[rest..<reading.range.lowerBound] + reading.kanji
                rest = reading.range.upperBound
            }
            shown.append(kanji + text[rest...])
        }
        // iOS can join kana to a particle after it: "とわが" becomes "to waga". With the kanji it splits them right.
        let particles = Romanizer.particleStarts(in: shown.joined())
        var place = 0
        for (text, readings) in zip(texts, found) {
            var kana = "", rest = text.startIndex
            for reading in readings {
                let before = text[rest..<reading.range.lowerBound]
                place += before.utf16.count + reading.kanji.utf16.count
                // A "は" or "へ" by itself would be read as the particle.
                let sound = ["は": "ハ", "へ": "ヘ"][reading.kana] ?? String(reading.kana)
                kana += before + sound + (particles.contains(place) ? " " : "")
                rest = reading.range.upperBound
            }
            place += text[rest...].utf16.count
            sung.append(kana + text[rest...])
        }
        return (with(shown), with(sung))
    }

    func with(_ texts: [String]) -> Self {
        var copy = self
        copy.text = texts.joined()
        copy.words = words.map { zip($0, texts).map { Lyrics.Word(time: $0.time, text: $1) } }
        return copy
    }

    /// Korean and Chinese put titles in 《》, and round brackets are usually backing vocals.
    static func chosen(in text: String) -> [(range: Range<String.Index>, kanji: Substring, kana: Substring)] {
        let notation = /(?:｜([^｜《》\s]+)|([\p{Script=Han}々〆]+))《([\p{Script=Hiragana}\p{Script=Katakana}ー]+)》|([\p{Script=Han}々〆]+)[(（]([\p{Script=Hiragana}\p{Script=Katakana}ー]+)[)）]/
        return text.matches(of: notation).compactMap { match in
            if let word = match.1 ?? match.2, let kana = match.3 { return (match.range, word, kana) }
            guard let word = match.4, let kana = match.5, kana.count <= 4 * word.count else { return nil }
            let isOneSound = kana.count > 1 && kana.allSatisfy { $0 == kana.first || $0 == "ー" }
            return isOneSound ? nil : (match.range, word, kana)
        }
    }
}
