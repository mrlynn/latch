import AppKit
import CloudKit
import Network

/// Fetches lock commands from the user's private iCloud database, runs them
/// and answers. Polls: pushes did not arrive in testing. Main thread only,
/// which is what makes it safe to share.
final class RemoteCommandReceiver: @unchecked Sendable {
    static let shared = RemoteCommandReceiver()
    static let enabledKey = "remoteLockEnabled"
    /// While an app could be seen, and otherwise.
    private static let fastInterval: TimeInterval = 5
    private static let slowInterval: TimeInterval = 300

    static var isSupported: Bool { AlertSender.isSupported && PhoneStore.isSupported }
    static var isEnabled: Bool { isSupported && UserDefaults.standard.bool(forKey: enabledKey) }

    /// What is going wrong, for Settings.
    private(set) var problems = RemoteProblems()

    private weak var locker: Locker?
    private let mailbox = RemoteCloudMailbox()
    private lazy var exchange = RemoteExchange(mailbox: mailbox, host: RemoteExchange.Host(
        isEnabled: { Self.isEnabled },
        identity: PhoneStore.identity,
        phones: PhoneStore.phones,
        readHistory: { [historyItem] in
            guard case .found(let data) = historyItem.read() else { return nil }
            return try? JSONDecoder().decode(RemoteHistory.self, from: data)
        },
        writeHistory: { [historyItem] history in
            (try? JSONEncoder().encode(history)).map(historyItem.write) ?? false
        },
        lock: { [weak self] command, phone in
            // So the phone's list catches up at once.
            self?.schedule.tryNow()
            return self?.locker?.lock(command, for: phone) ?? .unsupported
        },
        rejected: { command, reason in
            ActivityLog.record(.remoteLockRejected, subject: String(command.phoneID.prefix(60)), ["reason": reason])
        },
        historyUnsaved: { ActivityLog.record(.remoteHistoryFailed) }
    ))
    private let monitor = NWPathMonitor()
    private var isMonitoring = false
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    private var isFetching = false
    private var fetchAgain = false
    private var lastFetch = Date.distantPast
    private var waitUntil = Date.distantPast

    /// The list last sent to the phone, and when to send it next.
    private var published: [RemoteStatus.App]?
    private var isPublishing = false
    private var schedule = PublishSchedule()

    private let historyItem = KeychainItem(account: "remote-history")

    func start(locker: Locker) {
        self.locker = locker
        settingsChanged()
    }

    /// Also for a phone added or removed.
    func settingsChanged() {
        guard Self.isEnabled, locker != nil else {
            withdraw()
            return stop()
        }
        guard timer == nil else { return fetch() }
        let timer = Timer(timeInterval: Self.fastInterval, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.5
        // Also while a menu or an alert is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didWakeNotification) { $0.fetch() }
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.fetch() }
        // A nap must not delay noticing this.
        observe(.default, Locker.didUnlock) { $0.tick() }
        if !isMonitoring {
            isMonitoring = true
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                DispatchQueue.main.async {
                    self?.schedule.tryNow()
                    self?.fetch()
                }
            }
            monitor.start(queue: DispatchQueue(label: "com.mlynn.latch.remote-network"))
        }
        fetch()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers.removeAll()
        stayAwake(false)
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping (RemoteCommandReceiver) -> Void
    ) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            if let self { handler(self) }
        }))
    }

    private func tick() {
        // Turned off outside Settings.
        guard Self.isEnabled, let locker else { return stop() }
        let isExposed = locker.isExposed
        stayAwake(isExposed)
        if isExposed || Date().timeIntervalSince(lastFetch) >= Self.slowInterval { fetch() }
        publish()
    }

    /// Keeps App Nap from stretching the polls. Does not keep the Mac awake.
    private func stayAwake(_ wanted: Bool) {
        if wanted, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Waiting for remote lock commands"
            )
        } else if !wanted, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    // MARK: - Fetching

    private func fetch() {
        guard Self.isEnabled, Date() >= waitUntil else { return }
        guard !isFetching else { fetchAgain = true; return }
        guard PhoneStore.phones().contains(where: { $0.lockKey != nil }) else { return }
        isFetching = true
        lastFetch = Date()
        Task { @MainActor in
            do {
                try await exchange.run()
                problems.fetch = nil
            } catch {
                problems.fetch = error.localizedDescription
                handle(error)
            }
            problems.historyUnsaved = exchange.isHistoryUnsaved
            isFetching = false
            publish()
            if fetchAgain {
                fetchAgain = false
                // Not at once after a failure; the next tick will.
                if problems.fetch == nil { fetch() }
            }
        }
    }

    private func handle(_ error: Error) {
        guard let error = error as? CKError else { return }
        if let seconds = error.retryAfterSeconds { waitUntil = Date().addingTimeInterval(seconds) }
        mailbox.recover(from: error)
    }

    // MARK: - The phone's list of apps

    private func publish() {
        guard Self.isEnabled, !isPublishing, Date() >= waitUntil, schedule.isDue(Date()),
              let apps = locker?.remoteApps else { return }
        guard apps != published else {
            // Changed back while it was failing: the phone's list is right.
            problems.publish = nil
            return
        }
        guard PhoneStore.phones().contains(where: { $0.lockKey != nil }), let identity = PhoneStore.identity(),
              let status = try? RemoteStatus(macID: identity.macID, apps: apps, date: Date(), key: identity.key),
              let record = try? RemoteCloud.record(status) else { return }
        isPublishing = true
        schedule.started(Date())
        Task { @MainActor in
            do {
                try await mailbox.modify(saving: [record], deleting: [])
                published = apps
                schedule.succeeded()
                problems.publish = nil
            } catch {
                schedule.failed(Date())
                problems.publish = error.localizedDescription
                handle(error)
            }
            isPublishing = false
        }
    }

    /// Turned off: the list is no longer anyone's business.
    private func withdraw() {
        guard timer != nil, Self.isSupported, let macID = PhoneStore.identity()?.macID else { return }
        published = nil
        problems = RemoteProblems()
        schedule = PublishSchedule()
        Task { @MainActor in try? await mailbox.modify(saving: [], deleting: [RemoteCloud.statusID(macID)]) }
    }
}
