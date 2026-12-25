import AVFAudio
import Synchronization
import Testing
@testable import RayBanTranslator

let phone = AudioPort(id: "phone", name: "iPhone Microphone", type: .builtInMic)
let glasses = AudioPort(id: "glasses", name: "Meta RB Display 00D9", type: .bluetoothHFP)

@MainActor
final class FakeSession: AudioSessionControl {
    var availableInputs: [AudioPort]
    var currentInputs = [phone]
    var isInputAvailable = true
    var currentOutputs: [AudioPort] = []
    var outputLatency = 0.0
    var obeys = true
    var calls: [String] = []

    init(_ inputs: [AudioPort]) { availableInputs = inputs }

    func setCategory(_ options: AVAudioSession.CategoryOptions) {
        calls.append(options.contains(.allowBluetoothHFP) ? "category hfp" : "category a2dp")
    }
    func setActive(_ active: Bool) { calls.append(active ? "activate" : "deactivate") }
    func prefer(_ input: AudioPort) {
        calls.append("prefer \(input.id)")
        if obeys { currentInputs = [input] }
    }
    func overrideOutput(_ port: AVAudioSession.PortOverride) {}
}

@MainActor
final class FakeInput: MicInput {
    let hardwareFormat: AVAudioFormat
    var tapFormat: AVAudioFormat?
    var block: AVAudioNodeTapBlock?
    var changeSource: ObjectIdentifier { ObjectIdentifier(self) }

    init(_ format: AVAudioFormat) { hardwareFormat = format }

    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        tapFormat = format
        self.block = block
    }
    var startError: (any Error)?
    func start() throws { if let startError { throw startError } }
    func stop() { block = nil }

    func send(seconds: Double, amplitude: Float = 0.5) {
        block?(tone(hardwareFormat, seconds: seconds, amplitude: amplitude), AVAudioTime(hostTime: mach_absolute_time()))
    }
}

func format(_ rate: Double, _ channels: AVAudioChannelCount = 1) -> AVAudioFormat {
    AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
}

func tone(_ format: AVAudioFormat, seconds: Double, amplitude: Float = 0.5) -> AVAudioPCMBuffer {
    let count = Int(format.sampleRate * seconds)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
    buffer.frameLength = AVAudioFrameCount(count)
    for channel in 0..<Int(format.channelCount) {
        for i in 0..<count {
            buffer.floatChannelData![channel][i] = amplitude * sin(Float(2 * Double.pi * 440 * Double(i) / format.sampleRate))
        }
    }
    return buffer
}

private let hardwareFormats: [(Double, AVAudioChannelCount)] = [
    (48_000, 1), (44_100, 1), (24_000, 1), (16_000, 1), (8_000, 1), (48_000, 2),
]

