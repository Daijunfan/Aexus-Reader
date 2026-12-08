import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// Concrete mixed-structure regressions. Manager executes these centrally.
final class V8LayoutTests: XCTestCase {
    private func fixture(_ skeleton: Skeleton, compact: Bool, reversed: Bool) -> Sheet {
        let children = (0..<4).map { index -> Topic in
            // A wide descendant also exposes the oblique fishbone collision.
            var branch = Topic(title: "A\(index + 1)", children: [
                Topic(title: String(repeating: "W", count: 12))
            ])
            if reversed {
                switch skeleton {
                case .timelineHorizontalUp:
                    branch.skeleton = .organization
                case .timelineHorizontalDown:
                    branch.skeleton = .organizationUp
                case .timelineVertical:
                    branch.skeleton = index.isMultiple(of: 2) ? .left : .right
                default:
                    branch.skeleton = index.isMultiple(of: 2) ? .organizationUp : .organization
                }
            }
            return branch
        }
        var root = Topic(title: "Mixed structures", children: children)
        root.position = CGPoint(x: 137.25, y: -81.75)
        var sheet = Sheet(root: root)
        sheet.skeleton = skeleton
        sheet.options.compact = compact
        sheet.options.freePosition = false
        return sheet
    }

    private func onBoundary(_ point: CGPoint, _ rect: CGRect) -> Bool {
        let epsilon: CGFloat = 0.001
        guard point.x >= rect.minX - epsilon, point.x <= rect.maxX + epsilon,
              point.y >= rect.minY - epsilon, point.y <= rect.maxY + epsilon else { return false }
        return abs(point.x - rect.minX) < epsilon || abs(point.x - rect.maxX) < epsilon
            || abs(point.y - rect.minY) < epsilon || abs(point.y - rect.maxY) < epsilon
    }

    /// Split at rectangle boundary crossings, then inspect each open interval.
    /// This checks geometry independently of the production slab-clip router.
    private func segmentEnters(_ start: CGPoint, _ end: CGPoint, _ rect: CGRect) -> Bool {
        let interior = rect.insetBy(dx: 0.001, dy: 0.001)
        guard interior.width > 0, interior.height > 0 else { return false }
        let dx = end.x - start.x, dy = end.y - start.y
        var parameters: [CGFloat] = [0, 1]
        if abs(dx) > 0.000001 {
            for edge in [interior.minX, interior.maxX] {
                let t = (edge - start.x) / dx
                if t > 0, t < 1 { parameters.append(t) }
            }
        }
        if abs(dy) > 0.000001 {
            for edge in [interior.minY, interior.maxY] {
                let t = (edge - start.y) / dy
                if t > 0, t < 1 { parameters.append(t) }
            }
        }
        parameters.sort()
        for (lower, upper) in zip(parameters, parameters.dropFirst()) where upper > lower {
            let t = (lower + upper) / 2
            if interior.contains(CGPoint(x: start.x + dx * t, y: start.y + dy * t)) {
                return true
            }
        }
        return false
    }

    func testMixedTimelineAndFishboneEntriesAvoidTopicBodies() throws {
        let skeletons: [Skeleton] = [
            .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown,
            .timelineVertical, .fishboneLeft, .fishboneRight
        ]
        for skeleton in skeletons {
            for compact in [false, true] {
                for reversed in [false, true] {
                    let sheet = fixture(skeleton, compact: compact, reversed: reversed)
                    let layout = MindLayout.compute(sheet)
                    let scene = StructureGeometry.compute(sheet, layout: layout)
                    let root = try XCTUnwrap(layout.frames[sheet.root.id])
                    let fishbone = skeleton == .fishboneLeft || skeleton == .fishboneRight
                    let horizontal = skeleton != .timelineVertical
                    let decoration: StructureDecorationKind = fishbone ? .spine : .axis
                    let context = "\(skeleton), compact=\(compact), reversed=\(reversed)"

                    XCTAssertEqual(scene.connections.count, layout.edges.count, context)
                    XCTAssertEqual(Set(scene.connections.map { LayoutEdge(parent: $0.parent, child: $0.child) }),
                                   Set(layout.edges), context)
                    XCTAssertTrue(scene.decorations.contains {
                        $0.owner == sheet.root.id && $0.kind == decoration
                    }, context)
                    if !fishbone {
                        XCTAssertEqual(scene.decorations.filter {
                            $0.owner == sheet.root.id && $0.kind == .tick
                        }.count, sheet.root.children.count, context)
                    }

                    for branch in sheet.root.children {
                        let frame = try XCTUnwrap(layout.frames[branch.id])
                        let descendant = try XCTUnwrap(branch.children.first)
                        let descendantFrame = try XCTUnwrap(layout.frames[descendant.id])
                        let connection = try XCTUnwrap(scene.connections.first {
                            $0.parent == sheet.root.id && $0.child == branch.id
                        })
                        let first = try XCTUnwrap(connection.points.first)
                        let last = try XCTUnwrap(connection.points.last)
                        XCTAssertEqual(connection.kind, .polyline, context)
                        XCTAssertEqual(connection.skeleton, skeleton, context)
                        XCTAssertTrue(connection.points.allSatisfy { $0.x.isFinite && $0.y.isFinite }, context)
                        XCTAssertTrue(onBoundary(last, frame), context)

                        if horizontal {
                            XCTAssertEqual(first.y, root.midY, accuracy: 0.001, context)
                            if !fishbone {
                                XCTAssertEqual(first.x, frame.midX, accuracy: 0.001, context)
                            } else if skeleton == .fishboneLeft {
                                XCTAssertGreaterThan(first.x, root.maxX, context)
                            } else {
                                XCTAssertLessThan(first.x, root.minX, context)
                            }
                        } else {
                            XCTAssertEqual(first.x, root.midX, accuracy: 0.001, context)
                            XCTAssertEqual(first.y, frame.midY, accuracy: 0.001, context)
                        }

                        if fishbone {
                            XCTAssertTrue(zip(connection.points, connection.points.dropFirst()).contains { a, b in
                                abs(a.x - b.x) > 0.001 && abs(a.y - b.y) > 0.001
                            }, "Fishbone must retain an inclined rib: \(context)")
                        }
                        if reversed {
                            // The old direct rib/entry is collinear with this
                            // center ray until it reaches the milestone body.
                            XCTAssertTrue(segmentEnters(first, CGPoint(x: frame.midX, y: frame.midY),
                                                        descendantFrame),
                                          "Fixture must expose the old direct-path collision: \(context)")
                        } else {
                            XCTAssertEqual(connection.points.count, 2,
                                           "An unobstructed entry should remain direct: \(context)")
                        }

                        for (id, obstacle) in layout.frames where id != sheet.root.id && id != branch.id {
                            for (a, b) in zip(connection.points, connection.points.dropFirst()) {
                                XCTAssertFalse(segmentEnters(a, b, obstacle),
                                               "Connection enters topic \(id): \(context)")
                            }
                        }
                    }
                }
            }
        }
    }
}
