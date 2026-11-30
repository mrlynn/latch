import Foundation

/// Counts failed unlocks: when to take a photo, and when to make the person
/// at the keyboard wait. Pure state, so it can be tested without a Keychain.
struct FailedAttempts {
    static let photoEvery = 2
    static let lockoutAfter = 5
    static let lockoutDuration: Duration = .seconds(30)

    /// Failures in a row since the last successful unlock.
    private var consecutive = 0
    private var sinceLockout = 0
    private var lockedUntil: ContinuousClock.Instant?

    func isLockedOut(now: ContinuousClock.Instant = .now) -> Bool {
        lockedUntil.map { now < $0 } ?? false
    }

    /// Returns whether this failure calls for a photo.
    mutating func recordWrongPIN(now: ContinuousClock.Instant = .now) -> Bool {
        consecutive += 1
        sinceLockout += 1
        if sinceLockout >= Self.lockoutAfter {
            sinceLockout = 0
            lockedUntil = now + Self.lockoutDuration
        }
        return consecutive % Self.photoEvery == 0
    }

    mutating func recordSuccess() {
        self = FailedAttempts()
    }
}

/// The one place a PIN is checked, so wrong guesses add up no matter which
/// prompt they were typed into (lock prompt, quit prompt, Settings).
/// Main thread only.
final class PINGate {
    enum Result { case correct, wrong, lockedOut }

    static let shared = PINGate()
    private var attempts = FailedAttempts()

    /// `context` names what was being unlocked; it ends up in the photo's name.
    func check(_ pin: String, context: String) -> Result {
        if attempts.isLockedOut() { return .lockedOut }
        if PINStore.verifyPIN(pin) {
            attempts.recordSuccess()
            return .correct
        }
        let needsPhoto = attempts.recordWrongPIN()
        ActivityLog.record(.wrongPIN, subject: context, name: SecurityEvents.name(for: context))
        if attempts.isLockedOut() {
            ActivityLog.record(.lockedOut, subject: context, name: SecurityEvents.name(for: context), [
                "wait": "\(FailedAttempts.lockoutDuration.components.seconds) seconds"
            ])
        }
        if needsPhoto { SecurityEvents.failed(context: context) }
        return attempts.isLockedOut() ? .lockedOut : .wrong
    }

    /// macOS reports this only after rejecting several fingers in a row, so a
    /// single report already counts as repeated failure.
    func touchIDRejected(context: String) {
        ActivityLog.record(.touchIDRejected, subject: context, name: SecurityEvents.name(for: context))
        SecurityEvents.failed(context: context)
    }

    /// Touch ID or a paired iPhone.
    func unlockedWithoutPIN() {
        attempts.recordSuccess()
    }
}
