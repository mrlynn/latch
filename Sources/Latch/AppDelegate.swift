import AppKit
import ApplicationServices
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let locker = Locker()
    private var statusBar: StatusBarController?
    private var settingsWindow: NSWindow?
    private var isPromptingToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "touchIDEnabled": true,
            "requirePINToQuit": true,
            IntruderCamera.enabledKey: true
        ])
        // Menu bar only, no Dock icon.
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = makeMainMenu()
        statusBar = StatusBarController(appDelegate: self)
        locker.start()
        requestAccessibilityIfNeeded()
        IntruderCamera.requestAccessIfNeeded()
        // First run: there is no PIN yet, so open Settings to set one.
        if !PINStore.hasPIN() {
            openSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        locker.stop()
    }

    func openSettings() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SettingsView(locker: locker)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Latch Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 460, height: 580))
        window.center()
        window.isReleasedWhenClosed = false
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func lockAllNow() {
        locker.lockAllNow()
    }

    func quitLatch() {
        NSApp.terminate(nil)
    }

    /// When "require PIN to quit" is on, the PIN is required first, so someone
    /// cannot just quit the locker to bypass it. Checked here rather than in
    /// the menu item so a quit request from another app is covered too.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Never hold up logout, restart or shutdown; those carry a reason.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil {
            return .terminateNow
        }
        guard UserDefaults.standard.bool(forKey: "requirePINToQuit"), PINStore.hasPIN() else {
            return .terminateNow
        }
        guard !isPromptingToQuit else { return .terminateCancel }
        isPromptingToQuit = true
        defer { isPromptingToQuit = false }
        return confirmQuitWithPIN() ? .terminateNow : .terminateCancel
    }

    private func confirmQuitWithPIN() -> Bool {
        var info = "Enter your PIN to quit. Locked apps stay unlocked until Latch runs again."
        while true {
            let alert = NSAlert()
            alert.messageText = "Quit Latch?"
            alert.informativeText = info
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            field.placeholderString = "PIN"
            alert.accessoryView = field
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            alert.layout()
            alert.window.initialFirstResponder = field
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            guard !field.stringValue.isEmpty else { continue }
            switch PINGate.shared.check(field.stringValue, context: "quit-latch") {
            case .correct: return true
            case .wrong: info = "Wrong PIN. Try again."
            case .lockedOut: info = "Too many attempts. Try again in 30 seconds."
            }
        }
    }

    /// Menu bar apps show no main menu, but text fields still need one for
    /// Cut, Copy, Paste and Select All to work, and windows for Close.
    private func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let main = NSMenu()
        main.addItem(NSMenuItem()) // application menu slot
        for submenu in [edit, window] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }

    /// Asks once, on first launch, for Accessibility access so Latch can
    /// hide locked apps reliably. The core lock works without it; this is
    /// the fallback path in Locker.minimizeWindows(of:).
    private func requestAccessibilityIfNeeded() {
        guard !AXIsProcessTrusted() else { return }
        guard !UserDefaults.standard.bool(forKey: "didPromptAccessibility") else { return }
        UserDefaults.standard.set(true, forKey: "didPromptAccessibility")
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
}
