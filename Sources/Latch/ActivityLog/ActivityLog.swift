import Foundation
import os

private struct KeychainAnchors: LogAnchorStore {
    private let item = KeychainItem(account: "activity-log")

    func read() -> LogAnchorRead {
        switch item.read() {
        case .missing: return .missing
        case .failed: return .failed
        case .found(let data):
            return (try? JSONDecoder().decode(LogAnchor.self, from: data)).map(LogAnchorRead.found) ?? .failed
        }
    }

    func write(_ anchor: LogAnchor) -> Bool {
        (try? JSONEncoder().encode(anchor)).map(item.write) ?? false
    }
}

enum LogRetention: Int, CaseIterable {
    case days30 = 30, days90 = 90, year = 365, forever = 0

    private static let key = "logRetentionDays"

    var title: String {
        switch self {
        case .days30: return "30 days"
        case .days90: return "90 days"
        case .year: return "1 year"
        case .forever: return "Forever"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> LogRetention {
        (defaults.object(forKey: key) as? Int).flatMap(LogRetention.init) ?? .year
    }

    func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.key) }
}

/// Records what happens, in the background and in order. Any thread.
final class ActivityLog {
    static let shared = ActivityLog()
    static let didChange = Notification.Name("LatchActivityLogDidChange")

    private struct Pending {
        let kind: LogKind, subject: String, name: String, detail: [String: String], date: Date
    }

    private static let maxPending = 1000

    let store: LogStore
    private let queue = DispatchQueue(label: "com.mlynn.latch.log")
    private let logger = Logger(subsystem: "com.mlynn.latch", category: "activity")
    /// Waiting because the Keychain or disk could not be used. On `queue`.
    private var pending: [Pending] = []
    private var pruneTimer: Timer?

    init(store: LogStore = LogStore(anchors: KeychainAnchors())) { self.store = store }

    static func record(_ kind: LogKind, subject: String = "", name: String = "", _ detail: [String: String] = [:]) {
        shared.record(kind, subject: subject, name: name, detail)
    }

    /// Records a change of setting. No-op if nothing changed.
    static func setting(_ name: String, from old: String, to new: String) {
        guard old != new else { return }
        record(.settingChanged, name: name, ["from": old, "to": new])
    }

    static func setting(_ name: String, to isOn: Bool) {
        setting(name, from: isOn ? "off" : "on", to: isOn ? "on" : "off")
    }

    func record(_ kind: LogKind, subject: String = "", name: String = "", _ detail: [String: String] = [:]) {
        let entry = Pending(kind: kind, subject: subject, name: name, detail: detail, date: Date())
        // Also in Console, without names: others can read that.
        logger.log("\(kind.rawValue, privacy: .public)")
        queue.async {
            self.pending.append(entry)
            if self.pending.count > Self.maxPending { self.pending.removeFirst() }
            self.writePending()
        }
    }

    /// Waits for everything recorded so far, as when quitting.
    func flush() { queue.sync { writePending() } }

    /// Notes how the previous run ended, then that this one started.
    func recordStart(isTakingOver: Bool, _ detail: [String: String]) {
        queue.sync {
            let last = store.lastEvent()
            let ended: Set<LogKind> = [.quit, .handedOver]
            guard !isTakingOver, let last, !(last.logKind.map(ended.contains) ?? false) else { return }
            var detail = ["last entry": last.time]
            if let boot = Self.bootDate, last.date < boot { detail["note"] = "the Mac restarted since" }
            pending.append(Pending(kind: .endedUnexpectedly, subject: "", name: "", detail: detail, date: Date()))
        }
        record(.started, detail)
        prune()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 86_400, repeats: true) { [weak self] _ in self?.prune() }
    }

    func prune() {
        let retention = LogRetention.load()
        guard retention != .forever else { return }
        queue.async {
            let cutoff = Date().addingTimeInterval(-Double(retention.rawValue) * 86_400)
            do {
                if try self.store.prune(before: cutoff) > 0 { self.announce() }
            } catch {
                self.logger.error("prune failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Reads and checks off the main thread.
    func load(_ done: @escaping ([LogEvent], LogIntegrity) -> Void) {
        queue.async {
            self.writePending()
            let events = self.store.events(), integrity = self.store.verify()
            DispatchQueue.main.async { done(events, integrity) }
        }
    }

    func clear(_ done: @escaping (Bool) -> Void) {
        queue.async {
            self.writePending()
            let ok = (try? self.store.clear()) != nil
            self.announce()
            DispatchQueue.main.async { done(ok) }
        }
    }

    private func writePending() {
        var wrote = false
        // Only for new entries: the viewer reloads on this, and loading ends
        // up here too, so announcing every time would never stop.
        defer { if wrote { announce() } }
        while let next = pending.first {
            do {
                try store.append(next.kind, subject: next.subject, name: next.name, detail: next.detail, date: next.date)
                pending.removeFirst()
                wrote = true
            } catch {
                // Tried again with the next entry.
                logger.error("write failed: \(String(describing: error), privacy: .public)")
                return
            }
        }
    }

    private func announce() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    private static var bootDate: Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(time.tv_sec))
    }
}

/// How an app was unlocked.
enum UnlockMethod {
    case pin, touchID
    case phone(PairedPhone)

    var detail: [String: String] {
        switch self {
        case .pin: return ["method": "PIN"]
        case .touchID: return ["method": "Touch ID"]
        case .phone(let phone): return ["method": "iPhone", "device": phone.name, "device id": phone.id]
        }
    }
}
