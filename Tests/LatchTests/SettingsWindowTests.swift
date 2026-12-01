import AppKit
import XCTest
@testable import Latch

final class SettingsWindowTests: XCTestCase {
    private var asked = 0
    private var recorded = 0
    private var hasPIN = true
    private var answer = true
    private lazy var settings = SettingsWindowController(
        hasPIN: { [unowned self] in hasPIN },
        confirmPIN: { [unowned self] in asked += 1; return answer },
        recordOpened: { [unowned self] in recorded += 1 },
        makeContent: {
            let content = NSViewController()
            content.view = NSView()
            return content
        }
    )

    override func setUp() { _ = NSApplication.shared }
    override func tearDown() { settings.window?.close() }

    func testStaysClosedWithoutThePIN() {
        answer = false
        settings.open()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(recorded, 0)
        XCTAssertNil(settings.window)
    }

    func testOpensWithoutAskingBeforeThereIsAPIN() {
        hasPIN = false
        settings.open()
        XCTAssertEqual(asked, 0)
        XCTAssertNotNil(settings.window)
    }

    func testAsksAgainAfterClosing() {
        settings.open()
        settings.open()
        XCTAssertEqual(asked, 1, "already open")
        settings.window?.close()
        XCTAssertNil(settings.window)
        answer = false
        settings.open()
        XCTAssertEqual(asked, 2)
        XCTAssertNil(settings.window)
    }

    func testClosesWhenTheUserLeaves() {
        settings.open()
        let window = settings.window
        NotificationCenter.default.post(name: Locker.userLeft, object: nil)
        XCTAssertNil(settings.window)
        XCTAssertEqual(window?.isVisible, false)
    }

    func testClosesWithASheetUp() {
        settings.open()
        let window = settings.window, sheet = NSWindow()
        sheet.isReleasedWhenClosed = false
        window?.beginSheet(sheet)
        NotificationCenter.default.post(name: Locker.userLeft, object: nil)
        XCTAssertNil(settings.window)
        XCTAssertEqual(window?.isVisible, false)
        XCTAssertEqual(sheet.isVisible, false)
    }

    func testOnlyOnePromptAtATime() {
        var controller: SettingsWindowController?
        var prompts = 0
        controller = SettingsWindowController(hasPIN: { true }, confirmPIN: {
            prompts += 1
            if prompts < 5 { controller?.open() }
            return false
        }, recordOpened: {}, makeContent: { NSViewController() })
        controller?.open()
        XCTAssertEqual(prompts, 1)
        controller = nil
    }
}