struct AudioResamplerTests {
    @Test(arguments: hardwareFormats)
    func everyHardwareFormatBecomes16kHzMono(rate: Double, channels: AVAudioChannelCount) throws {
        let resampler = AudioResampler()
        var samples: [Float] = []
        for _ in 0..<20 {
            guard let output = try resampler.convert(tone(format(rate, channels), seconds: 0.05)) else { continue }
            #expect(output.format.sampleRate == 16_000)
            #expect(output.format.channelCount == 1)
            samples += UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))
        }
        #expect(abs(samples.count - 16_000) < 200)
        #expect(abs(SoundLevel(samples).rms - -9) < 1)
    }

    @Test func aNewInputFormatRebuildsTheConverter() throws {
        let resampler = AudioResampler()
        for rate in [16_000.0, 48_000, 8_000, 44_100] {
            var frames = 0
            for _ in 0..<10 { frames += Int(try resampler.convert(tone(format(rate), seconds: 0.1))?.frameLength ?? 0) }
            // The converter holds back a few milliseconds until more audio comes.
            #expect(abs(frames - 16_000) < 400, "\(rate)")
        }
    }

    @Test func levelsAndSilence() {
        #expect(abs(SoundLevel([0.5, -0.5]).peak - -6) < 0.1)
        #expect(!SoundLevel([0, 0.01, 0]).isNearSilence)
        #expect(SoundLevel([0.001, -0.002]).isNearSilence)
        #expect(SoundLevel([]).isNearSilence)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MicCaptureTests {
    @Test(arguments: hardwareFormats)
    func tapUsesTheHardwareFormatAndStreams16kHz(rate: Double, channels: AVAudioChannelCount) async throws {
        let input = FakeInput(format(rate, channels))
        let capture = MicCapture { input }
        let audio = try capture.start()
        #expect(input.tapFormat == input.hardwareFormat)
        #expect(capture.hardwareRate == rate)
        #expect(capture.hardwareChannels == Int(channels))
        for _ in 0..<20 { input.send(seconds: 0.05) }
        capture.stop()
        var count = 0
        for await chunk in audio {
            #expect(chunk.sampleRate == 16_000)
            count += chunk.samples.count
        }
        #expect(abs(count - 16_000) < 200)
    }

    /// The crash on the iPhone: 16 kHz from the glasses' mic was reused for the 48 kHz iPhone mic.
    @Test func everyStartAndRouteChangeGetsANewInputAndItsFormat() async throws {
        var made: [FakeInput] = []
        let rates = [16_000.0, 48_000, 8_000]
        let capture = MicCapture {
            made.append(FakeInput(format(rates[made.count])))
            return made.last!
        }
        _ = try capture.start()
        let audio = try capture.start()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: made[0])
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: made[1])
        while made.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(made.map { $0.tapFormat?.sampleRate } == rates)
        #expect(made[1].block == nil)
        made[2].send(seconds: 0.5)
        capture.stop()
        var count = 0
        for await chunk in audio { count += chunk.samples.count }
        #expect(abs(count - 8_000) < 200)
        #expect(made.count == 3)
    }

    @Test func noInputIsAnErrorAndNoTapIsInstalled() throws {
        var description = AudioStreamBasicDescription()
        description.mFormatID = kAudioFormatLinearPCM
        let nothing = try #require(AVAudioFormat(streamDescription: &description))
        #expect(nothing.sampleRate == 0)
        let input = FakeInput(nothing)
        #expect(throws: MicUnavailable.self) { try MicCapture { input }.start() }
        #expect(input.tapFormat == nil)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MicTestRouteTests {
    private func finish(_ test: MicTest) async throws {
        while test.active != nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func glassesInputIsChosenAfterCategoryAndActivation() async throws {
        let session = FakeSession([phone, glasses])
        let route = AudioRoute(session: session)
        try route.activate(.glassesMic)
        try await route.useInput(.bluetoothHFP)
        #expect(session.calls == ["category hfp", "activate", "prefer glasses"])
        #expect(route.input == "Meta RB Display 00D9")
        #expect(route.isUsing(.bluetoothHFP))
    }

    @Test func iPhoneInputIsForcedWhileGlassesAreConnected() async throws {
        let session = FakeSession([glasses, phone])
        session.currentInputs = [glasses]
        let route = AudioRoute(session: session)
        try route.activate(.phoneMic)
        try await route.useInput(.builtInMic)
        #expect(session.calls.prefix(3) == ["category a2dp", "activate", "prefer phone"])
        #expect(route.isUsing(.builtInMic))
    }

    @Test func missingOrRefusedGlassesInputIsAnError() async throws {
        let without = AudioRoute(session: FakeSession([phone]))
        await #expect(throws: AudioRoute.NoGlassesMic.self) { try await without.useInput(.bluetoothHFP, timeout: 0.2) }
        let stubborn = FakeSession([phone, glasses])
        stubborn.obeys = false
        await #expect(throws: AudioRoute.WrongInput(wanted: "Meta RB Display 00D9", actual: "iPhone Microphone")) {
            try await AudioRoute(session: stubborn).useInput(.bluetoothHFP, timeout: 0.2)
        }
    }

    @Test func aGlassesMicThatAppearsLateIsStillUsed() async throws {
        let session = FakeSession([phone])
        let route = AudioRoute(session: session)
        Task {
            try await Task.sleep(for: .milliseconds(250))
            session.availableInputs.append(glasses)
        }
        try await route.useInput(.bluetoothHFP)
        #expect(session.calls == ["prefer glasses"])
    }

    @Test func aMicThatSendsNothingFailsTheTake() async throws {
        let test = MicTest(route: AudioRoute(session: FakeSession([phone, glasses])),
                           microphone: MicCapture(patience: 0.3) { FakeInput(format(16_000)) }, hasPermission: { true }, requestSpeech: { true })
        test.record(.glasses)
        try await finish(test)
        #expect(test.problem?.contains("sends no audio") == true)
        #expect(test.results.isEmpty)
        #expect(test.files.isEmpty)
    }

    @Test func losingTheGlassesMidTakeFailsTheTake() async throws {
        let session = FakeSession([phone, glasses])
        let input = FakeInput(format(16_000))
        let test = MicTest(route: AudioRoute(session: session), microphone: MicCapture { input }, countdown: 0,
                           hasPermission: { true }, requestSpeech: { true })
        test.record(.glasses)
        while input.block == nil { try await Task.sleep(for: .milliseconds(5)) }
        input.send(seconds: 1)
        while test.live == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(test.live?.input == "Meta RB Display 00D9")
        #expect(test.live?.sampleRate == 16_000)
        session.currentInputs = [phone]
        input.send(seconds: 9.5)
        try await finish(test)
        #expect(test.problem?.contains("did not switch") == true)
        #expect(test.results.isEmpty)
    }

    @Test(arguments: [(Float(0.0005), true), (0.1, false)])
    func aTakeNearSilenceIsFlagged(amplitude: Float, silent: Bool) async throws {
        let input = FakeInput(format(8_000))
        let test = MicTest(route: AudioRoute(session: FakeSession([phone, glasses])), microphone: MicCapture { input },
                           countdown: 0, hasPermission: { true }, requestSpeech: { true }) { _, _ in .init(text: "") }
        test.record(.glasses)
        while input.block == nil { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<11 { input.send(seconds: 1, amplitude: amplitude) }
        try await finish(test)
        let result = try #require(test.results[.glasses], "\(test.problem ?? "")")
        #expect(result.isSilent == silent)
        #expect(result.sampleRate == 8_000)
        #expect(result.summary.contains("NEARLY SILENT") == silent)
        if let folder = test.folder { try FileManager.default.removeItem(at: folder) }
    }

    // MARK: Microphone unavailable

    private func problem(_ session: FakeSession, _ input: FakeInput, _ position: MicTest.Position = .table,
                         allowed: Bool = true, during: (MicTest) async throws -> Void = { _ in }) async throws -> String {
        let test = MicTest(route: AudioRoute(session: session), microphone: MicCapture(patience: 5) { input },
                           hasPermission: { allowed }, requestSpeech: { true })
        test.record(position)
        var counted = false
        let watching = Task { while test.active != nil {
            if case .countdown = test.phase { counted = true }
            try await Task.sleep(for: .milliseconds(5))
        } }
        try await during(test)
        try await watching.value
        #expect(!counted)
        #expect(test.results.isEmpty)
        #expect(test.files.isEmpty)
        return try #require(test.problem)
    }

    @Test func deniedPermissionIsNamed() async throws {
        let text = try await problem(FakeSession([phone]), FakeInput(format(48_000)), allowed: false)
        #expect(text == MicUnavailable(.denied).errorDescription)
    }

    @Test func noInputIsNamedWithMirroring() async throws {
        let session = FakeSession([])
        session.currentInputs = []
        session.isInputAvailable = false
        let text = try await problem(session, FakeInput(format(48_000)))
        #expect(text.hasPrefix("Microphone unavailable."))
        #expect(text.contains("iPhone Mirroring"))
    }

    @Test func engineStartFailureIsNamed() async throws {
        let input = FakeInput(format(48_000))
        input.startError = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "engine broke"])
        let text = try await problem(FakeSession([phone]), input)
        #expect(text == MicUnavailable(.system("engine broke")).errorDescription)
    }

    /// What iPhone Mirroring does: the route looks right and only zeros arrive.
    @Test func digitalSilenceFromTheIPhoneFailsWithoutACountdown() async throws {
        let input = FakeInput(format(48_000))
        let text = try await problem(FakeSession([phone]), input, .pocket) { test in
            while input.block == nil { try await Task.sleep(for: .milliseconds(5)) }
            for _ in 0..<20 { input.send(seconds: 0.1, amplitude: 0) }
        }
        #expect(text == MicUnavailable(.muted).errorDescription)
    }

    @Test func interruptionIsNamed() async throws {
        let route = AudioRoute(session: FakeSession([]))
        try await Task.sleep(for: .milliseconds(200))
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        await #expect(throws: MicUnavailable(.interrupted)) { try await route.useInput(.builtInMic) }
    }
}

