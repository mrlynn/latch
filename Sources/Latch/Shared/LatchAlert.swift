import CloudKit
import Foundation

/// Something the Mac tells the iPhone about, through the user's private
/// iCloud database. Compiled into both apps.
struct LatchAlert: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case opened, failed
    }

    var id: String
    var kind: Kind
    var appName: String
    var macName: String
    var date: Date
    /// What the phone would lock. Missing unless locking from iPhone is on.
    var macID: String?
    /// A bundle identifier, or nil if the alert is not about an app.
    var appID: String?

    var withoutLocking: LatchAlert {
        var copy = self
        (copy.macID, copy.appID) = (nil, nil)
        return copy
    }

    /// The notification's text. Apple's push service carries it.
    var message: String {
        switch kind {
        case .opened: return "\(appName) was opened on \(macName)."
        case .failed: return "Failed attempts to unlock \(appName) on \(macName)."
        }
    }
}

enum AlertCloud {
    static let containerID = "iCloud.com.mlynn.latch"
    static let zoneID = CKRecordZone.ID(zoneName: "Alerts", ownerName: CKCurrentUserDefaultName)
    static let alertType = "Alert"
    /// Separate, so the alert does not wait for the camera. Not subscribed to.
    static let photoType = "AlertPhoto"
    /// The buttons on an alert.
    static let category = "LATCH_ALERT"
    static let lockAppAction = "LOCK_APP", lockAllAction = "LOCK_ALL"
    /// Creates the record type before the phone subscribes to it.
    static let seedID = CKRecord.ID(recordName: "seed", zoneID: zoneID)

    static func alertID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "alert-\(id)", zoneID: zoneID) }
    static func photoID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "photo-\(id)", zoneID: zoneID) }
}

extension LatchAlert {
    var record: CKRecord {
        let record = CKRecord(recordType: AlertCloud.alertType, recordID: AlertCloud.alertID(id))
        record["id"] = id
        record["kind"] = kind.rawValue
        record["appName"] = appName
        record["macName"] = macName
        record["date"] = date
        record["message"] = message
        // Left out, not empty: production iCloud refuses fields it does not know.
        if let macID { record["macID"] = macID }
        if let appID { record["appID"] = appID }
        return record
    }

    init?(record: CKRecord) {
        guard record.recordType == AlertCloud.alertType,
              let id = record["id"] as? String,
              let kind = (record["kind"] as? String).flatMap(Kind.init),
              let appName = record["appName"] as? String,
              let macName = record["macName"] as? String,
              let date = record["date"] as? Date else { return nil }
        self.init(id: id, kind: kind, appName: appName, macName: macName, date: date,
                  macID: record["macID"] as? String, appID: record["appID"] as? String)
    }
}
