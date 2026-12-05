import Foundation
import CoreGraphics
import XCTest
import MarginCore
import MarginUI
@testable import ReaderEngine

final class V12ExcerptToolbarTests: XCTestCase {
    func testCustomPenWidthHasOneStableNearestPreset() {
        // These widths previously lit both the 1.5 pt and 3 pt controls.
        let cases: [(width: Double, expected: Int?)] = [
            (2.2, 0),
            (2.35, 1),
            (2.25, 0),
            (4.5, nil),
            (6.0, 2)
        ]
        for sample in cases {
            XCTAssertEqual(
                ReaderStrokeWidthSelection.selectedIndex(
                    width: sample.width,
                    presetWidths: [1.5, 3.0, 6.0],
                    tolerance: 0.9
                ),
                sample.expected,
                "Unexpected selected pen preset for \(sample.width) pt"
            )
        }
    }

    func testHighlighterCustomWidthPreservesUnmarkedGaps() {
        XCTAssertEqual(
            ReaderStrokeWidthSelection.selectedIndex(
                width: 14, presetWidths: [10, 16, 24], tolerance: 2.8
            ),
            1
        )
        XCTAssertNil(ReaderStrokeWidthSelection.selectedIndex(
            width: 13, presetWidths: [10, 16, 24], tolerance: 2.8
        ))
        for invalidWidth in [Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertNil(ReaderStrokeWidthSelection.selectedIndex(
                width: invalidWidth, presetWidths: [1.5, 3, 6], tolerance: 0.9
            ))
        }
    }

    func testFreePenBoxDragKeepsTheWholeToolbarInsideThePane() {
        let container = CGSize(width: 800, height: 600)
        let toolbar = CGSize(width: 460, height: 52)
        let anchor = CGPoint(x: 400, y: 30)
        let offset = ReaderPenBoxPlacement.clampedOffset(
            CGSize(width: -300, height: 120),
            anchor: anchor, toolbarSize: toolbar, containerSize: container, inset: 4
        )
        let frame = CGRect(
            x: anchor.x + offset.width - toolbar.width * 0.5,
            y: anchor.y + offset.height - toolbar.height * 0.5,
            width: toolbar.width, height: toolbar.height
        )

        // The old center-only check accepted x=100 and put 130 pt of controls offscreen.
        XCTAssertEqual(frame.minX, 4, accuracy: 0.001)
        XCTAssertTrue(CGRect(origin: .zero, size: container).insetBy(dx: 4, dy: 4).contains(frame))
    }

    func testPenBoxReclampsAfterResizeForEveryDockAnchor() {
        let container = CGSize(width: 360, height: 240)
        let toolbar = CGSize(width: 328, height: 52)
        let anchors = [
            CGPoint(x: 180, y: 30), CGPoint(x: 180, y: 202),
            CGPoint(x: 172, y: 120), CGPoint(x: 188, y: 120)
        ]
        let proposedOffsets = [
            CGSize(width: -500, height: -500), CGSize(width: 500, height: -500),
            CGSize(width: -500, height: 500), CGSize(width: 500, height: 500)
        ]
        for anchor in anchors {
            for proposed in proposedOffsets {
                let offset = ReaderPenBoxPlacement.clampedOffset(
                    proposed, anchor: anchor, toolbarSize: toolbar, containerSize: container, inset: 4
                )
                let frame = CGRect(
                    x: anchor.x + offset.width - toolbar.width * 0.5,
                    y: anchor.y + offset.height - toolbar.height * 0.5,
                    width: toolbar.width, height: toolbar.height
                )
                XCTAssertTrue(
                    CGRect(origin: .zero, size: container).insetBy(dx: 4, dy: 4).contains(frame),
                    "Resizing must keep every control reachable"
                )
            }
        }
    }

    func testExpandedExcerptBarUsesAvailableSideWithoutCoveringSelection() {
        let pane = CGRect(x: 8, y: 8, width: 624, height: 536)
        let anchor = CGRect(x: 200, y: 270, width: 120, height: 30)
        let placement = ReaderExcerptBarPlacement.resolve(
            anchor: anchor, pane: pane, preferredHeight: 400, minimumHeight: 40.5,
            width: 324.5, gap: 4, arrowInset: 32
        )

        XCTAssertTrue(placement.isAboveAnchor)
        XCTAssertLessThan(placement.frame.height, 400, "Expanded controls must scroll within the available side")
        XCTAssertGreaterThanOrEqual(placement.frame.height, 40.5)
        XCTAssertLessThanOrEqual(placement.frame.maxY, anchor.minY - 4)
        XCTAssertFalse(placement.frame.intersects(anchor))
        XCTAssertTrue(pane.contains(placement.frame))
    }

