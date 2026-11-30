import AppKit

/// A modal alert that asks for the PIN until it is right or cancelled.
enum PINPrompt {
    static func confirm(title: String, info: String, button: String, context: String) -> Bool {
        var info = info
        while true {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = info
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            field.placeholderString = "PIN"
            alert.accessoryView = field
            alert.addButton(withTitle: button)
            alert.addButton(withTitle: "Cancel")
            alert.layout()
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            guard !field.stringValue.isEmpty else { continue }
            switch PINGate.shared.check(field.stringValue, context: context) {
            case .correct: return true
            case .wrong: info = "Wrong PIN. Try again."
            case .lockedOut: info = "Too many attempts. Try again in 30 seconds."
            }
        }
    }
}
