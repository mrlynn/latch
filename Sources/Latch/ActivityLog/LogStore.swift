import CryptoKit
import Foundation

/// What proves the log is intact. Kept apart from the log (in the Keychain),
/// so editing the file alone always shows.
struct LogAnchor: Codable, Equatable {
    /// Where the log may begin. Two only while entries are being removed.
    struct Base: Codable, Equatable {
        var seq: Int
        var prev: String
    }
    var key: Data
    var bases: [Base]
    var headSeq: Int
    var headMAC: String

    static func fresh() -> LogAnchor {
        LogAnchor(
            key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) },
            bases: [Base(seq: 1, prev: "")], headSeq: 0, headMAC: ""
        )
    }
}

enum LogAnchorRead { case found(LogAnchor), missing, failed }

protocol LogAnchorStore {
    func read() -> LogAnchorRead
    func write(_ anchor: LogAnchor) -> Bool
}

enum LogIntegrity: Equatable {
    case intact(count: Int)
    /// Entries at or after this one were changed, removed or added.
    case altered(seq: Int)
    /// The newest entries are missing.
    case truncated(lastSeq: Int, expectedSeq: Int)
    /// Entries missing from the beginning.
    case missingStart
    case unverifiable

    var isProblem: Bool {
        if case .intact = self { return false }
        return true
    }
}

/// Append-only file of chained, keyed-hash entries, one JSON object per line.
/// Safe with two copies of Latch running, as happens when one replaces another.
final class LogStore {
    static let defaultDirectory = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Latch/log", isDirectory: true)

    let file: URL
    private let lockFile: URL
    private let directory: URL
    private let anchors: LogAnchorStore

    init(directory: URL = LogStore.defaultDirectory, anchors: LogAnchorStore) {
        self.directory = directory
        self.anchors = anchors
        file = directory.appendingPathComponent("activity.jsonl")
        lockFile = directory.appendingPathComponent(".lock")
    }

    struct LogError: Error, Equatable {
        var text: String
    }

    // MARK: - Writing

    @discardableResult
    func append(
        _ kind: LogKind, subject: String = "", name: String = "", detail: [String: String] = [:], date: Date = Date()
    ) throws -> LogEvent {
        try locked { try appendLocked(kind, subject: subject, name: name, detail: detail, date: date) }
    }

    /// Removes entries older than `cutoff`, and records that it did.
    @discardableResult
    func prune(before cutoff: Date, now: Date = Date()) throws -> Int {
        try locked {
            let events = try readLines().map(decode)
            // Oldest first, and only a leading run: the chain stays whole.
            let count = events.prefix { ($0?.date ?? .distantFuture) < cutoff }.count
            // Keep the last entry, so the chain always continues from the file.
            let dropped = min(count, events.count - 1)
            guard dropped > 0, let first = events[dropped] else { return 0 }
            guard verifyLocked().isProblem == false else { throw LogError(text: "The log does not verify.") }
            try rewrite(Array(try readLines().dropFirst(dropped)), base: .init(seq: first.seq, prev: first.prev))
            try appendLocked(.logPruned, subject: "", name: "", detail: ["removed": String(dropped)], date: now)
            return dropped
        }
    }

    /// Empties the log. What remains is one entry saying so.
    func clear(now: Date = Date()) throws {
        try locked {
            let lines = try readLines()
            let wasIntact = !verifyLocked().isProblem
            var anchor = try loadAnchor()
            let last = lines.last.flatMap(decode)
            let base = LogAnchor.Base(
                seq: max(anchor.headSeq, last?.seq ?? 0) + 1, prev: last?.mac ?? anchor.headMAC
            )
            // Accept both until the file is replaced.
            anchor.bases.append(base)
            try save(anchor)
            try replaceFile([])
            anchor.bases = [base]
            anchor.headSeq = base.seq - 1
            anchor.headMAC = base.prev
            try save(anchor)
            try appendLocked(.logCleared, subject: "", name: "", detail: [
                "removed": String(lines.count), "verified before": wasIntact ? "yes" : "no"
            ], date: now)
        }
    }

    // MARK: - Reading

    /// Oldest first. Lines that cannot be read are skipped; verify() reports them.
    func events() -> [LogEvent] {
        (try? locked { try readLines().compactMap(decode) }) ?? []
    }

    func lastEvent() -> LogEvent? {
        (try? locked { try lastLine().flatMap(decode) }) ?? nil
    }

    func verify() -> LogIntegrity {
        (try? locked { verifyLocked() }) ?? .unverifiable
    }

    // MARK: - Private, all called with the lock held