    func testExcerptBarFlipsAtTopAndStaysAboveBottomSelection() {
        let pane = CGRect(x: 8, y: 8, width: 624, height: 536)
        let cases: [(anchor: CGRect, isAbove: Bool)] = [
            (CGRect(x: 620, y: 10, width: 18, height: 24), false),
            (CGRect(x: 10, y: 510, width: 18, height: 24), true)
        ]
        for sample in cases {
            let placement = ReaderExcerptBarPlacement.resolve(
                anchor: sample.anchor, pane: pane, preferredHeight: 160, minimumHeight: 40.5,
                width: 324.5, gap: 6, arrowInset: 32
            )
            XCTAssertEqual(placement.isAboveAnchor, sample.isAbove)
            XCTAssertTrue(pane.contains(placement.frame))
            XCTAssertFalse(placement.frame.intersects(sample.anchor))
            if sample.isAbove {
                XCTAssertLessThanOrEqual(placement.frame.maxY, sample.anchor.minY - 6)
            } else {
                XCTAssertGreaterThanOrEqual(placement.frame.minY, sample.anchor.maxY + 6)
            }
            XCTAssertLessThanOrEqual(abs(placement.arrowOffsetX), placement.frame.width * 0.5 - 32)
        }
    }

    func testExcerptBarRespectsOffsetSplitPaneBounds() {
        let panes = [
            CGRect(x: 8, y: 8, width: 620, height: 760),
            CGRect(x: 660, y: 8, width: 640, height: 760),
            CGRect(x: 8, y: 8, width: 1280, height: 350),
            CGRect(x: 8, y: 430, width: 1280, height: 350)
        ]
        for pane in panes {
            let anchor = CGRect(x: pane.maxX - 20, y: pane.minY + 10, width: 30, height: 22)
            let placement = ReaderExcerptBarPlacement.resolve(
                anchor: anchor, pane: pane, preferredHeight: 240, minimumHeight: 40.5,
                width: 324.5, gap: 6, arrowInset: 32
            )
            XCTAssertTrue(pane.contains(placement.frame), "The bar must stay in the document pane: \(pane)")
            XCTAssertFalse(placement.frame.intersects(anchor))
        }
    }

    func testExcerptBarHandlesCollapsedPaneAndFullPaneSelection() {
        let emptyPane = CGRect(x: 30, y: 40, width: 0, height: 0)
        let empty = ReaderExcerptBarPlacement.resolve(
            anchor: .zero, pane: emptyPane, preferredHeight: 400, minimumHeight: 40.5,
            width: 324.5, gap: 4, arrowInset: 32
        )
        XCTAssertEqual(empty.frame, emptyPane)

        let pane = CGRect(x: 8, y: 8, width: 240, height: 180)
        let full = ReaderExcerptBarPlacement.resolve(
            anchor: pane, pane: pane, preferredHeight: 400, minimumHeight: 40.5,
            width: 324.5, gap: 4, arrowInset: 32
        )
        // No nonoverlapping action row fits; the fallback must still remain reachable.
        XCTAssertTrue(pane.contains(full.frame))
        XCTAssertGreaterThan(full.frame.height, 0)
    }

    @MainActor
    func testCanonicalAndLegacyReaderSceneIDsResolveProductionViews() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AexusV12ExcerptToolbar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let canonicalIDs = ["reader-pen-collapsed-panel", "reader-reading-options"]
        let legacyIDs = ["reader-pen-collapsed", "reader-reading-options-panel"]
        let catalogIDs = Set(HeadlessSnapshotScene.allCases.map(\.rawValue))
        let factoryIDs = ReaderPopoverSnapshotFactory.supportedIDs

        XCTAssertEqual(factoryIDs.count, Set(factoryIDs).count)
        for id in canonicalIDs {
            XCTAssertTrue(catalogIDs.contains(id), "Canonical reader scene is missing from the CLI catalog: \(id)")
        }
        for id in canonicalIDs + legacyIDs {
            XCTAssertTrue(factoryIDs.contains(id), "Reader factory does not advertise \(id)")
            XCTAssertNotNil(
                ReaderPopoverSnapshotFactory.makeView(id: id, store: store),
                "Reader factory must mount the production surface for \(id)"
            )
        }
        XCTAssertNil(ReaderPopoverSnapshotFactory.makeView(id: "unknown-reader-scene", store: store))
    }
}
