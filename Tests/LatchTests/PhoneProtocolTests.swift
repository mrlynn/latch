import CryptoKit
import XCTest
@testable import Latch

final class PhoneProtocolTests: XCTestCase {
    private let macKey = P256.Signing.PrivateKey()
    private let phoneKey = P256.Signing.PrivateKey()
    private lazy var phone = PairedPhone(id: "phone", name: "iPhone", publicKey: phoneKey.publicKey.x963Representation)

    private func offer(app: String = "com.example.app") throws -> UnlockOffer {
        try UnlockOffer(service: "svc", macID: "mac", appID: app, appName: "Example", key: macKey)
    }
    private func approval(_ offer: UnlockOffer, key: P256.Signing.PrivateKey? = nil) throws -> UnlockApproval {
        let data = offer.approvalTranscript(phoneID: "phone")
        return UnlockApproval(phoneID: "phone", signature: try (key ?? phoneKey).signature(for: data).rawRepresentation)
    }
    private func pairing() -> PairingOffer {
        PairingOffer(service: "svc", secret: PhoneLink.randomBytes(32), macID: "mac", macName: "Mac",
                     macKey: macKey.publicKey.x963Representation)
    }
    private func request(_ offer: PairingOffer) -> PairRequest {
        offer.request(phoneID: "phone", name: "iPhone", publicKey: phone.publicKey)
    }

    func testApprovalFromPairedPhoneIsAccepted() throws {
        let offer = try offer()
        XCTAssertEqual(offer.accepts(try approval(offer), from: [phone]), phone)
    }

    func testApprovalFromUnknownOrRemovedPhoneIsRejected() throws {
        let offer = try offer()
        XCTAssertNil(offer.accepts(try approval(offer), from: []))
        XCTAssertNil(offer.accepts(try approval(offer, key: .init()), from: [phone]))
    }

    func testApprovalCannotBeReusedForAnotherCodeOrApp() throws {
        let first = try offer(), second = try offer()
        XCTAssertNil(second.accepts(try approval(first), from: [phone]))
        var other = first
        other.appID = "com.example.other"
        XCTAssertNil(other.accepts(try approval(first), from: [phone]))
    }

    func testPhoneRejectsForgedOrAlteredCode() throws {
        var offer = try offer()
        let key = macKey.publicKey.x963Representation
        XCTAssertTrue(offer.isSigned(by: key))
        XCTAssertFalse(offer.isSigned(by: phone.publicKey))
        offer.appName = "Something harmless"
        XCTAssertFalse(offer.isSigned(by: key))
    }

    func testPairingNeedsTheSecret() {
        let offer = pairing()
        XCTAssertTrue(offer.accepts(request(offer)))
        XCTAssertFalse(offer.accepts(request(pairing())))
    }

    func testPairingRejectsSwappedKeyAndBadKey() {
        let offer = pairing()
        var swapped = request(offer)
        swapped.publicKey = macKey.publicKey.x963Representation
        XCTAssertFalse(offer.accepts(swapped))
        XCTAssertFalse(offer.accepts(offer.request(phoneID: "p", name: "n", publicKey: Data([1, 2]))))
    }

    func testPairingReplyIsAuthenticated() {
        let offer = pairing()
        let mac = offer.reply(to: request(offer))
        XCTAssertTrue(offer.acceptsReply(mac, phoneID: "phone"))
        XCTAssertFalse(offer.acceptsReply(mac, phoneID: "other"))
        XCTAssertFalse(offer.acceptsReply(request(offer).mac, phoneID: "phone"))
    }

    func testCodesSurviveTheirURL() throws {
        let unlock = try offer(), pair = pairing()
        XCTAssertEqual(UnlockOffer(url: try XCTUnwrap(unlock.url)), unlock)
        XCTAssertEqual(PairingOffer(url: try XCTUnwrap(pair.url)), pair)
        XCTAssertNil(PairingOffer(url: try XCTUnwrap(unlock.url)))
        XCTAssertNil(UnlockOffer(url: try XCTUnwrap(URL(string: "https://unlock/abc"))))
    }

    func testTranscriptFieldsCannotRunTogether() {
        XCTAssertNotEqual(phoneTranscript("l", [Data("ab".utf8), Data("c".utf8)]),
                          phoneTranscript("l", [Data("a".utf8), Data("bc".utf8)]))
    }

    func testWindowExpiresAndClosesOnce() {
        let now = ContinuousClock.now
        var window = OneTimeWindow(.seconds(60), now: now)
        XCTAssertTrue(window.isOpen(now: now + .seconds(59)))
        XCTAssertFalse(window.isOpen(now: now + .seconds(60)))
        window.close()
        XCTAssertFalse(window.isOpen(now: now))
    }
}
