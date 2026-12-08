import XCTest
import Foundation
import CoreGraphics
import MindMapCore

final class AnnotationLayoutTests: XCTestCase {
    private func id(_ value: Int) -> UUID {
        let suffix = String(value, radix: 16)
        return UUID(uuidString: "00000000-0000-0000-0000-" + String(repeating: "0", count: 12 - suffix.count) + suffix)!
    }

    /// Actual integration-media4 map geometry, translated to the root origin
    /// and divided by the snapshot camera's 1.15 scale. No text-width guess is
    /// needed to reproduce the two visually observed annotation collisions.
    private func richFixture() -> (Sheet, LayoutResult) {
        var notes = Topic(id: id(3), title: "Field notes")
        notes.notes = "# Research brief\nKeep the idea readable."
        var references = Topic(id: id(4), title: "References")
        references.link = "https://example.org/research"
        let discover = Topic(id: id(2), title: "Discover", children: [notes, references])
        var image = Topic(id: id(6), title: "Image study")
        image.labels = ["Design", "Approved"]
        image.link = "xmind:#" + id(7).uuidString
        var equation = Topic(id: id(7), title: "Equation")
        equation.equation = #"\frac{\alpha+\beta}{\sqrt{x^2+y^2}}=\gamma"#
        let create = Topic(id: id(5), title: "Create", children: [image, equation])
        let review = Topic(id: id(9), title: "Review")
        var publish = Topic(id: id(10), title: "Publish")
        publish.callout = "Keep the export local"
        let deliver = Topic(id: id(8), title: "Deliver", children: [review, publish])
        let root = Topic(id: id(1), title: "Aexus · Rich Media", children: [discover, create, deliver])
        var sheet = Sheet(id: id(200), title: "Rich media", root: root)
        sheet.skeleton = .right
        var boundary = Boundary(topics: [image.id, equation.id], title: "Creative work")
        boundary.id = id(101)
        var summary = Summary(topics: [review.id, publish.id], title: "Ready to ship")
        summary.id = id(102)
        sheet.boundaries = [boundary]
        sheet.summaries = [summary]
        let frames: [UUID: CGRect] = [
            id(1): CGRect(x: 0, y: 0, width: 269, height: 59),
            id(2): CGRect(x: 323, y: -203, width: 100, height: 39),
            id(3): CGRect(x: 477, y: -234.5, width: 149, height: 39),
            id(4): CGRect(x: 477, y: -171.5, width: 137, height: 39),
            id(5): CGRect(x: 323, y: 28, width: 86, height: 39),
            id(6): CGRect(x: 463, y: -108.5, width: 222, height: 162),
            id(7): CGRect(x: 463, y: 77.5, width: 104, height: 90),
            id(8): CGRect(x: 323, y: 223, width: 87, height: 39),
            id(9): CGRect(x: 464, y: 191.5, width: 112, height: 39),
            id(10): CGRect(x: 464, y: 254.5, width: 87, height: 39),
        ]
        let edges = root.flattened.flatMap { parent in
            parent.children.map { LayoutEdge(parent: parent.id, child: $0.id) }
        }
        return (sheet, LayoutResult(frames: frames, edges: edges))
    }

    private func assertClear(_ placements: AnnotationPlacements, layout: LayoutResult,
                             additionalObstacles: [CGRect] = [],
                             file: StaticString = #filePath, line: UInt = #line) {
        let labels = Array(placements.callouts.values) + Array(placements.boundaryLabels.values)
            + Array(placements.summaryLabels.values)
        let obstacles = Array(layout.frames.values) + additionalObstacles
        for (index, rect) in labels.enumerated() {
            XCTAssertTrue(rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite,
                          "Nonfinite annotation geometry", file: file, line: line)
            XCTAssertGreaterThan(rect.width, 0, file: file, line: line)
            XCTAssertGreaterThan(rect.height, 0, file: file, line: line)
            XCTAssertTrue(placements.bounds.contains(rect), "Annotation omitted from fit/export bounds", file: file, line: line)
            for obstacle in obstacles {
                XCTAssertFalse(rect.intersects(obstacle), "Annotation intersects topic or badge: \(rect) / \(obstacle)",
                               file: file, line: line)
            }
            for other in labels.dropFirst(index + 1) {
                XCTAssertFalse(rect.intersects(other), "Placed annotation bodies/text overlap", file: file, line: line)
            }
        }
    }

    func testActualRichMediaCollisionFixtureHasClearAnnotationsAndBadges() throws {
        let (sheet, layout) = richFixture()
        let reference = try XCTUnwrap(layout.frames[id(4)])
        let review = try XCTUnwrap(layout.frames[id(9)])
        // These old fixed positions visibly failed in the Manager's 2x capture.
        XCTAssertTrue(CGRect(x: 457, y: -139.5, width: 90, height: 16).intersects(reference))
        XCTAssertTrue(CGRect(x: 515.5, y: 221.5, width: 130, height: 23).intersects(review))

        let result = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertEqual(result.callouts.count, 1)
        XCTAssertEqual(result.boundaryLabels.count, 1)
        XCTAssertEqual(result.summaryLabels.count, 1)
        let badges = [id(3), id(4), id(6)].compactMap { layout.frames[$0] }.map {
            CGRect(x: $0.minX + 3, y: $0.maxY + 1, width: 12, height: 17)
        }
        let braceStrip = CGRect(x: 587, y: 187.5, width: 32, height: 110)
        assertClear(result, layout: layout, additionalObstacles: badges + [braceStrip])
        XCTAssertEqual(layout.frames[id(4)], reference, "Annotation placement must not reflow nodes")
        XCTAssertEqual(sheet.root.find(id(10))?.callout, "Keep the export local")
    }

