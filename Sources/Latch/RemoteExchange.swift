import CloudKit
import CryptoKit
import Foundation

/// What the exchange needs from iCloud, so it can be tested without it.
protocol RemoteMailbox: AnyObject {
    /// What is new since the last accepted page.
    func nextPage() async throws -> RemotePage
    /// Moves past a page. Until then it comes again.
    func accept(_ page: RemotePage)
    /// Saves and deletes together, or not at all.
    func modify(saving: [CKRecord], deleting: [CKRecord.ID]) async throws
}

struct RemotePage {
    struct Item {
        var record: CKRecord
        /// When iCloud got it.
        var created: Date
    }
    var items: [Item]
    var token: CKServerChangeToken?
    var more = false
    /// Some records could not be read this time.
    var isIncomplete = false
}

/// Runs the commands in the mailbox and answers them. Main thread only, which
/// is what makes it safe to share.
final class RemoteExchange: @unchecked Sendable {
    struct Host {
        var isEnabled: () -> Bool
        /// nil if the Keychain cannot be read just now.
        var identity: () -> (macID: String, key: P256.Signing.PrivateKey)?
        var phones: () -> [PairedPhone]
        var readHistory: () -> RemoteHistory?
        /// False if it could not be saved.
        var writeHistory: (RemoteHistory) -> Bool
        var lock: (RemoteCommand, PairedPhone) -> RemoteReply.Result
        var rejected: (RemoteCommand, String) -> Void
        /// Once each time saving starts to fail.
        var historyUnsaved: () -> Void
        var now: () -> Date = { Date() }
    }

    struct NotReady: LocalizedError {
        var errorDescription: String? { "Latch could not read the Keychain, or not all of iCloud's answer. It will try again." }
    }

    private let mailbox: RemoteMailbox
    private let host: Host
    /// Also here, so a Keychain that cannot be used does not run things twice.
    private var history = RemoteHistory()
    /// Tried again each time, as only a restart would lose it.
    private(set) var isHistoryUnsaved = false
    /// Each saved along with deleting the command it answers.
    private var replies: [RemoteReply] = []
    /// Replies the phone never collected.
    private var leftovers: [CKRecord.ID] = []

    init(mailbox: RemoteMailbox, host: Host) {
        self.mailbox = mailbox
        self.host = host
    }

    @MainActor
    func run() async throws {
        // Before the network can fail.
        if isHistoryUnsaved { saveHistory() }
        var more = true, isIncomplete = false
        while more {
            let page = try await mailbox.nextPage()
            // Before anything else can fail. Not moved past if it could not
            // be run, or the lock would be lost.
            try run(page.items)
            more = page.more
            if page.isIncomplete {
                isIncomplete = true
                break
            }
            mailbox.accept(page)
        }
        while let reply = replies.first {
            try await mailbox.modify(
                saving: [RemoteCloud.record(reply)], deleting: [RemoteCloud.commandID(reply.commandID)]
            )
            replies.removeAll { $0 == reply }
        }
        if !leftovers.isEmpty {
            try await mailbox.modify(saving: [], deleting: leftovers)
            leftovers = []
        }
        if isIncomplete { throw NotReady() }
    }

    private func run(_ items: [RemotePage.Item]) throws {
        // Turned off while the request was out: nothing to run, or to move past.
        guard host.isEnabled(), let identity = host.identity() else { throw NotReady() }
        let now = host.now()
        for item in items where now.timeIntervalSince(item.created) > RemoteHistory.lifetime {
            guard RemoteCloud.reply(item.record)?.macID == identity.macID,
                  !leftovers.contains(item.record.recordID) else { continue }
            leftovers.append(item.record.recordID)
        }
        let commands = items
            .compactMap { item in RemoteCloud.command(item.record).map { ($0, item.created) } }
            // Run already, and the answer is on its way.
            .filter { command, _ in
                command.macID == identity.macID && !replies.contains { $0.commandID == command.id }
            }
            .sorted { $0.0.sequence < $1.0.sequence }
        guard !commands.isEmpty else { return }
        if let saved = host.readHistory() { history.merge(saved) }
        let phones = host.phones()
        for (command, created) in commands {
            let result: RemoteReply.Result
            switch history.judge(command, created: created, now: now, macID: identity.macID, phones: phones) {
            case .notMine: continue
            case .run(let phone): result = host.lock(command, phone)
            case .repeated: result = .alreadyLocked
            case .expired: result = .expired
            case .unsupported: result = .unsupported
            case .stale: result = reject(command, "older than one already run")
            case .forged: result = reject(command, "not signed by a paired iPhone")
            }
            if let reply = try? RemoteReply(to: command, result, date: now, key: identity.key) { replies.append(reply) }
        }
        // Locking without this is safe; at worst an old command locks again.
        saveHistory()
    }

    private func saveHistory() {
        let wasUnsaved = isHistoryUnsaved
        isHistoryUnsaved = !host.writeHistory(history)
        if isHistoryUnsaved, !wasUnsaved { host.historyUnsaved() }
    }

    private func reject(_ command: RemoteCommand, _ reason: String) -> RemoteReply.Result {
        host.rejected(command, reason)
        return .rejected
    }
}

/// The user's private iCloud database. Main thread only.
final class RemoteCloudMailbox: RemoteMailbox, @unchecked Sendable {
    private static let requestTimeout: TimeInterval = 15

    private lazy var database = CKContainer(identifier: AlertCloud.containerID).privateCloudDatabase
    private var token: CKServerChangeToken?
    private var hasZone = false

    @MainActor
    func nextPage() async throws -> RemotePage {
        let token = token
        if !hasZone {
            try await patiently { _ = try await $0.save(CKRecordZone(zoneID: RemoteCloud.zoneID)) }
            hasZone = true
        }
        return try await patiently { database in
            let page = try await database.recordZoneChanges(inZoneWith: RemoteCloud.zoneID, since: token)
            let records = page.modificationResultsByID.values.map { $0.map(\.record) }
            return RemotePage(
                items: records.compactMap { try? $0.get() }
                    .map { RemotePage.Item(record: $0, created: $0.creationDate ?? Date()) },
                token: page.changeToken, more: page.moreComing,
                isIncomplete: records.contains { if case .failure = $0 { return true } else { return false } }
            )
        }
    }

    func accept(_ page: RemotePage) { token = page.token }

    @MainActor
    func modify(saving: [CKRecord], deleting: [CKRecord.ID]) async throws {
        try await patiently { database in
            let (saved, deleted) = try await database.modifyRecords(
                saving: saving, deleting: deleting, savePolicy: .allKeys, atomically: true
            )
            for result in saved.values { _ = try result.get() }
            for result in deleted.values { try result.get() }
        }
    }

    /// Call with what went wrong, before trying again.
    func recover(from error: CKError) {
        switch error.code {
        case .zoneNotFound, .userDeletedZone:
            hasZone = false
            token = nil
        case .changeTokenExpired:
            token = nil
        default: break
        }
    }

    private func patiently<T>(_ work: @escaping @Sendable (CKDatabase) async throws -> T) async throws -> T {
        try await database.configuredWith(configuration: RemoteCloud.impatient(Self.requestTimeout), body: work)
    }
}
