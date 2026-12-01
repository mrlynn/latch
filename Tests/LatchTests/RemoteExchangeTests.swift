import CloudKit
import CryptoKit
import XCTest
@testable import Latch

/// iCloud, as far as the exchange can tell.
private final class FakeCloud {
    struct Offline: Error {}

    var records: [CKRecord.ID: (record: CKRecord, created: Date, change: Int)] = [:]
    var change = 0
    var isOnline = true
    var failsModify = false

    func put(_ record: CKRecord, created: Date) {
        change += 1
        records[record.recordID] = (record, created, change)
    }
    func reply(to id: String) -> RemoteReply? {
        records[RemoteCloud.replyID(id)].flatMap { RemoteCloud.reply($0.record) }
    }
    func has(_ id: String) -> Bool { records[RemoteCloud.commandID(id)] != nil }
}

/// One Mac's view of it.
private final class FakeMailbox: RemoteMailbox {
    let cloud: FakeCloud
    var seen = 0
    var pageSize = 100
    var unreadable: Set<CKRecord.ID> = []
    private var pending = 0
    var now: () -> Date = { Date() }
    var duringNextPage: () -> Void = {}

    init(_ cloud: FakeCloud) { self.cloud = cloud }

    func nextPage() async throws -> RemotePage {
        guard cloud.isOnline else { throw FakeCloud.Offline() }
        let new = cloud.records.values.filter { $0.change > seen }.sorted { $0.change < $1.change }
        let page = new.prefix(pageSize)
        pending = page.last?.change ?? seen
        duringNextPage()
        let readable = page.filter { !unreadable.contains($0.record.recordID) }
        return RemotePage(
            items: readable.map { .init(record: $0.record, created: $0.created) }, token: nil,
            more: new.count > page.count, isIncomplete: readable.count < page.count
        )
    }
    func accept(_ page: RemotePage) { seen = pending }
    func modify(saving: [CKRecord], deleting: [CKRecord.ID]) async throws {
        guard cloud.isOnline, !cloud.failsModify else { throw FakeCloud.Offline() }
        saving.forEach { cloud.put($0, created: now()) }
        deleting.forEach { cloud.records[$0] = nil }
    }
}

@MainActor
final class RemoteExchangeTests: XCTestCase {
    /// A Mac with its own identity and Keychain.
    private final class Mac {
        let id: String
        let key = P256.Signing.PrivateKey()
        let mailbox: FakeMailbox
        var isEnabled = true
        var canReadKeychain = true
        var canWriteKeychain = true
        var unsavedReports = 0
        var phones: [PairedPhone]
        var saved: RemoteHistory?
        var ran: [String] = []
        var rejected: [String] = []
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        lazy var exchange = makeExchange()

        init(_ id: String, _ cloud: FakeCloud, _ phones: [PairedPhone]) {
            self.id = id
            self.phones = phones
            mailbox = FakeMailbox(cloud)
            mailbox.now = { [unowned self] in now }
        }

        func makeExchange() -> RemoteExchange {
            RemoteExchange(mailbox: mailbox, host: .init(
                isEnabled: { [unowned self] in isEnabled },
                identity: { [unowned self] in canReadKeychain ? (id, key) : nil },
                phones: { [unowned self] in phones },
                readHistory: { [unowned self] in canReadKeychain ? saved : nil },
                writeHistory: { [unowned self] in
                    guard canWriteKeychain else { return false }
                    saved = $0
                    return true
                },
                lock: { [unowned self] command, _ in
                    ran.append(command.id)
                    return .locked
                },
                rejected: { [unowned self] command, _ in rejected.append(command.id) },
                historyUnsaved: { [unowned self] in unsavedReports += 1 },
                now: { [unowned self] in now }
            ))
        }
        /// Latch quit and started again: only the Keychain is left.
        func restart() {
            mailbox.seen = 0
            exchange = makeExchange()
        }
    }

    private let cloud = FakeCloud()
    private let lockKey = P256.Signing.PrivateKey()
    private lazy var phone = PairedPhone(
        id: "phone", name: "iPhone", publicKey: P256.Signing.PrivateKey().publicKey.x963Representation,
        lockKey: lockKey.publicKey.x963Representation
    )
    private lazy var mac = Mac("mac", cloud, [phone])
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @discardableResult
    private func send(
        _ sequence: Int64, to macID: String = "mac", key: P256.Signing.PrivateKey? = nil, at date: Date? = nil,
        action: String = RemoteCommand.lockAll, app: String = ""
    ) throws -> RemoteCommand {
        var command = RemoteCommand(id: "\(macID)-\(sequence)", macID: macID, phoneID: "phone", sequence: sequence,
                                    issued: 0, action: action, appID: app)
        command.signature = try (key ?? lockKey).signature(for: command.transcript).rawRepresentation
        cloud.put(try RemoteCloud.record(command), created: date ?? start)
        return command
    }
    private func fails(_ mac: Mac) async {
        do {
            try await mac.exchange.run()
            XCTFail("should have failed")
        } catch {}
    }

