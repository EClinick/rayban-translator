import Foundation
import Synchronization
import Testing
@testable import RayBanTranslator

private struct Said {
    var text: String
    var start: Double
    var end: Double
}

/// Speech whose samples carry their own time, so a fake server knows which words it was sent.
private struct Speech {
    static let rate = 16_000.0
    var words: [Said]

    /// Sentences with a pause after each. Words are 0.35 s apart, too close to be a pause.
    init(_ sentences: [[String]], pause: Double) {
        words = []
        var time = 0.5
        for sentence in sentences {
            for word in sentence {
                words.append(Said(text: word, start: time, end: time + 0.3))
                time += 0.35
            }
            time += pause
        }
    }

    var length: Double { (words.last?.end ?? 0) + 1.5 }

    func chunk(from start: Double) -> AudioChunk {
        let near = words.filter { $0.end >= start && $0.start <= start + 0.1 }
        let samples = (0..<1600).map { offset -> Float in
            let time = start + Double(offset) / Self.rate
            let isLoud = near.contains { $0.start <= time && time < $0.end }
            return Float(isLoud ? 0.1 + time / 1000 : time / 1e7)
        }
        return AudioChunk(samples: samples, sampleRate: Self.rate, endTime: 1000 + start + 0.1)
    }

    static func time(_ sample: Float) -> Double { sample > 0.05 ? (Double(sample) - 0.1) * 1000 : Double(sample) * 1e7 }
}

private final class FakeServer: ServerSpeechService {
    final class Request: ServerSpeechRequest {
        let update: @Sendable (ServerSpeechUpdate) -> Void
        let state = Mutex((heard: [Float](), isFinished: false, isCancelled: false, isAnswered: false, isKilled: false))
        init(_ update: @escaping @Sendable (ServerSpeechUpdate) -> Void) { self.update = update }
        func append(_ audio: AudioChunk) { state.withLock { $0.heard += audio.samples } }
        func finish() { state.withLock { $0.isFinished = true } }
        func cancel() { state.withLock { $0.isCancelled = true } }
        var seconds: Double { state.withLock { Double($0.heard.count) / Speech.rate } }

        /// What a recognizer makes of this audio. A word that is cut off comes out mangled.
        func words(_ speech: Speech, isFinal: Bool) -> [RecognizedWord] {
            let heard = state.withLock { $0.heard }
            guard let first = heard.first, let last = heard.last else { return [] }
            let (start, end) = (Speech.time(first), Speech.time(last) - (isFinal ? 0 : 0.8))
            return speech.words.compactMap { word in
                let share = (min(end, word.end) - max(start, word.start)) / (word.end - word.start)
                guard share > 0.3 else { return nil }
                let text = share > 0.95 ? word.text : start > word.start ? String(word.text.dropFirst()) : String(word.text.dropLast())
                guard isFinal else { return RecognizedWord(text: text + space(speech)) }
                return RecognizedWord(text: text + space(speech), start: max(word.start, start) - start,
                                      end: min(word.end, end) - start, confidence: 0.9)
            }
        }

        private func space(_ speech: Speech) -> String { speech.words[0].text.first!.isASCII ? " " : "" }
    }

    let name = "fake-server"
    let requests = Mutex<[Request]>([])
    let network = Mutex<AsyncStream<Bool>.Continuation?>(nil)
    var all: [Request] { requests.withLock { $0 } }

    func connection() -> AsyncStream<Bool> {
        AsyncStream { stream in network.withLock { $0 = stream } }
    }

    func open(_ language: Language, update: @escaping @Sendable (ServerSpeechUpdate) -> Void)
        throws(ServerSpeechFailure) -> any ServerSpeechRequest {
        let request = Request(update)
        requests.withLock { all in
            // What Apple does: a new request kills the one before it.
            if let last = all.last, last.state.withLock({ !$0.isAnswered && !$0.isCancelled }) {
                last.state.withLock { $0.isKilled = true }
            }
            all.append(request)
        }
        return request
    }
}

