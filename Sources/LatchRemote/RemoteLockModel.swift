import CloudKit
import SwiftUI

/// A Mac this device can lock. The iPhone's and the watch's records of it.
protocol LockableMac {
    var id: String { get }
    var name: String { get }
    var macKey: Data { get }
}

/// Sends lock commands to a Mac through iCloud and waits for its signed answer.
/// Compiled into Latch Remote and its watch app; each signs with its own key.
@MainActor
final class RemoteLockModel: ObservableObject {
    /// Signs a new command for a Mac, its number saved as used first. An
    /// empty app ID means every app.
    typealias MakeCommand = @MainActor (_ macID: String, _ appID: String) throws -> RemoteCommand

    private let makeCommand: MakeCommand
    private let findMac: @MainActor (String) -> (any LockableMac)?

    init(makeCommand: @escaping MakeCommand, findMac: @escaping @MainActor (String) -> (any LockableMac)?) {
        (self.makeCommand, self.findMac) = (makeCommand, findMac)
    }

    #if os(watchOS)
    nonisolated private static let device = "This watch"
    #else
    nonisolated private static let device = "This iPhone"
    #endif

    enum State: Equatable {
        case sending, waiting, noAnswer
        case done(RemoteReply.Result, Date)
        case failed(String)

        /// Whether sending again would only repeat it. Not while there is no
        /// answer: the first may never have arrived.
        var isWorking: Bool { self == .sending || self == .waiting }
        var isDone: Bool {
            if case .done(let result, _) = self { return result == .locked || result == .alreadyLocked }
            return false
        }
        var isError: Bool {
            switch self {
            case .failed: return true
            case .done: return !isDone
            default: return false
            }
        }
        var icon: String {
            if isDone { return "checkmark.circle" }
            return isError ? "exclamationmark.triangle" : "clock"
        }
        var text: String {
            switch self {
            case .sending: return "Sending…"
            case .waiting: return "Sent. Waiting for the Mac…"
            case .noAnswer:
                return "No answer yet. It will lock when the Mac is awake and online, if “Allow locking from iPhone” is on in its Latch Settings."
            case .failed(let text): return text
            case .done(let result, let date):
                let time = date.formatted(date: .omitted, time: .standard)
                switch result {
                case .locked: return "Locked at \(time)."
                case .alreadyLocked: return "Already locked at \(time)."
                case .notProtected: return "Not locked: that app is no longer in Latch on the Mac."
                case .noPIN: return "Not locked: set a PIN in Latch on the Mac first."
                case .expired: return "Not locked: the command was more than a day old."
                case .unsupported: return "Not locked: update Latch on the Mac."
                case .rejected: return "Not locked: the Mac refused it. \(RemoteLockModel.device) may have been removed there."
                }
            }
        }
    }

    private static let requestTimeout: TimeInterval = 5
    private static let sendingLimit: Duration = .seconds(30)
    private static let answerExpected: Duration = .seconds(30)
    private static let answerLimit: Duration = .seconds(600)

    /// What is being locked: every app on a Mac, or one.
    struct Target: Hashable {
        var macID: String
        /// Empty for every app.
        var appID = ""
    }

    @Published private(set) var states: [Target: State] = [:]
    @Published private(set) var statuses: [String: RemoteStatus] = [:]
    private var tasks: [Target: Task<Void, Never>] = [:]
    /// The last command being sent to each Mac.
    private var sending: [String: Task<Void, Error>] = [:]

    // Created on first use: CloudKit stops an app not signed for iCloud.
    private lazy var container = CKContainer(identifier: AlertCloud.containerID)
    private var database: CKDatabase { container.privateCloudDatabase }

    /// For when there is only a little time, in the background. The command
    /// is already on its way if this returns `.waiting`.
    func lockAndWait(_ target: Target, limit: Duration) async -> State {
        ActionTrail.note("lockAndWait: Mac known \(findMac(target.macID) != nil)")
        guard let mac = findMac(target.macID) else {
            return .failed("\(Self.device) is not paired with that Mac.")
        }
        lock(target, mac)
        let start = ContinuousClock.now
        while states[target]?.isWorking == true, ContinuousClock.now - start < limit {
            try? await Task.sleep(for: .milliseconds(250))
        }
        // Gone if Lock All replaced it.
        return states[target] ?? .waiting
    }

