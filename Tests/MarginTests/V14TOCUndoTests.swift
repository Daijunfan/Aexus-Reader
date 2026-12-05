import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class V14TOCUndoTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var store: MarginWorkspaceStore!
    private var history: MarginUndoManager!
    private let documentID = "v14-toc-document"
    private let otherDocumentID = "v14-toc-other-document"
    private let studyID = "v14-toc-study"
    private let secondStudyID = "v14-toc-second-study"
    private let nodeID = "v14-toc-card"

    private var key: String { MarginDocumentTOCResolver.virtualTOCKey(for: documentID) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v14-toc-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        for id in [documentID, otherDocumentID] {
            try database.upsertDocument(MarginDocument(
                id: id, title: id, filePath: directory.appendingPathComponent("\(id).pdf").path, pageCount: 8
            ))
        }
        for id in [studyID, secondStudyID] {
            try database.upsertStudySet(StudySet(
                id: id, title: id, documentIDs: [documentID], activeDocumentID: documentID
            ))
        }
        try database.upsertNode(MindMapNode(id: nodeID, studySetID: studyID, title: "Original card"))
        store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        history = MarginUndoManager()
    }

    override func tearDown() async throws {
        if let store {
            try await store.flushPendingReaderProgress()
            try await store.flushPendingPreferences()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        history = nil
        store = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try await super.tearDown()
    }

    private func raw(_ title: String) throws -> String {
        struct Envelope: Encodable { let version = 1; let items: [TOCItem] }
        let data = try JSONEncoder().encode(Envelope(items: [TOCItem(id: "chapter", title: title, pageIndex: 1)]))
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func openDocument() throws {
        store.openDocument(try XCTUnwrap(database.getDocument(id: documentID)))
    }

    private func openStudy(_ id: String) throws {
        store.openStudySet(try XCTUnwrap(database.getStudySet(id: id)))
    }

    private func writeChange(_ after: String?, action: String = "Edit TOC") throws {
        let before = database.getSetting(forKey: key)
        if let after { database.setSetting(after, forKey: key) }
        else { try database.removeSetting(forKey: key) }
        try history.recordDocumentTOCChange(
            in: store, documentID: documentID, beforeValue: before, afterValue: after, actionName: action
        )
    }

    func testEmptyOutlineUndoRestoresAbsenceAndLegacyFallback() throws {
        try openDocument()
        let legacy = [TOCItem(id: "legacy", title: "Legacy", pageIndex: 3)]
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(legacy), encoding: .utf8))
        database.setSetting(json, forKey: "custom_toc.\(documentID)")
        let empty = #"{"version":1,"items":[]}"#
        try writeChange(empty)
        let document = try XCTUnwrap(database.getDocument(id: documentID))
        let source = [TOCItem(id: "native", title: "Native", pageIndex: 0)]
        XCTAssertTrue(MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database).isEmpty)
        XCTAssertTrue(history.undo(in: store))
        XCTAssertNil(database.getSetting(forKey: key))
        XCTAssertEqual(MarginDocumentTOCResolver.resolve(sourceItems: source, for: document, database: database).map(\.title), ["Native", "Legacy"])
        XCTAssertTrue(history.redo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), empty)
    }

    func testTOCAndCardChangesKeepOneChronologicalTimeline() throws {
        try openStudy(studyID)
        let outline = try raw("Changed outline")
        try writeChange(outline)
        history.recordSnapshot(in: store, actionName: "Edit card")
        var card = try XCTUnwrap(database.getNode(id: nodeID))
        card.title = "Changed card"
        try database.upsertNode(card)
        store.reloadActiveStudySetContents(for: try XCTUnwrap(store.activeStudySet))
        XCTAssertTrue(history.undo(in: store))
        XCTAssertEqual(database.getNode(id: nodeID)?.title, "Original card")
        XCTAssertEqual(database.getSetting(forKey: key), outline)
        XCTAssertTrue(history.undo(in: store))
        XCTAssertNil(database.getSetting(forKey: key))
        XCTAssertEqual(database.getNode(id: nodeID)?.title, "Original card")
        XCTAssertTrue(history.redo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), outline)
        XCTAssertTrue(history.redo(in: store))
        XCTAssertEqual(database.getNode(id: nodeID)?.title, "Changed card")
    }

    func testExternalTOCConflictPreservesBothStacks() throws {
        try openDocument()
        try writeChange(raw("Our edit"))
        let external = try raw("External edit")
        database.setSetting(external, forKey: key)
        let owner = MarginUndoManager.documentOwnerKey(documentID)
        let count = history.undoStacks[owner]?.count
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), external)
        XCTAssertEqual(history.undoStacks[owner]?.count, count)
        XCTAssertTrue(history.redoStacks[owner]?.isEmpty ?? true)
    }

    func testUndoDeleteFailureRollsBackAndPreservesHistory() throws {
        try openDocument()
        let value = try raw("Cannot delete")
        try writeChange(value)
        try database.executeRaw("""
        CREATE TRIGGER v14_reject_toc_delete BEFORE DELETE ON app_kv
        WHEN OLD.key = '\(key)'
        BEGIN SELECT RAISE(ABORT, 'reject TOC deletion'); END;
        """)
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), value)
        XCTAssertTrue(history.canUndo(in: store))
        XCTAssertFalse(history.canRedo(in: store))
        try database.executeRaw("DROP TRIGGER v14_reject_toc_delete;")
    }

    func testRedoInsertFailureKeepsRedoEntry() throws {
        try openDocument()
        try writeChange(raw("Cannot restore"))
        XCTAssertTrue(history.undo(in: store))
        try database.executeRaw("""
        CREATE TRIGGER v14_reject_toc_insert BEFORE INSERT ON app_kv
        WHEN NEW.key = '\(key)'
        BEGIN SELECT RAISE(ABORT, 'reject TOC restore'); END;
        """)
        XCTAssertFalse(history.redo(in: store))
        XCTAssertNil(database.getSetting(forKey: key))
        XCTAssertFalse(history.canUndo(in: store))
        XCTAssertTrue(history.canRedo(in: store))
        try database.executeRaw("DROP TRIGGER v14_reject_toc_insert;")
    }

    func testRegistrationRequiresCommittedValueAndMatchingOwner() throws {
        try openDocument()
        let value = try raw("Uncommitted")
        XCTAssertThrowsError(try history.recordDocumentTOCChange(
            in: store, documentID: documentID, beforeValue: nil, afterValue: value
        ))
        database.setSetting(value, forKey: MarginDocumentTOCResolver.virtualTOCKey(for: otherDocumentID))
        XCTAssertThrowsError(try history.recordDocumentTOCChange(
            in: store, documentID: otherDocumentID, beforeValue: nil, afterValue: value
        ))
        database.setSetting(value, forKey: key)
        store.openReviewDeck(deckID: studyID)
        XCTAssertThrowsError(try history.recordDocumentTOCChange(
            in: store, documentID: documentID, beforeValue: nil, afterValue: value
        ))
        XCTAssertTrue(history.undoStacks.isEmpty)
    }

    func testSharedDocumentUndoRefusesAnotherStudyNewerOutline() throws {
        try openStudy(studyID)
        let first = try raw("First study")
        try writeChange(first)
        try openStudy(secondStudyID)
        let second = try raw("Second study")
        try writeChange(second)
        try openStudy(studyID)
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), second)
        try openStudy(secondStudyID)
        XCTAssertTrue(history.undo(in: store))
        XCTAssertEqual(database.getSetting(forKey: key), first)
        try openStudy(studyID)
        XCTAssertTrue(history.undo(in: store))
        XCTAssertNil(database.getSetting(forKey: key))
    }
}
