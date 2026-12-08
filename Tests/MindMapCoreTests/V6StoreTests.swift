import XCTest
import Foundation
import CoreGraphics
@testable import MindMapCore

final class V6StoreTests: XCTestCase {
    @MainActor
    func testLoadHonorsVendorAndNativeActiveSheetWithoutAnEdit() {
        let first = Sheet(title: "First")
        var second = Sheet(title: "Second")
        second.foreignID = "vendor-sheet-two"
        for identifier in [second.id.uuidString.lowercased(), "vendor-sheet-two"] {
            var book = Workbook(sheets: [first, second])
            book.metadata["activeSheetId"] = .string(identifier)
            let store = MindStore(workbook: book)
            XCTAssertEqual(store.sheetIndex, 1)
            XCTAssertEqual(store.selection, Set([second.root.id]))
            XCTAssertEqual(store.workbook, book)
            XCTAssertFalse(store.isDirty)
            XCTAssertFalse(store.canUndo)

            store.load(Workbook())
            store.load(book)
            XCTAssertEqual(store.sheet.id, second.id)
            XCTAssertEqual(store.selection, Set([second.root.id]))
            XCTAssertFalse(store.isDirty)
            XCTAssertFalse(store.canUndo)
        }
        var stale = Workbook(sheets: [first, second])
        stale.metadata["activeSheetId"] = .string("removed-sheet")
        XCTAssertEqual(MindStore(workbook: stale).sheet.id, first.id)
    }

    @MainActor
    func testSaveSnapshotPersistsNavigationWithoutChangingHistoryOrDirtyState() {
        let first = Sheet(title: "First")
        var second = Sheet(title: "Imported")
        second.foreignID = "imported-sheet"
        let original = Workbook(sheets: [first, second])
        let store = MindStore(workbook: original)
        store.switchSheet(1)
        let snapshot = store.workbookForSaving
        XCTAssertEqual(snapshot.metadata["activeSheetId"], .string("imported-sheet"))
        XCTAssertEqual(MindStore(workbook: snapshot).sheet.id, second.id)
        XCTAssertEqual(store.workbook, original)
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canUndo)
        XCTAssertFalse(store.canRedo)

