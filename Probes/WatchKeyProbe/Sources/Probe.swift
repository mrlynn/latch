import CryptoKit
import Foundation
import Security

/// The checks phase 0 needs, in order. Each says what it found.
enum Probe {
    struct Step: Identifiable {
        let id = UUID()
        var name: String
        var passed: Bool
        var detail: String
    }

    private static let account = "probe-lock-key"
    private static let service = "com.mlynn.latch.watchprobe"

    static func run() -> [Step] {
        var steps: [Step] = []
        func add(_ name: String, _ passed: Bool, _ detail: String) {
            steps.append(Step(name: name, passed: passed, detail: detail))
            print("PROBE \(passed ? "PASS" : "FAIL") \(name): \(detail)")
        }

        add("Secure Enclave available", SecureEnclave.isAvailable, "SecureEnclave.isAvailable")
        guard SecureEnclave.isAvailable else { return steps }

        // As PhoneKey.createLockKey: no passcode prompt, only an unlocked device.
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error
        ) else {
            add("Access control", false, String(describing: error?.takeRetainedValue()))
            return steps
        }

        let key: SecureEnclave.P256.Signing.PrivateKey
        let start = Date()
        do {
            key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            add("Make lock key", true, "\(ms(since: start)) ms, public key \(key.publicKey.x963Representation.count) bytes")
        } catch {
            add("Make lock key", false, error.localizedDescription)
            return steps
        }

        // A command transcript like the phone's, with fixed fields.
        let transcript = phoneTranscript("latch-remote-lock-v1", [
            Data("mac".utf8), Data("watch".utf8), Data("command".utf8), Data([0, 0, 0, 0, 0, 0, 0, 1])
        ])
        let signStart = Date()
        do {
            let signature = try key.signature(for: transcript)
            let ok = key.publicKey.isValidSignature(signature, for: transcript)
            add("Sign and verify", ok, "\(ms(since: signStart)) ms")
        } catch {
            add("Sign and verify", false, error.localizedDescription)
        }

        // Kept as a blob in the Keychain, as the watch app would.
        let blob = key.dataRepresentation
        let saved = save(blob)
        add("Save key blob to Keychain", saved == errSecSuccess, "status \(saved)")
        let (read, readStatus) = load()
        add("Read key blob back", read == blob, "status \(readStatus)")

        if let read {
            do {
                let again = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: read)
                let signature = try again.signature(for: transcript)
                let ok = key.publicKey.isValidSignature(signature, for: transcript)
                    && again.publicKey.x963Representation == key.publicKey.x963Representation
                add("Sign with stored key", ok, "same public key: \(ok)")
            } catch {
                add("Sign with stored key", false, error.localizedDescription)
            }
        }
        delete()
        return steps
    }

    private static func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func save(_ data: Data) -> OSStatus {
        delete()
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    private static func load() -> (Data?, OSStatus) {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        return (item as? Data, status)
    }

    private static func delete() { SecItemDelete(query as CFDictionary) }
}
