import SwiftUI

@main
struct LatchRemoteApp: App {
    @StateObject private var model = RemoteModel()

    var body: some Scene {
        WindowGroup {
            RemoteView(model: model)
                // Scanned with the Camera app, or tapped. Any app can open
                // this, so it only ever shows what would be unlocked.
                .onOpenURL { model.opened($0) }
        }
    }
}
