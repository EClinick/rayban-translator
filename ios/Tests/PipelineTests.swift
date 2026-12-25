import Foundation
import Testing
@testable import RayBanTranslator

private struct InstantVoice: TextToSpeech {
    let name = "fake"
    func prepare(_ language: Language) async {}
    func speak(_ text: String, language: Language) -> AsyncThrowingStream<SpeechOutputEvent, any Error> {
        AsyncThrowingStream { $0.yield(.started(at: uptime())); $0.finish() }
    }
}

private struct FailingTranslator: Translator {
    let name = "failing"
    let failure: TranslationFailure
    var textFirst = false
    func prepare(from source: Language, to target: Language) async throws { throw failure }
    func translate(_ text: String, from source: Language, to target: Language) -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream {
            if textFirst { $0.yield(.delta("half")) }
            $0.finish(throwing: failure)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PipelineTests {
    private let answers = ["หนึ่ง": "The first sentence is here, and it has two clauses.", "สอง": "Second."]

    private func collect(_ pipeline: some SpeechToSpeech) async throws -> [ConversationEvent] {
        var events: [ConversationEvent] = []
        for try await event in pipeline.run(audio: AsyncStream { $0.finish() }, from: .thai, to: .english) {
            events.append(event)
        }
        return events
    }

    private func timings(_ events: [ConversationEvent]) -> [UtteranceTiming] {
        events.compactMap { if case .finished(_, let timing) = $0 { timing } else { nil } }
    }

    @Test func everyPhraseIsTranslatedSpokenAndTimed() async throws {
        let pipeline = LocalPipeline(
            speechToText: ScriptedSpeech(lines: ["หนึ่ง", "สอง"], pause: .milliseconds(20)),
            translator: ScriptedTranslator(answers: answers), textToSpeech: InstantVoice(), outputLatency: { 0.2 })
        let events = try await collect(pipeline)
        let timings = timings(events)
        #expect(timings.count == 2)
        for timing in timings {
            #expect(timing.error == nil)
            #expect(timing.usage?.inputTokens == 90)
            #expect(timing.milliseconds(.playout) == 200)
            for stage in LatencyStage.allCases { #expect((timing.milliseconds(stage) ?? -1) >= 0, "\(stage)") }
        }
        // The first clause was spoken before the whole translation had arrived.
        #expect(try #require(timings[0].ttsFirstAudio) < #require(timings[0].translationDone))
        let spoken = events.filter { if case .speaking(true) = $0 { true } else { false } }
        #expect(spoken.count == 3)
    }

    @Test func aFailedPhraseDoesNotEndTheConversation() async throws {
        let pipeline = LocalPipeline(
            speechToText: ScriptedSpeech(lines: ["unknown", "สอง"], pause: .milliseconds(20)),
            translator: ScriptedTranslator(answers: answers), textToSpeech: InstantVoice())
        let timings = timings(try await collect(pipeline))
        #expect(timings.map { $0.error == nil } == [false, true])
    }

    @Test func fallbackAnswersAndPausesThePlanAfterALimit() async throws {
        let translator = FallbackTranslator(FailingTranslator(failure: .usageLimit), backup: ScriptedTranslator(answers: answers))
        for _ in 0..<2 {
            var events: [TranslationEvent] = []
            for try await event in translator.translate("สอง", from: .thai, to: .english) { events.append(event) }
            #expect(events.first == .serving(name: "scripted", insteadBecause: TranslationFailure.usageLimit.localizedDescription))
            #expect(events.contains(.delta("Second.")))
        }
    }

    @Test func fallbackNeverRepeatsTextThatWasAlreadyShown() async {
        let translator = FallbackTranslator(FailingTranslator(failure: .streamEndedEarly, textFirst: true),
                                            backup: ScriptedTranslator(answers: answers))
        await #expect(throws: TranslationFailure.streamEndedEarly) {
            for try await _ in translator.translate("สอง", from: .thai, to: .english) {}
        }
    }

    @Test func stubsExplainThemselves() async {
        for service in CloudSpeechService.allCases {
            await #expect(throws: CloudSpeechStub.NotImplemented.self) { try await collect(CloudSpeechStub(service: service)) }
        }
    }

    @Test func echoGateClosesOnlyForThePhoneSpeaker() {
        let gate = EchoGate()
        gate.setSpeaking(true)
        #expect(!gate.isClosed)
        gate.setPhoneSpeaker(true)
        #expect(gate.isClosed)
        gate.setSpeaking(false)
        #expect(gate.isClosed)
    }

    @Test func voicesExistAndSpeechPlays() async throws {
        #expect(SystemVoice.voice(for: .thai)?.name.contains("Kanya") == true)
        #expect(SystemVoice.voice(for: .english)?.language == "en-US")
        var started = false
        // Needs the simulator to have the Mac's microphone permission, or playback stalls.
        for try await _ in SystemVoice().speak("ok", language: .english) { started = true }
        #expect(started)
    }

    @Test(arguments: Language.allCases)
    func everyLanguageIsComplete(_ language: Language) throws {
        #expect(language.locale.language.languageCode?.identifier == language.rawValue)
        #expect(language.locale.region != nil)
        #expect(Language.allCases.filter { $0.name == language.name || $0.promptName == language.promptName } == [language])
        let voice = try #require(SystemVoice.voice(for: language))
        #expect(voice.language.hasPrefix(language.rawValue + "-"))
        if language.needsExactRegion { #expect(voice.language == language.locale.identifier(.bcp47)) }
        #expect(!SystemVoice.warmUp(language).isEmpty)
        #expect(MicTest.wordCount(MicTest.passage(language), language: language) > 15)
    }

    @Test func theLanguagesAreTheTwelveAgreed() {
        #expect(Set(Language.allCases.map { $0.locale.identifier(.bcp47) }) == [
            "en-US", "th-TH", "ja-JP", "zh-CN", "es-MX", "fr-FR", "it-IT", "ko-KR", "vi-VN", "id-ID", "de-DE", "pt-BR"])
    }

    @Test func thaiWordsAreCounted() {
        #expect(MicTest.wordCount("วันนี้อากาศดีมาก") >= 3)
        #expect(MicTest.wordCount("") == 0)
    }

    @Test func recordingsAreSavedAsWAV() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try MicTest.save(AudioChunk(samples: [Float](repeating: 0.1, count: 16_000), sampleRate: 16_000, endTime: 0), to: file)
        #expect(try Data(contentsOf: file).count > 32_000)
    }
}
