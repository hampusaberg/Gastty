import AppKit
import XCTest

final class SecureKeyboardTests: XCTestCase {
    @MainActor private final class Pane: SecureInputHost {
        var requestsSecureInput = true
    }

    @MainActor private final class Input {
        var active = true
        var failEnable = false
        var failDisable = false
        var calls: [String] = []
        lazy var keyboard = SecureKeyboard(
            enable: { [unowned self] in
                calls.append("enable")
                return failEnable ? -1 : noErr
            },
            disable: { [unowned self] in
                calls.append("disable")
                return failDisable ? -1 : noErr
            },
            isActive: { [unowned self] in active }
        )
    }

    @MainActor func testManualOverlapsPasswordAndSurvivesDeactivation() {
        let input = Input()
        let keyboard = input.keyboard
        let pane = Pane()
        keyboard.focus(pane, active: true)
        XCTAssertTrue(keyboard.protects(pane))
        XCTAssertTrue(keyboard.toggle())
        pane.requestsSecureInput = false
        keyboard.update()
        keyboard.focus(pane, active: false)
        XCTAssertEqual(input.calls, ["enable"])
        input.active = false
        keyboard.update()
        keyboard.update()
        XCTAssertTrue(keyboard.manual)
        XCTAssertFalse(keyboard.enabled)
        input.active = true
        keyboard.update()
        XCTAssertTrue(keyboard.enabled)
        XCTAssertTrue(keyboard.toggle())
        XCTAssertEqual(input.calls, ["enable", "disable", "enable", "disable"])
    }

    @MainActor func testNonactivatingPanelOwnsInputUntilItResignsKey() {
        let input = Input()
        input.active = false
        let keyboard = input.keyboard
        let pane = Pane()
        keyboard.focus(pane, active: true)
        XCTAssertFalse(keyboard.enabled)
        keyboard.panelFocused = true
        keyboard.update()
        XCTAssertTrue(keyboard.protects(pane))
        XCTAssertTrue(keyboard.toggle())
        keyboard.focus(pane, active: false)
        XCTAssertTrue(keyboard.enabled)
        keyboard.panelFocused = false
        keyboard.update()
        XCTAssertFalse(keyboard.enabled)
        XCTAssertEqual(input.calls, ["enable", "disable"])
    }

    @MainActor func testFocusTransferAndPaneClose() {
        let input = Input()
        let first = Pane(), next = Pane()
        let keyboard = input.keyboard
        keyboard.focus(first, active: true)
        keyboard.focus(next, active: true)
        keyboard.focus(first, active: false)
        XCTAssertTrue(keyboard.protects(next))
        keyboard.focus(next, active: false)
        keyboard.focus(next, active: false)
        XCTAssertEqual(input.calls, ["enable", "disable"])
    }

    @MainActor func testWindowCloseWhileKeyAndWeakHostTeardown() {
        let input = Input()
        let keyboard = input.keyboard
        let panes = [Pane(), Pane(), Pane()]
        keyboard.focus(panes[1], active: true)
        for pane in panes { keyboard.focus(pane, active: false) }
        XCTAssertFalse(keyboard.enabled)
        var transient: Pane? = Pane()
        keyboard.focus(transient!, active: true)
        transient = nil
        keyboard.update()
        XCTAssertEqual(input.calls, ["enable", "disable", "enable", "disable"])
    }

    @MainActor func testAutomaticOptOutReactivationAndShutdown() {
        let input = Input()
        let keyboard = input.keyboard
        let pane = Pane()
        keyboard.automatic = false
        keyboard.focus(pane, active: true)
        XCTAssertTrue(input.calls.isEmpty)
        keyboard.automatic = true
        input.active = false
        keyboard.update()
        input.active = true
        keyboard.update()
        keyboard.shutdown()
        keyboard.shutdown()
        keyboard.focus(pane, active: true)
        XCTAssertFalse(keyboard.enabled)
        XCTAssertEqual(input.calls, ["enable", "disable", "enable", "disable"])
    }

    @MainActor func testFailedEnableRollsBackAndFailedDisableRetries() {
        let input = Input()
        let keyboard = input.keyboard
        input.failEnable = true
        XCTAssertFalse(keyboard.toggle())
        XCTAssertFalse(keyboard.manual)
        XCTAssertFalse(keyboard.enabled)
        input.failEnable = false
        XCTAssertTrue(keyboard.toggle())
        input.failDisable = true
        keyboard.toggle()
        XCTAssertTrue(keyboard.enabled)
        input.failDisable = false
        keyboard.update()
        XCTAssertFalse(keyboard.enabled)
        XCTAssertEqual(input.calls, ["enable", "enable", "disable", "disable"])
    }
}
