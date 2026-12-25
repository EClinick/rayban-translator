import AVFAudio
import NaturalLanguage
import Observation

/// Records the same passage through three mic positions. Each take reports what the mic delivered
/// and, separately, what recognition made of it. Recordings stay in the app's
/// Documents folder until the user shares them; a language recognized online also goes to Apple.
@MainActor
@Observable
final class MicTest {
    enum Position: String, CaseIterable, Codable, Identifiable, Sendable {
        case glasses = "a-glasses-mic"
        case table = "b-iphone-table"
        case pocket = "c-iphone-pocket"

        var id: String { rawValue }
        var port: AVAudioSession.Port { self == .glasses ? .bluetoothHFP : .builtInMic }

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
            case .pocket: "Tap Record, and pocket the iPhone when the countdown starts. Your partner stands 1 m away."
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case connecting
        case countdown(Int)
        case recording(secondsLeft: Int)
        case recognizing
    }

    /// What the microphone in use is delivering right now.
    struct Live: Equatable, Sendable {
        let input: String
        let type: String
        let sampleRate: Double
        let channels: Int
        let level: SoundLevel
    }

    enum Recognizer: String, Codable, Sendable {
        case ready
        case notInstalled = "not installed"
        case unsupported = "not available on this iPhone"
        case failed
    }

    struct Heard: Sendable {
        var text: String
        var confidence: Double?
        var mode = RecognitionMode.onDevice
    }

    struct Result: Codable, Identifiable, Equatable, Sendable {
        let position: Position
        let input: String
        let inputType: String
        let language: Language
        let seconds: Double
        /// The hardware's own rate. The recording is always saved at 16 kHz.
        let sampleRate: Double
        let channels: Int
        let levelDBFS: Double
        let peakDBFS: Double
        /// The whole take stayed near silence, so its transcript says nothing about the mic.
        let isSilent: Bool
        var recognizer = Recognizer.ready
        var mode: RecognitionMode?
        var words = 0
        var confidence: Double?
        var transcript = ""
        var error: String?
        var id: Position { position }

        enum CodingKeys: String, CodingKey {
            case position, input, language, seconds, channels, recognizer, mode, words, confidence, transcript, error
            case inputType = "input_type"
            case peakDBFS = "peak_dbfs"
            case isSilent = "silent"
            case sampleRate = "sample_rate"
            case levelDBFS = "level_dbfs"
        }
    }

    /// The same text in every language, about 10 seconds long.
    nonisolated static func passage(_ language: Language) -> String {
        switch language {
        case .english:
            "Hello. The weather is lovely today. I would like to walk to the market this evening and buy some fruit. "
                + "Would you like to come along? If so, let's meet at six in front of the train station."
        case .french:
            "Bonjour. Il fait très beau aujourd'hui. Ce soir, j'aimerais aller au marché à pied et acheter des fruits. "
                + "Voulez-vous venir avec moi ? Si oui, retrouvons-nous à six heures devant la gare."
        case .german:
            "Guten Tag. Das Wetter ist heute sehr schön. Ich möchte heute Abend zum Markt gehen und Obst kaufen. "
                + "Möchten Sie mitkommen? Dann treffen wir uns um sechs Uhr vor dem Bahnhof."
        case .indonesian:
            "Halo. Cuaca hari ini bagus sekali. Nanti sore saya ingin berjalan ke pasar dan membeli buah. "
                + "Apakah Anda mau ikut? Kalau mau, kita bertemu jam enam di depan stasiun kereta."
        case .italian:
            "Buongiorno. Oggi il tempo è bellissimo. Stasera vorrei andare a piedi al mercato e comprare della frutta. "
                + "Vuole venire con me? Se sì, incontriamoci alle sei davanti alla stazione."
        case .japanese:
            "こんにちは。今日はとてもいい天気ですね。夕方、市場まで歩いて行って、果物を買いたいです。"
                + "一緒に行きませんか？行くなら、六時に駅の前で会いましょう。"
        case .korean:
            "안녕하세요. 오늘 날씨가 정말 좋네요. 저녁에 시장까지 걸어가서 과일을 사고 싶어요. "
                + "같이 가실래요? 가신다면 여섯 시에 기차역 앞에서 만나요."
        case .chinese:
            "你好。今天天气很好。傍晚我想走路去市场，买一些水果。你想一起去吗？如果去的话，我们六点在火车站前面见面。"
        case .portuguese:
            "Olá. O tempo está ótimo hoje. No fim da tarde, quero ir a pé até o mercado e comprar frutas. "
                + "Você quer ir comigo? Se quiser, a gente se encontra às seis em frente à estação de trem."
        case .spanish:
            "Hola. Hoy hace muy buen tiempo. Esta tarde quiero caminar al mercado y comprar fruta. "
                + "¿Quiere venir conmigo? Si es así, nos vemos a las seis frente a la estación de tren."
        case .thai:
            "สวัสดีครับ วันนี้อากาศดีมาก ผมอยากไปเดินเล่นที่ตลาดตอนเย็น แล้วซื้อผลไม้กลับบ้าน "
                + "คุณอยากไปด้วยกันไหม ถ้าไปเราเจอกันตอนหกโมงที่หน้าสถานีรถไฟ"
        case .vietnamese:
            "Xin chào. Hôm nay thời tiết rất đẹp. Chiều nay tôi muốn đi bộ ra chợ và mua ít trái cây. "
                + "Bạn có muốn đi cùng không? Nếu có, chúng ta gặp nhau lúc sáu giờ trước ga tàu."
        }
    }

