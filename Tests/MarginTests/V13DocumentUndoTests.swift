import Foundation
import XCTest
@testable import MarginCore

/// Exercises scoped history against isolated SQLite data; no document renderer or GUI is needed.
@MainActor
final class V13DocumentUndoTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var store: MarginWorkspaceStore!
    private var history: MarginUndoManager!

    private let documentAID = "v13-undo-document-a"
    private let documentBID = "v13-undo-document-b"
    private let studyID = "v13-undo-study"
    private let excerptAID = "v13-undo-excerpt-a"
    private let excerptBID = "v13-undo-excerpt-b"
    private let studyExcerptID = "v13-undo-excerpt-study"
    private let annotationAID = "v13-undo-annotation-a"
    private let annotationBID = "v13-undo-annotation-b"
    private let studyAnnotationID = "v13-undo-annotation-study"
    private let nodeID = "v13-undo-node"
    private let cardID = "v13-undo-card"
    private let fixtureDate = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v13-document-undo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)

        for id in [documentAID, documentBID] {
            try database.upsertDocument(MarginDocument(
                id: id, title: id, filePath: directory.appendingPathComponent("\(id).pdf").path,
                pageCount: 12, createdAt: fixtureDate, updatedAt: fixtureDate
            ))
        }
        try database.upsertStudySet(StudySet(
            id: studyID, title: "Existing study", documentIDs: [documentAID],
            activeDocumentID: documentAID, createdAt: fixtureDate, updatedAt: fixtureDate
        ))
        try database.upsertExcerpt(excerpt(id: excerptAID, documentID: documentAID, text: "Document A"))
        try database.upsertExcerpt(excerpt(id: excerptBID, documentID: documentBID, text: "Document B"))
        try database.upsertExcerpt(excerpt(
            id: studyExcerptID, documentID: documentAID, studySetID: studyID, text: "Study excerpt"
        ))
        try database.upsertAnnotation(annotation(id: annotationAID, documentID: documentAID))
        try database.upsertAnnotation(annotation(id: annotationBID, documentID: documentBID))
        try database.upsertAnnotation(annotation(
            id: studyAnnotationID, documentID: documentAID, studySetID: studyID
        ))
        try database.upsertNode(MindMapNode(
            id: nodeID, studySetID: studyID, title: "Original node", bodyText: "Original node content",
            excerptID: studyExcerptID, documentID: documentAID, pageIndex: 1,
            createdAt: fixtureDate, updatedAt: fixtureDate
        ))
        try database.upsertFlashcard(Flashcard(
            id: cardID, studySetID: studyID, sourceNodeID: nodeID,
            sourceExcerptID: studyExcerptID, documentID: documentAID, pageIndex: 1,
            frontTitle: "Original question", frontPrompt: "Original prompt", backContent: "Original answer",
            dueAt: fixtureDate, createdAt: fixtureDate
        ))
        store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        history = MarginUndoManager()
    }

    override func tearDown() async throws {
        var cleanupError: Error?
        if let store {
            do { try await store.flushPendingReaderProgress() }
            catch { cleanupError = error }
            do { try await store.flushPendingPreferences() }
            catch { if cleanupError == nil { cleanupError = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        history = nil
        store = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try await super.tearDown()
        if let cleanupError { throw cleanupError }
    }

    func testDocumentUndoRedoRestoresOnlyItsRecordsAndDoesNotCreateStudySets() throws {
        store.openDocument(try document(documentBID))
        history.recordSnapshot(in: store, actionName: "B history")
        var editedB = try XCTUnwrap(database.getExcerpt(id: excerptBID))
        editedB.text = "Keep B's independent edit"
        try database.upsertExcerpt(editedB)
        store.reloadActiveDocumentContents()

        let otherExcerpts = database.listDocumentExcerpts(documentID: documentBID)
        let otherAnnotations = database.listDocumentAnnotations(documentID: documentBID)
        let studyBefore = try XCTUnwrap(database.getStudySet(id: studyID))
        let studyExcerpts = database.listExcerpts(studySetID: studyID)
        let studyAnnotations = database.listAnnotations(studySetID: studyID)
        let studyNodes = database.listNodes(studySetID: studyID)
        let studyCards = database.listFlashcards(studySetID: studyID)

        store.openDocument(try document(documentAID))
        let beforeExcerpts = store.excerpts
        let beforeAnnotations = store.annotations
        history.recordSnapshot(in: store, actionName: "Edit A")
        var editedA = try XCTUnwrap(database.getExcerpt(id: excerptAID))
        editedA.text = "Edited document A"
        editedA.commentText = "Document-local note"
        var editedInk = try XCTUnwrap(database.getAnnotation(id: annotationAID))
        editedInk.lineWidth = 7
        try database.upsertExcerpt(editedA)
        try database.upsertAnnotation(editedInk)
        try database.upsertExcerpt(excerpt(id: "a-added-excerpt", documentID: documentAID, text: "Added"))
        try database.upsertAnnotation(annotation(id: "a-added-annotation", documentID: documentAID))
        store.reloadActiveDocumentContents()
        let afterExcerpts = store.excerpts
        let afterAnnotations = store.annotations

        XCTAssertEqual(history.activeOwnerKey(in: store), MarginUndoManager.documentOwnerKey(documentAID))
        XCTAssertTrue(history.undo(in: store))
        XCTAssertEqual(store.excerpts, beforeExcerpts)
        XCTAssertEqual(store.annotations, beforeAnnotations)
        XCTAssertEqual(database.listDocumentExcerpts(documentID: documentAID), beforeExcerpts)
        XCTAssertEqual(database.listDocumentAnnotations(documentID: documentAID), beforeAnnotations)
        XCTAssertTrue(history.redo(in: store))
        XCTAssertEqual(store.excerpts, afterExcerpts)
        XCTAssertEqual(store.annotations, afterAnnotations)
        XCTAssertEqual(database.listDocumentExcerpts(documentID: documentAID), afterExcerpts)
        XCTAssertEqual(database.listDocumentAnnotations(documentID: documentAID), afterAnnotations)

        XCTAssertEqual(database.listDocumentExcerpts(documentID: documentBID), otherExcerpts)
        XCTAssertEqual(database.listDocumentAnnotations(documentID: documentBID), otherAnnotations)
        XCTAssertEqual(database.getStudySet(id: studyID), studyBefore)
        XCTAssertEqual(database.listExcerpts(studySetID: studyID), studyExcerpts)
        XCTAssertEqual(database.listAnnotations(studySetID: studyID), studyAnnotations)
        XCTAssertEqual(database.listNodes(studySetID: studyID), studyNodes)
        XCTAssertEqual(database.listFlashcards(studySetID: studyID), studyCards)
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [studyID])
        XCTAssertEqual(history.undoStacks[MarginUndoManager.documentOwnerKey(documentBID)]?.count, 1)
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: documentAID))
        XCTAssertNil(store.activeStudySet)
        XCTAssertTrue(store.nodes.isEmpty)
    }

    func testAnnotationOnlyEditsRemainSeparateUndoSteps() throws {
        store.openDocument(try document(documentAID))
        let original = try XCTUnwrap(database.getAnnotation(id: annotationAID))
        let originalExcerpts = store.excerpts
        let owner = MarginUndoManager.documentOwnerKey(documentAID)
        history.recordSnapshot(in: store, actionName: "First pen edit")
        history.recordSnapshot(in: store, actionName: "Unchanged content")
        XCTAssertEqual(history.undoStacks[owner]?.count, 1)

        var middle = original
        middle.lineWidth = 4
        try database.upsertAnnotation(middle)
        store.reloadActiveDocumentContents()
        history.recordSnapshot(in: store, actionName: "Second pen edit")
        var latest = middle
        latest.lineWidth = 9
        try database.upsertAnnotation(latest)
        store.reloadActiveDocumentContents()
        XCTAssertEqual(history.undoStacks[owner]?.count, 2)

        XCTAssertTrue(history.undo(in: store))
        XCTAssertEqual(database.getAnnotation(id: annotationAID), middle)
        XCTAssertTrue(history.undo(in: store))
        XCTAssertEqual(database.getAnnotation(id: annotationAID), original)
        XCTAssertTrue(history.redo(in: store))
        XCTAssertTrue(history.redo(in: store))
        XCTAssertEqual(database.getAnnotation(id: annotationAID), latest)
        XCTAssertEqual(store.excerpts, originalExcerpts)
    }

    func testLibraryAndReviewDisableEditorHistoryWhileStudyUndoPreservesReviewSchedule() throws {
        store.openStudySet(try study())
        let originalCard = try XCTUnwrap(database.getFlashcard(id: cardID))
        let originalInk = try XCTUnwrap(database.getAnnotation(id: studyAnnotationID))
        history.recordSnapshot(in: store, actionName: "Study content edit")
        var editedNode = try XCTUnwrap(database.getNode(id: nodeID))
        editedNode.title = "Edited node"
        var editedCard = originalCard
        editedCard.frontTitle = "Edited question"
        editedCard.backContent = "Edited answer"
        var editedInk = originalInk
        editedInk.lineWidth = 8
        try database.upsertNode(editedNode)
        try database.upsertFlashcard(editedCard)
        try database.upsertAnnotation(editedInk)
        store.reloadActiveStudySetContents(for: try study())

        store.openLibrary(section: .documents)
        let savedUndo = history.undoStacks
        XCTAssertNil(history.activeOwnerKey(in: store))
        XCTAssertNil(history.makeSnapshot(from: store))
        XCTAssertFalse(history.canUndo(in: store))
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(history.undoStacks, savedUndo)

        store.openReviewDeck(deckID: studyID)
        XCTAssertNil(history.activeOwnerKey(in: store))
        XCTAssertNil(history.makeSnapshot(from: store))
        XCTAssertFalse(history.undo(in: store))
        var reviewed = try XCTUnwrap(database.getFlashcard(id: cardID))
        reviewed.stability = 23.5
        reviewed.difficulty = 6.25
        reviewed.elapsedDays = 4
        reviewed.scheduledDays = 12
        reviewed.reps = 7
        reviewed.lapses = 2
        reviewed.state = .review
        reviewed.sm2EaseFactor = 2.8
        reviewed.sm2Interval = 12
        reviewed.dueAt = fixtureDate.addingTimeInterval(12 * 86_400)
        reviewed.lastReviewedAt = fixtureDate.addingTimeInterval(86_400)
        try database.upsertFlashcard(reviewed)

        store.openStudySet(try study())
        XCTAssertTrue(history.canUndo(in: store))
        XCTAssertTrue(history.undo(in: store))
        let restored = try XCTUnwrap(database.getFlashcard(id: cardID))
        XCTAssertEqual(restored.frontTitle, originalCard.frontTitle)
        XCTAssertEqual(restored.backContent, originalCard.backContent)
        XCTAssertEqual(database.getNode(id: nodeID)?.title, "Original node")
        XCTAssertEqual(database.getAnnotation(id: studyAnnotationID), originalInk)
        assertSchedule(restored, equals: reviewed)

        let savedRedo = history.redoStacks
        store.openReviewDeck(deckID: studyID)
        XCTAssertFalse(history.canRedo(in: store))
        XCTAssertFalse(history.redo(in: store))
        store.openLibrary(section: .studySets)
        XCTAssertFalse(history.canRedo(in: store))
        XCTAssertFalse(history.redo(in: store))
        XCTAssertEqual(history.redoStacks, savedRedo)
        store.openStudySet(try study())
        XCTAssertTrue(history.redo(in: store))
        let redone = try XCTUnwrap(database.getFlashcard(id: cardID))
        XCTAssertEqual(redone.frontTitle, editedCard.frontTitle)
        XCTAssertEqual(database.getAnnotation(id: studyAnnotationID), editedInk)
        assertSchedule(redone, equals: reviewed)
    }

    func testTrashedAndMissingDocumentCannotBeResurrectedOrConsumeHistory() throws {
        store.openDocument(try document(documentAID))
        try primeBothHistoryStacks(excerptID: excerptAID)
        var trashed = try document(documentAID)
        trashed.isTrashed = true
        try database.upsertDocument(trashed)
        // Keep the old mounted object to exercise validation against fresh database ownership.
        assertBothHistoryOperationsFailWithoutConsumingStacks()
        XCTAssertEqual(database.getDocument(id: documentAID)?.isTrashed, true)

        try database.deleteDocumentPermanently(id: documentAID)
        assertBothHistoryOperationsFailWithoutConsumingStacks()
        XCTAssertNil(database.getDocument(id: documentAID))
        XCTAssertNil(database.getExcerpt(id: excerptAID))
        XCTAssertNil(database.getAnnotation(id: annotationAID))
        XCTAssertNotNil(database.getDocument(id: documentBID))
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [studyID])
    }

    func testTrashedAndMissingStudyCannotBeResurrectedOrConsumeHistory() throws {
        store.openStudySet(try study())
        try primeBothHistoryStacks(excerptID: studyExcerptID)
        let standaloneExcerpts = database.listDocumentExcerpts(documentID: documentAID)
        let standaloneAnnotations = database.listDocumentAnnotations(documentID: documentAID)
        var trashed = try study()
        trashed.isTrashed = true
        try database.upsertStudySet(trashed)
        assertBothHistoryOperationsFailWithoutConsumingStacks()
        XCTAssertEqual(database.getStudySet(id: studyID)?.isTrashed, true)

        try database.deleteStudySetPermanently(id: studyID)
        assertBothHistoryOperationsFailWithoutConsumingStacks()
        XCTAssertNil(database.getStudySet(id: studyID))
        XCTAssertTrue(database.listNodes(studySetID: studyID).isEmpty)
        XCTAssertTrue(database.listAnnotations(studySetID: studyID).isEmpty)
        XCTAssertEqual(database.listDocumentExcerpts(documentID: documentAID), standaloneExcerpts)
        XCTAssertEqual(database.listDocumentAnnotations(documentID: documentAID), standaloneAnnotations)
    }

    func testEncodingFailureRollsBackDeletesAndWritesWithoutChangingEitherStack() throws {
        store.openDocument(try document(documentAID))
        var invalidExcerpt = try XCTUnwrap(store.excerpts.first)
        invalidExcerpt.text = "This restore write must roll back"
        var invalidAnnotation = try XCTUnwrap(store.annotations.first)
        invalidAnnotation.lineWidth = .infinity
        store.excerpts = [invalidExcerpt]
        store.annotations = [invalidAnnotation]
        history.recordSnapshot(in: store, actionName: "Malformed restoration")
        store.reloadActiveDocumentContents()
        history.recordSnapshot(in: store, actionName: "Valid restoration")

        var edited = try XCTUnwrap(database.getExcerpt(id: excerptAID))
        edited.text = "Current content"
        try database.upsertExcerpt(edited)
        store.reloadActiveDocumentContents()
        XCTAssertTrue(history.undo(in: store), "Leave a malformed undo target and a nonempty redo stack")

        try database.upsertExcerpt(excerpt(
            id: "rollback-keep-excerpt", documentID: documentAID, text: "Must survive failed deletion"
        ))
        try database.upsertAnnotation(annotation(id: "rollback-keep-annotation", documentID: documentAID))
        store.reloadActiveDocumentContents()
        let beforeExcerpts = store.excerpts
        let beforeAnnotations = store.annotations
        let undoBefore = history.undoStacks
        let redoBefore = history.redoStacks
        let owner = MarginUndoManager.documentOwnerKey(documentAID)
        XCTAssertEqual(undoBefore[owner]?.count, 1)
        XCTAssertEqual(redoBefore[owner]?.count, 1)

        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.listDocumentExcerpts(documentID: documentAID), beforeExcerpts)
        XCTAssertEqual(database.listDocumentAnnotations(documentID: documentAID), beforeAnnotations)
        XCTAssertEqual(store.excerpts, beforeExcerpts)
        XCTAssertEqual(store.annotations, beforeAnnotations)
        XCTAssertEqual(history.undoStacks, undoBefore)
        XCTAssertEqual(history.redoStacks, redoBefore)
        XCTAssertTrue(store.toastMessage?.contains("失败") == true)
        XCTAssertTrue(history.redo(in: store), "A failed restore must release its restoring-state guard")
        XCTAssertEqual(database.getExcerpt(id: excerptAID)?.text, "Current content")
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [studyID])
    }

    func testMovedRecordIDsAreNeverReclaimedFromAnotherDocumentOrStudy() throws {
        store.openDocument(try document(documentAID))
        let originalExcerpt = try XCTUnwrap(database.getExcerpt(id: excerptAID))
        let originalAnnotation = try XCTUnwrap(database.getAnnotation(id: annotationAID))
        history.recordSnapshot(in: store, actionName: "Reader before transfer")
        for destination in [(documentID: documentBID, studySetID: ""), (documentID: documentAID, studySetID: studyID)] {
            var movedExcerpt = originalExcerpt
            movedExcerpt.documentID = destination.documentID
            movedExcerpt.studySetID = destination.studySetID
            try database.upsertExcerpt(movedExcerpt)
            store.reloadActiveDocumentContents()
            let undoBefore = history.undoStacks
            XCTAssertFalse(history.undo(in: store))
            XCTAssertEqual(database.getExcerpt(id: excerptAID), movedExcerpt)
            XCTAssertEqual(history.undoStacks, undoBefore)
            try database.upsertExcerpt(originalExcerpt)

            var movedAnnotation = originalAnnotation
            movedAnnotation.documentID = destination.documentID
            movedAnnotation.studySetID = destination.studySetID
            try database.upsertAnnotation(movedAnnotation)
            store.reloadActiveDocumentContents()
            XCTAssertFalse(history.undo(in: store))
            XCTAssertEqual(database.getAnnotation(id: annotationAID), movedAnnotation)
            XCTAssertEqual(history.undoStacks, undoBefore)
            try database.upsertAnnotation(originalAnnotation)
            store.reloadActiveDocumentContents()
        }

        history = MarginUndoManager()
        store.openStudySet(try study())
        let studyExcerpt = try XCTUnwrap(database.getExcerpt(id: studyExcerptID))
        let studyAnnotation = try XCTUnwrap(database.getAnnotation(id: studyAnnotationID))
        history.recordSnapshot(in: store, actionName: "Study before transfer")
        var movedStudyExcerpt = studyExcerpt
        movedStudyExcerpt.studySetID = ""
        movedStudyExcerpt.documentID = documentBID
        try database.upsertExcerpt(movedStudyExcerpt)
        store.reloadActiveStudySetContents(for: try study())
        let studyUndoBefore = history.undoStacks
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.getExcerpt(id: studyExcerptID), movedStudyExcerpt)
        XCTAssertEqual(history.undoStacks, studyUndoBefore)
        try database.upsertExcerpt(studyExcerpt)

        var movedStudyAnnotation = studyAnnotation
        movedStudyAnnotation.studySetID = ""
        movedStudyAnnotation.documentID = documentBID
        try database.upsertAnnotation(movedStudyAnnotation)
        store.reloadActiveStudySetContents(for: try study())
        XCTAssertFalse(history.undo(in: store))
        XCTAssertEqual(database.getAnnotation(id: studyAnnotationID), movedStudyAnnotation)
        XCTAssertEqual(history.undoStacks, studyUndoBefore)
    }

    func testLegacySnapshotWithoutDocumentOrAnnotationKeysStillDecodes() throws {
        let snapshot = StudySetUndoSnapshot(
            studySetID: studyID, actionName: "Legacy history", capturedAt: fixtureDate,
            studySet: try study(), nodes: database.listNodes(studySetID: studyID),
            excerpts: database.listExcerpts(studySetID: studyID), frames: [], crossLinks: [],
            focusedNodeID: nodeID, selectedNodeIDs: [nodeID], activeChildMindMapOwnerID: nil,
            annotations: database.listAnnotations(studySetID: studyID)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder.encode(snapshot)) as? [String: Any]
        )
        payload.removeValue(forKey: "documentID")
        payload.removeValue(forKey: "annotations")
        let legacyData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let decoded = try decoder.decode(StudySetUndoSnapshot.self, from: legacyData)

        XCTAssertNil(decoded.documentID)
        XCTAssertNil(decoded.annotations)
        XCTAssertEqual(decoded.ownerKey, studyID)
        XCTAssertEqual(decoded.studySet?.id, studyID)
        XCTAssertEqual(decoded.nodes.map(\.id), [nodeID])
        XCTAssertEqual(decoded.excerpts.map(\.id), [studyExcerptID])
        XCTAssertEqual(decoded.capturedAt, fixtureDate)
        XCTAssertEqual(decoded.selectedNodeIDs, [nodeID])
    }

    func testReadingBackAndForwardUseReaderTabsWithoutCreatingStudyContext() async throws {
        let studyBefore = try study()
        store.openDocument(try document(documentAID))
        store.openDocument(try document(documentBID))
        store.selectReaderDocument(documentAID)
        store.updateDocumentProgress(documentID: documentAID, pageIndex: 2)
        store.recordReadingJump(fromDocID: documentAID, fromPage: 2)
        store.selectReaderDocument(documentBID)
        store.updateDocumentProgress(documentID: documentBID, pageIndex: 5)
        let tabIDs = store.openReaderDocuments.map(\.id)

        XCTAssertTrue(store.canNavigateReadingBack)
        store.navigateReadingBack()
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: documentAID))
        XCTAssertEqual(store.activeDocument?.id, documentAID)
        XCTAssertEqual(store.activePageIndex, 2)
        XCTAssertEqual(store.openReaderDocuments.map(\.id), tabIDs)
        XCTAssertEqual(store.latestPulseJump?.documentID, documentAID)
        XCTAssertNil(store.latestPulseJump?.studySetID)
        XCTAssertTrue(store.canNavigateReadingForward)
        store.navigateReadingForward()
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: documentBID))
        XCTAssertEqual(store.activePageIndex, 5)
        XCTAssertEqual(store.openReaderDocuments.map(\.id), tabIDs)

        store.readingBackStack.append(ReaderHistoryEntry(documentID: "missing-history-document", pageIndex: 9))
        store.navigateReadingBack()
        XCTAssertEqual(store.activeDocument?.id, documentAID, "Invalid destinations should not block an earlier valid tab")
        XCTAssertEqual(store.activePageIndex, 2)
        XCTAssertNil(store.activeStudySet)
        XCTAssertTrue(store.nodes.isEmpty)
        XCTAssertEqual(database.getStudySet(id: studyID), studyBefore)
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [studyID])
        try await store.flushPendingReaderProgress()
        XCTAssertEqual(database.getDocument(id: documentAID)?.currentPage, 2)
        XCTAssertEqual(database.getDocument(id: documentBID)?.currentPage, 5)
    }

    private func document(_ id: String) throws -> MarginDocument {
        try XCTUnwrap(database.getDocument(id: id))
    }

    private func study() throws -> StudySet {
        try XCTUnwrap(database.getStudySet(id: studyID))
    }

    private func excerpt(id: String, documentID: String, studySetID: String = "", text: String) -> Excerpt {
        Excerpt(
            id: id, studySetID: studySetID, documentID: documentID, pageIndex: 1,
            text: text, createdAt: fixtureDate, updatedAt: fixtureDate
        )
    }

    private func annotation(id: String, documentID: String, studySetID: String = "") -> PageAnnotation {
        PageAnnotation(
            id: id, studySetID: studySetID, documentID: documentID, pageIndex: 1, kind: .inkPen,
            points: [CodablePoint(x: 10, y: 12), CodablePoint(x: 40, y: 32)],
            rect: CodableRect(x: 10, y: 12, width: 30, height: 20), createdAt: fixtureDate
        )
    }

    private func reloadCurrentContents() throws {
        switch store.activeRoute {
        case .documentReader:
            store.reloadActiveDocumentContents()
        case .studySet:
            store.reloadActiveStudySetContents(for: try study())
        case .library, .reviewDeck:
            XCTFail("Fixture must be in an editable workspace")
        }
    }

    private func primeBothHistoryStacks(excerptID: String) throws {
        history.recordSnapshot(in: store, actionName: "First edit")
        var changed = try XCTUnwrap(database.getExcerpt(id: excerptID))
        changed.text += " middle"
        try database.upsertExcerpt(changed)
        try reloadCurrentContents()
        history.recordSnapshot(in: store, actionName: "Second edit")
        changed.text += " newest"
        try database.upsertExcerpt(changed)
        try reloadCurrentContents()
        XCTAssertTrue(history.undo(in: store))
        let owner = try XCTUnwrap(history.activeOwnerKey(in: store))
        XCTAssertEqual(history.undoStacks[owner]?.count, 1)
        XCTAssertEqual(history.redoStacks[owner]?.count, 1)
    }

    private func assertBothHistoryOperationsFailWithoutConsumingStacks(
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let undoBefore = history.undoStacks
        let redoBefore = history.redoStacks
        XCTAssertFalse(history.undo(in: store), file: file, line: line)
        XCTAssertEqual(history.undoStacks, undoBefore, file: file, line: line)
        XCTAssertEqual(history.redoStacks, redoBefore, file: file, line: line)
        XCTAssertFalse(history.redo(in: store), file: file, line: line)
        XCTAssertEqual(history.undoStacks, undoBefore, file: file, line: line)
        XCTAssertEqual(history.redoStacks, redoBefore, file: file, line: line)
    }

    private func assertSchedule(
        _ actual: Flashcard, equals expected: Flashcard, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(actual.stability, expected.stability, file: file, line: line)
        XCTAssertEqual(actual.difficulty, expected.difficulty, file: file, line: line)
        XCTAssertEqual(actual.elapsedDays, expected.elapsedDays, file: file, line: line)
        XCTAssertEqual(actual.scheduledDays, expected.scheduledDays, file: file, line: line)
        XCTAssertEqual(actual.reps, expected.reps, file: file, line: line)
        XCTAssertEqual(actual.lapses, expected.lapses, file: file, line: line)
        XCTAssertEqual(actual.state, expected.state, file: file, line: line)
        XCTAssertEqual(actual.sm2EaseFactor, expected.sm2EaseFactor, file: file, line: line)
        XCTAssertEqual(actual.sm2Interval, expected.sm2Interval, file: file, line: line)
        XCTAssertEqual(actual.dueAt, expected.dueAt, file: file, line: line)
        XCTAssertEqual(actual.lastReviewedAt, expected.lastReviewedAt, file: file, line: line)
    }
}
