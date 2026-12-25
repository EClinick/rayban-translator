import Foundation
import MWDATCore
import MWDATMockDevice
import Testing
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