/// Plays speech into the recognition and lets the fake server answer, one 0.1 s step at a time.
private final class Rig {
    let speech: Speech
    let server = FakeServer()
    var events: [RecognitionEvent] = []
    /// What the server does instead of recognizing the request with this number, at this time.
    var problem: (_ request: Int, _ time: Double) -> ServerSpeechFailure? = { _, _ in nil }
    var finalDelay = 0.2
    var lostFinals: Set<Int> = []
    private final class Inbox: Sendable { let updates = Mutex<[(Int, ServerSpeechUpdate)]>([]) }
    private let inbox = Inbox()
    private(set) var recognition: RollingRecognition!
    private(set) var killed = 0
    private var finishedAt: [Int: Double] = [:]
    private(set) var time = 0.0

    init(_ speech: Speech, _ language: Language = .english, policy: RollingRecognition.Policy = .init()) {
        self.speech = speech
        recognition = RollingRecognition(
            service: server, language: language, policy: policy,
            update: { [inbox] id, update in inbox.updates.withLock { $0.append((id, update)) } },
            emit: { [weak self] in self?.events.append($0) })
    }

    func play(until end: Double, atEachStep: (Rig) throws -> Void = { _ in }) throws {
        while time < end {
            try recognition.hear(speech.chunk(from: time))
            time += 0.1
            try answer()
            try atEachStep(self)
        }
    }

    func finish() throws {
        recognition.finish()
        while !recognition.isFinished {
            time += 0.1
            try recognition.advance(to: 1000 + time)
            try answer()
            try #require(time < speech.length + 60)
        }
        #expect(killed == 0)
    }

    private func answer() throws {
        for (index, request) in server.all.enumerated() where !request.state.withLock({ $0.isAnswered || $0.isCancelled }) {
            let (isFinished, isKilled) = request.state.withLock { ($0.isFinished, $0.isKilled) }
            let answer = { (update: ServerSpeechUpdate) in
                request.state.withLock { $0.isAnswered = true }
                request.update(update)
            }
            if isKilled {
                killed += 1
                answer(.failed(.other("kAFAssistantErrorDomain 209")))
            } else if let failure = problem(index, time) {
                answer(.failed(failure))
            } else if isFinished, lostFinals.contains(index) {
                continue
            } else if isFinished {
                let since = finishedAt[index] ?? time
                finishedAt[index] = since
                guard time - since >= finalDelay else { continue }
                answer(.text(request.words(speech, isFinal: true), endsPiece: true, isFinal: true))
            } else {
                let words = request.words(speech, isFinal: false)
                if !words.isEmpty { request.update(.text(words, isFinal: false)) }
            }
        }
        for (id, update) in inbox.updates.withLock({ let all = $0; $0 = []; return all }) { try recognition.handle(id, update) }
    }

    var finals: [Transcript] {
        events.compactMap { if case .transcript(let transcript) = $0, transcript.isFinal { transcript } else { nil } }
    }

    var statuses: [String?] { events.compactMap { if case .status(let text) = $0 { .some(text) } else { nil } } }

    /// Spaces and line breaks between utterances do not matter.
    var text: String { finals.map(\.text).joined().filter { !$0.isWhitespace } }
}

private func text(_ sentences: [[String]]) -> String { sentences.flatMap(\.self).joined() }

/// Words that are all different, so a lost or repeated one always shows.
private func words(_ count: Int) -> [String] {
    let syllables = ["ka", "to", "mi", "re", "su", "no", "ha", "lu", "ve", "do"]
    return (0..<count).map { syllables[$0 / 100 % 10] + syllables[$0 / 10 % 10] + syllables[$0 % 10] + "n" }
}