@MainActor
struct RecognizerReadinessTests {
    private func result(_ language: Language, amplitude: Float = 0.18,
                        _ recognize: @escaping @Sendable () throws -> String) async throws -> MicTest.Result {
        let test = MicTest(route: AudioRoute(session: FakeSession([phone])), recognize: { _, _ in .init(text: try recognize()) })
        let recording = AudioChunk(samples: (0..<160_000).map { $0 % 2 == 0 ? amplitude : -amplitude },
                                   sampleRate: 16_000, endTime: 0)
        try await test.evaluate(recording, .glasses, .init(input: "Meta RB Display 00D9", type: "BluetoothHFP",
            sampleRate: 16_000, channels: 1, level: SoundLevel(recording.samples)), language)
        if let folder = test.folder { try FileManager.default.removeItem(at: folder) }
        return try #require(test.results[.glasses])
    }

    /// The error the iPhone logged.
    private nonisolated static let missing = NSError(domain: "SFSpeechErrorDomain", code: 4, userInfo: [
        NSLocalizedDescriptionKey: "No GeneralASR asset for language th"])

    @Test func missingAssetErrorsMeanNotInstalled() {
        #expect(SpeechModelProblem(Self.missing, .thai) == SpeechModelProblem(.thai, .notInstalled))
        let old = NSError(domain: "kLSRErrorDomain", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "No Assistant asset for language th-TH"])
        #expect(SpeechModelProblem(old, .thai)?.kind == .notInstalled)
        #expect(SpeechModelProblem(NSError(domain: "SFSpeechErrorDomain", code: 2), .thai) == nil)
        #expect(SpeechModelProblem(NSError(domain: "other", code: 4), .thai) == nil)
    }

    @Test func aMissingModelDoesNotHideAWorkingMic() async throws {
        let result = try await result(.thai) { throw Self.missing }
        #expect(result.recognizer == .notInstalled)
        #expect(result.headline == "Mic OK (-15 dBFS), 0 words \u{2014} recognizer Thai not installed")
        #expect(result.error?.contains("Settings > General > Keyboard") == true)
        for part in ["BluetoothHFP", "16000 Hz", "10.0 s", "peak -15 dBFS"] { #expect(result.summary.contains(part)) }
    }

    @Test func aWorkingRecognizerIsNamedWithItsLanguage() async throws {
        let heard = try await result(.english) { "hello over there" }
        #expect(heard.headline == "Mic OK (-15 dBFS), 3 words \u{2014} recognizer English")
        let nothing = try await result(.thai, amplitude: 0.001) { "" }
        #expect(nothing.headline == "Mic nearly silent (-60 dBFS), 0 words \u{2014} recognizer Thai")
        #expect(nothing.recognizer == .ready)
    }

    @Test func onlineRecognitionIsNamed() async throws {
        let test = MicTest(route: AudioRoute(session: FakeSession([phone])), recognize: { _, _ in
            .init(text: "สวัสดีครับ", confidence: 0.9, mode: .server)
        })
        let recording = AudioChunk(samples: [Float](repeating: 0.1, count: 160_000), sampleRate: 16_000, endTime: 0)
        try await test.evaluate(recording, .table, .init(input: "iPhone", type: "MicrophoneBuiltIn", sampleRate: 48_000,
                                                         channels: 1, level: SoundLevel(recording.samples)), .thai)
        if let folder = test.folder { try FileManager.default.removeItem(at: folder) }
        let result = try #require(test.results[.table])
        #expect(result.mode == .server)
        #expect(result.headline.hasSuffix("recognizer Thai, online (Apple)"))
    }

    /// A fresh install, where the test runs before Start ever asked.
    @Test(arguments: [true, false])
    func speechPermissionIsAskedBeforeRecording(allowed: Bool) async throws {
        let input = FakeInput(format(16_000))
        let session = FakeSession([phone])
        let answer = Mutex<Bool?>(nil)
        let test = MicTest(route: AudioRoute(session: session), microphone: MicCapture { input }, countdown: 0,
                           hasPermission: { true }, requestSpeech: {
            #expect(await session.calls.isEmpty)
            answer.withLock { $0 = allowed }
            return allowed
        }) { _, language in
            guard answer.withLock({ $0 }) == true else { throw ServerSpeechError(failure: .notAllowed, language: language) }
            return .init(text: "สวัสดีครับ", mode: .server)
        }
        test.record(.table)
        while input.block == nil { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<11 { input.send(seconds: 1) }
        while test.active != nil { try await Task.sleep(for: .milliseconds(5)) }
        if let folder = test.folder { try FileManager.default.removeItem(at: folder) }
        let result = try #require(test.results[.table])
        #expect(result.recognizer == (allowed ? .ready : .failed))
        #expect(result.error?.contains("Speech recognition is off") == (allowed ? nil : true))
    }

    @Test func recordsWithThePickedLanguage() async throws {
        let input = FakeInput(format(16_000))
        let test = MicTest(route: AudioRoute(session: FakeSession([phone, glasses])), microphone: MicCapture { input },
                           countdown: 0, hasPermission: { true }, requestSpeech: { true }) { _, language in .init(text: language.rawValue) }
        #expect(test.language == .thai)
        test.language = .english
        test.record(.glasses)
        while input.block == nil { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<11 { input.send(seconds: 1) }
        while test.active != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(test.results[.glasses]?.language == .english)
        #expect(test.results[.glasses]?.transcript == "en")
        if let folder = test.folder { try FileManager.default.removeItem(at: folder) }
    }
}
