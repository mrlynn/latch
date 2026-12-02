import Foundation

/// Everything the activity log records. Raw values are stored: never rename.
enum LogKind: String, Codable, CaseIterable {
    // Access
    case promptShown, unlocked, unlockCancelled, switchedAway, lockedAll, sessionsEnded, remoteLocked
    // Failed attempts
    case wrongPIN, lockedOut, touchIDRejected, phoneRejected, remoteLockRejected
    // Photos
    case photoTaken, photoFailed
    // Devices
    case phonePairingStarted, phonePaired, phonePairingEnded, phoneRemoved, remoteHistoryFailed
    case watchPaired, watchRemoved
    // Alerts
    case alertSent, alertFailed
    // Settings
    case pinSet, pinChanged, settingChanged, appProtected, appUnprotected, settingsOpened
    // Latch itself
    case started, quit, handedOver, endedUnexpectedly
    // The log
    case logOpened, logExported, logCleared, logPruned

    enum Category: String, CaseIterable, Identifiable {
        case access = "Access", failures = "Failed attempts", photos = "Photos", devices = "Devices"
        case alerts = "Alerts", settings = "Settings", latch = "Latch", log = "Log"
        var id: String { rawValue }
    }

    enum Severity: Int, Comparable {
        case info, notice, warning
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    var category: Category {
        switch self {
        case .promptShown, .unlocked, .unlockCancelled, .switchedAway, .lockedAll, .sessionsEnded,
             .remoteLocked: return .access
        case .wrongPIN, .lockedOut, .touchIDRejected, .phoneRejected, .remoteLockRejected: return .failures
        case .photoTaken, .photoFailed: return .photos
        case .phonePairingStarted, .phonePaired, .phonePairingEnded, .phoneRemoved, .remoteHistoryFailed,
             .watchPaired, .watchRemoved: return .devices
        case .alertSent, .alertFailed: return .alerts
        case .pinSet, .pinChanged, .settingChanged, .appProtected, .appUnprotected, .settingsOpened: return .settings
        case .started, .quit, .handedOver, .endedUnexpectedly: return .latch
        case .logOpened, .logExported, .logCleared, .logPruned: return .log
        }
    }

    var severity: Severity {
        switch self {
        case .wrongPIN, .lockedOut, .touchIDRejected, .phoneRejected, .remoteLockRejected, .endedUnexpectedly, .remoteHistoryFailed,
             .logCleared: return .warning
        case .photoTaken, .photoFailed, .alertFailed, .phonePaired, .phoneRemoved, .watchPaired, .watchRemoved, .pinSet, .pinChanged,
             .settingChanged, .appProtected, .appUnprotected, .logExported, .logPruned, .remoteLocked: return .notice
        default: return .info
        }
    }

    var title: String {
        switch self {
        case .promptShown: return "Unlock requested"
        case .unlocked: return "Unlocked"
        case .unlockCancelled: return "Unlock cancelled"
        case .switchedAway: return "Switched away without unlocking"
        case .lockedAll: return "Lock All Now"
        case .sessionsEnded: return "All apps locked"
        case .remoteLocked: return "Locked from iPhone"
        case .remoteLockRejected: return "iPhone lock command rejected"
        case .wrongPIN: return "Wrong PIN"
        case .lockedOut: return "Too many wrong PINs"
        case .touchIDRejected: return "Touch ID rejected"
        case .phoneRejected: return "iPhone approval rejected"
        case .photoTaken: return "Photo taken"
        case .photoFailed: return "Photo not taken"
        case .phonePairingStarted: return "iPhone pairing started"
        case .phonePaired: return "iPhone added"
        case .phonePairingEnded: return "iPhone pairing ended"
        case .phoneRemoved: return "iPhone removed"
        case .watchPaired: return "Apple Watch added"
        case .watchRemoved: return "Apple Watch removed"
        case .remoteHistoryFailed: return "iPhone lock history not saved"
        case .alertSent: return "Alert sent"
        case .alertFailed: return "Alert could not be sent"
        case .pinSet: return "PIN set"
        case .pinChanged: return "PIN changed"
        case .settingChanged: return "Setting changed"
        case .appProtected: return "App added to locked apps"
        case .appUnprotected: return "App removed from locked apps"
        case .settingsOpened: return "Settings opened"
        case .started: return "Latch started"
        case .quit: return "Latch quit"
        case .handedOver: return "Latch replaced by a new copy"
        case .endedUnexpectedly: return "Latch ended unexpectedly"
        case .logOpened: return "Activity log opened"
        case .logExported: return "Activity log exported"
        case .logCleared: return "Activity log cleared"
        case .logPruned: return "Old entries removed"
        }
    }
}

/// One line of the log. Never holds a PIN, or anything typed.
struct LogEvent: Codable, Equatable, Identifiable {
    var seq: Int
    /// ISO 8601 in UTC with milliseconds, kept as text so it hashes exactly.
    var time: String
    /// Text, so an entry from a newer Latch still reads and verifies.
    var kind: String
    /// A bundle identifier, device identifier or setting key.
    var subject: String
    var name: String
    var detail: [String: String]
    /// The previous entry's `mac`.
    var prev: String
    /// Keyed hash of everything above.
    var mac: String

    var id: Int { seq }
    var logKind: LogKind? { LogKind(rawValue: kind) }
    var date: Date { Self.parse(time) ?? .distantPast }
    var title: String { logKind?.title ?? kind }
    var severity: LogKind.Severity { logKind?.severity ?? .info }
    var photo: URL? { detail["photo"].map { URL(fileURLWithPath: $0) } }

    /// Details as one readable line. The photo has its own place.
    var detailText: String {
        detail.filter { $0.key != "photo" && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: ", ")
    }

    var signedData: Data {
        let pairs = detail.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
        return phoneTranscript(
            "latch-log-v1", ([String(seq), time, kind, subject, name, prev] + pairs).map { Data($0.utf8) }
        )
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static func format(_ date: Date) -> String { formatter.string(from: date) }
    static func parse(_ text: String) -> Date? { formatter.date(from: text) }
}
