import CloudKit
import CryptoKit
import Foundation

// Locking the Mac from the iPhone, through the user's private iCloud database.
// Compiled into both apps.
//
// The phone signs a command with a key the Mac accepts for nothing else. The
// Mac signs its reply, so the phone only says "Locked" when the Mac did.

private extension String { var bytes: Data { Data(utf8) } }

private func bytes(_ value: Int64) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

private func isValid(_ signature: Data, _ data: Data, key: Data) -> Bool {
    guard let key = try? P256.Signing.PublicKey(x963Representation: key),
          let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
    return key.isValidSignature(signature, for: data)
}

struct RemoteCommand: Codable, Equatable {
    static let lockAll = "lockAll", lockApp = "lockApp"

    var id: String
    var macID: String
    var phoneID: String
    /// Counts up for each phone, so an old command cannot be played again.
    var sequence: Int64
    /// Milliseconds since 1970. For the record only; expiry uses iCloud's time.
    var issued: Int64
    /// Text, so one from a newer phone still verifies and can be answered.
    var action: String
    /// Empty for every app.
    var appID: String
    var isKnown: Bool {
        action == Self.lockAll && appID.isEmpty || action == Self.lockApp && !appID.isEmpty
    }
    var signature = Data()

    var transcript: Data {
        phoneTranscript("latch-remote-lock-v1", [
            macID.bytes, phoneID.bytes, id.bytes, bytes(sequence), bytes(issued), action.bytes, appID.bytes
        ])
    }

    /// The paired phone that signed this, if one did.
    func sender(among phones: [PairedPhone]) -> PairedPhone? {
        phones.first { phone in
            guard phone.id == phoneID, let key = phone.lockKey else { return false }
            return isValid(signature, transcript, key: key)
        }
    }
}

struct RemoteReply: Codable, Equatable {
    enum Result: String, Codable {
        case locked, alreadyLocked, noPIN, notProtected, expired, unsupported, rejected
    }

    var commandID: String
    var macID: String
    var phoneID: String
    var result: Result
    var issued: Int64
    var signature = Data()

    init(to command: RemoteCommand, _ result: Result, date: Date, key: P256.Signing.PrivateKey) throws {
        (commandID, macID, phoneID) = (command.id, command.macID, command.phoneID)
        self.result = result
        issued = Int64(date.timeIntervalSince1970 * 1000)
        signature = try key.signature(for: transcript).rawRepresentation
    }

    func answers(_ command: RemoteCommand, macKey: Data) -> Bool {
        commandID == command.id && macID == command.macID && phoneID == command.phoneID
            && isValid(signature, transcript, key: macKey)
    }

    private var transcript: Data {
        phoneTranscript("latch-remote-reply-v1", [
            macID.bytes, phoneID.bytes, commandID.bytes, result.rawValue.bytes, bytes(issued)
        ])
    }
}

/// The Mac's protected apps, as they were at `issued`, for the phone to show.
struct RemoteStatus: Codable, Equatable {
    struct App: Codable, Equatable, Identifiable {
        /// A bundle identifier.
        var id: String
        var name: String
        /// Could be seen or opened without unlocking.
        var isExposed: Bool
    }

    var macID: String
    var issued: Int64
    var apps: [App]
    var signature = Data()

    init(macID: String, apps: [App], date: Date, key: P256.Signing.PrivateKey) throws {
        (self.macID, self.apps) = (macID, apps)
        issued = Int64(date.timeIntervalSince1970 * 1000)
        signature = try key.signature(for: transcript).rawRepresentation
    }

    var date: Date { Date(timeIntervalSince1970: Double(issued) / 1000) }

    func isFrom(macID: String, macKey: Data) -> Bool {
        self.macID == macID && isValid(signature, transcript, key: macKey)
    }

    private var transcript: Data {
        phoneTranscript("latch-remote-status-v1", [macID.bytes, bytes(issued)] + apps.flatMap {
            [$0.id.bytes, $0.name.bytes, ($0.isExposed ? "1" : "0").bytes]
        })
    }
}

/// The newest command run for each phone.
struct RemoteHistory: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var sequence: Int64
        var commandID: String
    }

    /// Late commands still lock, since cutting the network should only delay
    /// a lock. Not forever: a day-old one would only be a nuisance.
    static let lifetime: TimeInterval = 24 * 60 * 60

    enum Verdict: Equatable {
        case run(PairedPhone)
        /// The newest one again: its reply may not have arrived.
        case repeated
        case stale, expired, unsupported, forged
        /// For another of the user's Macs, so not to be touched.
        case notMine
    }

    var last: [String: Entry] = [:]

    /// `created` is when iCloud got the command.
    mutating func judge(
        _ command: RemoteCommand, created: Date, now: Date = Date(), macID: String, phones: [PairedPhone]
    ) -> Verdict {
        guard command.macID == macID else { return .notMine }
        guard let phone = command.sender(among: phones) else { return .forged }
        if let newest = last[phone.id] {
            if newest == Entry(sequence: command.sequence, commandID: command.id) { return .repeated }
            guard command.sequence > newest.sequence else { return .stale }
        }
        last[phone.id] = Entry(sequence: command.sequence, commandID: command.id)
        guard now.timeIntervalSince(created) < Self.lifetime else { return .expired }
        guard command.isKnown else { return .unsupported }
        return .run(phone)
    }

    /// Never goes back, whichever copy is newer.
    mutating func merge(_ other: RemoteHistory) {
        last.merge(other.last) { $0.sequence >= $1.sequence ? $0 : $1 }
    }
}

// MARK: - iCloud

enum RemoteCloud {
    static let zoneID = CKRecordZone.ID(zoneName: "Remote", ownerName: CKCurrentUserDefaultName)
    static let commandType = "RemoteCommand", replyType = "RemoteReply", statusType = "RemoteStatus"

    static func commandID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "command-\(id)", zoneID: zoneID) }
    static func replyID(_ id: String) -> CKRecord.ID { CKRecord.ID(recordName: "reply-\(id)", zoneID: zoneID) }

    /// One for each Mac, replaced each time.
    static func statusID(_ macID: String) -> CKRecord.ID { CKRecord.ID(recordName: "status-\(macID)", zoneID: zoneID) }

    static func record(_ command: RemoteCommand) throws -> CKRecord {
        try record(command, commandType, commandID(command.id))
    }
    static func record(_ reply: RemoteReply) throws -> CKRecord {
        try record(reply, replyType, replyID(reply.commandID))
    }
    static func record(_ status: RemoteStatus) throws -> CKRecord {
        try record(status, statusType, statusID(status.macID))
    }
    static func status(_ record: CKRecord) -> RemoteStatus? { decode(record, statusType) }
    static func command(_ record: CKRecord) -> RemoteCommand? { decode(record, commandType) }
    static func reply(_ record: CKRecord) -> RemoteReply? { decode(record, replyType) }

    private static func record<T: Encodable>(_ value: T, _ type: String, _ id: CKRecord.ID) throws -> CKRecord {
        let record = CKRecord(recordType: type, recordID: id)
        record.encryptedValues["payload"] = try JSONEncoder().encode(value)
        return record
    }
    private static func decode<T: Decodable>(_ record: CKRecord, _ type: String) -> T? {
        guard record.recordType == type, let data = record.encryptedValues["payload"] as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// One slow request must not hold up the next try.
    static func impatient(_ seconds: TimeInterval) -> CKOperation.Configuration {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        return configuration
    }
}
