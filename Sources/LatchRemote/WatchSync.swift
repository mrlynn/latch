import Foundation
import WatchConnectivity

/// Tells the Apple Watch app which Macs this iPhone is paired with. Only
/// their IDs, names and public keys: the watch reads each Mac's status from
/// iCloud and checks it came from that Mac.
@MainActor
final class WatchSync: NSObject {
    static let shared = WatchSync()

    private var latest: [WatchMac]?
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func update(_ macs: [PairedMac]) {
        latest = macs.map { WatchMac(id: $0.id, name: $0.name, macKey: $0.macKey) }
        guard let session else { return }
        if session.activationState == .activated {
            send()
        } else if session.delegate == nil {
            session.delegate = self
            session.activate()
        }
    }

    private func send() {
        guard let session, let latest, session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        // Kept by the system and delivered when the watch app next runs.
        try? session.updateApplicationContext(WatchLink.context(latest))
    }
}

extension WatchSync: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor in self.send() }
    }

    /// The watch app was installed, or another watch was chosen.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.send() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Switching watches: activate again for the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
