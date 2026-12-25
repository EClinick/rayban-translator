import Foundation
import Testing
import Translation
@testable import RayBanTranslator

private struct Answer: Translator {
    let name = "scripted"
    var failure: (any Error)?
    func prepare(from source: Language, to target: Language) async throws { if let failure { throw failure } }
    func translate(_ text: String, from source: Language, to target: Language) -> AsyncThrowingStream<TranslationEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: failure) }
    }
}

@MainActor
private final class Phone {
    var status = LanguageAvailability.Status.supported
}

@Suite(.timeLimit(.minutes(1)))
struct OfflineTranslationTests {
    private static let chinese = LanguagePair(.chinese, .english)!
    private static let code16 = NSError(domain: "TranslationErrorDomain", code: 16, userInfo: [
        NSLocalizedDescriptionKey: "Translation failed",
        NSLocalizedFailureReasonErrorKey: "Offline models not available for language pair"])

    // MARK: Availability to what the screen shows

    @Test(arguments: [
        (LanguageAvailability.Status.installed, LanguageAvailability.Status.installed, OfflineLanguages.Status.installed),
        (.supported, .supported, .needsDownload), (.installed, .supported, .needsDownload),
        (.supported, .installed, .needsDownload), (.unsupported, .installed, .unsupported),
        (.supported, .unsupported, .unsupported),
    ])
    func bothDirectionsHaveToBeInstalled(_ forward: LanguageAvailability.Status, _ backward: LanguageAvailability.Status,
                                         _ expected: OfflineLanguages.Status) {
        #expect(OfflineLanguages.status(forward, backward) == expected)
    }

    @Test func onlyAMissingDownloadOffersTheButton() {
        for status: OfflineLanguages.Status in [.needsDownload, .unfinished, .failed("x")] { #expect(status.canDownload) }
        for status: OfflineLanguages.Status in [.checking, .unsupported, .installed] { #expect(!status.canDownload) }
        #expect(OfflineLanguages.Status.needsDownload.detail(Self.chinese)?.contains("one-time download") == true)
        #expect(OfflineLanguages.Status.failed("why").detail(Self.chinese) == "why")
    }

    /// `prepareTranslation` returns without an error when Apple's sheet is closed with Done or Escape
    /// before anything was downloaded.
    @MainActor @Test func closingTheSheetEarlyIsNotAnInstallation() async {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        #expect(offline.status(Self.chinese) == .checking)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .needsDownload)
        await offline.requestEnded(Self.chinese, nil)
        #expect(offline.status(Self.chinese) == .unfinished)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .unfinished)
        phone.status = .installed
        await offline.check(Self.chinese.swapped)
        #expect(offline.status(Self.chinese) == .installed)
    }

    /// Coming back to the app checks again, which can happen while the sheet is open.
    @MainActor @Test func theRowStaysUntilTheSheetHasClosed() async {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        await offline.check(Self.chinese)
        #expect(offline.needsRow(Self.chinese) && !offline.isRequested(Self.chinese))
        offline.requestBegan(Self.chinese)
        phone.status = .installed
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .installed)
        #expect(offline.needsRow(Self.chinese) && offline.isRequested(Self.chinese))
        await offline.requestEnded(Self.chinese, nil)
        #expect(!offline.needsRow(Self.chinese) && !offline.isRequested(Self.chinese))
    }

    @MainActor @Test func aFailedDownloadStaysExplainedUntilItWorks() async {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        await offline.requestEnded(Self.chinese, NSError(domain: "TranslationErrorDomain", code: 14))
        await offline.check(Self.chinese)
        guard case .failed(let message) = offline.status(Self.chinese) else {
            Issue.record("\(offline.status(Self.chinese))")
            return
        }
        #expect(message.contains("interrupted") && message.contains("TranslationErrorDomain 14"))
        phone.status = .installed
        await offline.requestEnded(Self.chinese, nil)
        #expect(offline.status(Self.chinese) == .installed)
    }

    @MainActor @Test func aMissingModelIsOfferedAgainEvenIfTheiPhoneListsIt() async {
        let offline = OfflineLanguages { _, _ in .installed }
        await offline.check(Self.chinese)
        offline.reportMissing(Self.chinese)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .needsDownload)
        await offline.requestEnded(Self.chinese, nil)
        #expect(offline.status(Self.chinese) == .installed)
    }

    @MainActor @Test(arguments: [14, 16])
    func aFailedDownloadIsNotHiddenByWhatiOSLists(_ code: Int) async {
        let offline = OfflineLanguages { _, _ in .installed }
        await offline.check(Self.chinese)
        offline.reportMissing(Self.chinese)
        await offline.requestEnded(Self.chinese, NSError(domain: "TranslationErrorDomain", code: code))
        for _ in 0..<2 {
            guard case .failed = offline.status(Self.chinese) else {
                Issue.record("\(offline.status(Self.chinese))")
                return
            }
            await offline.check(Self.chinese)
        }
        #expect(offline.needsRow(Self.chinese) && offline.status(Self.chinese).canDownload)
        await offline.requestEnded(Self.chinese, nil)
        #expect(offline.status(Self.chinese) == .installed)
    }

    /// Without an earlier report, too.
    @MainActor @Test func aFailureOutlivesTheCheckThatFollowsIt() async {
        let offline = OfflineLanguages { _, _ in .installed }
        await offline.requestEnded(Self.chinese, NSError(domain: "TranslationErrorDomain", code: 14))
        guard case .failed = offline.status(Self.chinese) else {
            Issue.record("\(offline.status(Self.chinese))")
            return
        }
    }

