import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// Static-authored regressions; execution belongs to the integration Manager.
final class V10LayoutTests: XCTestCase {
    private struct TimelineFixture {
        let root: UUID
        let children: [UUID]
        let frames: [UUID: CGRect]
        let scene: StructureScene
    }

    private func projected(_ rect: CGRect, vertical: Bool) -> CGRect {
        vertical ? CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width) : rect
    }

    private func point(_ along: CGFloat, _ across: CGFloat, vertical: Bool) -> CGPoint {
        vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
    }

    private func timeline(_ rectangles: [CGRect], vertical: Bool, compact: Bool = false) -> TimelineFixture {
        let children = rectangles.indices.map { Topic(title: "Milestone \($0 + 1)") }
        var sheet = Sheet(root: Topic(title: "Timeline", children: children))
        sheet.skeleton = vertical ? .timelineVertical : .timelineHorizontal
        sheet.options.compact = compact
        var frames = [sheet.root.id: projected(CGRect(x: 0, y: 0, width: 100, height: 40), vertical: vertical)]
        for (child, rect) in zip(children, rectangles) { frames[child.id] = projected(rect, vertical: vertical) }
        let edges = children.map { LayoutEdge(parent: sheet.root.id, child: $0.id) }
        let layout = LayoutResult(frames: frames, edges: edges)
        return TimelineFixture(root: sheet.root.id, children: children.map(\.id), frames: frames,
                               scene: StructureGeometry.compute(sheet, layout: layout))
    }

    private func onBoundary(_ point: CGPoint, _ rect: CGRect) -> Bool {
        let tolerance: CGFloat = 0.000001
        guard point.x >= rect.minX - tolerance, point.x <= rect.maxX + tolerance,
              point.y >= rect.minY - tolerance, point.y <= rect.maxY + tolerance else { return false }
        return abs(point.x - rect.minX) <= tolerance || abs(point.x - rect.maxX) <= tolerance
            || abs(point.y - rect.minY) <= tolerance || abs(point.y - rect.maxY) <= tolerance
    }

    /// Inspect the intervals between boundary crossings, independently of the
    /// production router's slab clipping and axis-occlusion merging.
    private func segmentEnters(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
        let interior = rect.insetBy(dx: 0.001, dy: 0.001)
        guard interior.width > 0, interior.height > 0 else { return false }
        let dx = b.x - a.x, dy = b.y - a.y
        var cuts: [CGFloat] = [0, 1]
        if abs(dx) > 0.000001 {
            for edge in [interior.minX, interior.maxX] {
                let t = (edge - a.x) / dx
                if t > 0, t < 1 { cuts.append(t) }
            }
        }
        if abs(dy) > 0.000001 {
            for edge in [interior.minY, interior.maxY] {
                let t = (edge - a.y) / dy
                if t > 0, t < 1 { cuts.append(t) }
            }
        }
        cuts.sort()
        for (lower, upper) in zip(cuts, cuts.dropFirst()) where upper > lower {
            let t = (lower + upper) / 2
            if interior.contains(CGPoint(x: a.x + dx * t, y: a.y + dy * t)) { return true }
        }
        return false
    }

    private func assertAxisClear(_ fixture: TimelineFixture,
                                 file: StaticString = #filePath, line: UInt = #line) {
        for decoration in fixture.scene.decorations where decoration.kind == .axis || decoration.kind == .tick {
            for (a, b) in zip(decoration.points, decoration.points.dropFirst()) {
                for id in fixture.children {
                    guard let frame = fixture.frames[id] else { continue }
                    XCTAssertFalse(segmentEnters(a, b, frame), "\(decoration.kind) enters a milestone",
                                   file: file, line: line)
                }
            }
        }
    }

    func testTimelineNodeCoveringAxisUsesItsBoundary() throws {
        for vertical in [false, true] {
            for compact in [false, true] {
                // The center is offset from the baseline, but the body covers it.
                let fixture = timeline([CGRect(x: 200, y: 10, width: 100, height: 40)],
                                       vertical: vertical, compact: compact)
                let child = try XCTUnwrap(fixture.children.first)
                let frame = try XCTUnwrap(fixture.frames[child])
                let parent = try XCTUnwrap(fixture.frames[fixture.root])
                let connection = try XCTUnwrap(fixture.scene.connections.first { $0.child == child })
                XCTAssertTrue(onBoundary(try XCTUnwrap(connection.points.first), parent))
                XCTAssertTrue(onBoundary(try XCTUnwrap(connection.points.last), frame))
                for (a, b) in zip(connection.points, connection.points.dropFirst()) {
                    XCTAssertFalse(segmentEnters(a, b, frame))
                }
                XCTAssertTrue(fixture.scene.decorations.contains { $0.kind == .axis })
                XCTAssertFalse(fixture.scene.decorations.contains { $0.kind == .tick })
                assertAxisClear(fixture)
            }
        }
    }

    func testCenteredTimelineNodesMergeOverlappingAxisOcclusions() {
        for vertical in [false, true] {
            let fixture = timeline([
                CGRect(x: 200, y: 0, width: 100, height: 40),
                CGRect(x: 240, y: 5, width: 120, height: 30),
                CGRect(x: 380, y: 0, width: 40, height: 40)
            ], vertical: vertical)
            let straight = fixture.scene.decorations.filter { $0.kind == .axis && $0.points.count == 2 }
            XCTAssertEqual(straight.map(\.points), [
                [point(100, 20, vertical: vertical), point(200, 20, vertical: vertical)],
                [point(360, 20, vertical: vertical), point(380, 20, vertical: vertical)],
                [point(420, 20, vertical: vertical), point(436, 20, vertical: vertical)]
            ])
            XCTAssertFalse(fixture.scene.decorations.contains { $0.kind == .tick })
            assertAxisClear(fixture)
        }
    }

    func testBackwardTimelineAxisPreservesDirectionAroundNode() {
        for vertical in [false, true] {
            let fixture = timeline([CGRect(x: -240, y: 0, width: 100, height: 40)], vertical: vertical)
            let axes = fixture.scene.decorations.filter { $0.kind == .axis }
            XCTAssertEqual(axes.map(\.points), [
                [point(0, 20, vertical: vertical), point(-140, 20, vertical: vertical)],
                [point(-240, 20, vertical: vertical), point(-256, 20, vertical: vertical)]
            ])
            assertAxisClear(fixture)
        }
    }

    func testTimelineTicksStopAtNearbyTopicBodies() throws {
        for vertical in [false, true] {
            for compact in [false, true] {
                let half: CGFloat = compact ? 4 : 6
                for below in [false, true] {
                    let rect = CGRect(x: 200, y: below ? 22 : -22, width: 100, height: 40)
                    let fixture = timeline([rect], vertical: vertical, compact: compact)
                    let ticks = fixture.scene.decorations.filter { $0.kind == .tick }
                    XCTAssertEqual(ticks.count, 1)
                    let tick = try XCTUnwrap(ticks.first)
                    XCTAssertEqual(tick.points, [
                        point(250, below ? 20 - half : 18, vertical: vertical),
                        point(250, below ? 22 : 20 + half, vertical: vertical)
                    ])
                    assertAxisClear(fixture)
                }
            }
            // Coincident milestones must honor the near clearance on both sides.
            let fixture = timeline([
                CGRect(x: 200, y: 22, width: 100, height: 20),
                CGRect(x: 200, y: -2, width: 100, height: 20)
            ], vertical: vertical)
            let ticks = fixture.scene.decorations.filter { $0.kind == .tick }
            XCTAssertEqual(ticks.count, 1)
            XCTAssertEqual(try XCTUnwrap(ticks.first).points, [
                point(250, 18, vertical: vertical), point(250, 22, vertical: vertical)
            ])
            assertAxisClear(fixture)
        }
    }

    func testAutomaticTimelinesRetainOriginalAxesTicksAndEntries() throws {
        let skeletons: [Skeleton] = [
            .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .timelineVertical
        ]
        for skeleton in skeletons {
            for compact in [false, true] {
                var sheet = Sheet(root: Topic(title: "Automatic timeline", children:
                    (0..<4).map { Topic(title: "Milestone \($0 + 1)") }))
                sheet.skeleton = skeleton
                sheet.options.compact = compact
                sheet.options.freePosition = false
                let layout = MindLayout.compute(sheet)
                let scene = StructureGeometry.compute(sheet, layout: layout)
                let parent = try XCTUnwrap(layout.frames[sheet.root.id])
                let vertical = skeleton == .timelineVertical
                let baseline = vertical ? parent.midX : parent.midY
                let far = vertical ? parent.maxY : parent.maxX
                let half: CGFloat = compact ? 4 : 6
                let tail: CGFloat = compact ? 10 : 16
                var maximum = far
                let ticks = scene.decorations.filter { $0.owner == sheet.root.id && $0.kind == .tick }
                XCTAssertEqual(ticks.count, sheet.root.children.count)
                for child in sheet.root.children {
                    let frame = try XCTUnwrap(layout.frames[child.id])
                    let along = vertical ? frame.midY : frame.midX
                    maximum = max(maximum, along)
                    let expectedEnd = vertical
                        ? CGPoint(x: frame.midX > baseline ? frame.minX : frame.maxX, y: frame.midY)
                        : CGPoint(x: frame.midX, y: frame.midY > baseline ? frame.minY : frame.maxY)
                    let connection = try XCTUnwrap(scene.connections.first { $0.parent == sheet.root.id && $0.child == child.id })
                    XCTAssertEqual(connection.points, [point(along, baseline, vertical: vertical), expectedEnd])
                    let tick = try XCTUnwrap(ticks.first {
                        guard let first = $0.points.first else { return false }
                        return (vertical ? first.y : first.x) == along
                    })
                    XCTAssertEqual(tick.points, [
                        point(along, baseline - half, vertical: vertical),
                        point(along, baseline + half, vertical: vertical)
                    ])
                }
                let axes = scene.decorations.filter { $0.owner == sheet.root.id && $0.kind == .axis }
                XCTAssertEqual(axes.count, 2)
                let end = maximum + tail
                XCTAssertEqual(try XCTUnwrap(axes.first).points, [
                    point(far, baseline, vertical: vertical), point(end, baseline, vertical: vertical)
                ])
                XCTAssertEqual(try XCTUnwrap(axes.last).points, [
                    point(end - 7, baseline - 4, vertical: vertical),
                    point(end, baseline, vertical: vertical),
                    point(end - 7, baseline + 4, vertical: vertical)
                ])
            }
        }
    }
}

