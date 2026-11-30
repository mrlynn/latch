import XCTest
@testable import Latch

final class UnlockSessionsTests: XCTestCase {
    private let start = ContinuousClock.now
    private let pid: pid_t = 42
    private var sessions = UnlockSessions()

    private func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }
    private func unlocked(_ policy: RelockPolicy, at seconds: Int) -> Bool {
        sessions.isUnlocked(pid, policy: policy, now: at(seconds))
    }

    func testLockedUntilUnlocked() {
        for policy in RelockPolicy.choices { XCTAssertFalse(unlocked(policy, at: 0)) }
    }

    func testSessionOutlastsSwitchingAway() {
        sessions.unlock(pid, now: at(0))
        sessions.enter(pid)
        sessions.leave(pid, now: at(10))
        XCTAssertTrue(unlocked(.session, at: 100_000))
        XCTAssertFalse(sessions.isUnlocked(43, policy: .session, now: at(1)))
    }

    func testTimeoutCountsFromLeaving() {
        sessions.unlock(pid, now: at(0))
        sessions.enter(pid)
        XCTAssertTrue(unlocked(.afterMinutes(5), at: 10_000), "must not expire while in use")
        sessions.leave(pid, now: at(10_000))
        XCTAssertTrue(unlocked(.afterMinutes(5), at: 10_299))
        XCTAssertFalse(unlocked(.afterMinutes(5), at: 10_300))
    }

    func testReturningInTimeRestartsTimeout() {
        sessions.unlock(pid, now: at(0))
        sessions.leave(pid, now: at(0))
        sessions.enter(pid)
        sessions.leave(pid, now: at(200))
        XCTAssertTrue(unlocked(.afterMinutes(5), at: 400))
    }

    func testTimeoutRunsIfAppNeverCameForward() {
        sessions.unlock(pid, now: at(0))
        XCTAssertFalse(unlocked(.afterMinutes(1), at: 60))
    }

    func testRepeatedLeaveDoesNotExtendTimeout() {
        sessions.unlock(pid, now: at(0))
        sessions.enter(pid)
        sessions.leave(pid, now: at(10))
        sessions.leave(pid, now: at(50))
        XCTAssertFalse(unlocked(.afterMinutes(1), at: 70))
    }

    func testEveryTimeOnlyHasGrace() {
        sessions.unlock(pid, now: at(0))
        sessions.enter(pid)
        XCTAssertTrue(unlocked(.everyTime, at: 1))
        XCTAssertFalse(unlocked(.everyTime, at: 2))
    }

    func testEndingSessionsLocksEvenWithinGrace() {
        sessions.unlock(pid, now: at(0))
        sessions.end(pid)
        XCTAssertFalse(unlocked(.session, at: 1))
        sessions.unlock(pid, now: at(1))
        sessions.endAll()
        XCTAssertFalse(unlocked(.session, at: 1))
    }

    func testStoredValues() {
        for policy in RelockPolicy.choices {
            XCTAssertEqual(RelockPolicy(storedValue: policy.storedValue), policy)
        }
        XCTAssertEqual(RelockPolicy(storedValue: nil), .session)
        XCTAssertEqual(RelockPolicy(storedValue: 999), .session)
    }
}
