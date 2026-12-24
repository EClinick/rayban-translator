import Foundation

/// Seconds since boot, the clock that audio host times also use.
func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// Tokens for one request. On a ChatGPT plan these count against limits shared with Codex.
struct TokenUsage: Codable, Equatable, Sendable {
    var model = ""
    var inputTokens = 0
    var cachedTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0

    enum CodingKeys: String, CodingKey {
        case model
        case inputTokens = "input_tokens"
        case cachedTokens = "cached_tokens"
        case outputTokens = "output_tokens"
        case reasoningTokens = "reasoning_tokens"
    }
}

enum LatencyStage: String, CaseIterable, Codable, Sendable, Identifiable {
    case sttFinal = "stt_final"
    case firstToken = "first_token"
    case fullTranslation = "full_translation"
    case ttsFirstAudio = "tts_first_audio"
    case playout
    case endToEnd = "end_to_end"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sttFinal: "Speech end to final text"
        case .firstToken: "Final text to first translated token"
        case .fullTranslation: "Final text to full translation"
        case .ttsFirstAudio: "Clause sent to voice to first audio"
        case .playout: "Output delay reported by iOS"
        case .endToEnd: "End to end"
        }
    }
}

/// When each thing happened to one utterance, in `uptime()` seconds. Nil means it did not happen.
struct UtteranceTiming: Sendable, Equatable {
    var source: Language
    var target: Language
    var speechStart: TimeInterval?
    var speechEnd: TimeInterval?
    var sttFinal: TimeInterval?
    var firstToken: TimeInterval?
    var translationDone: TimeInterval?
    var ttsStart: TimeInterval?
    var ttsFirstAudio: TimeInterval?
    /// First audio plus the output delay iOS reports, which for Bluetooth is an estimate.
    var audioOut: TimeInterval?
    /// The glasses had accepted the first caption with this translation. Nil without captions.
    var captionShown: TimeInterval?
    /// Requests that server recognition had finished since the start. Nil on device.
    var sttRolls: Int?
    var usage: TokenUsage?
    var translator: String?
    var error: String?

    func milliseconds(_ stage: LatencyStage) -> Double? {
        let (from, to): (TimeInterval?, TimeInterval?) = switch stage {
        case .sttFinal: (speechEnd, sttFinal)
        case .firstToken: (sttFinal, firstToken)
        case .fullTranslation: (sttFinal, translationDone)
        case .ttsFirstAudio: (ttsStart, ttsFirstAudio)
        case .playout: (ttsFirstAudio, audioOut)
        case .endToEnd: (speechEnd, audioOut)
        }
        guard let from, let to else { return nil }
        return Self.rounded(to - from)
    }

    fileprivate static func rounded(_ seconds: TimeInterval) -> Double { (seconds * 10_000).rounded() / 10 }
}

/// One line of the log. The layout matches Phase 0, so scripts/latency_report.py reads both.
struct LatencyRecord: Codable, Sendable {
    var loggedAt: Date
    var source: Language
    var target: Language
    var run: [String: String]
    var translationSkipped = false
    var events: [String: Double]
    var stages: [String: Double]
    var sttRolls: Int?
    var usage: TokenUsage?
    var error: String?
    /// Only present when the user turned transcript logging on.
    var text: [String: String]?

    enum CodingKeys: String, CodingKey {
        case loggedAt = "logged_at"
        case source, target, run, usage, error, text
        case translationSkipped = "translation_skipped"
        case events = "events_ms"
        case stages = "stages_ms"
        case sttRolls = "stt_rolls"
    }

    init(_ timing: UtteranceTiming, run: [String: String], text: [String: String]? = nil, at date: Date = .now) {
        loggedAt = date
        source = timing.source
        target = timing.target
        self.run = run
        self.run["translator"] = timing.translator ?? run["translator"]
        let origin = timing.speechStart ?? timing.speechEnd ?? timing.sttFinal ?? 0
        events = [
            "speech_start": timing.speechStart, "speech_end": timing.speechEnd,
            "stt_final": timing.sttFinal, "first_token": timing.firstToken,
            "translation_done": timing.translationDone, "tts_start": timing.ttsStart,
            "tts_first_audio": timing.ttsFirstAudio, "audio_out": timing.audioOut,
            "caption_shown": timing.captionShown,
        ].compactMapValues { $0.map { UtteranceTiming.rounded($0 - origin) } }
        stages = Dictionary(uniqueKeysWithValues: LatencyStage.allCases.compactMap { stage in
            timing.milliseconds(stage).map { (stage.rawValue, $0) }
        })
        sttRolls = timing.sttRolls
        usage = timing.usage
        error = timing.error
        self.text = text
    }
}