extension V10LayoutTests {
    func testAnnotationsReserveTheNativeDetailsBadgeFootprint() throws {
        for mask in 1...3 {
            var root = Topic(title: "Callout owner")
            root.callout = "Keep clear"
            var sheet = Sheet(root: root)
            let frame = CGRect(x: 0, y: 0, width: 100, height: 40)
            let initial = LayoutResult(frames: [root.id: frame], edges: [])
            let preferred = try XCTUnwrap(AnnotationLayout.compute(sheet, layout: initial).callouts[root.id])
            var badge = Topic(title: "Details")
            if mask & 1 != 0 { badge.notes = "Notes" }
            if mask & 2 != 0 { badge.link = "https://example.org/reference" }
            let count = (badge.notes.isEmpty ? 0 : 1) + (badge.link == nil ? 0 : 1)
            // Native optical icons are 14pt wide and start 18pt apart. Arrange
            // only their 4pt clearance, not the topic body, across the first candidate.
            let nativeWidth = CGFloat(count - 1) * 18 + 14
            let badgeFrame = CGRect(x: preferred.minX - nativeWidth - 6,
                                    y: preferred.minY - 45, width: 80, height: 40)
            let reserved = CGRect(x: badgeFrame.minX - 1, y: badgeFrame.maxY - 3,
                                  width: nativeWidth + 8, height: 25)
            XCTAssertFalse(preferred.intersects(badgeFrame.insetBy(dx: -4, dy: -4)))
            XCTAssertTrue(preferred.intersects(reserved))
            sheet.floating = [badge]
            let layout = LayoutResult(frames: [root.id: frame, badge.id: badgeFrame], edges: [])
            let actual = try XCTUnwrap(AnnotationLayout.compute(sheet, layout: layout).callouts[root.id])
            XCTAssertFalse(actual.intersects(reserved), "Native notes/link icons need their full reserved width")
            XCTAssertFalse(actual.intersects(frame.insetBy(dx: -4, dy: -4)))
        }
    }

