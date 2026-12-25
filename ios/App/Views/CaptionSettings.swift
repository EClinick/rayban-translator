import SwiftUI

struct CaptionSettings: View {
    let captions: CaptionController
    let disconnect: () async -> Void

    var body: some View {
        @Bindable var captions = captions
        Section {
            Toggle(isOn: Binding { captions.isEnabled } set: { captions.setEnabled($0) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Captions on glasses")
                    Text(captions.lifecycle.status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!captions.isRegistered)
            Toggle("Also show what they said", isOn: $captions.showsSource)
                .disabled(!captions.isRegistered || !captions.isEnabled)
            if let problem = captions.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.footnote)
            }
            if captions.isRegistered {
                Button("Disconnect from Meta AI", role: .destructive) { Task { await disconnect() } }
            } else {
                Button("Connect with Meta AI") { Task { await captions.connect() } }
                    .disabled(captions.lifecycle.registration == .registering)
            }
        } header: {
            Text("Captions")
        } footer: {
            Text("Only for Meta Ray-Ban Display. Connecting opens the Meta AI app, which needs Developer Mode and an internet connection. Sound works without it.")
        }
    }
}

/// What captions are doing, on the main screen.
struct CaptionStatus: View {
    let captions: CaptionController

    var body: some View {
        if captions.isEnabled {
            HStack {
                Label(captions.lifecycle.status, systemImage: "captions.bubble")
                    .accessibilityLabel("Captions: \(captions.lifecycle.status)")
                if captions.lifecycle.needsShowAgain {
                    Spacer()
                    Button("Show") { captions.showAgain() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Show captions again")
                }
            }
        }
    }
}
