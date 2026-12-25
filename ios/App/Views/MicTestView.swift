import SwiftUI

struct MicTestView: View {
    @Environment(AppModel.self) private var model
    @State private var test: MicTest

    init(route: AudioRoute) { _test = State(initialValue: MicTest(route: route)) }

    var body: some View {
        List {
            Section {
                Picker("Spoken language", selection: $test.language) {
                    ForEach(MicTest.languages) { Text($0.name).tag($0) }
                }
                .disabled(test.active != nil)
                Text(MicTest.passage(test.language)).font(.title3)
            } header: {
                Text("Read this aloud each time")
            } footer: {
                Text("Ask your partner before you record. The recordings stay on this iPhone unless you share them."
                     + (model.models.mode(for: test.language) == .server
                        ? " \(test.language.name) speech is processed by Apple, so that audio is also sent there." : ""))
            }
            if let status = model.models.status[test.language], model.models.mode(for: test.language) == nil,
               status != .checking {
                Section {
                    SpeechModelRow(language: test.language)
                } footer: {
                    Text(SpeechModelProblem(test.language, status == .unsupported ? .unsupported : .notInstalled)
                        .localizedDescription + " Recording still checks the mic, but finds no words.")
                }
            }
            ForEach(MicTest.Position.allCases) { position in
                Section(position.title) {
                    Text(position.instructions).font(.subheadline)
                    if test.active == position {
                        HStack {
                            Text(status).monospacedDigit()
                            Spacer()
                            Button("Cancel", role: .cancel) { test.cancel() }.buttonStyle(.bordered)
                        }
                        if let live = test.live { LiveInputView(live: live) }
                    } else {
                        Button(test.results[position] == nil ? "Record" : "Record Again", systemImage: "record.circle") {
                            test.record(position)
                        }
                        .disabled(test.active != nil)
                    }
                    if test.failed == position, let problem = test.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if let result = test.results[position] {
                        if result.isSilent {
                            Label("Nearly silent the whole time. Check that this mic picks you up, then record again.",
                                  systemImage: "speaker.slash")
                                .foregroundStyle(.orange)
                        }
                        Text(result.headline).font(.headline)
                        LabeledContent("Confidence", value: result.confidenceText)
                        LabeledContent("Input", value: "\(result.input) (\(result.inputType)), \(Int(result.sampleRate)) Hz")
                        LabeledContent("Level", value: "\(Int(result.levelDBFS.rounded())) dBFS, "
                                       + "peak \(Int(result.peakDBFS.rounded()))")
                        LabeledContent("Length", value: "\(result.seconds.formatted(.number.precision(.fractionLength(1)))) s")
                        Text(result.error ?? result.transcript).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("Microphone Test")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !test.results.isEmpty, test.active == nil {
                    Button("Start Over", systemImage: "arrow.counterclockwise") { test.startOver() }
                    ShareLink("Export", items: test.files)
                }
            }
        }
        .task(id: test.language) { await model.models.check(test.language) }
        .onChange(of: test.results) {
            for result in test.results.values where result.recognizer == .notInstalled {
                model.models.reportMissing(SpeechModelProblem(result.language, .notInstalled))
            }
        }
        .onDisappear { test.cancel() }
    }

    private var status: String {
        switch test.phase {
        case .idle: ""
        case .connecting: "Connecting the mic"
        case .countdown(let left): "Starting in \(left)"
        case .recording(let left): "Recording, \(left) s left"
        case .recognizing: "Recognizing"
        }
    }
}

private struct LiveInputView: View {
    let live: MicTest.Live

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(live.input) (\(live.type))")
            Text("\(Int(live.sampleRate)) Hz, \(live.channels) channel\(live.channels == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            ProgressView(value: Double(min(max(live.level.peak + 80, 0), 80)), total: 80)
                .tint(live.level.isNearSilence ? .orange : .green)
            Text("Level \(Int(live.level.rms.rounded())) dBFS, peak \(Int(live.level.peak.rounded()))")
                .foregroundStyle(live.level.isNearSilence ? .orange : .secondary)
        }
        .font(.footnote)
        .monospacedDigit()
    }
}
