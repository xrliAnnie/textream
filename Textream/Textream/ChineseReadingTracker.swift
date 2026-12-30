import Foundation

/// Finds the reading position in a Chinese script from a live transcript.
///
/// Recognizers often return a different character with the same sound, so
/// tokens are compared by character first and by pinyin second. The newest
/// part of the transcript is aligned with the script around the current
/// position. The position moves only when an upcoming passage explains those
/// words better than staying put, and skipping text needs more evidence the
/// further it goes. That keeps the prompt still through pauses, filler words
/// and improvised sentences, and lets it rejoin once the script resumes.
///
/// The result depends only on the arguments: nothing advances on its own.
struct ChineseReadingTracker {
    private struct Token {
        var text: String
        /// Toneless pinyin for a Chinese character, the word itself otherwise.
        var sound: String
        /// `sound` without the distinctions recognizers commonly confuse.
        var looseSound: String
        var isHan: Bool
        /// Character offset of the token in the displayed script.
        var start: Int
    }

    private enum Score {
        static let sameText = 4
        static let sameSound = 3
        static let similar = 2
        static let mismatch = -3
        /// Foreign words come back in unpredictable forms, so missing one is cheap.
        static let foreignMismatch = -1
        static let gap = -2
        /// Limits how much earlier agreement can pay for a later gap.
        static let ceiling = 24
        static let rereadDiscount = 6
    }

    private static let transcriptTail = 40
    private static let tokensBehind = 40
    private static let tokensAhead = 160
    private static let recentlyRead = 3
    /// The newest result may end in a few misheard tokens.
    private static let unmatchedTail = 6

    private let tokens: [Token]
    private let textLength: Int

    init(text: String, annotationRanges: [Range<Int>]) {
        tokens = Self.tokenize(text, skipping: annotationRanges)
        textLength = text.count
    }

    /// True for scripts written mainly in Chinese. Everything else, including
    /// Japanese, keeps the word-based matching. Bracketed cues are not spoken,
    /// so their language does not count.
    static func canFollow(_ text: String, annotationRanges: [Range<Int>]) -> Bool {
        var han = 0
        var kana = 0
        var otherWords = 0
        var insideWord = false
        var ranges = annotationRanges[...]
        for (offset, character) in text.enumerated() {
            while let range = ranges.first, range.upperBound <= offset { ranges.removeFirst() }
            if ranges.first?.contains(offset) == true {
                insideWord = false
            } else if isHan(character) {
                han += 1
                insideWord = false
            } else if isKana(character) {
                kana += 1
                insideWord = false
            } else if character.isLetter {
                if !insideWord { otherWords += 1 }
                insideWord = true
            } else {
                insideWord = false
            }
        }
        return han > 0 && kana * 10 < han && han > otherWords
    }

    /// Returns the new position as a character offset; never before `current`.
    func position(spoken: String, from current: Int) -> Int {
        // Only the newest words matter; the transcript grows for the whole session.
        let recent = String(spoken.suffix(Self.transcriptTail * 6))
        let heard = Self.tokenize(recent, skipping: []).suffix(Self.transcriptTail)
        guard !heard.isEmpty,
              let next = tokens.firstIndex(where: { $0.start >= current }) else { return current }

        let lower = max(0, next - Self.tokensBehind)
        let window = tokens[lower..<min(tokens.count, next + Self.tokensAhead)]
        let nextColumn = next - lower + 1
        let width = window.count + 1

        // Local alignment, one row per heard token. `context` includes the text
        // already read; `fresh` only counts agreement with unread text and
        // remembers how many unread tokens were passed over before it began.
        var context = [Int](repeating: 0, count: width)
        var fresh = [Int](repeating: 0, count: width)
        var freshSkip = [Int](repeating: 0, count: width)
        var best: (value: Int, column: Int)?

        for (row, word) in heard.enumerated() {
            var newContext = [Int](repeating: 0, count: width)
            var newFresh = [Int](repeating: 0, count: width)
            var newFreshSkip = freshSkip
            let trailing = heard.count - 1 - row

            for column in 1..<width {
                let scriptToken = window[lower + column - 1]
                let match = Self.score(scriptToken, word)

                let diagonal = context[column - 1] + match
                newContext[column] = min(
                    Score.ceiling,
                    max(0, diagonal, context[column] + Score.gap, newContext[column - 1] + Score.gap)
                )

                guard column >= nextColumn else { continue }
                let skipHere = column - nextColumn
                let freshDiagonal = column > nextColumn ? fresh[column - 1] : 0
                // Start a new passage here unless an earlier one still scores.
                var value = freshDiagonal + match
                var skip = freshDiagonal > 0 ? freshSkip[column - 1] : skipHere
                if fresh[column] + Score.gap > value {
                    value = fresh[column] + Score.gap
                    skip = freshSkip[column]
                }
                if column > nextColumn, newFresh[column - 1] + Score.gap > value {
                    value = newFresh[column - 1] + Score.gap
                    skip = newFreshSkip[column - 1]
                }
                newFresh[column] = max(0, value)
                newFreshSkip[column] = value > 0 ? skip : skipHere

                guard match > 0, trailing <= Self.unmatchedTail,
                      diagonal > 0,
                      newFresh[column] >= Self.evidenceNeeded(toSkip: newFreshSkip[column]) else { continue }
                let distance = column - nextColumn
                let candidate = min(Score.ceiling, diagonal)
                    + trailing * Score.gap
                    - min(8, distance / 10)
                if candidate > (best?.value ?? 0) {
                    best = (candidate, column)
                }
            }

            context = newContext
            fresh = newFresh
            freshSkip = newFreshSkip
        }

        // Agreement right at the current position argues for staying. Agreement
        // further back counts less: scripts repeat phrases, and the copy being
        // read now must win over one already finished.
        let recentColumn = max(1, nextColumn - Self.recentlyRead)
        let stay = max(
            context[recentColumn..<nextColumn].max() ?? 0,
            (context[..<recentColumn].max() ?? 0) - Score.rereadDiscount
        )
        guard let best, best.value > stay else { return current }
        let following = lower + best.column
        return max(current, following < tokens.count ? tokens[following].start : textLength)
    }

