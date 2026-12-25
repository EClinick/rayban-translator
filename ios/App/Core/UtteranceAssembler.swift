import Foundation

/// Joins finalized recognition results into utterances and keeps track of when each was said.
struct UtteranceAssembler: Sendable {
    /// Recognized text with its place in the audio, in seconds.
    struct Run: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
        var confidence: Double?
    }

    struct Utterance: Equatable, Sendable {
        var text: String
        var start: Double
        var end: Double
        var confidence: Double?
    }

    private let language: Language
    private var segmenter: TextSegmenter
    /// What is still in the segmenter, by character count.
    private var runs: [(count: Int, run: Run)] = []

    init(language: Language) {
        self.language = language
        segmenter = TextSegmenter(.recognized(language))
    }

    var hasPending: Bool { !segmenter.pending.allSatisfy(\.isWhitespace) }
    var pendingText: String { segmenter.pending }

    mutating func append(_ newRuns: [Run]) -> [Utterance] {
        var text = ""
        for run in newRuns where !run.text.isEmpty {
            var run = run
            // Separate results do not always carry the space between them.
            if text.isEmpty, language.separatesWords, let last = segmenter.pending.last,
               !last.isWhitespace, let first = run.text.first, first.isLetter || first.isNumber {
                run.text = " " + run.text
            }
            text += run.text
            runs.append((run.text.count, run))
        }
        return segmenter.add(text).compactMap { utterance(for: $0) }
    }

    /// Ends the utterance at a pause. `speechEnd` is where the pause detector heard speech stop.
    mutating func flush(speechEnd: Double? = nil) -> Utterance? {
        defer { runs = [] }
        guard let piece = segmenter.flush(), var result = utterance(for: piece) else { return nil }
        if let speechEnd, speechEnd > result.start { result.end = min(result.end, speechEnd) }
        return result
    }

    private mutating func utterance(for piece: TextSegmenter.Piece) -> Utterance? {
        var remaining = piece.consumed
        var used: [Run] = []
        while remaining > 0, let first = runs.first {
            if !first.run.text.allSatisfy(\.isWhitespace) { used.append(first.run) }
            if first.count > remaining {
                runs[0].count -= remaining
                remaining = 0
            } else {
                remaining -= first.count
                runs.removeFirst()
            }
        }
        guard let first = used.first, let last = used.last else { return nil }
        let confidences = used.compactMap(\.confidence)
        return Utterance(
            text: piece.text, start: first.start, end: last.end,
            confidence: confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count))
    }
}
