import AVFAudio

struct AudioPort: Equatable, Sendable {
    let id: String
    let name: String
    let type: AVAudioSession.Port
}

/// The parts of `AVAudioSession` the app uses, so that tests can supply their own routes.
@MainActor
protocol AudioSessionControl {
    var isInputAvailable: Bool { get }
    var availableInputs: [AudioPort] { get }
    var currentInputs: [AudioPort] { get }
    var currentOutputs: [AudioPort] { get }
    var outputLatency: TimeInterval { get }
    func setCategory(_ options: AVAudioSession.CategoryOptions) throws
    func setActive(_ active: Bool) throws
    func prefer(_ input: AudioPort) throws
    func overrideOutput(_ port: AVAudioSession.PortOverride) throws
}

struct SystemAudioSession: AudioSessionControl {
    private var session: AVAudioSession { .sharedInstance() }

    var isInputAvailable: Bool { session.isInputAvailable }
    var availableInputs: [AudioPort] { (session.availableInputs ?? []).map(AudioPort.init) }
    var currentInputs: [AudioPort] { session.currentRoute.inputs.map(AudioPort.init) }
    var currentOutputs: [AudioPort] { session.currentRoute.outputs.map(AudioPort.init) }
    var outputLatency: TimeInterval { session.outputLatency }

    /// The default mode, because it adds no processing and allows every Bluetooth profile.
    func setCategory(_ options: AVAudioSession.CategoryOptions) throws {
        try session.setCategory(.playAndRecord, mode: .default, options: options)
    }

    func setActive(_ active: Bool) throws {
        try session.setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
    }

    func prefer(_ input: AudioPort) throws {
        try session.setPreferredInput(session.availableInputs?.first { $0.uid == input.id })
    }

    func overrideOutput(_ port: AVAudioSession.PortOverride) throws { try session.overrideOutputAudioPort(port) }
}

private extension AudioPort {
    init(_ port: AVAudioSessionPortDescription) { self.init(id: port.uid, name: port.portName, type: port.portType) }
}
