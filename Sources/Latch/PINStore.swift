import Foundation
import CryptoKit
import Security

/// Stores the unlock PIN as a salted, stretched hash in the Keychain.
/// The PIN itself is never stored anywhere, and there is no recovery
/// mechanism by design. If you forget the PIN, delete the Keychain item
/// named "Latch" (service com.mlynn.latch) and set a new one.
enum PINStore {
    private static let service = "com.mlynn.latch"
    private static let account = "pin"
    private static let saltLength = 16
    private static let hashLength = 32
    private static let iterations = 100_000

    /// True unless the Keychain says there is no PIN. A read error (locked or
    /// denied Keychain) must not look like "no PIN" and turn the lock off.
    static func hasPIN() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound
    }

    /// Stores a new PIN. Returns false if the PIN is too short or the
    /// Keychain write fails.
    static func setPIN(_ pin: String) -> Bool {
        guard pin.count >= 4 else { return false }
        var salt = Data(count: saltLength)
        let status = salt.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, saltLength, ptr.baseAddress!)
        }
        guard status == errSecSuccess else { return false }
        var record = Data()
        record.append(salt)
        record.append(derive(pin: pin, salt: salt))
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        // Update in place: deleting first would lose the old PIN if the write failed.
        let update = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: record] as CFDictionary
        )
        guard update == errSecItemNotFound else { return update == errSecSuccess }
        var item = query
        item[kSecValueData as String] = record
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func verifyPIN(_ pin: String) -> Bool {
        guard let record = loadRecord(),
              record.count == saltLength + hashLength else { return false }
        let salt = record.prefix(saltLength)
        let storedHash = record.suffix(hashLength)
        return derive(pin: pin, salt: salt) == storedHash
    }

    static func clearPIN() {
        deleteRecord()
    }

    private static func derive(pin: String, salt: Data) -> Data {
        var data = Data()
        data.append(salt)
        data.append(Data(pin.utf8))
        var hash = Data(SHA256.hash(data: data))
        // Stretch the hash so a stolen Keychain item is slow to brute force.
        // A 4-6 digit PIN is still guessable by design; this is a deterrent,
        // not a vault. See README.md.
        for _ in 0..<iterations {
            hash = Data(SHA256.hash(data: hash))
        }
        return hash
    }

    private static func loadRecord() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return data
    }

    private static func deleteRecord() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