    @discardableResult
    private func appendLocked(
        _ kind: LogKind, subject: String, name: String, detail: [String: String], date: Date
    ) throws -> LogEvent {
        var anchor = try loadAnchor()
        let tail = try lastLine()
        let last = tail.flatMap(decode)
        // After damage, go on from the anchor: the gap stays visible, and new
        // entries are still recorded and still chained to each other.
        var event = LogEvent(
            seq: max(last?.seq ?? 0, anchor.headSeq) + 1, time: LogEvent.format(date), kind: kind.rawValue,
            subject: subject, name: name, detail: detail,
            prev: (last?.seq ?? -1) >= anchor.headSeq ? (last?.mac ?? "") : anchor.headMAC, mac: ""
        )
        event.mac = Self.mac(event, key: anchor.key)
        var line = try JSONEncoder.log.encode(event)
        line.append(0x0A)
        // A line cut short by a crash must not swallow this one.
        if let end = try lastByte(), end != 0x0A { line.insert(0x0A, at: 0) }

        if !FileManager.default.fileExists(atPath: file.path) { try replaceFile([]) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
        // The file first: an entry the anchor has not seen yet is still
        // signed, while an anchor ahead of the file would look like tampering.
        anchor.headSeq = event.seq
        anchor.headMAC = event.mac
        try save(anchor)
        return event
    }

    private func verifyLocked() -> LogIntegrity {
        let anchor: LogAnchor
        switch anchors.read() {
        case .found(let found): anchor = found
        case .missing: return FileManager.default.fileExists(atPath: file.path) ? .unverifiable : .intact(count: 0)
        case .failed: return .unverifiable
        }
        guard let lines = try? readLines() else { return .unverifiable }
        guard !lines.isEmpty else {
            let isExpected = anchor.bases.contains { $0.seq == anchor.headSeq + 1 }
            return isExpected ? .intact(count: 0) : .truncated(lastSeq: 0, expectedSeq: anchor.headSeq)
        }
        var previous: LogEvent?
        for line in lines {
            let expected = (previous?.seq ?? 0) + 1
            guard let event = decode(line), event.mac == Self.mac(event, key: anchor.key) else {
                return .altered(seq: expected)
            }
            if let previous {
                guard event.seq == expected, event.prev == previous.mac else { return .altered(seq: expected) }
            } else if !anchor.bases.contains(LogAnchor.Base(seq: event.seq, prev: event.prev)) {
                return .missingStart
            }
            previous = event
        }
        guard let last = previous else { return .unverifiable }
        if last.seq < anchor.headSeq { return .truncated(lastSeq: last.seq, expectedSeq: anchor.headSeq) }
        if last.seq == anchor.headSeq, last.mac != anchor.headMAC { return .altered(seq: last.seq) }
        return .intact(count: lines.count)
    }

    private func rewrite(_ lines: [Data], base: LogAnchor.Base) throws {
        var anchor = try loadAnchor()
        anchor.bases.append(base)
        try save(anchor)
        try replaceFile(lines)
        anchor.bases = [base]
        try save(anchor)
    }

    private func replaceFile(_ lines: [Data]) throws {
        var data = Data()
        for line in lines {
            data.append(line)
            data.append(0x0A)
        }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func readLines() throws -> [Data] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Data(contentsOf: file).split(separator: 0x0A).map { Data($0) }
    }

    /// Without reading the whole file.
    private func lastLine() throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var window: UInt64 = 16 * 1024
        while true {
            let start = size > window ? size - window : 0
            try handle.seek(toOffset: start)
            let data = try handle.readToEnd() ?? Data()
            let parts = data.split(separator: 0x0A)
            // The first part may be cut off unless it starts the file.
            if parts.count > 1 || start == 0 { return parts.last.map { Data($0) } }
            window *= 4
        }
    }

    private func lastByte() throws -> UInt8? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size > 0 else { return nil }
        try handle.seek(toOffset: size - 1)
        return try handle.read(upToCount: 1)?.first
    }

    private func decode(_ line: Data) -> LogEvent? { try? JSONDecoder().decode(LogEvent.self, from: line) }

    private func loadAnchor() throws -> LogAnchor {
        switch anchors.read() {
        case .found(let anchor): return anchor
        case .missing:
            let anchor = LogAnchor.fresh()
            try save(anchor)
            return anchor
        // A new key here would make every existing entry look forged.
        case .failed: throw LogError(text: "The Keychain could not be read.")
        }
    }

    private func save(_ anchor: LogAnchor) throws {
        guard anchors.write(anchor) else { throw LogError(text: "The Keychain could not be changed.") }
    }

    static func mac(_ event: LogEvent, key: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: event.signedData, using: SymmetricKey(data: key)))
            .base64EncodedString()
    }

    /// Across processes, and across threads since each call opens its own.
    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw LogError(text: "The log could not be locked.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw LogError(text: "The log could not be locked.") }
        return try body()
    }
}

extension JSONEncoder {
    static var log: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
