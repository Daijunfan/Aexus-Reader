import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// Production geometry contracts for mixed layouts and readable annotations.
/// Manager runs these centrally; no machine-dependent time or refresh-rate gate.
final class V5LayoutTests: XCTestCase {
    private func matrixFixture(_ skeleton: Skeleton, compact: Bool, reversed: Bool)
        -> (sheet: Sheet, branch: UUID, descendants: Set<UUID>) {
        let leaf = Topic(title: "Last descendant")
        let middle = Topic(title: "Near descendant", children: [leaf])
        var branch = Topic(title: "Mixed branch", children: [middle])
        if skeleton == .matrix {
            branch.skeleton = reversed ? .organizationUp : .organization
        } else {
            branch.skeleton = reversed ? .left : .right
        }
        var sheet = Sheet(root: Topic(title: "Matrix", children: [
            branch, Topic(title: "Second"), Topic(title: "Third"), Topic(title: "Fourth")
        ]))
        sheet.skeleton = skeleton
        sheet.options.compact = compact
        sheet.options.freePosition = false
        return (sheet, branch.id, [middle.id, leaf.id])
    }

    /// Tests only the geometric meaning of an orthogonal segment, not the
    /// production router's search order, clearance or number of control points.
    private func segmentEnters(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect,
                               file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let r = rect.insetBy(dx: 0.001, dy: 0.001)
        guard r.width > 0, r.height > 0 else { return false }
        if abs(a.x - b.x) < 0.0001 {
            return a.x > r.minX && a.x < r.maxX
                && max(a.y, b.y) > r.minY && min(a.y, b.y) < r.maxY
        }
        if abs(a.y - b.y) < 0.0001 {
            return a.y > r.minY && a.y < r.maxY
                && max(a.x, b.x) > r.minX && min(a.x, b.x) < r.maxX
        }
        XCTFail("Matrix connections must remain orthogonal", file: file, line: line)
        return true
    }

    private func onBoundary(_ point: CGPoint, _ rect: CGRect) -> Bool {
        let epsilon: CGFloat = 0.001
        guard point.x >= rect.minX - epsilon, point.x <= rect.maxX + epsilon,
              point.y >= rect.minY - epsilon, point.y <= rect.maxY + epsilon else { return false }
        return abs(point.x - rect.minX) < epsilon || abs(point.x - rect.maxX) < epsilon
            || abs(point.y - rect.minY) < epsilon || abs(point.y - rect.maxY) < epsilon
    }

    func testReversedMatrixEntriesAvoidDescendantBodies() throws {
        for skeleton in [Skeleton.matrix, .matrixColumn] {
            for compact in [false, true] {
                let fixture = matrixFixture(skeleton, compact: compact, reversed: true)
                let sheet = fixture.sheet
                let layout = MindLayout.compute(sheet)
                let scene = StructureGeometry.compute(sheet, layout: layout)
                let branch = try XCTUnwrap(layout.frames[fixture.branch])
                let cell = try XCTUnwrap(layout.cellGroups[sheet.root.id]?[fixture.branch])
                let connection = try XCTUnwrap(scene.connections.first {
                    $0.parent == sheet.root.id && $0.child == fixture.branch
                })
                XCTAssertEqual(connection.kind, .polyline)
                XCTAssertEqual(scene.connections.count, layout.edges.count)
                XCTAssertEqual(Set(scene.connections.map { LayoutEdge(parent: $0.parent, child: $0.child) }),
                               Set(layout.edges))
                let first = try XCTUnwrap(connection.points.first)
                let last = try XCTUnwrap(connection.points.last)
                XCTAssertTrue(onBoundary(first, cell))
                XCTAssertTrue(onBoundary(last, branch))
                XCTAssertTrue(connection.points.allSatisfy {
                    $0.x.isFinite && $0.y.isFinite && cell.insetBy(dx: -0.001, dy: -0.001).contains($0)
                }, "The automatic matrix has reserved enough space for its entry")

                for (id, rect) in layout.frames where id != sheet.root.id && id != fixture.branch {
                    for (a, b) in zip(connection.points, connection.points.dropFirst()) {
                        XCTAssertFalse(segmentEnters(a, b, rect),
                                       "\(skeleton), compact=\(compact): entry crosses topic \(id)")
                    }
                }

                // Prove this fixture exercises the old defect, rather than
                // accepting an already-clear entry that needed no detour.
                let oldStart = skeleton == .matrix
                    ? CGPoint(x: branch.midX, y: cell.minY)
                    : CGPoint(x: cell.minX, y: branch.midY)
                let oldEnd = skeleton == .matrix
                    ? CGPoint(x: branch.midX, y: branch.minY)
                    : CGPoint(x: branch.minX, y: branch.midY)
                XCTAssertTrue(fixture.descendants.contains { id in
                    guard let rect = layout.frames[id] else { return false }
                    return segmentEnters(oldStart, oldEnd, rect)
                })
            }
        }
    }

