import XCTest
import Foundation
import CoreGraphics
import MindMapCore

/// V2 QA: deterministic work, fold/restore, deep topology, and repeatable
/// wall-clock observations. A layout timing is not a display refresh-rate
/// measurement; do not turn these samples into a 120 Hz assertion.
final class V2PerfTests: XCTestCase {
    private func mixedSheet(branches: Int, leaves: Int) -> Sheet {
        let skeletons = Skeleton.allCases
        let nodes = (0..<branches).map { i -> Topic in
            var branch = Topic(title: "Branch \(i) 研发", children: (0..<leaves).map { j in
                Topic(title: "Leaf \(i).\(j) — \(j % 7 == 0 ? "内容与较长标题" : "detail")")
            })
            branch.skeleton = skeletons[i % skeletons.count]
            return branch
        }
        return Sheet(title: "V2 performance", root: Topic(title: "Roadmap / 路线图", children: nodes))
    }

    private func visibleTopology(_ sheet: Sheet) -> (Set<UUID>, Set<LayoutEdge>) {
        var ids = Set<UUID>(), edges = Set<LayoutEdge>()
        var stack = [sheet.root] + sheet.floating
        while let node = stack.popLast() {
            ids.insert(node.id)
            guard !node.collapsed else { continue }
            for child in node.children {
                edges.insert(LayoutEdge(parent: node.id, child: child.id))
                stack.append(child)
            }
        }
        return (ids, edges)
    }

    private func validate(_ sheet: Sheet, _ result: LayoutResult, _ scene: StructureScene,
                          file: StaticString = #filePath, line: UInt = #line) {
        let (ids, edges) = visibleTopology(sheet)
        XCTAssertEqual(Set(result.frames.keys), ids, file: file, line: line)
        XCTAssertEqual(Set(result.edges), edges, file: file, line: line)
        XCTAssertEqual(result.edges.count, edges.count, file: file, line: line)
        XCTAssertEqual(Set(scene.connections.map { LayoutEdge(parent: $0.parent, child: $0.child) }),
                       edges, file: file, line: line)
        XCTAssertEqual(scene.connections.count, edges.count, file: file, line: line)
        let badFrame = result.frames.first { _, r in
            !r.minX.isFinite || !r.minY.isFinite || !r.width.isFinite || !r.height.isFinite ||
            r.width <= 0 || r.height <= 0
        }
        XCTAssertNil(badFrame, "Non-finite or empty topic frame", file: file, line: line)
        let badConnection = scene.connections.first { path in
            path.points.count < 2 || path.points.contains { !$0.x.isFinite || !$0.y.isFinite }
        }
        XCTAssertNil(badConnection, "Invalid connection coordinates", file: file, line: line)
    }

    private func sameGeometry(_ lhs: StructureScene, _ rhs: StructureScene,
                              file: StaticString = #filePath, line: UInt = #line) {
        // Ignore drawing-array order when comparing geometry keyed by unique
        // topology. This avoids confusing randomized dictionary iteration with
        // nondeterministic node positions.
        let right = Dictionary(rhs.connections.map { (LayoutEdge(parent: $0.parent, child: $0.child), $0) },
                               uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(lhs.connections.count, rhs.connections.count, file: file, line: line)
        let difference = lhs.connections.first { edge in
            right[LayoutEdge(parent: edge.parent, child: edge.child)] != edge
        }
        XCTAssertNil(difference, "Connection geometry changed without a model edit", file: file, line: line)
        XCTAssertEqual(lhs.decorations.count, rhs.decorations.count, file: file, line: line)
        let byOwner = Dictionary(grouping: rhs.decorations, by: \.owner)
        let mismatch = lhs.decorations.first { item in
            !(byOwner[item.owner]?.contains(item) ?? false)
        }
        XCTAssertNil(mismatch, "Decoration geometry changed", file: file, line: line)
    }

    func testTenThousandNodeDeterministicLayoutAndFoldRestore() {
        var sheet = mixedSheet(branches: 100, leaves: 99)
        let t0 = ContinuousClock.now
        let original = MindLayout.compute(sheet)
        let t1 = ContinuousClock.now
        let scene = StructureGeometry.compute(sheet, layout: original)
        let t2 = ContinuousClock.now
        XCTAssertEqual(original.frames.count, 10_001)
        validate(sheet, original, scene)
        print("V2 PERF 10001 topics layout=\(t0.duration(to: t1)) scene=\(t1.duration(to: t2))")

        let repeatLayout = MindLayout.compute(sheet)
        XCTAssertEqual(original.frames, repeatLayout.frames)
        XCTAssertEqual(original.cellGroups, repeatLayout.cellGroups)
        sameGeometry(scene, StructureGeometry.compute(sheet, layout: repeatLayout))

        for index in stride(from: 0, to: sheet.root.children.count, by: 4) {
            sheet.root.children[index].collapsed = true
        }
        let folded = MindLayout.compute(sheet)
        let foldedScene = StructureGeometry.compute(sheet, layout: folded)
        XCTAssertEqual(folded.frames.count, 10_001 - 25 * 99)
        validate(sheet, folded, foldedScene)
        for index in sheet.root.children.indices { sheet.root.children[index].collapsed = false }
        let expanded = MindLayout.compute(sheet)
        XCTAssertEqual(expanded.frames, original.frames)
        XCTAssertEqual(expanded.cellGroups, original.cellGroups)
        sameGeometry(scene, StructureGeometry.compute(sheet, layout: expanded))
    }

    func testDeepChainAndFoldAtInteriorNode() {
        var topic = Topic(title: "Leaf 512")
        for index in (0..<512).reversed() {
            topic = Topic(title: "Depth \(index)", children: [topic])
        }
        var sheet = Sheet(root: topic)
        sheet.skeleton = .right
        let original = MindLayout.compute(sheet)
        let scene = StructureGeometry.compute(sheet, layout: original)
        XCTAssertEqual(original.frames.count, 513)
        validate(sheet, original, scene)
        let ordered = sheet.root.flattened
        XCTAssertTrue(sheet.update(ordered[256].id) { $0.collapsed = true })
        let folded = MindLayout.compute(sheet)
        XCTAssertEqual(folded.frames.count, 257)
        validate(sheet, folded, StructureGeometry.compute(sheet, layout: folded))
        XCTAssertTrue(sheet.update(ordered[256].id) { $0.collapsed = false })
        XCTAssertEqual(MindLayout.compute(sheet).frames, original.frames)
    }

    func testWideMapRepeatedLayoutTimingSamples() {
        var sheet = Sheet(root: Topic(title: "Wide map", children: (0..<1000).map {
            Topic(title: "Branch \($0)")
        }))
        sheet.skeleton = .mindmap
        let reference = MindLayout.compute(sheet)
        XCTAssertEqual(reference.frames.count, 1001)
        let clock = ContinuousClock()
        var durations: [Double] = []
        for _ in 0..<7 {
            let start = clock.now
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let elapsed = start.duration(to: clock.now).components
            durations.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            XCTAssertEqual(layout.frames, reference.frames)
            XCTAssertEqual(scene.connections.count, 1000)
        }
        let sorted = durations.sorted()
        print("V2 PERF 1001 topics layout+scene ms: min=\(sorted[0]) median=\(sorted[3]) max=\(sorted[6]); no display-rate assertion")
    }
}
