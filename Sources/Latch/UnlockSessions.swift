import Foundation

/// How long an app stays unlocked after the PIN or Touch ID was accepted.
/// Every choice but `.everyTime` also ends when the app quits or the Mac
/// locks, sleeps, starts the screen saver or switches user.
enum RelockPolicy: Hashable {
    /// Ask once per session.
    case session
    /// Ask again after being away from the app this long.
    case afterMinutes(Int)
    /// Ask whenever the app comes back to the front.
    case everyTime

    static let choices: [RelockPolicy] = [
        .session, .afterMinutes(1), .afterMinutes(5), .afterMinutes(15),
        .afterMinutes(30), .afterMinutes(60), .afterMinutes(240), .everyTime
    ]

    var title: String {
        switch self {
        case .session: return "Once per session"
        case .afterMinutes(let minutes) where minutes % 60 == 0:
            return minutes == 60 ? "After 1 hour away" : "After \(minutes / 60) hours away"
        case .afterMinutes(let minutes):
            return minutes == 1 ? "After 1 minute away" : "After \(minutes) minutes away"
        case .everyTime: return "Every time"
        }
    }

    /// Stored in UserDefaults: minutes, 0 for every time, -1 for the session.
    var storedValue: Int {
        switch self {
        case .session: return -1
        case .afterMinutes(let minutes): return minutes
        case .everyTime: return 0
        }
    }

    /// Anything that is not one of the choices falls back to the default.
    init(storedValue: Int?) {
        self = Self.choices.first { $0.storedValue == storedValue } ?? .session
    }
}

/// Remembers which running apps have been unlocked. Keyed by process, so a
/// relaunched app starts out locked. Uses a clock that keeps counting during
/// sleep and is not affected by changing the system time.
struct UnlockSessions {
    typealias Instant = ContinuousClock.Instant

    /// After unlocking, activation bounces between Latch and the app. Never
    /// lock again that soon, whatever the policy.
    static let grace: Duration = .seconds(2)

    private struct Session {
        let unlockedAt: Instant
        /// When the user left the app, or nil while it is in front.
        var leftAt: Instant?
    }

    private var sessions: [pid_t: Session] = [:]

    mutating func unlock(_ pid: pid_t, now: Instant = .now) {
        sessions[pid] = Session(unlockedAt: now, leftAt: now)
    }

    /// The app came to the front. Only call while it is unlocked.
    mutating func enter(_ pid: pid_t) {
        sessions[pid]?.leftAt = nil
    }

    mutating func leave(_ pid: pid_t, now: Instant = .now) {
        guard sessions[pid]?.leftAt == nil else { return }
        sessions[pid]?.leftAt = now
    }

    mutating func end(_ pid: pid_t) {
        sessions[pid] = nil
    }

    var isEmpty: Bool { sessions.isEmpty }

    mutating func endAll() {
        sessions.removeAll()
    }

    func isUnlocked(_ pid: pid_t, policy: RelockPolicy, now: Instant = .now) -> Bool {
        guard let session = sessions[pid] else { return false }
        if now - session.unlockedAt < Self.grace { return true }
        switch policy {
        case .session:
            return true
        case .afterMinutes(let minutes):
            guard let leftAt = session.leftAt else { return true }
            return now - leftAt < .seconds(minutes * 60)
        case .everyTime:
            return false
        }
    }
}
