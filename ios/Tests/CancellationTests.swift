import Foundation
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

    @Test func cancelEndsAMicTestRecordingAtOnce() async throws {
        let input = FakeInput(format(48_000))
        let test = MicTest(route: AudioRoute(session: FakeSession([phone])), microphone: MicCapture { input },
                           countdown: 0.2, hasPermission: { true }, requestSpeech: { true })
        test.record(.table)
        let speaking = Task {
            while !Task.isCancelled {
                input.send(seconds: 0.05)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { speaking.cancel() }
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

    @Test func aTakeCancelledDuringRecognitionLeavesTheEarlierOneAlone() async throws {
        let test = MicTest(route: AudioRoute(), recognize: { recording, _ in
            // Recognition that finishes normally although it was cancelled.
            if recording.samples[0] > 0.5 { withUnsafeCurrentTask { $0?.cancel() } }
            return .init(text: recording.samples[0] > 0.5 ? "cancelled" : "kept")
        })
        func take(_ level: Float) -> Task<Void, any Error> {
            let recording = AudioChunk(samples: [Float](repeating: level, count: 16_000), sampleRate: 16_000, endTime: 0)
            return Task { try await test.evaluate(recording, .table, .init(
                input: "test", type: "test", sampleRate: 48_000, channels: 1, level: SoundLevel(recording.samples)), .thai) }
        }
        await #expect(throws: CancellationError.self) { try await take(0.9).value }
        #expect(test.results.isEmpty)
        #expect(test.files.isEmpty)

        try await take(0.1).value
        let folder = try #require(test.folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = try test.files.map { try Data(contentsOf: $0) }
        #expect(before.count == 3)

        await #expect(throws: CancellationError.self) { try await take(0.9).value }
        #expect(test.results[.table]?.transcript == "kept")
        #expect(try test.files.map { try Data(contentsOf: $0) } == before)
    }

    @Test func aLanguageCheckThatEndsLateLeavesTheConversationsAudioOn() {
        let session = FakeSession([phone])
        let model = AppModel(route: AudioRoute(session: session))
        model.start()
        model.languageCheckEnded()
        #expect(session.calls.isEmpty)
        model.stop()
        session.calls = []
        model.languageCheckEnded()
        #expect(session.calls == ["deactivate"])
    }
}
