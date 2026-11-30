import XCTest
@testable import Latch

final class LogViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ seq: Int, _ kind: LogKind, name: String = "", daysAgo: Double = 0,
                       _ detail: [String: String] = [:]) -> LogEvent {
        LogEvent(seq: seq, time: LogEvent.format(now.addingTimeInterval(-daysAgo * 86_400)), kind: kind.rawValue,
                 subject: "com.example", name: name, detail: detail, prev: "", mac: "")
    }

    private lazy var events = [
        event(1, .unlocked, name: "Notes", daysAgo: 40, ["method": "PIN"]),
        event(2, .wrongPIN, name: "Messages", daysAgo: 10),
        event(3, .unlocked, name: "Messages", daysAgo: 2, ["method": "iPhone", "device": "My phone"]),
        event(4, .photoTaken, ["photo": "/tmp/secret.jpg"])
    ]

    private func shown(_ change: (inout LogFilter) -> Void) -> [Int] {
        var filter = LogFilter()
        change(&filter)
        return filter.apply(events, now: now).map(\.seq)
    }

    func testFilters() {
        XCTAssertEqual(shown { _ in }, [1, 2, 3, 4])
        XCTAssertEqual(shown { $0.category = .access }, [1, 3])
        XCTAssertEqual(shown { $0.warningsOnly = true }, [2])
        XCTAssertEqual(shown { $0.period = .week }, [3, 4])
        XCTAssertEqual(shown { $0.period = .month }, [2, 3, 4])
        XCTAssertEqual(shown { $0.search = "messages IPHONE" }, [3])
        XCTAssertEqual(shown { $0.search = "nothing" }, [])
    }

    func testCSVQuotesAndDefusesFormulas() {
        XCTAssertEqual(LogExport.field("a \"b\", c"), "\"a \"\"b\"\", c\"")
        XCTAssertEqual(LogExport.field("=HYPERLINK(1)"), "\"'=HYPERLINK(1)\"")
        let rows = String(decoding: LogExport.csv(events), as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows[4].hasSuffix("\"/tmp/secret.jpg\""))
    }

    func testJSONExportKeepsEverything() throws {
        XCTAssertEqual(try JSONDecoder().decode([LogEvent].self, from: LogExport.json(events)), events)
    }

    func testEveryKindHasATitle() {
        for kind in LogKind.allCases { XCTAssertNotEqual(kind.title, kind.rawValue) }
        XCTAssertEqual(LogRetention.load(from: UserDefaults(suiteName: "none-\(UUID().uuidString)")!), .year)
    }
}
