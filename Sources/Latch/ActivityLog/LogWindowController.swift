import AppKit
import SwiftUI

/// The activity log window. Asks for the PIN every time it is opened, and
/// closes when the user leaves the Mac.
final class LogWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var observer: NSObjectProtocol?
    private var isAsking = false

    func open() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        if PINStore.hasPIN() {
            guard PINPrompt.confirm(
                title: "Open the activity log?", info: "Enter your PIN.", button: "Open", context: "activity-log"
            ) else { return }
        }
        ActivityLog.record(.logOpened)
        let window = NSWindow(contentViewController: NSHostingController(rootView: LogView(model: LogModel())))
        window.title = "Latch Activity Log"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1080, height: 620))
        window.contentMinSize = NSSize(width: 760, height: 400)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        observer = NotificationCenter.default.addObserver(
            forName: Locker.userLeft, object: nil, queue: .main
        ) { [weak self] _ in self?.window?.close() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // Next time asks again.
        window = nil
    }
}
