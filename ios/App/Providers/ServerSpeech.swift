import Foundation

/// A recognizer that runs on someone's servers and takes audio in limited requests.
/// `ServerSpeechToText` joins the requests into one conversation.
protocol ServerSpeechService: Sendable {
    var name: String { get }
    /// Whether the network is there. The current state comes first.
    func connection() -> AsyncStream<Bool>
    /// `update` may be called on any thread, and not before this returns.
    func open(_ language: Language, update: @escaping @Sendable (ServerSpeechUpdate) -> Void) throws(ServerSpeechFailure)
        -> any ServerSpeechRequest
}

protocol ServerSpeechRequest: Sendable {
    func append(_ audio: AudioChunk)
    /// No more audio. The final text follows.
    func finish()
    func cancel()
}

struct RecognizedWord: Equatable, Sendable {
    /// Includes the space after it, if any.
    var text: String
    /// Seconds, or nil where the recognizer gave no usable time.
    var start: Double?
    var end: Double?
    var confidence: Double?
}

enum ServerSpeechUpdate: Equatable, Sendable {
    /// Everything recognized so far, with times from the start of the request. With `endsPiece`,
    /// what comes next may leave this text out.
    case text([RecognizedWord], endsPiece: Bool = false, isFinal: Bool)
    case failed(ServerSpeechFailure)
}

enum ServerSpeechFailure: Error, Equatable, Sendable {
    case offline
    case rateLimited
    case noSpeech
    case dictationOff
    case notAllowed
    case other(String)

    /// Trying again cannot help until the user changes a setting.
    var isPermanent: Bool { self == .dictationOff || self == .notAllowed }

    func message(_ language: Language) -> String {
        switch self {
        case .offline: "No internet connection. Apple recognizes \(language.name) online."
        case .rateLimited: "Apple's limit for online speech recognition was reached."
        case .noSpeech: "Apple heard no speech."
        case .dictationOff:
            "Apple's online recognition needs Dictation. Turn on Enable Dictation in Settings > General > Keyboard."
        case .notAllowed: "Speech recognition is off. Turn it on in Settings > Apps > Live Translator."
        case .other(let reason): "Apple's online speech recognition is not answering. \(reason)"
        }
    }
}

struct ServerSpeechError: Error, LocalizedError, Equatable {
    let failure: ServerSpeechFailure
    let language: Language
    var errorDescription: String? { failure.message(language) }
}
