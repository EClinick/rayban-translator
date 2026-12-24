import AVFAudio
import Testing
@testable import RayBanTranslator

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CancellationTests {
    @Test func stopDuringStartupStaysStopped() async {
        let model = AppModel()
        Demo.$isOn.withValue(true) { model.start() }
        let startup = model.conversation
        model.stop()
        await startup?.value
        #expect(model.state == .stopped)
        #expect(model.route.input == "Not in use")
    }

    /// Needs `xcrun simctl privacy <device> grant microphone <bundle id>`, or it is skipped.
    @Test(.enabled(if: AVAudioApplication.shared.recordPermission == .granted))
    func cancelEndsAMicTestRecordingAtOnce() async throws {
        let test = MicTest(route: AudioRoute())
        test.record(.table)
        while test.active != nil {
            if case .recording = test.phase { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(test.active == .table, "\(test.problem ?? "")")
        let cancelled = uptime()
        test.cancel()
        while test.active != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(uptime() - cancelled < 1)
        #expect(test.results.isEmpty)
        #expect(test.problem == nil)
    }
}
