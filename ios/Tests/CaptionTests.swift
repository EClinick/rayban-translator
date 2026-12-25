import Foundation
import Testing
@testable import RayBanTranslator

struct CaptionFormatterTests {
    private let formatter = CaptionFormatter()

    private func phrase(_ translation: String, id: Int = 1, source: String = "ครับ", settled: Bool = true) -> CaptionPhrase {
        CaptionPhrase(id: id, source: source, translation: translation, isSettled: settled)
    }

    private func texts(_ phrases: CaptionPhrase..., showsSource: Bool = false) -> [String] {
        formatter.caption(for: phrases, showsSource: showsSource)?.lines.map(\.text) ?? []
    }

    @Test func shortTextIsOneLine() {
        #expect(texts(phrase("Hello, nice to meet you.")) == ["Hello, nice to meet you."])
    }

    @Test func nothingToShowYet() {
        #expect(formatter.caption(for: []) == nil)
        #expect(formatter.caption(for: [phrase("")]) == nil)
        #expect(formatter.caption(for: [phrase("  \n")]) == nil)
        #expect(formatter.caption(for: [phrase("Hel", settled: false)]) == nil)
    }

    @Test func longTextKeepsItsNewestThreeLines() {
        let text = "Walk straight for two blocks, then turn left at the coffee shop, and the station is on your right after the bridge."
        let all = formatter.wrap(text)
        #expect(all.count > 3)
        #expect(all.joined(separator: " ") == text)
        #expect(all.allSatisfy { $0.count <= formatter.lineLength })
        #expect(texts(phrase(text)) == Array(all.suffix(3)))
    }

    @Test func linesDoNotWrapDifferentlyWhileTheTextGrows() {
        let text = "Walk straight for two blocks, then turn left at the coffee shop."
        let final = formatter.wrap(text)
        for end in 1...text.count {
            let lines = formatter.wrap(String(text.prefix(end)))
            #expect(lines.dropLast().elementsEqual(final.prefix(lines.count - 1)))
        }
    }

    @Test func aWordThatMayStillGrowWaits() {
        #expect(texts(phrase("Is the train sta", settled: false)) == ["Is the train"])
        #expect(texts(phrase("Is the train sta", settled: true)) == ["Is the train sta"])
        #expect(texts(phrase("Yes.", settled: false)) == ["Yes."])
    }

    @Test func thePhraseBeforeStaysWhileThereIsRoom() throws {
        let caption = try #require(formatter.caption(for: [phrase("Dropped.", id: 1), phrase("Hello.", id: 2), phrase("How are you?", id: 3)]))
        #expect(caption.lines == [.init(text: "Hello.", isCurrent: false), .init(text: "How are you?")])
        #expect(caption.phraseIDs == [2, 3])
        // A phrase without a translation yet does not clear the one being read.
        #expect(texts(phrase("Hello."), phrase("Yes.", id: 2), phrase("", id: 3)) == ["Hello.", "Yes."])
    }

    @Test func sourceLineIsOptionalAndTakesOneLine() throws {
        let long = phrase("Walk straight for two blocks, then turn left at the coffee shop, and then stop.",
                          source: "Camina recto dos cuadras y luego gira a la izquierda en la cafetería")
        #expect(formatter.caption(for: [long])?.source == nil)
        let caption = try #require(formatter.caption(for: [long], showsSource: true))
        #expect(caption.lines.count == 2)
        #expect(caption.source?.hasPrefix("Camina recto") == true)
        #expect(caption.source?.hasSuffix("…") == true)
        #expect(try #require(caption.source).count <= formatter.lineLength + 1)
    }

    @Test func thaiBreaksBetweenWords() {
        let text = "เดินตรงไปสองช่วงตึกแล้วเลี้ยวซ้ายที่ร้านกาแฟตรงหัวมุมถนน"
        let lines = formatter.wrap(text)
        #expect(lines.count >= 2)
        #expect(lines.joined() == text)
        #expect(lines.allSatisfy { $0.count <= formatter.lineLength })
        #expect(lines.contains { $0.contains("กาแฟ") })
    }

    @Test func aWordLongerThanALineIsCut() {
        let lines = formatter.wrap(String(repeating: "a", count: 60))
        #expect(lines.map(\.count) == [28, 28, 4])
    }

