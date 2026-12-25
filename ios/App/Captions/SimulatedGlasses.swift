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

    private static let key = "mockGlasses"
    @ObservationIgnored private let captions: CaptionController
    @ObservationIgnored private let defaults: UserDefaults

    init(captions: CaptionController, defaults: UserDefaults = .standard) {
        self.captions = captions
        self.defaults = defaults
    }

    /// The toolkit forgets its simulated glasses when the app quits.
    func restore() async {
        if defaults.bool(forKey: Self.key) { await setOn(true) }
    }

    func setOn(_ isOn: Bool) async {
        guard isOn != self.isOn, !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        problem = nil
        if isOn {
            // The toolkit has to run before it can switch to simulated glasses.
            captions.startToolkit()
            do {
                // Takes a second or more the first time.
                glasses = try await Task.detached {
                    MockDeviceKit.shared.enable()
                    let glasses = try MockDeviceKit.shared.pairGlasses(model: .metaRayBanDisplay)
                    glasses.powerOn()
                    glasses.unfold()
                    glasses.don()
                    return glasses
                }.value
            } catch {
                problem = error.localizedDescription
                await MockDeviceKit.shared.disable()
                return
            }
            (isFolded, isDisconnected) = (false, false)
        } else {
            // Forgets the simulated connection, so that real glasses start fresh.
            await captions.disconnect()
            await MockDeviceKit.shared.disable()
            glasses = nil
        }
        self.isOn = isOn
        defaults.set(isOn, forKey: Self.key)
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
