import XCTest
@testable import Latch

private final class MemoryAnchors: LogAnchorStore {
    private let lock = NSLock()
    private var anchor: LogAnchor?
    var fails = false
    func read() -> LogAnchorRead {
        lock.withLock { fails ? .failed : anchor.map(LogAnchorRead.found) ?? .missing }
    }
    func write(_ new: LogAnchor) -> Bool {
        lock.withLock {
            guard !fails else { return false }
            anchor = new
            return true
        }
    }
    func forget() { lock.withLock { anchor = nil } }
}

final class LogStoreTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let anchors = MemoryAnchors()
    private lazy var store = LogStore(directory: folder, anchors: anchors)

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func fill(_ count: Int) throws {
        for number in 1...count {
            try store.append(.unlocked, subject: "com.example.app", name: "Example", detail: ["method": "PIN", "n": "\(number)"],
                             date: Date(timeIntervalSince1970: Double(number) * 86_400))
        }
    }
    private func lines() throws -> [String] {
        try String(contentsOf: store.file, encoding: .utf8).split(separator: "\n").map(String.init)
    }
    private func write(_ lines: [String]) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: store.file, atomically: true, encoding: .utf8)
    }

    func testEntriesAreKeptInOrderAndVerify() throws {
        XCTAssertEqual(store.verify(), .intact(count: 0))
        try fill(5)
        XCTAssertEqual(store.events().map(\.seq), [1, 2, 3, 4, 5])
        XCTAssertEqual(store.verify(), .intact(count: 5))
        XCTAssertEqual(store.lastEvent()?.seq, 5)
        XCTAssertEqual(store.events()[0].date, Date(timeIntervalSince1970: 86_400))
    }

    func testEditIsDetected() throws {
        try fill(5)
        var all = try lines()
        all[2] = all[2].replacingOccurrences(of: "Example", with: "Innocent")
        try write(all)
        XCTAssertEqual(store.verify(), .altered(seq: 3))
    }

    func testDeletionReorderingAndDuplicationAreDetected() throws {
        try fill(5)
        let all = try lines()
        try write([all[0], all[1], all[3], all[4]])
        XCTAssertEqual(store.verify(), .altered(seq: 3))
        try write([all[0], all[2], all[1], all[3], all[4]])
        XCTAssertEqual(store.verify(), .altered(seq: 2))
        try write(all + [all[4]])
        XCTAssertEqual(store.verify(), .altered(seq: 6))
    }

    func testTruncationAndLostStartAreDetected() throws {
        try fill(5)
        let all = try lines()
        try write(Array(all.prefix(3)))
        XCTAssertEqual(store.verify(), .truncated(lastSeq: 3, expectedSeq: 5))
        try write(Array(all.suffix(3)))
        XCTAssertEqual(store.verify(), .missingStart)
        try FileManager.default.removeItem(at: store.file)
        XCTAssertEqual(store.verify(), .truncated(lastSeq: 0, expectedSeq: 5))
    }

    func testDamageStaysVisibleAfterMoreEntries() throws {
        try fill(5)
        try write(Array(try lines().prefix(3)))
        try store.append(.unlocked)
        XCTAssertTrue(store.verify().isProblem)
        try FileManager.default.removeItem(at: store.file)
        try store.append(.unlocked)
        XCTAssertTrue(store.verify().isProblem)
        XCTAssertEqual(store.events().count, 1)
    }

    func testForgedEntryIsDetected() throws {
        try fill(2)
        var forged = try XCTUnwrap(store.lastEvent())
        forged.prev = forged.mac
        forged.seq = 3
        forged.mac = LogStore.mac(forged, key: Data(repeating: 1, count: 32))
        try write(try lines() + [String(decoding: try JSONEncoder.log.encode(forged), as: UTF8.self)])
        XCTAssertEqual(store.verify(), .altered(seq: 3))
    }

    func testPruningKeepsTheChainAndSaysSo() throws {
        try fill(10)
        XCTAssertEqual(try store.prune(before: Date(timeIntervalSince1970: 4.5 * 86_400)), 4)
        XCTAssertEqual(store.verify(), .intact(count: 7))
        XCTAssertEqual(store.events().first?.seq, 5)
        XCTAssertEqual(store.lastEvent()?.logKind, .logPruned)
        XCTAssertEqual(try store.prune(before: Date(timeIntervalSince1970: 0)), 0)
        try write(Array(try lines().dropFirst()))
        XCTAssertEqual(store.verify(), .missingStart)
    }

    func testPruningRefusesADamagedLog() throws {
        try fill(5)
        var all = try lines()
        all[4] = all[4].replacingOccurrences(of: "PIN", with: "XXX")
        try write(all)
        XCTAssertThrowsError(try store.prune(before: Date(timeIntervalSince1970: 3 * 86_400)))
    }

    func testClearingLeavesARecord() throws {
        try fill(5)
        try store.clear()
        XCTAssertEqual(store.events().map(\.logKind), [.logCleared])
        XCTAssertEqual(store.lastEvent()?.seq, 6)
        XCTAssertEqual(store.lastEvent()?.detail["removed"], "5")
        XCTAssertEqual(store.lastEvent()?.detail["verified before"], "yes")
        XCTAssertEqual(store.verify(), .intact(count: 1))
    }

    func testClearingADamagedLogRecordsThat() throws {
        try fill(5)
        try write(Array(try lines().prefix(2)))
        try store.clear()
        XCTAssertEqual(store.lastEvent()?.detail["verified before"], "no")
        XCTAssertEqual(store.verify(), .intact(count: 1))
    }

    func testEntryWrittenJustBeforeACrashIsAccepted() throws {
        try fill(3)
        guard case .found(let before) = anchors.read() else { return XCTFail("no anchor") }
        try fill(1)
        _ = anchors.write(before)
        XCTAssertEqual(store.verify(), .intact(count: 4))
        try fill(1)
        XCTAssertEqual(store.verify(), .intact(count: 5))
    }

    func testHalfWrittenLineDoesNotSwallowTheNext() throws {
        try fill(2)
        let handle = try FileHandle(forWritingTo: store.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"seq\":3,".utf8))
        try handle.close()
        try store.append(.unlocked)
        XCTAssertEqual(store.events().map(\.seq), [1, 2, 3])
        XCTAssertTrue(store.verify().isProblem)
    }

    func testKeychainTrouble() throws {
        try fill(2)
        anchors.fails = true
        XCTAssertThrowsError(try store.append(.unlocked))
        XCTAssertEqual(store.verify(), .unverifiable)
        anchors.fails = false
        XCTAssertEqual(store.verify(), .intact(count: 2))
        anchors.forget()
        XCTAssertEqual(store.verify(), .unverifiable)
    }

    func testTwoCopiesWritingAtOnce() throws {
        let other = LogStore(directory: folder, anchors: anchors)
        let mine = store
        DispatchQueue.concurrentPerform(iterations: 100) { number in
            _ = try? (number % 2 == 0 ? mine : other).append(.unlocked, detail: ["n": "\(number)"])
        }
        XCTAssertEqual(store.events().map(\.seq), Array(1...100))
        XCTAssertEqual(store.verify(), .intact(count: 100))
    }

    func testLongEntriesAndPrivacyOfTheFile() throws {
        try store.append(.unlocked, name: String(repeating: "x", count: 100_000))
        try store.append(.unlocked, name: "line\nbreak \"quoted\"")
        XCTAssertEqual(store.lastEvent()?.name, "line\nbreak \"quoted\"")
        XCTAssertEqual(store.verify(), .intact(count: 2))
        let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testEndingWithoutQuittingIsNoted() throws {
        let log = ActivityLog(store: store)
        log.record(.started)
        log.record(.unlocked)
        log.flush()
        ActivityLog(store: store).recordStart(isTakingOver: false, [:])
        ActivityLog(store: store).flush()
        waitForLog(count: 4)
        XCTAssertEqual(store.events().map(\.logKind), [.started, .unlocked, .endedUnexpectedly, .started])
    }

    func testQuittingOrBeingReplacedIsNotACrash() throws {
        for kind in [LogKind.quit, .handedOver] {
            try store.append(kind)
            let log = ActivityLog(store: store)
            log.recordStart(isTakingOver: false, [:])
            log.flush()
            XCTAssertEqual(store.events().suffix(2).map(\.logKind), [kind, .started])
        }
        // The copy being replaced has not written its last entry yet.
        let log = ActivityLog(store: store)
        log.recordStart(isTakingOver: true, [:])
        log.flush()
        XCTAssertFalse(store.events().contains { $0.logKind == .endedUnexpectedly })
    }

    func testEntriesWaitForTheKeychain() throws {
        try store.append(.started)
        let log = ActivityLog(store: store)
        anchors.fails = true
        log.record(.wrongPIN)
        log.record(.photoTaken)
        log.flush()
        XCTAssertEqual(store.events().count, 1)
        anchors.fails = false
        log.record(.unlocked)
        log.flush()
        XCTAssertEqual(store.events().map(\.logKind), [.started, .wrongPIN, .photoTaken, .unlocked])
        XCTAssertEqual(store.verify(), .intact(count: 4))
    }

    func testOpenViewerSettlesAndFollowsNewEntries() throws {
        try store.append(.started)
        let log = ActivityLog(store: store)
        let model = LogModel(log: log)
        var changes = 0
        let watching = model.objectWillChange.sink { _ in changes += 1 }
        defer { watching.cancel() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(model.events.count, 1)
        // Reading the log must not count as a change to it, or the viewer
        // reloads forever and cannot be clicked.
        changes = 0
        var announced = 0
        let token = NotificationCenter.default.addObserver(
            forName: ActivityLog.didChange, object: nil, queue: .main
        ) { _ in announced += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        model.reload()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(announced, 0)
        XCTAssertEqual(changes, 0)

        model.selection = 1
        log.record(.unlocked)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(model.events.map(\.seq), [2, 1])
        XCTAssertEqual(model.selected?.seq, 1)
    }

    private func waitForLog(count: Int) {
        let deadline = Date().addingTimeInterval(3)
        while store.events().count < count, Date() < deadline { usleep(20_000) }
    }

    func testUnknownKindsFromANewerLatchStillVerify() throws {
        try fill(1)
        XCTAssertNil(LogKind(rawValue: "somethingNew"))
        var event = try XCTUnwrap(store.lastEvent())
        event.kind = "somethingNew"
        XCTAssertEqual(event.title, "somethingNew")
    }
}
