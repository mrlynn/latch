import LocalAuthentication
import Network
import SwiftUI
import UIKit

@MainActor
final class RemoteModel: ObservableObject {
    enum Pending: Equatable {
        case unlock(UnlockOffer, PairedMac)
        case pair(PairingOffer)
        /// A code from a Mac this iPhone already has, with a watch to add.
        case addWatch(PairingOffer, PairedMac)
    }

    @Published private(set) var macs: [PairedMac] = [] {
        didSet { WatchSync.shared.update(macs) }
    }
    @Published private(set) var pending: Pending?
    @Published private(set) var isBusy = false
    @Published var notice: Notice?

    struct Notice: Equatable {
        var text: String
        var isError: Bool
    }

    init() {
        macs = MacStore.load() ?? []
        // Not sent by didSet during init.
        WatchSync.shared.update(macs)
    }

    // MARK: - Codes

    /// From this app's own scanner, where the user pointed at the code.
    func scanned(_ text: String) {
        guard !isBusy, pending == nil else { return }
        guard let url = URL(string: text) else { return show(error: "That is not a Latch code.") }
        if let offer = PairingOffer(url: url) {
            notice = nil
            if offer.takesWatch, WatchSync.shared.hasWatchApp,
               let mac = macs.first(where: { $0.id == offer.macID && $0.lockKeyBlob != nil }) {
                pending = .addWatch(offer, mac)
            } else {
                pending = .pair(offer)
            }
        } else {
            openUnlock(url)
        }
    }

    /// From outside the app: unlock codes only. A pairing code carries a
    /// secret that should not pass through other apps.
    func opened(_ url: URL) {
        guard !isBusy else { return }
        #if targetEnvironment(simulator)
        // The Simulator has no camera to scan with.
        if let offer = PairingOffer(url: url) { pending = .pair(offer); return }
        #endif
        openUnlock(url)
    }

    private func openUnlock(_ url: URL) {
        guard let offer = UnlockOffer(url: url) else { return show(error: "That is not a Latch code. To add a Mac, scan its code here.") }
        guard let mac = macs.first(where: { $0.id == offer.macID }) else {
            return show(error: "This iPhone is not paired with that Mac.")
        }
        guard offer.isSigned(by: mac.macKey) else {
            return show(error: "That code did not come from \(mac.name).")
        }
        notice = nil
        pending = .unlock(offer, mac)
    }

    func cancel() {
        guard !isBusy else { return }
        pending = nil
    }

    func remove(_ mac: PairedMac) {
        // Read again: the others' command numbers must not go back.
        guard let saved = MacStore.load() else { return show(error: "Could not read the Keychain.") }
        let rest = saved.filter { $0.id != mac.id }
        if MacStore.save(rest) { macs = rest } else { show(error: "Could not change the Keychain.") }
    }

