@preconcurrency import AVFoundation

/// Converts audio of any rate and channel count to one format, as it streams in. The only place
/// the app resamples. Used from one thread at a time.
final class AudioResampler {
    struct Unsupported: Error, LocalizedError {
        var errorDescription: String? { "The microphone's audio format is not supported." }
    }

    /// What everything after the microphone works with, whatever the route delivers.
    static let rate = 16_000.0
    static var mono: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)! }

    private let target: AVAudioFormat
    private var converter: AVAudioConverter?
    /// Seconds of audio returned so far.
    private(set) var produced = 0.0

    init(to target: AVAudioFormat = AudioResampler.mono) { self.target = target }

    /// Nil while there is too little audio for any output.
    func convert(_ source: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        guard source.frameLength > 0 else { return nil }
        if converter?.inputFormat != source.format {
            converter = AVAudioConverter(from: source.format, to: target)
            converter?.downmix = source.format.channelCount > target.channelCount
        }
        let capacity = Double(source.frameLength) * target.sampleRate / source.format.sampleRate + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity))
        else { throw Unsupported() }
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
