import Foundation
import Security

/// One value in the Keychain, on this Mac only.
struct KeychainItem {
    enum ReadResult { case found(Data), missing, failed }

    let account: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.mlynn.latch",
         kSecAttrAccount as String: account]
    }

    func read() -> ReadResult {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &item) {
        case errSecSuccess: return (item as? Data).map(ReadResult.found) ?? .failed
        case errSecItemNotFound: return .missing
        default: return .failed
        }
    }

    func write(_ data: Data) -> Bool {
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard update == errSecItemNotFound else { return update == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
