import AppKit

/// What happens when someone opens a locked app or keeps failing to unlock:
/// a photo, an alert, both or neither, depending on Settings.
enum SecurityEvents {
    static func opened(_ app: NSRunningApplication) {
        let alertID = AlertSender.shared.send(.opened, appName: app.localizedName ?? "An app")
        IntruderCamera.shared.captureAccess(context: app.bundleIdentifier ?? "unknown-app") {
            attach($0, to: alertID)
        }
    }

    /// `context` is a bundle identifier, or one of Latch's own prompts.
    static func failed(context: String) {
        let alertID = AlertSender.shared.send(.failed, appName: name(for: context))
        IntruderCamera.shared.captureFailure(context: context) { attach($0, to: alertID) }
    }

    private static func attach(_ photo: URL, to alertID: String?) {
        guard let alertID else { return }
        AlertSender.shared.attach(photo, to: alertID)
    }

    private static func name(for context: String) -> String {
        switch context {
        case "quit-latch", "latch-settings", "add-iphone": return "Latch"
        default: return ProtectedApp(bundleIdentifier: context).name
        }
    }
}
