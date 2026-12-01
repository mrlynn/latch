import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// A Mac this iPhone can unlock, with the key made for it.
struct PairedMac: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var macKey: Data
    var phoneID: String
    /// Not the key itself: an encrypted blob only this Secure Enclave can use.
    var keyBlob: Data
    /// A second key, which the Mac accepts for locking only. Missing for Macs
    /// added before there was one.
    var lockKeyBlob: Data?
    /// The last number used for a command.
    var lastSequence: Int64?
}

enum MacStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.mlynn.latch.remote",
        kSecAttrAccount as String: "macs"
    ]

    /// nil if the Keychain cannot be read, which must not look like "none".
    static func load() -> [PairedMac]? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &item) {
        case errSecItemNotFound: return []
        case errSecSuccess: return (item as? Data).flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) }
        default: return nil
        }
    }

    static func save(_ macs: [PairedMac]) -> Bool {
        guard let data = try? JSONEncoder().encode(macs) else { return false }
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard update == errSecItemNotFound else { return update == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

/// A signing key that stays in the Secure Enclave and needs Face ID (or Touch
/// ID) for each use. Changing the enrolled faces makes it unusable.
enum PhoneKey {
    static func create() throws -> (publicKey: Data, blob: Data) {
        #if targetEnvironment(simulator)
        let key = P256.Signing.PrivateKey()
        return (key.publicKey.x963Representation, key.rawRepresentation)
        #else
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], &error
        ) else { throw error!.takeRetainedValue() as Error }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        return (key.publicKey.x963Representation, key.dataRepresentation)
        #endif
    }

    /// Needs no Face ID, only an unlocked iPhone: locking is always safe.
    static func createLockKey() throws -> (publicKey: Data, blob: Data) {
        #if targetEnvironment(simulator)
        return try create()
        #else
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error
        ) else { throw error!.takeRetainedValue() as Error }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        return (key.publicKey.x963Representation, key.dataRepresentation)
        #endif
    }

    static func signLock(_ data: Data, blob: Data) throws -> Data {
        #if targetEnvironment(simulator)
        return try P256.Signing.PrivateKey(rawRepresentation: blob).signature(for: data).rawRepresentation
        #else
        return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).signature(for: data).rawRepresentation
        #endif
    }

    /// Call with a context that has just passed biometrics.
    static func sign(_ data: Data, blob: Data, context: LAContext) throws -> Data {
        #if targetEnvironment(simulator)
        return try P256.Signing.PrivateKey(rawRepresentation: blob).signature(for: data).rawRepresentation
        #else
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
        return try key.signature(for: data).rawRepresentation
        #endif
    }
}
