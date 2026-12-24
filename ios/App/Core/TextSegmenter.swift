import Foundation

/// Cuts growing text into pieces that make sense on their own.
///
/// Used twice: to turn finalized recognition into sentences worth translating, and to turn a
/// streamed translation into clauses that can be spoken before the rest arrives.
struct TextSegmenter: Sendable {
    struct Rules: Sendable {
        /// Shorter pieces stay joined to what follows.
        var minimum: Int
        /// From this length a comma or colon is enough.
        var softMinimum: Int
        /// From this length a space is enough. Nil where spaces only separate words.
        var spaceMinimum: Int?
        /// Without any boundary, cut at the last word before this length.
        var maximum: Int
        /// Whether a full stop at the very end of the text so far counts. A streamed translation
        /// may still continue "3." with "5"; finalized recognition will not.
        var trustsTrailingStop: Bool
        /// German writes a full stop after ordinals, as in "am 3. Mai".
        var hasOrdinalStops = false

        // Thai vowel and tone marks do not count as characters, so its phrases measure shorter.
        // Chinese says about as much in one character as English in four, and Japanese in three.

        static func recognized(_ language: Language) -> Rules {
            switch language {
            case .thai: Rules(minimum: 8, softMinimum: 60, spaceMinimum: 40, maximum: 100, trustsTrailingStop: true)
            case .chinese: Rules(minimum: 4, softMinimum: 20, maximum: 50, trustsTrailingStop: true)
            case .japanese: Rules(minimum: 5, softMinimum: 30, maximum: 70, trustsTrailingStop: true)
            default: Rules(minimum: 8, softMinimum: 60, maximum: 160, trustsTrailingStop: true,
                           hasOrdinalStops: language == .german)
            }
        }

        static func spoken(_ language: Language) -> Rules {
            switch language {
            case .thai: Rules(minimum: 12, softMinimum: 12, spaceMinimum: 8, maximum: 50, trustsTrailingStop: false)
            case .chinese: Rules(minimum: 4, softMinimum: 6, maximum: 25, trustsTrailingStop: false)
            case .japanese: Rules(minimum: 5, softMinimum: 8, maximum: 35, trustsTrailingStop: false)
            default: Rules(minimum: 12, softMinimum: 12, maximum: 70, trustsTrailingStop: false,
                           hasOrdinalStops: language == .german)
            }
        }
    }

    struct Piece: Equatable, Sendable {
        let text: String
        /// Characters taken from the input, including the whitespace trimmed from `text`.
        let consumed: Int
    }

