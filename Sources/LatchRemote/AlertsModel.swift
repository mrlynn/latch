import CloudKit
import SwiftUI
import UIKit
import UserNotifications

/// Alerts from the Mac, received through the user's private iCloud database.
@MainActor
final class AlertsModel: ObservableObject {
    private static let enabledKey = "alertsEnabled"
    private static let subscriptionID = "latch-alerts"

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
        run { try await self.load() }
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
        // A subscription needs the record type to exist. Saved before
        // subscribing, so it makes no notification.
        let seed = CKRecord(recordType: AlertCloud.alertType, recordID: AlertCloud.seedID)
        seed["message"] = "Latch alerts are on."
        let (results, _) = try await database.modifyRecords(saving: [seed], deleting: [], savePolicy: .allKeys)
        for result in results.values { _ = try result.get() }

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
        subscription.notificationInfo = info
        _ = try await database.save(subscription)

        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        isEnabled = true
        try await load()
    }

    private func disable() async throws {
        do {
            _ = try await database.deleteSubscription(withID: Self.subscriptionID)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            // Already gone.
        }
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
                desiredKeys: ["id", "kind", "appName", "macName", "date"]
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

/// Shows alerts while the app is open too.
final class AlertNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AlertNotifications()
    var onReceive: () -> Void = {}

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        await MainActor.run { onReceive() }
        return [.banner, .list, .sound]
    }
}
