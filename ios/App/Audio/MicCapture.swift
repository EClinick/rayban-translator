@preconcurrency import AVFAudio
import Synchronization

/// Keeps the app from translating its own voice.
///
/// When the iPhone's speaker is playing, its mic hears it, so the mic is replaced by silence.
/// The glasses play at the ear, too quietly for the iPhone to pick up from a normal distance.
final class EchoGate: Sendable {
    private struct State {
        var speaking = false
        var closedUntil: TimeInterval = 0
        var phoneSpeaker = false
    }

    /// Covers the room's echo and the output delay after speech ends.
    private static let tail = 0.25
    private let state = Mutex(State())

    func setSpeaking(_ speaking: Bool) {
        state.withLock {
            if $0.speaking, !speaking { $0.closedUntil = uptime() + Self.tail }
            $0.speaking = speaking
        }
    }

    func setPhoneSpeaker(_ inUse: Bool) { state.withLock { $0.phoneSpeaker = inUse } }

    var isClosed: Bool {
        state.withLock { $0.phoneSpeaker && ($0.speaking || uptime() < $0.closedUntil) }
    }
}

/// One microphone connection. Tests supply their own.
@MainActor
protocol MicInput: AnyObject {
    /// What the hardware delivers right now.
    var hardwareFormat: AVAudioFormat { get }
    /// The object that posts `AVAudioEngineConfigurationChange`.
    var changeSource: ObjectIdentifier { get }
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock)
    func start() throws
    func stop()
}

@MainActor
private final class EngineInput: MicInput {
    private let engine = AVAudioEngine()

    var hardwareFormat: AVAudioFormat { engine.inputNode.inputFormat(forBus: 0) }
    var changeSource: ObjectIdentifier { ObjectIdentifier(engine) }

    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        engine.inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format,
                                    block: block)
    }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Streams the current input route as 16 kHz mono, and carries on when the route changes.
@MainActor
final class MicCapture {
    /// What the audio thread last delivered, for `watch`.
    private final class Pulse: Sendable {
        private let state = Mutex((heard: uptime(), silence: 0.0))

        func add(_ seconds: Double, isSilent: Bool) {
            state.withLock { $0 = (uptime(), isSilent ? $0.silence + seconds : 0) }
        }

        func reset() { state.withLock { $0 = (uptime(), 0) } }
        var sinceHeard: Double { state.withLock { uptime() - $0.heard } }
        var silence: Double { state.withLock { $0.silence } }
    }

    /// This much pure digital silence means the mic is muted, not that the room is quiet.
    private static let longestSilence = 1.5

    private let makeInput: @MainActor () -> any MicInput
    private var input: (any MicInput)?
    private var stream: AsyncStream<AudioChunk>.Continuation?
    private var watcher: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private let pulse = Pulse()
    private let patience: Double
    /// Why the stream ended by itself.
    private(set) var failure: MicUnavailable?
    private var gate: EchoGate?
    /// The hardware's own format, before conversion.
    private(set) var hardwareRate = 0.0
    private(set) var hardwareChannels = 0

    /// `patience` is how long a running mic may deliver nothing.
    init(patience: Double = 3, makeInput: @escaping @MainActor () -> any MicInput = { EngineInput() }) {
        self.patience = patience
        self.makeInput = makeInput
    }

    /// The stream ends if the mic goes away, and `failure` says why. `allowsMute` is for headsets,
    /// which may send pure silence while nobody speaks.
    func start(gate: EchoGate? = nil, allowsMute: Bool = false) throws -> AsyncStream<AudioChunk> {
        stop()
        failure = nil
        let (audio, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(100))
        self.gate = gate
        stream = continuation
        let changes = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange)
            .map { $0.object.map { ObjectIdentifier($0 as AnyObject) } }
        watcher = Task { [weak self] in
            for await source in changes where source == self?.input?.changeSource { await self?.restart() }
        }
        do { try listen() } catch {
            stop()
            throw error
        }
        watchdog = Task { [weak self] in await self?.watch(allowsMute: allowsMute) }
        return audio
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        watchdog?.cancel()
        watchdog = nil
        input?.stop()
        input = nil
        stream?.finish()
        stream = nil
    }

    /// Makes a new input every time. An engine that has been used keeps the previous route's format
    /// (16 kHz after the glasses' mic), and a tap with a format other than the hardware's crashes.
    private func listen() throws {
        guard let stream else { return }
        input?.stop()
        let input = makeInput()
        self.input = input
        let format = input.hardwareFormat
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicUnavailable(.noInput) }
        hardwareRate = format.sampleRate
        hardwareChannels = Int(format.channelCount)
        pulse.reset()
        input.installTap(format: format, block: Self.tap(stream, gate, pulse))
        do { try input.start() } catch { throw MicUnavailable(.system(error.localizedDescription)) }
    }

    private func watch(allowsMute: Bool) async {
        while !Task.isCancelled {
            if pulse.sinceHeard > patience { return fail(.stalled) }
            if !allowsMute, pulse.silence >= Self.longestSilence { return fail(.muted) }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func fail(_ cause: MicUnavailable.Cause) {
        failure = MicUnavailable(cause)
        stop()
    }

    private func restart() async {
        for attempt in 1...5 where stream != nil && !Task.isCancelled {
            do { return try listen() } catch {
                // The new route is often not usable right away.
                try? await Task.sleep(for: .milliseconds(200 * attempt))
            }
        }
        // Ending the stream tells the conversation that the mic is gone.
        if stream != nil, !Task.isCancelled { fail(.noInput) }
    }

    /// Not isolated, because the audio thread calls it.
    private nonisolated static func tap(_ stream: AsyncStream<AudioChunk>.Continuation,
                                        _ gate: EchoGate?, _ pulse: Pulse) -> AVAudioNodeTapBlock {
        let resampler = AudioResampler()
        return { buffer, time in
            let duration = Double(buffer.frameLength) / buffer.format.sampleRate
            let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : uptime() - duration
            guard let mono = try? resampler.convert(buffer), let channel = mono.floatChannelData?[0] else { return }
            let count = Int(mono.frameLength)
            let heard = UnsafeBufferPointer(start: channel, count: count)
            pulse.add(duration, isSilent: heard.allSatisfy { $0 == 0 })
            let samples = gate?.isClosed == true ? [Float](repeating: 0, count: count)
                : Array(heard)
            stream.yield(AudioChunk(samples: samples, sampleRate: AudioResampler.rate, endTime: start + duration))
        }
    }
}
