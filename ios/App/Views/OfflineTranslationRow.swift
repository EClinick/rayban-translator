import SwiftUI
import Translation

/// Downloads Apple's translation languages, which only a visible view can ask iOS to do.
struct OfflineTranslationRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let pair: LanguagePair
    @State private var request: TranslationSession.Configuration?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Offline \(pair.first.name) and \(pair.second.name)")
                if let detail = isWaiting ? "Waiting for Apple's download sheet" : status.detail(pair) {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isWaiting || status == .checking {
                ProgressView()
            } else if status.canDownload {
                Button("Download", action: download)
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Download offline \(pair.first.name) and \(pair.second.name)")
            } else if status == .installed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Installed")
            } else {
                Text("Not available").foregroundStyle(.secondary)
            }
        }
        .task(id: pair) {
            model.offline.requestDropped(pair)
            await model.offline.check(pair)
        }
        // The languages can also be downloaded in iOS Settings.
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await model.offline.check(pair) } } }
        .translationTask(request) { session in
            // Used only here, but its type does not say so.
            nonisolated(unsafe) let session = session
            var problem: (any Error)?
            do { try await session.prepareTranslation() } catch { problem = error }
            await model.offline.requestEnded(pair, problem)
        }
    }

    private var status: OfflineLanguages.Status { model.offline.status(pair) }
    private var isWaiting: Bool { model.offline.isRequested(pair) }

    private func download() {
        model.offline.requestBegan(pair)
        let new = AppleTranslator.download(pair)
        if request?.source == new.source, request?.target == new.target {
            request?.invalidate()
        } else {
            request = new
        }
    }
}
