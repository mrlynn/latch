import CryptoKit
import XCTest
@testable import Latch

/// Adding an Apple Watch through a paired iPhone, and what the Mac then lets it do.
final class WatchPairingTests: XCTestCase {
    private let macKey = P256.Signing.PrivateKey()
    private let unlockKey = P256.Signing.PrivateKey()
    private let phoneLockKey = P256.Signing.PrivateKey()
    private let watchKey = P256.Signing.PrivateKey()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private lazy var phone = PairedPhone(
        id: "phone", name: "iPhone", publicKey: unlockKey.publicKey.x963Representation,
        lockKey: phoneLockKey.publicKey.x963Representation
    )
    private lazy var watch = LockDevice(id: "watch", name: "Apple Watch", lockKey: watchKey.publicKey.x963Representation)
    private lazy var paired = PairedWatch(id: "watch", name: "Apple Watch", phoneID: "phone", lockKey: watch.lockKey)

    private func pairing(version: Int? = 3) -> PairingOffer {
        var offer = PairingOffer(service: "svc", secret: PhoneLink.randomBytes(32), macID: "mac", macName: "Mac",
                                 macKey: macKey.publicKey.x963Representation)
        offer.version = version
        return offer
    }

    private func command(
        _ sequence: Int64, from id: String, key: P256.Signing.PrivateKey, name: String = ""
    ) throws -> RemoteCommand {
        var command = RemoteCommand(id: "c\(id)\(sequence)\(name)", macID: "mac", phoneID: id, sequence: sequence,
                                    issued: 0, action: RemoteCommand.lockAll, appID: "")
        command.signature = try key.signature(for: command.transcript).rawRepresentation
        return command
    }

    // MARK: - The request

    func testWatchAddedThroughPairedPhoneWithTheSecret() {
        let offer = pairing()
        XCTAssertTrue(offer.accepts(offer.request(phoneID: "phone", watch: watch), from: [phone]))
        XCTAssertFalse(offer.accepts(pairing().request(phoneID: "phone", watch: watch), from: [phone]),
                       "tagged with another code's secret")
    }

    func testOnlyThroughAPhoneThatCanAlreadyLock() {
        let offer = pairing()
        let request = offer.request(phoneID: "phone", watch: watch)
        XCTAssertFalse(offer.accepts(request, from: []), "phone not paired")
        var old = phone
        old.lockKey = nil
        XCTAssertFalse(offer.accepts(request, from: [old]), "phone added before it had a lock key")
        XCTAssertFalse(offer.accepts(offer.request(phoneID: "other", watch: watch), from: [phone]))
    }

    func testAlteredRequestIsRefused() {
        let offer = pairing()
        let original = offer.request(phoneID: "phone", watch: watch)
        var swapped = original
        swapped.watch.lockKey = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertFalse(offer.accepts(swapped, from: [phone]), "key swapped on the way")
        var renamed = original
        renamed.watch.id = "phone2"
        XCTAssertFalse(offer.accepts(renamed, from: [phone]))
        var moved = original
        moved.phoneID = "other"
        XCTAssertFalse(offer.accepts(moved, from: [phone, PairedPhone(id: "other", name: "x", publicKey: phone.publicKey, lockKey: phone.lockKey)]))
    }

    func testWatchKeyMustBeNewAndAKey() {
        let offer = pairing()
        func adding(_ key: Data, id: String = "watch") -> AddWatchRequest {
            offer.request(phoneID: "phone", watch: LockDevice(id: id, name: "W", lockKey: key))
        }
        XCTAssertFalse(offer.accepts(adding(phone.publicKey), from: [phone]), "the phone's unlock key")
        XCTAssertFalse(offer.accepts(adding(phone.lockKey!), from: [phone]), "the phone's lock key")
        XCTAssertFalse(offer.accepts(adding(Data("junk".utf8)), from: [phone]))
        XCTAssertFalse(offer.accepts(adding(watch.lockKey, id: "phone"), from: [phone]), "a phone's ID")
        XCTAssertFalse(offer.accepts(adding(watch.lockKey, id: ""), from: [phone]))
    }

