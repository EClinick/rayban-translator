import SwiftUI

/// Sessions from this app launch. Nothing is saved when the app quits.
struct SessionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.sessions.sessions.isEmpty {
                    ContentUnavailableView(
                        "No sessions yet",
                        systemImage: "text.bubble",
                        description: Text("Tap Start to begin. Sessions stay on this iPhone only until you quit the app."))
                } else {
                    List(model.sessions.sessions.reversed()) { session in
                        NavigationLink {
                            SessionDetailView(sessionID: session.id)
                        } label: {
                            SessionRow(session: session)
                        }
                    }
                }
            }
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct SessionRow: View {
    let session: ConversationSession

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(session.startedAt, format: .dateTime.hour().minute())
                Spacer()
                Text(session.isOpen ? "Now" : "Ended")
                    .foregroundStyle(.secondary)
            }
            Text(session.languagePairLabel).font(.subheadline).foregroundStyle(.secondary)
            Text(session.lines.isEmpty ? "Nothing said yet" : "\(session.lines.count) \(session.lines.count == 1 ? "phrase" : "phrases")")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID

    var body: some View {
        let session = model.sessions.sessions.first { $0.id == sessionID }
        Group {
            if let session {
                List {
                    Section {
                        LabeledContent("Started", value: session.startedAt.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Languages", value: session.languagePairLabel)
                    }
                    Section("Transcript") {
                        if session.lines.isEmpty {
                            Text("Nothing was said.").foregroundStyle(.secondary)
                        } else {
                            ForEach(session.lines) { line in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(line.source).font(.subheadline).foregroundStyle(.secondary)
                                    Text(line.translation.isEmpty ? "…" : line.translation)
                                }
                                .textSelection(.enabled)
                            }
                        }
                    }
                }
                .navigationTitle(session.languagePairLabel)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink("Share", item: session.shareText)
                    }
                }
            } else {
                ContentUnavailableView("Session gone", systemImage: "text.bubble",
                                       description: Text("Sessions last only while the app is open."))
            }
        }
    }
}
