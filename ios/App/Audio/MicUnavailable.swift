import Foundation

/// Why there is nothing to hear, with what to do about it.
struct MicUnavailable: Error, LocalizedError, Equatable {
    enum Cause: Equatable {
        case denied
        case noInput
        case interrupted
        /// The audio system refused to start.
        case system(String)
        /// Connected, but no audio arrives.
        case stalled
        /// Nothing but digital silence arrives. A working iPhone mic always has some noise. iOS
        /// gives apps no way to see iPhone Mirroring, which looks like this.
        case muted
    }

    private static let mirroring =
        "iPhone Mirroring may be using the mic: close it and run the app on the phone itself."

    let cause: Cause
    init(_ cause: Cause) { self.cause = cause }

    var errorDescription: String? {
        let advice = switch cause {
        case .denied: "Access is off. Turn it on in Settings > Apps > Live Translator."
        case .noInput: "iOS offers no microphone. \(Self.mirroring) Otherwise end any call and close other apps that record."
        case .interrupted: "A call, Siri or another app took it. End that and try again."
        case .system(let reason): "iOS could not start it (\(reason)). \(Self.mirroring) Otherwise end any call and try again."
        case .stalled: "It is connected but sends no audio. \(Self.mirroring) With the glasses, take them off and put them on again."
        case .muted: "It sends only silence. \(Self.mirroring)"
        }
        return "Microphone unavailable. " + advice
    }
}
