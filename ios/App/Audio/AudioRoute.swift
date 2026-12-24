import AVFAudio
import Observation

/// Owns the shared audio session: which mic and speaker are in use, and interruptions.
@MainActor
@Observable
final class AudioRoute {
    enum Mode {
        /// The iPhone's mic hears the partner. The glasses stay in high-quality playback (A2DP),
        /// or the iPhone's speaker is used if no Bluetooth device is connected.
        case phoneMic
        /// The glasses' own mic. Bluetooth allows this only in low-quality call mode (HFP). Used
        /// by the mic test.
        case glassesMic

        // PHASE 2 HOOK: dualRoute (iOS 26.2)
        // Glasses mic for the wearer plus iPhone mic for the partner, at the same time. Add a
        // `case dualRoute` here and in `activate`:
        //     session.setCategory(.multiRoute, mode: .dualRoute, options: [.allowBluetoothHFP])
        // The iPhone's mic and speaker are then the primary route and the glasses the secondary.
        // `MicCapture` must split the input channels by port into two streams, each with its own
        // recognizer. Apple's header says dualRoute only accepts secondary routes with both input
        // and output, so the glasses would play in HFP quality instead of A2DP.
    }

    enum Interruption: Equatable {
        case began
        case ended(shouldResume: Bool)
        case servicesReset
    }

    struct NoGlassesMic: Error, LocalizedError {
        var errorDescription: String? {
            "No Bluetooth mic is available. Connect the glasses in Settings > Bluetooth, put them on, and try again."
        }
    }

    private(set) var input = "Not in use"
    private(set) var output = "Not in use"
    private(set) var outputIsBluetooth = false
    private(set) var outputIsPhoneSpeaker = true
    /// The delay iOS reports between playing audio and hearing it.
    var outputLatency: TimeInterval { session.outputLatency }

    let interruptions: AsyncStream<Interruption>
    private let interrupted: AsyncStream<Interruption>.Continuation
    private let session = AVAudioSession.sharedInstance()

    init() {
        (interruptions, interrupted) = AsyncStream.makeStream()
        refresh()
        observe()
    }

    func activate(_ mode: Mode, preferPhoneSpeaker: Bool = false) throws {
        switch mode {
        case .phoneMic:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .defaultToSpeaker])
            try session.setActive(true)
            try session.setPreferredInput(port(.builtInMic))
            try session.overrideOutputAudioPort(preferPhoneSpeaker ? .speaker : .none)
        case .glassesMic:
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
            try session.setActive(true)
            guard let glasses = port(.bluetoothHFP) else { throw NoGlassesMic() }
            try session.setPreferredInput(glasses)
        }
        refresh()
    }

    func deactivate() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        refresh()
    }

    var isUsingGlassesMic: Bool { session.currentRoute.inputs.contains { $0.portType == .bluetoothHFP } }

    private func port(_ type: AVAudioSession.Port) -> AVAudioSessionPortDescription? {
        session.availableInputs?.first { $0.portType == type }
    }

    func refresh() {
        let route = session.currentRoute
        input = route.inputs.first?.portName ?? "Not in use"
        output = route.outputs.first?.portName ?? "Not in use"
        outputIsBluetooth = route.outputs.contains {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
        outputIsPhoneSpeaker = route.outputs.isEmpty || route.outputs.contains {
            [.builtInSpeaker, .builtInReceiver].contains($0.portType)
        }
    }

    private func observe() {
        let center = NotificationCenter.default
        Task { [weak self] in
            for await _ in center.notifications(named: AVAudioSession.routeChangeNotification).map({ _ in () }) {
                self?.refresh()
            }
        }
        Task { [weak self] in
            let events = center.notifications(named: AVAudioSession.interruptionNotification).compactMap(Self.interruption)
            for await event in events { self?.interrupted.yield(event) }
        }
        Task { [weak self] in
            for await _ in center.notifications(named: AVAudioSession.mediaServicesWereResetNotification).map({ _ in () }) {
                self?.interrupted.yield(.servicesReset)
            }
        }
    }

    private nonisolated static func interruption(_ notification: Notification) -> Interruption? {
        let info = notification.userInfo
        guard let raw = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        if type == .began { return .began }
        let options = AVAudioSession.InterruptionOptions(
            rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        return .ended(shouldResume: options.contains(.shouldResume))
    }
}