    func testReplyNamesPhoneAndWatch() {
        let offer = pairing()
        let request = offer.request(phoneID: "phone", watch: watch)
        let reply = offer.reply(to: request)
        XCTAssertTrue(offer.acceptsReply(reply, phoneID: "phone", watchID: "watch"))
        XCTAssertFalse(offer.acceptsReply(reply, phoneID: "phone", watchID: "other"))
        XCTAssertFalse(offer.acceptsReply(offer.reply(to: offer.request(phoneID: "phone", name: "iPhone", publicKey: phone.publicKey)),
                                          phoneID: "phone", watchID: "watch"), "a phone pairing reply")
        XCTAssertFalse(pairing().acceptsReply(reply, phoneID: "phone", watchID: "watch"))
    }

    func testOnlyNewerMacsSayTheyTakeAWatch() {
        XCTAssertTrue(pairing().takesWatch)
        XCTAssertFalse(pairing(version: 2).takesWatch)
        XCTAssertFalse(pairing(version: nil).takesWatch)
        XCTAssertTrue(pairing(version: 2).takesLockKey)
    }

    func testMessageRoundTrips() throws {
        let offer = pairing()
        let message = PhoneMessage.addWatch(offer.request(phoneID: "phone", watch: watch))
        XCTAssertEqual(try JSONDecoder().decode(PhoneMessage.self, from: JSONEncoder().encode(message)), message)
    }

    // MARK: - On the Mac afterwards

    func testWatchCanNeverUnlock() throws {
        let offer = try UnlockOffer(service: "svc", macID: "mac", appID: "app", appName: "App", key: macKey)
        let signature = try watchKey.signature(for: offer.approvalTranscript(phoneID: "watch")).rawRepresentation
        let signers = PhoneStore.lockSigners(phones: [phone], watches: [paired])
        XCTAssertNil(offer.accepts(UnlockApproval(phoneID: "watch", signature: signature), from: signers))
        XCTAssertTrue(paired.lockSigner.publicKey.isEmpty)
    }

    func testWatchLocksWithItsOwnNumbers() throws {
        var history = RemoteHistory()
        let signers = PhoneStore.lockSigners(phones: [phone], watches: [paired])
        func judge(_ command: RemoteCommand) -> RemoteHistory.Verdict {
            history.judge(command, created: now, now: now, macID: "mac", phones: signers)
        }
        XCTAssertEqual(judge(try command(5, from: "phone", key: phoneLockKey)), .run(phone))
        XCTAssertEqual(judge(try command(1, from: "watch", key: watchKey)), .run(paired.lockSigner),
                       "the phone's higher number does not hold the watch back")
        XCTAssertEqual(judge(try command(1, from: "watch", key: watchKey)), .repeated)
        XCTAssertEqual(judge(try command(1, from: "watch", key: watchKey, name: "again")), .stale)
        XCTAssertEqual(judge(try command(6, from: "phone", key: phoneLockKey)), .run(phone))
        XCTAssertEqual(judge(try command(2, from: "watch", key: phoneLockKey)), .forged, "the phone's key for the watch")
        XCTAssertEqual(judge(try command(7, from: "phone", key: watchKey)), .forged, "the watch's key for the phone")
    }

    func testWatchStopsWithItsPhone() {
        XCTAssertEqual(PhoneStore.lockSigners(phones: [phone], watches: [paired]).map(\.id), ["phone", "watch"])
        XCTAssertEqual(PhoneStore.lockSigners(phones: [], watches: [paired]), [], "phone removed")
        var old = phone
        old.lockKey = nil
        XCTAssertEqual(PhoneStore.lockSigners(phones: [old], watches: [paired]).map(\.id), ["watch"],
                       "a phone without a lock key still vouches for its watch")
    }
}
