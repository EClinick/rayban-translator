import Foundation

/// Speech-to-speech services that could replace the whole pipeline. None is implemented: each
/// needs an API key that is billed separately from a ChatGPT plan.
enum CloudSpeechService: String, CaseIterable, Identifiable, Sendable {
    case openAIRealtime = "gpt-realtime-translate"
    case soniox = "Soniox"
    case geminiLive = "Gemini Live Translate"

    var id: String { rawValue }

    var note: String {
        switch self {
        case .openAIRealtime: "Not implemented. Needs an OpenAI API key; has no Thai output."
        case .soniox: "Not implemented. Needs a Soniox API key."
        case .geminiLive: "Not implemented. Needs a Gemini API key."
        }
    }
}

struct CloudSpeechStub: SpeechToSpeech {
    struct NotImplemented: Error, LocalizedError {
        let service: CloudSpeechService
        var errorDescription: String? { "\(service.rawValue): \(service.note)" }
    }

    let service: CloudSpeechService

    var details: [String: String] { ["backend": service.rawValue] }

    func run(audio: AsyncStream<AudioChunk>, from source: Language, to target: Language)
        -> AsyncThrowingStream<ConversationEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: NotImplemented(service: service)) }
    }
}