    func testOrdinaryMatrixEntriesRemainDirect() throws {
        for skeleton in [Skeleton.matrix, .matrixColumn] {
            for compact in [false, true] {
                let fixture = matrixFixture(skeleton, compact: compact, reversed: false)
                let layout = MindLayout.compute(fixture.sheet)
                let scene = StructureGeometry.compute(fixture.sheet, layout: layout)
                let connection = try XCTUnwrap(scene.connections.first {
                    $0.parent == fixture.sheet.root.id && $0.child == fixture.branch
                })
                let first = try XCTUnwrap(connection.points.first)
                let last = try XCTUnwrap(connection.points.last)
                let branch = try XCTUnwrap(layout.frames[fixture.branch])
                let cell = try XCTUnwrap(layout.cellGroups[fixture.sheet.root.id]?[fixture.branch])
                XCTAssertEqual(connection.kind, .polyline)
                XCTAssertGreaterThanOrEqual(connection.points.count, 2)
                XCTAssertTrue(onBoundary(first, cell))
                XCTAssertTrue(onBoundary(last, branch))
                let length = zip(connection.points, connection.points.dropFirst()).reduce(CGFloat.zero) {
                    $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)
                }
                XCTAssertGreaterThan(length, 0)
                XCTAssertEqual(length, hypot(last.x - first.x, last.y - first.y), accuracy: 0.001,
                               "Clear matrix entries must not acquire an unnecessary detour")
            }
        }
    }

    /// Conservative strips around actual rendered strokes. The interior of a
    /// transparent cell deliberately remains available to annotations.
    private func borderStrips(_ rect: CGRect, lineWidth: CGFloat = 1.5) -> [CGRect] {
        let half = lineWidth / 2
        return [
            CGRect(x: rect.minX - half, y: rect.minY - half,
                   width: rect.width + lineWidth, height: lineWidth),
            CGRect(x: rect.minX - half, y: rect.maxY - half,
                   width: rect.width + lineWidth, height: lineWidth),
            CGRect(x: rect.minX - half, y: rect.minY - half,
                   width: lineWidth, height: rect.height + lineWidth),
            CGRect(x: rect.maxX - half, y: rect.minY - half,
                   width: lineWidth, height: rect.height + lineWidth)
        ]
    }

    private func assertAnnotationsClear(_ placements: AnnotationPlacements, layout: LayoutResult,
                                        borders: [CGRect], file: StaticString = #filePath,
                                        line: UInt = #line) {
        let annotations = Array(placements.callouts.values) + Array(placements.boundaryLabels.values)
            + Array(placements.summaryLabels.values)
        let obstacles = Array(layout.frames.values) + borders.flatMap { borderStrips($0) }
        for (index, rect) in annotations.enumerated() {
            XCTAssertTrue(rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite
                          && rect.maxY.isFinite && rect.width > 0 && rect.height > 0,
                          "Annotations need finite, positive geometry", file: file, line: line)
            XCTAssertTrue(placements.bounds.contains(rect),
                          "Annotation bounds \(placements.bounds) do not contain \(rect)",
                          file: file, line: line)
            for obstacle in obstacles {
                XCTAssertFalse(rect.intersects(obstacle), "Annotation obscures a topic or border",
                               file: file, line: line)
            }
            for other in annotations.dropFirst(index + 1) {
                XCTAssertFalse(rect.intersects(other), "Annotation bodies overlap", file: file, line: line)
            }
        }
    }

    func testAnnotationBoundsRoundOutwardWithoutMovingPlacedRects() {
        // Decimal spans and a half-ULP tie both expose subtraction/addition
        // rounding without depending on text metrics or the placement search.
        for edge: CGFloat in [0.2, CGFloat.ulpOfOne / 2] {
            let first = CGRect(x: -1, y: -1, width: 0.25, height: 0.25)
            let second = CGRect(x: 0, y: 0, width: edge, height: edge)
            let callouts = [UUID(): first, UUID(): second]
            let placements = AnnotationPlacements(callouts: callouts)
            XCTAssertEqual(placements.callouts, callouts)
            XCTAssertEqual(placements.bounds.minX, first.minX)
            XCTAssertEqual(placements.bounds.minY, first.minY)
            XCTAssertTrue(placements.bounds.contains(first))
            XCTAssertTrue(placements.bounds.contains(second),
                          "Bounds must retain both maximum edges for span \(edge)")
        }
    }

    func testCalloutAvoidsUntitledBoundaryOutline() throws {
        var topic = Topic(title: "Topic")
        topic.callout = "Note"
        var sheet = Sheet(root: topic)
        sheet.boundaries = [Boundary(topics: [topic.id], title: "")]
        let frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        let layout = LayoutResult(frames: [topic.id: frame], edges: [])
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        XCTAssertNotNil(placements.callouts[topic.id])
        XCTAssertTrue(placements.boundaryLabels.isEmpty)
        assertAnnotationsClear(placements, layout: layout, borders: [frame.insetBy(dx: -14, dy: -14)])
    }

    func testUnobstructedBoundaryLabelKeepsItsPreferredTopSide() throws {
        let topic = Topic(title: "Topic")
        var sheet = Sheet(root: topic)
        let boundary = Boundary(topics: [topic.id], title: "Group")
        sheet.boundaries = [boundary]
        let frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        let outline = frame.insetBy(dx: -14, dy: -14)
        let layout = LayoutResult(frames: [topic.id: frame], edges: [])
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let label = try XCTUnwrap(placements.boundaryLabels[boundary.id])
        XCTAssertLessThan(label.maxY, outline.minY)
        assertAnnotationsClear(placements, layout: layout, borders: [outline])
    }

    func testMixedTableAnnotationsAvoidRenderedCellBorders() throws {
        for skeleton in [Skeleton.matrix, .matrixColumn, .treeTable, .treeTableVertical] {
            for compact in [false, true] {
                var leaf = Topic(title: "Nested leaf")
                leaf.callout = "Leaf note"
                var mixed = Topic(title: "Nested table", children: [leaf, Topic(title: "Another leaf")])
                mixed.skeleton = skeleton == .treeTableVertical ? .treeTable : .treeTableVertical
                mixed.callout = "Branch note"
                var peer = Topic(title: "Peer")
                peer.callout = "Peer note"
                var root = Topic(title: "Map", children: [mixed, peer])
                root.callout = "Root note"
                var sheet = Sheet(root: root)
                sheet.skeleton = skeleton
                sheet.options.compact = compact
                let layout = MindLayout.compute(sheet)
                let scene = StructureGeometry.compute(sheet, layout: layout)
                let borders = scene.decorations.compactMap { decoration -> CGRect? in
                    guard decoration.kind == .matrixCell || decoration.kind == .matrixHeader else { return nil }
                    return decoration.rect
                }
                XCTAssertFalse(borders.isEmpty)
                let placements = AnnotationLayout.compute(sheet, layout: layout)
                XCTAssertEqual(placements.callouts.count, 4)
                assertAnnotationsClear(placements, layout: layout, borders: borders)
            }
        }
    }

    func testLargeCellInteriorRemainsUsableAndOrderIndependent() throws {
        var first = Topic(title: "First")
        first.callout = "Note"
        first.skeleton = .treeTable
        let other = Topic(title: "Other")
        let root = Topic(title: "Matrix", children: [first, other])
        var sheet = Sheet(root: root)
        sheet.skeleton = .matrixColumn
        let cell = CGRect(x: -200, y: -160, width: 500, height: 400)
        let nestedCell = CGRect(x: -120, y: -100, width: 360, height: 240)
        let otherCell = CGRect(x: 520, y: -160, width: 400, height: 400)
        let frames = [
            root.id: CGRect(x: -500, y: 0, width: 120, height: 44),
            first.id: CGRect(x: 0, y: 0, width: 100, height: 40),
            other.id: CGRect(x: 650, y: 0, width: 100, height: 40)
        ]
        let groups = [root.id: [first.id: cell, other.id: otherCell], first.id: [first.id: nestedCell]]
        let edges = [LayoutEdge(parent: root.id, child: first.id), LayoutEdge(parent: root.id, child: other.id)]
        let layout = LayoutResult(frames: frames, edges: edges, cellGroups: groups)
        let placements = AnnotationLayout.compute(sheet, layout: layout)
        let bubble = try XCTUnwrap(placements.callouts[first.id])
        XCTAssertTrue(nestedCell.contains(bubble))
        XCTAssertTrue(cell.contains(bubble))
        assertAnnotationsClear(placements, layout: layout, borders: [cell, nestedCell, otherCell])

        var reordered: [UUID: [UUID: CGRect]] = [:]
        for owner in groups.keys.sorted(by: { $0.uuidString < $1.uuidString }).reversed() {
            var cells: [UUID: CGRect] = [:]
            let source = try XCTUnwrap(groups[owner])
            for id in source.keys.sorted(by: { $0.uuidString < $1.uuidString }).reversed() {
                cells[id] = source[id]
            }
            reordered[owner] = cells
        }
        let reversed = LayoutResult(frames: frames, edges: edges, cellGroups: reordered)
        XCTAssertEqual(placements, AnnotationLayout.compute(sheet, layout: reversed))
    }

    private func mixedLargeSheet(compact: Bool) -> Sheet {
        let modes = Skeleton.allCases
        let branches = (0..<48).map { branchIndex -> Topic in
            let children = (0..<9).map { childIndex -> Topic in
                let leaves = (0..<11).map { leafIndex in
                    Topic(title: leafIndex.isMultiple(of: 2) ? "Detail" : "研发 / Long title")
                }
                var child = Topic(title: "Branch \(branchIndex).\(childIndex)", children: leaves)
                child.skeleton = modes[(branchIndex + childIndex * 5 + 7) % modes.count]
                if childIndex.isMultiple(of: 3) { child.labels = ["Review"] }
                if childIndex.isMultiple(of: 5) { child.notes = "Keep this note with its topic." }
                return child
            }
            var branch = Topic(title: "Group \(branchIndex)", children: children)
            branch.skeleton = modes[branchIndex % modes.count]
            return branch
        }
        var sheet = Sheet(root: Topic(title: "Mixed structure workload", children: branches))
        sheet.skeleton = .mindmap
        sheet.options.compact = compact
        sheet.options.freePosition = false
        return sheet
    }

    private func visibleTopology(_ sheet: Sheet) -> (ids: Set<UUID>, edges: Set<LayoutEdge>) {
        var ids = Set<UUID>(), edges = Set<LayoutEdge>()
        var pending = [sheet.root] + sheet.floating
        while let topic = pending.popLast() {
            ids.insert(topic.id)
            guard !topic.collapsed else { continue }
            for child in topic.children {
                edges.insert(LayoutEdge(parent: topic.id, child: child.id))
                pending.append(child)
            }
        }
        return (ids, edges)
    }

    /// Independent sweep-line overlap oracle; choose the longer normalized
    /// axis to avoid an all-pairs assertion loop for very wide or tall maps.
    private func firstOverlappingPair(_ layout: LayoutResult) -> (UUID, UUID)? {
        let values = Array(layout.frames)
        guard values.count > 1 else { return nil }
        let averageWidth = values.reduce(CGFloat.zero) { $0 + $1.value.width } / CGFloat(values.count)
        let averageHeight = values.reduce(CGFloat.zero) { $0 + $1.value.height } / CGFloat(values.count)
        let horizontal = layout.bounds.width / max(1, averageWidth)
            >= layout.bounds.height / max(1, averageHeight)
        let ordered = values.sorted {
            horizontal ? $0.value.minX < $1.value.minX : $0.value.minY < $1.value.minY
        }
        var active: [(key: UUID, value: CGRect)] = []
        for item in ordered {
            active.removeAll {
                horizontal ? $0.value.maxX <= item.value.minX + 0.001
                    : $0.value.maxY <= item.value.minY + 0.001
            }
            for other in active {
                let overlap = item.value.intersection(other.value)
                if !overlap.isNull, overlap.width > 0.001, overlap.height > 0.001 {
                    return (item.key, other.key)
                }
            }
            active.append(item)
        }
        return nil
    }

    func testFiveThousandMixedTopicsStayDisjointAndRestoreAfterFold() {
        for compact in [false, true] {
            var sheet = mixedLargeSheet(compact: compact)
            let expected = visibleTopology(sheet)
            let original = MindLayout.compute(sheet)
            XCTAssertEqual(original.frames.count, 5_233)
            XCTAssertEqual(original.edges.count, 5_232)
            XCTAssertEqual(Set(original.frames.keys), expected.ids)
            XCTAssertEqual(Set(original.edges), expected.edges)
            XCTAssertTrue(original.frames.values.allSatisfy {
                $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
                    && $0.width > 0 && $0.height > 0
            })
            XCTAssertNil(firstOverlappingPair(original), "Mixed automatic topic bodies must remain disjoint")
            let scene = StructureGeometry.compute(sheet, layout: original)
            XCTAssertEqual(scene.connections.count, expected.edges.count)
            XCTAssertEqual(Set(scene.connections.map { LayoutEdge(parent: $0.parent, child: $0.child) }),
                           expected.edges)

            let repeated = MindLayout.compute(sheet)
            XCTAssertEqual(repeated.frames, original.frames)
            XCTAssertEqual(repeated.cellGroups, original.cellGroups)
            XCTAssertEqual(repeated.resolvedSkeletons, original.resolvedSkeletons)

            sheet.root.children[12].collapsed = true
            let folded = MindLayout.compute(sheet)
            let foldedTopology = visibleTopology(sheet)
            XCTAssertEqual(folded.frames.count, 5_125)
            XCTAssertEqual(Set(folded.frames.keys), foldedTopology.ids)
            XCTAssertEqual(Set(folded.edges), foldedTopology.edges)
            XCTAssertNil(firstOverlappingPair(folded))
            sheet.root.children[12].collapsed = false
            let restored = MindLayout.compute(sheet)
            XCTAssertEqual(restored.frames, original.frames)
            XCTAssertEqual(restored.cellGroups, original.cellGroups)
            XCTAssertEqual(restored.resolvedSkeletons, original.resolvedSkeletons)
        }
    }
}