    /// Agreement required before unread text may be passed over.
    private static func evidenceNeeded(toSkip count: Int) -> Int {
        switch count {
        case 0: return Score.similar
        case 1...2: return Score.sameText
        case 3...8: return Score.sameText * 2
        case 9...30: return Score.sameText * 3
        case 31...60: return Score.sameText * 4
        default: return Score.sameText * 6
        }
    }

    private static func score(_ script: Token, _ heard: Token) -> Int {
        if script.text == heard.text { return Score.sameText }
        if script.sound == heard.sound { return Score.sameSound }
        if script.isHan && heard.isHan {
            return script.looseSound == heard.looseSound ? Score.similar : Score.mismatch
        }
        if script.isHan != heard.isHan { return Score.foreignMismatch }
        // Two foreign words: accept a shared start of three letters or more.
        let shared = zip(script.text, heard.text).prefix(while: { $0 == $1 }).count
        return shared >= 3 ? Score.similar : Score.foreignMismatch
    }

    // MARK: - Tokens

    private static func tokenize(_ text: String, skipping ranges: [Range<Int>]) -> [Token] {
        var result: [Token] = []
        var word = ""
        var wordStart = 0
        var isSpellingOut = false
        var ranges = ranges[...]

        func flush() {
            guard !word.isEmpty else { return }
            defer { word = "" }
            // "A I" and "A.I." are one spelled-out word, not two.
            if word.count == 1, isSpellingOut, let previous = result.popLast() {
                word = previous.text + word
                wordStart = previous.start
            } else {
                isSpellingOut = word.count == 1
            }
            result.append(Token(text: word, sound: word, looseSound: word, isHan: false, start: wordStart))
        }

        for (offset, character) in text.enumerated() {
            while let range = ranges.first, range.upperBound <= offset { ranges.removeFirst() }
            if ranges.first?.contains(offset) == true {
                flush()
                isSpellingOut = false
            } else if let han = digits[character] ?? (isHan(character) ? simplified(character) : nil) {
                flush()
                isSpellingOut = false
                let sound = pinyin(han)
                result.append(Token(
                    text: String(han), sound: sound, looseSound: loose(sound), isHan: true, start: offset
                ))
            } else if character.isLetter || character.isNumber {
                if word.isEmpty { wordStart = offset }
                word += character.lowercased()
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    private static let digits: [Character: Character] = [
        "0": "零", "1": "一", "2": "二", "3": "三", "4": "四",
        "5": "五", "6": "六", "7": "七", "8": "八", "9": "九",
        "两": "二", "〇": "零",
    ]

    private static func isHan(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(value) || (0x3400...0x4DBF).contains(value)
            || (0x20000...0x2A6DF).contains(value) || (0xF900...0xFAFF).contains(value)
    }

    private static func isKana(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(value)
    }

    private static func simplified(_ character: Character) -> Character {
        String(character).applyingTransform(StringTransform("Hant-Hans"), reverse: false)?.first ?? character
    }

    private static func pinyin(_ character: Character) -> String {
        let latin = String(character).applyingTransform(.mandarinToLatin, reverse: false) ?? String(character)
        return latin.folding(options: .diacriticInsensitive, locale: nil)
    }

    private static func loose(_ sound: String) -> String {
        var result = sound
        for (from, to) in [("zh", "z"), ("ch", "c"), ("sh", "s"), ("n", "l")] where result.hasPrefix(from) {
            result = to + result.dropFirst(from.count)
            break
        }
        for ending in ["ang", "eng", "ing"] where result.hasSuffix(ending) {
            result.removeLast()
        }
        return result
    }
}
