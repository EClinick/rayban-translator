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
    /// The languages being translated, which keep their models when iOS allows no more.
    var inUse: Set<Language> = []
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
        await makeRoom(for: language)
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

    /// iOS limits how many languages one app may reserve, and refuses downloads beyond that.
    private func makeRoom(for language: Language) async {
        let reserved = await AssetInventory.reservedLocales
        guard let spare = Self.spare(reserved, for: language, inUse: inUse, limit: AssetInventory.maximumReservedLocales),
              await AssetInventory.release(reservedLocale: spare) else { return }
        for other in Language.allCases where Self.isSame(spare, other) {
            reportMissing(SpeechModelProblem(other, .notInstalled))
        }
    }

    /// The reservation to give up for `language`. Nil if there is room, or if all the others are in use.
    nonisolated static func spare(_ reserved: [Locale], for language: Language, inUse: Set<Language>, limit: Int) -> Locale? {
        guard reserved.count >= limit, !reserved.contains(where: { isSame($0, language) }) else { return nil }
        return reserved.first { locale in !inUse.contains { isSame(locale, $0) } }
    }

    private nonisolated static func isSame(_ locale: Locale, _ language: Language) -> Bool {
        locale.language.languageCode == language.locale.language.languageCode
    }
}
