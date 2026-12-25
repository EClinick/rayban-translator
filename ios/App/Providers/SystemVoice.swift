import AVFoundation
import Synchronization

/// Apple's built-in voices, played through the app's audio session.
final class SystemVoice: NSObject, TextToSpeech, AVSpeechSynthesizerDelegate {
    private typealias Continuation = AsyncThrowingStream<SpeechOutputEvent, any Error>.Continuation

    let name = "apple"
    private let engine = Mutex(Engine())
    private let active = Mutex<[ObjectIdentifier: Continuation]>([:])

    /// Apple does not mark the synthesizer Sendable. Only `speak` and `stopSpeaking` are called
    /// after setup.
    private final class Engine: @unchecked Sendable {
        let synthesizer = AVSpeechSynthesizer()
    }

    struct NoVoice: Error, LocalizedError {
        let language: Language
        var errorDescription: String? { "This iPhone has no \(language.name) voice." }
    }

    struct Stalled: Error, LocalizedError {
        var errorDescription: String? { "The iPhone stopped playing speech. Continuing with the next phrase." }
    }

    override init() {
        super.init()
        engine.withLock { $0.synthesizer.delegate = self }
    }

    /// The best installed voice: highest quality, then the preferred region, then Apple's default.
    static func voice(for language: Language) -> AVSpeechSynthesisVoice? {
        let region = language.locale.identifier(.bcp47)
        let standard = AVSpeechSynthesisVoice(language: region)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter {
                (language.needsExactRegion ? $0.language == region : $0.language.hasPrefix(language.rawValue + "-"))
                    && $0.voiceTraits.isEmpty
            }
            .max { score($0, region, standard) < score($1, region, standard) } ?? standard
    }

    private static func score(_ voice: AVSpeechSynthesisVoice, _ region: String,
                              _ standard: AVSpeechSynthesisVoice?) -> Int {
        voice.quality.rawValue * 4 + (voice.language == region ? 2 : 0) + (voice.identifier == standard?.identifier ? 1 : 0)
    }

    /// A short word that the voice can pronounce.
    static func warmUp(_ language: Language) -> String {
        switch language {
        case .english: "ok"
        case .french: "oui"
        case .german: "ja"
        case .indonesian: "ya"
        case .italian: "sì"
        case .japanese: "はい"
        case .korean: "네"
        case .chinese: "好"
        case .portuguese: "sim"
        case .spanish: "sí"
        case .thai: "ครับ"
        case .vietnamese: "vâng"
        }
    }

    /// The first utterance after launch starts about 0.25 s late, so spend that silently.
    func prepare(_ language: Language) async {
        let utterance = AVSpeechUtterance(string: Self.warmUp(language))
        utterance.volume = 0
        do { for try await _ in play(utterance, language) {} } catch {}
    }

    func speak(_ text: String, language: Language) -> AsyncThrowingStream<SpeechOutputEvent, any Error> {
        play(AVSpeechUtterance(string: text), language)
    }

    private func play(_ utterance: AVSpeechUtterance, _ language: Language)
        -> AsyncThrowingStream<SpeechOutputEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<SpeechOutputEvent, any Error>.makeStream()
        guard let voice = Self.voice(for: language) else {
            continuation.finish(throwing: NoVoice(language: language))
            return stream
        }
        utterance.voice = voice
        let key = ObjectIdentifier(utterance)
        active.withLock { $0[key] = continuation }
        // Speech takes well under 0.3 s per character. If the audio system stalls, no callback comes.
        let limit = Duration.seconds(5 + 0.3 * Double(utterance.speechString.count))
        let watchdog = Task { [self] in
            try await Task.sleep(for: limit)
            guard let stalled = active.withLock({ $0.removeValue(forKey: key) }) else { return }
            // A stalled synthesizer stays stuck, so the next clause needs a new one.
            let fresh = Engine()
            fresh.synthesizer.delegate = self
            engine.withLock { $0 = fresh }
            stalled.finish(throwing: Stalled())
        }
        // Holds self until the utterance ends: without the synthesizer the stream would never finish.
        continuation.onTermination = { [self] reason in
            watchdog.cancel()
            if case .cancelled = reason { engine.withLock { $0 }.synthesizer.stopSpeaking(at: .immediate) }
        }
        engine.withLock { $0 }.synthesizer.speak(utterance)
        return stream
    }

    struct Silent: Error, LocalizedError {
        var errorDescription: String? { "The voice produced no sound." }
    }

    /// Renders speech without playing it.
    static func synthesize(_ text: String, language: Language) async throws -> AudioChunk {
        guard let voice = voice(for: language) else { throw NoVoice(language: language) }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        let engine = Engine()
        let parts = AsyncThrowingStream<[Float], any Error> { continuation in
            // The synthesizer calls back from one thread at a time.
            nonisolated(unsafe) let resampler = AudioResampler()
            engine.synthesizer.write(utterance) { buffer in
                // An empty buffer marks the end.
                guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { return continuation.finish() }
                do { if let part = try resampler.convert(buffer) { continuation.yield(part.mono) } } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in engine.synthesizer.stopSpeaking(at: .immediate) }
        }
        var samples: [Float] = []
        for try await part in parts { samples += part }
        // A cancelled stream just ends.
        try Task.checkCancellation()
        guard !SoundLevel(samples).isMuted else { throw Silent() }
        return AudioChunk(samples: samples, sampleRate: AudioResampler.rate, endTime: 0)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let now = uptime()
        _ = active.withLock { $0[ObjectIdentifier(utterance)]?.yield(.started(at: now)) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        end(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        end(utterance)
    }

    private func end(_ utterance: AVSpeechUtterance) {
        let continuation = active.withLock { $0.removeValue(forKey: ObjectIdentifier(utterance)) }
        continuation?.finish()
    }
}