    @Test func throttleCapsTheRate() {
        var throttle = CaptionThrottle(interval: 0.5)
        #expect(throttle.delay(at: 100) == 0)
        throttle.sent(at: 100)
        #expect(throttle.delay(at: 100.25) == 0.25)
        #expect(throttle.delay(at: 100.5) == 0)
        #expect(throttle.delay(at: 200) == 0)
    }
}

struct CaptionLifecycleTests {
    private func lifecycle(_ events: CaptionLifecycle.Event...) -> CaptionLifecycle {
        var lifecycle = CaptionLifecycle()
        for event in events { _ = lifecycle.handle(event) }
        return lifecycle
    }

    private var showing: CaptionLifecycle {
        lifecycle(.enabled(true), .registration(.registered), .glasses(.ready), .translating(true), .opened)
    }

    @Test func opensOnlyWhenEverythingIsThere() {
        let events: [CaptionLifecycle.Event] = [.enabled(true), .registration(.registered), .glasses(.ready), .translating(true)]
        // In every order, the last missing piece opens it.
        for last in events.indices {
            var lifecycle = CaptionLifecycle()
            for index in events.indices where index != last { #expect(lifecycle.handle(events[index]) == []) }
            #expect(lifecycle.handle(events[last]) == [.open])
            #expect(lifecycle.session == .opening)
        }
    }

    @Test func startAndStop() {
        var lifecycle = showing
        #expect(lifecycle.session == .showing)
        #expect(lifecycle.handle(.translating(false)) == [.close])
        #expect(lifecycle.handle(.ended(error: nil)) == [])
        #expect(lifecycle.session == .closed)
        #expect(lifecycle.handle(.translating(true)) == [.open])
    }

    @Test func startingAgainWhileClosingWaitsForTheEnd() {
        var lifecycle = showing
        #expect(lifecycle.handle(.translating(false)) == [.close])
        #expect(lifecycle.handle(.translating(true)) == [])
        #expect(lifecycle.handle(.ended(error: nil)) == [.open])
    }

    @Test(arguments: [true, false]) func reconnectingOpensANewSession(endsFirst: Bool) {
        var lifecycle = showing
        if endsFirst {
            #expect(lifecycle.handle(.ended(error: nil)) == [])
            #expect(lifecycle.handle(.glasses(.disconnected)) == [])
        } else {
            #expect(lifecycle.handle(.glasses(.disconnected)) == [.close])
            #expect(lifecycle.handle(.ended(error: nil)) == [])
        }
        #expect(lifecycle.status == "Waiting for the glasses to connect")
        #expect(lifecycle.handle(.glasses(.ready)) == [.open])
    }

    @Test func closingItOnTheGlassesIsRespected() {
        var lifecycle = showing
        #expect(lifecycle.handle(.ended(error: nil)) == [])
        #expect(lifecycle.needsShowAgain)
        #expect(lifecycle.handle(.foreground) == [])
        #expect(lifecycle.handle(.showAgain) == [.open])
    }

    @Test func failuresAreRetriedAFewTimes() {
        var lifecycle = showing
        for delay in CaptionLifecycle.retryDelays {
            #expect(lifecycle.handle(.ended(error: "Broken.")) == [.retry(after: delay)])
            #expect(lifecycle.status == "Broken. Trying again.")
            #expect(lifecycle.handle(.retryDue) == [.open])
        }
        #expect(lifecycle.handle(.ended(error: "Broken.")) == [])
        #expect(lifecycle.needsShowAgain)
        #expect(lifecycle.status == "Broken.")
        #expect(lifecycle.handle(.foreground) == [.open])
    }

    @Test func aStableSessionForgetsFailures() {
        var lifecycle = showing
        _ = lifecycle.handle(.ended(error: "Broken."))
        _ = lifecycle.handle(.retryDue)
        _ = lifecycle.handle(.opened)
        _ = lifecycle.handle(.provedStable)
        #expect(lifecycle.handle(.ended(error: "Broken.")) == [.retry(after: CaptionLifecycle.retryDelays[0])])
    }

    @Test func aRetryDoesNotOpenAfterStop() {
        var lifecycle = showing
        _ = lifecycle.handle(.ended(error: "Broken."))
        _ = lifecycle.handle(.translating(false))
        #expect(lifecycle.handle(.retryDue) == [])
    }

    @Test func glassesThatDoNotAnswerAreClosedAndRetried() {
        var lifecycle = lifecycle(.enabled(true), .registration(.registered), .glasses(.ready), .translating(true))
        #expect(lifecycle.handle(.timedOut) == [.close])
        #expect(lifecycle.handle(.timedOut) == [.giveUp, .retry(after: CaptionLifecycle.retryDelays[0])])
        #expect(lifecycle.session == .closed)
    }

    @Test func startingAgainAfterATimeoutDoesNotWaitForARetry() {
        var lifecycle = lifecycle(.enabled(true), .registration(.registered), .glasses(.ready), .translating(true))
        #expect(lifecycle.handle(.timedOut) == [.close])
        #expect(lifecycle.handle(.translating(false)) == [])
        #expect(lifecycle.handle(.translating(true)) == [])
        #expect(lifecycle.handle(.ended(error: nil)) == [.open])
        #expect(lifecycle.hold == nil)
    }

    @Test func pauseAndResumeKeepTheSession() {
        var lifecycle = showing
        #expect(lifecycle.handle(.paused) == [])
        #expect(lifecycle.session == .paused)
        #expect(lifecycle.handle(.opened) == [])
        #expect(lifecycle.session == .showing)
    }

    @Test func takingTheGlassesOffDoesNotForceAnEnd() {
        var lifecycle = showing
        #expect(lifecycle.handle(.glasses(.notWorn)) == [])
        #expect(lifecycle.handle(.ended(error: "Not worn.")) == [])
        #expect(lifecycle.status == "Put the glasses on")
        #expect(lifecycle.handle(.glasses(.ready)) == [.open])
    }

    @Test(arguments: [
        (CaptionLifecycle.Glasses.none, "No glasses found"), (.withoutDisplay, "no display"),
        (.needUpdate, "Update the glasses"), (.appNeedsUpdate, "newer version"),
    ]) func glassesThatCannotShowCaptionsSayWhy(glasses: CaptionLifecycle.Glasses, reason: String) {
        let lifecycle = lifecycle(.enabled(true), .registration(.registered), .translating(true), .glasses(glasses))
        #expect(lifecycle.session == .closed)
        #expect(lifecycle.status.contains(reason))
    }

    @Test func withoutRegistrationNothingOpens() {
        var lifecycle = lifecycle(.enabled(true), .glasses(.ready), .translating(true), .registration(.unavailable("No Meta AI.")))
        #expect(lifecycle.session == .closed)
        #expect(lifecycle.status == "No Meta AI.")
        #expect(lifecycle.handle(.registration(.registered)) == [.open])
        // Another app in Developer Mode can take the registration away.
        #expect(lifecycle.handle(.registration(.notRegistered)) == [.close])
    }
}

@MainActor
private final class FakeDisplay: CaptionDisplay {
    enum Behavior { case works, refusesToOpen, refusesCaptions, hangs, stallsClosing }