    func testRunsAnswersAndDeletes() async throws {
        let command = try send(1)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        let reply = try XCTUnwrap(cloud.reply(to: command.id))
        XCTAssertEqual(reply.result, .locked)
        XCTAssertTrue(reply.answers(command, macKey: mac.key.publicKey.x963Representation))
        XCTAssertFalse(cloud.has("mac-1"))
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
    }

    // MARK: Network loss

    func testCommandSentWhileTheMacIsOfflineRunsWhenItIsBack() async throws {
        try await mac.exchange.run()
        cloud.isOnline = false
        try send(1)
        await fails(mac)
        XCTAssertEqual(mac.ran, [])
        cloud.isOnline = true
        mac.now += 3600
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .locked)
    }

    func testTooLateAfterADay() async throws {
        try send(1)
        mac.now += 24 * 3600
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, [])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .expired)
    }

    func testNetworkLostAfterLockingKeepsTheAnswer() async throws {
        try send(1)
        cloud.failsModify = true
        await fails(mac)
        XCTAssertEqual(mac.ran, ["mac-1"], "locks even if it cannot answer")
        await fails(mac)
        cloud.failsModify = false
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"], "not twice")
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .locked)
        XCTAssertFalse(cloud.has("mac-1"))
    }

    func testPhoneSendingTheSameCommandAgainIsAnsweredNotRunAgain() async throws {
        try send(1)
        try await mac.exchange.run()
        try send(1)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertEqual(mac.rejected, [])
        XCTAssertFalse(cloud.has("mac-1"))
    }

    // MARK: Restarts and the Keychain

    func testRestartBetweenLockingAndAnsweringDoesNotLockAgain() async throws {
        try send(1)
        cloud.failsModify = true
        await fails(mac)
        cloud.failsModify = false
        mac.restart()
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .alreadyLocked)
        XCTAssertEqual(mac.rejected, [])
    }

    func testOldCommandPutBackAfterARestartIsRejected() async throws {
        let old = try send(1)
        try send(2)
        try await mac.exchange.run()
        mac.restart()
        cloud.put(try RemoteCloud.record(old), created: start)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"])
        XCTAssertEqual(mac.rejected, ["mac-1"])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .rejected)
    }

    func testKeychainUnreadableForAWhileDoesNotLoseTheCommand() async throws {
        mac.canReadKeychain = false
        try send(1)
        await fails(mac)
        XCTAssertEqual(mac.ran, [])
        XCTAssertTrue(cloud.has("mac-1"))
        mac.canReadKeychain = true
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
    }

    func testHistoryThatCannotBeSavedIsReportedOnceAndTriedAgain() async throws {
        mac.canWriteKeychain = false
        let old = try send(1)
        try send(2)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"], "locks anyway")
        XCTAssertEqual(cloud.reply(to: "mac-2")?.result, .locked)
        XCTAssertTrue(mac.exchange.isHistoryUnsaved)
        try await mac.exchange.run()
        XCTAssertEqual(mac.unsavedReports, 1)

        // Saved with no new command, even offline.
        mac.canWriteKeychain = true
        cloud.isOnline = false
        await fails(mac)
        XCTAssertFalse(mac.exchange.isHistoryUnsaved)
        cloud.isOnline = true
        mac.restart()
        cloud.put(try RemoteCloud.record(old), created: start)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"])
        XCTAssertEqual(mac.rejected, ["mac-1"])

        mac.canWriteKeychain = false
        try send(3)
        try await mac.exchange.run()
        XCTAssertEqual(mac.unsavedReports, 2, "failing again is news")
    }

    func testTurnedOffWhileTheRequestWasOut() async throws {
        try send(1)
        mac.mailbox.duringNextPage = { [mac] in mac.isEnabled = false }
        await fails(mac)
        XCTAssertEqual(mac.ran, [])
        XCTAssertNil(cloud.reply(to: "mac-1"))
    }

    func testRecordThatCannotBeReadIsTriedAgainAndOthersStillRun() async throws {
        try send(1)
        try send(2)
        mac.mailbox.unreadable = [RemoteCloud.commandID("mac-2")]
        await fails(mac)
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .locked)
        mac.mailbox.unreadable = []
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"])
        XCTAssertEqual(mac.rejected, [])
    }

    func testFirstAnswerStandsIfTheCommandComesAgainBeforeItIsSent() async throws {
        try send(1)
        try send(2)
        mac.mailbox.unreadable = [RemoteCloud.commandID("mac-2")]
        cloud.failsModify = true
        await fails(mac)
        mac.mailbox.unreadable = []
        cloud.failsModify = false
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"])
        XCTAssertEqual(cloud.reply(to: "mac-1")?.result, .locked)
    }

    // MARK: Order

    func testRunsInTheOrderTappedNotTheOrderReceived() async throws {
        try send(2)
        try send(1)
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2"])
    }

    func testRunsEveryPage() async throws {
        mac.mailbox.pageSize = 1
        for n in 1...4 { try send(Int64(n)) }
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1", "mac-2", "mac-3", "mac-4"])
        XCTAssertEqual(cloud.reply(to: "mac-4")?.result, .locked)
    }

    // MARK: Two Macs, one iCloud

    func testEachMacTakesOnlyItsOwnCommands() async throws {
        let other = Mac("other", cloud, [phone])
        try send(1)
        try send(1, to: "other")
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertTrue(cloud.has("other-1"), "left for the other Mac")
        XCTAssertEqual(mac.rejected, [])
        try await other.exchange.run()
        XCTAssertEqual(other.ran, ["other-1"])
        let reply = try XCTUnwrap(cloud.reply(to: "other-1"))
        XCTAssertEqual(reply.macID, "other")
        XCTAssertEqual(reply.result, .locked)
    }

    func testEachMacCountsForItself() async throws {
        let other = Mac("other", cloud, [phone])
        try send(9)
        try await mac.exchange.run()
        try send(1, to: "other")
        try await other.exchange.run()
        XCTAssertEqual(other.ran, ["other-1"])
    }

    func testCleansUpOnlyItsOwnOldReplies() async throws {
        let mine = try send(1), theirs = try send(1, to: "other")
        cloud.records = [:]
        cloud.put(try RemoteCloud.record(RemoteReply(to: mine, .locked, date: start, key: mac.key)), created: start)
        cloud.put(try RemoteCloud.record(RemoteReply(to: theirs, .locked, date: start, key: mac.key)), created: start)
        mac.now += 25 * 3600
        try await mac.exchange.run()
        XCTAssertNil(cloud.reply(to: "mac-1"))
        XCTAssertNotNil(cloud.reply(to: "other-1"))
    }

    // MARK: Not allowed

    func testForgedAndRemovedPhonesAreRejectedOnce() async throws {
        try send(1, key: .init())
        try await mac.exchange.run()
        mac.phones = []
        try send(2)
        try await mac.exchange.run()
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, [])
        XCTAssertEqual(mac.rejected, ["mac-1", "mac-2"])
        XCTAssertEqual(cloud.reply(to: "mac-2")?.result, .rejected)
    }

    func testLockingOneAppNeedsAnAppAndLockingAllMustNotNameOne() async throws {
        try send(1, action: RemoteCommand.lockApp, app: "com.example")
        try send(2, action: RemoteCommand.lockApp)
        try send(3, app: "com.example")
        try await mac.exchange.run()
        XCTAssertEqual(mac.ran, ["mac-1"])
        XCTAssertEqual(cloud.reply(to: "mac-2")?.result, .unsupported)
        XCTAssertEqual(cloud.reply(to: "mac-3")?.result, .unsupported)
    }
}

