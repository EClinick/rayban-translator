import Foundation
import Translation

/// Apple's on-device translation. Works offline once both languages are downloaded.
///
/// Checking, downloading and translating must all name the same kind of model. By default iOS 26.4
/// and later answer for the Apple Intelligence models, which count as installed without any download,
/// while the faster ones used here still have to be downloaded.
struct AppleTranslator: Translator {
    let name = "apple-translation"
    /// Told when iOS lacks a language after all, whatever it listed.
    var onMissing: @Sendable (Language, Language) -> Void = { _, _ in }

    static func availability(from source: Language, to target: Language) async -> LanguageAvailability.Status {
        #if DEBUG
        // The simulator supports no pair at all. `-offlineNeedsDownload YES` makes it act like an iPhone.
        if UserDefaults.standard.bool(forKey: "offlineNeedsDownload") { return .supported }
        #endif
        let availability = if #available(iOS 26.4, *) {
            LanguageAvailability(preferredStrategy: .lowLatency)
        } else {
            LanguageAvailability()
        }
        return await availability.status(from: source.locale.language, to: target.locale.language)
    }

    /// For the view that asks iOS to download both languages.
    static func download(_ pair: LanguagePair) -> TranslationSession.Configuration {
        let (source, target) = (pair.first.locale.language, pair.second.locale.language)
        if #available(iOS 26.4, *) {
            return .init(source: source, target: target, preferredStrategy: .lowLatency)
        }
        return .init(source: source, target: target)
    }

    private static func session(_ source: Language, _ target: Language) -> TranslationSession {
        if #available(iOS 26.4, *) {
            return TranslationSession(installedSource: source.locale.language, target: target.locale.language,
                                      preferredStrategy: .lowLatency)
        }
        return TranslationSession(installedSource: source.locale.language, target: target.locale.language)
    }

    func prepare(from source: Language, to target: Language) async throws {
        switch await Self.availability(from: source, to: target) {
        case .installed: return
        case .unsupported: throw AppleTranslationProblem(source, target, .unsupported)
        default:
            onMissing(source, target)
            throw AppleTranslationProblem(source, target, .notInstalled)
        }
    }

    func translate(_ text: String, from source: Language, to target: Language)
        -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await prepare(from: source, to: target)
                    let answer = try await answer(text, source, target)
                    continuation.yield(.serving(name: name, insteadBecause: nil))
                    continuation.yield(.delta(answer))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func answer(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        do {
            return try await Self.session(source, target).translate(text).targetText
        } catch {
            try Task.checkCancellation()
            let isInstalled = await Self.availability(from: source, to: target) == .installed
            let problem = AppleTranslationProblem(error, source, target, isInstalled: isInstalled)
            if problem.kind == .notInstalled { onMissing(source, target) }
            throw problem
        }
    }
}
