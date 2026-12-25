import Foundation

/// Server recognition behind the same protocol as recognition on the iPhone.
struct ServerSpeechToText: SpeechToText {
    let service: any ServerSpeechService
    var policy = RollingRecognition.Policy()

    var name: String { service.name }
    var mode: RecognitionMode { .server }

    private enum Input: Sendable {
        case audio(AudioChunk)
        case audioEnded
        case update(Int, ServerSpeechUpdate)
        case online(Bool)
        case tick
    }

    func events(from audio: AsyncStream<AudioChunk>, language: Language) -> AsyncThrowingStream<RecognitionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await recognize(audio, language) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func recognize(_ audio: AsyncStream<AudioChunk>, _ language: Language,
                           emit: @escaping (RecognitionEvent) -> Void) async throws {
        let (inputs, input) = AsyncStream<Input>.makeStream()
        let service = service
        let sources = [
            Task {
                for await chunk in audio { input.yield(.audio(chunk)) }
                input.yield(.audioEnded)
            },
            Task { for await online in service.connection() { input.yield(.online(online)) } },
            // Timeouts must work even when the audio has stopped.
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    input.yield(.tick)
                }
            },
        ]
        let recognition = RollingRecognition(service: service, language: language, policy: policy,
                                             update: { input.yield(.update($0, $1)) }, emit: emit)
        defer {
            for source in sources { source.cancel() }
            recognition.cancel()
        }
        for await event in inputs {
            switch event {
            case .audio(let chunk): try recognition.hear(chunk)
            case .audioEnded: recognition.finish()
            case .update(let id, let update): try recognition.handle(id, update)
            case .online(let online): try recognition.setOnline(online)
            case .tick: try recognition.advance(to: uptime())
            }
            if recognition.isFinished { return }
        }
        try Task.checkCancellation()
    }
}
