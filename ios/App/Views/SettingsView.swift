import SwiftUI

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
                    OfflineTranslationRow(pair: model.pair)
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

                Section {
                    NavigationLink("Three-way microphone test") { MicTestView(route: model.route) }
                        .disabled(model.isActive)
                    NavigationLink("Language check") { LanguageCheckView() }
                        .disabled(model.isActive)
                    Toggle("Include what was said in the latency log", isOn: $model.logsText)
                } header: {
                    Text("Testing")
                } footer: {
                    Text("Stop translating before you open a test.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { for language in Language.allCases { await model.models.check(language) } }
        }
    }
}
