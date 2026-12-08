import XCTest
import Foundation
import CoreGraphics
import MindMapCore
import MindMapCodec

/// New-map contracts are separate from generic model and import defaults.
/// Manager runs these tests centrally; Members author and inspect source only.
final class V9DefaultMapTests: XCTestCase {
    private func assertStarter(
        _ sheet: Sheet,
        centralTitle: String = "Central Topic",
        skeleton: Skeleton = .mindmap,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(sheet.root.title, centralTitle, file: file, line: line)
        XCTAssertEqual(sheet.root.children.map(\.title),
                       ["Main Topic 1", "Main Topic 2", "Main Topic 3", "Main Topic 4"],
                       file: file, line: line)
        XCTAssertEqual(sheet.allTopics.count, 5, file: file, line: line)
        XCTAssertTrue(sheet.root.children.allSatisfy { $0.children.isEmpty }, file: file, line: line)
        XCTAssertTrue(sheet.allTopics.allSatisfy { !$0.collapsed }, file: file, line: line)
        XCTAssertTrue(sheet.allTopics.allSatisfy { $0.position == nil }, file: file, line: line)
        XCTAssertTrue(sheet.allTopics.allSatisfy { $0.skeleton == nil }, file: file, line: line)
        XCTAssertTrue(sheet.allTopics.allSatisfy { $0.style.fill == nil }, file: file, line: line)
        XCTAssertTrue(sheet.allTopics.allSatisfy { $0.style.lineStyle == "curve" }, file: file, line: line)
        XCTAssertEqual(sheet.root.style.fontSize, 28.0, file: file, line: line)
        XCTAssertTrue(sheet.root.children.allSatisfy { $0.style.fontSize == 18.0 }, file: file, line: line)
        XCTAssertEqual(sheet.skeleton, skeleton, file: file, line: line)
        XCTAssertEqual(sheet.theme, "classic", file: file, line: line)
        XCTAssertTrue(sheet.options.rainbow, file: file, line: line)
        XCTAssertTrue(sheet.options.autoBalance, file: file, line: line)
        XCTAssertTrue(sheet.floating.isEmpty, file: file, line: line)
        XCTAssertTrue(sheet.relationships.isEmpty, file: file, line: line)
        XCTAssertTrue(sheet.boundaries.isEmpty, file: file, line: line)
        XCTAssertTrue(sheet.summaries.isEmpty, file: file, line: line)
    }

    private func assertBalancedLayout(
        _ sheet: Sheet,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let layout = MindLayout.compute(sheet)
        let root = try XCTUnwrap(layout.frames[sheet.root.id],
                                 "The central topic must be visible", file: file, line: line)
        let branches = try sheet.root.children.map {
            try XCTUnwrap(layout.frames[$0.id], "Every main topic must be visible", file: file, line: line)
        }
        XCTAssertEqual(Set(layout.frames.keys), Set(sheet.allTopics.map(\.id)), file: file, line: line)
        XCTAssertEqual(branches.filter { $0.maxX < root.minX }.count, 2, file: file, line: line)
        XCTAssertEqual(branches.filter { $0.minX > root.maxX }.count, 2, file: file, line: line)
        XCTAssertEqual(Set(layout.edges),
                       Set(sheet.root.children.map { LayoutEdge(parent: sheet.root.id, child: $0.id) }),
                       file: file, line: line)
        XCTAssertEqual(layout.edges.count, 4, file: file, line: line)

        let frames = [root] + branches
        for (index, frame) in frames.enumerated() {
            XCTAssertTrue(frame.minX.isFinite && frame.minY.isFinite &&
                          frame.width.isFinite && frame.height.isFinite &&
                          frame.width > 0 && frame.height > 0,
                          "Every starter topic needs a finite, readable frame", file: file, line: line)
            for other in frames.dropFirst(index + 1) {
                XCTAssertFalse(frame.intersects(other), "Starter topics must not overlap", file: file, line: line)
            }
        }
    }

    func testBlankFactoryCreatesFourExpandedBranchesWithFreshIdentities() throws {
        let first = Workbook.blankMindMap()
        let second = Workbook.blankMindMap()
        XCTAssertEqual(first.sheets.count, 1)
        XCTAssertEqual(second.sheets.count, 1)
        let firstSheet = try XCTUnwrap(first.sheets.first)
        let secondSheet = try XCTUnwrap(second.sheets.first)
        assertStarter(firstSheet)
        assertStarter(secondSheet)
        XCTAssertEqual(firstSheet.title, "Sheet 1")
        XCTAssertTrue(first.resources.isEmpty)

        let firstIDs = Set(firstSheet.allTopics.map(\.id) + [firstSheet.id])
        let secondIDs = Set(secondSheet.allTopics.map(\.id) + [secondSheet.id])
        XCTAssertEqual(firstIDs.count, 6)
        XCTAssertEqual(secondIDs.count, 6)
        XCTAssertTrue(firstIDs.isDisjoint(with: secondIDs),
                      "Separate new maps must never share sheet or topic identities")
    }

    func testBlankFactoryPreservesRequestedNamesAndStructure() throws {
        let book = Workbook.blankMindMap(title: "Release Plan")
        let sheet = try XCTUnwrap(book.sheets.first)
        assertStarter(sheet, centralTitle: "Release Plan")
        XCTAssertEqual(sheet.title, "Sheet 1")

        let structured = Sheet.blankMindMap(title: "Milestones", centralTitle: "Delivery", skeleton: .logic)
        assertStarter(structured, centralTitle: "Delivery", skeleton: .logic)
        XCTAssertEqual(structured.title, "Milestones")
    }