    func testAnnotationQueriesFindLongTablePerimetersAcrossSignedGridCells() throws {
        for horizontal in [false, true] {
            for origin in [CGPoint.zero, CGPoint(x: -256, y: -512)] {
                var root = Topic(title: "Callout owner")
                root.callout = "Keep clear"
                let sheet = Sheet(root: root)
                let frame = CGRect(x: origin.x, y: origin.y, width: 100, height: 40)
                let initial = LayoutResult(frames: [root.id: frame], edges: [])
                let preferred = try XCTUnwrap(AnnotationLayout.compute(sheet, layout: initial).callouts[root.id])
                // A translucent table cell reserves its strokes, not its entire
                // interior. The long edge crosses the old preferred annotation.
                let cell = horizontal
                    ? CGRect(x: preferred.midX - 12_000, y: preferred.midY,
                             width: 24_000, height: 200)
                    : CGRect(x: preferred.midX, y: preferred.midY - 12_000,
                             width: 200, height: 24_000)
                let layout = LayoutResult(frames: [root.id: frame], edges: [],
                                          cellGroups: [root.id: [root.id: cell]])
                let placement = AnnotationLayout.compute(sheet, layout: layout)
                let actual = try XCTUnwrap(placement.callouts[root.id])
                let strokes = [
                    CGRect(x: cell.minX - 4, y: cell.minY - 4, width: cell.width + 8, height: 8),
                    CGRect(x: cell.minX - 4, y: cell.maxY - 4, width: cell.width + 8, height: 8),
                    CGRect(x: cell.minX - 4, y: cell.minY - 4, width: 8, height: cell.height + 8),
                    CGRect(x: cell.maxX - 4, y: cell.minY - 4, width: 8, height: cell.height + 8)
                ]
                XCTAssertTrue(strokes.contains { $0.intersects(preferred) })
                for stroke in strokes { XCTAssertFalse(actual.intersects(stroke)) }
                XCTAssertTrue(placement.bounds.contains(actual))
                XCTAssertEqual(placement, AnnotationLayout.compute(sheet, layout: layout))
            }
        }
    }