        store.rename(second.root.id, "Saved content")
        store.markSaved()
        store.switchSheet(0)
        XCTAssertFalse(store.isDirty, "Sheet navigation must not create an unsaved-content warning")
        XCTAssertEqual(store.workbookForSaving.metadata["activeSheetId"], .string(first.id.uuidString))
        store.undo()
        XCTAssertEqual(store.sheet.id, second.id)
        XCTAssertEqual(store.sheet.root.title, second.root.title)
        XCTAssertTrue(store.isDirty)
        store.redo()
        XCTAssertEqual(store.sheet.root.title, first.root.title)
        XCTAssertFalse(store.isDirty)
    }

    @MainActor
    func testReusingMultiSheetTemplateClonesTheWholeGraphAndUndoesAtomically() throws {
        let firstChild = Topic(title: "Reference")
        let secondChild = Topic(title: "Return target")
        var first = Sheet(title: "Plan", root: Topic(title: "Plan root", children: [firstChild, secondChild]))
        var second = Sheet(title: "Details", root: Topic(title: "Detail root"))
        second.foreignID = "detail-sheet"
        second.root.foreignID = "vendor target"
        first.root.children[0].link = "  XmInD:#vendor%20target\n"
        second.root.link = "xmind:#" + secondChild.id.uuidString
        first.relationships = [Relationship(source: firstChild.id, target: secondChild.id, title: "Order")]
        var boundary = Boundary(topics: [firstChild.id, secondChild.id], title: "Group")
        boundary.lineStyle = "dotted"
        first.boundaries = [boundary]
        first.summaries = [Summary(topics: [firstChild.id], title: "Outcome")]
        var source = Workbook(sheets: [first, second])
        source.metadata["activeSheetId"] = .string("detail-sheet")
        source.resources["resources/note.bin"] = Data([1, 2, 3])
        let store = MindStore(workbook: source)

        store.appendTemplate(source)
        XCTAssertEqual(store.workbook.sheets.map(\.title), ["Plan", "Details", "Plan", "Details"])
        XCTAssertEqual(store.sheetIndex, 2)
        let copiedFirst = store.workbook.sheets[2]
        let copiedSecond = store.workbook.sheets[3]
        XCTAssertEqual(copiedFirst.root.children[0].link, "xmind:#" + copiedSecond.root.id.uuidString)
        XCTAssertEqual(copiedSecond.root.link, "xmind:#" + copiedFirst.root.children[1].id.uuidString)
        XCTAssertEqual(copiedFirst.relationships.first?.source, copiedFirst.root.children[0].id)
        XCTAssertEqual(copiedFirst.relationships.first?.target, copiedFirst.root.children[1].id)
        XCTAssertEqual(copiedFirst.boundaries.first?.topics, copiedFirst.root.children.map(\.id))
        XCTAssertEqual(copiedFirst.boundaries.first?.lineStyle, "dotted")
        XCTAssertEqual(copiedFirst.summaries.first?.topics, [copiedFirst.root.children[0].id])
        XCTAssertNil(copiedFirst.foreignID)
        XCTAssertNil(copiedSecond.foreignID)
        XCTAssertEqual(store.workbook.resources, source.resources)
        let once = store.workbook

        store.appendTemplate(source)
        let twice = store.workbook
        let sheetIDs = twice.sheets.map(\.id)
        let topicIDs = twice.sheets.flatMap { $0.allTopics.map(\.id) }
        XCTAssertEqual(Set(sheetIDs).count, sheetIDs.count)
        XCTAssertEqual(Set(topicIDs).count, topicIDs.count)
        XCTAssertEqual(store.sheetIndex, 4)
        store.undo()
        XCTAssertEqual(store.workbook, once)
        XCTAssertEqual(store.sheetIndex, 2)
        XCTAssertEqual(store.selection, Set([copiedFirst.root.id]))
        store.redo()
        XCTAssertEqual(store.workbook, twice)
        XCTAssertEqual(store.sheetIndex, 4)
        store.undo()
        store.undo()
        XCTAssertEqual(store.workbook, source)
        XCTAssertEqual(store.sheet.id, second.id)
        XCTAssertFalse(store.isDirty)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor
    func testCorePasteClearsWorldPositionsAndPreservesContentAndLinks() throws {
        var leaf = Topic(title: "Leaf")
        leaf.foreignID = "linked leaf"
        leaf.position = CGPoint(x: 520, y: -80)
        leaf.notes = "**Keep this note**"
        leaf.labels = ["design", "review"]
        leaf.markers = ["priority-2"]
        leaf.image = Data([0, 1, 2])
        leaf.equation = "x^{2}"
        var branch = Topic(title: "Branch", children: [leaf])
        branch.position = CGPoint(x: 300, y: 200)
        branch.link = "\tXMIND:#linked%20leaf\n"
        let original = Workbook(sheets: [Sheet(root: Topic(title: "Root", children: [branch]))])
        let store = MindStore(workbook: original)
        store.paste([branch, leaf])
        XCTAssertEqual(store.sheet.root.children.count, 2, "A selected descendant belongs to its copied ancestor")
        let copied = try XCTUnwrap(store.sheet.root.children.last)
        let copiedLeaf = try XCTUnwrap(copied.children.first)
        XCTAssertNil(copied.position)
        XCTAssertNil(copiedLeaf.position)
        XCTAssertEqual(store.sheet.root.children.first, branch)
        XCTAssertNotEqual(copied.id, branch.id)
        XCTAssertNotEqual(copiedLeaf.id, leaf.id)
        XCTAssertNil(copiedLeaf.foreignID)
        XCTAssertEqual(copied.link, "xmind:#" + copiedLeaf.id.uuidString)
        XCTAssertEqual(copiedLeaf.notes, leaf.notes)
        XCTAssertEqual(copiedLeaf.labels, leaf.labels)
        XCTAssertEqual(copiedLeaf.markers, leaf.markers)
        XCTAssertEqual(copiedLeaf.image, leaf.image)
        XCTAssertEqual(copiedLeaf.equation, leaf.equation)
        XCTAssertEqual(store.selection, Set([copied.id]))
        let pasted = store.workbook
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertFalse(store.isDirty)
        store.redo()
        XCTAssertEqual(store.workbook, pasted)
        XCTAssertEqual(store.selection, Set([copied.id]))
    }

    func testSheetCopyNormalizesLocalLinkSyntaxButRetainsExternalLinksAndPositions() throws {
        var target = Topic(title: "Target")
        target.foreignID = "foreign target"
        target.position = CGPoint(x: 100, y: 200)
        var local = Topic(title: "Local")
        local.link = " \nXmInD:#foreign%20target\t"
        var external = Topic(title: "Web")
        external.link = " https://example.com/reference#topic \n"
        var outside = Topic(title: "Other document")
        outside.link = " XMIND:#" + UUID().uuidString + " "
        var sheet = Sheet(title: "Source", root: Topic(title: "Root", children: [local, external, outside]))
        sheet.floating = [target]
        let copied = sheet.duplicated()
        let copiedTarget = try XCTUnwrap(copied.floating.first)
        XCTAssertEqual(copied.root.children[0].link, "xmind:#" + copiedTarget.id.uuidString)
        XCTAssertEqual(copied.root.children[1].link, external.link)
        XCTAssertEqual(copied.root.children[2].link, outside.link)
        XCTAssertEqual(copiedTarget.position, target.position, "Whole-sheet copies retain their canvas layout")
        XCTAssertEqual(copied.title, "Source Copy")
    }

    @MainActor
    func testPasteRevealsCollapsedAncestryInOneUndoStep() throws {
        for floating in [false, true] {
            var target = Topic(title: "Search result", children: [Topic(title: "Existing child")])
            target.collapsed = true
            var ancestor = Topic(title: "Folded ancestor", children: [target])
            ancestor.collapsed = true
            var untouched = Topic(title: "Unrelated branch", children: [Topic(title: "Hidden child")])
            untouched.collapsed = true
            var sheet = Sheet(root: Topic(title: "Root", children: floating ? [untouched] : [ancestor, untouched]))
            sheet.root.collapsed = true
            if floating { sheet.floating = [ancestor] }
            let original = Workbook(sheets: [sheet])
            let store = MindStore(workbook: original)
            store.select(target.id)
            store.query = "Search result"
            var payload = Topic(title: "Pasted branch", children: [Topic(title: "Pasted child")])
            payload.collapsed = true

            store.paste(payload)
            let insertedID = try XCTUnwrap(store.selectedID)
            XCTAssertNotEqual(insertedID, payload.id)
            XCTAssertEqual(store.sheet.allTopics.count, sheet.allTopics.count + 2)
            XCTAssertEqual(store.sheet.root.collapsed, floating)
            XCTAssertEqual(store.sheet.find(ancestor.id)?.collapsed, false)
            XCTAssertEqual(store.sheet.find(target.id)?.collapsed, false)
            XCTAssertEqual(store.sheet.find(insertedID)?.collapsed, true,
                           "Revealing a pasted root must preserve its own collapsed subtree")
            XCTAssertEqual(store.sheet.find(untouched.id), untouched)
            XCTAssertEqual(store.query, "Search result")
            XCTAssertEqual(store.revision, 1, "Insertion and ancestry expansion form one transaction")
            let pasted = store.workbook

            store.undo()
            XCTAssertEqual(store.workbook, original)
            XCTAssertEqual(store.selection, Set([target.id]))
            XCTAssertFalse(store.canUndo, "A single Undo must restore both content and prior folds")
            XCTAssertFalse(store.isDirty)
            store.redo()
            XCTAssertEqual(store.workbook, pasted)
            XCTAssertEqual(store.selection, Set([insertedID]))
            XCTAssertTrue(store.isDirty)
        }
    }

    func testRevealAncestorsPreservesTargetFoldAndUnknownTargetsAreNoOps() {
        var target = Topic(title: "Target", children: [Topic(title: "Child")])
        target.collapsed = true
        var ancestor = Topic(title: "Ancestor", children: [target])
        ancestor.collapsed = true
        var sheet = Sheet(root: Topic(title: "Root", children: [ancestor]))
        sheet.root.collapsed = true
        let original = sheet
        XCTAssertFalse(sheet.revealAncestors(of: UUID()))
        XCTAssertEqual(sheet, original)
        XCTAssertFalse(sheet.revealAncestors(of: sheet.root.id))
        XCTAssertEqual(sheet, original, "A root has no ancestors to expand")
        XCTAssertTrue(sheet.revealAncestors(of: target.id))
        XCTAssertFalse(sheet.root.collapsed)
        XCTAssertEqual(sheet.find(ancestor.id)?.collapsed, false)
        XCTAssertEqual(sheet.find(target.id)?.collapsed, true)
        let revealed = sheet
        XCTAssertFalse(sheet.revealAncestors(of: target.id))
        XCTAssertEqual(sheet, revealed)
    }

    func testBoundaryLineStyleRemainsBackwardCompatible() throws {
        let original = Boundary(topics: [UUID()], title: "Legacy boundary")
        let legacyData = try JSONEncoder().encode(original)
        XCTAssertNil(try JSONDecoder().decode(Boundary.self, from: legacyData).lineStyle)
        var styled = original
        styled.lineStyle = "solid"
        XCTAssertEqual(
            try JSONDecoder().decode(Boundary.self, from: JSONEncoder().encode(styled)),
            styled
        )
    }
}
