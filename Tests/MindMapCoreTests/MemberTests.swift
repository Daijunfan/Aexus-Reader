import XCTest
import Foundation
import CoreGraphics
import MindMapCore
import MindMapCodec

/// Exercises the shipping implementations and real on-disk ZIP files, not mocks.
/// scripts/qa-member.sh supplies independently generated modern and legacy fixtures.
final class MemberTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-member-qa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func externalFixture(_ name: String) throws -> URL {
        guard let base = ProcessInfo.processInfo.environment["AEXUS_QA_FIXTURES"] else {
            throw XCTSkip("Run scripts/qa-member.sh to generate independent Xmind ZIP fixtures")
        }
        let file = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), name)
        return file
    }

    private func sampleBranch(_ index: Int, children: Int = 5) -> Topic {
        Topic(title: "Branch \(index)", children: (0..<children).map {
            Topic(title: "Topic \(index).\($0) — 多语言 / 日本語")
        })
    }

    /// Compare every visible node against the actual tree and check finite geometry.
    private func validateLayout(_ result: LayoutResult, sheet: Sheet,
                                file: StaticString = #filePath, line: UInt = #line) {
        let expected = Set(sheet.allTopics.map(\.id))
        XCTAssertEqual(Set(result.frames.keys), expected, "Missing/foreign node frames", file: file, line: line)
        for (id, rect) in result.frames {
            XCTAssertTrue(rect.minX.isFinite && rect.minY.isFinite &&
                          rect.width.isFinite && rect.height.isFinite &&
                          rect.width > 0 && rect.height > 0,
                          "Invalid frame for \(id): \(rect)", file: file, line: line)
        }
        var parentByChild: [UUID: UUID] = [:]
        for topic in sheet.allTopics {
            for child in topic.children { parentByChild[child.id] = topic.id }
        }
        for edge in result.edges {
            XCTAssertNotNil(result.frames[edge.parent], "Missing edge parent", file: file, line: line)
            XCTAssertNotNil(result.frames[edge.child], "Missing edge child", file: file, line: line)
            XCTAssertEqual(parentByChild[edge.child], edge.parent, "Wrong edge endpoint", file: file, line: line)
        }
    }

    /// A sweep over x intervals avoids quadratic work for sparse layouts.
    private func firstOverlap(_ frames: [UUID: CGRect]) -> (UUID, UUID)? {
        let ordered = frames.sorted { $0.value.minX < $1.value.minX }
        var active: [(id: UUID, rect: CGRect)] = []
        for (id, rect) in ordered {
            active.removeAll { $0.rect.maxX <= rect.minX + 0.5 }
            for other in active {
                let intersection = rect.intersection(other.rect)
                if !intersection.isNull && intersection.width > 0.5 && intersection.height > 0.5 {
                    return (other.id, id)
                }
            }
            active.append((id, rect))
        }
        return nil
    }

    func testAllSkeletonsAndMixedGeometry() {
        let root = Topic(title: "Center", children: (0..<8).map { sampleBranch($0) })
        for skeleton in Skeleton.allCases {
            var sheet = Sheet(title: skeleton.title, root: root)
            sheet.skeleton = skeleton
            let layout = MindLayout.compute(sheet)
            validateLayout(layout, sheet: sheet)
            XCTAssertEqual(layout.edges.count, root.count - 1, "\(skeleton)")
            XCTAssertNil(firstOverlap(layout.frames), "\(skeleton): overlapping nodes")
            XCTAssertEqual(layout.frames, MindLayout.compute(sheet).frames,
                           "\(skeleton): unstable layout for unchanged data")
        }
        var mixed = root
        let skeletons = Skeleton.allCases
        for index in mixed.children.indices {
            mixed.children[index].skeleton = skeletons[index % skeletons.count]
        }
        let sheet = Sheet(title: "Mixed", root: mixed)
        let layout = MindLayout.compute(sheet)
        validateLayout(layout, sheet: sheet)
        XCTAssertNil(firstOverlap(layout.frames), "Mixed skeleton nodes overlap")
    }

    func testFiveThousandNodeRealLayout() {
        let branches = (0..<100).map { index in
            var branch = sampleBranch(index, children: index == 99 ? 48 : 49)
            branch.skeleton = [.right, .left, .organization, .mindmap][index % 4]
            return branch
        }
        let root = Topic(title: "5000-node mixed mind map", children: branches)
        let sheet = Sheet(root: root)
        XCTAssertEqual(root.count, 5_000)
        let start = ContinuousClock.now
        let layout = MindLayout.compute(sheet)
        let elapsed = start.duration(to: .now)
        print("QA PERF 5000-node mixed layout: \(elapsed), frames=\(layout.frames.count), edges=\(layout.edges.count)")
        validateLayout(layout, sheet: sheet)
        XCTAssertEqual(layout.edges.count, 4_999)
        XCTAssertNil(firstOverlap(layout.frames), "5000-node map contains overlapping nodes")
    }

    func testRealModelMoveAndCycleRejection() throws {
        let child = Topic(title: "Child")
        let left = Topic(title: "Left", children: [child])
        let right = Topic(title: "Right")
        let root = Topic(title: "Root", children: [left, right])
        var sheet = Sheet(root: root)
        XCTAssertFalse(sheet.move(left.id, to: child.id))
        XCTAssertFalse(sheet.move(root.id, to: right.id))
        XCTAssertFalse(sheet.move(child.id, to: UUID()))
        XCTAssertEqual(sheet.root, root, "Rejected moves must leave the tree untouched")
        XCTAssertTrue(sheet.move(child.id, to: right.id, index: 0))
        XCTAssertEqual(sheet.parent(of: child.id), right.id)
        XCTAssertEqual(sheet.root.count, 4)
        XCTAssertTrue(sheet.move(child.id, to: nil, position: CGPoint(x: 700, y: 300)))
        XCTAssertEqual(sheet.floating.first?.id, child.id)
        XCTAssertEqual(sheet.floating.first?.position, CGPoint(x: 700, y: 300))
        XCTAssertEqual(sheet.allTopics.count, 4)
        XCTAssertTrue(sheet.move(child.id, to: left.id))
        XCTAssertTrue(sheet.floating.isEmpty)
        XCTAssertEqual(sheet.parent(of: child.id), left.id)
    }

    func testArchiveOnDiskRoundTrip() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("round trip 日本語.xmind")
        var topic = Topic(title: "多语言 & <XML> 🚀")
        topic.notes = "Notes\nSecond line"
        topic.labels = ["design", "priority"]
        topic.markers = ["priority-1"]
        topic.link = "https://example.com"
        topic.extras["qa-unknown"] = .object(["retain": .bool(true)])
        let root = Topic(title: "Root", children: [topic])
        var sheet = Sheet(title: "One", root: root)
        sheet.skeleton = .organization
        var workbook = Workbook(sheets: [sheet, Sheet(title: "Two")])
        let opaque = Data([0, 1, 2, 254, 255])
        workbook.resources["resources/qa.bin"] = opaque
        try MindMapArchive.save(workbook, to: file)
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(Array(bytes.prefix(2)), [0x50, 0x4B], "Expected an actual ZIP archive")
        let decoded = try MindMapArchive.load(file)
        XCTAssertEqual(decoded.sheets.map(\.title), ["One", "Two"])
        let actual = try XCTUnwrap(decoded.sheets.first?.root.children.first)
        XCTAssertEqual(actual.title, topic.title)
        XCTAssertEqual(actual.notes, topic.notes)
        XCTAssertEqual(actual.labels, topic.labels)
        XCTAssertEqual(actual.markers, topic.markers)
        XCTAssertEqual(actual.link, topic.link)
        XCTAssertEqual(actual.extras["qa-unknown"], topic.extras["qa-unknown"])
        XCTAssertEqual(decoded.resources["resources/qa.bin"], opaque)
        XCTAssertEqual(decoded.sheets.first?.skeleton, .organization)
    }

    func testIndependentModernFixtureRoundTrip() throws {
        let source = try externalFixture("mixed.xmind")
        let book = try MindMapArchive.load(source)
        XCTAssertEqual(book.sheets.count, 2)
        let sheet = try XCTUnwrap(book.sheets.first)
        XCTAssertEqual(sheet.root.title, "产品路线图 🚀")
        XCTAssertEqual(sheet.root.children.count, 3)
        XCTAssertEqual(sheet.floating.first?.title, "Floating note")
        XCTAssertEqual(sheet.relationships.map(\.title), ["depends on"])
        XCTAssertEqual(sheet.relationships.first?.source, sheet.root.children.first?.id)
        XCTAssertEqual(sheet.relationships.first?.target, sheet.root.children.dropFirst().first?.id)
        XCTAssertEqual(sheet.boundaries.first?.topics, Array(sheet.root.children.prefix(2)).map(\.id))
        XCTAssertEqual(sheet.boundaries.first?.title, "Build phase")
        XCTAssertEqual(sheet.summaries.first?.topics, Array(sheet.root.children.prefix(2)).map(\.id))
        XCTAssertEqual(sheet.summaries.first?.title, "Project plan")
        XCTAssertEqual(sheet.root.extras["qa-unknown-root"], .object(["retain": .bool(true)]))
        XCTAssertEqual(sheet.extras["qa-unknown-sheet"], .array([.string("preserve"), .number(42)]))
        XCTAssertNotNil(book.resources["resources/qa.txt"])
        let design = try XCTUnwrap(sheet.root.children.first)
        XCTAssertEqual(design.notes, "Multiline notes\nSecond line")
        XCTAssertEqual(design.labels, ["design", "priority"])
        XCTAssertEqual(design.markers, ["priority-1"])
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = directory.appendingPathComponent("saved.xmind")
        try MindMapArchive.save(book, to: result)
        let reloaded = try MindMapArchive.load(result)
        XCTAssertEqual(reloaded.sheets.map { $0.allTopics.map(\.title) },
                       book.sheets.map { $0.allTopics.map(\.title) })
        XCTAssertEqual(reloaded.sheets.first?.root.extras["qa-unknown-root"], sheet.root.extras["qa-unknown-root"])
        XCTAssertEqual(reloaded.resources["resources/qa.txt"], book.resources["resources/qa.txt"])
    }

    func testIndependentLargeAndDeepArchives() throws {
        let big = try MindMapArchive.load(externalFixture("large-5000.xmind"))
        let sheet = try XCTUnwrap(big.sheets.first)
        XCTAssertEqual(sheet.root.count, 5_000)
        let start = ContinuousClock.now
        let layout = MindLayout.compute(sheet)
        print("QA PERF imported 5000-node layout: \(start.duration(to: .now))")
        validateLayout(layout, sheet: sheet)
        XCTAssertNil(firstOverlap(layout.frames))
        let deep = try MindMapArchive.load(externalFixture("deep-200.xmind"))
        let deepSheet = try XCTUnwrap(deep.sheets.first)
        XCTAssertEqual(deepSheet.root.count, 200)
        validateLayout(MindLayout.compute(deepSheet), sheet: deepSheet)
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("deep-roundtrip.xmind")
        try MindMapArchive.save(deep, to: target)
        let reloaded = try MindMapArchive.load(target)
        XCTAssertEqual(reloaded.sheets.first?.root.flattened.map(\.title), deepSheet.root.flattened.map(\.title))
    }

    func testIndependentLegacyArchive() throws {
        let legacy = try MindMapArchive.load(externalFixture("legacy-8.xmind"))
        XCTAssertEqual(legacy.sheets.first?.root.title, "旧格式 & XML")
        XCTAssertEqual(legacy.sheets.first?.root.children.first?.title, "Child")
    }
}
