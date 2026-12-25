import Foundation

/// Loudness in dBFS, where 0 is the loudest possible.
struct SoundLevel: Equatable, Sendable {
    /// Speech from 1 m peaks well above this, even on a weak mic. A dead route stays far below it.
    static let silence: Float = -50

    let rms: Float
    let peak: Float

    init(_ samples: [Float]) {
        rms = PauseDetector.decibels(samples)
        peak = 20 * log10(max(samples.reduce(0) { max($0, abs($1)) }, 1e-6))
    }

    /// Pure digital silence, which no room produces.
    var isMuted: Bool { peak <= -120 }
    var isNearSilence: Bool { peak < Self.silence }
}
