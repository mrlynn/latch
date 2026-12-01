import CryptoKit
import Foundation

// What the Mac and the iPhone app say to each other. Compiled into both.
//
// Pairing: the Mac shows a QR code holding a one-time secret and its public
// key. The phone answers with its own public key, authenticated with the
// secret, so nothing on the network can swap keys.
//
// Unlocking: the Mac shows a QR code holding a fresh nonce, signed so that it
// cannot be forged or name a different app. The phone signs the nonce with a
// key that needs Face ID. Nothing sent over the network is secret.

/// Fields joined with their lengths, so no two field lists encode the same,
/// under a label, so a signature for one purpose is no use for another.
func phoneTranscript(_ label: String, _ fields: [Data]) -> Data {
    var out = Data()
    for field in [Data(label.utf8)] + fields {
        withUnsafeBytes(of: UInt32(field.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(field)
    }
    return out
}

private extension String { var bytes: Data { Data(utf8) } }

enum PhoneLink {
    static let serviceType = "_latchunlock._tcp"
    static let scheme = "latchunlock"

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// A Bonjour name that says nothing about whose Mac it is.
    static func randomServiceName() -> String {
        randomBytes(8).map { String(format: "%02x", $0) }.joined()
    }

    static func url<T: Encodable>(_ host: String, _ value: T) -> URL? {
        guard let json = try? JSONEncoder().encode(value) else { return nil }
        let text = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "\(scheme)://\(host)/\(text)")
    }

    static func decode<T: Decodable>(_ type: T.Type, host: String, from url: URL) -> T? {
        guard url.scheme == scheme, url.host == host else { return nil }
        var text = url.lastPathComponent
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

// MARK: - Pairing

struct PairingOffer: Codable, Equatable {
    var service: String
    var secret: Data
    var macID: String
    var macName: String
    var macKey: Data
    /// 2 takes a lock key too. Missing from older Macs.
    var version: Int? = 2
    var takesLockKey: Bool { (version ?? 1) >= 2 }

    var url: URL? { PhoneLink.url("pair", self) }
    init?(url: URL) {
        guard let offer = PhoneLink.decode(Self.self, host: "pair", from: url) else { return nil }
        self = offer
    }
    init(service: String, secret: Data, macID: String, macName: String, macKey: Data) {
        (self.service, self.secret, self.macID) = (service, secret, macID)
        (self.macName, self.macKey) = (macName, macKey)
    }

    func request(phoneID: String, name: String, publicKey: Data, lockKey: Data? = nil) -> PairRequest {
        PairRequest(phoneID: phoneID, name: name, publicKey: publicKey, lockKey: lockKey,
                    mac: tag(requestTranscript(phoneID, name, publicKey, lockKey)))
    }

    func accepts(_ request: PairRequest) -> Bool {
        isValid(request.mac, requestTranscript(request.phoneID, request.name, request.publicKey, request.lockKey))
            && isKey(request.publicKey)
            // The same key for both would let the lock key unlock.
            && request.lockKey.map { isKey($0) && $0 != request.publicKey } ?? true
    }

    func reply(to request: PairRequest) -> Data { tag(replyTranscript(request.phoneID)) }

    func acceptsReply(_ mac: Data, phoneID: String) -> Bool { isValid(mac, replyTranscript(phoneID)) }

    private func requestTranscript(_ phoneID: String, _ name: String, _ key: Data, _ lockKey: Data?) -> Data {
        let fields = [macID.bytes, macKey, phoneID.bytes, name.bytes, key]
        guard let lockKey else { return phoneTranscript("latch-pair-request-v1", fields) }
        return phoneTranscript("latch-pair-request-v2", fields + [lockKey])
    }
    private func isKey(_ data: Data) -> Bool {
        (try? P256.Signing.PublicKey(x963Representation: data)) != nil
    }
    private func replyTranscript(_ phoneID: String) -> Data {
        phoneTranscript("latch-pair-reply-v1", [macID.bytes, phoneID.bytes])
    }
    private func tag(_ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: secret)))
    }
    private func isValid(_ mac: Data, _ data: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: data, using: SymmetricKey(data: secret))
    }
}

struct PairRequest: Codable, Equatable {
    var phoneID: String
    var name: String
    var publicKey: Data
    var lockKey: Data?
    var mac: Data
}

/// A phone the Mac accepts approvals from.
struct PairedPhone: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var publicKey: Data
    /// Accepted for locking only. Missing for phones added before Latch had it.
    var lockKey: Data?
}

// MARK: - Unlocking

struct UnlockOffer: Codable, Equatable {
    var service: String
    var nonce: Data
    var macID: String
    var appID: String
    var appName: String
    var signature = Data()

    var url: URL? { PhoneLink.url("unlock", self) }
    init?(url: URL) {
        guard let offer = PhoneLink.decode(Self.self, host: "unlock", from: url) else { return nil }
        self = offer
    }
    init(service: String, macID: String, appID: String, appName: String, key: P256.Signing.PrivateKey) throws {
        (self.service, self.macID, self.appID, self.appName) = (service, macID, appID, appName)
        nonce = PhoneLink.randomBytes(32)
        signature = try key.signature(for: transcript).rawRepresentation
    }

    /// Really from the Mac with this key, and unaltered.
    func isSigned(by macKey: Data) -> Bool {
        Self.verify(signature, transcript, key: macKey)
    }

    /// What the phone signs after Face ID.
    func approvalTranscript(phoneID: String) -> Data {
        phoneTranscript("latch-unlock-approve-v1",
                        [macID.bytes, phoneID.bytes, service.bytes, nonce, appID.bytes])
    }

    func accepts(_ approval: UnlockApproval, from phones: [PairedPhone]) -> PairedPhone? {
        phones.first {
            $0.id == approval.phoneID
                && Self.verify(approval.signature, approvalTranscript(phoneID: $0.id), key: $0.publicKey)
        }
    }

    private var transcript: Data {
        phoneTranscript("latch-unlock-offer-v1",
                        [macID.bytes, service.bytes, nonce, appID.bytes, appName.bytes])
    }
    private static func verify(_ signature: Data, _ data: Data, key: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: key),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(signature, for: data)
    }
}

struct UnlockApproval: Codable, Equatable {
    var phoneID: String
    var signature: Data
}

// MARK: - Wire

enum PhoneMessage: Codable, Equatable {
    case pair(PairRequest)
    case unlock(UnlockApproval)
}

struct PhoneReply: Codable, Equatable {
    var ok: Bool
    /// Proves a pairing reply came from the Mac that showed the code.
    var mac: Data?
}

/// Accepts the right answer once, within the time limit.
struct OneTimeWindow {
    private let deadline: ContinuousClock.Instant
    private var used = false

    init(_ duration: Duration, now: ContinuousClock.Instant = .now) { deadline = now + duration }

    func isOpen(now: ContinuousClock.Instant = .now) -> Bool { !used && now < deadline }
    mutating func close() { used = true }
}