    func testCalloutAlsoAvoidsUntitledSummaryBrace() throws {
        var (sheet, layout) = richFixture()
        sheet.summaries[0].title = ""
        let result = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertNotNil(result.callouts[id(10)])
        XCTAssertTrue(result.summaryLabels.isEmpty)
        let braceStrip = CGRect(x: 587, y: 187.5, width: 32, height: 110)
        assertClear(result, layout: layout, additionalObstacles: [braceStrip])
    }

    func testPlacementIsDeterministicAcrossDictionaryInsertionOrder() {
        let (sheet, layout) = richFixture()
        let ordered = layout.frames.sorted { $0.key.uuidString < $1.key.uuidString }
        let rebuilt = LayoutResult(frames: Dictionary(uniqueKeysWithValues: ordered.reversed()), edges: layout.edges)
        let first = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertEqual(first, AnnotationLayout.compute(sheet, layout: layout))
        XCTAssertEqual(first, AnnotationLayout.compute(sheet, layout: rebuilt))
    }

    func testCollapsedDescendantsOmitTheirAnnotationsButKeepVisibleOwner() throws {
        var (sheet, _) = richFixture()
        _ = sheet.update(id(8)) { topic in
            topic.collapsed = true
            topic.callout = "Visible collapsed branch"
        }
        var hiddenBoundary = Boundary(topics: [id(10)], title: "Hidden leaf")
        hiddenBoundary.id = id(103)
        sheet.boundaries.append(hiddenBoundary)
        let layout = MindLayout.compute(sheet)
        XCTAssertNil(layout.frames[id(9)])
        XCTAssertNil(layout.frames[id(10)])
        let result = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertNil(result.callouts[id(10)])
        XCTAssertNotNil(result.callouts[id(8)])
        XCTAssertNil(result.summaryLabels[id(102)])
        XCTAssertNil(result.boundaryLabels[id(103)])
        XCTAssertNotNil(result.boundaryLabels[id(101)])
        assertClear(result, layout: layout)
    }

    func testNestedSummaryUsesVisibleDescendantEnvelope() throws {
        var (sheet, layout) = richFixture()
        let descendant = Topic(id: id(11), title: "Nested far leaf")
        _ = sheet.update(id(6)) { $0.children.append(descendant) }
        var summary = Summary(topics: [id(5)], title: "Nested range")
        summary.id = id(104)
        sheet.summaries = [summary]
        var frames = layout.frames
        let farFrame = CGRect(x: 960, y: 320, width: 100, height: 40)
        frames[descendant.id] = farFrame
        layout = LayoutResult(frames: frames, edges: layout.edges + [LayoutEdge(parent: id(6), child: descendant.id)])
        let result = AnnotationLayout.compute(sheet, layout: layout)
        let label = try XCTUnwrap(result.summaryLabels[summary.id])
        XCTAssertGreaterThanOrEqual(label.minX, farFrame.maxX + 40,
                                    "Summary must use the complete visible subtree, not only the parent frame")
        assertClear(result, layout: layout)
    }

    func testLongAndMultilineTextGrowsVerticallyWithinBoundedWidths() throws {
        var (sheet, layout) = richFixture()
        let long = String(repeating: "Readable annotation text 中文 ", count: 16) + "\nSecond paragraph\n"
        _ = sheet.update(id(10)) { $0.callout = long }
        sheet.boundaries[0].title = long
        sheet.summaries[0].title = long
        let result = AnnotationLayout.compute(sheet, layout: layout)
        let callout = try XCTUnwrap(result.callouts[id(10)])
        let boundary = try XCTUnwrap(result.boundaryLabels[id(101)])
        let summary = try XCTUnwrap(result.summaryLabels[id(102)])
        for rect in [callout, boundary, summary] {
            XCTAssertLessThanOrEqual(rect.width, 240)
            XCTAssertGreaterThan(rect.height, 40, "Wrapped text must not reuse a one-line fixed height")
        }
        XCTAssertGreaterThan(callout.insetBy(dx: 8, dy: 5).height, 28)
        assertClear(result, layout: layout)
    }

    func testEmptyAnnotationsReturnNullBoundsAndNoPlacements() {
        var (sheet, layout) = richFixture()
        _ = sheet.update(id(10)) { $0.callout = nil }
        sheet.boundaries = []
        sheet.summaries = []
        let result = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertTrue(result.callouts.isEmpty && result.boundaryLabels.isEmpty && result.summaryLabels.isEmpty)
        XCTAssertTrue(result.bounds.isNull)
    }

    func testSparseAnnotationsRemainClearAmongFiveThousandVisibleTopics() {
        var topics: [Topic] = []
        var frames: [UUID: CGRect] = [id(1): CGRect(x: -220, y: 0, width: 120, height: 44)]
        for index in 0..<5_000 {
            var topic = Topic(id: id(index + 1_000), title: "Topic \(index)")
            if index.isMultiple(of: 1_000) { topic.callout = "Callout \(index)" }
            if index.isMultiple(of: 17) { topic.link = "https://example.org/\(index)" }
            topics.append(topic)
            frames[topic.id] = CGRect(x: CGFloat(index % 50) * 150, y: CGFloat(index / 50) * 76,
                                      width: 112, height: 38)
        }
        let root = Topic(id: id(1), title: "Dense fixture", children: topics)
        let sheet = Sheet(id: id(200), root: root)
        let layout = LayoutResult(frames: frames, edges: topics.map { LayoutEdge(parent: root.id, child: $0.id) })
        let result = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertEqual(result.callouts.count, 5)
        assertClear(result, layout: layout)
        // Correctness under load only: no machine-dependent wall-clock gate.
    }
}
