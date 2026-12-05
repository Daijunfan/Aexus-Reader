import XCTest
import AppKit
import CoreGraphics
import MarginCore
@testable import MindMapEngine

/// Policy checks and prohibited hidden-window interaction lifecycle regressions.
final class V12MindMapInteractionTests: XCTestCase {
    func testInlineEditingRequiresAnUnmodifiedDoubleClickOnTheSameNode() {
        let nodeID = "node-a"
        let cases: [(previousNodeID: String?, clickCount: Int, shouldEdit: Bool)] = [
            (nil, 1, false),
            (nodeID, 1, false),
            (nil, 2, false),
            ("node-b", 2, false),
            (nodeID, 2, true),
            (nodeID, 3, false),
            (nodeID, 4, false)
        ]

        for item in cases {
            XCTAssertEqual(
                MindMapNodeActivationPolicy.shouldBeginInlineEdit(
                    nodeID: nodeID,
                    previousNodeID: item.previousNodeID,
                    clickCount: item.clickCount,
                    tool: .select,
                    modifiers: []
                ),
                item.shouldEdit,
                "clickCount=\(item.clickCount), previousNodeID=\(item.previousNodeID ?? "nil")"
            )
        }
    }

    func testSelectionModifiersAndToolsCannotActivateCardEditingOrFooterActions() {
        for tool in MindMapToolMode.allCases {
            XCTAssertEqual(
                MindMapNodeActivationPolicy.permitsSelectedNodeAction(
                    tool: tool,
                    modifiers: [],
                    isSpacePanning: false
                ),
                tool == .select,
                "Unexpected footer action policy for \(tool.rawValue)"
            )
            XCTAssertEqual(
                MindMapNodeActivationPolicy.shouldBeginInlineEdit(
                    nodeID: "node-a",
                    previousNodeID: "node-a",
                    clickCount: 2,
                    tool: tool,
                    modifiers: []
                ),
                tool == .select,
                "Unexpected inline editing policy for \(tool.rawValue)"
            )
        }

        let modifiers: [NSEvent.ModifierFlags] = [
            .command, .shift, .control, .option,
            [.command, .shift], [.control, .option]
        ]
        for flags in modifiers {
            XCTAssertFalse(
                MindMapNodeActivationPolicy.permitsSelectedNodeAction(
                    tool: .select,
                    modifiers: flags,
                    isSpacePanning: false
                ),
                "Modified selection must not activate a footer action"
            )
            XCTAssertFalse(
                MindMapNodeActivationPolicy.shouldBeginInlineEdit(
                    nodeID: "node-a",
                    previousNodeID: "node-a",
                    clickCount: 2,
                    tool: .select,
                    modifiers: flags
                ),
                "Modified selection must not open the inline editor"
            )
        }

        XCTAssertFalse(MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: .select, modifiers: [], isSpacePanning: true
        ))
        XCTAssertTrue(MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: .select, modifiers: .capsLock, isSpacePanning: false
        ))
    }

    func testDragThresholdUsesScreenPointsAtEverySupportedZoom() {
        let zoomScales: [CGFloat] = [0.15, 0.25, 1, 4]
        let horizontalCases: [(screenPoints: CGFloat, isDrag: Bool)] = [
            (0, false), (3.9, false), (4, false), (4.1, true), (-4.1, true)
        ]

        for zoom in zoomScales {
            for item in horizontalCases {
                XCTAssertEqual(
                    MindMapNodeActivationPolicy.isDrag(
                        worldDelta: CGSize(width: item.screenPoints / zoom, height: 0),
                        zoomScale: zoom
                    ),
                    item.isDrag,
                    "screenPoints=\(item.screenPoints), zoom=\(zoom)"
                )
            }
            XCTAssertFalse(MindMapNodeActivationPolicy.isDrag(
                worldDelta: CGSize(width: 2 / zoom, height: 2 / zoom),
                zoomScale: zoom
            ))
            XCTAssertTrue(MindMapNodeActivationPolicy.isDrag(
                worldDelta: CGSize(width: 3 / zoom, height: 3 / zoom),
                zoomScale: zoom
            ))
        }
    }

    @MainActor
    func testCameraMotionSchedulesOneFinalQualityDrawWithoutVisibleWindow() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let frame = CGRect(x: 0, y: 0, width: 500, height: 320)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = MindMapInfiniteCanvasNSView(frame: frame)
        window.contentView = canvas
        defer { window.contentView = nil; window.close() }
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                        wheelCount: 2, wheel1: 2, wheel2: 3, wheel3: 0))
        canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        XCTAssertTrue(canvas.isCameraInMotion)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 500,
            pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        canvas.needsDisplay = false
        let restored = expectation(description: "motion settled and requested final quality frame")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            XCTAssertFalse(canvas.isCameraInMotion)
            XCTAssertEqual(canvas.staticQualityRedrawRequestCount, 1)
            XCTAssertFalse(window.isVisible)
            restored.fulfill()
        }
        await fulfillment(of: [restored], timeout: 2)
    }

    func testVisibleRasterWorkingSetRespectsByteAndEntryBudgets() throws {
        let cardSize = CGSize(width: 100, height: 100)
        let requestedScale = 80
        let maxByteCost = 32 * 1_048_576
        let workingSetBudget = 24 * 1_048_576 // Preserve 25% for cache turnover.
        let maxCardCount = 1_024

        XCTAssertEqual(MindMapInfiniteCanvasNSView.rasterScaleFittingBudget(
            cardSizes: Array(repeating: cardSize, count: 4),
            requestedScaleTenths: requestedScale,
            maxByteCost: maxByteCost,
            maxCardCount: maxCardCount
        ), requestedScale, "An already-fitting requested scale must be preserved")

        let denseCards = Array(repeating: cardSize, count: 50)
        let fittedScale = try XCTUnwrap(MindMapInfiniteCanvasNSView.rasterScaleFittingBudget(
            cardSizes: denseCards,
            requestedScaleTenths: requestedScale,
            maxByteCost: maxByteCost,
            maxCardCount: maxCardCount
        ))
        XCTAssertGreaterThanOrEqual(fittedScale, 1)
        XCTAssertLessThan(fittedScale, requestedScale)
        let fittedCardCost = try XCTUnwrap(MindMapCardBitmapCache.rasterByteCost(
            cardSize: cardSize, rasterScaleTenths: fittedScale
        ))
        let nextCardCost = try XCTUnwrap(MindMapCardBitmapCache.rasterByteCost(
            cardSize: cardSize, rasterScaleTenths: fittedScale + 1
        ))
        XCTAssertLessThanOrEqual(fittedCardCost * denseCards.count, workingSetBudget)
        XCTAssertGreaterThan(
            nextCardCost * denseCards.count, workingSetBudget,
            "The planner must choose the highest scale that fits actual padded raster bytes"
        )

        let tinySize = CGSize(width: 1, height: 1)
        let tooManyCards = Array(repeating: tinySize, count: maxCardCount + 1)
        let tinyCardCost = try XCTUnwrap(MindMapCardBitmapCache.rasterByteCost(
            cardSize: tinySize, rasterScaleTenths: 10
        ))
        XCTAssertLessThan(tinyCardCost * tooManyCards.count, workingSetBudget)
        XCTAssertNil(MindMapInfiniteCanvasNSView.rasterScaleFittingBudget(
            cardSizes: tooManyCards,
            requestedScaleTenths: 10,
            maxByteCost: maxByteCost,
            maxCardCount: maxCardCount
        ), "An entry-count overflow must use the vector path even when byte cost fits")

        XCTAssertNil(MindMapInfiniteCanvasNSView.rasterScaleFittingBudget(
            cardSizes: [cardSize],
            requestedScaleTenths: requestedScale,
            maxByteCost: 1_024,
            maxCardCount: maxCardCount
        ), "Even the minimum 16-by-16 raster exceeds the 768-byte working-set allowance")
    }
}
