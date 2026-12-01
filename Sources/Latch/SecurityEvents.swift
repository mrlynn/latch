import AppKit

/// What happens when someone opens a locked app or keeps failing to unlock:
/// a photo, an alert, both or neither, depending on Settings.
enum SecurityEvents {
    static func opened(_ app: NSRunningApplication) {
        let alertID = AlertSender.shared.send(
            .opened, appName: app.localizedName ?? "An app", appID: app.bundleIdentifier
        )
        IntruderCamera.shared.captureAccess(context: app.bundleIdentifier ?? "unknown-app") {
            attach($0, to: alertID)
        }
    }

    /// `context` is a bundle identifier, or one of Latch's own prompts.
    static func failed(context: String) {
        let alertID = AlertSender.shared.send(.failed, appName: name(for: context), appID: appID(for: context))
        IntruderCamera.shared.captureFailure(context: context) { attach($0, to: alertID) }
    }

    private static func attach(_ photo: URL, to alertID: String?) {
        guard let alertID else { return }
        AlertSender.shared.attach(photo, to: alertID)
    }

    /// nil for Latch's own prompts, which are not bundle identifiers.
    static func appID(for context: String) -> String? {
        ["quit-latch", "latch-settings", "open-settings", "remote-lock", "add-iphone", "activity-log", "unknown-app"]
            .contains(context) ? nil : context
    }

    static func name(for context: String) -> String {
        switch context {
        case "quit-latch": return "Latch (quit)"
        case "latch-settings": return "Latch (change PIN)"
        case "open-settings": return "Latch (settings)"
        case "remote-lock": return "Latch (lock from iPhone)"
        case "add-iphone": return "Latch (add iPhone)"
        case "activity-log": return "Latch (activity log)"
        default: return ProtectedApp(bundleIdentifier: context).name
        }
    }
}