struct RollingRecognitionTests {
    @Test func everyPauseEndsARequestAndNothingIsLostOrRepeated() throws {
        let all = words(300)
        let sentences = stride(from: 0, to: 300, by: 6).map { Array(all[$0..<$0 + 6]) }
        let rig = Rig(Speech(sentences, pause: 0.7))
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.finals.map(\.text) == sentences.map { $0.joined(separator: " ") })
        #expect(rig.server.all.allSatisfy { $0.seconds < 5 })
        #expect(rig.finals.first?.rolls == 1)
        #expect(rig.finals.last?.rolls == 50)
        #expect(rig.statuses.isEmpty)
        for (final, sentence) in zip(rig.finals, stride(from: 5, to: 300, by: 6)) {
            #expect(abs(try #require(final.speechEnd) - 1000 - rig.speech.words[sentence].end) < 0.1)
        }
    }

    /// Nobody pauses for more than two minutes, so requests are cut in the middle of speech. The
    /// later start shifts the cut through every part of a word.
    @Test(arguments: Array(stride(from: 0.0, to: 0.35, by: 0.05)))
    func speechWithoutPausesIsCutBeforeAppleLimitWithoutLossOrRepetition(shift: Double) throws {
        var speech = Speech([words(400)], pause: 0)
        for index in speech.words.indices { speech.words[index].start += shift; speech.words[index].end += shift }
        let rig = Rig(speech)
        try rig.play(until: speech.length)
        try rig.finish()
        #expect(rig.text == text([words(400)]))
        // The last one starts in the silence at the end.
        #expect(rig.server.all.count == 4)
        #expect(rig.server.all.allSatisfy { $0.seconds < 55 })
    }

    @Test func thaiIsCutWithoutLossOrRepetition() throws {
        let some = ["สวัสดี", "วันนี้", "อากาศ", "ตลาด", "ผลไม้", "กลับบ้าน", "สถานี", "รถไฟ", "ตอนเย็น", "เดินเล่น", "ด้วยกัน"]
        let phrase = (0..<200).map { some[($0 * $0 + $0 / 11) % some.count] }
        let rig = Rig(Speech([phrase], pause: 0), .thai)
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == phrase.joined())
        #expect(rig.recognition.rolls >= 1)
    }

    @Test(arguments: [
        (Language.chinese, ["今天", "天气", "很好", "市场", "水果", "回家", "车站", "火车", "晚上", "散步", "一起"]),
        (.japanese, ["今日", "とても", "天気", "市場", "くだもの", "帰る", "駅前", "電車", "夕方", "さんぽ", "一緒"]),
    ])
    func unspacedSpeechIsCutWithoutLossOrRepetition(language: Language, some: [String]) throws {
        let phrase = (0..<200).map { some[($0 * $0 + $0 / 11) % some.count] }
        let rig = Rig(Speech([phrase], pause: 0), language)
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == phrase.joined())
        #expect(rig.recognition.rolls >= 1)
        // `rig.text` ignores spaces, so look for them here, in partial text too.
        for case .transcript(let transcript) in rig.events { #expect(!transcript.text.contains(" ")) }
    }

    @Test func aLongRequestEndsAtAShortGap() throws {
        let all = words(80)
        let rig = Rig(Speech([Array(all[..<30]), Array(all[30...])], pause: 0.2))
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text([all]))
        #expect(abs(rig.server.all[0].seconds - rig.speech.words[29].end) < 0.4)
    }

    @Test func lateFinalsKeepTheirOrder() throws {
        let sentences = stride(from: 0, to: 60, by: 3).map { Array(words(60)[$0..<$0 + 3]) }
        let rig = Rig(Speech(sentences, pause: 0.5))
        rig.finalDelay = 3
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text(sentences))
    }

    /// Repeating yourself is not the overlap.
    @Test func wordsSaidTwiceStay() throws {
        let sentences = [["yes", "yes", "exactly"], ["yes", "yes", "exactly"], ["exactly"]]
        let rig = Rig(Speech(sentences, pause: 0.6))
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text(sentences))
    }

    @Test func aRequestTheServiceEndsByItselfIsReplaced() throws {
        let rig = Rig(Speech([words(40)], pause: 0))
        try rig.play(until: rig.speech.words[20].end)
        let first = rig.server.all[0]
        first.update(.text(first.words(rig.speech, isFinal: true), isFinal: true))
        first.cancel()
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text([words(40)]))
    }

    @Test func aRequestWithoutAFinalIsSentAgain() throws {
        let sentences = [["one", "two", "three", "four", "five"], ["six", "seven", "eight", "nine", "ten"]]
        let rig = Rig(Speech(sentences, pause: 1.2))
        rig.lostFinals = [0]
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text(sentences))
        #expect(rig.statuses.isEmpty)
    }

    @Test func aFailedClosingRequestIsSentAgain() throws {
        let sentences = [["alpha", "bravo"], ["charlie", "delta", "echo"], ["foxtrot"]]
        let rig = Rig(Speech(sentences, pause: 0.6))
        var failed = false
        // Fails the first request once it has ended, before it brought any text.
        rig.problem = { [server = rig.server] request, _ in
            guard request == 0, server.all[0].state.withLock({ $0.isFinished }), !failed else { return nil }
            failed = true
            return .other("dropped")
        }
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(failed)
        #expect(rig.text == text(sentences))
    }

    // MARK: Problems

    @Test func offlineSaysSoAndRecoversWithTheMissedSpeech() throws {
        let sentences = [["one", "two", "three"], ["four", "five", "six"], ["seven", "eight", "nine"], ["ten", "eleven"]]
        let rig = Rig(Speech(sentences, pause: 1.5))
        try rig.play(until: rig.speech.words[3].start - 0.5)
        try rig.recognition.setOnline(false)
        let opened = rig.server.all.count
        try rig.play(until: rig.speech.words[8].end)
        #expect(rig.server.all.count == opened)
        #expect(rig.statuses.count == 1)
        #expect(rig.statuses.first??.contains("No internet connection. Apple recognizes English online.") == true)
        try rig.recognition.setOnline(true)
        #expect(rig.statuses.last == .some(nil))
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text(sentences))
    }

    @Test func rateLimitBacksOffLongerEachTimeAndRecovers() throws {
        let rig = Rig(Speech([words(3)], pause: 0))
        rig.problem = { _, time in time < 100 ? .rateLimited : nil }
        var openedAt: [Double] = []
        try rig.play(until: 150) { rig in
            if rig.server.all.count > openedAt.count { openedAt.append(rig.time) }
        }
        let waits = zip(openedAt.dropFirst(), openedAt).map { ($0 - $1).rounded() }
        #expect(waits.prefix(3) == [15, 30, 60])
        #expect(rig.statuses.compactMap(\.self).map { $0.contains("limit") && $0.contains("Trying again in") } == [true, true, true])
        #expect(rig.statuses.first??.contains("15 s") == true)
        #expect(rig.statuses.last == .some(nil))
    }

    /// Fails the first request once it has ended, and every later one until `end`.
    private func limit(_ rig: Rig, until end: Double) {
        rig.problem = { [server = rig.server] request, time in
            let hasEnded = request > 0 || server.all[0].state.withLock { $0.isFinished }
            return hasEnded && time < end ? .rateLimited : nil
        }
    }

    /// One word is refused before any partial text, eight after some.
    @Test(arguments: [1, 8])
    func aSentenceOutlastsALongRateLimit(count: Int) throws {
        let rig = Rig(Speech([words(count)], pause: 0))
        limit(rig, until: 80)
        try rig.play(until: 80)
        #expect(rig.finals.isEmpty)
        try rig.play(until: 120)
        #expect(rig.text == text([words(count)]))
        #expect(rig.statuses.allSatisfy { $0?.contains("lost") != true })
        #expect(rig.statuses.last == .some(nil))
    }

    @Test func speechLostAfterFiveMinutesIsReported() throws {
        let rig = Rig(Speech([words(8)], pause: 0))
        limit(rig, until: 400)
        try rig.play(until: 295)
        #expect(rig.finals.isEmpty)
        #expect(rig.statuses.last??.contains("lost") == false)
        try rig.play(until: 320)
        #expect(rig.statuses.last??.contains("limit") == true)
        #expect(rig.statuses.last??.contains("Some speech was lost") == true)
        try rig.play(until: 480)
        #expect(rig.statuses.last == .some(nil))
    }

    @Test func aBusyHourMakesRequestsLonger() throws {
        let sentences = stride(from: 0, to: 120, by: 4).map { Array(words(120)[$0..<$0 + 4]) }
        var policy = RollingRecognition.Policy()
        policy.busyHour = 5
        let rig = Rig(Speech(sentences, pause: 0.7), policy: policy)
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.text == text(sentences))
        #expect(rig.server.all.count < 13)
        #expect(rig.server.all.dropFirst(6).dropLast().allSatisfy { $0.seconds >= 9.5 })
    }

    @Test func silenceIsNotAProblem() throws {
        let rig = Rig(Speech([["hello"]], pause: 0))
        rig.problem = { request, _ in request > 0 && request % 2 == 1 ? .noSpeech : nil }
        try rig.play(until: 200)
        #expect(rig.text == "hello")
        #expect(rig.statuses.isEmpty)
        #expect(rig.server.all.count < 15)
    }

    @Test func settingsProblemsEndTheConversation() throws {
        let rig = Rig(Speech([["hello"]], pause: 0))
        rig.problem = { _, _ in .dictationOff }
        let error = #expect(throws: ServerSpeechError.self) { try rig.play(until: 1) }
        #expect(error?.localizedDescription.contains("Enable Dictation") == true)
    }

    @Test func aShortRecordingUsesOneRequestAndReportsTheFirstProblem() throws {
        let sentences = [["one", "two"], ["three", "four"]]
        let policy = RollingRecognition.Policy(retries: false, rollsAtPauses: false)
        let rig = Rig(Speech(sentences, pause: 1.5), policy: policy)
        try rig.play(until: rig.speech.length)
        try rig.finish()
        #expect(rig.server.all.count == 1)
        #expect(rig.text == text(sentences))
        #expect(throws: ServerSpeechError(failure: .offline, language: .thai)) {
            try Rig(rig.speech, .thai, policy: policy).recognition.setOnline(false)
        }
    }

    /// Some iOS versions start partial text over after a pause.
    @Test func textThatStartsOverIsAddedToWhatCameBefore() throws {
        let rig = Rig(Speech([["quiet"]], pause: 0))
        rig.finalDelay = 1000
        try rig.play(until: 0.2)
        let update = rig.server.all[0].update
        update(.text([RecognizedWord(text: "good morning")], endsPiece: true, isFinal: false))
        update(.text([RecognizedWord(text: " how are you")], endsPiece: true, isFinal: true))
        rig.server.all[0].cancel()
        try rig.play(until: 0.4)
        #expect(rig.finals.first?.text == "good morning how are you")
    }
}

