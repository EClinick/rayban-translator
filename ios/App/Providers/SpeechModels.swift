import Observation
import Speech

/// Where each language is recognized, and the download of Apple's on-device speech models. iOS stores
/// them and shares them between apps.
@MainActor
@Observable
final class SpeechModels {
    enum Status: Equatable {
        case checking
        case unsupported
        case needsDownload
        case downloading(Double)
        case installed
        /// Not possible on this iPhone, so Apple's servers do it. Nothing to download.
        case online
        case failed(String)
    }

    private(set) var status: [Language: Status] = [:]
    private(set) var engine: [Language: String] = [:]
    private var broken: Set<Language> = []
    private let support: RecognitionSupport

    init(support: RecognitionSupport = .apple) { self.support = support }

    /// Nil until recognition can start.
    func mode(for language: Language) -> RecognitionMode? {
        switch status[language] {
        case .installed: .onDevice
        case .online: .server
        default: nil
        }
    }

    func check(_ language: Language) async {
        if case .downloading = status[language] { return }
        engine[language] = await AppleSpeechToText.engine(for: language)?.label
        do {
            switch try await support.mode(for: language) {
            case .server: status[language] = .online
            case .onDevice: status[language] = broken.contains(language) ? .needsDownload : .installed
            }
        } catch {
            status[language] = error.kind == .notInstalled ? .needsDownload : .unsupported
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
            status[language] = .failed(Self.downloadProblem(error, language))
        }
    }

    /// iOS limits how many languages one app may reserve, and refuses downloads beyond that.
    nonisolated static func downloadProblem(_ error: any Error, _ language: Language) -> String {
        let code = error as NSError
        guard code.domain == SFSpeechError.errorDomain,
              code.code == SFSpeechError.Code.tooManyAssetLocalesAllocated.rawValue else {
            return "\(error.localizedDescription) \(SpeechModelProblem.steps(language))"
        }
        return "This device's speech-model limit was reached, so \(language.name) was not downloaded. Use a language "
            + "marked Online (Apple), which needs no model, or remove a language in iOS Settings to free a slot."
    }
}