    func testOversizedAnnotationQueriesStillSeeLongStripObstacles() throws {
        var root = Topic(title: "Long annotation")
        root.callout = String(repeating: "Line\n", count: 900)
        let sheet = Sheet(root: root)
        let frame = CGRect(x: 0, y: 0, width: 100, height: 40)
        let initial = LayoutResult(frames: [root.id: frame], edges: [])
        let preferred = try XCTUnwrap(AnnotationLayout.compute(sheet, layout: initial).callouts[root.id])
        XCTAssertGreaterThan(preferred.height, 8_192)
        let cell = CGRect(x: preferred.midX, y: preferred.midY - 20_000,
                          width: 200, height: 40_000)
        let layout = LayoutResult(frames: [root.id: frame], edges: [],
                                  cellGroups: [root.id: [root.id: cell]])
        let actual = try XCTUnwrap(AnnotationLayout.compute(sheet, layout: layout).callouts[root.id])
        let leftStroke = CGRect(x: cell.minX - 4, y: cell.minY - 4,
                                width: 8, height: cell.height + 8)
        let rightStroke = leftStroke.offsetBy(dx: cell.width, dy: 0)
        XCTAssertTrue(preferred.intersects(leftStroke))
        XCTAssertFalse(actual.intersects(leftStroke))
        XCTAssertFalse(actual.intersects(rightStroke))
        XCTAssertFalse(actual.intersects(frame.insetBy(dx: -4, dy: -4)))
    }
}

