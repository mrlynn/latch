import CloudKit
import CryptoKit
import XCTest
@testable import Latch

final class RemoteCommandTests: XCTestCase {
    private let macKey = P256.Signing.PrivateKey()
    private let unlockKey = P256.Signing.PrivateKey()
    private let lockKey = P256.Signing.PrivateKey()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var phone = PairedPhone(
        id: "phone", name: "iPhone", publicKey: unlockKey.publicKey.x963Representation,
        lockKey: lockKey.publicKey.x963Representation
    )
    private var history = RemoteHistory()

    private func command(
        _ sequence: Int64 = 1, mac: String = "mac", action: String = RemoteCommand.lockAll,
        key: P256.Signing.PrivateKey? = nil
    ) throws -> RemoteCommand {
        var command = RemoteCommand(id: "id\(sequence)", macID: mac, phoneID: "phone", sequence: sequence,
                                    issued: 0, action: action, appID: "")
        command.signature = try (key ?? lockKey).signature(for: command.transcript).rawRepresentation
        return command
    }

    private func judge(
        _ command: RemoteCommand, age: TimeInterval = 0, phones: [PairedPhone]? = nil
    ) -> RemoteHistory.Verdict {
        history.judge(command, created: now.addingTimeInterval(-age), now: now, macID: "mac", phones: phones ?? [phone])
    }

    func testRunsACommandFromAPairedPhone() throws {
        XCTAssertEqual(judge(try command()), .run(phone))
    }

    func testRejectsForgedOrAltered() throws {
        XCTAssertEqual(judge(try command(key: .init())), .forged)
        let changes: [(inout RemoteCommand) -> Void] = [
            { $0.id = "x" }, { $0.sequence = 9 }, { $0.issued = 9 }, { $0.action = "x" }, { $0.appID = "x" },
            { $0.phoneID = "x" }, { $0.signature = Data() }
        ]
        for change in changes {
            var altered = try command()
            change(&altered)
            XCTAssertEqual(judge(altered), .forged)
        }
        XCTAssertEqual(history, RemoteHistory(), "a forged command must not use up a number")
    }

    func testRejectsRemovedPhoneOrOneWithoutALockKey() throws {
        XCTAssertEqual(judge(try command(), phones: []), .forged)
        var old = phone
        old.lockKey = nil
        XCTAssertEqual(judge(try command(), phones: [old]), .forged)
    }

    func testLeavesOtherMacsCommandsAlone() throws {
        XCTAssertEqual(judge(try command(mac: "other")), .notMine)
        XCTAssertEqual(history, RemoteHistory())
    }

    func testDoesNotRunTwiceOrGoBack() throws {
        XCTAssertEqual(judge(try command(2)), .run(phone))
        XCTAssertEqual(judge(try command(2)), .repeated)
        XCTAssertEqual(judge(try command(1)), .stale)
        var other = try command(2)
        other.id = "another"
        other.signature = try lockKey.signature(for: other.transcript).rawRepresentation
        XCTAssertEqual(judge(other), .stale, "same number, different command")
        XCTAssertEqual(judge(try command(3)), .run(phone))
    }

    func testLateCommandsRunForADay() throws {
        XCTAssertEqual(judge(try command(1), age: 24 * 3600 - 1), .run(phone))
        XCTAssertEqual(judge(try command(2), age: 24 * 3600), .expired)
    }

    func testUnknownActionIsAnsweredNotRun() throws {
        XCTAssertEqual(judge(try command(action: "unlock")), .unsupported)
    }

    func testMergeKeepsTheNewest() throws {
        _ = judge(try command(5))
        var old = RemoteHistory()
        old.last["phone"] = .init(sequence: 3, commandID: "id3")
        old.last["second"] = .init(sequence: 1, commandID: "x")
        history.merge(old)
        XCTAssertEqual(history.last["phone"]?.sequence, 5)
        XCTAssertEqual(history.last["second"]?.sequence, 1)
    }