struct OverlapJoinTests {
    private func word(_ text: String, _ start: Double, _ end: Double) -> RecognizedWord {
        RecognizedWord(text: text, start: start, end: end)
    }

    @Test func thaiSplitDifferentlyIsStillTheSame() {
        let old = [word("ตอน", 48, 48.4), word("หก", 48.4, 48.7), word("โมงที่หน้า", 48.7, 49.6), word("สถา", 49.6, 50)]
        let new = [word("กโมง", 48.5, 49.1), word("ที่", 49.1, 49.3), word("หน้าสถานีรถไฟ", 49.3, 50.8)]
        let (kept, rest) = OverlapJoin.join(old, new, shared: 48.5...50, keepsOld: false, separatesWords: false)
        #expect((kept + rest).map(\.text).joined() == "ตอนหกโมงที่หน้าสถานีรถไฟ")
    }

    @Test func chineseAndJapaneseJoinWithoutSpaces() {
        func join(_ old: [RecognizedWord], _ new: [RecognizedWord], _ language: Language) -> String {
            let result = OverlapJoin.join(old, new, shared: 48.5...50, keepsOld: false, separatesWords: language.separatesWords)
            return (result.old + result.new).map(\.text).joined()
        }
        #expect(join([word("我们", 48, 48.4), word("六点在", 48.4, 49), word("火车站", 49, 49.7), word("前", 49.7, 50)],
                     [word("点", 48.6, 48.8), word("在火车", 48.8, 49.5), word("站前面", 49.5, 50.2), word("见面", 50.2, 50.6)],
                     .chinese) == "我们六点在火车站前面见面")
        #expect(join([word("六時に", 48, 48.6), word("駅の", 48.6, 49), word("前で", 49, 49.5), word("会い", 49.5, 50)],
                     [word("駅", 48.6, 48.8), word("の前で", 48.8, 49.5), word("会いましょう", 49.5, 50.5)],
                     .japanese) == "六時に駅の前で会いましょう")
    }

    @Test func koreanKeepsItsSpaces() {
        let old = [word("여섯 ", 48, 48.4), word("시에 ", 48.5, 48.9), word("기차역 ", 49, 49.6), word("앞", 49.7, 50)]
        let new = [word("시에 ", 48.5, 48.9), word("기차역 ", 49, 49.6), word("앞에서 ", 49.7, 50.2), word("만나요", 50.3, 50.8)]
        let (kept, rest) = OverlapJoin.join(old, new, shared: 48.5...50, keepsOld: false,
                                            separatesWords: Language.korean.separatesWords)
        #expect((kept + rest).map(\.text).joined() == "여섯 시에 기차역 앞에서 만나요")
    }

    @Test func aMangledWordAtTheCutIsReplaced() {
        let old = [word("walk ", 47.9, 48.3), word("to ", 48.4, 48.6), word("the ", 48.6, 48.8), word("mar", 49.7, 50)]
        let new = [word("two ", 48.5, 48.6), word("the ", 48.6, 48.8), word("market ", 49.7, 50.2), word("now", 50.3, 50.5)]
        let (kept, rest) = OverlapJoin.join(old, new, shared: 48.5...50, keepsOld: false, separatesWords: true)
        #expect((kept + rest).map(\.text).joined() == "walk to the market now")
    }

    @Test func withoutTimesOnlyLongMatchesCount() {
        func join(_ old: String, _ new: String) -> String {
            let result = OverlapJoin.join([RecognizedWord(text: old)], [RecognizedWord(text: new)], shared: 0...1.5,
                                          keepsOld: true, separatesWords: true)
            return (result.old + result.new).map(\.text).joined(separator: " ")
        }
        #expect(join("we meet at the station", "the station at six") == "we meet at the station at six")
        #expect(join("we go", "go home") == "we go go home")
    }
}

