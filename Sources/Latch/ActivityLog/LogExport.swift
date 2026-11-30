import Foundation

enum LogExport {
    /// For a spreadsheet.
    static func csv(_ events: [LogEvent]) -> Data {
        let header = ["Number", "Time (UTC)", "Category", "Severity", "Event", "Name", "Subject", "Details", "Photo"]
        let rows = events.map { event in
            [String(event.seq), event.time, event.logKind?.category.rawValue ?? "", "\(event.severity)", event.title,
             event.name, event.subject, event.detailText, event.photo?.path ?? ""]
        }
        return Data(([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n").utf8)
    }

    /// With the hashes, exactly as stored.
    static func json(_ events: [LogEvent]) throws -> Data {
        let encoder = JSONEncoder.log
        encoder.outputFormatting.insert(.prettyPrinted)
        return try encoder.encode(events)
    }

    /// Quoted, and never a formula: names come from apps and phones.
    static func field(_ text: String) -> String {
        var text = text
        if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

/// What the viewer shows.
struct LogFilter: Equatable {
    enum Period: String, CaseIterable, Identifiable {
        case today = "Today", week = "Last 7 days", month = "Last 30 days", all = "All time"
        var id: String { rawValue }

        func start(now: Date, calendar: Calendar) -> Date? {
            switch self {
            case .today: return calendar.startOfDay(for: now)
            case .week: return calendar.date(byAdding: .day, value: -7, to: now)
            case .month: return calendar.date(byAdding: .day, value: -30, to: now)
            case .all: return nil
            }
        }
    }

    var category: LogKind.Category?
    var period = Period.all
    var warningsOnly = false
    var search = ""

    func apply(_ events: [LogEvent], now: Date = Date(), calendar: Calendar = .current) -> [LogEvent] {
        let start = period.start(now: now, calendar: calendar)
        let words = search.split(separator: " ")
        return events.filter { event in
            if let category, event.logKind?.category != category { return false }
            if warningsOnly, event.severity != .warning { return false }
            if let start, event.date < start { return false }
            let text = "\(event.title) \(event.name) \(event.subject) \(event.detailText)"
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }
}
