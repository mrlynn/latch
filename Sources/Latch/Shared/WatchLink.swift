import Foundation

// What the iPhone tells its Apple Watch about paired Macs. Compiled into the
// Mac (for tests), the phone and the watch.
//
// Only what the Mac shows anyone who pairs: its ID, name and public key. The
// watch needs the key to check that a status really came from that Mac.

/// A Mac, as the watch knows it.
struct WatchMac: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var macKey: Data
    /// The watch's ID on that Mac, once the Mac has accepted its lock key.
    var watchID: String?
}

enum WatchLink {
    private static let macsKey = "macs", versionKey = "version"
    static let version = 1

    /// The phone asks the watch to make a lock key for a Mac, with
    /// `WCSession.sendMessage`. The answer is a `LockDevice`.
    static let requestKey = "request", lockKeyRequest = "lockKey", macIDKey = "macID", deviceKey = "device"

    /// For `WCSession.updateApplicationContext`, which keeps only the newest.
    static func context(_ macs: [WatchMac]) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(macs) else { return [:] }
        return [macsKey: data, versionKey: version]
    }

    /// nil if the context says nothing about Macs, which must not look like
    /// "none": an empty context arrives before the phone has sent one.
    static func macs(from context: [String: Any]) -> [WatchMac]? {
        guard let data = context[macsKey] as? Data else { return nil }
        return try? JSONDecoder().decode([WatchMac].self, from: data)
    }
}

extension RemoteStatus {
    /// Whether to show this in place of `current`: from that Mac, signed by
    /// it, and not older. An old one put back must not replace a newer one.
    func replaces(_ current: RemoteStatus?, macID: String, macKey: Data) -> Bool {
        isFrom(macID: macID, macKey: macKey) && issued >= current?.issued ?? 0
    }

    /// Exposed apps first, then by name.
    var sortedApps: [App] {
        apps.sorted {
            $0.isExposed != $1.isExposed ? $0.isExposed
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