struct RecognitionModeTests {
    private func mode(_ onDevice: RecognitionSupport.OnDevice, server: Bool) async throws -> RecognitionMode {
        try await RecognitionSupport(onDevice: { _ in onDevice }, server: { _ in server }).mode(for: .thai)
    }

    @Test func onlyALanguageTheIPhoneCannotDoGoesToTheServer() async throws {
        #expect(try await mode(.installed, server: true) == .onDevice)
        #expect(try await mode(.unsupported, server: true) == .server)
        await #expect(throws: SpeechModelProblem(.thai, .notInstalled)) { try await mode(.needsDownload, server: true) }
        await #expect(throws: SpeechModelProblem(.thai, .unsupported)) { try await mode(.unknown, server: true) }
        await #expect(throws: SpeechModelProblem(.thai, .unsupported)) { try await mode(.unsupported, server: false) }
    }

    @MainActor @Test func eachLanguageHasItsOwnMode() async {
        let models = SpeechModels(support: RecognitionSupport(
            onDevice: { $0 == .thai ? .unsupported : $0 == .english ? .installed : .needsDownload }, server: { _ in true }))
        for language in Language.allCases { await models.check(language) }
        #expect(models.status.count == Language.allCases.count)
        #expect(models.status[.thai] == .online)
        #expect(models.status[.english] == .installed)
        #expect(models.status[.spanish] == .needsDownload)
        #expect(models.mode(for: .thai) == .server)
        #expect(models.mode(for: .english) == .onDevice)
        #expect(models.mode(for: .spanish) == nil)
    }

