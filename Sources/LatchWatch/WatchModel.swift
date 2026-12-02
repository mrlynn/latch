import CloudKit
import SwiftUI
import WatchConnectivity

/// The Macs the iPhone is paired with, and each one's list of protected apps
/// from iCloud. Shows only lists the Mac signed. Locks nothing yet.
@MainActor
final class WatchModel: NSObject, ObservableObject {
    @Published private(set) var macs: [WatchMac] = []
    @Published private(set) var statuses: [String: RemoteStatus] = [:]
    /// Why the last check of a Mac failed, if it did.
    @Published private(set) var problems: [String: String] = [:]
    @Published private(set) var hasHeardFromPhone = false
    /// Macs this watch holds a lock key for, by Mac ID: the watch's ID there.
    @Published private(set) var keyIDs: [String: String] = [:]

    private static let storeKey = "macs"
    private static let requestTimeout: TimeInterval = 5
    // Created on first use: CloudKit stops an app not signed for iCloud.
    private lazy var container = CKContainer(identifier: AlertCloud.containerID)

    override init() {
        super.init()
        if UserDefaults.standard.data(forKey: Self.storeKey) != nil {
            macs = Self.savedMacs()
            hasHeardFromPhone = true
        }
        loadKeys()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    static func savedMacs() -> [WatchMac] {
        UserDefaults.standard.data(forKey: storeKey)
            .flatMap { try? JSONDecoder().decode([WatchMac].self, from: $0) } ?? []
    }

    /// Whether the Mac accepted this watch's current key for it.
    func canLock(_ mac: WatchMac) -> Bool {
        mac.watchID != nil && keyIDs[mac.id] == mac.watchID
    }

    private func loadKeys() {
        keyIDs = (WatchKeys.load() ?? [:]).mapValues(\.watchID)
    }

    func refresh(_ mac: WatchMac) async {
        do {
            let record = try await container.privateCloudDatabase.configuredWith(
                configuration: RemoteCloud.impatient(Self.requestTimeout)
            ) { try await $0.record(for: RemoteCloud.statusID(mac.id)) }
            problems[mac.id] = nil
            guard let status = RemoteCloud.status(record),
                  status.replaces(statuses[mac.id], macID: mac.id, macKey: mac.macKey) else { return }
            statuses[mac.id] = status
        } catch let error as CKError where error.code == .unknownItem {
            problems[mac.id] = nil
            statuses[mac.id] = nil
        } catch let error as CKError where error.code == .notAuthenticated {
            problems[mac.id] = "Sign in to iCloud on this watch, with the iPhone's account."
        } catch {
            problems[mac.id] = "Could not reach iCloud."
        }
    }

    private func received(_ context: [String: Any]) {
        guard let macs = WatchLink.macs(from: context) else { return }
        hasHeardFromPhone = true
        self.macs = macs
        statuses = statuses.filter { id, _ in macs.contains { $0.id == id } }
        if let data = try? JSONEncoder().encode(macs) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        let context = session.receivedApplicationContext
        Task { @MainActor in self.received(context) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        Task { @MainActor in self.received(context) }
    }

    /// The phone asks for a lock key while adding this watch to a Mac.
    nonisolated func session(
        _ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard message[WatchLink.requestKey] as? String == WatchLink.lockKeyRequest,
              let macID = message[WatchLink.macIDKey] as? String else { return replyHandler([:]) }
        Task { @MainActor in
            guard let device = try? WatchKeys.make(for: macID),
                  let data = try? JSONEncoder().encode(device) else { return replyHandler([:]) }
            self.loadKeys()
            replyHandler([WatchLink.deviceKey: data])
        }
    }
}
