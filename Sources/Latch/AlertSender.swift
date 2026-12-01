import CloudKit
import Foundation
import Network
import Security

enum AlertMode: String, CaseIterable {
    case off, afterFailures, everyAccess

    private static let key = "alertMode"

    var title: String {
        switch self {
        case .off: return "Never"
        case .afterFailures: return "After 2 failed attempts"
        case .everyAccess: return "Every time a locked app is opened"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AlertMode {
        defaults.string(forKey: key).flatMap(AlertMode.init) ?? .off
    }

    func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.key) }

    func includes(_ kind: LatchAlert.Kind) -> Bool {
        switch self {
        case .off: return false
        case .afterFailures: return kind == .failed
        case .everyAccess: return true
        }
    }
}

/// Saves alerts to the user's private iCloud database. CloudKit then pushes
/// them to the iPhone, wherever it is. Main thread only.
final class AlertSender {
    static let shared = AlertSender()
    static let photosKey = "alertPhotos"
    private static let retryInterval: TimeInterval = 60

    /// Why the last attempt failed, for Settings.
    private(set) var problem: String?

    private lazy var database = CKContainer(identifier: AlertCloud.containerID).privateCloudDatabase
    private lazy var queue = AlertQueue()
    private let monitor = NWPathMonitor()
    private var isSending = false
    private var hasZone = false
    private var isStarted = false

    /// CloudKit stops the process if the app is not signed for the container,
    /// so this looks at the signature before touching it.
    static let isSupported: Bool = {
        guard let task = SecTaskCreateFromSelf(nil), let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.icloud-container-identifiers" as CFString, nil
        ) as? [String] else { return false }
        return value.contains(AlertCloud.containerID)
    }()

    private var isActive: Bool { Self.isSupported && AlertMode.load() != .off }

    /// Sends what an earlier run could not, now and whenever the network returns.
    func start() {
        guard isActive, !isStarted else { return }
        isStarted = true
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { self?.flush() }
        }
        monitor.start(queue: DispatchQueue(label: "com.mlynn.latch.network"))
        Timer.scheduledTimer(withTimeInterval: Self.retryInterval, repeats: true) { [weak self] _ in
            self?.flush()
        }
    }

    func settingsChanged() {
        // Turning alerts off means nothing more is sent, not even later.
        if AlertMode.load() == .off, Self.isSupported { queue.removeAll() }
        start()
    }

    /// Returns the alert's id, or nil if this kind is not sent.
    func send(_ kind: LatchAlert.Kind, appName: String, appID: String?) -> String? {
        guard Self.isSupported, AlertMode.load().includes(kind) else { return nil }
        let macID = RemoteCommandReceiver.isEnabled && PhoneStore.phones().contains { $0.lockKey != nil }
            ? PhoneStore.identity()?.macID : nil
        let alert = LatchAlert(
            id: UUID().uuidString, kind: kind, appName: appName,
            macName: Host.current().localizedName ?? "your Mac", date: Date(),
            macID: macID, appID: macID == nil ? nil : appID
        )
        queue.add(.alert(alert))
        start()
        flush()
        return alert.id
    }

    func attach(_ photo: URL, to alertID: String) {
        guard isActive, UserDefaults.standard.bool(forKey: Self.photosKey) else { return }
        queue.add(.photo(alertID: alertID, path: photo.path))
        flush()
    }

    private func flush() {
        guard isActive, !isSending, let item = queue.items.first else { return }
        isSending = true
        Task { @MainActor in
            var sent = false
            do {
                try await save(item)
                sent = true
                problem = nil
                if case .alert(let alert) = item {
                    ActivityLog.record(.alertSent, subject: alert.id, name: alert.appName, ["message": alert.message])
                }
            } catch {
                // Retried every minute; once is enough for the log.
                if problem == nil {
                    ActivityLog.record(.alertFailed, ["reason": error.localizedDescription])
                }
                problem = error.localizedDescription
                hasZone = false
                // Would fail forever and hold up everything behind it.
                if let code = (error as? CKError)?.code, code == .invalidArguments || code == .assetFileNotFound {
                    sent = true
                }
            }
            if sent { queue.remove(item) }
            isSending = false
            if sent { flush() }
        }
    }

    private func save(_ item: AlertQueue.Item) async throws {
        let record: CKRecord
        switch item {
        case .alert(let alert):
            record = alert.record
        case .photo(let alertID, let path):
            // Deleted before it could be sent.
            guard FileManager.default.fileExists(atPath: path) else { return }
            record = CKRecord(recordType: AlertCloud.photoType, recordID: AlertCloud.photoID(alertID))
            record["photo"] = CKAsset(fileURL: URL(fileURLWithPath: path))
        }
        if !hasZone {
            _ = try await database.save(CKRecordZone(zoneID: AlertCloud.zoneID))
            hasZone = true
        }
        do {
            try await save(record)
        } catch let error as CKError where error.code == .invalidArguments || error.code == .partialFailure {
            // Production iCloud without the newer fields. The alert matters
            // more than its buttons.
            guard case .alert(let alert) = item, alert.macID != nil else { throw error }
            try await save(alert.withoutLocking.record)
        }
    }

    private func save(_ record: CKRecord) async throws {
        // Overwrites, so sending twice after a lost reply makes no duplicate.
        let (results, _) = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .allKeys, atomically: true
        )
        for result in results.values { _ = try result.get() }
    }
}
