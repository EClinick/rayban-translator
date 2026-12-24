import Observation
import Speech

/// Downloads Apple's on-device speech models. iOS stores them and shares them between apps.
@MainActor
@Observable
final class SpeechModels {
    enum Status: Equatable {
        case checking
        case unsupported
        case needsDownload
        case downloading(Double)
        case installed
        case failed(String)
    }

    private(set) var status: [Language: Status] = [:]
    private(set) var engine: [Language: String] = [:]
    private var broken: Set<Language> = []

    func check(_ language: Language) async {
        if case .downloading = status[language] { return }
        guard let engine = await AppleSpeechToText.engine(for: language) else {
            status[language] = .unsupported
            return
        }
        self.engine[language] = engine.label
        switch await AppleSpeechToText.problem(for: language)?.kind {
        case nil: status[language] = broken.contains(language) ? .needsDownload : .installed
        case .unsupported: status[language] = .unsupported
        case .notInstalled: status[language] = .needsDownload
        }
    }

    /// Offers the download again after recognition said the model is missing, whatever iOS lists.
    func reportMissing(_ problem: SpeechModelProblem) {
        guard problem.kind == .notInstalled else { return }
        broken.insert(problem.language)
        status[problem.language] = .needsDownload
    }

    func download(_ language: Language) async {
        if case .downloading = status[language] { return }
        guard let engine = await AppleSpeechToText.engine(for: language) else {
            status[language] = .unsupported
            return
        }
        status[language] = .downloading(0)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [engine.module]) {
                let progress = request.progress
                let polling = Task {
                    while !Task.isCancelled {
                        status[language] = .downloading(progress.fractionCompleted)
                        try await Task.sleep(for: .milliseconds(300))
                    }
                }
                defer { polling.cancel() }
                try await request.downloadAndInstall()
            }
            broken.remove(language)
            status[language] = .checking
            await check(language)
        } catch {
            status[language] = .failed("\(error.localizedDescription) \(SpeechModelProblem.steps(language))")
        }
    }
}
