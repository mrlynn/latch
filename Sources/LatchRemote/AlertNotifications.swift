import CloudKit
import UserNotifications

/// Shows alerts while the app is open too, and runs their buttons. Compiled
/// into Latch Remote and its watch app: a button tapped on the watch locks with
/// the watch's own key, if the watch has been added to that Mac.
final class AlertNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AlertNotifications()
    var onReceive: () -> Void = {}

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await MainActor.run { onReceive() }
        return [.banner, .list, .sound]
    }

    // MARK: - Buttons

    /// iOS and watchOS give about 30 seconds.
    private static let answerLimit: Duration = .seconds(22)

    static func addButtons() {
        // The keys can only be used while the device is unlocked.
        let lockApp = UNNotificationAction(
            identifier: AlertCloud.lockAppAction, title: "Lock This App", options: .authenticationRequired
        )
        let lockAll = UNNotificationAction(
            identifier: AlertCloud.lockAllAction, title: "Lock All Apps", options: .authenticationRequired
        )
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: AlertCloud.category, actions: [lockApp, lockAll], intentIdentifiers: [])
        ])
    }

    private static func alert(_ id: CKRecord.ID) async -> CKRecord? {
        try? await CKContainer(identifier: AlertCloud.containerID).privateCloudDatabase
            .configuredWith(configuration: RemoteCloud.impatient(5)) { try await $0.record(for: id) }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        ActionTrail.note("action \(action)")
        guard action == AlertCloud.lockAppAction || action == AlertCloud.lockAllAction else { return }
        let info = response.notification.request.content.userInfo
        let notification = CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification
        var fields: [String: Any] = notification?.recordFields ?? [:]
        ActionTrail.note("push: notification \(notification != nil), fields \(fields.keys.sorted())")
        // Pushes are small, so iCloud may leave fields out. The alert has them.
        if fields["macID"] == nil, let id = notification?.recordID {
            let record = await Self.alert(id)
            ActionTrail.note("looked up alert: \(record != nil)")
            if let record { for key in ["macID", "appID", "appName"] { fields[key] = record[key] } }
        }
        let macID = fields["macID"] as? String ?? ""
        // An alert about Latch itself names no app: lock them all instead.
        let appID = action == AlertCloud.lockAppAction ? fields["appID"] as? String ?? "" : ""
        let name = appID.isEmpty ? "All apps" : fields["appName"] as? String ?? "The app"
        let text: String
        if macID.isEmpty {
            text = "Turn on “Allow locking from iPhone” in Latch Settings on the Mac to lock from alerts."
        } else {
            let state = await RemoteLockModel.shared.lockAndWait(
                .init(macID: macID, appID: appID), limit: Self.answerLimit
            )
            text = state.isWorking || state == .noAnswer
                ? "The command is sent, but the Mac has not answered yet. Open Latch Remote to check."
                : state.text
        }
        ActionTrail.note("result: \(text)")
        let content = UNMutableNotificationContent()
        content.title = macID.isEmpty ? "Not locked" : name
        content.body = text
        do {
            try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } catch {
            ActionTrail.note("could not show the result: \(error.localizedDescription)")
        }
    }
}

/// The last steps of alert buttons, in the app's own folder, to see where one
/// stopped. Holds no names or keys: action, field names, and the result text.
enum ActionTrail {
    private static let limit = 40
    private static var url: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("alert-actions.log")
    }

    static func note(_ text: String) {
        guard let url else { return }
        let line = "\(Date().formatted(.iso8601)) \(text)"
        let old = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        try? (Array(old.suffix(limit - 1)) + [line]).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
