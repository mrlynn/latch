import Foundation

/// Alerts waiting to be sent, kept on disk so being offline, or a restart,
/// only delays them.
struct AlertQueue {
    enum Item: Codable, Equatable {
        case alert(LatchAlert)
        case photo(alertID: String, path: String)
    }

    /// Far more than an offline spell produces; the oldest are dropped.
    static let limit = 200

    private(set) var items: [Item]
    private let file: URL

    static let defaultFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Latch/pending-alerts.json")

    init(file: URL = defaultFile) {
        self.file = file
        items = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    mutating func add(_ item: Item) {
        items.append(item)
        if items.count > Self.limit { items.removeFirst(items.count - Self.limit) }
        save()
    }

    mutating func remove(_ item: Item) {
        items.removeAll { $0 == item }
        save()
    }

    mutating func removeAll() {
        items = []
        save()
    }

    private func save() {
        let files = FileManager.default
        try? files.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard let data = try? JSONEncoder().encode(items), (try? data.write(to: file, options: .atomic)) != nil else {
            return
        }
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
