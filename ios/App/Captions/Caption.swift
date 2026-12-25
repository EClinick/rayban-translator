import Foundation

/// One screen of captions. Each one replaces the whole display.
struct Caption: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        var text: String
        /// False for lines that stay from the phrase before.
        var isCurrent = true
    }

    var lines: [Line]
    /// What the other person said, if the user wants to see it.
    var source: String?
    /// The phrases on this screen.
    var phraseIDs: Set<Int> = []

    static let listening = Caption(lines: [Line(text: "Captions on", isCurrent: false)])
    static let blank = Caption(lines: [])
}

/// One thing the other person said, and as much of its translation as has arrived.
struct CaptionPhrase: Equatable, Sendable {
    let id: Int
    var source: String
    var translation = ""
    /// False while the last word may still be growing.
    var isSettled = false
}

/// Turns the conversation into short lines. Lines already on screen never wrap differently as the
/// text grows, so the reader does not lose their place.
struct CaptionFormatter: Sendable {
    var maximumLines = 3
    var lineLength = 28

    /// Nil when there is nothing to show yet.
    func caption(for phrases: [CaptionPhrase], showsSource: Bool = false) -> Caption? {
        // The source line takes the place of one line of translation.
        let room = showsSource ? maximumLines - 1 : maximumLines
        let wrapped = phrases
            .map { (phrase: $0, lines: wrap(Self.readable($0))) }
            .filter { !$0.lines.isEmpty }
            .suffix(2)
        guard let current = wrapped.last else { return nil }
        let lines = wrapped.flatMap { phrase, lines in lines.map { (id: phrase.id, text: $0) } }.suffix(room)
        let source = showsSource ? wrap(current.phrase.source) : []
        return Caption(lines: lines.map { Caption.Line(text: $0.text, isCurrent: $0.id == current.phrase.id) },
                       source: source.first.map { source.count > 1 ? $0 + "…" : $0 },
                       phraseIDs: Set(lines.map(\.id)))
    }

    /// Leaves out a last word that may still be growing, unless punctuation has closed it.
    private static func readable(_ phrase: CaptionPhrase) -> String {
        let text = phrase.translation
        guard !phrase.isSettled, let last = text.last, !last.isWhitespace, !".!?…,;:。！？".contains(last) else { return text }
        return words(text).dropLast().joined()
    }

    func wrap(_ text: String) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in Self.words(text) {
            if !line.isEmpty, (line + word).trimmingCharacters(in: .whitespacesAndNewlines).count > lineLength {
                lines.append(line)
                line = ""
            }
            line += word
            while line.trimmingCharacters(in: .whitespacesAndNewlines).count > lineLength {
                lines.append(String(line.prefix(lineLength)))
                line.removeFirst(lineLength)
            }
        }
        lines.append(line)
        return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Words with the spaces that follow them. Joined, they are the text again.
    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        var word = ""
        for character in text.trimmingPrefix(while: \.isWhitespace) {
            if let last = word.last, last.isWhitespace, !character.isWhitespace {
                words.append(word)
                word = ""
            }
            word.append(character.isNewline ? " " : character)
        }
        if !word.isEmpty { words.append(word) }
        return words.flatMap { $0.unicodeScalars.contains(where: isThai) ? thaiWords($0) : [$0] }
    }

    private static func isThai(_ scalar: Unicode.Scalar) -> Bool { (0x0E00...0x0E7F).contains(scalar.value) }

    /// Thai puts no spaces between words, so iOS has to find them.
    private static func thaiWords(_ text: String) -> [String] {
        var starts: [String.Index] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, _ in
            starts.append(range.lowerBound)
        }
        let cuts = [text.startIndex] + starts.dropFirst() + [text.endIndex]
        return zip(cuts, cuts.dropFirst()).map { String(text[$0..<$1]) }
    }
}

/// Limits how often the display is redrawn. Whatever arrives in between is skipped, not queued.
struct CaptionThrottle: Equatable, Sendable {
    var interval: TimeInterval = 0.5
    private(set) var lastSent: TimeInterval?

    /// How long to wait before the next caption may be sent.
    func delay(at now: TimeInterval) -> TimeInterval {
        guard let lastSent else { return 0 }
        return min(max(0, lastSent + interval - now), interval)
    }

    mutating func sent(at now: TimeInterval) { lastSent = now }
}
