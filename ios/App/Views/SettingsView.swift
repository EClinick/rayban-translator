import SwiftUI
import Translation

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsForget = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    if let account = model.account {
                        LabeledContent("Signed in", value: account)
                        if let description = model.modelDescription { LabeledContent("Model", value: description) }
                        Link("Manage usage", destination: chatGPTUsageURL)
                        Button("Sign Out") { Task { await model.signOut() } }
                    } else {
                        Button("Continue with ChatGPT") { Task { await model.signInWithChatGPT() } }
                            .disabled(model.isSigningIn)
                    }
                    Button("Forget Account", role: .destructive) { confirmsForget = true }
                        .confirmationDialog("Sign out and forget this account?", isPresented: $confirmsForget,
                                            titleVisibility: .visible) {
                            Button("Forget Account", role: .destructive) { Task { await model.signOut(forget: true) } }
                        }
                } header: {
                    Text("ChatGPT")
                } footer: {
                    Text("Only the text to translate is sent to OpenAI. It uses your ChatGPT plan, which Codex shares. Forget the account to switch to another one.")
                }

                Section("Translation") {
                    Picker("Translator", selection: $model.translatorChoice) {
                        ForEach(AppModel.TranslatorChoice.allCases) { Text($0.name).tag($0) }
                    }
                    OfflineTranslationRow(source: model.pair.first, target: model.pair.second)
                    ForEach(CloudSpeechService.allCases) { service in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.rawValue)
                            Text(service.note).font(.caption)
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                Section {
                    ForEach(Language.allCases) { SpeechModelRow(language: $0) }
                } header: {
                    Text("Speech recognition")
                } footer: {
                    Text("Languages with a speech model are recognized on this iPhone. For the ones marked Online (Apple), the audio goes to Apple's servers.")
                }

                Section {
                    Toggle("Always play through the iPhone", isOn: $model.prefersPhoneSpeaker)
                } header: {
                    Text("Sound")
                } footer: {
                    Text("Use this when your partner should hear the translation. While the iPhone's speaker is talking, its microphone is muted.")
                }

                CaptionSettings(captions: model.captions, disconnect: model.disconnectFromMetaAI)
                #if DEBUG
                SimulatedGlassesSettings(simulated: model.simulatedGlasses)
                #endif

                Section {
                    NavigationLink("Three-way microphone test") { MicTestView(route: model.route) }
                        .disabled(model.isActive)
                    Toggle("Include what was said in the latency log", isOn: $model.logsText)
                } header: {
                    Text("Testing")
                } footer: {
                    Text("Stop translating before you open the microphone test.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { for language in Language.allCases { await model.models.check(language) } }
        }
    }
}

/// Downloads Apple's translation languages, which only a view can ask iOS to do.
private struct OfflineTranslationRow: View {
    let source: Language
    let target: Language
    @State private var isInstalled: Bool?
    @State private var request: TranslationSession.Configuration?
    @State private var problem: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Offline \(source.name) and \(target.name)")
                Text(problem ?? "Also used when ChatGPT is unavailable").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch isInstalled {
            case nil: ProgressView()
            case true?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Installed")
            case false?:
                Button("Download") {
                    problem = nil
                    if request == nil {
                        request = .init(source: source.locale.language, target: target.locale.language)
                    } else {
                        request?.invalidate()
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .task { await check() }
        .translationTask(request) { session in
            // Used only here, but its type does not say so.
            nonisolated(unsafe) let session = session
            do { try await session.prepareTranslation() } catch { problem = error.localizedDescription }
            await check()
        }
    }

    private func check() async {
        let forward = await AppleTranslator.isInstalled(from: source, to: target)
        let backward = await AppleTranslator.isInstalled(from: target, to: source)
        isInstalled = forward && backward
    }
}