    @MainActor @Test func aCancelledDownloadKeepsOfferingABrokenPair() async {
        let offline = OfflineLanguages { _, _ in .installed }
        await offline.check(Self.chinese)
        offline.reportMissing(Self.chinese)
        await offline.requestEnded(Self.chinese, CancellationError())
        #expect(offline.status(Self.chinese) == .needsDownload)
    }

    @MainActor @Test func aModelReportedMissingBeforeTheFirstCheckEndsIsStillOffered() async {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        phone.status = .installed
        offline.reportMissing(Self.chinese)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .needsDownload)
        // Once iOS lists it as missing, a download outside the app counts.
        phone.status = .supported
        await offline.check(Self.chinese)
        phone.status = .installed
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .installed)
    }

    @MainActor @Test func aModelReportedMissingAfterAnotherProblemIsRemembered() async {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        phone.status = .installed
        await offline.requestEnded(Self.chinese, NSError(domain: "TranslationErrorDomain", code: 14))
        let failed = offline.status(Self.chinese)
        offline.reportMissing(Self.chinese)
        #expect(offline.status(Self.chinese) == failed)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == failed && failed.canDownload)

        phone.status = .supported
        await offline.requestEnded(Self.chinese, nil)
        #expect(offline.status(Self.chinese) == .unfinished)
        phone.status = .installed
        offline.reportMissing(Self.chinese)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .needsDownload)
    }

    /// Start without the languages, download them in iOS Settings, come back.
    @MainActor @Test func aDownloadOutsideTheAppCountsAfterAReport() async throws {
        let phone = Phone()
        let offline = OfflineLanguages { _, _ in phone.status }
        await offline.check(Self.chinese)
        offline.reportMissing(Self.chinese)
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .needsDownload)
        phone.status = .installed
        await offline.check(Self.chinese)
        #expect(offline.status(Self.chinese) == .installed)
    }

    // MARK: Locale identifiers

    @Test(arguments: Language.allCases)
    func theThreeAppleFrameworksGetTheSameLanguage(_ language: Language) throws {
        let expected: [Language: String] = [
            .english: "en-Latn-US", .french: "fr-Latn-FR", .german: "de-Latn-DE", .indonesian: "id-Latn-ID",
            .italian: "it-Latn-IT", .japanese: "ja-Jpan-JP", .korean: "ko-Kore-KR", .chinese: "zh-Hans-CN",
            .portuguese: "pt-Latn-BR", .spanish: "es-Latn-MX", .thai: "th-Thai-TH", .vietnamese: "vi-Latn-VN",
        ]
        #expect(language.locale.language.maximalIdentifier == expected[language])
        let voice = try #require(SystemVoice.voice(for: language))
        #expect(Locale.Language(identifier: voice.language).script == language.locale.language.script)
        let pair = try #require(LanguagePair(language, language == .english ? .chinese : .english))
        let request = AppleTranslator.download(pair)
        #expect(request.source == language.locale.language)
    }

    @Test func theDownloadAsksForTheModelsThatTranslate() {
        let request = AppleTranslator.download(Self.chinese)
        #expect(request.source?.maximalIdentifier == "zh-Hans-CN")
        #expect(request.target?.maximalIdentifier == "en-Latn-US")
        if #available(iOS 26.4, *) { #expect(request.preferredStrategy == .lowLatency) }
    }

    // MARK: Error messages

    @Test func aMissingModelIsRecognizedInEveryForm() {
        for (error, isInstalled) in [(TranslationError.notInstalled as any Error, true), (Self.code16, true),
                                     (TranslationError.internalError, false)] {
            let problem = AppleTranslationProblem(error, .chinese, .english, isInstalled: isInstalled)
            #expect(problem.kind == .notInstalled)
            #expect(problem.localizedDescription.contains("one-time download for Mandarin Chinese and English"))
            #expect(problem.localizedDescription.hasSuffix("Download them in Settings > Language check."))
        }
        #expect(AppleTranslationProblem(Self.code16, .chinese, .english).code == "TranslationErrorDomain 16")
        // Reports keep the code when the problem is passed on.
        #expect(AppleTranslationProblem.code(AppleTranslationProblem(Self.code16, .chinese, .english)) == "TranslationErrorDomain 16")
    }

    @Test func otherProblemsNameTheirCode() {
        let unsupported = AppleTranslationProblem(TranslationError.unsupportedLanguagePairing, .chinese, .english)
        #expect(unsupported.kind == .unsupported)
        #expect(unsupported.localizedDescription.contains("cannot translate Mandarin Chinese to English"))
        let unknown = AppleTranslationProblem(TranslationError.internalError, .chinese, .english)
        #expect(unknown.localizedDescription.contains("TranslationError.internalError"))
        #expect(unknown.kind != .notInstalled)
    }

    @Test func whenBothTranslatorsFailBothReasonsAreShown() async {
        let missing = AppleTranslationProblem(.chinese, .english, .notInstalled)
        let translator = FallbackTranslator(Answer(failure: TranslationFailure.usageLimit), backup: Answer(failure: missing))
        let reasons = [TranslationFailure.usageLimit.localizedDescription, missing.localizedDescription]
        do {
            for try await _ in translator.translate("你好", from: .chinese, to: .english) {}
            Issue.record("Nothing was thrown")
        } catch { for reason in reasons { #expect(error.localizedDescription.contains(reason)) } }
        do {
            try await translator.prepare(from: .chinese, to: .english)
            Issue.record("Nothing was thrown")
        } catch { for reason in reasons { #expect(error.localizedDescription.contains(reason)) } }
    }
}
