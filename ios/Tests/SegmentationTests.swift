import Foundation
import Testing
@testable import RayBanTranslator

struct SegmentationTests {
    private func split(_ parts: [String], _ rules: TextSegmenter.Rules) -> [String] {
        var segmenter = TextSegmenter(rules)
        var pieces = parts.flatMap { segmenter.add($0) }
        if let rest = segmenter.flush() { pieces.append(rest) }
        return pieces.map(\.text)
    }

    @Test func recognizedEnglishSplitsAtSentences() {
        #expect(split(["Where is the station? I need to go. Now"], .recognized(.english))
            == ["Where is the station?", "I need to go.", "Now"])
    }

    @Test func finalizedTextMayEndWithItsStop() {
        var segmenter = TextSegmenter(.recognized(.english))
        #expect(segmenter.add("Where is it now?").map(\.text) == ["Where is it now?"])
        #expect(segmenter.flush() == nil)
    }

    @Test func numbersAndAbbreviationsDoNotEndSentences() {
        #expect(split(["It costs about 3.50 at Dr. Smith's place. Thanks"], .recognized(.english))
            == ["It costs about 3.50 at Dr. Smith's place.", "Thanks"])
    }

    @Test func shortSentencesStayWithTheNext() {
        #expect(split(["No. I would rather walk."], .recognized(.english)) == ["No. I would rather walk."])
    }

    @Test func streamedClausesComeOutBeforeTheEnd() {
        var segmenter = TextSegmenter(.spoken(.english))
        #expect(segmenter.add("Walk straight for two").isEmpty)
        #expect(segmenter.add(" blocks,").isEmpty)
        #expect(segmenter.add(" then turn").map(\.text) == ["Walk straight for two blocks,"])
        #expect(segmenter.flush()?.text == "then turn")
    }

    @Test func streamedStopWaitsForWhatFollows() {
        #expect(split(["The price is 3.", "5 dollars. ", "OK"], .spoken(.english)) == ["The price is 3.5 dollars.", "OK"])
    }

    @Test func thaiSplitsAtPhraseSpacesButNotAroundNumbers() {
        #expect(split(["สวัสดีครับวันนี้ ราคา 100 บาทเท่านั้น ขอบคุณครับ"], .spoken(.thai))
            == ["สวัสดีครับวันนี้", "ราคา 100 บาทเท่านั้น", "ขอบคุณครับ"])
    }

    @Test func longTextWithoutBoundariesIsCutAtAWord() {
        let text = String(repeating: "word ", count: 40)
        let pieces = split([text], .spoken(.english))
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.count <= 70 && $0.hasPrefix("word") && $0.hasSuffix("word") })
        let thai = String(repeating: "เดินตรงไปแล้วเลี้ยวซ้าย", count: 6)
        let thaiPieces = split([thai], .spoken(.thai))
        #expect(thaiPieces.count > 1)
        #expect(thaiPieces.joined() == thai)
    }

    @Test func nothingIsLostWhateverTheChunking() {
        let text = "Hello there, my friend. How are you today? I am 2.5 metres away; come closer: now!"
        let whole = split([text], .spoken(.english)).joined(separator: " ")
        #expect(split(text.map(String.init), .spoken(.english)).joined(separator: " ") == whole)
        #expect(whole == text)
    }

    @Test func assemblerKeepsTimesAndConfidence() {
        var assembler = UtteranceAssembler(language: .english)
        #expect(assembler.append([.init(text: "Where is", start: 1, end: 1.5, confidence: 0.8)]).isEmpty)
        let done = assembler.append([
            .init(text: "the station?", start: 1.5, end: 2, confidence: 0.6),
            .init(text: " I need", start: 2.4, end: 3, confidence: 1),
        ])
        #expect(done.map(\.text) == ["Where is the station?"])
        #expect(done.first?.start == 1)
        #expect(done.first?.end == 2)
        #expect(abs((done.first?.confidence ?? 0) - 0.7) < 0.001)
        let rest = assembler.flush(speechEnd: 2.9)
        #expect(rest == .init(text: "I need", start: 2.4, end: 2.9, confidence: 1))
        #expect(!assembler.hasPending)
    }

    @Test func pauseDetectorFindsTheEndOfSpeech() throws {
        var detector = PauseDetector(silence: 0.4)
        let rate = 16_000.0
        func noise(_ seconds: Double, _ amplitude: Float) -> [Float] {
            (0..<Int(seconds * rate)).map { sin(Float($0) * 0.3) * amplitude }
        }
        #expect(detector.add(noise(1, 0.001), sampleRate: rate) == nil)
        #expect(detector.add(noise(1, 0.1), sampleRate: rate) == nil)
        #expect(detector.add(noise(0.3, 0.001), sampleRate: rate) == nil)
        let detected = detector.add(noise(0.3, 0.001), sampleRate: rate)
        let pause = try #require(detected)
        #expect(abs(pause.speechEnd - 2) < 0.03)
        #expect(abs(pause.detectedAt - 2.4) < 0.03)
        #expect(detector.add(noise(2, 0.001), sampleRate: rate) == nil)
    }
}
