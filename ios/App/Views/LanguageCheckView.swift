import SwiftUI

struct LanguageCheckView: View {
    @Environment(AppModel.self) private var model
    @State private var check = LanguageCheck()

    var body: some View {
        List {
            Section {
                if check.running == nil {
                    Button("Run All", systemImage: "play.fill") { run(Language.allCases) }
                } else {
                    Button("Stop", systemImage: "stop.fill", role: .destructive) { check.cancel() }
                }
                if let summary = check.summary { LabeledContent("Result", value: summary) }
                if let problem = check.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } footer: {
                Text("Each check plays a recorded sentence into speech recognition, translates it to English and back, and speaks the answer. Apple Translation is always checked, and ChatGPT too while you are signed in. For a language marked Online (Apple), the recording goes to Apple.")
            }
            ForEach(Language.allCases) { language in
                Section(language.name) {
                    if let pair = LanguagePair(language, .english) { OfflineTranslationRow(pair: pair) }
                    SpeechModelRow(language: language)
                    ForEach(check.reports[language]?.steps ?? []) { StepRow(step: $0) }
                    if check.running == language {
                        HStack {
                            Text("Checking")
                            Spacer()
                            ProgressView()
                        }
                    } else {
                        Button(check.reports[language] == nil ? "Run" : "Run Again") { run([language]) }
                            .accessibilityLabel("Run \(language.name)")
                            .disabled(check.running != nil)
                    }
                }
            }
        }
        .navigationTitle("Language Check")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let file = check.file, check.running == nil {
                ToolbarItem(placement: .primaryAction) { ShareLink("Export", item: file) }
            }
        }
        // Rows check themselves, but only once they are on screen, and the report needs all of them.
        .task {
            for language in Language.allCases {
                await model.models.check(language)
                if let pair = LanguagePair(language, .english) { await model.offline.check(pair) }
            }
        }
        .onDisappear { check.cancel() }
    }

    private func run(_ languages: [Language]) {
        check.run(languages, with: model.languageChecker(), describe: describe) { model.languageCheckEnded() }
    }

    private func describe(_ language: Language) -> (String, String) {
        let translation = LanguagePair(language, .english).map { "\(model.offline.status($0))" }
        return (translation ?? "not needed", "\(model.models.status[language] ?? .checking)")
    }
}

private struct StepRow: View {
    let step: LanguageCheckStep

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: step.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(step.passed ? .green : .red)
                .accessibilityLabel(step.passed ? "Passed" : "Failed")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                if let text = step.text { Text(text).font(.caption) }
                if let error = step.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                    if let code = step.code { Text(code).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                }
            }
            .textSelection(.enabled)
            Spacer()
            Text("\((Double(step.milliseconds) / 1000).formatted(.number.precision(.fractionLength(2)))) s")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch step.kind {
        case .clip: "Clip, \(step.engine)"
        case .recognition:
            "Recognition, \(step.engine == RecognitionMode.server.rawValue ? "online (Apple)" : step.engine)"
                + (step.similarity.map { ", \($0.formatted(.percent.precision(.fractionLength(0)))) match" } ?? "")
        case .toEnglish: "To English, \(engine)"
        case .fromEnglish: "From English, \(engine)"
        case .voice: "Voice, \(step.engine)"
        }
    }

    private var engine: String { step.engine == "apple-translation" ? "Apple Translation" : "ChatGPT" }
}
