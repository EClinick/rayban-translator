#if DEBUG
import Foundation

/// A scripted conversation for trying the interface in the simulator, where recognition does not run.
/// Launch with the argument `-demo`. Recognition and translation are scripted; the voice is real.
enum Demo {
    @TaskLocal static var isOn = ProcessInfo.processInfo.arguments.contains("-demo")

    static func pipeline(_ voice: any TextToSpeech) -> (any SpeechToSpeech)? {
        guard isOn else { return nil }
        return LocalPipeline(speechToText: ScriptedSpeech(lines: script.map(\.0)),
                             translator: ScriptedTranslator(answers: Dictionary(uniqueKeysWithValues: script)),
                             textToSpeech: voice)
    }

    private static let script = [
        ("สวัสดีครับ ยินดีที่ได้รู้จัก", "Hello, it's nice to meet you."),
        ("สถานีรถไฟอยู่ใกล้ที่นี่ไหมครับ", "Is the train station near here?"),
        ("เดินตรงไปสองช่วงตึก แล้วเลี้ยวซ้ายที่ร้านกาแฟ", "Walk straight for two blocks, then turn left at the coffee shop."),
    ]
}

struct ScriptedSpeech: SpeechToText {
    let name = "scripted"
    let mode = RecognitionMode.onDevice
    let lines: [String]
    var pause = Duration.seconds(3)

    func events(from audio: AsyncStream<AudioChunk>, language: Language) -> AsyncThrowingStream<RecognitionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                for line in lines {
                    for end in stride(from: 6, to: line.count, by: 6) {
                        continuation.yield(.transcript(Transcript(text: String(line.prefix(end)), isFinal: false)))
                        try await Task.sleep(for: pause / 20)
                    }
                    let now = uptime()
                    continuation.yield(.transcript(Transcript(text: line, isFinal: true, speechStart: now - 2, speechEnd: now - 0.5)))
                    try await Task.sleep(for: pause)
                }
                for await _ in audio {}
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct ScriptedTranslator: Translator {
    let name = "scripted"
    let answers: [String: String]

    func prepare(from source: Language, to target: Language) async throws {}

    func translate(_ text: String, from source: Language, to target: Language)
        -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard let answer = answers[text] else {
                    return continuation.finish(throwing: TranslationFailure.streamEndedEarly)
                }
                continuation.yield(.serving(name: name, insteadBecause: nil))
                for word in answer.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
                    try await Task.sleep(for: .milliseconds(30))
                    continuation.yield(.delta((word.offset == 0 ? "" : " ") + word.element))
                }
                continuation.yield(.usage(TokenUsage(model: name, inputTokens: 90, outputTokens: 12)))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
