import XCTest
import AppKit
import CoreGraphics
import MindMapCore
import MindMapCanvas

/// Visual branch order and drag-order metadata must agree without rewriting the
/// document's canonical child sequence. Manager runs these regressions centrally.
final class V9LayoutOrderTests: XCTestCase {
    func testDefaultMapKeepsCanonicalChildrenWhilePresentingClockwiseQuadrants() throws {
        let sheet = Sheet.blankMindMap()
        let children = sheet.root.children
        XCTAssertEqual(children.map(\.title), (1...4).map { "Main Topic \($0)" })
        guard children.count == 4 else { return }
        let originalIDs = children.map(\.id)

        let layout = MindLayout.compute(sheet)
        let root = try XCTUnwrap(layout.frames[sheet.root.id])
        let positions = try children.map { try XCTUnwrap(layout.frames[$0.id]) }

        // World/canvas Y increases downward. Test relative quadrants rather than
        // font-dependent dimensions, exact spacing or a particular screen scale.
        for index in [0, 1] {
            XCTAssertGreaterThan(positions[index].minX, root.maxX)
        }
        for index in [2, 3] {
            XCTAssertLessThan(positions[index].maxX, root.minX)
        }
        XCTAssertLessThan(positions[0].midY, root.midY, "Main Topic 1 belongs at upper right")
        XCTAssertGreaterThan(positions[1].midY, root.midY, "Main Topic 2 belongs at lower right")
        XCTAssertLessThan(positions[3].midY, root.midY, "Main Topic 4 belongs at upper left")
        XCTAssertGreaterThan(positions[2].midY, root.midY, "Main Topic 3 belongs at lower left")
        XCTAssertLessThan(positions[0].maxY, positions[1].minY)
        XCTAssertLessThan(positions[3].maxY, positions[2].minY)

        XCTAssertEqual(sheet.root.children.map(\.id), originalIDs,
                       "Visual reversal must never rewrite the stored sequence")
        XCTAssertEqual(layout.reversedSiblingOrder, Set([children[2].id, children[3].id]))
    }

    func testIncomingBandMetadataSurvivesOutgoingOverridesAndFreePosition() throws {
        var sheet = Sheet.blankMindMap()
        guard sheet.root.children.count == 4 else {
            XCTFail("The default map must provide four main branches")
            return
        }
        sheet.options.autoBalance = false
        sheet.options.freePosition = true

        // Outgoing direction is not the incoming sibling-band order. A right
        // main branch can grow left, and a reversed left branch can grow right.
        sheet.root.children[0].skeleton = .left
        sheet.root.children[0].children = [Topic(title: "One A"), Topic(title: "One B")]
        sheet.root.children[2].skeleton = .right
        sheet.root.children[2].children = [Topic(title: "Three A"), Topic(title: "Three B")]
        sheet.root.children[2].position = CGPoint(x: 600, y: 120)
        let children = sheet.root.children
        let expectedReversed = Set([children[2].id, children[3].id])

        let layout = MindLayout.compute(sheet)
        let root = try XCTUnwrap(layout.frames[sheet.root.id])
        let repositioned = try XCTUnwrap(layout.frames[children[2].id])
        XCTAssertGreaterThan(repositioned.midX, root.midX,
                             "The fixture deliberately moves the incoming left-band topic across the center")
        XCTAssertEqual(layout.resolvedSkeletons[children[0].id], .left)
        XCTAssertEqual(layout.resolvedSkeletons[children[2].id], .right)
        XCTAssertEqual(layout.reversedSiblingOrder, expectedReversed,
                       "Drag order follows the incoming radial band, not outgoing structure or current X")
        for child in children[0].children + children[2].children {
            XCTAssertFalse(layout.reversedSiblingOrder.contains(child.id),
                           "A reversed ancestor must not reverse ordinary descendant sibling bands")
        }
        XCTAssertEqual(sheet.root.children.map(\.title), (1...4).map { "Main Topic \($0)" })
    }

    func testLayoutTweenRetainsDestinationBandMetadataDuringReflowAndRetargeting() {
        let radial = Sheet.blankMindMap()
        var linear = radial
        linear.skeleton = .right
        let linearLayout = MindLayout.compute(linear)
        let radialLayout = MindLayout.compute(radial)
        XCTAssertTrue(linearLayout.reversedSiblingOrder.isEmpty)
        XCTAssertFalse(radialLayout.reversedSiblingOrder.isEmpty)

        let outbound = CanvasLayoutTween(from: linearLayout, to: radialLayout)
        for progress in [CGFloat(0), 0.35, 1] {
            let presented = outbound.value(at: progress)
            XCTAssertEqual(presented.reversedSiblingOrder, radialLayout.reversedSiblingOrder,
                           "Intermediate frames must retain the destination's drag-order contract")
            XCTAssertEqual(presented.resolvedSkeletons, radialLayout.resolvedSkeletons)
        }

        let interrupted = CanvasLayoutTween(from: outbound.value(at: 0.35), to: linearLayout)
        for progress in [CGFloat(0), 0.5, 1] {
            XCTAssertEqual(interrupted.value(at: progress).reversedSiblingOrder,
                           linearLayout.reversedSiblingOrder,
                           "Returning to a one-sided layout must clear stale reversed-band membership immediately")
        }
    }
}