    @Test func aFullModelListGivesUpALanguageThatIsNotInUse() {
        func spare(_ reserved: [String], _ language: Language, limit: Int = 3) -> String? {
            SpeechModels.spare(reserved.map(Locale.init), for: language, inUse: [.english, .japanese], limit: limit)?.identifier
        }
        #expect(spare(["en_US", "fr_FR", "de_DE"], .japanese) == "fr_FR")
        #expect(spare(["en_US", "fr_FR", "ja_JP"], .japanese) == nil)
        #expect(spare(["en_US", "fr_FR"], .japanese) == nil)
        #expect(spare(["en_US", "ja_JP"], .korean, limit: 2) == nil)
    }
}

struct ServerSpeechFailureTests {
    @Test(arguments: [
        ("kAFAssistantErrorDomain", 203, "Quota limit reached for resource: speech_api", ServerSpeechFailure.rateLimited),
        ("kAFAssistantErrorDomain", 1110, "No speech detected", .noSpeech),
        ("kLSRErrorDomain", 201, "Siri and Dictation are disabled", .dictationOff),
        ("kAFAssistantErrorDomain", 1700, "", .notAllowed),
        (NSURLErrorDomain, -1009, "The Internet connection appears to be offline.", .offline),
        ("kAFAssistantErrorDomain", 203, "Retry", .other("Retry (kAFAssistantErrorDomain 203)")),
    ])
    func appleErrorsAreSorted(domain: String, code: Int, text: String, expected: ServerSpeechFailure) {
        let error = NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text])
        #expect(ServerSpeechFailure(error) == expected)
    }

    @Test func theCauseCounts() {
        let cause = NSError(domain: "SiriSpeechErrorDomain", code: 202)
        #expect(ServerSpeechFailure(NSError(domain: "kAFAssistantErrorDomain", code: 203, userInfo: [
            NSUnderlyingErrorKey: cause])) == .rateLimited)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ServerSpeechToTextTests {
    /// Answers every request with the same words as soon as it ends.
    private struct EchoServer: ServerSpeechService {
        struct Request: ServerSpeechRequest {
            let update: @Sendable (ServerSpeechUpdate) -> Void
            func append(_ audio: AudioChunk) {}
            func finish() { update(.text([RecognizedWord(text: "สอง", start: 0.5, end: 1)], isFinal: true)) }
            func cancel() {}
        }
        let name = "apple-speech-server"
        var isOnline = true
        func connection() -> AsyncStream<Bool> { AsyncStream { $0.yield(isOnline) } }
        func open(_ language: Language, update: @escaping @Sendable (ServerSpeechUpdate) -> Void)
            throws(ServerSpeechFailure) -> any ServerSpeechRequest { Request(update: update) }
    }

    private struct Voice: TextToSpeech {
        let name = "fake"
        func prepare(_ language: Language) async {}
        func speak(_ text: String, language: Language) -> AsyncThrowingStream<SpeechOutputEvent, any Error> {
            AsyncThrowingStream { $0.yield(.started(at: uptime())); $0.finish() }
        }
    }

    @Test func thePipelineLogsTheModeAndTheRolls() async throws {
        let speech = Speech([["สอง"], ["สอง"]], pause: 1)
        let pipeline = LocalPipeline(speechToText: ServerSpeechToText(service: EchoServer()),
                                     translator: ScriptedTranslator(answers: ["สอง": "Second."]), textToSpeech: Voice())
        let audio = AsyncStream { stream in
            for time in stride(from: 0, to: speech.length, by: 0.1) {
                var chunk = speech.chunk(from: time)
                chunk.endTime = uptime() - speech.length + time
                stream.yield(chunk)
            }
            stream.finish()
        }
        var timings: [UtteranceTiming] = []
        for try await event in pipeline.run(audio: audio, from: .thai, to: .english) {
            if case .finished(_, let timing) = event { timings.append(timing) }
        }
        #expect(timings.count >= 2)
        let timing = try #require(timings.first)
        let record = LatencyRecord(timing, run: pipeline.details)
        let line = try String(decoding: JSONEncoder().encode(record), as: UTF8.self)
        #expect(line.contains("\"stt\":\"apple-speech-server\""))
        #expect(line.contains("\"stt_mode\":\"server\""))
        #expect(record.sttRolls != nil && line.contains("\"stt_rolls\":"))
        for stage in LatencyStage.allCases { #expect(record.stages[stage.rawValue] != nil, "\(stage)") }
    }

    @Test func offlineReachesTheScreenAndStoppingEndsIt() async throws {
        let speech = Speech([["สอง"]], pause: 0)
        let recognizer = ServerSpeechToText(service: EchoServer(isOnline: false))
        let audio = AsyncStream<AudioChunk> { $0.yield(speech.chunk(from: 0)) }
        for try await event in recognizer.events(from: audio, language: .thai) {
            guard case .status(let text?) = event else { continue }
            #expect(text.contains("No internet connection. Apple recognizes Thai online."))
            return
        }
        Issue.record("no status")
    }
}
