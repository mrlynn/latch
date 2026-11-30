import AppKit

/// The lock icon in the menu bar and its menu.
final class StatusBarController {
    private let statusItem: NSStatusItem
    private weak var appDelegate: AppDelegate?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Latch")
            image?.isTemplate = true
            button.image = image
        }
        buildMenu()
    }

    private func buildMenu() {
        let menu = NSMenu()
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        let log = NSMenuItem(title: "Activity Log…", action: #selector(openLog), keyEquivalent: "")
        let lockAll = NSMenuItem(title: "Lock All Now", action: #selector(lockAllNow), keyEquivalent: "l")
        let quit = NSMenuItem(title: "Quit Latch", action: #selector(quit), keyEquivalent: "q")
        for item in [settings, log, lockAll, quit] { item.target = self }
        menu.addItem(settings)
        menu.addItem(log)
        menu.addItem(lockAll)
        menu.addItem(.separator())
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func openSettings() {
        appDelegate?.openSettings()
    }

    @objc private func openLog() {
        appDelegate?.openActivityLog()
    }

    @objc private func lockAllNow() {
        appDelegate?.lockAllNow()
    }

    @objc private func quit() {
        appDelegate?.quitLatch()
    }
}
