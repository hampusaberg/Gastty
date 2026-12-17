import AppKit
import XCTest

final class SurfacePresentationTests: XCTestCase {
    func testDetachedAndOccludedPanesStopRendering() {
        for state: NSWindow.OcclusionState? in [nil, []] {
            let pane = SurfacePresentation(occlusion: state, isKeyWindow: true, isFirstResponder: true)
            XCTAssertFalse(pane.isVisible)
            XCTAssertFalse(pane.isFocused)
        }
    }

    func testVisiblePanesOnlyFocusTheKeyWindowsFirstResponder() {
        for key in [false, true] {
            for responder in [false, true] {
                let pane = SurfacePresentation(occlusion: .visible, isKeyWindow: key, isFirstResponder: responder)
                XCTAssertTrue(pane.isVisible)
                XCTAssertEqual(pane.isFocused, key && responder)
            }
        }
    }
}
