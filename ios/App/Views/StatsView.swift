import SwiftUI

struct StatsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var records: [LatencyRecord] = []
    @State private var showsAll = false
    @State private var direction: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Period", selection: $showsAll) {
                        Text("Latest day").tag(false)
                        Text("All days").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Picker("Direction", selection: $direction) {
                        Text("All").tag(String?.none)
                        ForEach(directions, id: \.self) { Text($0).tag(String?.some($0)) }
                    }
                }
                if stats.rows.isEmpty {
                    ContentUnavailableView("No measurements yet", systemImage: "stopwatch",
                                           description: Text("Translate something first."))
                } else {
                    Section("Milliseconds") {
                        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 10) {
                            GridRow {
                                Text("Stage").gridColumnAlignment(.leading)
                                Text("Median")
                                Text("p90")
                            }
                            .font(.caption).foregroundStyle(.secondary)
                            ForEach(stats.rows) { row in
                                GridRow {
                                    Text(row.stage.label).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(row.median, format: .number.precision(.fractionLength(0)))
                                    Text(row.p90, format: .number.precision(.fractionLength(0)))
                                }
                                .font(row.stage == .endToEnd ? .subheadline.bold() : .subheadline)
                                .monospacedDigit()
                            }
                        }
                    }
                }
                Section {
                    LabeledContent("Phrases", value: stats.utterances.formatted())
                    LabeledContent("Failed", value: stats.failures.formatted())
                    LabeledContent("ChatGPT requests", value: stats.requests.formatted())
                    LabeledContent("Tokens in / out", value: "\(stats.inputTokens.formatted()) / \(stats.outputTokens.formatted())")
                } footer: {
                    Text("The files hold times and token counts. They include what was said only if you turned that on in Settings.")
                }
            }
            .navigationTitle("Latency")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink("Export", items: files).disabled(files.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: showsAll) {
                let all = await model.log.files()
                files = showsAll ? all : Array(all.prefix(1))
                records = await model.log.records(in: files)
            }
        }
    }

    private var stats: LatencyStats {
        LatencyStats(records.filter { direction == nil || name($0) == direction })
    }

    private var directions: [String] { Set(records.map(name)).sorted() }

    private func name(_ record: LatencyRecord) -> String { "\(record.source.name) to \(record.target.name)" }
}
