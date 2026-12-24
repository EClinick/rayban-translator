import SwiftUI

struct MicTestView: View {
    @Environment(AppModel.self) private var model
    @State private var test: MicTest

    init(route: AudioRoute) { _test = State(initialValue: MicTest(route: route)) }

    var body: some View {
        List {
            Section {
                Text(MicTest.passage).font(.title3)
            } header: {
                Text("Your partner reads this aloud each time")
            } footer: {
                Text("Ask your partner before you record. The recordings stay on this iPhone unless you share them.")
            }
            if model.models.status[.thai] != .installed {
                Section { SpeechModelRow(language: .thai) }
            }
            if let problem = test.problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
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
                    } else {
                        Button(test.results[position] == nil ? "Record" : "Record Again", systemImage: "record.circle") {
                            test.record(position)
                        }
                        .disabled(test.active != nil)
                    }
                    if let result = test.results[position] {
                        LabeledContent("Words", value: result.words.formatted())
                        LabeledContent("Confidence", value: result.confidenceText)
                        LabeledContent("Level", value: "\(Int(result.levelDBFS.rounded())) dBFS, \(result.input)")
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
        .task { await model.models.check(.thai) }
        .onDisappear { test.cancel() }
    }

    private var status: String {
        switch test.phase {
        case .idle: ""
        case .countdown(let left): "Starting in \(left)"
        case .recording(let left): "Recording, \(left) s left"
        case .recognizing: "Recognizing"
        }
    }
}
