import AppKit
import SwiftUI

/// The Settings window. Asks for the PIN every time it is opened, since it can
/// undo every lock, and closes when the user leaves the Mac.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let hasPIN: () -> Bool
    private let confirmPIN: () -> Bool
    private let recordOpened: () -> Void
    private let makeContent: () -> NSViewController
    private(set) var window: NSWindow?
    private var observer: NSObjectProtocol?
    private var isAsking = false

    init(
        hasPIN: @escaping () -> Bool = PINStore.hasPIN,
        confirmPIN: @escaping () -> Bool = {
            PINPrompt.confirm(
                title: "Open Latch Settings?", info: "Enter your PIN.", button: "Open", context: "open-settings"
            )
        },
        recordOpened: @escaping () -> Void = { ActivityLog.record(.settingsOpened) },
        makeContent: @escaping () -> NSViewController
    ) {
        self.hasPIN = hasPIN
        self.confirmPIN = confirmPIN
        self.recordOpened = recordOpened
        self.makeContent = makeContent
    }

    func open() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        // Without a PIN, this is where one is set.
        if hasPIN() {
            guard confirmPIN() else { return }
        }
        recordOpened()
        let window = NSWindow(contentViewController: makeContent())
        window.title = "Latch Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 460, height: 580))
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        observer = NotificationCenter.default.addObserver(
            forName: Locker.userLeft, object: nil, queue: .main
        ) { [weak self] _ in self?.close() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func close() {
        guard let window else { return }
        // A pairing code must not stay up without its window.
        window.sheets.forEach { window.endSheet($0) }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // Next time asks again.
        window = nil
    }
}
