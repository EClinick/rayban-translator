import SwiftUI

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    @State private var sheet: Sheet?

    private enum Sheet: String, Identifiable {
        case stats, settings, sessions
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 12) {
                DirectionPicker()
                StatusCard()
                SetupCard()
                TranscriptView()
            }
            .padding(.horizontal)
            .safeAreaInset(edge: .bottom) { ControlBar() }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Live Translator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Latency", systemImage: "chart.bar.xaxis") { sheet = .stats }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Sessions", systemImage: "list.bullet.rectangle") { sheet = .sessions }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { sheet = .settings }
                }
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .stats: StatsView()
                case .settings: SettingsView()
                case .sessions: SessionsView()
                }
            }
            .alert("You're using your ChatGPT plan", isPresented: $model.showsPlanWelcome) {
                Button("Got it") {}
            } message: {
                Text("Translations in this app count toward your ChatGPT plan, which Codex also uses. Manage usage in ChatGPT settings.")
            }
        }
        .task(id: model.pair) { await model.refresh() }
    }
}

private struct DirectionPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack {
            menu("They speak", $model.source)
            Button("Swap direction", systemImage: "arrow.left.arrow.right") { model.pair = model.pair.swapped }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
            menu("You hear", $model.target)
        }
        .padding(.top, 8)
    }

    private func menu(_ caption: String, _ language: Binding<Language>) -> some View {
        Menu {
            Picker(caption, selection: language) {
                ForEach(Language.allCases) { Text($0.name).tag($0) }
            }
        } label: {
            VStack(spacing: 2) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(language.wrappedValue.name).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(caption)
        .accessibilityValue(language.wrappedValue.name)
    }
}

private struct StatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(model.route.input, systemImage: "mic")
                .accessibilityLabel("Microphone: \(model.route.input)")
            Label(model.route.output, systemImage: model.route.outputIsBluetooth ? "eyeglasses" : "speaker.wave.2")
                .accessibilityLabel("Speaker: \(model.route.output)")
            if model.isRecognizedOnline {
                Label("\(model.source.name) speech is processed by Apple", systemImage: "icloud")
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Label(engine, systemImage: "character.bubble").lineLimit(1)
                Spacer()
                if model.translatorChoice == .chatGPT {
                    if model.account == nil {
                        Button("Continue with ChatGPT") { Task { await model.signInWithChatGPT() } }
                            .buttonStyle(.borderedProminent)
                            .tint(.primary)
                            .foregroundStyle(Color(.systemBackground))
                            .controlSize(.small)
                            .disabled(model.isSigningIn)
                    } else {
                        Link("Manage usage", destination: chatGPTUsageURL).font(.footnote)
                    }
                }
            }
        }
        .font(.subheadline)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 14))
    }

    private var engine: String {
        guard model.translatorChoice == .chatGPT else { return "Apple Translation" }
        return model.account == nil ? "Not signed in" : "Using ChatGPT plan"
    }
}

let chatGPTUsageURL = URL(string: "https://chatgpt.com/settings/usage")!

/// Shows only what still has to be done before the current direction works.
private struct SetupCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if let notice = model.notice {
                HStack(alignment: .top) {
                    Label(notice, systemImage: "exclamationmark.triangle").font(.footnote)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { model.dismissNotice() }.labelStyle(.iconOnly)
                }
                .padding(12)
                .background(.orange.opacity(0.15), in: .rect(cornerRadius: 14))
            }
            if let status = model.recognitionStatus {
                Label(status, systemImage: "wifi.exclamationmark")
                    .font(.footnote)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.15), in: .rect(cornerRadius: 14))
            }
            if let status = model.models.status[model.source], model.models.mode(for: model.source) == nil,
               status != .checking {
                SpeechModelRow(language: model.source)
                    .font(.subheadline)
                    .padding(12)
                    .background(.background, in: .rect(cornerRadius: 14))
            }
            if showsOffline {
                OfflineTranslationRow(pair: model.pair)
                    .font(.subheadline)
                    .padding(12)
                    .background(.background, in: .rect(cornerRadius: 14))
            }
        }
    }

    private var showsOffline: Bool { model.needsOfflineLanguages && model.offline.needsRow(model.pair) }
}

struct SpeechModelRow: View {
    @Environment(AppModel.self) private var model
    let language: Language

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(isOnline ? "\(language.name) speech" : "\(language.name) speech model")
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            switch model.models.status[language] ?? .checking {
            case .checking: ProgressView()
            case .unsupported: Text("Not available").foregroundStyle(.secondary)
            case .online: Text("Online (Apple)").foregroundStyle(.secondary)
            case .downloading(let done): ProgressView(value: done).frame(width: 90)
            case .installed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Installed")
            case .needsDownload, .failed:
                Button("Download") { Task { await model.models.download(language) } }.buttonStyle(.bordered)
            }
        }
    }

    private var isOnline: Bool { model.models.status[language] == .online }

    private var detail: String? {
        switch model.models.status[language] {
        case .failed(let message): message
        case .unsupported: SpeechModelProblem(language, .unsupported).localizedDescription
        case .online: "This iPhone cannot recognize it, so the audio goes to Apple. Needs internet."
        default: model.models.engine[language]
        }
    }
}

private struct TranscriptView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(model.lines) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.source).font(.subheadline).foregroundStyle(.secondary)
                        Text(line.translation.isEmpty ? "…" : line.translation).font(.title3)
                    }
                    .textSelection(.enabled)
                }
                if !model.partial.isEmpty {
                    Text(model.partial).font(.subheadline).italic().foregroundStyle(.tertiary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .background(.background, in: .rect(cornerRadius: 14))
        .overlay {
            if model.lines.isEmpty, model.partial.isEmpty {
                ContentUnavailableView(
                    model.state == .running ? "Listening" : "Nothing yet",
                    systemImage: model.state == .running ? "waveform" : "text.bubble",
                    description: Text(model.state == .running ? "Waiting for \(model.source.name)."
                                      : "Put the iPhone near your partner and tap Start."))
            }
        }
    }
}

private struct ControlBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            if model.state == .interrupted {
                Label("Paused by a call, Siri or another app", systemImage: "pause.circle").font(.subheadline)
            } else if let latency = model.lastLatency {
                Text("Last phrase: \((latency / 1000).formatted(.number.precision(.fractionLength(2)))) s end to end")
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                Button("Clear") { model.clearTranscript() }
                    .buttonStyle(.bordered)
                    .disabled(model.lines.isEmpty && model.partial.isEmpty)
                if model.state == .running || model.state == .starting {
                    Button("New session") { model.startNewSession() }
                        .buttonStyle(.bordered)
                }
            }
            HStack {
                if model.state == .interrupted {
                    button("Resume", "play.fill", .green) { model.start() }
                }
                if model.isActive {
                    button("Stop", "stop.fill", .red) { model.stop() }
                } else {
                    button("Start", "mic.fill", .accentColor) { model.start() }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func button(_ title: String, _ image: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(model.state == .starting ? "Starting, tap to stop" : title, systemImage: image)
                .font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .tint(tint)
    }
}
