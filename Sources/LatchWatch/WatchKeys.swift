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
