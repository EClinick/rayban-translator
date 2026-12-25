import SwiftUI

@main
struct RayBanTranslatorApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup { ConversationView().environment(model) }
    }
}
