import Foundation
import Translation

/// Why Apple Translation did not answer, in words the user can act on.
struct AppleTranslationProblem: Error, LocalizedError, Equatable {
    enum Kind: Equatable {
        case notInstalled
        case unsupported
        case failed(String)
    }

    let source: Language
    let target: Language
    let kind: Kind
    /// What iOS called it, for reports.
    let code: String

    init(_ source: Language, _ target: Language, _ kind: Kind, code: String? = nil) {
        self.source = source
        self.target = target
        self.kind = kind
        self.code = code ?? (kind == .unsupported ? "unsupportedLanguagePairing" : "notInstalled")
    }

    /// iOS reports a missing language in three ways: as `notInstalled`, as its internal code 16, or
    /// as `internalError`, which it substitutes for internal codes and which also has other causes.
    init(_ error: any Error, _ source: Language, _ target: Language, isInstalled: Bool = true) {
        let kind: Kind = switch error {
        case TranslationError.notInstalled: .notInstalled
        case TranslationError.internalError where !isInstalled: .notInstalled
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing: .unsupported
        default: Self.isMissingModel(error as NSError) ? .notInstalled : .failed(Self.explanation(error))
        }
        self.init(source, target, kind, code: Self.code(error))
    }

    var errorDescription: String? {
        switch kind {
        case .notInstalled:
            "Apple Translation needs a one-time download for \(source.name) and \(target.name). Tap Download next to "
                + "them, here or in Settings."
        case .unsupported: "Apple Translation cannot translate \(source.name) to \(target.name) on this iPhone."
        case .failed(let explanation): "Apple Translation did not answer. \(explanation) (\(code))"
        }
    }

    static func code(_ error: any Error) -> String {
        if let problem = error as? AppleTranslationProblem { return problem.code }
        let names: [(TranslationError, String)] = [
            (.notInstalled, "notInstalled"), (.internalError, "internalError"), (.alreadyCancelled, "alreadyCancelled"),
            (.nothingToTranslate, "nothingToTranslate"), (.unableToIdentifyLanguage, "unableToIdentifyLanguage"),
            (.unsupportedSourceLanguage, "unsupportedSourceLanguage"),
            (.unsupportedTargetLanguage, "unsupportedTargetLanguage"),
            (.unsupportedLanguagePairing, "unsupportedLanguagePairing"),
        ]
        if let name = names.first(where: { $0.0 ~= error })?.1 { return "TranslationError.\(name)" }
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    /// Apple does not document these codes. 16 comes with "Offline models not available for language pair".
    private static func isMissingModel(_ error: NSError) -> Bool {
        error.domain == internalDomain && error.code == 16
    }

    private static func explanation(_ error: any Error) -> String {
        let problem = error as NSError
        if problem.domain == internalDomain {
            return problem.code == 14 ? "iOS interrupted it. Try again." : "Try again."
        }
        let sentences = [problem.localizedDescription, problem.localizedFailureReason].compactMap { $0 }
        return sentences.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }

    private static let internalDomain = "TranslationErrorDomain"
}
