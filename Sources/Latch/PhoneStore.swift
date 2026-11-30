import CryptoKit
import Foundation

/// The Mac's own key and the paired iPhones, in the Keychain. Not in
/// UserDefaults: anyone could add a phone there with `defaults write`.
enum PhoneStore {
    private struct Identity: Codable {
        var macID: String
        var key: Data
    }

    /// Built for Latch.app only: pairing belongs to one signed app identity,
    /// and the network permission text comes from its Info.plist.
    static var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") != nil
    }

    /// Read at every unlock, so a removed phone stops working at once.
    static func phones() -> [PairedPhone] {
        guard isSupported, case .found(let data) = read("phones") else { return [] }
        return (try? JSONDecoder().decode([PairedPhone].self, from: data)) ?? []
    }

    static func add(_ phone: PairedPhone) -> Bool {
        // A read error must not look like an empty list and wipe the others.
        if case .failed = read("phones") { return false }
        return save(phones().filter { $0.id != phone.id } + [phone])
    }

    @discardableResult
    static func remove(id: String) -> Bool {
        if case .failed = read("phones") { return false }
        return save(phones().filter { $0.id != id })
    }

    /// Created the first time a phone is paired.
    static func identity() -> (macID: String, key: P256.Signing.PrivateKey)? {
        switch read("mac-identity") {
        case .found(let data):
            guard let saved = try? JSONDecoder().decode(Identity.self, from: data),
                  let key = try? P256.Signing.PrivateKey(rawRepresentation: saved.key) else { return nil }
            return (saved.macID, key)
        case .missing:
            let key = P256.Signing.PrivateKey()
            let new = Identity(macID: UUID().uuidString, key: key.rawRepresentation)
            guard let data = try? JSONEncoder().encode(new), write(data, "mac-identity") else { return nil }
            return (new.macID, key)
        case .failed:
            return nil
        }
    }

    private static func save(_ phones: [PairedPhone]) -> Bool {
        (try? JSONEncoder().encode(phones)).map { write($0, "phones") } ?? false
    }

    private static func read(_ account: String) -> KeychainItem.ReadResult { KeychainItem(account: account).read() }
    private static func write(_ data: Data, _ account: String) -> Bool { KeychainItem(account: account).write(data) }
}