extension V10LayoutTests {
    private func summaryPoints(_ path: CGPath,
                               file: StaticString = #filePath, line: UInt = #line) -> [CGPoint] {
        var points: [CGPoint] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                XCTAssertTrue(points.isEmpty, "A summary connector must be continuous", file: file, line: line)
                points.append(element.points[0])
            case .addLineToPoint:
                points.append(element.points[0])
            default:
                XCTFail("Shared summary routes must retain their polyline contract", file: file, line: line)
            }
        }
        return points
    }

    /// Independent boundary-crossing oracle: do not shrink a body, since even
    /// a very thin valid rectangle must block a connector through its interior.
    private func summarySegmentEnters(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var cuts: [CGFloat] = [0, 1]
        if dx != 0 {
            for x in [rect.minX, rect.maxX] {
                let t = (x - a.x) / dx
                if t > 0 && t < 1 { cuts.append(t) }
            }
        }
        if dy != 0 {
            for y in [rect.minY, rect.maxY] {
                let t = (y - a.y) / dy
                if t > 0 && t < 1 { cuts.append(t) }
            }
        }
        cuts.sort()
        for (low, high) in zip(cuts, cuts.dropFirst()) where high > low {
            let t = (low + high) / 2
            let p = CGPoint(x: a.x + dx * t, y: a.y + dy * t)
            if p.x > rect.minX && p.x < rect.maxX && p.y > rect.minY && p.y < rect.maxY {
                return true
            }
        }
        return false
    }

    @discardableResult
    private func assertSummaryClear(_ path: CGPath, from start: CGPoint, label: CGRect,
                                    obstacles: [CGRect],
                                    file: StaticString = #filePath, line: UInt = #line) -> [CGPoint] {
        let points = summaryPoints(path, file: file, line: line)
        guard points.count >= 2, let first = points.first, let last = points.last else {
            XCTFail("Expected a supported clear connector", file: file, line: line)
            return points
        }
        XCTAssertEqual(first, start, file: file, line: line)
        let nearest = CGPoint(x: max(label.minX, min(label.maxX, start.x)),
                              y: max(label.minY, min(label.maxY, start.y)))
        let distance = hypot(nearest.x - start.x, nearest.y - start.y)
        let expected = CGPoint(x: nearest.x - (nearest.x - start.x) / distance * 4,
                               y: nearest.y - (nearest.y - start.y) / distance * 4)
        XCTAssertEqual(last.x, expected.x, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(last.y, expected.y, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(hypot(last.x - nearest.x, last.y - nearest.y), 4,
                       accuracy: 0.000001, file: file, line: line)
        for point in points {
            XCTAssertTrue(point.x.isFinite && point.y.isFinite, file: file, line: line)
        }
        let bodies = obstacles + [label]
        for (a, b) in zip(points, points.dropFirst()) {
            for rect in bodies {
                XCTAssertFalse(summarySegmentEnters(a, b, rect),
                               "Connector entered a topic or its label", file: file, line: line)
            }
        }
        return points
    }

    func testSummaryConnectorPreservesClearNearestEdgeAndGap() {
        let cases: [(CGPoint, CGRect, CGPoint)] = [
            (.zero, CGRect(x: 100, y: -10, width: 20, height: 20), CGPoint(x: 96, y: 0)),
            (.zero, CGRect(x: 30, y: 40, width: 20, height: 20), CGPoint(x: 27.6, y: 36.8)),
            (CGPoint(x: -100, y: -50), CGRect(x: -40, y: -60, width: 20, height: 20),
             CGPoint(x: -44, y: -50))
        ]
        for (start, label, expected) in cases {
            let path = AnnotationLayout.summaryConnector(from: start, to: label, avoiding: [])
            let points = assertSummaryClear(path, from: start, label: label, obstacles: [])
            XCTAssertEqual(points.count, 2)
            XCTAssertEqual(points.last?.x ?? CGFloat.nan, expected.x, accuracy: 0.000001)
            XCTAssertEqual(points.last?.y ?? CGFloat.nan, expected.y, accuracy: 0.000001)
        }
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: .zero, to: CGRect(x: 12, y: -10, width: 20, height: 20), avoiding: []).isEmpty)
        let label = CGRect(x: 13, y: -10, width: 20, height: 20)
        let path = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: [])
        XCTAssertEqual(assertSummaryClear(path, from: .zero, label: label, obstacles: []).last,
                       CGPoint(x: 9, y: 0))
    }

    func testSummaryConnectorRoutesAroundTallWallsOnEitherBraceSide() {
        for left in [false, true] {
            func rect(_ value: CGRect) -> CGRect {
                left ? CGRect(x: -value.maxX, y: value.minY, width: value.width, height: value.height) : value
            }
            let start = CGPoint(x: left ? -339 : 339, y: 50)
            let label = rect(CGRect(x: 1352, y: 35, width: 80, height: 30))
            let obstacles = [
                CGRect(x: 0, y: 0, width: 100, height: 40),
                CGRect(x: 200, y: 0, width: 100, height: 100),
                CGRect(x: 340, y: -1000, width: 1000, height: 2100)
            ].map(rect)
            let path = AnnotationLayout.summaryConnector(from: start, to: label, avoiding: obstacles)
            let points = assertSummaryClear(path, from: start, label: label, obstacles: obstacles)
            XCTAssertGreaterThan(points.count, 2)
        }
    }

    func testSummaryConnectorDistinguishesEdgeContactFromThinBodyCrossing() {
        let label = CGRect(x: 100, y: -10, width: 20, height: 20)
        let touching = CGRect(x: 0, y: -5, width: 20, height: 10)
        let inward = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: [touching])
        XCTAssertGreaterThan(assertSummaryClear(inward, from: .zero, label: label,
                                                obstacles: [touching]).count, 2)

        let leftLabel = CGRect(x: -100, y: -10, width: 20, height: 20)
        let outward = AnnotationLayout.summaryConnector(from: .zero, to: leftLabel, avoiding: [touching])
        XCTAssertEqual(assertSummaryClear(outward, from: .zero, label: leftLabel,
                                           obstacles: [touching]), [.zero, CGPoint(x: -76, y: 0)])

        let thin = CGRect(x: 40, y: -0.00001, width: 20, height: 0.00002)
        let thinPath = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: [thin])
        XCTAssertGreaterThan(assertSummaryClear(thinPath, from: .zero, label: label,
                                                obstacles: [thin]).count, 2)
    }

    func testSummaryConnectorDoesNotDrawOutOfAnOccupiedEndpoint() {
        let label = CGRect(x: 100, y: -10, width: 20, height: 20)
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: .zero, to: label, avoiding: [CGRect(x: -1, y: -1, width: 2, height: 2)]).isEmpty)
        // The label itself is clear, but the old endpoint four points before it is not.
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: .zero, to: label, avoiding: [CGRect(x: 90, y: -5, width: 10, height: 10)]).isEmpty)
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: CGPoint(x: CGFloat.nan, y: 0), to: label, avoiding: []).isEmpty)
        // Finite coordinates can still lose a thin obstacle when translated,
        // or lose the four-point label gap. Such arithmetic is unsupported.
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: CGPoint(x: -1e16, y: 0),
            to: CGRect(x: 1e16, y: -10, width: 100, height: 20),
            avoiding: [CGRect(x: 40, y: -1, width: 0.00001, height: 2)]).isEmpty)
        XCTAssertTrue(AnnotationLayout.summaryConnector(
            from: CGPoint(x: 1e17 - 64, y: 0),
            to: CGRect(x: 1e17, y: -10, width: 32, height: 20), avoiding: []).isEmpty)
    }

    func testSummaryRoutingRefinesSecondaryBlockersWithoutCrossingItsLabel() {
        let label = CGRect(x: 100, y: -10, width: 20, height: 20)
        let obstacles = [
            CGRect(x: 40, y: -20, width: 52, height: 1020),
            // This body does not intersect the original horizontal line, but
            // blocks the short route around the first body's upper corner.
            CGRect(x: 80, y: -100, width: 20, height: 99)
        ]
        let path = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: obstacles)
        assertSummaryClear(path, from: .zero, label: label, obstacles: obstacles)
    }

    func testSummaryRoutingIsDeterministicAcrossObstacleOrderAndDuplicates() {
        let label = CGRect(x: 100, y: -10, width: 20, height: 20)
        let obstacles = [
            CGRect(x: 35, y: -10, width: 20, height: 20),
            CGRect(x: 65, y: 0, width: 15, height: 30),
            CGRect(x: -500, y: 600, width: 100, height: 100)
        ]
        let path = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: obstacles)
        let reference = assertSummaryClear(path, from: .zero, label: label, obstacles: obstacles)
        let reordered = Array(obstacles.reversed()) + [obstacles[0], obstacles[1]]
        let other = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: reordered)
        XCTAssertEqual(assertSummaryClear(other, from: .zero, label: label, obstacles: reordered), reference)
    }

    func testSummaryRoutingRetainsItsLocalRouteAmongFiveThousandBodies() {
        let label = CGRect(x: 100, y: -10, width: 20, height: 20)
        let blocker = CGRect(x: 40, y: -10, width: 20, height: 20)
        let isolated = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: [blocker])
        let reference = assertSummaryClear(isolated, from: .zero, label: label, obstacles: [blocker])
        var obstacles = [blocker]
        obstacles += (0..<4_999).map { index in
            CGRect(x: 10_000 + CGFloat(index % 100) * 40,
                   y: 10_000 + CGFloat(index / 100) * 40, width: 20, height: 20)
        }
        let path = AnnotationLayout.summaryConnector(from: .zero, to: label, avoiding: obstacles)
        XCTAssertEqual(assertSummaryClear(path, from: .zero, label: label, obstacles: obstacles), reference)
        // A correctness/load fixture only; execution and profiling belong to Manager.
    }
}