    private static let stops: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
    private static let softMarks: Set<Character> = [",", ";", ":", "،"]
    /// Full-width marks have no space after them.
    private static let wideStops: Set<Character> = ["。", "！", "？"]
    private static let wideSoftMarks: Set<Character> = ["，", "；", "：", "、"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»", "」", "』", "）", "】", "》"]
    private static let openers: Set<Character> = ["“", "‘", "「", "『", "（", "【", "《"]
    /// Particles that belong to the word before them.
    private static let dependents: Set<Character> = ["的", "了", "吗", "呢", "吧", "啊", "着", "过", "们"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "vs", "prof", "sr", "sra", "srta", "ud", "uds", "e.g", "i.e",
        "dra", "sig", "dott", "nr", "z.b", "d.h", "bzw",
    ]

    let rules: Rules
    private(set) var pending = ""

    init(_ rules: Rules) { self.rules = rules }

    mutating func add(_ text: String) -> [Piece] {
        pending += text
        var pieces: [Piece] = []
        while let cut = nextCut() {
            if let piece = take(upTo: cut) { pieces.append(piece) }
        }
        return pieces
    }

    mutating func flush() -> Piece? { take(upTo: pending.endIndex) }

    private mutating func take(upTo end: String.Index) -> Piece? {
        let raw = pending[..<end]
        let piece = Piece(text: raw.trimmingCharacters(in: .whitespacesAndNewlines), consumed: raw.count)
        pending = String(pending[end...])
        return piece.text.isEmpty ? nil : piece
    }

    private func nextCut() -> String.Index? {
        var length = 0
        var index = pending.startIndex
        while index < pending.endIndex {
            let character = pending[index]
            let next = pending.index(after: index)
            length += 1
            if length >= rules.minimum, Self.stops.contains(character),
               let end = endOfSentence(stop: index) {
                return end
            }
            let followedBySpace = next < pending.endIndex && pending[next].isWhitespace
            if length >= rules.softMinimum, Self.softMarks.contains(character), followedBySpace {
                return next
            }
            if length >= rules.softMinimum, Self.wideSoftMarks.contains(character), !isInNumber(index) {
                return next
            }
            if let minimum = rules.spaceMinimum, length > minimum, character.isWhitespace,
               separatesPhrases(at: index) {
                return next
            }
            if length >= rules.maximum { return lastWordBoundary(before: next) }
            index = next
        }
        return nil
    }

    private func endOfSentence(stop: String.Index) -> String.Index? {
        var end = pending.index(after: stop)
        while end < pending.endIndex,
              Self.closers.contains(pending[end]) || Self.stops.contains(pending[end]) {
            end = pending.index(after: end)
        }
        if end == pending.endIndex {
            guard rules.trustsTrailingStop else { return nil }
        } else if !pending[end].isWhitespace, !Self.wideStops.contains(pending[stop]) {
            return nil
        }
        guard pending[stop] == "." else { return end }
        if rules.hasOrdinalStops, stop > pending.startIndex, pending[pending.index(before: stop)].isNumber { return nil }
        return isAbbreviation(before: stop) ? nil : end
    }

    /// As in "3：30". At the end of the text so far, more digits may still come.
    private func isInNumber(_ mark: String.Index) -> Bool {
        guard mark > pending.startIndex, Self.isDigit(pending[pending.index(before: mark)]) else { return false }
        let next = pending.index(after: mark)
        return next == pending.endIndex || Self.isDigit(pending[next])
    }

    /// `isNumber` would include Chinese numerals such as "三".
    private static func isDigit(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.numericType == .decimal
    }

    private func isAbbreviation(before stop: String.Index) -> Bool {
        let word = pending[..<stop].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        let isInitial = word.count == 1 && word.first!.isUppercase && word != "I"
        return isInitial || Self.abbreviations.contains(word.lowercased())
    }

    /// Thai writes spaces around numbers in mid-phrase, as in "ราคา 100 บาท".
    private func separatesPhrases(at space: String.Index) -> Bool {
        let next = pending.index(after: space)
        guard next < pending.endIndex, space > pending.startIndex else { return false }
        return !pending[next].isNumber && !pending[pending.index(before: space)].isNumber
    }

    /// Prefers not to separate a Chinese particle or a Japanese ending from its word: "行き" and "ません"
    /// are words of their own to the word splitter.
    private func lastWordBoundary(before limit: String.Index) -> String.Index {
        var last: String.Index?, independent: String.Index?, phrase: String.Index?
        pending.enumerateSubstrings(in: pending.startIndex..<limit, options: .byWords) { _, word, _, _ in
            let start = word.lowerBound
            guard start > pending.startIndex else { return }
            last = start
            let first = pending[start], before = pending[pending.index(before: start)]
            guard !Self.isHiragana(first), !Self.dependents.contains(first), !Self.openers.contains(before) else { return }
            independent = start
            // A Japanese phrase usually ends in hiragana and the next one starts with something else.
            if Self.isHiragana(before), before != "お", before != "ご",
               pending.distance(from: pending.startIndex, to: start) >= rules.minimum { phrase = start }
        }
        return phrase ?? independent ?? last ?? limit
    }

    private static func isHiragana(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { (0x3041...0x309F).contains($0.value) } ?? false
    }
}
