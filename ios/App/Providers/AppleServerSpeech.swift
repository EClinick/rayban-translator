@preconcurrency import AVFoundation
import Network
import Speech

/// Apple's server recognition, through `SFSpeechRecognizer`. The audio goes to Apple.
struct AppleServerSpeech: ServerSpeechService {
    let name = "apple-speech-server"

    static func supports(_ language: Language) -> Bool { SFSpeechRecognizer(locale: language.locale) != nil }

    func connection() -> AsyncStream<Bool> {
        AsyncStream { stream in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { stream.yield($0.status == .satisfied) }
            stream.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "connection"))
        }
    }

    func open(_ language: Language, update: @escaping @Sendable (ServerSpeechUpdate) -> Void)
        throws(ServerSpeechFailure) -> any ServerSpeechRequest {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw .notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: language.locale), recognizer.isAvailable else {
            throw .other("It is not available right now.")
        }
        return Request(recognizer, update)
    }

    /// `SFSpeechAudioBufferRecognitionRequest` accepts audio from any thread.
    private final class Request: ServerSpeechRequest, @unchecked Sendable {
        private let request = SFSpeechAudioBufferRecognitionRequest()
        private let recognizer: SFSpeechRecognizer
        private let task: SFSpeechRecognitionTask

        init(_ recognizer: SFSpeechRecognizer, _ update: @escaping @Sendable (ServerSpeechUpdate) -> Void) {
            self.recognizer = recognizer
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            recognizer.queue = queue
            request.requiresOnDeviceRecognition = false
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            request.taskHint = .dictation
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result { update(AppleServerSpeech.update(result)) }
                if let error, result?.isFinal != true { update(.failed(ServerSpeechFailure(error))) }
            }
        }

        func append(_ audio: AudioChunk) {
            if let buffer = audio.buffer() { request.append(buffer) }
        }

        func finish() { request.endAudio() }
        func cancel() { task.cancel() }
    }

    private static func update(_ result: SFSpeechRecognitionResult) -> ServerSpeechUpdate {
        let transcription = result.bestTranscription
        let text = transcription.formattedString as NSString
        let segments = transcription.segments
        // Partial results carry zero or negative times.
        let isTimed = result.isFinal && segments.allSatisfy { $0.duration > 0 && $0.timestamp >= 0 }
        var words = segments.indices.map { index in
            let segment = segments[index]
            let start = index == 0 ? 0 : segment.substringRange.location
            let end = index + 1 < segments.count ? segments[index + 1].substringRange.location : text.length
            return RecognizedWord(
                text: text.substring(with: NSRange(location: start, length: max(0, end - start))),
                start: isTimed ? segment.timestamp : nil, end: isTimed ? segment.timestamp + segment.duration : nil,
                confidence: isTimed ? Double(segment.confidence) : nil)
        }
        if words.isEmpty, text.length > 0 { words = [RecognizedWord(text: text as String)] }
        return .text(words, endsPiece: result.speechRecognitionMetadata != nil, isFinal: result.isFinal)
    }
}

extension ServerSpeechFailure {
    /// Apple documents almost none of these codes. They come from its Q&A 1951 and from what apps report.
    init(_ error: any Error) {
        let error = error as NSError
        let related = [error] + error.underlyingErrors.map { $0 as NSError }
        let text = related.map(\.localizedDescription).joined(separator: " ").lowercased()
        let codes = Set(related.map { "\($0.domain) \($0.code)" })
        if text.contains("quota") || text.contains("rate limit") || codes.contains("SiriSpeechErrorDomain 202") {
            self = .rateLimited
        } else if codes.contains("kAFAssistantErrorDomain 1110") || text.contains("no speech") {
            self = .noSpeech
        } else if codes.contains("kLSRErrorDomain 201") || text.contains("dictation are disabled") {
            self = .dictationOff
        } else if codes.contains("kAFAssistantErrorDomain 1700") {
            self = .notAllowed
        } else if related.contains(where: { $0.domain == NSURLErrorDomain }) {
            self = .offline
        } else {
            // Without a text of its own, the description only repeats the domain and code.
            let reason = error.userInfo[NSLocalizedDescriptionKey] as? String
            self = .other("\(reason.map { "\($0) " } ?? "")(\(error.domain) \(error.code))")
        }
    }
}
