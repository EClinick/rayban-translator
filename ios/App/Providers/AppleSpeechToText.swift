@preconcurrency import AVFoundation
import Speech

/// Apple's on-device recognition: `SpeechTranscriber` where the iPhone has it for the language, or
/// else `DictationTranscriber`. The languages differ between iPhones and the simulator.
struct AppleSpeechToText: SpeechToText {
    let name = "apple-speech"
    let mode = RecognitionMode.onDevice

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

    /// The locale lists are not enough: iOS can list a language as installed while this app's
    /// configuration of it still needs a download.
    static func support(_ language: Language) async -> RecognitionSupport.OnDevice {
        #if DEBUG
        // The simulator lists languages that iPhones lack. `-noOnDeviceSpeech th` makes it act like one.
        if UserDefaults.standard.string(forKey: "noOnDeviceSpeech") == language.rawValue { return .unsupported }
        #endif
        guard let engine = await engine(for: language) else {
            let speech = await SpeechTranscriber.supportedLocales, dictation = await DictationTranscriber.supportedLocales
            return speech.isEmpty && dictation.isEmpty ? .unknown : .unsupported
        }
        return switch await AssetInventory.status(forModules: [engine.module]) {
        case .installed: .installed
        case .unsupported: .unsupported
        default: .needsDownload
        }
    }

    func events(from audio: AsyncStream<AudioChunk>, language: Language) -> AsyncThrowingStream<RecognitionEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Self.recognize(audio, language) { continuation.yield(.transcript($0)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: SpeechModelProblem(error, language) ?? error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func recognize(_ audio: AsyncStream<AudioChunk>, _ language: Language,
                                  yield: @escaping @Sendable (Transcript) -> Void) async throws {
        guard let engine = await engine(for: language) else { throw SpeechModelProblem(language, .unsupported) }
        guard await support(language) == .installed else { throw SpeechModelProblem(language, .notInstalled) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [engine.module]) else {
            throw SpeechModelProblem(language, .notInstalled)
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
        let converter = AudioResampler(to: format)
        var pauses = PauseDetector()
        var heard = 0.0
        for await chunk in audio {
            guard let source = chunk.buffer(), let buffer = try converter.convert(source) else { continue }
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
