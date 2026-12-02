import SwiftUI

@main
struct LatchWatchApp: App {
    @StateObject private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack { MacListView(model: model) }
        }
    }
}
