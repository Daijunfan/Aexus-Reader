import XCTest
import Foundation
import CoreGraphics
import MindMapCore

final class V8AnnotationTests: XCTestCase {
    private func id(_ value: Int) -> UUID {
        let suffix = String(value, radix: 16)
        return UUID(uuidString: "00000000-0000-0000-0000-" +
            String(repeating: "0", count: 12 - suffix.count) + suffix)!
    }

    func testBlockedSummaryLabelsStayOnBraceSideIncludingOuterFallback() throws {
        for needsOuterLane in [false, true] {
            for left in [false, true] {
                let context = "left=\(left), outerFallback=\(needsOuterLane)"
                let member = Topic(id: id(901), title: "Summary member")
                let blocker = Topic(id: id(902), title: "Obstruction")
                let root = Topic(id: id(900), title: "Root", children: [member, blocker])
                var sheet = Sheet(id: id(904), root: root)
                sheet.skeleton = left ? .left : .right
                var summary = Summary(topics: [member.id], title: "Group")
                summary.id = id(903)
                sheet.summaries = [summary]

                let sourceFrames: [UUID: CGRect] = [
                    root.id: CGRect(x: needsOuterLane ? 0 : -800, y: 0, width: 100, height: 40),
                    member.id: CGRect(x: 200, y: 0, width: 100, height: 100),
                    blocker.id: needsOuterLane
                        ? CGRect(x: 340, y: -1000, width: 1000, height: 2100)
                        : CGRect(x: 340, y: -100, width: 200, height: 300),
                ]
                let frames = sourceFrames.mapValues { rect in
                    left
                        ? CGRect(x: -rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
                        : rect
                }
                let layout = LayoutResult(frames: frames, edges: root.children.map {
                    LayoutEdge(parent: root.id, child: $0.id)
                })
                let placements = AnnotationLayout.compute(sheet, layout: layout)
                let label = try XCTUnwrap(placements.summaryLabels[summary.id], context)
                let groupFrame = try XCTUnwrap(frames[member.id], context)
                let blockerFrame = try XCTUnwrap(frames[blocker.id], context)
                XCTAssertEqual(placements.summaryLabels.count, 1, context)

                // The renderer always starts at the original outward brace tip.
                // A clear text rectangle on the opposite side still sends the
                // connector through its own topic, so body-only checks miss it.
                if left {
                    XCTAssertLessThanOrEqual(label.maxX, groupFrame.minX - 47, context)
                } else {
                    XCTAssertGreaterThanOrEqual(label.minX, groupFrame.maxX + 47, context)
                }

                let brace = CGRect(
                    x: left ? groupFrame.minX - 39 : groupFrame.maxX + 15,
                    y: groupFrame.minY, width: 24, height: groupFrame.height
                )
                XCTAssertTrue([label.minX, label.minY, label.maxX, label.maxY]
                    .allSatisfy { $0.isFinite }, context)
                XCTAssertGreaterThan(label.width, 0, context)
                XCTAssertGreaterThan(label.height, 0, context)
                XCTAssertTrue(placements.bounds.contains(label), context)
                XCTAssertFalse(label.intersects(brace), context)
                for frame in frames.values {
                    XCTAssertFalse(label.intersects(frame), context)
                }

                if needsOuterLane {
                    // This wall blocks all local outward candidates. The
                    // opposite outer lane is closer but would reverse the
                    // summary; the nearest allowed lane is beyond the wall.
                    if left {
                        XCTAssertLessThanOrEqual(label.maxX, blockerFrame.minX, context)
                    } else {
                        XCTAssertGreaterThanOrEqual(label.minX, blockerFrame.maxX, context)
                    }
                }
            }
        }
    }
}
