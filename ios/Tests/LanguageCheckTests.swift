import Foundation
import Testing
@testable import RayBanTranslator

private struct Echo: Translator {
    var name = "echo"
    var failure: TranslationFailure?
    func prepare(from source: Language, to target: Language) async throws {}
    func translate(_ text: String, from source: Language, to target: Language) -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream {
            if failure == nil { $0.yield(.delta("\(target.rawValue): \(text)")) }
            $0.finish(throwing: failure)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct LanguageCheckTests {
    private func checker(hears: String? = nil, _ translators: [any Translator] = [Echo()]) -> LanguageChecker {
        LanguageChecker(
            clip: { LanguageClip(text: try LanguageClip.text($0), audio: AudioChunk(samples: [0], sampleRate: 16_000, endTime: 0),
                                 source: .bundled) },
            recognize: { _, language in MicTest.Heard(text: try hears ?? LanguageClip.text(language)) },
            translators: translators, speak: { _, _ in })
    }

    private func steps(_ checker: LanguageChecker, _ language: Language) async throws -> [LanguageCheckStep] {
        var steps: [LanguageCheckStep] = []
        for try await step in checker.steps(language) { steps.append(step) }
        return steps
    }

    @Test func everyStepRunsWithEveryTranslator() async throws {
        let steps = try await steps(checker([Echo(), Echo(name: "other")]), .chinese)
        #expect(steps.map(\.kind) == [.clip, .recognition, .toEnglish, .fromEnglish, .toEnglish, .fromEnglish, .voice])
        #expect(steps.allSatisfy { $0.passed && $0.error == nil })
        #expect(try steps[2].text == "en: \(LanguageClip.text(.chinese))")
        #expect(try steps[3].text == "zh: en: \(LanguageClip.text(.chinese))")
        #expect(steps.last?.text == steps[3].text)
        #expect(Set(steps.map(\.id)).count == steps.count)
    }

    @Test func aFailureIsReportedAndTheRestStillRuns() async throws {
        let steps = try await steps(checker(hears: "完全不同", [Echo(failure: .usageLimit)]), .chinese)
        #expect(steps.map(\.passed) == [true, false, false, false, true])
        #expect(steps[1].text == "完全不同")
        #expect(try steps[1].error?.contains(LanguageClip.text(.chinese)) == true)
        #expect(steps[2].error == TranslationFailure.usageLimit.localizedDescription)
        #expect(steps[2].code?.contains("TranslationFailure") == true)
        #expect(try steps.last?.text == LanguageClip.text(.chinese))
    }

    @Test func aMissingSentenceIsAFailedStep() async throws {
        var checker = checker()
        checker.sentence = { language in
            guard language == .chinese else { throw LanguageClip.NoSentence(language: language) }
            return "你好"
        }
        let thai = try await steps(checker, .thai)
        #expect(thai.map(\.kind) == [.clip] && thai.first?.passed == false)
        #expect(thai.first?.error == LanguageClip.NoSentence(language: .thai).localizedDescription)
        // Only the way back from English needs the English sentence, and only without a translation.
        checker.translators = [Echo(failure: .usageLimit)]
        let chinese = try await steps(checker, .chinese)
        #expect(chinese.first { $0.kind == .fromEnglish }?.error == LanguageClip.NoSentence(language: .english).localizedDescription)
    }

    @Test func aDamagedSentenceFileIsAnError() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: LanguageClip.NoSentence.self) { try LanguageClip.text(.thai, in: nil) }
        #expect(throws: (any Error).self) { try LanguageClip.text(.thai, in: file) }
        try Data(#"{"en": {"text": "Hello"}}"#.utf8).write(to: file)
        #expect(try LanguageClip.text(.english, in: file) == "Hello")
        #expect(throws: LanguageClip.NoSentence.self) { try LanguageClip.text(.thai, in: file) }
        try Data("{".utf8).write(to: file)
        #expect(throws: DecodingError.self) { try LanguageClip.text(.english, in: file) }
    }

    @Test func englishNeedsNoTranslation() async throws {
        #expect(try await steps(checker(), .english).map(\.kind) == [.clip, .recognition, .voice])
    }

    @Test func aStepThatHangsIsGivenUp() async throws {
        var checker = checker()
        checker.limit = .milliseconds(50)
        checker.speak = { _, _ in try await Task.sleep(for: .seconds(60)) }
        #expect(try await steps(checker, .french).last?.error?.contains("No answer") == true)
    }

    @Test func textsAreComparedLoosely() {
        #expect(LanguageClip.similarity("Où est la gare ?", "ou est la gare") == 1)
        #expect(LanguageClip.similarity("请问，火车站在哪里？", "请问火车站在哪里") == 1)
        #expect(LanguageClip.similarity("I'd like to buy a ticket", "I would like to buy a ticket") > LanguageChecker.enough)
        #expect(LanguageClip.similarity("Where is the station?", "Good morning everyone") < LanguageChecker.enough)
        #expect(LanguageClip.similarity("", "a") == 0)
    }

    @Test(arguments: Language.allCases)
    func everyLanguageHasASentenceAndAudio(_ language: Language) async throws {
        #expect(try LanguageClip.text(language) != MicTest.passage(language))
        let clip = try await LanguageClip.load(language)
        let seconds = Double(clip.audio.samples.count) / clip.audio.sampleRate
        #expect(seconds > 1.5 && seconds < 9)
        #expect(!SoundLevel(clip.audio.samples).isNearSilence)
    }

    /// What happens in a build without the recordings.
    @Test func aClipCanBeMadeByTheVoice() async throws {
        let audio = try await SystemVoice.synthesize(try LanguageClip.text(.chinese), language: .chinese)
        #expect(audio.sampleRate == 16_000 && audio.samples.count > 16_000)
        #expect(!SoundLevel(audio.samples).isNearSilence)
    }

    @MainActor @Test func theReportIsSavedForSharing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let check = LanguageCheck(folder: folder)
        check.run([.chinese, .thai], with: checker([Echo(failure: .usageLimit)])) { _ in ("needsDownload", "online") }
        await check.wait()
        #expect(check.running == nil && check.problem == nil)
        #expect(check.summary == "0 of 2 passed")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: #require(check.file))) as? [String: Any]
        let languages = try #require(json?["languages"] as? [[String: Any]])
        #expect(languages.map { $0["language"] as? String } == ["zh", "th"])
        #expect(languages[0]["offlineTranslation"] as? String == "needsDownload")
        let steps = try #require(languages[0]["steps"] as? [[String: Any]])
        #expect(steps.contains { ($0["error"] as? String)?.isEmpty == false && ($0["code"] as? String)?.isEmpty == false })
    }
}