    var onEvent: ((CaptionLifecycle.Event) -> Void)?
    var behavior = Behavior.works
    private(set) var isActive = false
    private(set) var opened = 0
    private(set) var closed = 0
    private(set) var captions: [Caption] = []
    private(set) var attempts = 0
    private(set) var isBusy = false
    private(set) var overlapped = false

    func activate() { isActive = true }
    func register() async throws { onEvent?(.registration(.registered)) }
    func unregister() async throws { onEvent?(.registration(.notRegistered)) }
    var answer: () -> Bool = { true }
    func handle(_ url: URL) async throws -> Bool { answer() }
    func open() {
        opened += 1
        if behavior == .refusesToOpen { onEvent?(.ended(error: "Refused.")) } else { onEvent?(.opened) }
    }
    func close() {
        closed += 1
        // Only every second call gets through.
        if behavior == .stallsClosing, closed % 2 == 1 { return }
        onEvent?(.ended(error: nil))
    }
    func show(_ caption: Caption) async throws {
        attempts += 1
        overlapped = overlapped || isBusy
        isBusy = true
        defer { isBusy = false }
        if behavior == .refusesCaptions { throw CaptionProblem("Refused.") }
        // Ignores cancellation, like a request that never returns.
        if behavior == .hangs { await withCheckedContinuation { hung.append($0) } }
        try await Task.sleep(for: .milliseconds(5))
        captions.append(caption)
    }
    private var hung: [CheckedContinuation<Void, Never>] = []
    func releaseHung() {
        hung.forEach { $0.resume() }
        hung = []
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CaptionControllerTests {
    private let display = FakeDisplay()
    private let defaults: UserDefaults

    init() { defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")! }

    private func controller(interval: TimeInterval = 0.02) -> CaptionController {
        var timing = CaptionController.Timing()
        timing.settle = .milliseconds(20)
        timing.send = .milliseconds(200)
        timing.interval = interval
        // Long waits, such as retries, pass quickly.
        return CaptionController(display: display, defaults: defaults, timing: timing) {
            try await Task.sleep(for: min($0, .milliseconds(200)))
        }
    }

    private func connected(interval: TimeInterval = 0.02) async -> CaptionController {
        let captions = controller(interval: interval)
        await captions.connect()
        display.onEvent?(.glasses(.ready))
        return captions
    }

    private func wait(for condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    @Test func offAndUntouchedUntilTheUserConnects() async {
        let captions = controller()
        captions.setTranslating(true)
        #expect(!captions.isEnabled)
        #expect(!display.isActive)
        #expect(display.opened == 0)

        await captions.connect()
        #expect(display.isActive)
        #expect(captions.isEnabled)
    }

    @Test func theChoiceIsRemembered() async {
        let captions = await connected()
        captions.setEnabled(false)
        display.onEvent?(.registration(.registered))
        #expect(!captions.isEnabled)
        #expect(!CaptionController(display: FakeDisplay(), defaults: defaults).isEnabled)
        await captions.disconnect()
        await captions.connect()
        #expect(captions.isEnabled)
        #expect(CaptionController(display: FakeDisplay(), defaults: defaults).isEnabled)
    }

    @Test func onlyAnAnswerFromMetaAIClearsAProblem() async throws {
        let captions = controller()
        let url = try #require(URL(string: "raybantranslator://"))
        display.onEvent?(.registrationFailed("Old."))
        display.answer = { false }
        await captions.handle(url)
        #expect(captions.problem == "Old.")
        for isMetas in [true, false] {
            display.answer = { [display] in
                display.onEvent?(.registrationFailed("New \(isMetas)."))
                return isMetas
            }
            await captions.handle(url)
            #expect(captions.problem == "New \(isMetas).")
        }
        display.answer = { true }
        await captions.handle(url)
        #expect(captions.problem == nil)
        // Connecting meanwhile solves the problem, so it must not come back.
        display.onEvent?(.registrationFailed("Solved."))
        display.answer = { [display] in
            display.onEvent?(.registration(.registered))
            return false
        }
        await captions.handle(url)
        #expect(captions.problem == nil)
    }

    @Test(arguments: [false, true]) func aStalledCloseIsGivenUp(startsAgain: Bool) async throws {
        display.behavior = .stallsClosing
        let captions = await connected()
        captions.setTranslating(true)
        #expect(captions.lifecycle.session == .showing)
        captions.setTranslating(false)
        #expect(captions.lifecycle.session == .closing)
        if startsAgain { captions.setTranslating(true) }
        try await wait { display.closed == 2 }
        // Longer than another timeout would take.
        try await Task.sleep(for: .milliseconds(400))
        #expect(display.closed == 2)
        #expect(display.opened == (startsAgain ? 2 : 1))
        #expect(captions.lifecycle.session == (startsAgain ? .showing : .closed))
        #expect(captions.lifecycle.hold == nil)
    }

    @Test(arguments: [nil, true, false]) func simulatedGlassesDoNotChangeTheSavedChoice(saved: Bool?) {
        if let saved { defaults.set(saved, forKey: "captions") }
        let captions = controller()
        captions.startSimulating()
        display.onEvent?(.registration(.registered))
        #expect(captions.isEnabled)
        // As if the app quit now.
        let next = FakeDisplay()
        #expect(CaptionController(display: next, defaults: defaults).isEnabled == (saved ?? false))
        #expect(next.isActive == (saved != nil))
        captions.setEnabled(false)
        captions.stopSimulating()
        #expect(captions.isEnabled == (saved ?? false))
        #expect(defaults.object(forKey: "captions") as? Bool == saved)
    }

    @Test func aPhraseIsShownWholeAndTimed() async throws {
        let captions = await connected()
        captions.setTranslating(true)
        captions.heard(1, "ครับ")
        let start = uptime()
        captions.translated(1, "Hello the")
        captions.translated(1, "Hello there")
        try await wait { display.captions.last?.lines.map(\.text) == ["Hello there"] }
        let shown = try #require(captions.takeShownTime(1))
        #expect(shown >= start)
        #expect(captions.takeShownTime(1) == nil)
        #expect(!display.captions.contains { $0.lines.contains { $0.text == "Hello the" } })
    }

    @Test func aBurstIsSentRarelyAndEndsWithTheNewestText() async throws {
        let captions = await connected(interval: 0.1)
        captions.setTranslating(true)
        captions.heard(1, "ครับ")
        let words = (1...40).map { "word\($0)" }
        let start = uptime()
        for end in 1...40 {
            captions.translated(1, words.prefix(end).joined(separator: " "))
            try await Task.sleep(for: .milliseconds(10))
        }
        try await wait { display.captions.last?.lines.last?.text.hasSuffix("word40") == true }
        #expect(Double(display.captions.count) <= (uptime() - start) / 0.1 + 2)
        #expect(!display.overlapped)
    }

    @Test func aNewSessionShowsTheRecentCaptionAgain() async throws {
        let captions = await connected()
        captions.setTranslating(true)
        captions.heard(1, "ครับ")
        captions.translated(1, "Hello.")
        try await wait { display.captions.last?.phraseIDs == [1] }
        let count = display.captions.count
        display.onEvent?(.glasses(.disconnected))
        #expect(captions.lifecycle.session == .closed)
        display.onEvent?(.glasses(.ready))
        try await wait { display.captions.count > count }
        #expect(display.captions.last?.phraseIDs == [1])
        #expect(display.opened == 2)
    }

    @Test func blankWaitsForTheCaptionOnItsWay() async throws {
        let captions = await connected()
        captions.setTranslating(true)
        try await wait { display.captions == [.listening] }
        captions.heard(1, "ครับ")
        captions.translated(1, "Hello.")
        try await wait { display.attempts == 2 }
        captions.blank()
        try await wait { display.captions.last == .blank }
        captions.translated(1, "Hello there.")
        try await Task.sleep(for: .milliseconds(100))
        #expect(display.captions.last == .blank)
        captions.heard(2, "ครับ")
        captions.translated(2, "Again.")
        try await wait { display.captions.last?.phraseIDs == [2] }
    }

    @Test(arguments: [false, true]) func clearAndNewSessionBlankTheGlasses(startsSession: Bool) async throws {
        let captions = await connected()
        let model = AppModel(captions: captions)
        Demo.$isOn.withValue(true) { model.start() }
        defer { model.stop() }
        try await wait { display.captions.last?.phraseIDs.isEmpty == false }
        let cleared = Set(model.lines.map(\.id))
        let count = display.captions.count
        if startsSession { model.startNewSession() } else { model.clearTranscript() }
        #expect(model.lines.isEmpty)
        try await wait { display.captions.dropFirst(count).contains(.blank) }
        // The conversation goes on, without what was cleared.
        try await wait { display.captions.last?.phraseIDs.isEmpty == false }
        let blank = try #require(display.captions.lastIndex(of: .blank))
        #expect(display.captions[blank...].allSatisfy { $0.phraseIDs.isDisjoint(with: cleared) })
        #expect(captions.lifecycle.session == .showing)
        #expect(model.state == .running)
    }

    @Test func stopClosesTheDisplay() async throws {
        let captions = await connected()
        captions.setTranslating(true)
        try await wait { display.captions == [.listening] }
        captions.setTranslating(false)
        #expect(display.closed == 1)
        #expect(captions.lifecycle.session == .closed)
    }

    @Test func refusedCaptionsEndInAClearReason() async throws {
        display.behavior = .refusesCaptions
        let captions = await connected()
        captions.setTranslating(true)
        try await wait { captions.lifecycle.needsShowAgain }
        #expect(captions.lifecycle.status.contains("refused"))
        #expect(display.opened == CaptionLifecycle.retryDelays.count + 1)
    }

    @Test func aSessionThatIsGivenUpIsClosedTwice() async throws {
        display.behavior = .refusesCaptions
        let captions = await connected()
        captions.setTranslating(true)
        try await wait { display.closed > 0 }
        #expect(display.closed == 2)
        try await wait { captions.lifecycle.needsShowAgain }
        #expect(display.closed == 2 * display.opened)
    }

    @Test func aHungCaptionDoesNotBlockTheNextSession() async throws {
        display.behavior = .hangs
        let captions = await connected()
        captions.setTranslating(true)
        try await wait { display.attempts == 1 }
        display.behavior = .works
        try await wait { display.captions == [.listening] }
        #expect(display.opened == 2)
        display.releaseHung()
    }

    @Test func aPhoneWithoutTheToolkitSaysSo() async {
        let captions = CaptionController(display: NoCaptionDisplay("Not here."), defaults: defaults)
        await captions.connect()
        captions.setTranslating(true)
        #expect(captions.problem == "Not here.")
        #expect(captions.lifecycle.status == "Not here.")
        #expect(!captions.isRegistered)
        #expect(!captions.isEnabled)
    }

    @Test func translationContinuesWhenCaptionsFail() async throws {
        for behavior in [FakeDisplay.Behavior.refusesToOpen, .refusesCaptions, .hangs] {
            display.behavior = behavior
            let captions = await connected()
            let model = AppModel(captions: captions)
            Demo.$isOn.withValue(true) { model.start() }
            for _ in 0..<1500 where model.lastLatency == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.lines.first?.translation == "Hello, it's nice to meet you.")
            #expect(model.lastLatency != nil)
            #expect(model.notice == nil)
            #expect(model.state == .running)
            #expect(display.captions.isEmpty)
            model.stop()
            #expect(model.state == .stopped)
            display.releaseHung()
        }
    }

    @Test func theLatencyLogHasTheCaptionOnlyWhenItWasShown() {
        var timing = UtteranceTiming(source: .thai, target: .english, speechStart: 10)
        #expect(LatencyRecord(timing, run: [:]).events["caption_shown"] == nil)
        timing.captionShown = 12.5
        #expect(LatencyRecord(timing, run: [:]).events["caption_shown"] == 2500)
    }
}

struct CaptionConfigurationTests {
    @Test func developerModeNeedsNoValues() {
        for (appID, token) in [("", ""), ("0", "0"), ("0", ""), ("", "0")] {
            let configuration = CaptionConfiguration(appID: appID, clientToken: token)
            #expect(configuration.usesDeveloperMode)
            #expect(configuration.problem == nil)
        }
        #expect(CaptionConfiguration(appID: "123", clientToken: "abc").problem == nil)
    }

    @Test(arguments: [("123", ""), ("123", "0"), ("", "abc"), ("YOUR_META_APP_ID", "YOUR_CLIENT_TOKEN")])
    func halfFinishedValuesAreExplained(appID: String, token: String) {
        #expect(CaptionConfiguration(appID: appID, clientToken: token).problem?.contains("Local.xcconfig") == true)
    }

    @Test func theAppHasWhatTheToolkitReads() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let toolkit = try #require(info["MWDAT"] as? [String: Any])
        #expect(toolkit["AppLinkURLScheme"] as? String == "raybantranslator://")
        let types = info["CFBundleURLTypes"] as? [[String: Any]]
        #expect(types?.first?["CFBundleURLSchemes"] as? [String] == ["raybantranslator"])
        #expect((toolkit["Analytics"] as? [String: Any])?["OptOut"] as? Bool == true)
        #expect((info["UIBackgroundModes"] as? [String])?.contains("bluetooth-central") == true)
        #expect(info["NSBluetoothAlwaysUsageDescription"] is String)
    }
}