    func testBlankMindMapRendersTwoReadableBranchesOnEachSide() throws {
        let sheet = try XCTUnwrap(Workbook.blankMindMap().sheets.first)
        try assertBalancedLayout(sheet)
    }

    @MainActor
    func testGenericInitializersRemainRootOnlyForImportsAndProgrammaticWorkbooks() throws {
        XCTAssertTrue(Sheet().root.children.isEmpty)
        let generic = Workbook()
        XCTAssertEqual(generic.sheets.count, 1)
        XCTAssertTrue(try XCTUnwrap(generic.sheets.first).root.children.isEmpty)

        let store = MindStore()
        XCTAssertTrue(store.sheet.root.children.isEmpty)
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor
    func testBlankStoreStartsCleanAndFirstEditUndoesToFourBranchBaseline() throws {
        let book = Workbook.blankMindMap()
        let store = MindStore(workbook: book)
        let firstBranch = try XCTUnwrap(store.sheet.root.children.first)
        XCTAssertEqual(store.workbook, book)
        XCTAssertEqual(store.selection, Set([store.sheet.root.id]))
        XCTAssertNil(store.editingID)
        XCTAssertNil(store.fileURL)
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canUndo)
        XCTAssertFalse(store.canRedo)

        store.rename(firstBranch.id, "First idea")
        XCTAssertEqual(store.sheet.find(firstBranch.id)?.title, "First idea")
        XCTAssertTrue(store.isDirty)
        XCTAssertTrue(store.canUndo)

        store.undo()
        XCTAssertEqual(store.workbook, book)
        XCTAssertEqual(store.sheet.root.children.count, 4)
        XCTAssertEqual(store.selection, Set([store.sheet.root.id]))
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(store.canRedo)

        store.redo()
        XCTAssertEqual(store.sheet.find(firstBranch.id)?.title, "First idea")
        XCTAssertEqual(store.sheet.root.children.count, 4)
        XCTAssertTrue(store.isDirty)
    }

    @MainActor
    func testAddingBlankSheetIsOneUndoableChangeAndKeepsRequestedStructure() {
        for skeleton in [Skeleton.mindmap, .logic] {
            let original = Workbook(sheets: [Sheet(title: "Existing", root: Topic(title: "Existing root"))])
            let store = MindStore(workbook: original)
            let originalSelection = store.selection

            store.addSheet(skeleton: skeleton, title: "Planning")
            let added = store.sheet
            let withAddedSheet = store.workbook
            XCTAssertEqual(store.workbook.sheets.count, 2)
            XCTAssertEqual(store.sheetIndex, 1)
            XCTAssertEqual(added.title, "Planning")
            assertStarter(added, skeleton: skeleton)
            XCTAssertEqual(store.selection, Set([added.root.id]))
            XCTAssertTrue(store.isDirty)
            XCTAssertTrue(store.canUndo)

            store.undo()
            XCTAssertEqual(store.workbook, original)
            XCTAssertEqual(store.sheetIndex, 0)
            XCTAssertEqual(store.selection, originalSelection)
            XCTAssertFalse(store.isDirty)
            XCTAssertFalse(store.canUndo)
            XCTAssertTrue(store.canRedo)

            store.redo()
            XCTAssertEqual(store.workbook, withAddedSheet)
            XCTAssertEqual(store.sheet.id, added.id)
            XCTAssertEqual(store.selection, Set([added.root.id]))
            XCTAssertTrue(store.isDirty)
        }
    }

    func testBlankMindMapXmindRoundTripPreservesEditableBlueprint() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v9-default-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("blank.xmind")
        let original = Workbook.blankMindMap(title: "Roadmap · 下一步")
        let source = try XCTUnwrap(original.sheets.first)

        try MindMapArchive.save(original, to: url)
        let decoded = try MindMapArchive.load(url)
        XCTAssertEqual(decoded.sheets.count, 1)
        let restored = try XCTUnwrap(decoded.sheets.first)
        // The archive adds native metadata and retained JSON. Check the model
        // contract instead of requiring byte-for-byte equality of those extras.
        XCTAssertEqual(restored.id, source.id)
        XCTAssertEqual(restored.title, source.title)
        XCTAssertEqual(restored.root.id, source.root.id)
        XCTAssertEqual(restored.root.title, source.root.title)
        XCTAssertEqual(restored.root.children.map(\.id), source.root.children.map(\.id))
        XCTAssertEqual(restored.root.children.map(\.title), source.root.children.map(\.title))
        XCTAssertEqual(restored.allTopics.count, 5)
        XCTAssertEqual(restored.allTopics.map(\.collapsed), source.allTopics.map(\.collapsed))
        XCTAssertEqual(restored.allTopics.map { $0.style.fontSize }, source.allTopics.map { $0.style.fontSize })
        XCTAssertEqual(restored.allTopics.map { $0.style.lineStyle }, source.allTopics.map { $0.style.lineStyle })
        XCTAssertEqual(restored.skeleton, source.skeleton)
        XCTAssertEqual(restored.theme, source.theme)
        XCTAssertEqual(restored.options.rainbow, source.options.rainbow)
        XCTAssertEqual(restored.options.autoBalance, source.options.autoBalance)
        XCTAssertTrue(restored.floating.isEmpty)
        try assertBalancedLayout(restored)
    }
}
