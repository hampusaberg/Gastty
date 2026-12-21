import AppKit
import XCTest

final class SurfacePresentationTests: XCTestCase {
    func testDetachedAndOccludedPanesStopRendering() {
        for state: NSWindow.OcclusionState? in [nil, []] {
            let pane = SurfacePresentation(occlusion: state, isMiniaturized: false, isKeyWindow: true, isFirstResponder: true)
            XCTAssertFalse(pane.isVisible)
            XCTAssertFalse(pane.isFocused)
        }
    }

    func testMiniaturizationOverridesStaleVisibleAndKeyState() {
        let pane = SurfacePresentation(occlusion: .visible, isMiniaturized: true, isKeyWindow: true, isFirstResponder: true)
        XCTAssertFalse(pane.isVisible)
        XCTAssertFalse(pane.isFocused)
    }

    func testVisiblePanesOnlyFocusTheKeyWindowsFirstResponder() {
        for key in [false, true] {
            for responder in [false, true] {
                let pane = SurfacePresentation(occlusion: .visible, isMiniaturized: false, isKeyWindow: key, isFirstResponder: responder)
                XCTAssertTrue(pane.isVisible)
                XCTAssertEqual(pane.isFocused, key && responder)
            }
        }
    }
}

final class SurfaceGeometryTests: XCTestCase {
    func testIndependentScaleAndPixelChanges() {
        var geometry = SurfaceGeometry()
        let pixels = CGSize(width: 800, height: 600)
        let first = geometry.update(scale: 1, pixels: pixels)
        XCTAssertTrue(first.scaleChanged && first.sizeChanged)
        for width in [800, 800.2, 800.9] {
            let repeated = geometry.update(scale: 1, pixels: CGSize(width: width, height: 600))
            XCTAssertFalse(repeated.scaleChanged || repeated.sizeChanged)
        }
        let scale = geometry.update(scale: 2, pixels: pixels)
        XCTAssertTrue(scale.scaleChanged)
        XCTAssertFalse(scale.sizeChanged)
        let size = geometry.update(scale: 2, pixels: CGSize(width: 800, height: 601))
        XCTAssertFalse(size.scaleChanged)
        XCTAssertTrue(size.sizeChanged)
        let moved = geometry.update(scale: 1, pixels: CGSize(width: 400, height: 301))
        XCTAssertTrue(moved.scaleChanged && moved.sizeChanged)
        XCTAssertEqual(geometry.width, 400)
        XCTAssertEqual(geometry.height, 301)
    }

    func testTransientZeroBoundsUseMinimumPixelSize() {
        var geometry = SurfaceGeometry()
        XCTAssertTrue(geometry.update(scale: 2, pixels: .zero).sizeChanged)
        XCTAssertFalse(geometry.update(scale: 2, pixels: CGSize(width: 1, height: 1)).sizeChanged)
        XCTAssertTrue(geometry.update(scale: 2, pixels: CGSize(width: 2, height: 1)).sizeChanged)
    }
}
