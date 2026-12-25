import Foundation
import MWDATCore
import MWDATMockDevice
import Testing
import WebKit
@testable import RayBanTranslator

/// The real implementation against the glasses that Meta's toolkit simulates.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MWDATCaptionDisplayTests {
    private func wait(_ what: String, for condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), "\(what)")
    }

    @Test func metaDecidesWhichURLsAreItsOwn() async throws {
        let display = MWDATCaptionDisplay()
        func handle(_ url: String) async throws -> Bool { try await display.handle(#require(URL(string: url))) }
        #expect(try await !handle("raybantranslator://"))
        #expect(try await !handle("raybantranslator://other?x=1"))
        #expect(try await handle("raybantranslator://?metaWearablesAction=unregister"))
        // An answer without its values is still Meta's, and the user hears about it.
        await #expect(throws: CaptionProblem.self) { try await handle("raybantranslator://?metaWearablesAction=register") }
    }

    @Test func aFailedConnectionFromMetaAIIsExplained() async {
        let display = MWDATCaptionDisplay()
        let captions = CaptionController(display: display, defaults: UserDefaults(suiteName: "captions-\(UUID().uuidString)")!)
        await display.finishRegistration {}
        #expect(captions.problem == nil)
        await display.finishRegistration { throw RegistrationRequestError.networkUnavailable }
        #expect(captions.problem == "Connecting from Meta AI did not work. \(RegistrationRequestError.networkUnavailable.description)")
        #expect(captions.lifecycle == CaptionLifecycle())
    }

    /// What Meta's simulated lens shows, line by line.
    private func text(on lens: UIView) async throws -> [String] {
        func webView(in view: UIView) -> WKWebView? {
            view as? WKWebView ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
        }
        let page = try #require(webView(in: lens))
        let text = try await page.evaluateJavaScript("document.getElementById('app')?.innerText") as? String ?? ""
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @Test func mockGlassesShowWhatTheAppSends() async throws {
        let defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")!
        let captions = CaptionController(display: MWDATCaptionDisplay(), defaults: defaults)
        let simulated = SimulatedGlasses(captions: captions)
        await simulated.setOn(true)
        #expect(simulated.isOn)
        #expect(simulated.problem == nil)
        try await wait("ready: \(captions.lifecycle.status)") { captions.lifecycle.glasses == .ready && captions.isEnabled }
        let lens = try #require(simulated.glasses).services.display.createPreviewView()
        // Draws only on screen.
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        let screen = try #require(windows.first)
        lens.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        screen.addSubview(lens)
        defer { lens.removeFromSuperview() }
        func lensShows(_ lines: [String]) async throws {
            var shown: [String] = []
            for _ in 0..<500 {
                shown = try await text(on: lens)
                if shown == lines { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            Issue.record("The lens shows \(shown) instead of \(lines)")
        }

        captions.setTranslating(true)
        try await wait("showing: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }
        try await lensShows(["Captions on"])
        captions.showsSource = true
        captions.heard(1, "¿Está cerca la estación?")
        captions.translated(1, "Walk straight for two blocks, then turn left.")
        try await lensShows(["¿Está cerca la estación?", "Walk straight for two", "blocks, then turn left."])
        captions.blank()
        try await lensShows([])

        simulated.setFolded(true)
        try await wait("closed after folding") { captions.lifecycle.session == .closed }
        simulated.setFolded(false)
        try await wait("showing after unfolding: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }

        simulated.setDisconnected(true)
        try await wait("closed after disconnecting") { captions.lifecycle.session == .closed }
        #expect(captions.lifecycle.glasses == .disconnected)
        simulated.setDisconnected(false)
        try await wait("showing after reconnecting: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }

        captions.setTranslating(false)
        try await wait("closed after stop") { captions.lifecycle.session == .closed }

        await simulated.setOn(false)
        #expect(!MockDeviceKit.shared.isEnabled)
        try await wait("not connected any more") { !captions.isRegistered }
        #expect(!captions.isEnabled)
        #expect(defaults.object(forKey: "captions") == nil)
    }

    @Test func disconnectingFromMetaAITurnsMockGlassesOff() async throws {
        let defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")!
        let captions = CaptionController(display: MWDATCaptionDisplay(), defaults: defaults)
        let model = AppModel(captions: captions)
        #expect(!model.simulatedGlasses.isOn)
        // Twice, because the toolkit has to work again afterwards.
        for _ in 1...2 {
            await model.simulatedGlasses.setOn(true)
            captions.setTranslating(true)
            try await wait("showing: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }

            await model.disconnectFromMetaAI()
            #expect(!model.simulatedGlasses.isOn)
            #expect(model.simulatedGlasses.glasses == nil)
            #expect(!MockDeviceKit.shared.isEnabled)
            #expect(!captions.isEnabled)
            #expect(captions.problem == nil)
            #expect(defaults.object(forKey: "captions") == nil)
            try await wait("not connected any more") { !captions.isRegistered && captions.lifecycle.session == .closed }
            captions.setTranslating(false)
        }
    }

    @Test func disconnectingWhileMockGlassesTurnOnWins() async throws {
        let defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")!
        let model = AppModel(captions: CaptionController(display: MWDATCaptionDisplay(), defaults: defaults))
        @MainActor final class Seen { var published = false }
        let seen = Seen()
        withObservationTracking {
            _ = (model.simulatedGlasses.glasses, model.simulatedGlasses.isOn)
        } onChange: {
            // Runs once the change is made and the main actor is free again, as SwiftUI would.
            Task { @MainActor in
                seen.published = model.simulatedGlasses.glasses != nil || model.simulatedGlasses.isOn
            }
        }
        // Both wait for the main actor, so the second runs as soon as the first starts waiting.
        let turningOn = Task { await model.simulatedGlasses.setOn(true) }
        let disconnecting = Task {
            #expect(model.simulatedGlasses.isChanging)
            #expect(!model.simulatedGlasses.isOn)
            await model.disconnectFromMetaAI()
        }
        await disconnecting.value
        await turningOn.value
        #expect(!seen.published)
        #expect(!model.simulatedGlasses.isOn)
        #expect(!model.simulatedGlasses.isChanging)
        #expect(model.simulatedGlasses.glasses == nil)
        #expect(!MockDeviceKit.shared.isEnabled)
        #expect(!model.captions.isEnabled)
        try await wait("not connected any more") { !model.captions.isRegistered }
    }

    @Test(arguments: [false, true]) func mockGlassesThatCannotTurnOnSayWhyOnlyIfWanted(isWanted: Bool) async throws {
        let defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")!
        let captions = CaptionController(display: MWDATCaptionDisplay(), defaults: defaults)
        let simulated = SimulatedGlasses(captions: captions) { throw MockDeviceKitError.notEnabled }
        let turningOn = Task { await simulated.setOn(true) }
        let turningOff = Task { if !isWanted { await simulated.setOn(false) } }
        await turningOff.value
        await turningOn.value
        #expect((simulated.problem != nil) == isWanted)
        #expect(!simulated.isOn)
        #expect(simulated.glasses == nil)
        #expect(!MockDeviceKit.shared.isEnabled)
    }

    @Test func closingBeforeTheDisplayStartsDoesNotWait() async throws {
        let display = MWDATCaptionDisplay()
        var glasses = CaptionLifecycle.Glasses.none
        var opened = 0
        var ended = 0
        display.onEvent = {
            switch $0 {
            case .glasses(let new): glasses = new
            case .opened: opened += 1
            case .ended: ended += 1
            default: break
            }
        }
        display.activate()
        MockDeviceKit.shared.enable()
        let mock = try MockDeviceKit.shared.pairGlasses(model: .metaRayBanDisplay)
        mock.powerOn()
        mock.unfold()
        mock.don()
        try await wait("ready") { glasses == .ready }
        display.open()
        let start = uptime()
        // The display starts a fraction of a millisecond after it is added.
        while display.current?.display == nil, uptime() - start < 5 { await Task.yield() }
        try #require(display.current?.display != nil)
        display.close()
        for _ in 0..<200 where ended == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(ended == 1)
        #expect(opened == 0)
        #expect(display.current == nil)
        await MockDeviceKit.shared.disable()
    }

    @Test func captionsFollowTheGlasses() async throws {
        let defaults = UserDefaults(suiteName: "captions-\(UUID().uuidString)")!
        let captions = CaptionController(display: MWDATCaptionDisplay(), defaults: defaults)
        // Starts the toolkit, which has to happen before the simulated glasses.
        await captions.connect()

        MockDeviceKit.shared.enable()
        let glasses = try MockDeviceKit.shared.pairGlasses(model: .metaRayBanDisplay)
        try await wait("registered") { captions.isRegistered }
        #expect(captions.isEnabled)
        glasses.powerOn()
        glasses.unfold()
        glasses.don()
        try await wait("glasses ready") { captions.lifecycle.glasses == .ready }
        #expect(captions.lifecycle.session == .closed)

        captions.setTranslating(true)
        try await wait("showing: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }
        captions.heard(1, "สถานีรถไฟอยู่ใกล้ที่นี่ไหมครับ")
        captions.translated(1, "Is the train station near here?")
        captions.heard(2, "เดินตรงไปสองช่วงตึก")
        captions.translated(2, "Walk straight for two blocks, then turn left.")
        var shown: Double?
        try await wait("caption accepted") { shown = captions.takeShownTime(2) ?? shown; return shown != nil }

        glasses.fold()
        try await wait("closed after folding") { captions.lifecycle.session == .closed }
        #expect(!captions.lifecycle.needsShowAgain)
        glasses.unfold()
        glasses.don()
        try await wait("showing again: \(captions.lifecycle.status)") { captions.lifecycle.session == .showing }

        captions.setTranslating(false)
        try await wait("closed after stop") { captions.lifecycle.session == .closed }

        glasses.services.setDATAppUpdateRequirementEnabled(true)
        captions.setTranslating(true)
        try await wait("asks for an update") { captions.lifecycle.status.contains("Device Access Toolkit") }
        captions.setTranslating(false)
        await MockDeviceKit.shared.unpairDevice(glasses)
        await MockDeviceKit.shared.disable()
    }
}
