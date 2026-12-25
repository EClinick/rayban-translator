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
    /// Pairs that did not work although iOS lists them as installed.
    private var broken: Set<Set<Language>> = []
    /// The pair Apple's download sheet is open for.
    private var requested: Set<Language>?
    private let availability: (Language, Language) async -> LanguageAvailability.Status

    init(availability: @escaping (Language, Language) async -> LanguageAvailability.Status
         = { await AppleTranslator.availability(from: $0, to: $1) }) {
        self.availability = availability
    }

    func status(_ pair: LanguagePair) -> Status { pairs[pair.languages] ?? .checking }

    func check(_ pair: LanguagePair) async { await check(pair, keepsFailure: false) }

    private func check(_ pair: LanguagePair, keepsFailure: Bool) async {
        let forward = await availability(pair.first, pair.second)
        let backward = await availability(pair.second, pair.first)
        let found = Self.status(forward, backward)
        // iOS lists the pair correctly now, so it can be believed once it says installed.
        if found != .installed { broken.remove(pair.languages) }
        switch (found, status(pair)) {
        case (.installed, .failed) where keepsFailure || broken.contains(pair.languages): break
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
        var hasFailed = false
        switch error {
        case nil:
            broken.remove(pair.languages)
            pairs[pair.languages] = .unfinished
        case is CancellationError: pairs[pair.languages] = .unfinished
        case let error?:
            let problem = AppleTranslationProblem(error, pair.first, pair.second)
            if problem.kind == .notInstalled { broken.insert(pair.languages) }
            pairs[pair.languages] = .failed(problem.localizedDescription)
            hasFailed = true
        }
        await check(pair, keepsFailure: hasFailed)
        requestDropped(pair)
    }

    /// Offers the download again after a translation failed for lack of it, whatever iOS lists.
    func reportMissing(_ pair: LanguagePair) {
        guard status(pair) != .unsupported else { return }
        broken.insert(pair.languages)
        // The other states already offer the download, and may explain more.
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
