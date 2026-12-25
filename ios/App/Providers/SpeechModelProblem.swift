import Foundation
import Speech

/// The recognizer cannot run, which says nothing about the microphone.
struct SpeechModelProblem: Error, LocalizedError, Equatable {
    enum Kind: Equatable { case notInstalled, unsupported }

    let language: Language
    let kind: Kind

    init(_ language: Language, _ kind: Kind) {
        self.language = language
        self.kind = kind
    }

    /// Recognizes the errors Speech reports when a model is missing. The typed code covers the
    /// current API; the text covers older ones, such as "No GeneralASR asset for language th".
    init?(_ error: any Error, _ language: Language) {
        if let problem = error as? SpeechModelProblem {
            self = problem
            return
        }
        let error = error as NSError
        let codes: [SFSpeechError.Code] = [.noModel, .assetLocaleNotAllocated]
        let text = error.localizedDescription.lowercased()
        guard error.domain == SFSpeechError.errorDomain && codes.contains(where: { $0.rawValue == error.code })
            || text.contains("asset for l") else { return nil }
        self.init(language, .notInstalled)
    }

    var errorDescription: String? {
        switch kind {
        case .notInstalled: "The \(language.name) speech model is not installed. \(Self.steps(language))"
        case .unsupported: "This iPhone cannot recognize \(language.name), on device or online."
        }
    }

    static func steps(_ language: Language) -> String {
        "On Wi-Fi, tap Download next to \(language.name) and keep the app open until the check mark appears. "
            + "If that fails, add the \(language.name) keyboard and turn on Enable Dictation in "
            + "Settings > General > Keyboard, wait a few minutes, and tap Download again."
    }
}
