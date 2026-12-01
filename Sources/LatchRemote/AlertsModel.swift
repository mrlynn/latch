import CloudKit
import SwiftUI
import UIKit
import UserNotifications

/// Alerts from the Mac, received through the user's private iCloud database.
@MainActor
final class AlertsModel: ObservableObject {
    private static let enabledKey = "alertsEnabled"
    private static let subscriptionID = "latch-alerts"
    /// Whether the subscription has what the buttons need.
    private static let buttonsKey = "alertsHaveButtons"

    @Published private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    @Published private(set) var alerts: [LatchAlert] = []
    @Published private(set) var photoIDs: Set<String> = []
    @Published private(set) var isBusy = false
    @Published private(set) var problem: String?

    // Created on first use: CloudKit stops an app not signed for iCloud.
    private lazy var container = CKContainer(identifier: AlertCloud.containerID)
    private var database: CKDatabase { container.privateCloudDatabase }

    private struct AlertsError: LocalizedError {
        let errorDescription: String?
    }

    func setEnabled(_ enabled: Bool) {
        guard !isBusy, enabled != isEnabled else { return }
        run {
            if enabled { try await self.enable() } else { try await self.disable() }
        }
    }

    func refresh() {
        guard isEnabled, !isBusy else { return }
        run {
            // Turned on before there were buttons.
            if !UserDefaults.standard.bool(forKey: Self.buttonsKey) { try? await self.subscribe() }
            try await self.load()
        }
    }

    func delete(_ alert: LatchAlert) {
        guard !isBusy else { return }
        run {
            _ = try await self.database.modifyRecords(
                saving: [], deleting: [AlertCloud.alertID(alert.id), AlertCloud.photoID(alert.id)]
            )
            self.alerts.removeAll { $0.id == alert.id }
        }
    }

    func photo(for alert: LatchAlert) async -> UIImage? {
        guard let record = try? await database.record(for: AlertCloud.photoID(alert.id)),
              let url = (record["photo"] as? CKAsset)?.fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Private

    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        problem = nil
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
            isBusy = false
        }
    }

    private func enable() async throws {
        guard try await container.accountStatus() == .available else {
            throw AlertsError(errorDescription: "Sign in to iCloud in Settings first.")
        }
        guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
            throw AlertsError(errorDescription: "Allow notifications for Latch Remote in Settings.")
        }
        UIApplication.shared.registerForRemoteNotifications()
        _ = try await database.save(CKRecordZone(zoneID: AlertCloud.zoneID))
        try await subscribe()
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        isEnabled = true
        try await load()
    }

    private func subscribe() async throws {
        // Production iCloud refuses fields it does not know yet. Alerts then
        // work as before, without buttons.
        var hasButtons = true
        do { try await saveSeed(withButtons: true) } catch let error as CKError
            where error.code == .invalidArguments || error.code == .partialFailure {
            hasButtons = false
            try await saveSeed(withButtons: false)
        }
        // Nothing to gain by replacing the one there is.
        if !hasButtons, isEnabled { return }
        try await removeSubscription()
        do { try await saveSubscription(withButtons: hasButtons) } catch {
            guard hasButtons else { throw error }
            // Never end up with none.
            try await saveSubscription(withButtons: false)
            hasButtons = false
        }
        UserDefaults.standard.set(hasButtons, forKey: Self.buttonsKey)
    }

    private func saveSeed(withButtons: Bool) async throws {
        // A subscription needs the record type to exist. Saved before
        // subscribing, so it makes no notification.
        let seed = CKRecord(recordType: AlertCloud.alertType, recordID: AlertCloud.seedID)
        seed["message"] = "Latch alerts are on."
        if withButtons {
            seed["macID"] = ""
            seed["appID"] = ""
        }
        let (results, _) = try await database.modifyRecords(saving: [seed], deleting: [], savePolicy: .allKeys)
        for result in results.values { _ = try result.get() }
    }

    private func saveSubscription(withButtons: Bool) async throws {
        let subscription = CKQuerySubscription(
            recordType: AlertCloud.alertType, predicate: NSPredicate(value: true),
            subscriptionID: Self.subscriptionID, options: .firesOnRecordCreation
        )
        subscription.zoneID = AlertCloud.zoneID
        let info = CKSubscription.NotificationInfo()
        info.title = "Latch"
        info.alertLocalizationKey = "ALERT_BODY"
        info.alertLocalizationArgs = ["message"]
        info.soundName = "default"
        if withButtons {
            info.category = AlertCloud.category
            info.desiredKeys = ["macID", "appID", "appName"]
        }
        subscription.notificationInfo = info
        _ = try await database.save(subscription)
    }

    private func removeSubscription() async throws {
        do {
            _ = try await database.deleteSubscription(withID: Self.subscriptionID)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            // Already gone.
        }
    }

    private func disable() async throws {
        try await removeSubscription()
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        isEnabled = false
        alerts = []
    }

    private func load() async throws {
        var found: [LatchAlert] = [], photos: Set<String> = []
        var token: CKServerChangeToken?
        var more = true
        while more {
            // Without the photos themselves, which are fetched when opened.
            let page = try await database.recordZoneChanges(
                inZoneWith: AlertCloud.zoneID, since: token,
                desiredKeys: ["id", "kind", "appName", "macName", "date", "macID", "appID"]
            )
            for result in page.modificationResultsByID.values {
                guard let record = try? result.get().record else { continue }
                if let alert = LatchAlert(record: record) { found.append(alert) }
                if record.recordType == AlertCloud.photoType {
                    photos.insert(String(record.recordID.recordName.dropFirst("photo-".count)))
                }
            }
            token = page.changeToken
            more = page.moreComing
        }
        alerts = found.sorted { $0.date > $1.date }
        photoIDs = photos
    }
}

/// Shows alerts while the app is open too, and runs their buttons.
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

    /// iOS gives about 30 seconds.
    private static let answerLimit: Duration = .seconds(22)

    static func addButtons() {
        // The keys can only be used while the iPhone is unlocked.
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
        guard action == AlertCloud.lockAppAction || action == AlertCloud.lockAllAction else { return }
        let info = response.notification.request.content.userInfo
        let notification = CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification
        var fields: [String: Any] = notification?.recordFields ?? [:]
        // Pushes are small, so iCloud may leave fields out. The alert has them.
        if fields["macID"] == nil, let id = notification?.recordID, let record = await Self.alert(id) {
            for key in ["macID", "appID", "appName"] { fields[key] = record[key] }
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
        let content = UNMutableNotificationContent()
        content.title = macID.isEmpty ? "Not locked" : name
        content.body = text
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
