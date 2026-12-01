import SwiftUI
import UserNotifications

@main
struct LatchRemoteApp: App {
    @StateObject private var model = RemoteModel()
    @StateObject private var alerts = AlertsModel()
    @StateObject private var lock = RemoteLockModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UNUserNotificationCenter.current().delegate = AlertNotifications.shared
    }

    var body: some Scene {
        WindowGroup {
            RemoteView(model: model, alerts: alerts, lock: lock)
                // Scanned with the Camera app, or tapped. Any app can open
                // this, so it only ever shows what would be unlocked.
                .onOpenURL { model.opened($0) }
                .onAppear { AlertNotifications.shared.onReceive = { alerts.refresh() } }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { alerts.refresh() }
                }
        }
    }
}
