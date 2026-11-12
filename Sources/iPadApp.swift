#if os(iOS)
import SwiftUI

@main
struct HOSBoardiPadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            iPadContentView(model: model)
                .onAppear { model.resume() }
                .onChange(of: scenePhase) { phase in
                    // A system picker or sign-in can temporarily make the app inactive.
                    // Suspend only when it actually enters the background.
                    if phase == .background { model.suspend() }
                    else if phase == .active { model.resume() }
                }
        }
    }
}
#endif
