import SwiftUI

@main
struct TE0950VisionApp: App {
    @State private var model = ViewerModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ViewerScreen(model: model)
                .preferredColorScheme(.dark)
                .task {
                    model.startOnLaunch()
                }
                .onChange(of: phase) { _, value in
                    if value == .background { model.background() }
                    if value == .active { model.foreground() }
                }
                .privacySensitive()
        }
    }
}
