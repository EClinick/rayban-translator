import Observation
import Translation

/// Whether Apple Translation has both languages of a pair. Only a view can ask iOS to download them,
/// so `OfflineTranslationRow` does that and reports back here.
@MainActor
@Observable
final class OfflineLanguages {
    enum Status: Equatable {
        case checking
        case unsupported
        case needsDownload
        /// Apple's download sheet was closed before the languages were ready. iOS does not say
        /// whether a download is still running.
        case unfinished
        case installed
        case failed(String)
    }

    private var pairs: [Set<Language>: Status] = [:]
    private var broken: Set<Set<Language>> = []
    /// The pair Apple's download sheet is open for.
    private var requested: Set<Language>?
    private let availability: (Language, Language) async -> LanguageAvailability.Status

    init(availability: @escaping (Language, Language) async -> LanguageAvailability.Status
         = { await AppleTranslator.availability(from: $0, to: $1) }) {
        self.availability = availability
    }

    func status(_ pair: LanguagePair) -> Status { pairs[pair.languages] ?? .checking }

    func check(_ pair: LanguagePair) async {
        let forward = await availability(pair.first, pair.second)
        let backward = await availability(pair.second, pair.first)
        let found = Self.status(forward, backward)
        switch (found, status(pair)) {
        case (.installed, _) where broken.contains(pair.languages): pairs[pair.languages] = .needsDownload
        // Keeps the explanation on screen until something changes.
        case (.needsDownload, .unfinished), (.needsDownload, .failed): break
        default: pairs[pair.languages] = found
        }
    }

    func isRequested(_ pair: LanguagePair) -> Bool { requested == pair.languages }

    /// Whether the main screen has to show the pair. Apple's sheet belongs to the row, so the row
    /// stays until the sheet has closed, even if a check finds the languages before that.
    func needsRow(_ pair: LanguagePair) -> Bool {
        if isRequested(pair) { return true }
        return switch status(pair) {
        case .checking, .installed: false
        case .unsupported, .needsDownload, .unfinished, .failed: true
        }
    }

    func requestBegan(_ pair: LanguagePair) { requested = pair.languages }

    /// For a row that appears anew, whose earlier request can no longer end.
    func requestDropped(_ pair: LanguagePair) { if isRequested(pair) { requested = nil } }

    /// `prepareTranslation` also returns normally when the user closes the sheet without
    /// downloading, so only a new check tells whether the languages are there.
    func requestEnded(_ pair: LanguagePair, _ error: (any Error)?) async {
        broken.remove(pair.languages)
        pairs[pair.languages] = switch error {
        case nil, is CancellationError: .unfinished
        case let error?: .failed(AppleTranslationProblem(error, pair.first, pair.second).localizedDescription)
        }
        await check(pair)
        requestDropped(pair)
    }

    /// Offers the download again after a translation failed for lack of it, whatever iOS lists.
    func reportMissing(_ pair: LanguagePair) {
        if status(pair) == .installed { broken.insert(pair.languages) }
        if [.installed, .checking].contains(status(pair)) { pairs[pair.languages] = .needsDownload }
    }

    nonisolated static func status(_ forward: LanguageAvailability.Status, _ backward: LanguageAvailability.Status) -> Status {
        if forward == .unsupported || backward == .unsupported { return .unsupported }
        return forward == .installed && backward == .installed ? .installed : .needsDownload
    }
}

extension OfflineLanguages.Status {
    var canDownload: Bool {
        switch self {
        case .needsDownload, .unfinished, .failed: true
        case .checking, .unsupported, .installed: false
        }
    }

    func detail(_ pair: LanguagePair) -> String? {
        switch self {
        case .checking: nil
        case .unsupported: AppleTranslationProblem(pair.first, pair.second, .unsupported).localizedDescription
        case .needsDownload: "Needs a one-time download. In Apple's sheet, wait until both languages are done."
        case .unfinished: "Not ready yet. A download you started continues in the background. Otherwise tap Download again."
        case .installed: "Downloaded. Works without internet."
        case .failed(let message): message
        }
    }
}
