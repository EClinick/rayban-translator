#if DEBUG
import MWDATMockDevice
import SwiftUI

/// Meta's simulated Ray-Ban Display, for trying captions without glasses, Meta AI or Developer Mode.
/// Meta's toolkit switches to it, so the app keeps using `MWDATCaptionDisplay`. Release leaves out
/// this file and `MWDATMockDevice`.
@MainActor
@Observable
final class SimulatedGlasses {
    private(set) var isOn = false
    private(set) var isChanging = false
    private(set) var isFolded = false
    private(set) var isDisconnected = false
    private(set) var problem: String?
    private(set) var glasses: (any MockGlasses)?

    @ObservationIgnored private let captions: CaptionController
    /// The latest request, which can come while an earlier one is still being carried out.
    @ObservationIgnored private var wantsOn = false

    @ObservationIgnored private let pair: @Sendable () throws -> any MockGlasses

    init(captions: CaptionController, pair: @escaping @Sendable () throws -> any MockGlasses = {
        try MockDeviceKit.shared.pairGlasses(model: .metaRayBanDisplay)
    }) {
        self.captions = captions
        self.pair = pair
    }

    func setOn(_ isOn: Bool) async {
        wantsOn = isOn
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        while wantsOn != self.isOn { await change(to: wantsOn) }
    }

    private func change(to isOn: Bool) async {
        problem = nil
        if isOn {
            // The toolkit has to run before it can switch to simulated glasses.
            captions.startSimulating()
            do {
                // Takes a second or more the first time.
                let glasses = try await Task.detached { [pair] in
                    MockDeviceKit.shared.enable()
                    let glasses = try pair()
                    glasses.powerOn()
                    glasses.unfold()
                    glasses.don()
                    return glasses
                }.value
                if wantsOn {
                    self.glasses = glasses
                    (isFolded, isDisconnected) = (false, false)
                    self.isOn = true
                    return
                }
            } catch {
                if wantsOn { problem = error.localizedDescription }
                wantsOn = false
            }
        }
        // Turned off, failed, or not wanted any more.
        // Also ends the simulated connection, so there is no need to unregister, which can fail.
        await MockDeviceKit.shared.disable()
        captions.stopSimulating()
        glasses = nil
        self.isOn = false
    }

    func setFolded(_ isFolded: Bool) {
        self.isFolded = isFolded
        if isFolded { glasses?.fold() } else { wear() }
    }

    func setDisconnected(_ isDisconnected: Bool) {
        self.isDisconnected = isDisconnected
        if isDisconnected {
            glasses?.powerOff()
        } else {
            glasses?.powerOn()
            if !isFolded { wear() }
        }
    }

    private func wear() {
        glasses?.unfold()
        glasses?.don()
    }
}

struct SimulatedGlassesSettings: View {
    let simulated: SimulatedGlasses

    var body: some View {
        Section {
            Toggle(isOn: Binding { simulated.isOn } set: { isOn in Task { await simulated.setOn(isOn) } }) {
                HStack {
                    Text("Mock glasses")
                    if simulated.isChanging { ProgressView() }
                }
            }
            .disabled(simulated.isChanging || CaptionConfiguration().problem != nil)
            if let problem = simulated.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.footnote)
            }
        } footer: {
            Text("Debug builds only. Uses Meta's simulated Ray-Ban Display instead of real glasses and shows its lens on the main screen. Needs no Meta account, Meta AI app or Developer Mode.")
        }
    }
}

/// The simulated lens and what can happen to the glasses, on the main screen.
struct SimulatedGlassesCard: View {
    let simulated: SimulatedGlasses

    var body: some View {
        if let glasses = simulated.glasses {
            HStack(spacing: 12) {
                SimulatedLens(glasses: glasses)
                    .id(glasses.deviceIdentifier)
                    .frame(width: 200, height: 200)
                    .background(.black)
                    .clipShape(.rect(cornerRadius: 10))
                VStack(spacing: 10) {
                    Label("Mock glasses", systemImage: "eyeglasses").font(.footnote).foregroundStyle(.secondary)
                    Button(simulated.isFolded ? "Unfold" : "Fold") { simulated.setFolded(!simulated.isFolded) }
                        .disabled(simulated.isDisconnected)
                    Button(simulated.isDisconnected ? "Reconnect" : "Disconnect") {
                        simulated.setDisconnected(!simulated.isDisconnected)
                    }
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.background, in: .rect(cornerRadius: 14))
        }
    }
}

/// Meta's own drawing of what the glasses received.
private struct SimulatedLens: UIViewRepresentable {
    let glasses: any MockGlasses

    func makeUIView(context: Context) -> UIView { glasses.services.display.createPreviewView() }
    func updateUIView(_ view: UIView, context: Context) {}
}
#endif
