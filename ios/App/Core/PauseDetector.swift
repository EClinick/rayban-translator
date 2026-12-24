import Foundation

/// Finds pauses in speech from loudness alone, relative to the background noise.
///
/// The recognizer can take seconds to finalize text by itself. Telling it where speech paused is
/// what makes short turns fast.
struct PauseDetector: Sendable {
    struct Pause: Equatable, Sendable {
        /// Seconds from the start of the audio.
        let speechEnd: Double
        let detectedAt: Double
    }

    static let frame = 0.02
    private static let quietest: Float = -65

    let silence: Double
    private var noise: Float = -50
    private var loudFrames = 0
    private var speaking = false
    private var speechEnd = 0.0
    private var position = 0.0
    private var leftover: [Float] = []

    init(silence: Double = 0.4) { self.silence = silence }

    mutating func add(_ samples: [Float], sampleRate: Double) -> Pause? {
        leftover += samples
        let size = Int(sampleRate * Self.frame)
        guard size > 0 else { return nil }
        var pause: Pause?
        var start = 0
        while start + size <= leftover.count {
            pause = step(Self.decibels(leftover[start..<start + size])) ?? pause
            start += size
        }
        leftover.removeFirst(start)
        return pause
    }

    private mutating func step(_ level: Float) -> Pause? {
        position += Self.frame
        let loud = level > max(noise + 10, -55)
        // Follows drops in noise quickly and rises slowly, so speech is not mistaken for noise.
        noise = max(Self.quietest, level < noise ? noise + (level - noise) * 0.3 : noise + 0.04)
        loudFrames = loud ? loudFrames + 1 : 0
        if loudFrames >= 3 {
            speaking = true
            speechEnd = position
        }
        guard speaking, position - speechEnd >= silence else { return nil }
        speaking = false
        return Pause(speechEnd: speechEnd, detectedAt: position)
    }

    static func decibels(_ samples: some Collection<Float>) -> Float {
        guard !samples.isEmpty else { return -120 }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return 10 * log10(max(power, 1e-12))
    }
}
