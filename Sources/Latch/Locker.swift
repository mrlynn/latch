import AppKit
import ApplicationServices

/// A protected app, resolved from its bundle identifier.
struct ProtectedApp: Identifiable, Hashable {
    let bundleIdentifier: String
    var id: String { bundleIdentifier }

    var name: String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
           let bundle = Bundle(url: url),
           let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String {
            return name
        }
        return bundleIdentifier
    }

    var icon: NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage()
    }
}

/// Watches for protected apps coming to the front, hides them, and shows
/// the lock window. Unlocking unhides the app and brings it back.
///
/// This is a deterrent for casual access on an unlocked Mac, not security:
/// anyone who can quit Latch (or kill it in Activity Monitor) bypasses it.
final class Locker: ObservableObject {
    @Published private(set) var protectedApps: [ProtectedApp] = []

    /// How long unlocked apps stay unlocked. Changing it ends every session,
    /// so loosening it does not open apps that were due to lock.
    @Published var relockPolicy: RelockPolicy {
        didSet {
            guard relockPolicy != oldValue else { return }
            UserDefaults.standard.set(relockPolicy.storedValue, forKey: Self.relockKey)
            ActivityLog.setting("Ask again", from: oldValue.title, to: relockPolicy.title)
            sessions.endAll()
        }
    }

    private struct Concealment {
        let app: NSRunningApplication
        /// Hidden apps are watched this long; each reappearance starts over.
        var until: Date
        var visibleChecks = 0
    }

    private static let concealInterval: TimeInterval = 0.1
    private static let concealDuration: TimeInterval = 10
    /// Checks in a row before falling back to minimizing, about a second.
    private static let checksBeforeMinimizing = 10

    /// Posted when the user leaves the Mac or locks everything. Closes the
    /// windows that needed the PIN.
    static let userLeft = Notification.Name("LatchUserLeft")
    static let didUnlock = Notification.Name("LatchDidUnlock")

    private static let relockKey = "relockPolicy"
    private let defaultsKey = "protectedBundleIdentifiers"
    private var pendingApp: NSRunningApplication?
    private var isLocked = false
    private var sessions = UnlockSessions()
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var isScreenLocked = false
    private lazy var lockWindow = LockWindowController(locker: self)
    /// Until then, another app coming to the front is taken to be macOS
    /// picking a successor for the app we just hid, not the user switching.
    private var ignoreSwitchesUntil = Date.distantPast
    /// Locked apps being kept hidden, see conceal(_:).
    private var concealed: [pid_t: Concealment] = [:]
    private var concealTimer: Timer?
    /// Windows we minimized ourselves, so unlocking restores only those.
    private var minimizedWindows: [pid_t: [AXUIElement]] = [:]

