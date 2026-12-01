import Foundation

/// What is going wrong with locking from iPhone, for Settings. Kept apart, so
/// one thing working does not hide that another is not.
struct RemoteProblems: Equatable {
    /// Why commands could not be fetched, or answered.
    var fetch: String?
    /// Why the list of apps could not be sent.
    var publish: String?
    var historyUnsaved = false

    var text: String? {
        var lines: [String] = []
        if let fetch { lines.append("iCloud could not be reached and will be retried: \(fetch)") }
        if let publish { lines.append("The list of apps could not be sent to iCloud and will be retried: \(publish)") }
        if historyUnsaved {
            lines.append("Latch could not save which lock commands it has run, and will try again. Until then, an old one could lock your apps again after a restart. It cannot unlock them.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// When to send the list of apps again: not too often, and less often the
/// longer it fails.
struct PublishSchedule {
    static let interval: TimeInterval = 15
    static let longest: TimeInterval = 300

    private(set) var failures = 0
    private var next = Date.distantPast

    func isDue(_ now: Date) -> Bool { now >= next }

    /// Call before each try.
    mutating func started(_ now: Date) { next = now + Self.interval }
    mutating func succeeded() { failures = 0 }
    mutating func failed(_ now: Date) {
        failures += 1
        next = now + min(Self.interval * pow(2, Double(min(failures, 10))), Self.longest)
    }
    /// Something changed that makes it worth trying at once.
    mutating func tryNow() { next = .distantPast }
}
