import Foundation

/// Uses the backup when the preferred translator fails before producing any text.
actor FallbackTranslator: Translator {
    nonisolated let name: String
    private let primary: any Translator
    private let backup: any Translator
    private let pause: TimeInterval
    /// After a usage limit, OpenAI asks apps to stop sending requests for a while.
    private var pausedUntil: TimeInterval = 0

    init(_ primary: any Translator, backup: any Translator, pause: TimeInterval = 300) {
        self.primary = primary
        self.backup = backup
        self.pause = pause
        name = primary.name
    }

    func prepare(from source: Language, to target: Language) async throws {
        do {
            try await primary.prepare(from: source, to: target)
        } catch {
            try Self.rethrowCancellation(error)
            let failure = error
            do { try await backup.prepare(from: source, to: target) } catch {
                try Self.rethrowCancellation(error)
                throw NoTranslator(primary: failure, backup: error)
            }
        }
    }

    nonisolated func translate(_ text: String, from source: Language, to target: Language)
        -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(text, source, target) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ text: String, _ source: Language, _ target: Language,
                     yield: @Sendable (TranslationEvent) -> Void) async throws {
        var failure: any Error = TranslationFailure.usageLimit
        if uptime() >= pausedUntil {
            var hasText = false
            do {
                for try await event in primary.translate(text, from: source, to: target) {
                    if case .delta = event { hasText = true }
                    yield(event)
                }
                return
            } catch {
                try Self.rethrowCancellation(error)
                // Starting over after text was shown or spoken would repeat it.
                if hasText { throw error }
                if error as? TranslationFailure == .usageLimit { pausedUntil = uptime() + pause }
                failure = error
            }
        }
        do {
            for try await event in backup.translate(text, from: source, to: target) {
                if case .serving(let name, _) = event {
                    yield(.serving(name: name, insteadBecause: failure.localizedDescription))
                } else {
                    yield(event)
                }
            }
        } catch {
            try Self.rethrowCancellation(error)
            throw NoTranslator(primary: failure, backup: error)
        }
    }

    /// Being stopped is not a failure. A stopped request can also report it as a network error.
    private static func rethrowCancellation(_ error: any Error) throws {
        if Task.isCancelled || error is CancellationError { throw CancellationError() }
    }
}

/// Neither translator works. Both reasons matter, because solving either one is enough.
struct NoTranslator: Error, LocalizedError {
    let primary: any Error
    let backup: any Error
    var errorDescription: String? { "\(primary.localizedDescription) \(backup.localizedDescription)" }
}
