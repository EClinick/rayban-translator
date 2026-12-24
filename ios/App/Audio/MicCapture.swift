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

/// Streams the current input route's audio, and carries on when the route changes.
@MainActor
final class MicCapture {
    struct NoInput: Error, LocalizedError {
        var errorDescription: String? { "The microphone is not available. Another app may be using it." }
    }

    private let engine = AVAudioEngine()
    private var stream: AsyncStream<AudioChunk>.Continuation?
    private var watcher: Task<Void, Never>?
    private var gate: EchoGate?

    func start(gate: EchoGate? = nil) throws -> AsyncStream<AudioChunk> {
        stop()
        let (audio, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(100))
        self.gate = gate
        stream = continuation
        do { try listen() } catch {
            stop()
            throw error
        }
        watcher = Task { [weak self, engine] in
            let changes = NotificationCenter.default
                .notifications(named: .AVAudioEngineConfigurationChange, object: engine).map { _ in () }
            for await _ in changes { await self?.restart() }
        }
        return audio
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        stream?.finish()
        stream = nil
    }

    private func listen() throws {
        guard let stream else { return }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NoInput() }
        engine.inputNode.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 20), format: format,
                                    block: Self.tap(stream, gate))
        engine.prepare()
        try engine.start()
    }

    private func restart() async {
        for attempt in 1...5 where stream != nil {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            do { return try listen() } catch {
                // The new route is often not usable right away.
                try? await Task.sleep(for: .milliseconds(200 * attempt))
            }
        }
        // Ending the stream tells the conversation that the mic is gone.
        if stream != nil { stop() }
    }

    /// Not isolated, because the audio thread calls it.
    private nonisolated static func tap(_ stream: AsyncStream<AudioChunk>.Continuation,
                                        _ gate: EchoGate?) -> AVAudioNodeTapBlock {
        { buffer, time in
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let count = Int(buffer.frameLength)
            let rate = buffer.format.sampleRate
            let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime)
                : uptime() - Double(count) / rate
            let samples = gate?.isClosed == true ? [Float](repeating: 0, count: count)
                : Array(UnsafeBufferPointer(start: channel, count: count))
            stream.yield(AudioChunk(samples: samples, sampleRate: rate, endTime: start + Double(count) / rate))
        }
    }
}
