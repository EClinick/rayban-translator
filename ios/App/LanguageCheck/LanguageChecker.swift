import Foundation

/// One part of a language's check and how it went.
struct LanguageCheckStep: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case clip
        case recognition
        case toEnglish = "to-english"
        case fromEnglish = "from-english"
        case voice
    }

    let kind: Kind
    /// What did the work, such as `apple-translation` or the name of a voice.
    var engine: String
    var passed = false
    var milliseconds = 0
    var text: String?
    /// How close the recognized text is to the sentence in the clip, from 0 to 1.
    var similarity: Double?
    var error: String?
    var code: String?

    var id: String { "\(kind.rawValue) \(engine)" }
}

/// Runs a language through the real engines: a clip through recognition, the result to English and
/// back, and the answer through the voice. A step that fails does not stop the later ones.
struct LanguageChecker: Sendable {
    struct Mismatch: Error, LocalizedError {
        let similarity: Double
        let expected: String
        var errorDescription: String? {
            "Only \(similarity.formatted(.percent.precision(.fractionLength(0)))) like the clip, which says: \(expected)"
        }
    }

    struct NoText: Error, LocalizedError {
        var errorDescription: String? { "The answer was empty." }
    }

    struct TimedOut: Error, LocalizedError {
        let limit: Duration
        var errorDescription: String? { "No answer after \(limit.formatted(.units(allowed: [.seconds], width: .wide)))." }
    }

    /// Recognizers differ in spelling, spacing and numerals, so this only rejects what is clearly wrong.
    static let enough = 0.6

    var sentence: @Sendable (Language) throws -> String = { try LanguageClip.text($0) }
    var clip: @Sendable (Language) async throws -> LanguageClip = LanguageClip.load
    var recognize: @Sendable (AudioChunk, Language) async throws -> MicTest.Heard = MicTest.recognize
    var translators: [any Translator] = [AppleTranslator()]
    /// Says the text, or only renders it.
    var speak: @Sendable (String, Language) async throws -> Void = { _ = try await SystemVoice.synthesize($0, language: $1) }
    var limit = Duration.seconds(45)

    /// Each step as soon as it is done. Problems are in the steps, so this throws only `CancellationError`.
    func steps(_ language: Language) -> AsyncThrowingStream<LanguageCheckStep, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(language) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ language: Language, report: (LanguageCheckStep) -> Void) async throws {
        var recognized: String?
        let loading = try await step(.clip, "clip") { step in
            _ = try sentence(language)
            let clip = try await clip(language)
            step.engine = clip.source.rawValue
            return (clip.text, clip.audio)
        }
        report(loading.step)
        // Without the sentence there is nothing to compare, translate or say. The clip's step has the reason.
        guard let expected = try? sentence(language) else { return }

        if let audio = loading.value {
            let hearing = try await step(.recognition, "apple") { step in
                let heard = try await recognize(audio, language)
                step.engine = heard.mode.rawValue
                step.similarity = LanguageClip.similarity(heard.text, expected)
                return (heard.text, heard.text)
            } check: { step in
                let similarity = step.similarity ?? 0
                if similarity < Self.enough { throw Mismatch(similarity: similarity, expected: expected) }
            }
            recognized = hearing.step.passed ? hearing.value : nil
            report(hearing.step)
        }

        var answer: String?
        // English is checked as the other half of every other language.
        if language != .english {
            for translator in translators {
                let english = try await translate(.success(recognized ?? expected), .toEnglish, translator, language, .english)
                report(english)
                let source = english.passed ? english.text : nil
                let back = try await translate(Result { try source ?? sentence(.english) }, .fromEnglish, translator, .english, language)
                report(back)
                if back.passed { answer = answer ?? back.text }
            }
        }

        let voice = SystemVoice.voice(for: language)
        let spoken = answer ?? expected
        report(try await step(.voice, voice?.name ?? "no voice") { _ in
            try await speak(spoken, language)
            return (spoken, ())
        }.step)
    }

    private func translate(_ text: Result<String, any Error>, _ kind: LanguageCheckStep.Kind, _ translator: any Translator,
                           _ source: Language, _ target: Language) async throws -> LanguageCheckStep {
        try await step(kind, translator.name) { _ in
            let text = try text.get()
            try await translator.prepare(from: source, to: target)
            var answer = ""
            for try await event in translator.translate(text, from: source, to: target) {
                if case .delta(let delta) = event { answer += delta }
            }
            try Task.checkCancellation()
            guard !answer.allSatisfy(\.isWhitespace) else { throw NoText() }
            return (answer, ())
        }.step
    }

    private func step<Value: Sendable>(
        _ kind: LanguageCheckStep.Kind, _ engine: String,
        _ work: @escaping @Sendable (inout LanguageCheckStep) async throws -> (String, Value),
        check: (LanguageCheckStep) throws -> Void = { _ in }
    ) async throws -> (step: LanguageCheckStep, value: Value?) {
        try Task.checkCancellation()
        let began = uptime()
        var step = LanguageCheckStep(kind: kind, engine: engine)
        var value: Value?
        do {
            let (done, result) = try await withLimit { [step] in
                var step = step
                let (text, value) = try await work(&step)
                step.text = text
                return (step, value)
            }
            step = done
            value = result
            try check(step)
            step.passed = true
        } catch {
            try Task.checkCancellation()
            step.error = error.localizedDescription
            step.code = AppleTranslationProblem.code(error)
        }
        step.milliseconds = Int(((uptime() - began) * 1000).rounded())
        return (step, value)
    }

    private func withLimit<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask(operation: work)
            group.addTask { [limit] in
                try await Task.sleep(for: limit)
                throw TimedOut(limit: limit)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}
