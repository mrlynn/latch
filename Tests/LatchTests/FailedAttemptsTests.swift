import XCTest
@testable import Latch

final class FailedAttemptsTests: XCTestCase {
    private let start = ContinuousClock.now
    private var attempts = FailedAttempts()

    private func wrong(at seconds: Int = 0) -> Bool {
        attempts.recordWrongPIN(now: start + .seconds(seconds))
    }

    func testPhotoOnSecondFailureInARow() {
        XCTAssertFalse(wrong())
        XCTAssertTrue(wrong())
    }

    func testPhotoOnEverySecondFailureAfterThat() {
        XCTAssertEqual((1...6).map { _ in wrong() }, [false, true, false, true, false, true])
    }

    func testSuccessBreaksTheStreak() {
        XCTAssertFalse(wrong())
        attempts.recordSuccess()
        XCTAssertFalse(wrong())
        XCTAssertTrue(wrong())
    }

    func testFiveFailuresLockOutForThirtySeconds() {
        for _ in 1...4 { _ = wrong() }
        XCTAssertFalse(attempts.isLockedOut(now: start))
        _ = wrong()
        XCTAssertTrue(attempts.isLockedOut(now: start + .seconds(29)))
        XCTAssertFalse(attempts.isLockedOut(now: start + .seconds(30)))
    }

    func testSuccessResetsTheLockoutCount() {
        for _ in 1...4 { _ = wrong() }
        attempts.recordSuccess()
        _ = wrong()
        XCTAssertFalse(attempts.isLockedOut(now: start))
    }
}

final class IntruderPhotosTests: XCTestCase {
    func testFileNameCannotLeaveTheFolder() {
        let name = IntruderPhotos.fileName(date: Date(), context: "../../a b/c")
        XCTAssertFalse(name.contains("/"))
        XCTAssertTrue(name.hasSuffix("_..-..-a-b-c.jpg"))
    }

    func testSavedPhotoIsPrivate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent(".latch/photos")
        let url = try IntruderPhotos.save(Data([1, 2, 3]), context: "com.example.app", in: folder)
        XCTAssertEqual(try Data(contentsOf: url), Data([1, 2, 3]))
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(folder), 0o700)
    }

    func testCameraNeedsAnAppBundle() {
        XCTAssertFalse(IntruderCamera.isSupported)
    }
}

final class PhotoModeTests: XCTestCase {
    private let suite = "PhotoModeTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testDefaultsToFailures() {
        XCTAssertEqual(PhotoMode.load(from: defaults), .afterFailures)
    }

    func testKeepsTheOldSettingWhenItWasOff() {
        defaults.set(false, forKey: "intruderPhotoEnabled")
        XCTAssertEqual(PhotoMode.load(from: defaults), .off)
        PhotoMode.everyAccess.save(to: defaults)
        XCTAssertEqual(PhotoMode.load(from: defaults), .everyAccess)
    }

    func testOldSettingOnMeansFailuresOnly() {
        defaults.set(true, forKey: "intruderPhotoEnabled")
        XCTAssertEqual(PhotoMode.load(from: defaults), .afterFailures)
    }
}
