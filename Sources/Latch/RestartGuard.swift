import AppKit
import ServiceManagement

/// Has launchd restart Latch when it is killed or crashes. Quitting normally
/// (exit status 0) does not restart it.
///
/// launchd only watches a process it started itself. So a copy opened any
/// other way asks launchd to start one and then exits ("hands over").
/// Main thread only.
enum RestartGuard {
    static let label = "com.mlynn.latch.agent"
    private static let plistName = "\(label).plist"
    private static let enabledKey = "restartIfKilled"
    private static let pathKey = "restartAgentPath"
    private static let repairDelay: TimeInterval = 15
    private static var service: SMAppService { .agent(plistName: plistName) }

    /// Set while a copy that is being replaced quits, which needs no PIN
    /// because the replacement is already running.
    private(set) static var isHandingOver = false

    /// Needs Latch.app with the agent inside, not the bare SwiftPM binary.
    static var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && FileManager.default.fileExists(
            atPath: Bundle.main.bundlePath + "/Contents/Library/LaunchAgents/" + plistName
        )
    }

    /// What the user chose in Settings.
    static var isWanted: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static var needsApproval: Bool { isWanted && service.status == .requiresApproval }

    /// Wanted and allowed, yet launchd is not running this copy, so a kill
    /// would not be undone.
    static var isUnwatched: Bool {
        isSupported && isWanted && !isActive && !isBeingDebugged && service.status != .requiresApproval
    }

    /// True if launchd started this process, so a kill will be undone.
    static var isActive: Bool {
        ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label
    }

    // MARK: - Launch

    /// Call before anything else at launch. True means a copy run by launchd
    /// is up and this one should exit. If launchd will not cooperate this
    /// returns false: an unwatched Latch beats none.
    static func shouldYieldAtLaunch() -> Bool {
        guard isSupported, !isActive, !isBeingDebugged else { return false }
        guard isWanted else {
            // Turned off by a copy launchd was running. It could not
            // unregister itself: that kills the process launchd runs.
            if service.status == .enabled {
                _ = wait(3) { otherCopy == nil }
                try? service.unregister()
            }
            return false
        }
        // Moved since it was registered: launchd would start the old one.
        if UserDefaults.standard.string(forKey: pathKey) != Bundle.main.bundlePath {
            try? service.unregister()
            _ = wait(3) { otherCopy == nil }
            try? register()
        }
        guard service.status == .enabled else { return false }
        if otherCopy == nil { kickstart() }
        return wait(5) { otherCopy != nil }
    }

    /// Call once Latch is up. launchd refuses a copy signed differently from
    /// the one registered, so after replacing Latch with one it needs
    /// registering again. But macOS only learns the new signature when launchd
    /// retries the failed launch, 10 seconds later; registering sooner repeats
    /// the old one. So Latch protects first and hands over later.
    static func repairIfNeeded(attempts: Int = 3) {
        guard attempts > 0, isUnwatched else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + repairDelay) {
            guard isUnwatched else { return }
            registerAgain()
            if service.status == .enabled {
                if otherCopy == nil { kickstart() }
                quitOnceReplaced()
            }
            // Still here if that failed.
            if !isHandingOver { repairIfNeeded(attempts: attempts - 1) }
        }
    }

    // MARK: - Settings

    static func enable() throws {
        UserDefaults.standard.set(true, forKey: enabledKey)
        do {
            try register()
        } catch {
            // Also thrown while the user's approval is pending, or if it was
            // registered already; those are not failures.
            guard service.status == .enabled || service.status == .requiresApproval else {
                UserDefaults.standard.set(false, forKey: enabledKey)
                throw error
            }
        }
        guard !isActive, !isBeingDebugged, service.status == .enabled else { return }
        if otherCopy == nil { kickstart() }
        quitOnceReplaced()
    }

    static func disable() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        guard isActive else {
            try? service.unregister()
            return
        }
        // See shouldYieldAtLaunch: the new copy does the unregistering.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            DispatchQueue.main.async { quitOnceReplaced() }
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: - Private

    private static func register() throws {
        UserDefaults.standard.set(Bundle.main.bundlePath, forKey: pathKey)
        try service.register()
    }

    private static func registerAgain() {
        // Registering before the old one is gone fails.
        var isGone = false
        service.unregister { _ in DispatchQueue.main.async { isGone = true } }
        _ = wait(3) { isGone }
        try? register()
    }

    private static func kickstart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(getuid())/\(label)"]
        process.standardError = FileHandle.nullDevice
        // Not waited for: it can block for 10 seconds if the launch fails.
        try? process.run()
    }

    /// Keeps running if no replacement shows up.
    private static func quitOnceReplaced() {
        guard wait(5, until: { otherCopy != nil }) else { return }
        isHandingOver = true
        NSApp.terminate(nil)
    }

    static var hasOtherCopy: Bool { otherCopy != nil }

    private static var otherCopy: NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    /// Runs the run loop while waiting; the list of running apps needs it.
    private static func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }

    /// Handing over would end an Xcode debugging session at once.
    private static var isBeingDebugged: Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_flag & P_TRACED != 0
    }
}
