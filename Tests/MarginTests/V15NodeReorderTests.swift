import AppKit
import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class V15NodeReorderTests: XCTestCase {
    private func node(_ id: String, parent: String? = nil, owner: String? = nil,
                      childMap: Bool = false, order: Int = 0, collapsed: Bool = false) -> MindMapNode {
        MindMapNode(id: id, studySetID: "reorder-study", parentID: parent,
                    childMindMapOwnerID: owner, hasChildMindMap: childMap, title: id,
                    isCollapsed: collapsed, sortOrder: order,
                    createdAt: Date(timeIntervalSince1970: 1))
    }

    private func withStore(_ fixture: [MindMapNode],
                           _ body: (MarginWorkspaceStore, MarginDatabase) throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v15-reorder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let study = StudySet(id: "reorder-study", title: "Reorder", documentIDs: [])
        try database.upsertStudySet(study)
        for item in fixture { try database.upsertNode(item) }
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        do { try body(store, database) }
        catch {
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
    }

    private func ordered(_ store: MarginWorkspaceStore, parent: String? = nil, owner: String? = nil) -> [String] {
        store.nodes.filter { $0.parentID == parent && $0.childMindMapOwnerID == owner }
            .sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
    }

    func testRelativeMoveForwardThenBackwardUsesOneIndexAdjustment() async throws {
        try await withStore([node("a"), node("b", order: 1), node("c", order: 2)]) { store, _ in
            store.reorderNodeRelativeToSibling(movingID: "a", targetSiblingID: "c", placeBefore: false)
            XCTAssertEqual(ordered(store), ["b", "c", "a"])
            store.reorderNodeRelativeToSibling(movingID: "a", targetSiblingID: "b", placeBefore: true)
            XCTAssertEqual(ordered(store), ["a", "b", "c"])
            store.reparentNode(nodeID: "a", newParentID: nil, insertIndex: 3)
            XCTAssertEqual(ordered(store), ["b", "c", "a"], "Public indices remain before-removal coordinates")
        }
    }

    func testCrossChildMapRootsUseTargetOwnerAndCompactBothLists() async throws {
        let fixture = [node("owner1", childMap: true), node("owner2", childMap: true, order: 1),
                       node("a", owner: "owner1"), node("x", owner: "owner1", order: 7),
                       node("b", owner: "owner2"), node("c", owner: "owner2", order: 1),
                       node("descendant", parent: "a", owner: "owner1")]
        try await withStore(fixture) { store, database in
            store.activeChildMindMapOwnerID = "owner1"
            store.reorderNodeRelativeToSibling(movingID: "a", targetSiblingID: "b", placeBefore: false)
            XCTAssertEqual(ordered(store, owner: "owner2"), ["b", "a", "c"])
            XCTAssertEqual(database.getNode(id: "a")?.childMindMapOwnerID, "owner2")
            XCTAssertEqual(database.getNode(id: "descendant")?.childMindMapOwnerID, "owner2")
            XCTAssertEqual(database.getNode(id: "x")?.sortOrder, 0)
            store.reorderNodeRelativeToSibling(movingID: "a", targetSiblingID: "owner2", placeBefore: true)
            XCTAssertNil(database.getNode(id: "a")?.childMindMapOwnerID,
                         "An explicit main-map target must not fall back to the active child map")
            XCTAssertEqual(ordered(store), ["owner1", "a", "owner2"])
            XCTAssertEqual(ordered(store, owner: "owner2"), ["b", "c"])
            XCTAssertEqual(database.getNode(id: "c")?.sortOrder, 1)
        }
    }

    func testDuplicateSortOrdersUseCreationDateThenID() async throws {
        var older = node("b")
        older.createdAt = Date(timeIntervalSince1970: 0)
        try await withStore([node("c"), node("a"), older]) { store, _ in
            // Initial stable order is b, a, c. Moving b after a produces a, b, c.
            store.reorderNodeRelativeToSibling(movingID: "b", targetSiblingID: "a", placeBefore: false)
            XCTAssertEqual(ordered(store), ["a", "b", "c"])
        }
    }

    func testOutdentUsesActualParentPositionDespiteSortOrderGaps() async throws {
        let fixture = [node("before"), node("parent", order: 20), node("after", order: 90),
                       node("child", parent: "parent")]
        try await withStore(fixture) { store, database in
            store.outdentNodeInOutline("child")
            XCTAssertEqual(ordered(store), ["before", "parent", "child", "after"])
            XCTAssertNil(database.getNode(id: "child")?.parentID)
        }
    }

    func testIndentExpandsFreshParentWithoutRestoringOldSourceIndex() async throws {
        let fixture = [node("moving"), node("parent", order: 8, collapsed: true), node("remaining", order: 12)]
        try await withStore(fixture) { store, database in
            store.reparentNode(nodeID: "moving", newParentID: "parent")
            XCTAssertEqual(ordered(store), ["parent", "remaining"])
            XCTAssertEqual(database.getNode(id: "parent")?.sortOrder, 0)
            XCTAssertEqual(database.getNode(id: "remaining")?.sortOrder, 1)
            XCTAssertEqual(database.getNode(id: "parent")?.isCollapsed, false)
            XCTAssertEqual(database.getNode(id: "moving")?.parentID, "parent")
        }
    }
}
