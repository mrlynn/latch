import SwiftUI
import UserNotifications

@main
struct LatchWatchApp: App {
    @StateObject private var model = WatchModel()

    init() {
        // Alerts from the iPhone show here too. Their buttons then lock with
        // this watch's key, and the answer is shown as a notification.
        ActionTrail.note("watch app launched")
        let center = UNUserNotificationCenter.current()
        center.delegate = AlertNotifications.shared
        AlertNotifications.addButtons()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack { MacListView(model: model) }
        }
    }
}
