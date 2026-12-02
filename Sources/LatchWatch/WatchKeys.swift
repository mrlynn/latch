import CryptoKit
import Foundation
import Security
import WatchKit

/// This watch's lock key for a Mac, kept in its Keychain.
struct WatchLockKey: Codable, Equatable {
    /// The watch's ID on that Mac, new for each key.
    var watchID: String
    /// Not the key itself: an encrypted blob only this Secure Enclave can use.
    var blob: Data
    /// The last number used for a command.
    var lastSequence: Int64?
}

enum WatchKeys {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.mlynn.latch.remote.watchkitapp",
        kSecAttrAccount as String: "lock-keys"
    ]

    /// By Mac ID. nil if the Keychain cannot be read, which must not look like "none".
    static func load() -> [String: WatchLockKey]? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &item) {
        case errSecItemNotFound: return [:]
        case errSecSuccess:
            return (item as? Data).flatMap { try? JSONDecoder().decode([String: WatchLockKey].self, from: $0) }
        default: return nil
        }
    }

    static func save(_ keys: [String: WatchLockKey]) -> Bool {
        guard let data = try? JSONEncoder().encode(keys) else { return false }
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard update == errSecItemNotFound else { return update == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// A new key for this Mac, replacing any before: the Mac keeps one watch
    /// for each iPhone. Returns what the Mac needs to know.
    static func make(for macID: String) throws -> LockDevice {
        guard var keys = load() else { throw CocoaError(.fileReadUnknown) }
        let key = try createKey()
        let device = LockDevice(id: UUID().uuidString, name: WKInterfaceDevice.current().name, lockKey: key.publicKey)
        keys[macID] = WatchLockKey(watchID: device.id, blob: key.blob)
        guard save(keys) else { throw CocoaError(.fileWriteUnknown) }
        return device
    }

    static func sign(_ data: Data, blob: Data) throws -> Data {
        #if targetEnvironment(simulator)
        return try P256.Signing.PrivateKey(rawRepresentation: blob).signature(for: data).rawRepresentation
        #else
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).signature(for: data).rawRepresentation
        #endif
    }

    /// Usable while the watch is unlocked on the wrist, with no prompt:
    /// locking is always safe. As the phone's lock key.
    private static func createKey() throws -> (publicKey: Data, blob: Data) {
        #if targetEnvironment(simulator)
        let key = P256.Signing.PrivateKey()
        return (key.publicKey.x963Representation, key.rawRepresentation)
        #else
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error
        ) else { throw error!.takeRetainedValue() as Error }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        return (key.publicKey.x963Representation, key.dataRepresentation)
        #endif
    }
}

/// Makes commands for a Mac, signed with this watch's key for it.
@MainActor
enum WatchLockCommands {
    struct Problem: LocalizedError {
        var errorDescription: String?
    }

    /// Signed, with its number saved as used first. No app means every app.
    static func make(for macID: String, appID: String) throws -> RemoteCommand {
        guard var keys = WatchKeys.load() else { throw Problem(errorDescription: "Could not read the Keychain.") }
        guard var entry = keys[macID] else {
            throw Problem(errorDescription: "Add this watch to the Mac first, from Latch Remote.")
        }
        let sequence = (entry.lastSequence ?? 0) + 1
        entry.lastSequence = sequence
        keys[macID] = entry
        guard WatchKeys.save(keys) else { throw Problem(errorDescription: "Could not save to the Keychain.") }
        var command = RemoteCommand(
            id: UUID().uuidString, macID: macID, phoneID: entry.watchID, sequence: sequence,
            issued: Int64(Date().timeIntervalSince1970 * 1000),
            action: appID.isEmpty ? RemoteCommand.lockAll : RemoteCommand.lockApp, appID: appID
        )
        do { command.signature = try WatchKeys.sign(command.transcript, blob: entry.blob) } catch {
            throw Problem(errorDescription: "This watch's key no longer works. Add it to the Mac again.")
        }
        return command
    }
}

extension WatchMac: LockableMac {}

extension RemoteLockModel {
    /// One for the app, so commands to a Mac stay in order.
    static let shared = RemoteLockModel(
        makeCommand: { try WatchLockCommands.make(for: $0, appID: $1) },
        findMac: { id in WatchModel.savedMacs().first { $0.id == id } }
    )
}
