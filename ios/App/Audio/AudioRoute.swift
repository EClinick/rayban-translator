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

    struct WrongInput: Error, LocalizedError, Equatable {
        let wanted: String
        let actual: String
        var errorDescription: String? {
            "iOS did not switch to \(wanted). It is using \(actual), so nothing was saved. "
                + "Close other apps that use audio, check the audio output in Control Center, and try again."
        }
    }

    private(set) var input = "Not in use"
    private(set) var inputType = ""
    private(set) var output = "Not in use"
    private(set) var outputIsBluetooth = false
    private(set) var outputIsPhoneSpeaker = true
    /// A call, Siri or another app has the audio.
    private(set) var isInterrupted = false
    /// The delay iOS reports between playing audio and hearing it.
    var outputLatency: TimeInterval { session.outputLatency }

    let interruptions: AsyncStream<Interruption>
    private let interrupted: AsyncStream<Interruption>.Continuation
    private let session: any AudioSessionControl

    init(session: any AudioSessionControl = SystemAudioSession()) {
        self.session = session
        (interruptions, interrupted) = AsyncStream.makeStream()
        refresh()
        observe()
    }

    /// Sets the category before activating, because that decides which inputs exist at all.
    func activate(_ mode: Mode, preferPhoneSpeaker: Bool = false) throws {
        isInterrupted = false
        do { try configure(mode, preferPhoneSpeaker) } catch {
            throw MicUnavailable(.system(error.localizedDescription))
        }
        refresh()
    }

    private func configure(_ mode: Mode, _ preferPhoneSpeaker: Bool) throws {
        switch mode {
        case .phoneMic:
            try session.setCategory([.allowBluetoothA2DP, .defaultToSpeaker])
            try session.setActive(true)
            if let phone = port(.builtInMic) { try session.prefer(phone) }
            try session.overrideOutput(preferPhoneSpeaker ? .speaker : .none)
        case .glassesMic:
            try session.setCategory([.allowBluetoothHFP])
            try session.setActive(true)
        }
    }

    var hasInput: Bool { session.isInputAvailable }

    /// Selects an input and waits until iOS really uses it. Bluetooth takes a moment both to offer
    /// its mic and to switch to it.
    func useInput(_ type: AVAudioSession.Port, timeout: TimeInterval = 4) async throws {
        let deadline = uptime() + timeout
        var asked: AudioPort?
        var steady = 0
        while true {
            let wanted = port(type)
            if let wanted, wanted != asked {
                try session.prefer(wanted)
                asked = wanted
            }
            refresh()
            steady = isUsing(type) ? steady + 1 : 0
            if steady == 3 { return }
            if isInterrupted { throw MicUnavailable(.interrupted) }
            if uptime() >= deadline {
                if !hasInput || (type == .builtInMic && wanted == nil) { throw MicUnavailable(.noInput) }
                if type == .bluetoothHFP, wanted == nil { throw NoGlassesMic() }
                throw WrongInput(wanted: wanted?.name ?? "the \(type.rawValue) input", actual: input)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func isUsing(_ type: AVAudioSession.Port) -> Bool { session.currentInputs.first?.type == type }

    func deactivate() {
        try? session.setActive(false)
        refresh()
    }

    private func port(_ type: AVAudioSession.Port) -> AudioPort? { session.availableInputs.first { $0.type == type } }

    func refresh() {
        let outputs = session.currentOutputs
        input = session.currentInputs.first?.name ?? "Not in use"
        inputType = session.currentInputs.first?.type.rawValue ?? ""
        output = outputs.first?.name ?? "Not in use"
        outputIsBluetooth = outputs.contains { [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.type) }
        outputIsPhoneSpeaker = outputs.isEmpty || outputs.contains { [.builtInSpeaker, .builtInReceiver].contains($0.type) }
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
            for await event in events {
                self?.isInterrupted = event == .began
                self?.interrupted.yield(event)
            }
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
