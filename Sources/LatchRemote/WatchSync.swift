import Foundation
import WatchConnectivity

/// Talks to the Apple Watch app. Tells it which Macs this iPhone is paired
/// with: their IDs, names and public keys, and the watch's ID on each Mac
/// that accepted it. The watch reads each Mac's status from iCloud and checks
/// it came from that Mac.
@MainActor
final class WatchSync: NSObject {
    static let shared = WatchSync()

    struct Problem: LocalizedError {
        var errorDescription: String?
    }

    private var latest: [WatchMac]?
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    /// Whether there is a watch with Latch on it to add.
    var hasWatchApp: Bool {
        guard let session, session.activationState == .activated else { return false }
        return session.isPaired && session.isWatchAppInstalled
    }

    func update(_ macs: [PairedMac]) {
        latest = macs.map { WatchMac(id: $0.id, name: $0.name, macKey: $0.macKey, watchID: $0.watchID) }
        guard let session else { return }
        if session.activationState == .activated {
            send()
        } else if session.delegate == nil {
            session.delegate = self
            session.activate()
        }
    }

    /// Asks the watch to make a lock key for this Mac. The watch keeps the
    /// key; only its public half comes back.
    func makeWatchKey(for macID: String) async throws -> LockDevice {
        guard let session, hasWatchApp else { throw Problem(errorDescription: "Install Latch on your Apple Watch first.") }
        guard session.isReachable else {
            throw Problem(errorDescription: "Open Latch on your Apple Watch, keep it awake, and try again.")
        }
        let message: [String: Any] = [WatchLink.requestKey: WatchLink.lockKeyRequest, WatchLink.macIDKey: macID]
        let reply: [String: Any] = try await withCheckedThrowingContinuation { continuation in
            session.sendMessage(message, replyHandler: { continuation.resume(returning: $0) },
                                errorHandler: { continuation.resume(throwing: $0) })
        }
        guard let data = reply[WatchLink.deviceKey] as? Data,
              let device = try? JSONDecoder().decode(LockDevice.self, from: data) else {
            throw Problem(errorDescription: "Your Apple Watch could not make a key. Update Latch on it.")
        }
        return device
    }

    private func send() {
        guard let session, let latest, hasWatchApp else { return }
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