    init() {
        relockPolicy = RelockPolicy(storedValue: UserDefaults.standard.object(forKey: Self.relockKey) as? Int)
        load()
    }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.handleActivation($1) }
        observe(workspace, NSWorkspace.didDeactivateApplicationNotification) { $0.handleDeactivation($1) }
        observe(workspace, NSWorkspace.didLaunchApplicationNotification) { $0.handleAppearance($1) }
        observe(workspace, NSWorkspace.didUnhideApplicationNotification) { $0.handleAppearance($1) }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { $0.handleTermination($1) }

        // Leaving the Mac ends every unlock session. The screen saver and
        // display sleep count on their own: macOS may lock only some time
        // after they start, or not at all.
        let distributed = DistributedNotificationCenter.default()
        let wentAway = [
            (workspace, NSWorkspace.willSleepNotification, "Mac went to sleep"),
            (workspace, NSWorkspace.screensDidSleepNotification, "display went to sleep"),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, "another user switched in"),
            (distributed, Notification.Name("com.apple.screensaver.didstart"), "screen saver started")
        ]
        let cameBack = [
            (workspace, NSWorkspace.didWakeNotification),
            (workspace, NSWorkspace.screensDidWakeNotification),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification),
            (distributed, Notification.Name("com.apple.screensaver.didstop"))
        ]
        for (center, name, reason) in wentAway {
            observe(center, name) { locker, _ in locker.endSessionsAndHide(reason) }
        }
        for (center, name) in cameBack {
            observe(center, name) { locker, _ in locker.lockAfterReturn() }
        }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { locker, _ in
            locker.isScreenLocked = true
            locker.endSessionsAndHide("screen locked")
        }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { locker, _ in
            locker.isScreenLocked = false
            locker.lockAfterReturn()
        }

        // A protected app may already be frontmost when Latch starts.
        // Others may have been unlocked by a Latch that was killed.
        lockFrontmostIfNeeded()
        hideLockedApps()
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ handler: @escaping (Locker, Notification) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            if let self { handler(self, note) }
        }
        observers.append((center, token))
    }

    func stop() {
        observers.forEach { $0.center.removeObserver($0.token) }
        observers.removeAll()
        concealed.removeAll()
        updateConcealTimer()
        Array(minimizedWindows.keys).forEach(restoreMinimizedWindows)
    }

    // MARK: - Protected apps

    func isProtected(_ bundleIdentifier: String) -> Bool {
        protectedApps.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    func addApp(bundleIdentifier: String) {
        guard !isProtected(bundleIdentifier) else { return }
        let app = ProtectedApp(bundleIdentifier: bundleIdentifier)
        protectedApps.append(app)
        save()
        ActivityLog.record(.appProtected, subject: bundleIdentifier, name: app.name)
    }

    func removeApp(bundleIdentifier: String) {
        protectedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
        save()
        ActivityLog.record(
            .appUnprotected, subject: bundleIdentifier, name: ProtectedApp(bundleIdentifier: bundleIdentifier).name
        )
        // Adding it back later must not find it still unlocked.
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier) {
            sessions.end(app.processIdentifier)
            concealed[app.processIdentifier] = nil
        }
        // Do not leave an app we no longer protect stuck behind the card.
        if let app = pendingApp, app.bundleIdentifier == bundleIdentifier {
            isLocked = false
            pendingApp = nil
            dismissLockWindow()
            restoreMinimizedWindows(of: app.processIdentifier)
            app.unhide()
        }
    }

    // MARK: - Locking

    /// Hides every running protected app now. The frontmost one gets the
    /// lock window; the rest lock when they are next activated.
    func lockAllNow() {
        // Without a PIN there would be no way to unlock again.
        guard PINStore.hasPIN() else { return }
        ActivityLog.record(.lockedAll)
        hideAndLockAll()
    }

    /// A command from a paired iPhone.
    func lock(_ command: RemoteCommand, for phone: PairedPhone) -> RemoteReply.Result {
        command.action == RemoteCommand.lockApp ? lockApp(command.appID, for: phone) : lockAll(for: phone)
    }

    private func lockApp(_ id: String, for phone: PairedPhone) -> RemoteReply.Result {
        guard PINStore.hasPIN() else { return .noPIN }
        guard isProtected(id) else { return .notProtected }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == id }
        let result: RemoteReply.Result = apps.contains(where: isExposed) ? .locked : .alreadyLocked
        ActivityLog.record(.remoteLocked, subject: phone.id, name: phone.name, [
            "app": ProtectedApp(bundleIdentifier: id).name, "result": result.rawValue
        ])
        NotificationCenter.default.post(name: Self.userLeft, object: nil)
        // A code on screen must not unlock what was just locked.
        if pendingApp?.bundleIdentifier == id { lockWindow.userLeft() }
        apps.forEach { sessions.end($0.processIdentifier) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for app in apps {
            if app.processIdentifier == front, !isScreenLocked, Self.isOnScreen {
                lock(app)
            } else {
                conceal(app)
            }
        }
        return result
    }

    /// What Latch Remote shows.
    var remoteApps: [RemoteStatus.App] {
        let exposed = Set(NSWorkspace.shared.runningApplications.filter(isExposed).compactMap(\.bundleIdentifier))
        return protectedApps.map {
            RemoteStatus.App(id: $0.bundleIdentifier, name: $0.name, isExposed: exposed.contains($0.bundleIdentifier))
        }
    }

    private func isExposed(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier, isProtected(id) else { return false }
        return isUnlocked(app) || !app.isHidden
    }

    /// Lock All from a paired iPhone.
    private func lockAll(for phone: PairedPhone) -> RemoteReply.Result {
        // Without a PIN there would be no way to unlock again.
        guard PINStore.hasPIN() else { return .noPIN }
        let result: RemoteReply.Result = isExposed ? .locked : .alreadyLocked
        ActivityLog.record(.remoteLocked, subject: phone.id, name: phone.name, ["result": result.rawValue])
        if isScreenLocked || !Self.isOnScreen {
            // A prompt would come up behind the login screen. It appears
            // when the user is back, as after any lock.
            NotificationCenter.default.post(name: Self.userLeft, object: nil)
            sessions.endAll()
            lockWindow.userLeft()
            hideLockedApps()
        } else {
            hideAndLockAll()
        }
        return result
    }

    /// Whether any protected app could be seen or opened without unlocking.
    var isExposed: Bool {
        !sessions.isEmpty || NSWorkspace.shared.runningApplications.contains(where: isExposed)
    }

    /// Asked directly: Latch may have started after the screen was locked.
    private static var isOnScreen: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
            && session[kCGSessionOnConsoleKey as String] as? Bool != false
    }

    private func hideAndLockAll() {
        NotificationCenter.default.post(name: Self.userLeft, object: nil)
        // A code on screen must not unlock what was just locked.
        lockWindow.userLeft()
        sessions.endAll()
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, isProtected(id) else { continue }
            if app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier {
                lock(app)
            } else {
                conceal(app)
            }
        }
    }

    func unlock(with method: UnlockMethod) {
        guard let app = pendingApp else { return }
        log(.unlocked, app, method.detail)
        sessions.unlock(app.processIdentifier)
        NotificationCenter.default.post(name: Self.didUnlock, object: nil)
        concealed[app.processIdentifier] = nil
        isLocked = false
        pendingApp = nil
        dismissLockWindow()
        restoreMinimizedWindows(of: app.processIdentifier)
        app.unhide()
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: app)
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        // Activation is only a request; ask LaunchServices if it was ignored.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !app.isTerminated, !app.isActive, let url = app.bundleURL else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
    }

    /// Closes the prompt without unlocking. The app stays hidden and is asked
    /// about again the next time it comes to the front.
    func cancelUnlock() {
        guard let app = pendingApp else { return }
        if lockWindow.isShowing { log(.unlockCancelled, app) }
        isLocked = false
        pendingApp = nil
        dismissLockWindow()
        conceal(app)
    }

    func dismissLockWindow() {
        lockWindow.hide()
    }

    // MARK: - Private

    private func handleActivation(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier else { return }
        // Ignore our own activation; the lock window belongs to us.
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return }
        // Still unlocked, which includes the activation unlocking just caused.
        let mustLock = isProtected(id) && !isUnlocked(app)
        if !mustLock { sessions.enter(app.processIdentifier) }
        let causedByHiding = isLocked && Date() < ignoreSwitchesUntil
            && app.processIdentifier != pendingApp?.processIdentifier
        if causedByHiding {
            // Keep the card for the app the user actually opened.
            if mustLock { conceal(app) }
            lockWindow.bringToFront()
        } else if mustLock {
            lock(app, opened: true)
        } else if isLocked, app.activationPolicy == .regular {
            // Background agents (the Touch ID dialog among them) do not count
            // as switching away.
            // The user switched to something else while locked. Hide the
            // card, keep the protected app hidden. It locks again on return.
            if lockWindow.isShowing, let pendingApp { log(.switchedAway, pendingApp, ["to": app.localizedName ?? id]) }
            dismissLockWindow()
        }
    }

    private func handleDeactivation(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        sessions.leave(app.processIdentifier)
    }

    /// A locked app launched, or came out of hiding without being activated.
    private func handleAppearance(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, isProtected(id), !isUnlocked(app), PINStore.hasPIN() else { return }
        conceal(app)
    }

    private func log(_ kind: LogKind, _ app: NSRunningApplication, _ detail: [String: String] = [:]) {
        ActivityLog.record(kind, subject: app.bundleIdentifier ?? "", name: app.localizedName ?? "", detail)
    }

    private func isUnlocked(_ app: NSRunningApplication) -> Bool {
        sessions.isUnlocked(app.processIdentifier, policy: relockPolicy)
    }

    /// For when no activation is coming to lock the app already in front:
    /// Latch just started, or the Mac woke up or was unlocked.
    private func lockFrontmostIfNeeded() {
        // Behind the login screen; done once that is gone.
        guard !isScreenLocked,
              let front = NSWorkspace.shared.frontmostApplication,
              let id = front.bundleIdentifier, isProtected(id), !isUnlocked(front) else { return }
        lock(front)
    }

    /// The user left the Mac. Apps are hidden now, not just locked, so their
    /// windows cannot be read behind another app by whoever comes back.
    private func endSessionsAndHide(_ reason: String) {
        NotificationCenter.default.post(name: Self.userLeft, object: nil)
        // Several of these arrive together; the first one ends the sessions.
        if !sessions.isEmpty { ActivityLog.record(.sessionsEnded, ["reason": reason]) }
        sessions.endAll()
        lockWindow.userLeft()
        hideLockedApps()
    }

    /// Hides again in case hiding did not take while the screen was off, and
    /// asks for the PIN if a protected app is in front.
    private func lockAfterReturn() {
        guard !isScreenLocked else { return }
        lockFrontmostIfNeeded()
        hideLockedApps()
    }

    private func hideLockedApps() {
        // Without a PIN nothing is ever locked.
        guard PINStore.hasPIN() else { return }
        for app in NSWorkspace.shared.runningApplications where !app.isHidden {
            guard let id = app.bundleIdentifier, isProtected(id), !isUnlocked(app) else { continue }
            conceal(app)
        }
    }

    private func handleTermination(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        minimizedWindows[app.processIdentifier] = nil
        concealed[app.processIdentifier] = nil
        sessions.end(app.processIdentifier)
        if app.processIdentifier == pendingApp?.processIdentifier {
            isLocked = false
            pendingApp = nil
            dismissLockWindow()
        }
    }

    private func lock(_ app: NSRunningApplication, opened: Bool = false) {
        // Without a PIN there would be no way to unlock again.
        guard PINStore.hasPIN() else { return }
        sessions.end(app.processIdentifier)
        pendingApp = app
        isLocked = true
        lockWindow.coverScreen()
        conceal(app)
        lockWindow.show(for: app, opened: opened)
    }

    /// Hides the app and keeps it hidden. Hiding once is not enough: an app
    /// that is still launching can ignore it, or obey and then show its
    /// windows anyway. Watched while its prompt is up, and for a while after
    /// it last had to be hidden.
    private func conceal(_ app: NSRunningApplication) {
        let until = Date().addingTimeInterval(Self.concealDuration)
        concealed[app.processIdentifier, default: Concealment(app: app, until: until)].until = until
        hide(app)
        updateConcealTimer()
    }

    private func hide(_ app: NSRunningApplication) {
        ignoreSwitchesUntil = Date().addingTimeInterval(1.0)
        app.hide()
    }

    private func updateConcealTimer() {
        if concealed.isEmpty {
            concealTimer?.invalidate()
            concealTimer = nil
        } else if concealTimer == nil {
            let timer = Timer(timeInterval: Self.concealInterval, repeats: true) { [weak self] _ in
                self?.enforceConcealment()
            }
            // Also while a menu or an alert is open.
            RunLoop.main.add(timer, forMode: .common)
            concealTimer = timer
        }
    }

    private func enforceConcealment() {
        for (pid, var entry) in concealed {
            let app = entry.app
            guard !app.isTerminated, let id = app.bundleIdentifier, isProtected(id), !isUnlocked(app) else {
                concealed[pid] = nil
                continue
            }
            if app.isHidden {
                entry.visibleChecks = 0
                let hasPrompt = isLocked && pendingApp?.processIdentifier == pid
                concealed[pid] = hasPrompt || Date() < entry.until ? entry : nil
                continue
            }
            hide(app)
            entry.until = Date().addingTimeInterval(Self.concealDuration)
            entry.visibleChecks += 1
            if entry.visibleChecks % Self.checksBeforeMinimizing == 0 { minimizeWindows(of: pid) }
            concealed[pid] = entry
        }
        updateConcealTimer()
    }

    /// Undo minimizeWindows(of:): without this, an app locked via the
    /// Accessibility fallback comes back with its windows still minimized.
    private func restoreMinimizedWindows(of pid: pid_t) {
        guard let windows = minimizedWindows.removeValue(forKey: pid) else { return }
        for window in windows {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
    }

    /// Fallback if hiding did not take: minimize the app's windows via
    /// Accessibility. Skipped silently when access has not been granted.
    private func minimizeWindows(of pid: pid_t) {
        guard AXIsProcessTrusted() else { return }
        let element = AXUIElementCreateApplication(pid)
        // Do not let an unresponsive app freeze Latch.
        AXUIElementSetMessagingTimeout(element, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for window in windows {
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            if (minimized as? Bool) == true { continue }
            if AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success {
                minimizedWindows[pid, default: []].append(window)
            }
        }
    }

    private func load() {
        let ids = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        protectedApps = ids.map(ProtectedApp.init)
    }

    private func save() {
        UserDefaults.standard.set(protectedApps.map(\.bundleIdentifier), forKey: defaultsKey)
    }
}
