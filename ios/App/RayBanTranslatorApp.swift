import SwiftUI

@main
struct RayBanTranslatorApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ConversationView()
                .environment(model)
                .onOpenURL { url in Task { await model.captions.handle(url) } }
                #if DEBUG
                .task { await model.simulatedGlasses.restore() }
                #endif
        }
        .onChange(of: scenePhase) { if scenePhase == .active { model.captions.cameToForeground() } }
    }
}
