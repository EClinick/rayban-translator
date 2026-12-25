import AVFAudio
import Foundation

/// One spoken sentence per language with its exact text, for checking recognition without a speaker.
struct LanguageClip: Sendable {
    enum Source: String, Codable, Sendable {
        case bundled
        /// The app was built without the clips, which are not in the repository.
        case madeHere = "made on this iPhone"
    }

    let text: String
    let audio: AudioChunk
    let source: Source

    private struct Entry: Decodable { let text: String }

    static let folder = Bundle.main.url(forResource: "Clips", withExtension: nil)

    struct NoSentence: Error, LocalizedError {
        let language: Language
        var errorDescription: String? { "The app has no test sentence for \(language.name)." }
    }

    static func text(_ language: Language, in file: URL? = folder?.appending(path: "clips.json")) throws -> String {
        guard let file else { throw NoSentence(language: language) }
        let entries = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))
        guard let entry = entries[language.rawValue] else { throw NoSentence(language: language) }
        return entry.text
    }

    static func load(_ language: Language) async throws -> LanguageClip {
        let text = try text(language)
        let file = folder?.appending(path: "\(language.rawValue).m4a")
        let isBundled = file.map { FileManager.default.fileExists(atPath: $0.path()) } ?? false
        var audio = if isBundled, let file { try read(file) } else { try await SystemVoice.synthesize(text, language: language) }
        // Recognition loses the last syllable when the audio ends together with the speech.
        audio.samples += [Float](repeating: 0, count: Int(audio.sampleRate))
        return LanguageClip(text: text, audio: audio, source: isBundled ? .bundled : .madeHere)
    }

    static func read(_ file: URL) throws -> AudioChunk {
        let file = try AVAudioFile(forReading: file)
        let resampler = AudioResampler()
        var samples: [Float] = []
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { break }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            if let part = try resampler.convert(buffer) { samples += part.mono }
        }
        return AudioChunk(samples: samples, sampleRate: AudioResampler.rate, endTime: 0)
    }

    /// How alike two texts are, from 0 to 1, ignoring case, accents, spaces and punctuation.
    static func similarity(_ first: String, _ second: String) -> Double {
        let (a, b) = (normalized(first), normalized(second))
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let change = diagonal + (a[i] == b[j] ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(change, row[j] + 1, row[j + 1] + 1)
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }

    private static func normalized(_ text: String) -> [Character] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
    }
}

extension AVAudioPCMBuffer {
    /// The first channel.
    var mono: [Float] {
        floatChannelData.map { Array(UnsafeBufferPointer(start: $0[0], count: Int(frameLength))) } ?? []
    }
}
