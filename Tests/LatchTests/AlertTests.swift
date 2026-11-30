import CloudKit
import XCTest
@testable import Latch

final class AlertTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("queue/pending.json") }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func alert(_ id: String, _ kind: LatchAlert.Kind = .opened) -> LatchAlert {
        LatchAlert(id: id, kind: kind, appName: "Messages", macName: "Mac", date: Date(timeIntervalSince1970: 1000))
    }

    func testOffByDefault() {
        let suite = "AlertTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AlertMode.load(from: defaults), .off)
        AlertMode.everyAccess.save(to: defaults)
        XCTAssertEqual(AlertMode.load(from: defaults), .everyAccess)
    }

    func testModesIncludeTheRightAlerts() {
        XCTAssertFalse(AlertMode.off.includes(.failed))
        XCTAssertFalse(AlertMode.afterFailures.includes(.opened))
        XCTAssertTrue(AlertMode.afterFailures.includes(.failed))
        XCTAssertTrue(AlertMode.everyAccess.includes(.opened))
        XCTAssertTrue(AlertMode.everyAccess.includes(.failed))
    }

    func testQueueSurvivesARestartInOrder() {
        var queue = AlertQueue(file: file)
        queue.add(.alert(alert("a")))
        queue.add(.photo(alertID: "a", path: "/tmp/a.jpg"))
        queue.add(.alert(alert("b")))
        var reloaded = AlertQueue(file: file)
        XCTAssertEqual(reloaded.items, queue.items)
        reloaded.remove(.alert(alert("a")))
        XCTAssertEqual(AlertQueue(file: file).items, [.photo(alertID: "a", path: "/tmp/a.jpg"), .alert(alert("b"))])
        reloaded.removeAll()
        XCTAssertTrue(AlertQueue(file: file).items.isEmpty)
    }

    func testQueueIsPrivateAndBounded() throws {
        var queue = AlertQueue(file: file)
        for number in 0..<(AlertQueue.limit + 5) { queue.add(.alert(alert("\(number)"))) }
        XCTAssertEqual(queue.items.count, AlertQueue.limit)
        XCTAssertEqual(queue.items.last, .alert(alert("\(AlertQueue.limit + 4)")))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testDamagedQueueFileStartsEmpty() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(AlertQueue(file: file).items.isEmpty)
    }

    func testAlertSurvivesItsCloudRecord() {
        let original = alert("a", .failed)
        XCTAssertEqual(LatchAlert(record: original.record), original)
        XCTAssertEqual(original.record["message"] as? String, "Failed attempts to unlock Messages on Mac.")
        XCTAssertNil(LatchAlert(record: CKRecord(recordType: AlertCloud.alertType, recordID: AlertCloud.seedID)))
    }

    func testNotSupportedWithoutICloudSigning() {
        XCTAssertFalse(AlertSender.isSupported)
    }
}
