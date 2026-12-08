import XCTest
import AppKit
import MindMapCore
import MindMapUI

final class V10UILiveSessionTests: XCTestCase {
    @MainActor
    func testSnapshotReportsStableStoreIdentity() async throws {
        let store = MindStore(workbook: .blankMindMap())
        let session = LiveWorkspaceSession(store: store, action: { _ in })
        let first = session.handle(LiveRequest(["snapshot"]))
        let second = session.handle(LiveRequest(["status"]))
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.sessionID, store.sessionID)
        XCTAssertEqual(second.sessionID, first.sessionID)
        XCTAssertEqual(first.revision, store.revision)
        let other = MindStore(workbook: store.workbook)
        XCTAssertEqual(other.revision, store.revision)
        XCTAssertNotEqual(other.sessionID, store.sessionID)
    }

    @MainActor
    func testMissingOrForeignIdentityRejectsBeforeInputCommit() async throws {
        let store = MindStore(workbook: .blankMindMap())
        let original = store.workbook
        var changed = original
        changed.sheets[0].root.title = "Remote change"
        var preflights = 0
        let session = LiveWorkspaceSession(store: store, action: { _ in },
            mutationPreflight: { preflights += 1 })
        let requests = [
            LiveRequest(["apply"], workbook: changed, revision: store.revision),
            LiveRequest(["apply"], workbook: changed, sessionID: store.sessionID),
            LiveRequest(["apply"], workbook: changed, revision: store.revision, sessionID: UUID())
        ]
        for request in requests {
            let response = session.handle(request)
            XCTAssertFalse(response.ok)
            XCTAssertEqual(store.workbook, original)
            XCTAssertEqual(store.revision, 0)
            XCTAssertFalse(store.isDirty)
        }
        XCTAssertEqual(preflights, 0, "A rejected identity must not commit the native draft")
    }

    @MainActor
    func testMatchingIdentityAppliesOneUndoableTransaction() async throws {
        let store = MindStore(workbook: .blankMindMap())
        let original = store.workbook
        let session = LiveWorkspaceSession(store: store, action: { _ in })
        let snapshot = session.handle(LiveRequest(["snapshot"]))
        var changed = try XCTUnwrap(snapshot.workbook)
        changed.sheets[0].root.title = "Accepted remote change"
        let response = session.handle(LiveRequest(["apply"], workbook: changed,
            revision: snapshot.revision, sessionID: snapshot.sessionID))
        XCTAssertTrue(response.ok, response.message)
        XCTAssertEqual(response.sessionID, snapshot.sessionID)
        XCTAssertEqual(store.workbook.sheets[0].root.title, "Accepted remote change")
        XCTAssertEqual(store.revision, 1)
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertFalse(store.canUndo)
        XCTAssertFalse(store.isDirty)
    }

    @MainActor
    func testInputCommitCannotBeOverwrittenByEarlierSnapshot() async throws {
        let store = MindStore(workbook: .blankMindMap())
        let original = store.workbook
        let rootID = store.sheet.root.id
        var changed = original
        changed.sheets[0].root.title = "Stale remote change"
        let session = LiveWorkspaceSession(store: store, action: { _ in },
            mutationPreflight: {
                store.modifyTopic(rootID) { $0.title = "Committed native draft" }
            })
        let response = session.handle(LiveRequest(["apply"], workbook: changed,
            revision: store.revision, sessionID: store.sessionID))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(store.sheet.root.title, "Committed native draft")
        XCTAssertEqual(store.revision, 1)
        store.undo()
        XCTAssertEqual(store.workbook, original)
        XCTAssertFalse(store.canUndo, "Only the committed native draft belongs in history")
    }

    @MainActor
    func testDocumentDispatcherRejectsSameRevisionDifferentTab() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let original = Workbook.blankMindMap()
        let firstStore = MindStore(workbook: original)
        let documents = WorkspaceDocuments(initialStore: firstStore, startsAtHome: true)
        let dispatcher = WorkspaceDocumentLiveSession(documents: documents)
        let snapshot = dispatcher.handle(LiveRequest(["snapshot"]))
        XCTAssertEqual(snapshot.sessionID, firstStore.sessionID)
        var changed = try XCTUnwrap(snapshot.workbook)
        changed.sheets[0].root.title = "Patch intended only for the first tab"

        // Identical workbook/topic UUIDs and matching revision counters are not
        // a document identity. Home routes model operations to the latest tab.
        let secondStore = MindStore(workbook: original)
        _ = try documents.adopt(secondStore, activate: false)
        XCTAssertEqual(firstStore.revision, secondStore.revision)
        let response = dispatcher.handle(LiveRequest(["apply"], workbook: changed,
            revision: snapshot.revision, sessionID: snapshot.sessionID))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(firstStore.workbook, original)
        XCTAssertEqual(secondStore.workbook, original)
        XCTAssertFalse(firstStore.isDirty)
        XCTAssertFalse(secondStore.isDirty)

        let current = dispatcher.handle(LiveRequest(["snapshot"]))
        let accepted = dispatcher.handle(LiveRequest(["apply"], workbook: changed,
            revision: current.revision, sessionID: current.sessionID))
        XCTAssertTrue(accepted.ok, accepted.message)
        XCTAssertEqual(firstStore.workbook, original)
        XCTAssertEqual(secondStore.sheet.root.title, "Patch intended only for the first tab")
        XCTAssertEqual(accepted.sessionID, secondStore.sessionID)
    }
}
