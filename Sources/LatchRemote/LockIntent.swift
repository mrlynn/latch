import AppIntents

/// A Mac to choose in Siri and Shortcuts.
struct MacEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacQuery()

    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MacQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MacEntity] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MacEntity] {
        (MacStore.load() ?? []).filter { $0.lockKeyBlob != nil }.map { MacEntity(id: $0.id, name: $0.name) }
    }
}

/// Lock All, for Siri, Shortcuts, the Action button, and shortcuts placed on
/// the Home Screen or in Control Center.
struct LockAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock All Apps on Mac"
    // App Store Connect refuses a description with "Mac" in it.
    static let description = IntentDescription("Locks every app protected by Latch.")
    /// The keys can only be used while the iPhone is unlocked.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    /// iOS gives about 30 seconds.
    private static let answerLimit: Duration = .seconds(22)

    @Parameter(title: "Mac", description: "Needed only if several are paired.")
    var mac: MacEntity?

    struct Problem: Error, CustomLocalizedStringResourceConvertible {
        var text: String
        var localizedStringResource: LocalizedStringResource { "\(text)" }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let macs = try await MacQuery().suggestedEntities()
        let chosen: MacEntity
        if let mac {
            chosen = mac
        } else if macs.count == 1 {
            chosen = macs[0]
        } else if macs.isEmpty {
            throw Problem(text: "Add your Mac in Latch Remote first.")
        } else {
            chosen = try await $mac.requestDisambiguation(among: macs, dialog: "Which Mac?")
        }
        let state = await RemoteLockModel.shared.lockAndWait(.init(macID: chosen.id), limit: Self.answerLimit)
        if state.isDone { return .result(dialog: "\(chosen.name): \(state.text)") }
        // Not a failure: the command is on its way.
        if state.isWorking || state == .noAnswer {
            return .result(dialog: "Sent, but \(chosen.name) has not answered yet. Open Latch Remote to check.")
        }
        throw Problem(text: state.text)
    }
}

struct LatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LockAllIntent(),
            phrases: ["Lock my Mac apps with \(.applicationName)", "Lock all apps with \(.applicationName)"],
            shortTitle: "Lock All Apps", systemImageName: "lock"
        )
    }
}
