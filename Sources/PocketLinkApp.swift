import SwiftUI

@main
struct PocketLinkApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .onChange(of: phase) { _, now in if now == .active { model.opened() } }
        }
    }
}
