import AVFAudio
import NaturalLanguage
import Observation

/// Records the same Thai passage through three mic positions and compares what recognition makes
/// of each. Everything stays in the app's Documents folder until the user shares it.
@MainActor
@Observable
final class MicTest {
    enum Position: String, CaseIterable, Codable, Identifiable, Sendable {
        case glasses = "a-glasses-mic"
        case table = "b-iphone-table"
        case pocket = "c-iphone-pocket"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .glasses: "Glasses mic"
            case .table: "iPhone on a table"
            case .pocket: "iPhone in a pocket"
            }
        }

        var instructions: String {
            switch self {
            case .glasses: "Wear the glasses. Your partner stands 1 m in front of you. Stay silent yourself."
            case .table: "Put the iPhone face up on a table, 1 m from your partner."
            case .pocket: "Tap Record, then put the iPhone in your pocket within 3 seconds. Your partner stands 1 m away."
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case recording(secondsLeft: Int)
        case recognizing
    }

    struct Result: Codable, Identifiable, Equatable, Sendable {
        let position: Position
        let input: String
        let sampleRate: Double
        let levelDBFS: Double
        var words = 0
        var confidence: Double?
        var transcript = ""
        var error: String?
        var id: Position { position }

        enum CodingKeys: String, CodingKey {
            case position, input, words, confidence, transcript, error
            case sampleRate = "sample_rate"
            case levelDBFS = "level_dbfs"
        }
    }

    static let passage = "สวัสดีครับ วันนี้อากาศดีมาก ผมอยากไปเดินเล่นที่ตลาดตอนเย็น แล้วซื้อผลไม้กลับบ้าน "
        + "คุณอยากไปด้วยกันไหม ถ้าไปเราเจอกันตอนหกโมงที่หน้าสถานีรถไฟ"
    static let seconds = 10

    private(set) var phase = Phase.idle
    private(set) var active: Position?
    private(set) var results: [Position: Result] = [:]
    private(set) var problem: String?
    private(set) var folder: URL?

    private let route: AudioRoute
    private let microphone = MicCapture()
    private var task: Task<Void, Never>?

    private let recognize: @Sendable (AudioChunk) async throws -> (String, Double?)

    init(route: AudioRoute,
         recognize: @escaping @Sendable (AudioChunk) async throws -> (String, Double?) = MicTest.recognize) {
        self.route = route
        self.recognize = recognize
    }

    /// Recordings plus the comparison, for the Share sheet.
    var files: [URL] {
        guard let folder else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func record(_ position: Position) {
        guard task == nil else { return }
        problem = nil
        active = position
        task = Task {
            do { try await run(position) } catch is CancellationError {} catch {
                problem = error.localizedDescription
            }
            microphone.stop()
            route.deactivate()
            phase = .idle
            active = nil
            task = nil
        }
    }

    func cancel() {
        guard let task else { return }
        task.cancel()
        microphone.stop()
    }

    func startOver() {
        cancel()
        results = [:]
        folder = nil
        problem = nil
    }

    private func run(_ position: Position) async throws {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw AppModel.SetupError("Microphone access is off. Turn it on in Settings > Apps > Live Translator.")
        }
        try route.activate(position == .glasses ? .glassesMic : .phoneMic)
        for left in stride(from: 3, to: 0, by: -1) {
            phase = .countdown(left)
            try await Task.sleep(for: .seconds(1))
        }
        // Bluetooth needs a moment to switch to call mode, so check only now.
        route.refresh()
        if position == .glasses, !route.isUsingGlassesMic { throw AudioRoute.NoGlassesMic() }
        let input = route.input
        let recording = try await capture()
        route.deactivate()
        try await evaluate(recording, position, input: input)
    }

    func evaluate(_ recording: AudioChunk, _ position: Position, input: String) async throws {
        phase = .recognizing
        var result = Result(position: position, input: input, sampleRate: recording.sampleRate,
                            levelDBFS: Double(PauseDetector.decibels(recording.samples)))
        do {
            let (text, confidence) = try await recognize(recording)
            result.transcript = text
            result.confidence = confidence
            result.words = Self.wordCount(text)
        } catch {
            result.error = error.localizedDescription
        }
        // Nothing is saved before this, so a cancelled take cannot replace an earlier one.
        try Task.checkCancellation()
        let file = try folderForRun().appending(path: "\(position.rawValue).wav")
        try Self.save(recording, to: file)
        results[position] = result
        try writeComparison()
    }

    private func capture() async throws -> AudioChunk {
        let audio = try microphone.start()
        var recording = AudioChunk(samples: [], sampleRate: 0, endTime: 0)
        for await chunk in audio {
            if recording.sampleRate == 0 { recording.sampleRate = chunk.sampleRate }
            guard chunk.sampleRate == recording.sampleRate else {
                throw AppModel.SetupError("The microphone changed during the recording. Try again.")
            }
            recording.samples += chunk.samples
            recording.endTime = chunk.endTime
            let elapsed = Double(recording.samples.count) / recording.sampleRate
            phase = .recording(secondsLeft: max(0, Int((Double(Self.seconds) - elapsed).rounded(.up))))
            if elapsed >= Double(Self.seconds) { break }
        }
        microphone.stop()
        try Task.checkCancellation()
        guard Double(recording.samples.count) >= Double(Self.seconds) * recording.sampleRate, recording.sampleRate > 0
        else { throw MicCapture.NoInput() }
        return recording
    }

    private func folderForRun() throws -> URL {
        if let folder { return folder }
        let name = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
            .time(includingFractionalSeconds: false).timeSeparator(.omitted))
        var root = URL.documentsDirectory.appending(path: "MicTest")
        let new = root.appending(path: name)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        // Other people's voices should not end up in an iCloud or computer backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        folder = new
        return new
    }

    private func writeComparison() throws {
        guard let folder else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let ordered = Position.allCases.compactMap { results[$0] }
        try encoder.encode(ordered).write(to: folder.appending(path: "comparison.json"), options: .atomic)
        let text = ordered.map(\.summary).joined(separator: "\n\n")
        try Data("Passage: \(Self.passage)\n\n\(text)\n".utf8)
            .write(to: folder.appending(path: "comparison.txt"), options: .atomic)
    }

    nonisolated static func save(_ recording: AudioChunk, to file: URL) throws {
        guard let buffer = recording.buffer() else { throw MicCapture.NoInput() }
        let output = try AVAudioFile(forWriting: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: recording.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        try output.write(from: buffer)
    }

    nonisolated static func recognize(_ recording: AudioChunk) async throws -> (String, Double?) {
        let size = Int(recording.sampleRate / 10)
        let began = uptime()
        let audio = AsyncStream<AudioChunk> { stream in
            for start in stride(from: 0, to: recording.samples.count, by: size) {
                let end = min(start + size, recording.samples.count)
                stream.yield(AudioChunk(samples: Array(recording.samples[start..<end]), sampleRate: recording.sampleRate,
                                        endTime: began + Double(end) / recording.sampleRate))
            }
            stream.finish()
        }
        var finals: [Transcript] = []
        for try await transcript in AppleSpeechToText().transcripts(from: audio, language: .thai) where transcript.isFinal {
            finals.append(transcript)
        }
        let confidences = finals.compactMap(\.confidence)
        return (finals.map(\.text).joined(separator: " "),
                confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count))
    }

    /// Thai has no spaces between words, so this uses Apple's word splitter.
    nonisolated static func wordCount(_ text: String, language: NLLanguage = .thai) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(language)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }
}

extension MicTest.Result {
    var confidenceText: String {
        confidence.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "not available"
    }

    var summary: String {
        """
        \(position.title) (\(input), \(Int(sampleRate)) Hz)
        Level: \(Int(levelDBFS.rounded())) dBFS
        Words: \(words)
        Confidence: \(confidenceText)
        Transcript: \(error ?? transcript)
        """
    }
}
