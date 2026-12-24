import Foundation
import Translation

/// Apple's on-device translation. Works offline once both languages are downloaded.
struct AppleTranslator: Translator {
    let name = "apple-translation"

    static func isInstalled(from source: Language, to target: Language) async -> Bool {
        await LanguageAvailability().status(from: source.locale.language, to: target.locale.language) == .installed
    }

    func prepare(from source: Language, to target: Language) async throws {
        guard await Self.isInstalled(from: source, to: target) else {
            throw TranslationFailure.notInstalled(source, target)
        }
    }

    func translate(_ text: String, from source: Language, to target: Language)
        -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await prepare(from: source, to: target)
                    let session = Self.session(source, target)
                    let answer = try await session.translate(text)
                    continuation.yield(.serving(name: name, insteadBecause: nil))
                    continuation.yield(.delta(answer.targetText))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func session(_ source: Language, _ target: Language) -> TranslationSession {
        if #available(iOS 26.4, *) {
            return TranslationSession(installedSource: source.locale.language, target: target.locale.language,
                                      preferredStrategy: .lowLatency)
        }
        return TranslationSession(installedSource: source.locale.language, target: target.locale.language)
    }
}
