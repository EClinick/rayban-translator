import Foundation

/// Mono audio from one microphone.
struct AudioChunk: Sendable {
    var samples: [Float]
    var sampleRate: Double
    /// When the last sample was captured, in `uptime()` seconds.
    var endTime: TimeInterval
}

struct Transcript: Sendable, Equatable {
    var text: String
    var isFinal: Bool
    /// When it was said, in `uptime()` seconds. Only set on finals.
    var speechStart: TimeInterval?
    var speechEnd: TimeInterval?
    var confidence: Double?
    /// How many times recognition had moved on to a new request by then. Nil if it has no requests.
    var rolls: Int?
}

enum RecognitionEvent: Sendable, Equatable {
    case transcript(Transcript)
    /// Why nothing is recognized right now, or nil once it works again.
    case status(String?)
}

/// Streaming recognition of one language. Finals are sentences or clauses ready to translate.
/// A service that recovers from a problem by itself reports a status; an error ends the conversation.
protocol SpeechToText: Sendable {
    var name: String { get }
    var mode: RecognitionMode { get }
    func events(from audio: AsyncStream<AudioChunk>, language: Language) -> AsyncThrowingStream<RecognitionEvent, any Error>
}

enum TranslationEvent: Sendable, Equatable {
    /// Which engine is answering, and why it is not the preferred one if it is not.
    case serving(name: String, insteadBecause: String?)
    case delta(String)
    case usage(TokenUsage)
}

/// Text to text, streamed.
protocol Translator: Sendable {
    var name: String { get }
    /// Does slow one-time work ahead of the first request.
    func prepare(from source: Language, to target: Language) async throws
    func translate(_ text: String, from source: Language, to target: Language) -> AsyncThrowingStream<TranslationEvent, any Error>
}

enum SpeechOutputEvent: Sendable, Equatable {
    /// Sound started leaving the app, in `uptime()` seconds.
    case started(at: TimeInterval)
}

/// Speaks through the current audio route. The stream ends when the speech does, and cancelling
/// the task that reads it stops the speech.
protocol TextToSpeech: Sendable {
    var name: String { get }
    func prepare(_ language: Language) async
    func speak(_ text: String, language: Language) -> AsyncThrowingStream<SpeechOutputEvent, any Error>
}

enum ConversationEvent: Sendable {
    /// Text still being recognized. Replaces the previous partial.
    case partial(String)
    case heard(id: Int, text: String)
    /// The whole translation so far.
    case translated(id: Int, text: String)
    case speaking(Bool)
    case notice(String)
    /// Why recognition is waiting, or nil once it works again.
    case recognitionStatus(String?)
    case finished(id: Int, timing: UtteranceTiming)
}

/// Speech in, translated speech out: the outermost seam.
///
/// `LocalPipeline` builds it from the three stages above. A speech-to-speech service implements it
/// directly and replaces all three. It leaves the timings it cannot see empty.
protocol SpeechToSpeech: Sendable {
    /// Goes into the `run` field of each log line.
    var details: [String: String] { get }
    func run(audio: AsyncStream<AudioChunk>, from source: Language, to target: Language) -> AsyncThrowingStream<ConversationEvent, any Error>
}
