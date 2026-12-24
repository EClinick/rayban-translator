import Foundation

/// Joins the text of two requests that both heard the same moment, so nothing is lost or repeated.
enum OverlapJoin {
    /// Characters compared when there are no times to narrow it down.
    private static let reach = 60
    /// How far apart the two requests may place the same sound, in seconds.
    private static let tolerance = 0.6

    private struct Mark {
        let character: String
        let word: Int
        /// Characters of the word up to and including this one.
        let count: Int
        let time: Double?
        let endsWord: Bool
    }

    /// `shared` is the audio both heard. With `keepsOld` the old text is already out, so only the
    /// new text gives way. When it is unclear whether text repeats, both copies stay.
    static func join(_ old: [RecognizedWord], _ new: [RecognizedWord], shared: ClosedRange<Double>,
                     keepsOld: Bool, separatesWords: Bool) -> (old: [RecognizedWord], new: [RecognizedWord]) {
        let tail = Array(marks(old) { ($0.end ?? .infinity) > shared.lowerBound - tolerance }.suffix(reach))
        let head = Array(marks(new) { ($0.start ?? -.infinity) < shared.upperBound + tolerance }.prefix(reach))
        if let (oldEnd, newEnd) = match(tail, head, separatesWords) {
            var kept = old
            if !keepsOld {
                kept = Array(old.prefix(tail[oldEnd].word + 1))
                kept[kept.count - 1] = prefix(old[tail[oldEnd].word], tail[oldEnd].count, separatesWords)
            }
            var rest = Array(new.dropFirst(head[newEnd].word))
            rest[0].text = String(rest[0].text.dropFirst(head[newEnd].count).drop { !$0.isLetter && !$0.isNumber })
            if rest[0].text.isEmpty { rest.removeFirst() }
            return (kept, rest)
        }
        let isTimed = (old + new).allSatisfy { $0.start != nil && $0.end != nil }
        let middle = { (word: RecognizedWord) in ((word.start ?? 0) + (word.end ?? 0)) / 2 }
        guard isTimed, old.contains(where: { shared.contains(middle($0)) }),
              new.contains(where: { shared.contains(middle($0)) }) else { return (old, new) }
        if keepsOld {
            let end = old.last?.end ?? shared.lowerBound
            return (old, new.filter { middle($0) >= end })
        }
        let cut = (shared.lowerBound + shared.upperBound) / 2
        return (old.filter { middle($0) < cut }, new.filter { middle($0) >= cut })
    }

    private static func marks(_ words: [RecognizedWord], where include: (RecognizedWord) -> Bool) -> [Mark] {
        words.indices.filter { include(words[$0]) }.flatMap { index in
            let word = words[index]
            let text = Array(word.text)
            let isText = { (offset: Int) in text[offset].isLetter || text[offset].isNumber }
            return text.indices.compactMap { offset -> Mark? in
                guard isText(offset) else { return nil }
                let time: Double? = if let start = word.start, let end = word.end {
                    start + (end - start) * (Double(offset) + 0.5) / Double(text.count)
                } else { nil }
                return Mark(character: text[offset].lowercased(), word: index, count: offset + 1, time: time,
                            endsWord: offset + 1 == text.count || !isText(offset + 1))
            }
        }
    }

    /// The longest text both have, as the index of its last character in each. For languages with
    /// spaces it ends where a word of the new text ends.
    private static func match(_ old: [Mark], _ new: [Mark], _ separatesWords: Bool) -> (Int, Int)? {
        var best = (length: 0, old: 0, new: 0)
        var previous = [Int](repeating: 0, count: new.count + 1)
        for i in old.indices {
            var current = [Int](repeating: 0, count: new.count + 1)
            for j in new.indices where old[i].character == new[j].character {
                if let a = old[i].time, let b = new[j].time, abs(a - b) > tolerance { continue }
                current[j + 1] = previous[j] + 1
                if current[j + 1] >= best.length { best = (current[j + 1], i, j) }
            }
            previous = current
        }
        let isTimed = old.allSatisfy { $0.time != nil } && new.allSatisfy { $0.time != nil }
        guard best.length >= (isTimed ? 3 : 5) else { return nil }
        guard separatesWords else { return (best.old, best.new) }
        return (0..<best.length).first { new[best.new - $0].endsWord }.map { (best.old - $0, best.new - $0) }
    }

    private static func prefix(_ word: RecognizedWord, _ count: Int, _ separatesWords: Bool) -> RecognizedWord {
        var word = word
        let rest = word.text.dropFirst(count)
        word.text = word.text.prefix(count) + (separatesWords ? " " : String(rest.prefix(while: \.isWhitespace)))
        return word
    }
}
