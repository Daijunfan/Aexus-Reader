import XCTest
import AppKit
import PDFKit
@testable import MarginCore
@testable import ReaderEngine
@testable import MarginUI

@MainActor
final class Wave6ReaderMotionTests: XCTestCase {

    func testImmersiveProximityTrackerIsTruePassThrough() {
        let tracker = V16ImmersiveBottomProximityTracker.NativeView(
            frame: NSRect(x: 0, y: 0, width: 1200, height: MarginTokens.Motion.immersiveDockHoverZoneHeight)
        )
        XCTAssertFalse(tracker.isOpaque)
        XCTAssertFalse(tracker.acceptsFirstResponder)
        XCTAssertNil(tracker.hitTest(NSPoint(x: 100, y: 36)), "Bottom proximity tracker must never intercept clicks or text selection")
        XCTAssertNil(tracker.hitTest(NSPoint(x: 600, y: 12)))
        XCTAssertEqual(V16ChromeImmersiveControls.bottomDockPadding, MarginTokens.Motion.immersiveDockBottomPadding)
        XCTAssertEqual(V16ChromeImmersiveControls.bottomRevealHoverZoneHeight, MarginTokens.Motion.immersiveDockHoverZoneHeight)
    }

    func testImmersiveChromeStateCoordinatesPageFinderGuard() {
        let state = V16ImmersiveChromeState.shared
        state.isPageFinderPresented = false
        XCTAssertFalse(state.isPageFinderPresented)
        state.isPageFinderPresented = true
        XCTAssertTrue(state.isPageFinderPresented)
        state.isPageFinderPresented = false
    }

    func testExcerptBarVerticalFirstFallbackNeverAttachesSidewaysInNarrowPane() {
        let narrowPane = CGRect(x: 0, y: 0, width: 380, height: 640)
        // Tall multi-line selection occupying most of the middle of the narrow pane
        let tallSelection = CGRect(x: 24, y: 80, width: 332, height: 480)
        let barSize = CGSize(width: 360, height: 44)

        let placement = MarginAnchoredPopoverLayout.resolve(
            anchor: tallSelection,
            contentSize: barSize,
            containerBounds: narrowPane,
            preferredEdge: .top,
            fallbackOrder: [.bottom, .top],
            gap: 10,
            padding: 0,
            arrowEdgeMargin: MarginTokens.ExcerptHUD.compactSlotWidth
        )
        XCTAssertTrue(
            placement.resolvedEdge == .top || placement.resolvedEdge == .bottom,
            "Wide horizontal excerpt bar must stay vertical-first (.top/.bottom), got \(placement.resolvedEdge)"
        )

        // Near-top selection must flip cleanly to .bottom
        let nearTopSelection = CGRect(x: 40, y: 12, width: 220, height: 22)
        let flipped = MarginAnchoredPopoverLayout.resolve(
            anchor: nearTopSelection,
            contentSize: barSize,
            containerBounds: narrowPane,
            preferredEdge: .top,
            fallbackOrder: [.bottom, .top],
            gap: 10,
            padding: 0,
            arrowEdgeMargin: MarginTokens.ExcerptHUD.compactSlotWidth
        )
        XCTAssertEqual(flipped.resolvedEdge, .bottom)
    }

    func testMotionTokensRespectReduceMotion() {
        XCTAssertEqual(MarginTokens.Motion.pageTurnDuration, 0.16, accuracy: 0.001)
        XCTAssertEqual(MarginTokens.Motion.themeCrossfadeDuration, MarginTokens.Motion.quickFadeDuration, accuracy: 0.001)
        XCTAssertNil(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: true))
        XCTAssertNotNil(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: false))
    }

    func testDarkPDFVectorPathRendersCharcoalPaperWithoutWhiteFlash() {
        let doc = MarginThemedPDFDocument()
        let page = MarginThemedPDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 200, height: 260), for: .mediaBox)
        doc.insert(page, at: 0)

        let changed = PDFThemeFilterPipeline.updateThemeConfig(
            on: doc,
            theme: .darkBlack,
            preserveImageColors: true,
            scaleFactor: 1.0
        )
        XCTAssertFalse(changed, "First install initializes darkBlack config")
        let switchedToWarm = PDFThemeFilterPipeline.updateThemeConfig(
            on: doc,
            theme: .warmParchment,
            preserveImageColors: true,
            scaleFactor: 1.0
        )
        XCTAssertTrue(switchedToWarm)
        let switchedToDark = PDFThemeFilterPipeline.updateThemeConfig(
            on: doc,
            theme: .darkBlack,
            preserveImageColors: true,
            scaleFactor: 1.0
        )
        XCTAssertTrue(switchedToDark)

        // Draw cold dark page into an sRGB bitmap context and verify charcoal paper (#2C2C2E)
        var pixel = [UInt8](repeating: 0, count: 4 * 200 * 260)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &pixel,
            width: 200,
            height: 260,
            bitsPerComponent: 8,
            bytesPerRow: 200 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to allocate CGContext")
            return
        }
        page.draw(with: .mediaBox, to: ctx)
        let centerOffset = (130 * 200 + 100) * 4
        let r = Int(pixel[centerOffset])
        let g = Int(pixel[centerOffset + 1])
        let b = Int(pixel[centerOffset + 2])
        XCTAssertLessThan(r, 70, "Dark PDF paper must not flash white (got r=\(r), g=\(g), b=\(b))")
        XCTAssertLessThan(g, 70)
        XCTAssertLessThan(b, 75)
    }
}
