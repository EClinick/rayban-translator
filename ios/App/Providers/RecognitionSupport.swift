import Foundation

/// Where speech is turned into text. The raw value goes into the latency log.
enum RecognitionMode: String, Codable, Sendable {
    case onDevice = "on-device"
    case server
}

/// Decides per language, on this iPhone, where Apple recognizes speech.
struct RecognitionSupport: Sendable {
    enum OnDevice: Equatable, Sendable {
        case installed
        case needsDownload
        case unsupported
        /// iOS lists no languages at all, so it says nothing about this one.
        case unknown
    }

    var onDevice: @Sendable (Language) async -> OnDevice
    var server: @Sendable (Language) -> Bool

    static let apple = RecognitionSupport(onDevice: AppleSpeechToText.support, server: AppleServerSpeech.supports)

    /// Audio leaves the iPhone only for a language that iOS says it cannot recognize here. A missing
    /// download or an unclear answer is an error instead, so neither sends audio to Apple by accident.
    func mode(for language: Language) async throws(SpeechModelProblem) -> RecognitionMode {
        switch await onDevice(language) {
        case .installed: return .onDevice
        case .needsDownload: throw SpeechModelProblem(language, .notInstalled)
        case .unknown: throw SpeechModelProblem(language, .unsupported)
        case .unsupported:
            guard server(language) else { throw SpeechModelProblem(language, .unsupported) }
            return .server
        }
    }
}

extension RecognitionMode {
    /// Without `retries`, for a short recording, the first problem is an error and pauses do not
    /// split the recording into several requests.
    func appleRecognizer(retries: Bool = true) -> any SpeechToText {
        switch self {
        case .onDevice: AppleSpeechToText()
        case .server:
            ServerSpeechToText(service: AppleServerSpeech(), policy: .init(retries: retries, rollsAtPauses: retries))
        }
    }
}
