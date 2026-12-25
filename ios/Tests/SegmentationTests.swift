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

    // MARK: Without spaces

    private static let unspaced: [(Language, String, [String])] = [
        (.chinese, "你好，很高兴认识你。请问火车站在哪里？我们三点见，好吗！谢谢。",
         ["你好，很高兴认识你。", "请问火车站在哪里？", "我们三点见，", "好吗！谢谢。"]),
        (.japanese, "今日は東京へ行きます。駅はどこですか？ありがとうございます！",
         ["今日は東京へ行きます。", "駅はどこですか？", "ありがとうございます！"]),
        (.japanese, "彼は「もう行きません。」本当です。", ["彼は「もう行きません。」", "本当です。"]),
        (.chinese, "他说（我不去！）然后走了。", ["他说（我不去！）", "然后走了。"]),
    ]

    @Test(arguments: unspaced, [1, 2, 3, 5, 7, 100])
    func chineseAndJapaneseSplitWithoutSpacesInAnyChunking(_ example: (Language, String, [String]), size: Int) {
        let (language, text, expected) = example
        let characters = Array(text)
        let chunks = stride(from: 0, to: characters.count, by: size).map {
            String(characters[$0..<min($0 + size, characters.count)])
        }
        #expect(split(chunks, .spoken(language)) == expected)
    }

    @Test func recognizedChineseAndJapaneseSplitAtSentences() {
        #expect(split(["请问火车站在哪里？我们三点见，好吗？", "谢谢你。"], .recognized(.chinese))
            == ["请问火车站在哪里？", "我们三点见，好吗？", "谢谢你。"])
        #expect(split(["駅はどこですか？三時に、駅の前で会いましょう。"], .recognized(.japanese))
            == ["駅はどこですか？", "三時に、駅の前で会いましょう。"])
    }

    @Test(arguments: [1, 2, 3, 50])
    func koreanSplitsAtSpacesLikeEnglish(size: Int) {
        let characters = Array("안녕하세요. 어디로 갈까요? 저는 역에서 기다릴게요.")
        let chunks = stride(from: 0, to: characters.count, by: size).map {
            String(characters[$0..<min($0 + size, characters.count)])
        }
        #expect(split(chunks, .spoken(.korean)) == ["안녕하세요. 어디로 갈까요?", "저는 역에서 기다릴게요."])
    }

    @Test func wideMarksInsideNumbersDoNotSplit() {
        #expect(split(["我们明天下午3：", "30在车站见。"], .spoken(.chinese)) == ["我们明天下午3：30在车站见。"])
        #expect(split(["我想要的是第三，不是第二。"], .spoken(.chinese)) == ["我想要的是第三，", "不是第二。"])
    }

    @Test func longChineseAndJapaneseAreCutBetweenWords() {
        for (language, text) in [
            (Language.chinese, "我昨天在火车站旁边的咖啡店里遇到了一个很多年没有见过面的老朋友然后我们一起去吃了晚饭"),
            (.japanese, "昨日は駅の近くの喫茶店で長い間会っていなかった友達に偶然会ったので一緒に晩ご飯を食べに行きませんかと言いました"),
        ] {
            let rules = TextSegmenter.Rules.spoken(language)
            let pieces = split([text], rules)
            #expect(pieces.count > 1)
            #expect(pieces.joined() == text)
            #expect(pieces.allSatisfy { $0.count <= rules.maximum })
            #expect(split(text.map(String.init), rules) == pieces)
        }
    }

    /// The limit falls inside the last word at some of these lengths.
    @Test(arguments: 0..<12)
    func aJapaneseEndingStaysWithItsVerb(padding: Int) {
        let text = String(repeating: "人", count: 15 + padding) + "と明日の朝に東京へ行きませんか？"
        let pieces = split([text], .spoken(.japanese))
        #expect(pieces.joined() == text)
        #expect(pieces.last?.hasSuffix("行きませんか？") == true, "\(pieces)")
    }

    @Test(arguments: ["東京都渋谷区神宮前三丁目国際交流会館第一会議室入口付近集合予定時刻変更",
                      "インターナショナルコミュニケーションセンタープロジェクトマネージャー"])
    func anEarlyJapanesePhraseBoundaryDoesNotWin(rest: String) throws {
        let text = "私はとても" + rest
        let pieces = split([text], .spoken(.japanese))
        #expect(pieces.joined() == text)
        #expect(try #require(pieces.first).count >= 30, "\(pieces)")
    }

    @Test func onlyThaiSplitsAtPhraseSpaces() {
        for language in Language.allCases {
            #expect((TextSegmenter.Rules.spoken(language).spaceMinimum != nil) == (language == .thai))
            #expect((TextSegmenter.Rules.recognized(language).spaceMinimum != nil) == (language == .thai))
        }
    }

    @Test func germanSplitsAfterANumber() {
        for rules in [TextSegmenter.Rules.spoken(.german), .recognized(.german)] {
            #expect(split(["Wir waren dort im Jahr 2026. Es war toll."], rules)
                == ["Wir waren dort im Jahr 2026.", "Es war toll."])
        }
    }

    @Test func assemblerAddsSpacesOnlyBetweenWords() {
        func join(_ language: Language, _ parts: String...) -> String? {
            var assembler = UtteranceAssembler(language: language)
            for part in parts { _ = assembler.append([.init(text: part, start: 0, end: 1)]) }
            return assembler.flush()?.text
        }
        #expect(join(.chinese, "我们在", "车站") == "我们在车站")
        #expect(join(.japanese, "駅で", "会う") == "駅で会う")
        #expect(join(.korean, "역에서", "만나요") == "역에서 만나요")
        #expect(Language.allCases.filter { !$0.separatesWords } == [.japanese, .chinese, .thai])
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
