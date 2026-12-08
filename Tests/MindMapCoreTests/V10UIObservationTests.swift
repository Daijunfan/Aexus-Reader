import XCTest
import AppKit
import Combine
import MindMapCore
import MindMapUI

final class V10UIObservationTests: XCTestCase {
    @MainActor
    func testTransientEditorChangesDoNotInvalidateDocumentChrome() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = MindStore(workbook: .blankMindMap())
        let documents = WorkspaceDocuments(initialStore: store, startsAtHome: false)
        let root = store.sheet.root.id
        let child = try XCTUnwrap(store.sheet.root.children.first?.id)
        var shellPublications = 0
        var storePublications = 0
        let shellObserver = documents.objectWillChange.sink { shellPublications += 1 }
        let storeObserver = store.objectWillChange.sink { storePublications += 1 }
        defer { shellObserver.cancel(); storeObserver.cancel() }

        for frame in 0..<1_000 {
            store.zoom = 1 + Double(frame) / 10_000
            store.query = "查询 \(frame)"
            store.fitRequest += 1
            store.showMinimap.toggle()
            store.focusID = frame.isMultiple(of: 2) ? root : nil
            store.selection = [frame.isMultiple(of: 2) ? root : child]
            store.editingID = frame.isMultiple(of: 2) ? child : nil
            store.workspaceMode = frame.isMultiple(of: 2) ? "map" : "outline"
        }

        // The previous unconditional forwarding emitted once for every one of
        // these 8,000 model publications, invalidating the entire native shell.
        XCTAssertEqual(storePublications, 8_000)
        XCTAssertEqual(shellPublications, 0)
        print("V10 chrome observation: \(storePublications) model publications -> \(shellPublications) shell publications")
    }

    @MainActor
    func testOnlyDirtyTransitionsAndFileIdentityRefreshDocumentChrome() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = MindStore(workbook: .blankMindMap())
        let documents = WorkspaceDocuments(initialStore: store, startsAtHome: false)
        let root = store.sheet.root.id
        var publications = 0
        let observation = documents.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }

        store.modifyTopic(root) { $0.title = "First change" }
        XCTAssertTrue(store.isDirty)
        XCTAssertEqual(publications, 1)
        store.modifyTopic(root) { $0.title = "Second change" }
        XCTAssertEqual(publications, 1, "An already-dirty document needs no tab redraw")
        store.undo()
        XCTAssertTrue(store.isDirty)
        XCTAssertEqual(publications, 1)
        store.undo()
        XCTAssertFalse(store.isDirty)
        XCTAssertEqual(publications, 2, "Undo back to saved identity clears the dirty indicator")
        store.redo()
        XCTAssertTrue(store.isDirty)
        XCTAssertEqual(publications, 3)
        store.markSaved()
        XCTAssertFalse(store.isDirty)
        XCTAssertEqual(publications, 4)
        store.markSaved()
        XCTAssertEqual(publications, 4)
        let url = URL(fileURLWithPath: "/tmp/aexus-observation-identity-only.xmind")
        store.fileURL = url
        XCTAssertEqual(publications, 5)
        XCTAssertEqual(documents.activeDocument?.title, "aexus-observation-identity-only")
        store.fileURL = url
        XCTAssertEqual(publications, 5, "Assigning the same file identity must be silent")
    }

    @MainActor
    func testClosedDocumentsReleaseTheirMetadataObservation() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = MindStore(workbook: .blankMindMap())
        let documents = WorkspaceDocuments(initialStore: store, startsAtHome: false)
        let id = try XCTUnwrap(documents.activeID)
        var publications = 0
        let observation = documents.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }
        XCTAssertTrue(try documents.close(id, decision: .discard))
        let afterClose = publications
        store.modifyTopic(store.sheet.root.id) { $0.title = "Detached" }
        store.fileURL = URL(fileURLWithPath: "/tmp/aexus-closed-identity-only.xmind")
        store.markSaved()
        XCTAssertEqual(publications, afterClose)
        XCTAssertTrue(documents.isHome)
        XCTAssertTrue(documents.documents.isEmpty)
    }
}
