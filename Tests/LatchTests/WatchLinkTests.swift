import CryptoKit
import XCTest
@testable import Latch

final class WatchLinkTests: XCTestCase {
    private let key = P256.Signing.PrivateKey()
    private var macKey: Data { key.publicKey.x963Representation }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func status(
        _ date: Date, mac: String = "mac", key: P256.Signing.PrivateKey? = nil, apps: [RemoteStatus.App] = []
    ) throws -> RemoteStatus {
        try RemoteStatus(macID: mac, apps: apps, date: date, key: key ?? self.key)
    }

    func testMacsRoundTrip() {
        let macs = [WatchMac(id: "a", name: "Studio", macKey: macKey), WatchMac(id: "b", name: "Air", macKey: Data([4]))]
        XCTAssertEqual(WatchLink.macs(from: WatchLink.context(macs)), macs)
        XCTAssertEqual(WatchLink.macs(from: WatchLink.context([])), [])
    }

    func testEmptyContextIsNotNoMacs() {
        XCTAssertNil(WatchLink.macs(from: [:]), "nothing from the phone yet")
        XCTAssertNil(WatchLink.macs(from: ["macs": Data("junk".utf8)]))
    }

    func testContextHasNoPhoneSecrets() {
        // Property list types only, and nothing but Macs and a version.
        let context = WatchLink.context([WatchMac(id: "a", name: "Studio", macKey: macKey)])
        XCTAssertEqual(Set(context.keys), ["macs", "version"])
        XCTAssertTrue(PropertyListSerialization.propertyList(context, isValidFor: .binary))
    }

    func testStatusReplacesOnlyWhenSignedAndNotOlder() throws {
        let current = try status(now)
        XCTAssertTrue(try status(now).replaces(nil, macID: "mac", macKey: macKey))
        XCTAssertTrue(try status(now.addingTimeInterval(1)).replaces(current, macID: "mac", macKey: macKey))
        XCTAssertTrue(try status(now).replaces(current, macID: "mac", macKey: macKey), "same time")
        XCTAssertFalse(try status(now.addingTimeInterval(-1)).replaces(current, macID: "mac", macKey: macKey),
                       "an old one put back")
        XCTAssertFalse(try status(now, key: P256.Signing.PrivateKey()).replaces(nil, macID: "mac", macKey: macKey),
                       "signed by another key")
        XCTAssertFalse(try status(now, mac: "other").replaces(nil, macID: "mac", macKey: macKey),
                       "for another Mac")
    }

    func testExposedAppsFirstThenByName() throws {
        let apps = [
            RemoteStatus.App(id: "1", name: "Notes", isExposed: false),
            RemoteStatus.App(id: "2", name: "Messages", isExposed: true),
            RemoteStatus.App(id: "3", name: "app 10", isExposed: false),
            RemoteStatus.App(id: "4", name: "App 9", isExposed: false),
            RemoteStatus.App(id: "5", name: "Banking", isExposed: true),
        ]
        XCTAssertEqual(try status(now, apps: apps).sortedApps.map(\.id), ["5", "2", "4", "3", "1"])
    }
}
