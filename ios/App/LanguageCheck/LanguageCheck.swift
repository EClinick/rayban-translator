import Foundation
import Observation
import UIKit

/// Checks languages one after another and keeps a report that can be shared.
@MainActor
@Observable
final class LanguageCheck {
    struct Report: Codable, Equatable, Sendable {
        let language: Language
        let locale: String
        /// What Settings said when the check started.
        var offlineTranslation: String
        var speechRecognition: String
        var steps: [LanguageCheckStep] = []
        var isComplete = false

        /// Nil until every step has run.
        var passed: Bool? { isComplete ? steps.allSatisfy(\.passed) : nil }
    }

    private struct Export: Codable {
        let date: Date
        let device: String
        let system: String
        let app: String
        let languages: [Report]
    }

    private(set) var reports: [Language: Report] = [:]
    private(set) var running: Language?
    private(set) var problem: String?
    /// The report as a file, once there is one.
    private(set) var file: URL?
    private var task: Task<Void, Never>?
    private let folder: URL

    init(folder: URL = .documentsDirectory.appending(path: "LanguageCheck")) { self.folder = folder }

    var summary: String? {
        let done = reports.values.compactMap(\.passed)
        return done.isEmpty ? nil : "\(done.count { $0 }) of \(done.count) passed"
    }

    /// `describe` says what Settings shows for a language: its translation and its recognition.
    func run(_ languages: [Language], with checker: LanguageChecker, describe: @escaping (Language) -> (String, String),
             finished: @escaping () -> Void = {}) {
        guard task == nil else { return }
        problem = nil
        task = Task {
            for language in languages {
                let previous = reports[language]
                running = language
                let (translation, recognition) = describe(language)
                reports[language] = Report(language: language, locale: language.locale.identifier(.bcp47),
                                           offlineTranslation: translation, speechRecognition: recognition)
                do {
                    for try await step in checker.steps(language) { reports[language]?.steps.append(step) }
                    // A cancelled stream just ends.
                    try Task.checkCancellation()
                    reports[language]?.isComplete = true
                    try save()
                } catch is CancellationError {
                    reports[language] = previous
                    break
                } catch {
                    problem = "Could not save the report. \(error.localizedDescription)"
                }
            }
            running = nil
            task = nil
            finished()
        }
    }

    func cancel() { task?.cancel() }

    /// Waits for the run to end.
    func wait() async { await task?.value }

    private func save() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let info = Bundle.main.infoDictionary
        let export = Export(
            date: .now, device: Self.model, system: "iOS \(UIDevice.current.systemVersion)",
            app: "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))",
            languages: Language.allCases.compactMap { reports[$0] }.filter(\.isComplete))
        let file = folder.appending(path: "language-check.json")
        try encoder.encode(export).write(to: file, options: .atomic)
        self.file = file
    }

    /// Such as `iPhone18,1`.
    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