    static let seconds = 10

    /// What will be read aloud, and so which recognizer runs.
    var language = Language.thai
    private(set) var phase = Phase.idle
    private(set) var active: Position?
    private(set) var live: Live?
    private(set) var results: [Position: Result] = [:]
    private(set) var problem: String?
    /// The position `problem` is about.
    private(set) var failed: Position?
    private(set) var folder: URL?

    private let route: AudioRoute
    private let microphone: MicCapture
    private let countdown: Double
    private var task: Task<Void, Never>?

    private let hasPermission: @Sendable () async -> Bool
    private let requestSpeech: @Sendable () async -> Bool
    private let recognize: @Sendable (AudioChunk, Language) async throws -> Heard

    init(route: AudioRoute, microphone: MicCapture = MicCapture(), countdown: Double = 3,
         hasPermission: @escaping @Sendable () async -> Bool = { await AVAudioApplication.requestRecordPermission() },
         requestSpeech: @escaping @Sendable () async -> Bool = AppModel.requestSpeechPermission,
         recognize: @escaping @Sendable (AudioChunk, Language) async throws -> Heard = MicTest.recognize) {
        self.route = route
        self.microphone = microphone
        self.countdown = countdown
        self.hasPermission = hasPermission
        self.requestSpeech = requestSpeech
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
                failed = position
            }
            microphone.stop()
            route.deactivate()
            phase = .idle
            live = nil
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
        let language = language
        guard await hasPermission() else { throw MicUnavailable(.denied) }
        // Asked before recording, while the iPhone is still in hand. A refusal does not stop the take,
        // which still checks the mic; recognition then reports it.
        _ = await requestSpeech()
        try Task.checkCancellation()
        phase = .connecting
        try route.activate(position == .glasses ? .glassesMic : .phoneMic)
        try await route.useInput(position.port)
        let (recording, live) = try await capture(position)
        self.live = nil
        route.deactivate()
        try await evaluate(recording, position, live, language)
    }

    func evaluate(_ recording: AudioChunk, _ position: Position, _ live: Live, _ language: Language) async throws {
        phase = .recognizing
        let level = SoundLevel(recording.samples)
        var result = Result(position: position, input: live.input, inputType: live.type, language: language,
                            seconds: Double(recording.samples.count) / recording.sampleRate,
                            sampleRate: live.sampleRate, channels: live.channels, levelDBFS: Double(level.rms), peakDBFS: Double(level.peak),
                            isSilent: level.isNearSilence)
        do {
            let heard = try await recognize(recording, language)
            result.transcript = heard.text
            result.confidence = heard.confidence
            result.mode = heard.mode
            result.words = Self.wordCount(heard.text, language: language)
        } catch {
            let problem = SpeechModelProblem(error, language)
            result.recognizer = switch problem?.kind {
            case .notInstalled: .notInstalled
            case .unsupported: .unsupported
            case nil: .failed
            }
            result.error = (problem ?? error).localizedDescription
        }
        // Nothing is saved before this, so a cancelled take cannot replace an earlier one.
        try Task.checkCancellation()
        let file = try folderForRun().appending(path: "\(position.rawValue).wav")
        try Self.save(recording, to: file)
        results[position] = result
        try writeComparison()
    }

    /// Runs the mic through the countdown too. That opens the Bluetooth link, lets its format settle
    /// and shows a dead mic before anyone starts reading.
    private func capture(_ position: Position) async throws -> (AudioChunk, Live) {
        let isHeadset = position == .glasses
        let audio = try microphone.start(allowsMute: isHeadset)
        var began: Double?
        var recording = AudioChunk(samples: [], sampleRate: AudioResampler.rate, endTime: 0)
        for await chunk in audio {
            route.refresh()
            guard route.isUsing(position.port) else {
                throw AudioRoute.WrongInput(wanted: position.title, actual: route.input)
            }
            let level = SoundLevel(chunk.samples)
            live = Live(input: route.input, type: route.inputType, sampleRate: microphone.hardwareRate,
                        channels: microphone.hardwareChannels, level: level)
            // Nobody should count down to a mic that is not delivering.
            if began == nil, isHeadset || !level.isMuted { began = uptime() }
            guard let began else { continue }
            let left = countdown - (uptime() - began)
            if recording.samples.isEmpty, left > 0 {
                phase = .countdown(Int(left.rounded(.up)))
                continue
            }
            recording.samples += chunk.samples
            recording.endTime = chunk.endTime
            let elapsed = Double(recording.samples.count) / recording.sampleRate
            phase = .recording(secondsLeft: max(0, Int((Double(Self.seconds) - elapsed).rounded(.up))))
            if elapsed >= Double(Self.seconds) { break }
        }
        let failure = microphone.failure
        microphone.stop()
        try Task.checkCancellation()
        if route.isInterrupted { throw MicUnavailable(.interrupted) }
        guard let live, Double(recording.samples.count) >= Double(Self.seconds) * recording.sampleRate
        else { throw failure ?? MicUnavailable(.stalled) }
        if SoundLevel(recording.samples).isMuted { throw MicUnavailable(.muted) }
        return (recording, live)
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
        let passages = Language.allCases.filter { language in ordered.contains { $0.language == language } }
            .map { "Passage, \($0.name): \(Self.passage($0))\n\n" }.joined()
        try Data("\(passages)\(text)\n".utf8)
            .write(to: folder.appending(path: "comparison.txt"), options: .atomic)
    }

    nonisolated static func save(_ recording: AudioChunk, to file: URL) throws {
        guard let buffer = recording.buffer() else { throw MicUnavailable(.noInput) }
        let output = try AVAudioFile(forWriting: file, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: recording.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ])
        try output.write(from: buffer)
    }

    nonisolated static func recognize(_ recording: AudioChunk, _ language: Language) async throws -> Heard {
        let mode = try await RecognitionSupport.apple.mode(for: language)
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
        for try await event in mode.appleRecognizer(retries: false).events(from: audio, language: language) {
            if case .transcript(let transcript) = event, transcript.isFinal { finals.append(transcript) }
        }
        try Task.checkCancellation()
        let confidences = finals.compactMap(\.confidence)
        return Heard(text: finals.map(\.text).joined(separator: language.spacing == .none ? "" : " "),
                     confidence: confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count),
                     mode: mode)
    }

    /// Not every language has spaces between words, so this uses Apple's word splitter.
    nonisolated static func wordCount(_ text: String, language: Language = .thai) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(language == .chinese ? .simplifiedChinese : NLLanguage(language.rawValue))
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }
}

extension MicTest.Result {
    var confidenceText: String {
        confidence.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "not available"
    }

    /// Whether the mic worked, then what the recognizer did, because either can fail alone.
    var headline: String {
        let level = "\(Int(levelDBFS.rounded())) dBFS"
        let mic = isSilent ? "Mic nearly silent (\(level))" : "Mic OK (\(level))"
        let recognition = switch recognizer {
        case .ready: "recognizer \(language.name)\(mode == .server ? ", online (Apple)" : "")"
        case .notInstalled, .unsupported, .failed: "recognizer \(language.name) \(recognizer.rawValue)"
        }
        return "\(mic), \(words) word\(words == 1 ? "" : "s") \u{2014} \(recognition)"
    }

    var summary: String {
        """
        \(position.title): \(headline)
        Input: \(input) (\(input), \(inputType), \(Int(sampleRate)) Hz, \(channels) ch), \(seconds.formatted(.number.precision(.fractionLength(1)))) s
        Level: \(Int(levelDBFS.rounded())) dBFS, peak \(Int(peakDBFS.rounded())) dBFS\(isSilent ? ", NEARLY SILENT" : "")
        Words: \(words)
        Confidence: \(confidenceText)
        Transcript: \(error ?? transcript)
        """
    }
}
