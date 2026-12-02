import AppKit
import CoreImage
import Foundation

/// Runs one QR code at a time: makes it, listens for the answer, expires it.
/// Main thread only.
final class PhoneUnlock {
    enum Failure { case expired, network }

    private static let unlockLifetime: TimeInterval = 60
    private static let pairingLifetime: TimeInterval = 120

    private let server = PhoneServer()
    private var run = 0

    /// Returns the code to show, or nil if it cannot be made.
    func beginUnlock(
        appID: String, appName: String, onApproved: @escaping (PairedPhone) -> Void, onFailure: @escaping (Failure) -> Void
    ) -> NSImage? {
        guard let identity = PhoneStore.identity(),
              let offer = try? UnlockOffer(
                service: PhoneLink.randomServiceName(), macID: identity.macID,
                appID: appID, appName: appName, key: identity.key
              ) else { return nil }
        return begin(offer.service, offer.url, Self.unlockLifetime, onFailure: onFailure) { message in
            guard case .unlock(let approval) = message,
                  let phone = offer.accepts(approval, from: PhoneStore.phones()) else {
                ActivityLog.record(.phoneRejected, subject: appID, name: appName)
                return nil
            }
            // After the reply is on its way.
            DispatchQueue.main.async { onApproved(phone) }
            return PhoneReply(ok: true)
        }
    }

    /// Adds a phone, or a watch through a phone already paired.
    func beginPairing(
        onPaired: @escaping () -> Void, onFailure: @escaping (Failure) -> Void
    ) -> NSImage? {
        guard let identity = PhoneStore.identity() else { return nil }
        let offer = PairingOffer(
            service: PhoneLink.randomServiceName(), secret: PhoneLink.randomBytes(32), macID: identity.macID,
            macName: Host.current().localizedName ?? "Mac", macKey: identity.key.publicKey.x963Representation
        )
        return begin(offer.service, offer.url, Self.pairingLifetime, onFailure: onFailure) { message in
            switch message {
            case .pair(let request) where offer.accepts(request):
                let phone = PairedPhone(
                    id: request.phoneID, name: String(request.name.prefix(60)), publicKey: request.publicKey,
                    lockKey: request.lockKey
                )
                guard PhoneStore.add(phone) else { return nil }
                ActivityLog.record(.phonePaired, subject: phone.id, name: phone.name)
                DispatchQueue.main.async { onPaired() }
                return PhoneReply(ok: true, mac: offer.reply(to: request))
            case .addWatch(let request) where offer.accepts(request, from: PhoneStore.phones()):
                let watch = PairedWatch(
                    id: request.watch.id, name: String(request.watch.name.prefix(60)), phoneID: request.phoneID,
                    lockKey: request.watch.lockKey
                )
                guard PhoneStore.add(watch) else { return nil }
                ActivityLog.record(.watchPaired, subject: watch.id, name: watch.name)
                DispatchQueue.main.async { onPaired() }
                return PhoneReply(ok: true, mac: offer.reply(to: request))
            default:
                ActivityLog.record(.phoneRejected, name: "Pairing")
                return nil
            }
        }
    }

    func cancel() {
        run += 1
        server.stop()
    }

    private func begin(
        _ service: String, _ url: URL?, _ lifetime: TimeInterval,
        onFailure: @escaping (Failure) -> Void, accept: @escaping (PhoneMessage) -> PhoneReply?
    ) -> NSImage? {
        cancel()
        guard let url, let image = Self.qrCode(url.absoluteString) else { return nil }
        let current = run
        // The timer below does not run during sleep; this clock does.
        var window = OneTimeWindow(.seconds(Int(lifetime)))
        server.start(service: service, handle: { [weak self] message in
            guard let self, self.run == current, window.isOpen(), let reply = accept(message) else {
                return PhoneReply(ok: false)
            }
            window.close()
            return reply
        }, onFailure: { [weak self] in
            guard let self, self.run == current else { return }
            self.cancel()
            onFailure(.network)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak self] in
            guard let self, self.run == current else { return }
            self.cancel()
            onFailure(.expired)
        }
        return image
    }

    static func qrCode(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage else { return nil }
        // Scanners want a white margin; Core Image leaves only one module.
        let frame = code.extent.insetBy(dx: -3, dy: -3)
        let output = code.composited(over: CIImage(color: .white).cropped(to: frame))
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
