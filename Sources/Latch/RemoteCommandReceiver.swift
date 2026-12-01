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
    private static let requestTimeout: TimeInterval = 15

    static var isSupported: Bool { AlertSender.isSupported && PhoneStore.isSupported }
    static var isEnabled: Bool { isSupported && UserDefaults.standard.bool(forKey: enabledKey) }

    /// Why the last attempt failed, for Settings.
    private(set) var problem: String?

    private weak var locker: Locker?
    private lazy var database = CKContainer(identifier: AlertCloud.containerID).privateCloudDatabase
    private let monitor = NWPathMonitor()
    private var isMonitoring = false
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    private var token: CKServerChangeToken?
    private var hasZone = false
    private var isFetching = false
    private var fetchAgain = false
    private var lastFetch = Date.distantPast
    private var waitUntil = Date.distantPast

    private let historyItem = KeychainItem(account: "remote-history")
    /// Also here, so a Keychain that cannot be used does not run things twice.
    private var history = RemoteHistory()
    /// Each with the command it answers, deleted along with saving it.
    private var replies: [RemoteReply] = []
    /// Replies the phone never collected.
    private var leftovers: [CKRecord.ID] = []

    func start(locker: Locker) {
        self.locker = locker
        settingsChanged()
    }

    /// Also for a phone added or removed.
    func settingsChanged() {
        guard Self.isEnabled, locker != nil else { return stop() }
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
                DispatchQueue.main.async { self?.fetch() }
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
                try await database.configuredWith(configuration: RemoteCloud.impatient(Self.requestTimeout)) {
                    try await self.exchange($0)
                }
                problem = nil
            } catch {
                handle(error)
            }
            isFetching = false
            if fetchAgain {
                fetchAgain = false
                // Not at once after a failure; the next tick will.
                if problem == nil { fetch() }
            }
        }
    }

    @MainActor
    private func exchange(_ database: CKDatabase) async throws {
        if !hasZone {
            _ = try await database.save(CKRecordZone(zoneID: RemoteCloud.zoneID))
            hasZone = true
        }
        var more = true
        while more {
            let page = try await database.recordZoneChanges(inZoneWith: RemoteCloud.zoneID, since: token)
            // Run before anything else can fail.
            run(page.modificationResultsByID.values.compactMap { try? $0.get().record })
            token = page.changeToken
            more = page.moreComing
        }
        while let reply = replies.first {
            let (saved, _) = try await database.modifyRecords(
                saving: [RemoteCloud.record(reply)], deleting: [RemoteCloud.commandID(reply.commandID)],
                savePolicy: .allKeys, atomically: true
            )
            for result in saved.values { _ = try result.get() }
            replies.removeAll { $0 == reply }
        }
        if !leftovers.isEmpty {
            _ = try await database.modifyRecords(saving: [], deleting: leftovers)
            leftovers = []
        }
    }

    private func handle(_ error: Error) {
        problem = error.localizedDescription
        guard let error = error as? CKError else { return }
        if let seconds = error.retryAfterSeconds { waitUntil = Date().addingTimeInterval(seconds) }
        switch error.code {
        case .zoneNotFound, .userDeletedZone:
            hasZone = false
            token = nil
        case .changeTokenExpired:
            token = nil
        default: break
        }
    }

    // MARK: - Running

    private func run(_ records: [CKRecord]) {
        // Turned off while the request was out.
        guard Self.isEnabled, let locker, let identity = PhoneStore.identity() else { return }
        leftovers += records.filter { record in
            guard let reply = RemoteCloud.reply(record), let created = record.creationDate else { return false }
            return reply.macID == identity.macID && Date().timeIntervalSince(created) > RemoteHistory.lifetime
        }.map(\.recordID)
        let commands = records
            .compactMap { record in RemoteCloud.command(record).map { ($0, record.creationDate ?? Date()) } }
            .filter { $0.0.macID == identity.macID }
            .sorted { $0.0.sequence < $1.0.sequence }
        guard !commands.isEmpty else { return }
        if let saved = readHistory() { history.merge(saved) }
        let phones = PhoneStore.phones()
        for (command, created) in commands {
            let result: RemoteReply.Result
            switch history.judge(command, created: created, macID: identity.macID, phones: phones) {
            case .notMine: continue
            case .run(let phone):
                result = locker.lockAll(for: phone)
            case .repeated:
                // Keep the answer given the first time.
                if replies.contains(where: { $0.commandID == command.id }) { continue }
                result = .alreadyLocked
            case .expired: result = .expired
            case .unsupported: result = .unsupported
            case .stale: result = reject(command, "older than one already run")
            case .forged: result = reject(command, "not signed by a paired iPhone")
            }
            if let reply = try? RemoteReply(to: command, result, date: Date(), key: identity.key) { replies.append(reply) }
        }
        // Locking without this is safe; at worst an old command locks again.
        if let data = try? JSONEncoder().encode(history) { _ = historyItem.write(data) }
    }

    private func reject(_ command: RemoteCommand, _ reason: String) -> RemoteReply.Result {
        ActivityLog.record(.remoteLockRejected, subject: String(command.phoneID.prefix(60)), ["reason": reason])
        return .rejected
    }

    private func readHistory() -> RemoteHistory? {
        guard case .found(let data) = historyItem.read() else { return nil }
        return try? JSONDecoder().decode(RemoteHistory.self, from: data)
    }
}