final class RemoteStatusTests: XCTestCase {
    private let key = P256.Signing.PrivateKey()
    private lazy var publicKey = key.publicKey.x963Representation
    private let apps = [
        RemoteStatus.App(id: "a", name: "A", isExposed: true), RemoteStatus.App(id: "b", name: "B", isExposed: false)
    ]

    func testOnlyTheMacCanMakeOrChangeIt() throws {
        let status = try RemoteStatus(macID: "mac", apps: apps, date: Date(), key: key)
        XCTAssertTrue(status.isFrom(macID: "mac", macKey: publicKey))
        XCTAssertFalse(status.isFrom(macID: "other", macKey: publicKey))
        XCTAssertFalse(status.isFrom(macID: "mac", macKey: P256.Signing.PrivateKey().publicKey.x963Representation))
        let changes: [(inout RemoteStatus) -> Void] = [
            { $0.apps[0].isExposed = false }, { $0.apps[0].name = "X" }, { $0.apps.removeLast() }, { $0.issued += 1 }
        ]
        for change in changes {
            var altered = status
            change(&altered)
            XCTAssertFalse(altered.isFrom(macID: "mac", macKey: publicKey))
        }
    }

    func testRoundTrip() throws {
        let status = try RemoteStatus(macID: "mac", apps: apps, date: Date(), key: key)
        let record = try RemoteCloud.record(status)
        XCTAssertEqual(RemoteCloud.status(record), status)
        XCTAssertNil(record["payload"], "only as an encrypted value")
        XCTAssertNil(RemoteCloud.command(record))
    }
}
