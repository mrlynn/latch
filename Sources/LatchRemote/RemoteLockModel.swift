import CloudKit
import SwiftUI

/// Sends Lock All to a Mac through iCloud and waits for its signed answer.
@MainActor
final class RemoteLockModel: ObservableObject {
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
                case .noPIN: return "Not locked: set a PIN in Latch on the Mac first."
                case .expired: return "Not locked: the command was more than a day old."
                case .unsupported: return "Not locked: update Latch on the Mac."
                case .rejected: return "Not locked: the Mac refused it. This iPhone may have been removed there."
                }
            }
        }
    }

    private static let requestTimeout: TimeInterval = 5
    private static let sendingLimit: Duration = .seconds(30)
    private static let answerExpected: Duration = .seconds(30)
    private static let answerLimit: Duration = .seconds(600)

    @Published private(set) var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    // Created on first use: CloudKit stops an app not signed for iCloud.
    private lazy var container = CKContainer(identifier: AlertCloud.containerID)
    private var database: CKDatabase { container.privateCloudDatabase }

    func lockAll(_ mac: PairedMac, _ makeCommand: () throws -> RemoteCommand) {
        guard states[mac.id]?.isWorking != true else { return }
        tasks[mac.id]?.cancel()
        do {
            let command = try makeCommand()
            states[mac.id] = .sending
            tasks[mac.id] = Task { await run(command, mac) }
        } catch {
            states[mac.id] = .failed(error.localizedDescription)
        }
    }

    private func run(_ command: RemoteCommand, _ mac: PairedMac) async {
        do {
            try await send(command)
            guard !Task.isCancelled else { return }
            states[mac.id] = .waiting
            try await wait(for: command, mac)
        } catch {
            guard !Task.isCancelled else { return }
            states[mac.id] = .failed("Could not send it: \(error.localizedDescription) Try again.")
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

    private func wait(for command: RemoteCommand, _ mac: PairedMac) async throws {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < Self.answerLimit {
            let isLate = ContinuousClock.now - start > Self.answerExpected
            if isLate { states[mac.id] = .noAnswer }
            do { try await Task.sleep(for: .seconds(isLate ? 5 : 1)) } catch { return }
            // Any failure here says nothing about whether the Mac locked.
            let record = try? await impatiently { try await $0.record(for: RemoteCloud.replyID(command.id)) }
            guard !Task.isCancelled else { return }
            // Not from the Mac: keep waiting for one that is.
            guard let record, let reply = RemoteCloud.reply(record),
                  reply.answers(command, macKey: mac.macKey) else { continue }
            states[mac.id] = .done(reply.result, Date(timeIntervalSince1970: Double(reply.issued) / 1000))
            _ = try? await database.deleteRecord(withID: record.recordID)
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