    func lock(_ target: Target, _ mac: any LockableMac) {
        guard states[target]?.isWorking != true else { return }
        tasks[target]?.cancel()
        if target.appID.isEmpty {
            // Covers them all, and must not wait for them.
            for other in states.keys where other.macID == mac.id && !other.appID.isEmpty {
                tasks[other]?.cancel()
                states[other] = nil
            }
            sending[mac.id]?.cancel()
            sending[mac.id] = nil
        }
        do {
            let command = try makeCommand(mac.id, target.appID)
            // The Mac refuses a command older than one it has run, so they
            // must arrive in order.
            let previous = sending[mac.id]
            let send = Task {
                _ = await previous?.result
                try Task.checkCancellation()
                try await self.send(command)
            }
            sending[mac.id] = send
            states[target] = .sending
            tasks[target] = Task { await run(command, mac, target, send) }
        } catch {
            ActionTrail.note("could not make the command: \(error.localizedDescription)")
            states[target] = .failed(error.localizedDescription)
        }
    }

    /// The Mac's list of apps, if it has sent one.
    func refresh(_ mac: any LockableMac) async {
        guard let record = try? await impatiently({ try await $0.record(for: RemoteCloud.statusID(mac.id)) }),
              let status = RemoteCloud.status(record),
              status.replaces(statuses[mac.id], macID: mac.id, macKey: mac.macKey) else { return }
        statuses[mac.id] = status
    }

    private func run(
        _ command: RemoteCommand, _ mac: any LockableMac, _ target: Target, _ send: Task<Void, Error>
    ) async {
        do {
            try await send.value
            guard !Task.isCancelled else { return }
            states[target] = .waiting
            try await wait(for: command, mac, target)
        } catch {
            ActionTrail.note("send failed: \(error.localizedDescription)")
            guard !Task.isCancelled else { return }
            states[target] = .failed("Could not send it: \(error.localizedDescription) Try again.")
        }
    }

    /// Tries again on a bad connection. Sending twice is harmless: it is the
    /// same command, with the same number.
    private func send(_ command: RemoteCommand) async throws {
        let record = try RemoteCloud.record(command)
        let start = ContinuousClock.now
        while true {
            do {
                try await impatiently { database in
                    _ = try await database.save(CKRecordZone(zoneID: RemoteCloud.zoneID))
                    let (saved, _) = try await database.modifyRecords(
                        saving: [record], deleting: [], savePolicy: .allKeys, atomically: true
                    )
                    for result in saved.values { _ = try result.get() }
                }
                return
            } catch {
                guard !Task.isCancelled, isTemporary(error), ContinuousClock.now - start < Self.sendingLimit else {
                    throw error
                }
                try await Task.sleep(for: .seconds((error as? CKError)?.retryAfterSeconds ?? 1))
            }
        }
    }

    private func wait(for command: RemoteCommand, _ mac: any LockableMac, _ target: Target) async throws {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < Self.answerLimit {
            let isLate = ContinuousClock.now - start > Self.answerExpected
            if isLate { states[target] = .noAnswer }
            do { try await Task.sleep(for: .seconds(isLate ? 5 : 1)) } catch { return }
            // Any failure here says nothing about whether the Mac locked.
            let record = try? await impatiently { try await $0.record(for: RemoteCloud.replyID(command.id)) }
            guard !Task.isCancelled else { return }
            // Not from the Mac: keep waiting for one that is.
            guard let record, let reply = RemoteCloud.reply(record),
                  reply.answers(command, macKey: mac.macKey) else { continue }
            states[target] = .done(reply.result, Date(timeIntervalSince1970: Double(reply.issued) / 1000))
            _ = try? await database.deleteRecord(withID: record.recordID)
            await refresh(mac)
            return
        }
    }

    private func impatiently<T>(_ work: @escaping @Sendable (CKDatabase) async throws -> T) async throws -> T {
        try await database.configuredWith(configuration: RemoteCloud.impatient(Self.requestTimeout), body: work)
    }

    private func isTemporary(_ error: Error) -> Bool {
        guard let code = (error as? CKError)?.code else { return false }
        return [.networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy,
                .operationCancelled].contains(code)
    }
}
