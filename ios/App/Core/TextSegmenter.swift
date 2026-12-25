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

        static func recognized(_ language: Language) -> Rules {
            Rules(minimum: 8, softMinimum: 60, spaceMinimum: language.separatesWords ? nil : 40,
                  maximum: language.separatesWords ? 160 : 100, trustsTrailingStop: true)
        }

        static func spoken(_ language: Language) -> Rules {
            // Thai vowel and tone marks do not count as characters, so its phrases measure shorter.
            Rules(minimum: 12, softMinimum: 12, spaceMinimum: language.separatesWords ? nil : 8,
                  maximum: language.separatesWords ? 70 : 50, trustsTrailingStop: false)
        }
    }

    struct Piece: Equatable, Sendable {
        let text: String
        /// Characters taken from the input, including the whitespace trimmed from `text`.
        let consumed: Int
    }

    private static let stops: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
    private static let softMarks: Set<Character> = [",", ";", ":", "،", "、"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "vs", "prof", "sr", "sra", "srta", "ud", "uds", "e.g", "i.e",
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
        } else if !pending[end].isWhitespace {
            return nil
        }
        return pending[stop] == "." && isAbbreviation(before: stop) ? nil : end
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

    private func lastWordBoundary(before limit: String.Index) -> String.Index {
        var boundary = limit
        pending.enumerateSubstrings(in: pending.startIndex..<limit, options: .byWords) { _, word, _, _ in
            if word.lowerBound > pending.startIndex { boundary = word.lowerBound }
        }
        return boundary
    }
}
