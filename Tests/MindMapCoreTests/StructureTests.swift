import XCTest
import Foundation
import CoreGraphics
import ImageIO
import MindMapCore
import MindMapCodec

/// Round-two acceptance tests. Identical content is rendered using each real structure,
/// so renaming a structure or changing only its theme cannot satisfy the tests.
final class StructureTests: XCTestCase {
    private func standardSheet(_ skeleton: Skeleton) -> Sheet {
        let branches = (0..<6).map { i in
            Topic(title: "Branch \(i + 1) 分支", children: [
                Topic(title: "Evidence \(i + 1)", children: [Topic(title: "Detail \(i + 1)")]),
                Topic(title: "Action \(i + 1)")
            ])
        }
        var sheet = Sheet(title: "Structure QA", root: Topic(title: "Central Topic 中心", children: branches))
        sheet.skeleton = skeleton
        return sheet
    }

    private func visibleIDs(_ sheet: Sheet) -> Set<UUID> {
        var result: Set<UUID> = []
        var stack = [sheet.root] + sheet.floating
        while let topic = stack.popLast() {
            result.insert(topic.id)
            if !topic.collapsed { stack.append(contentsOf: topic.children) }
        }
        return result
    }

    private func finite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }

    private func firstOverlap(_ frames: [UUID: CGRect]) -> (UUID, UUID)? {
        let ordered = frames.sorted { $0.value.minX < $1.value.minX }
        var active: [(UUID, CGRect)] = []
        for (id, rect) in ordered {
            active.removeAll { $0.1.maxX <= rect.minX + 0.5 }
            for (other, otherRect) in active {
                let intersection = rect.intersection(otherRect)
                if !intersection.isNull && intersection.width > 0.5 && intersection.height > 0.5 {
                    return (other, id)
                }
            }
            active.append((id, rect))
        }
        return nil
    }

    private func validate(_ sheet: Sheet, layout: LayoutResult, scene: StructureScene,
                          file: StaticString = #filePath, line: UInt = #line) {
        let ids = visibleIDs(sheet)
        XCTAssertEqual(Set(layout.frames.keys), ids, "Visible frames: \(sheet.skeleton)", file: file, line: line)
        var parent: [UUID: UUID] = [:]
        for topic in sheet.allTopics {
            for child in topic.children { parent[child.id] = topic.id }
        }
        let expected = Set(ids.compactMap { child -> LayoutEdge? in
            guard let p = parent[child], ids.contains(p) else { return nil }
            return LayoutEdge(parent: p, child: child)
        })
        XCTAssertEqual(Set(layout.edges), expected, "Layout topology: \(sheet.skeleton)", file: file, line: line)
        XCTAssertEqual(layout.edges.count, expected.count, "Duplicate layout edges", file: file, line: line)
        let represented = Set(scene.connections.map { LayoutEdge(parent: $0.parent, child: $0.child) })
        XCTAssertEqual(represented, expected, "Scene must preserve every visible tree edge: \(sheet.skeleton)", file: file, line: line)
        for (id, frame) in layout.frames {
            XCTAssertTrue(finite(frame.origin) && frame.width.isFinite && frame.height.isFinite &&
                          frame.width > 0 && frame.height > 0, "Invalid frame \(id)", file: file, line: line)
        }
        for connection in scene.connections {
            XCTAssertTrue(connection.points.allSatisfy(finite), "Nonfinite connection", file: file, line: line)
            switch connection.kind {
            case .polyline: XCTAssertGreaterThanOrEqual(connection.points.count, 2, file: file, line: line)
            case .cubic: XCTAssertEqual(connection.points.count, 4, file: file, line: line)
            }
        }
        for decoration in scene.decorations {
            XCTAssertTrue(ids.contains(decoration.owner), "Decoration owner is hidden or nonexistent", file: file, line: line)
            XCTAssertTrue(decoration.points.allSatisfy(finite), "Nonfinite decoration", file: file, line: line)
            if let rect = decoration.rect {
                XCTAssertTrue(finite(rect.origin) && rect.width.isFinite && rect.height.isFinite &&
                              rect.width >= 0 && rect.height >= 0, "Invalid decoration rect", file: file, line: line)
            }
        }
    }

    private func signature(_ sheet: Sheet, layout: LayoutResult, scene: StructureScene) -> String {
        let ordered = sheet.allTopics.map(\.id)
        let indexes = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset) })
        let origin = layout.frames[sheet.root.id]?.origin ?? .zero
        func point(_ p: CGPoint) -> String { "\(Int((p.x-origin.x).rounded())),\(Int((p.y-origin.y).rounded()))" }
        func rect(_ r: CGRect) -> String {
            "\(point(r.origin)),\(Int(r.width.rounded())),\(Int(r.height.rounded()))"
        }
        let frames = ordered.compactMap { layout.frames[$0] }.map(rect).joined(separator: ";")
        let lines = scene.connections.map {
            "\(indexes[$0.parent] ?? -1)-\(indexes[$0.child] ?? -1)-\($0.kind):\($0.points.map(point).joined(separator: ";"))"
        }.sorted().joined(separator: "|")
        let extra = scene.decorations.map {
            "\(indexes[$0.owner] ?? -1)-\($0.kind):\($0.points.map(point).joined(separator: ";")):\($0.rect.map(rect) ?? "")"
        }.sorted().joined(separator: "|")
        return frames + "\n" + lines + "\n" + extra
    }

    func testAllStructuresHaveDistinctGeometryAndValidTopology() {
        var signatures: [String: Skeleton] = [:]
        for skeleton in Skeleton.allCases {
            let sheet = standardSheet(skeleton)
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            validate(sheet, layout: layout, scene: scene)
            XCTAssertNil(firstOverlap(layout.frames), "\(skeleton): overlapping node frames")
            let key = signature(sheet, layout: layout, scene: scene)
            if let previous = signatures.updateValue(skeleton, forKey: key) {
                XCTFail("Structurally identical geometry: \(previous) and \(skeleton)")
            }
            let again = MindLayout.compute(sheet)
            XCTAssertEqual(key, signature(sheet, layout: again, scene: StructureGeometry.compute(sheet, layout: again)),
                           "\(skeleton): nondeterministic scene")
        }
        XCTAssertEqual(signatures.count, Skeleton.allCases.count)
    }

    func testFishbonesHaveOppositeSpinesAndSlantedRibs() throws {
        for skeleton in [Skeleton.fishboneLeft, .fishboneRight] {
            let sheet = standardSheet(skeleton)
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let root = try XCTUnwrap(layout.frames[sheet.root.id])
            let spine = try XCTUnwrap(scene.decorations.first { $0.owner == sheet.root.id && $0.kind == .spine },
                                      "Fishbone requires a real main spine")
            XCTAssertGreaterThanOrEqual(spine.points.count, 2)
            XCTAssertTrue(spine.points.allSatisfy { abs($0.y - root.midY) < 2 }, "Spine must align with the head")
            let tail = spine.points.map(\.x)
            if skeleton == .fishboneLeft {
                // The standard leftHeaded structure places its head at left,
                // with the tail/cause ribs extending toward +X.
                XCTAssertGreaterThan(try XCTUnwrap(tail.max()), root.maxX)
                XCTAssertTrue(sheet.root.children.compactMap { layout.frames[$0.id] }.allSatisfy { $0.midX > root.midX })
            } else {
                XCTAssertLessThan(try XCTUnwrap(tail.min()), root.minX)
                XCTAssertTrue(sheet.root.children.compactMap { layout.frames[$0.id] }.allSatisfy { $0.midX < root.midX })
            }
            let childFrames = sheet.root.children.compactMap { layout.frames[$0.id] }
            XCTAssertTrue(childFrames.contains { $0.midY < root.midY })
            XCTAssertTrue(childFrames.contains { $0.midY > root.midY })
            let ribs = scene.connections.filter { $0.parent == sheet.root.id }
            XCTAssertEqual(Set(ribs.map(\.child)).count, sheet.root.children.count)
            for rib in ribs {
                let hasDiagonal = zip(rib.points, rib.points.dropFirst()).contains { a, b in
                    abs(a.x - b.x) > 2 && abs(a.y - b.y) > 2
                }
                XCTAssertTrue(hasDiagonal, "Fishbone must use inclined ribs, not horizontal-only/vertical-only links")
            }
        }
    }

    func testTimelineAxesAreMonotonicAndHaveMilestones() throws {
        for skeleton in [Skeleton.timelineHorizontal, .timelineVertical, .timelineHorizontalUp, .timelineHorizontalDown] {
            let sheet = standardSheet(skeleton)
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let root = try XCTUnwrap(layout.frames[sheet.root.id])
            let axis = try XCTUnwrap(scene.decorations.first { $0.owner == sheet.root.id && $0.kind == .axis })
            XCTAssertGreaterThanOrEqual(axis.points.count, 2)
            let horizontal = skeleton != .timelineVertical
            let children = sheet.root.children.compactMap { layout.frames[$0.id] }
            let advance = children.map { horizontal ? $0.midX : $0.midY }
            XCTAssertTrue(zip(advance, advance.dropFirst()).allSatisfy { $0 < $1 }, "Milestones must advance in tree order")
            let orthogonal = children.map { horizontal ? $0.midY - root.midY : $0.midX - root.midX }
            switch skeleton {
            case .timelineHorizontalUp: XCTAssertTrue(orthogonal.allSatisfy { $0 < 0 }, "Up milestones stay above the axis")
            case .timelineHorizontalDown: XCTAssertTrue(orthogonal.allSatisfy { $0 > 0 }, "Down milestones stay below the axis")
            default: XCTAssertTrue(orthogonal.contains { $0 > 0 } && orthogonal.contains { $0 < 0 }, "Milestones alternate lanes")
            }
            let first = try XCTUnwrap(axis.points.first)
            if horizontal {
                XCTAssertTrue(axis.points.allSatisfy { abs($0.y - first.y) < 2 })
            } else {
                XCTAssertTrue(axis.points.allSatisfy { abs($0.x - first.x) < 2 })
            }
            let ticks = scene.decorations.filter { $0.owner == sheet.root.id && $0.kind == .tick }
            XCTAssertGreaterThanOrEqual(ticks.count, children.count, "Each milestone requires a visible tick")
        }
    }

    func testBracketMatrixAndOrganizationHaveSemanticDecorations() throws {
        for skeleton in [Skeleton.bracket, .bracketLeft, .matrix, .matrixColumn, .organization, .organizationUp] {
            let sheet = standardSheet(skeleton)
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let decorations = scene.decorations.filter { $0.owner == sheet.root.id }
            switch skeleton {
            case .bracket, .bracketLeft:
                let bracket = try XCTUnwrap(decorations.first { $0.kind == .bracket })
                XCTAssertGreaterThanOrEqual(bracket.points.count, 3)
                let root = try XCTUnwrap(layout.frames[sheet.root.id])
                for child in sheet.root.children {
                    let frame = try XCTUnwrap(layout.frames[child.id])
                    if skeleton == .bracketLeft { XCTAssertLessThan(frame.midX, root.midX) }
                    else { XCTAssertGreaterThan(frame.midX, root.midX) }
                }
            case .matrix, .matrixColumn:
                let cells = decorations.filter { $0.kind == .matrixCell }.compactMap(\.rect)
                XCTAssertGreaterThanOrEqual(cells.count, sheet.root.children.count,
                                            "Matrix needs actual cell boxes for the visible root children")
                for child in sheet.root.children {
                    let frame = try XCTUnwrap(layout.frames[child.id])
                    XCTAssertTrue(cells.contains { $0.insetBy(dx: -1, dy: -1).contains(frame) },
                                  "Matrix cell must contain its child frame")
                }
            case .organization, .organizationUp:
                let bus = try XCTUnwrap(decorations.first { $0.kind == .bus })
                XCTAssertGreaterThanOrEqual(bus.points.count, 2)
                let root = try XCTUnwrap(layout.frames[sheet.root.id])
                for child in sheet.root.children {
                    let frame = try XCTUnwrap(layout.frames[child.id])
                    if skeleton == .organizationUp { XCTAssertLessThan(frame.midY, root.midY) }
                    else { XCTAssertGreaterThan(frame.midY, root.midY) }
                }
            default: break
            }
        }
    }

    func testMirroredStructuresAndMatrixTranspose() throws {
        for (right, left) in [(Skeleton.logic, Skeleton.logicLeft), (.tree, .treeLeft)] {
            for (kind, direction) in [(right, CGFloat(1)), (left, CGFloat(-1))] {
                let sheet = standardSheet(kind)
                let layout = MindLayout.compute(sheet)
                let root = try XCTUnwrap(layout.frames[sheet.root.id])
                for child in sheet.root.children {
                    let frame = try XCTUnwrap(layout.frames[child.id])
                    // Tree/outline indentation is measured at the aligned edge,
                    // not centers (a short child of a wide root may have a
                    // center on the opposite side despite correct indentation).
                    let delta: CGFloat
                    if kind == .tree { delta = frame.minX - root.minX }
                    else if kind == .treeLeft { delta = frame.maxX - root.maxX }
                    else { delta = frame.midX - root.midX }
                    XCTAssertGreaterThan(delta * direction, 0, "\(kind): incorrect horizontal orientation")
                }
            }
        }
        for kind in [Skeleton.clockwise, .counterclockwise] {
            let sheet = standardSheet(kind)
            let layout = MindLayout.compute(sheet)
            let root = try XCTUnwrap(layout.frames[sheet.root.id])
            let first = try XCTUnwrap(sheet.root.children.first.flatMap { layout.frames[$0.id] })
            if kind == .clockwise { XCTAssertGreaterThan(first.midX, root.midX) }
            else { XCTAssertLessThan(first.midX, root.midX) }
        }
        for kind in [Skeleton.matrix, .matrixColumn] {
            let sheet = standardSheet(kind)
            let layout = MindLayout.compute(sheet)
            let group = try XCTUnwrap(layout.cellGroups[sheet.root.id])
            let first = try XCTUnwrap(group[sheet.root.children[0].id])
            let second = try XCTUnwrap(group[sheet.root.children[1].id])
            if kind == .matrix {
                XCTAssertEqual(first.minY, second.minY, accuracy: 1)
                XCTAssertGreaterThan(second.minX, first.minX)
            } else {
                XCTAssertEqual(first.minX, second.minX, accuracy: 1)
                XCTAssertGreaterThan(second.minY, first.minY)
            }
        }
    }

    func testTreeTablesContainHierarchicalCellGroupsNotFlatMatrices() throws {
        for kind in [Skeleton.treeTable, .treeTableVertical] {
            let sheet = standardSheet(kind)
            let layout = MindLayout.compute(sheet)
            let scene = StructureGeometry.compute(sheet, layout: layout)
            let vertical = kind == .treeTableVertical
            for parent in sheet.allTopics where !parent.children.isEmpty {
                let group = try XCTUnwrap(layout.cellGroups[parent.id], "\(kind): missing nested cell group")
                let parentCell = try XCTUnwrap(group[parent.id], "\(kind): hierarchical parent needs its own spanning cell")
                let parentFrame = try XCTUnwrap(layout.frames[parent.id])
                XCTAssertTrue(parentCell.insetBy(dx: -1, dy: -1).contains(parentFrame))
                let childCells = try parent.children.map { try XCTUnwrap(group[$0.id]) }
                let childBand = childCells.reduce(CGRect.null) { $0.union($1) }
                if vertical {
                    XCTAssertLessThan(parentCell.midY, childBand.midY)
                    XCTAssertLessThanOrEqual(parentCell.minX, childBand.minX + 1)
                    XCTAssertGreaterThanOrEqual(parentCell.maxX, childBand.maxX - 1)
                } else {
                    XCTAssertLessThan(parentCell.midX, childBand.midX)
                    XCTAssertLessThanOrEqual(parentCell.minY, childBand.minY + 1)
                    XCTAssertGreaterThanOrEqual(parentCell.maxY, childBand.maxY - 1)
                }
            }
            let nestedOwners = Set(scene.decorations.filter { $0.rect != nil }.map(\.owner))
            XCTAssertTrue(sheet.root.children.contains { nestedOwners.contains($0.id) },
                          "\(kind): shared scene must render nested table cells, not merely a flat root matrix")
        }
    }

    func testTreeTableMembershipWithNestedMatrixAndSparseCustomLayout() {
        let table = UUID(), matrix = UUID(), inner = UUID(), leaf = UUID(), outside = UUID()
        let rect = CGRect(x: 0, y: 0, width: 20, height: 12)
        let independent = UUID()
        for skeleton in [Skeleton.treeTable, .treeTableVertical] {
            let result = LayoutResult(frames: [:], edges: [], cellGroups: [
                table: [inner: rect, leaf: rect],
                matrix: [inner: rect, outside: rect]
            ], resolvedSkeletons: [table: skeleton, matrix: .matrix, independent: skeleton])
            for id in [table, independent, inner, leaf] { XCTAssertTrue(result.isInsideTreeTable(id)) }
            for id in [matrix, outside, UUID()] { XCTAssertFalse(result.isInsideTreeTable(id)) }
        }
    }

    func testMixedStructureFoldAndFiveThousandNodes() {
        let skeletons = Skeleton.allCases
        let branches = (0..<100).map { i -> Topic in
            var branch = Topic(title: "Branch \(i)", children: (0..<49).map {
                Topic(title: "Node \(i).\($0) 数据")
            })
            branch.skeleton = skeletons[i % skeletons.count]
            return branch
        }
        var sheet = Sheet(root: Topic(title: "Mixed 5001", children: branches))
        let start = ContinuousClock.now
        let layout = MindLayout.compute(sheet)
        let afterLayout = ContinuousClock.now
        let scene = StructureGeometry.compute(sheet, layout: layout)
        let afterScene = ContinuousClock.now
        print("QA ROUND2 PERF 5001 nodes layout=\(start.duration(to: afterLayout)), geometry=\(afterLayout.duration(to: afterScene)), connections=\(scene.connections.count), decorations=\(scene.decorations.count)")
        XCTAssertEqual(layout.frames.count, 5001)
        XCTAssertEqual(layout.edges.count, 5000)
        validate(sheet, layout: layout, scene: scene)
        XCTAssertNil(firstOverlap(layout.frames), "Mixed 5001 geometry overlaps")
        sheet.root.children[0].collapsed = true
        let foldedLayout = MindLayout.compute(sheet)
        let folded = StructureGeometry.compute(sheet, layout: foldedLayout)
        validate(sheet, layout: foldedLayout, scene: folded)
        XCTAssertEqual(foldedLayout.frames.count, 4952)
        let hidden = Set(branches[0].children.map(\.id))
        XCTAssertTrue(folded.connections.allSatisfy { !hidden.contains($0.child) && !hidden.contains($0.parent) })
    }

    func testTemplateLibraryIsCompleteEditableAndFresh() throws {
        let all = TemplateLibrary.all
        XCTAssertGreaterThanOrEqual(all.count, 30)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "Stable unique template identifiers")
        XCTAssertGreaterThanOrEqual(Set(all.map(\.category)).count, 6)
        XCTAssertEqual(Set(all.map(\.skeleton)), Set(Skeleton.allCases), "Every structure has a practical template")
        var names: Set<String> = []
        var seenIDs: Set<UUID> = []
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-template-qa-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for template in all {
            XCTAssertTrue(names.insert(template.name).inserted, "Duplicate template name")
            XCTAssertFalse(template.name.isEmpty || template.category.isEmpty || template.subtitle.isEmpty)
            XCTAssertEqual(TemplateLibrary.lookup(template.id)?.id, template.id)
            let book = template.makeWorkbook()
            let fresh = template.makeWorkbook()
            XCTAssertFalse(book.sheets.isEmpty, template.id)
            XCTAssertEqual(book.sheets.first.map { $0.root.skeleton ?? $0.skeleton }, template.skeleton, template.id)
            XCTAssertGreaterThanOrEqual(book.sheets.flatMap(\.allTopics).count, 7, "\(template.id) is an empty/placeholder template")
            let ids = book.sheets.map(\.id) + book.sheets.flatMap(\.allTopics).map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count, "\(template.id): repeated node IDs")
            XCTAssertTrue(seenIDs.isDisjoint(with: ids), "\(template.id): template instances must not share IDs")
            seenIDs.formUnion(ids)
            let freshIDs = fresh.sheets.map(\.id) + fresh.sheets.flatMap(\.allTopics).map(\.id)
            XCTAssertTrue(Set(ids).isDisjoint(with: freshIDs), "\(template.id): fresh IDs required")
            XCTAssertEqual(book.sheets.map { $0.allTopics.map(\.title) }, fresh.sheets.map { $0.allTopics.map(\.title) })
            for sheet in book.sheets {
                XCTAssertFalse(sheet.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                let ids = Set(sheet.allTopics.map(\.id))
                XCTAssertTrue(sheet.allTopics.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                XCTAssertTrue(sheet.relationships.allSatisfy { ids.contains($0.source) && ids.contains($0.target) })
                XCTAssertTrue(sheet.boundaries.allSatisfy { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) })
                XCTAssertTrue(sheet.summaries.allSatisfy { !$0.topics.isEmpty && Set($0.topics).isSubset(of: ids) })
                let layout = MindLayout.compute(sheet)
                validate(sheet, layout: layout, scene: StructureGeometry.compute(sheet, layout: layout))
                // Intentionally positioned floating notes may overlap; automatic attached nodes must not.
                let attached = Set(sheet.root.flattened.map(\.id))
                XCTAssertNil(firstOverlap(layout.frames.filter { attached.contains($0.key) }), "\(template.id): attached geometry overlaps")
            }
            let target = dir.appendingPathComponent("template-\(names.count).xmind")
            try MindMapArchive.save(book, to: target)
            let restored = try MindMapArchive.load(target)
            XCTAssertEqual(restored.sheets.map { $0.allTopics.map(\.title) }, book.sheets.map { $0.allTopics.map(\.title) }, template.id)
            XCTAssertEqual(restored.sheets.map { $0.root.skeleton ?? $0.skeleton }, book.sheets.map { $0.root.skeleton ?? $0.skeleton }, template.id)
            try FileManager.default.removeItem(at: target)
        }
    }

    func testNativeExportsAreActuallyDistinctAndValid() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-structure-exports-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var vectors: Set<String> = []
        var pixels: Set<Data> = []
        for skeleton in Skeleton.allCases {
            let book = Workbook(sheets: [standardSheet(skeleton)])
            let svg = dir.appendingPathComponent("\(skeleton.rawValue).svg")
            let png = dir.appendingPathComponent("\(skeleton.rawValue).png")
            let pdf = dir.appendingPathComponent("\(skeleton.rawValue).pdf")
            try MindMapExport.write(book, format: "svg", to: svg)
            try MindMapExport.write(book, format: "png", to: png)
            try MindMapExport.write(book, format: "pdf", to: pdf)
            let xml = try String(contentsOf: svg, encoding: .utf8)
            let document = try XMLDocument(xmlString: xml, options: [])
            XCTAssertEqual(document.rootElement()?.localName, "svg")
            // Ignore textual labels and metadata; compare the actual drawn vector geometry.
            let shapes = try document.nodes(forXPath: "//*[local-name()='path' or local-name()='line' or local-name()='polyline' or local-name()='rect']").map(\.xmlString)
            XCTAssertFalse(shapes.isEmpty)
            XCTAssertTrue(vectors.insert(shapes.joined(separator: "\n")).inserted, "\(skeleton): identical SVG geometry")
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(png as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertGreaterThan(image.width, 0)
            XCTAssertGreaterThan(image.height, 0)
            // Normalize to a decoded 128x128 raster to avoid differences due to PNG metadata.
            let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                                                 bytesPerRow: 128 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
            let bytes = Data(bytes: try XCTUnwrap(context.data), count: 128 * 128 * 4)
            XCTAssertTrue(pixels.insert(bytes).inserted, "\(skeleton): same decoded native PNG raster")
            let pdfDoc = try XCTUnwrap(CGPDFDocument(pdf as CFURL))
            XCTAssertEqual(pdfDoc.numberOfPages, 1)
            let media = try XCTUnwrap(pdfDoc.page(at: 1)).getBoxRect(.mediaBox)
            XCTAssertGreaterThan(media.width, 0)
            XCTAssertGreaterThan(media.height, 0)
        }
        XCTAssertEqual(vectors.count, Skeleton.allCases.count)
        XCTAssertEqual(pixels.count, Skeleton.allCases.count)
    }
}
