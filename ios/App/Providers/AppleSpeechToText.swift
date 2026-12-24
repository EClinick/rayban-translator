@preconcurrency import AVFoundation
import Speech

/// Apple's on-device recognition. English and Spanish use `SpeechTranscriber` where the iPhone has
/// it. Thai, which it lacks, uses `DictationTranscriber`.
struct AppleSpeechToText: SpeechToText {
    let name = "apple-speech"

    enum Engine: Sendable {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let module): module
            case .dictation(let module): module
            }
        }

        var label: String {
            switch self {
            case .speech: "SpeechTranscriber"
            case .dictation: "DictationTranscriber"
            }
        }
    }

    struct Unavailable: Error, LocalizedError {
        let errorDescription: String?
    }

    /// Nil if this iPhone cannot recognize the language on device.
    static func engine(for language: Language) async -> Engine? {
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) {
            return .speech(SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: language.locale) {
            return .dictation(DictationTranscriber(
                locale: locale, contentHints: [.farField], transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults, .frequentFinalization],
                attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
        }
        return nil
    }

    func transcripts(from audio: AsyncStream<AudioChunk>, language: Language) -> AsyncThrowingStream<Transcript, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Self.recognize(audio, language) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func recognize(_ audio: AsyncStream<AudioChunk>, _ language: Language,
                                  yield: @escaping @Sendable (Transcript) -> Void) async throws {
        guard let engine = await engine(for: language) else {
            throw Unavailable(errorDescription: "This iPhone cannot recognize \(language.name) on device.")
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [engine.module]) else {
            throw Unavailable(errorDescription: "The \(language.name) speech model is not ready on this device.")
        }
        let analyzer = SpeechAnalyzer(modules: [engine.module],
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)
        let session = RecognitionSession(language: language, yield: yield)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    switch engine {
                    case .speech(let module):
                        for try await result in module.results {
                            await session.handle(result.text, result.range, isFinal: result.isFinal)
                        }
                    case .dictation(let module):
                        for try await result in module.results {
                            await session.handle(result.text, result.range, isFinal: result.isFinal)
                        }
                    }
                }
                group.addTask { try await feed(audio, to: analyzer, format, session) }
                try await group.waitForAll()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        await session.flush(speechEnd: nil)
    }

    private static func feed(_ audio: AsyncStream<AudioChunk>, to analyzer: SpeechAnalyzer,
                             _ format: AVAudioFormat, _ session: RecognitionSession) async throws {
        let (inputs, input) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: inputs)
        let converter = AudioConverter(to: format)
        var pauses = PauseDetector()
        var heard = 0.0
        for await chunk in audio {
            guard let buffer = try converter.convert(chunk) else { continue }
            let pause = pauses.add(chunk.samples, sampleRate: chunk.sampleRate)
            heard += Double(chunk.samples.count) / chunk.sampleRate
            await session.setOrigin(chunk.endTime - heard)
            input.yield(AnalyzerInput(buffer: buffer))
            let stalled = await session.isStalled
            if pause != nil || stalled {
                let end = CMTime(seconds: converter.produced, preferredTimescale: 48_000)
                let speechEnd = pause?.speechEnd
                // Not awaited, because audio has to keep flowing for this to finish.
                Task {
                    try? await analyzer.finalize(through: end)
                    // The last results are published by now but may not have been read yet.
                    try? await Task.sleep(for: .milliseconds(60))
                    await session.flush(speechEnd: speechEnd)
                }
            }
        }
        input.finish()
        try Task.checkCancellation()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }
}

/// Turns recognition results into transcripts with times on the `uptime()` clock.
private actor RecognitionSession {
    /// Text that has not changed for this long is finished, even if noise hides the pause.
    private static let patience = 1.2

    private let yield: @Sendable (Transcript) -> Void
    private var assembler: UtteranceAssembler
    private var origin: TimeInterval = 0
    private var volatileText = ""
    private var lastChange: TimeInterval?

    init(language: Language, yield: @escaping @Sendable (Transcript) -> Void) {
        assembler = UtteranceAssembler(language: language)
        self.yield = yield
    }

    /// When the audio's first sample was captured.
    func setOrigin(_ time: TimeInterval) { origin = time }

    /// True once per silence, when text is waiting and nothing new has come.
    var isStalled: Bool {
        guard let last = lastChange, uptime() - last > Self.patience else { return false }
        lastChange = nil
        return true
    }

    func handle(_ text: AttributedString, _ range: CMTimeRange, isFinal: Bool) {
        let plain = String(text.characters)
        guard isFinal else {
            if plain != volatileText { lastChange = uptime() }
            volatileText = plain
            yield(Transcript(text: assembler.pendingText + plain, isFinal: false))
            return
        }
        volatileText = ""
        let runs = text.runs.map { run in
            let time = run.audioTimeRange ?? range
            return UtteranceAssembler.Run(
                text: String(text[run.range].characters), start: time.start.seconds, end: time.end.seconds,
                confidence: run.transcriptionConfidence)
        }
        for utterance in assembler.append(runs) { send(utterance) }
        lastChange = assembler.hasPending ? uptime() : nil
        if assembler.hasPending { yield(Transcript(text: assembler.pendingText, isFinal: false)) }
    }

    func flush(speechEnd: Double?) {
        if let utterance = assembler.flush(speechEnd: speechEnd) { send(utterance) }
    }

    private func send(_ utterance: UtteranceAssembler.Utterance) {
        guard utterance.text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        yield(Transcript(text: utterance.text, isFinal: true, speechStart: origin + utterance.start,
                         speechEnd: origin + utterance.end, confidence: utterance.confidence))
    }
}

/// Converts microphone audio to the recognizer's format. Used from one task only.
private final class AudioConverter {
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    /// Seconds of audio returned so far.
    private(set) var produced = 0.0

    init(to target: AVAudioFormat) { self.target = target }

    func convert(_ chunk: AudioChunk) throws -> AVAudioPCMBuffer? {
        guard !chunk.samples.isEmpty, let source = chunk.buffer() else { return nil }
        // The rate changes when the audio route does.
        if converter?.inputFormat != source.format { converter = AVAudioConverter(from: source.format, to: target) }
        let capacity = Double(source.frameLength) * target.sampleRate / chunk.sampleRate + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity))
        else { return nil }
        nonisolated(unsafe) var remaining: AVAudioPCMBuffer? = source
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            defer { remaining = nil }
            status.pointee = remaining == nil ? .noDataNow : .haveData
            return remaining
        }
        if let failure { throw failure }
        produced += Double(output.frameLength) / target.sampleRate
        return output.frameLength > 0 ? output : nil
    }
}

extension AudioChunk {
    func buffer() -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}