    func confirm() {
        guard let pending, !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false; self.pending = nil }
            do {
                switch pending {
                case .pair(let offer): try await pair(offer)
                case .addWatch(let offer, let mac): try await addWatch(offer, mac)
                case .unlock(let offer, let mac): try await unlock(offer, mac)
                }
            } catch let error as RemoteError {
                show(error: error.text)
            } catch let error as LAError where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
                // Cancelled on purpose; nothing to report.
            } catch is LAError {
                show(error: "Face ID did not recognize you.")
            } catch {
                show(error: "This iPhone's key no longer works. Remove the Mac and add it again.")
            }
        }
    }

    private struct RemoteError: LocalizedError {
        var text: String
        var errorDescription: String? { text }
    }

    // MARK: - Actions

    private func pair(_ offer: PairingOffer) async throws {
        _ = try await authenticate("Add \(offer.macName)")
        guard let saved = MacStore.load() else { throw RemoteError(text: "Could not read the Keychain.") }
        let key: (publicKey: Data, blob: Data)
        let lockKey: (publicKey: Data, blob: Data)?
        do {
            key = try PhoneKey.create()
            lockKey = offer.takesLockKey ? try PhoneKey.createLockKey() : nil
        } catch { throw RemoteError(text: "Set up Face ID and a passcode first.") }
        let mac = PairedMac(id: offer.macID, name: offer.macName, macKey: offer.macKey,
                            phoneID: UUID().uuidString, keyBlob: key.blob, lockKeyBlob: lockKey?.blob)
        let request = offer.request(
            phoneID: mac.phoneID, name: UIDevice.current.name, publicKey: key.publicKey, lockKey: lockKey?.publicKey
        )
        // Saved first: the Mac must never trust a key this phone has lost.
        let updated = saved.filter { $0.id != mac.id } + [mac]
        guard MacStore.save(updated) else { throw RemoteError(text: "Could not save to the Keychain.") }
        do {
            let reply = try await send(.pair(request), to: offer.service)
            guard reply.ok, let tag = reply.mac, offer.acceptsReply(tag, phoneID: mac.phoneID) else {
                throw RemoteError(text: "The Mac did not accept this iPhone. Try a new code.")
            }
        } catch {
            _ = MacStore.save(saved)
            throw error
        }
        macs = updated
        notice = Notice(text: "\(mac.name) added.", isError: false)
    }

    private func addWatch(_ offer: PairingOffer, _ mac: PairedMac) async throws {
        _ = try await authenticate("Add your Apple Watch to \(mac.name)")
        let watch: LockDevice
        do { watch = try await WatchSync.shared.makeWatchKey(for: mac.id) } catch {
            throw RemoteError(text: error.localizedDescription)
        }
        let reply = try await send(.addWatch(offer.request(phoneID: mac.phoneID, watch: watch)), to: offer.service)
        guard reply.ok, let tag = reply.mac, offer.acceptsReply(tag, phoneID: mac.phoneID, watchID: watch.id) else {
            throw RemoteError(text: "The Mac did not accept the watch. Update Latch on the Mac, or try a new code.")
        }
        // Read again: command numbers must not go back.
        guard var saved = MacStore.load(), let index = saved.firstIndex(where: { $0.id == mac.id }) else {
            throw RemoteError(text: "Could not read the Keychain.")
        }
        saved[index].watchID = watch.id
        guard MacStore.save(saved) else { throw RemoteError(text: "Could not save to the Keychain.") }
        macs = saved
        notice = Notice(text: "Your Apple Watch can now lock \(mac.name).", isError: false)
    }

    private func unlock(_ offer: UnlockOffer, _ mac: PairedMac) async throws {
        let context = try await authenticate("Unlock \(offer.appName) on \(mac.name)")
        let signature = try PhoneKey.sign(
            offer.approvalTranscript(phoneID: mac.phoneID), blob: mac.keyBlob, context: context
        )
        let reply = try await send(
            .unlock(UnlockApproval(phoneID: mac.phoneID, signature: signature)), to: offer.service
        )
        guard reply.ok else {
            throw RemoteError(text: "\(mac.name) did not accept it. The code may have expired, or this iPhone was removed.")
        }
        notice = Notice(text: "\(offer.appName) unlocked.", isError: false)
    }

    /// Biometrics only: the iPhone passcode is not accepted.
    private func authenticate(_ reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            throw RemoteError(text: "Face ID is not available right now.")
        }
        try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        return context
    }

    private func send(_ message: PhoneMessage, to service: String) async throws -> PhoneReply {
        let endpoint = NWEndpoint.service(name: service, type: PhoneLink.serviceType, domain: "local.", interface: nil)
        let connection = NWConnection(to: endpoint, using: .phoneLink)
        let reply: PhoneReply? = await withCheckedContinuation { continuation in
            // Everything below runs on the main queue, so this is not a race.
            var isDone = false
            let finish: (PhoneReply?) -> Void = { reply in
                guard !isDone else { return }
                isDone = true
                connection.cancel()
                continuation.resume(returning: reply)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.sendMessage(message) { if $0 != nil { finish(nil) } }
                    connection.receiveMessage(PhoneReply.self, then: finish)
                case .failed: finish(nil)
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish(nil) }
        }
        guard let reply else {
            throw RemoteError(text: "Could not reach the Mac. The code may have expired. Use the same Wi-Fi, and allow Latch Remote in Settings > Privacy & Security > Local Network.")
        }
        return reply
    }

    private func show(error: String) { notice = Notice(text: error, isError: true) }
}
