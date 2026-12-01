import XCTest
@testable import Latch

final class RemoteProblemsTests: XCTestCase {
    func testOneThingWorkingDoesNotHideAnother() {
        var problems = RemoteProblems()
        XCTAssertNil(problems.text)
        problems.fetch = "fetch failed"
        problems.publish = "publish failed"
        problems.historyUnsaved = true
        XCTAssertEqual(problems.text?.components(separatedBy: "\n").count, 3)
        problems.fetch = nil
        XCTAssertEqual(problems.text?.contains("publish failed"), true)
        problems.publish = nil
        XCTAssertEqual(problems.text?.contains("could not save"), true)
        problems.historyUnsaved = false
        XCTAssertNil(problems.text)
    }
}

final class PublishScheduleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Seconds until it is due.
    private func wait(_ schedule: PublishSchedule, from now: Date) -> Int? {
        (0...1000).first { schedule.isDue(now + Double($0)) }
    }

    func testFirstAtOnceThenEvery15Seconds() {
        var schedule = PublishSchedule()
        XCTAssertEqual(wait(schedule, from: start), 0)
        schedule.started(start)
        schedule.succeeded()
        XCTAssertEqual(wait(schedule, from: start), 15)
    }

    func testLessOftenWhileItFails() {
        var schedule = PublishSchedule(), waits: [Int?] = []
        for _ in 0..<20 {
            schedule.started(start)
            schedule.failed(start)
            waits.append(wait(schedule, from: start))
        }
        XCTAssertEqual(waits.prefix(6), [30, 60, 120, 240, 300, 300])
        XCTAssertEqual(waits.last, 300)
    }

    func testSuccessGoesBackToNormal() {
        var schedule = PublishSchedule()
        for _ in 0..<5 { schedule.failed(start) }
        schedule.started(start)
        schedule.succeeded()
        XCTAssertEqual(wait(schedule, from: start), 15)
        schedule.failed(start)
        XCTAssertEqual(wait(schedule, from: start), 30)
    }

    func testTryingNowDoesNotForgetTheFailures() {
        var schedule = PublishSchedule()
        for _ in 0..<3 { schedule.failed(start) }
        schedule.tryNow()
        XCTAssertEqual(wait(schedule, from: start), 0)
        schedule.failed(start)
        XCTAssertEqual(wait(schedule, from: start), 240)
    }
}
