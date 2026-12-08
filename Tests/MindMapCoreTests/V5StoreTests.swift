import XCTest
import Foundation
import CoreGraphics
@testable import MindMapCore

final class V5StoreTests: XCTestCase {
    @MainActor
    func testPrecedingSiblingPreservesSubtreeAndUndoSelection() {
        let first = Topic(title: "First")
        let selected = Topic(title: "Selected", children: [Topic(title: "Child")])
        let last = Topic(title: "Last")
        let original = Workbook(sheets: [Sheet(root: Topic(title: "Root", children: [first, selected, last]))])
        let store = MindStore(workbook: original)
        store.select(selected.id)
        let inserted = store.addSibling(title: "Before", edit: false, before: true)
        XCTAssertEqual(store.sheet.root.children.map(\.id), [first.id, inserted, selected.id, last.id])
        XCTAssertEqual(store.sheet.find(selected.id), selected)
        XCTAssertEqual(store.selection, [inserted])
        XCTAssertNil(store.editingID)
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertEqual(store.selection, [selected.id])
        store.redo()
        XCTAssertEqual(store.sheet.root.children.map(\.id), [first.id, inserted, selected.id, last.id])
        XCTAssertEqual(store.selection, [inserted])
    }

    @MainActor
    func testPrecedingFloatingSiblingHasIndependentPositionAndIdentity() {
        var floating = Topic(title: "Floating", children: [Topic(title: "Child")])
        floating.position = CGPoint(x: 220, y: -90)
        var sheet = Sheet()
        sheet.floating = [floating]
        let store = MindStore(workbook: Workbook(sheets: [sheet]))
        store.select(floating.id)
        let inserted = store.addSibling(title: "Before floating", edit: false, before: true)
        XCTAssertEqual(store.sheet.floating.map(\.id), [inserted, floating.id])
        XCTAssertNil(store.sheet.floating.first?.position)
        XCTAssertEqual(store.sheet.floating.last, floating)
        XCTAssertEqual(Set(store.sheet.allTopics.map(\.id)).count, store.sheet.allTopics.count)
        store.undo()
        XCTAssertEqual(store.sheet, sheet)
        store.redo()
        XCTAssertEqual(store.sheet.floating.map(\.id), [inserted, floating.id])
    }
}