    func testKeysDoNotDoEachOthersJob() throws {
        XCTAssertEqual(judge(try command(key: unlockKey)), .forged)
        let offer = try UnlockOffer(service: "svc", macID: "mac", appID: "app", appName: "App", key: macKey)
        let data = offer.approvalTranscript(phoneID: "phone")
        func approval(_ key: P256.Signing.PrivateKey) throws -> UnlockApproval {
            UnlockApproval(phoneID: "phone", signature: try key.signature(for: data).rawRepresentation)
        }
        XCTAssertNil(offer.accepts(try approval(lockKey), from: [phone]))
        XCTAssertNotNil(offer.accepts(try approval(unlockKey), from: [phone]))
    }

    func testReplyIsTiedToItsCommandAndMac() throws {
        let command = try command()
        let key = macKey.publicKey.x963Representation
        let reply = try RemoteReply(to: command, .locked, date: now, key: macKey)
        XCTAssertTrue(reply.answers(command, macKey: key))
        XCTAssertFalse(reply.answers(try self.command(2), macKey: key))
        XCTAssertFalse(reply.answers(command, macKey: phone.publicKey))
        var altered = reply
        altered.result = .alreadyLocked
        XCTAssertFalse(altered.answers(command, macKey: key))
        altered = reply
        altered.issued += 1
        XCTAssertFalse(altered.answers(command, macKey: key))
    }

    func testRecordsRoundTripAndStayEncrypted() throws {
        let command = try command()
        let record = try RemoteCloud.record(command)
        XCTAssertEqual(RemoteCloud.command(record), command)
        XCTAssertNil(RemoteCloud.reply(record))
        XCTAssertNil(record["payload"], "only as an encrypted value")
        let reply = try RemoteReply(to: command, .locked, date: now, key: macKey)
        XCTAssertEqual(RemoteCloud.reply(try RemoteCloud.record(reply)), reply)
    }
}

final class LockKeyPairingTests: XCTestCase {
    private let offer = PairingOffer(
        service: "svc", secret: PhoneLink.randomBytes(32), macID: "mac", macName: "Mac",
        macKey: P256.Signing.PrivateKey().publicKey.x963Representation
    )
    private let key = P256.Signing.PrivateKey().publicKey.x963Representation
    private let lockKey = P256.Signing.PrivateKey().publicKey.x963Representation

    func testLockKeyIsCoveredByThePairingSecret() {
        let request = offer.request(phoneID: "p", name: "iPhone", publicKey: key, lockKey: lockKey)
        XCTAssertTrue(offer.accepts(request))
        var altered = request
        altered.lockKey = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertFalse(offer.accepts(altered))
        altered.lockKey = nil
        XCTAssertFalse(offer.accepts(altered))
    }

    func testOlderPhonesStillPair() {
        XCTAssertTrue(offer.accepts(offer.request(phoneID: "p", name: "iPhone", publicKey: key)))
    }

    func testRefusesABadOrSharedLockKey() {
        for bad in [Data([1, 2, 3]), key] {
            XCTAssertFalse(offer.accepts(offer.request(phoneID: "p", name: "iPhone", publicKey: key, lockKey: bad)))
        }
    }

    func testOlderMacsAreRecognized() throws {
        XCTAssertTrue(try XCTUnwrap(PairingOffer(url: XCTUnwrap(offer.url))).takesLockKey)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(offer)) as? [String: Any])
        json["version"] = nil
        let old = try JSONDecoder().decode(PairingOffer.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.takesLockKey)
    }

    func testPhonesSavedBeforeLockKeysStillDecode() throws {
        struct OldPhone: Encodable { var id = "p", name = "iPhone", publicKey = Data([1]) }
        let phone = try JSONDecoder().decode(PairedPhone.self, from: JSONEncoder().encode(OldPhone()))
        XCTAssertNil(phone.lockKey)
    }
}
