import AppKit
import Darwin
import Foundation
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// M11 session regressions authored by static inspection. Only Manager executes.
/// Fixtures use isolated SQLite records and never create or display an NSWindow.
@MainActor
final class V16TOCSessionRegressionTests: XCTestCase {
    func testMultilineClozeMasksWholeAnswersAndKeepsUTF16Ranges() throws {
        let prefix = "👩🏽‍💻 引文 🧭 "
        let answer = "第一段 🐬\n\n第二段: e\u{301}"
        let wrapped = "{{C2::\(answer)::章节}}"
        let markup = prefix + wrapped + "\nEND {{c7::later}}"
        let tokens = ClozeMarkupEngine.parseTokens(in: markup)
        XCTAssertEqual(tokens.map(\.clozeIndex), [2, 7])
        XCTAssertEqual(tokens.map(\.answer), [answer, "later"])
        let first = try XCTUnwrap(tokens.first)
        XCTAssertEqual(first.fullMatchRange, NSRange(
            location: (prefix as NSString).length,
            length: (wrapped as NSString).length
        ))
        XCTAssertEqual((markup as NSString).substring(with: first.fullMatchRange), wrapped)
        XCTAssertEqual(
            ClozeMarkupEngine.renderDisplayString(from: markup, maskUnrevealed: true),
            prefix + "[c2: 章节]\nEND [c7: …]"
        )
        XCTAssertEqual(
            ClozeMarkupEngine.renderDisplayString(
                from: markup, maskUnrevealed: true, revealedIndices: [2]
            ),
            prefix + answer + "\nEND [c7: …]"
        )
        XCTAssertEqual(
            ClozeMarkupEngine.renderDisplayString(from: markup, maskUnrevealed: false),
            prefix + answer + "\nEND later"
        )
    }

    func testRepeatedWholeExcerptClozePreservesIndependentlyEditedCardBody() async throws {
        try await withWorkspace(studyMode: true) { fixture in
            let original = "Original excerpt with a compact answer"
            let (excerpt, createdNode) = fixture.store.createExcerpt(
                documentID: fixture.document.id, pageIndex: 0,
                text: original, colorIndex: 2, autoAddNode: true, insertAsChild: false
            )
            let nodeID = try XCTUnwrap(createdNode?.id)
            let first = try XCTUnwrap(ClozeMarkupEngine.applyCloze(
                excerptID: excerpt.id, database: fixture.database
            ))
            let expectedMarkup = "{{c1::\(original)}}"
            XCTAssertEqual(first.effectiveClozeMarkup, expectedMarkup)

            var edited = try XCTUnwrap(fixture.database.getNode(id: nodeID))
            let independentBody = "My own synthesis, unrelated to the excerpt's exact wording."
            edited.bodyText = independentBody
            try fixture.database.upsertNode(edited)
            fixture.store.reloadActiveStudySetContents(for: fixture.study)

            for _ in 0..<2 {
                _ = try ClozeMarkupEngine.applyCloze(
                    excerptID: excerpt.id, database: fixture.database
                )
            }

            let savedExcerpt = try XCTUnwrap(fixture.database.getExcerpt(id: excerpt.id))
            let savedNode = try XCTUnwrap(fixture.database.getNode(id: nodeID))
            XCTAssertEqual(savedExcerpt.effectiveClozeMarkup, expectedMarkup)
            XCTAssertEqual(ClozeMarkupEngine.parseTokens(in: savedExcerpt.effectiveClozeMarkup).count, 1)
            XCTAssertEqual(savedNode.bodyText, independentBody)
            XCTAssertEqual(savedNode.title, edited.title)
            XCTAssertEqual(savedExcerpt.linkedNodeID, nodeID)
        }
    }

    func testDocumentMarginsStayIndependentFromOtherDocumentsAndLegacyToolbar() {
        let session = ReaderAnnotationSessionController()
        let legacy = PageMarginExpansion(left: 12, right: 18, top: 4, bottom: 6)
        let first = PageMarginExpansion(right: 160)
        let second = PageMarginExpansion(left: 96, right: 180, top: 24, bottom: 36)
        session.activeMarginExpansion = legacy
        session.setMarginExpansion(first, documentID: "document-a")
        session.setMarginExpansion(second, documentID: "document-b")

        XCTAssertEqual(session.marginExpansion(for: "document-a"), first)
        XCTAssertEqual(session.marginExpansion(for: "document-b"), second)
        XCTAssertEqual(session.marginExpansion(for: "unopened"), .none)
        XCTAssertEqual(session.activeMarginExpansion, legacy)

        session.setMarginExpansion(.none, documentID: "document-a")
        XCTAssertNil(session.marginExpansionsByDocument["document-a"])
        XCTAssertEqual(session.marginExpansion(for: "document-b"), second)
        XCTAssertEqual(session.activeMarginExpansion, legacy)
    }

    func testBackgroundCapturePreservesNewerSelectionUntilItsExplicitSave() async throws {
        try await withWorkspace { fixture in
            let captured = selection(
                documentID: fixture.document.id, text: "Earlier captured text"
            )
            fixture.session.pendingSelection = captured
            _ = fixture.session.beginSelectionUIRequest()
            let newer = selection(
                documentID: fixture.document.id, text: "Newer user selection", pageIndex: 1
            )
            fixture.session.pendingSelection = newer
            let newerRequest = fixture.session.beginSelectionUIRequest()

            let (backgroundExcerpt, backgroundNode) = fixture.session.commitSelectionAsExcerpt(
                selection: captured, colorIndex: 1, autoAddNode: false, insertAsChild: false,
                store: fixture.store, preserveSelectionUI: true
            )
            XCTAssertNotNil(fixture.database.getExcerpt(id: backgroundExcerpt.id))
            XCTAssertEqual(backgroundExcerpt.text, captured.selectedText)
            XCTAssertNil(backgroundNode)
            XCTAssertEqual(fixture.session.pendingSelection, newer)
            XCTAssertEqual(fixture.session.selectionUIRequestID, newerRequest)

            let (explicitExcerpt, explicitNode) = fixture.session.commitSelectionAsExcerpt(
                selection: newer, colorIndex: 3, autoAddNode: false, insertAsChild: false,
                store: fixture.store
            )
            XCTAssertNotNil(fixture.database.getExcerpt(id: explicitExcerpt.id))
            XCTAssertNotNil(fixture.database.getExcerpt(id: backgroundExcerpt.id))
            XCTAssertNotEqual(explicitExcerpt.id, backgroundExcerpt.id)
            XCTAssertEqual(explicitExcerpt.text, newer.selectedText)
            XCTAssertNil(explicitNode)
            XCTAssertNil(fixture.session.pendingSelection)
            XCTAssertNil(fixture.session.selectionUIRequestID)
        }
    }

    func testExplicitContinuousSaveConsumesRequestWhileKeepingSelectionVisible() async throws {
        try await withWorkspace { fixture in
            fixture.session.continuousExcerptMode = true
            let pending = selection(documentID: fixture.document.id, text: "Continuous excerpt")
            fixture.session.pendingSelection = pending
            _ = fixture.session.beginSelectionUIRequest()

            let (excerpt, _) = fixture.session.commitSelectionAsExcerpt(
                selection: pending, colorIndex: 0, autoAddNode: false, insertAsChild: false,
                store: fixture.store
            )

            XCTAssertNotNil(fixture.database.getExcerpt(id: excerpt.id))
            XCTAssertEqual(fixture.session.pendingSelection, pending)
            XCTAssertNil(fixture.session.selectionUIRequestID,
                         "An already saved selection must not accept its late OCR completion.")
        }
    }

    func testStudyInkAndCardEditsInvalidateEachOthersOldRedoBranch() async throws {
        try await withWorkspace(studyMode: true) { fixture in
            let first = annotation(in: fixture, pageIndex: 0)
            fixture.session.recordAndPersistAnnotation(first, store: fixture.store)
            XCTAssertEqual(fixture.database.listAnnotations(studySetID: fixture.study.id).map(\.id), [first.id])

            fixture.session.unifiedUndo(in: fixture.store)
            XCTAssertTrue(fixture.database.listAnnotations(studySetID: fixture.study.id).isEmpty)
            XCTAssertTrue(fixture.session.canUnifiedRedo(in: fixture.store))

            var card = try XCTUnwrap(fixture.database.getNode(id: fixture.card.id))
            card.bodyText = "Edited after undoing an annotation"
            fixture.store.updateNodeWithUndo(card, actionName: "Edit card after ink undo")
            XCTAssertFalse(fixture.session.canUnifiedRedo(in: fixture.store))
            fixture.session.unifiedRedo(in: fixture.store)
            XCTAssertTrue(fixture.database.listAnnotations(studySetID: fixture.study.id).isEmpty)
            XCTAssertEqual(fixture.database.getNode(id: card.id)?.bodyText, card.bodyText)

            fixture.session.unifiedUndo(in: fixture.store)
            XCTAssertEqual(fixture.database.getNode(id: card.id)?.bodyText, fixture.card.bodyText)
            XCTAssertTrue(fixture.session.canUnifiedRedo(in: fixture.store))
            let replacement = annotation(in: fixture, pageIndex: 1)
            fixture.session.recordAndPersistAnnotation(replacement, store: fixture.store)
            XCTAssertFalse(fixture.session.canUnifiedRedo(in: fixture.store))
            fixture.session.unifiedRedo(in: fixture.store)
            XCTAssertEqual(
                fixture.database.listAnnotations(studySetID: fixture.study.id).map(\.id),
                [replacement.id]
            )
            XCTAssertEqual(fixture.database.getNode(id: card.id)?.bodyText, fixture.card.bodyText)
        }
    }

    func testOneBatchEraseUndoRestoresAllStudyInkAndClearsStaleSelectionRequests() async throws {
        try await withWorkspace(studyMode: true) { fixture in
            let first = annotation(in: fixture, pageIndex: 0)
            let second = annotation(in: fixture, pageIndex: 1)
            fixture.session.recordAndPersistAnnotation(first, store: fixture.store)
            fixture.session.recordAndPersistAnnotation(second, store: fixture.store)
            let history = MarginUndoManager.shared
            let owner = try XCTUnwrap(history.activeOwnerKey(in: fixture.store))
            let beforeEraseDepth = history.undoStacks[owner]?.count ?? 0

            fixture.session.eraseAnnotations(
                ids: [first.id, second.id, first.id], store: fixture.store
            )
            XCTAssertTrue(fixture.database.listAnnotations(studySetID: fixture.study.id).isEmpty)
            XCTAssertEqual(history.undoStacks[owner]?.count, beforeEraseDepth + 1)

            fixture.session.pendingSelection = selection(
                documentID: fixture.document.id, text: "Stale before undo"
            )
            _ = fixture.session.beginSelectionUIRequest()
            fixture.session.unifiedUndo(in: fixture.store)
            XCTAssertEqual(
                Set(fixture.database.listAnnotations(studySetID: fixture.study.id).map(\.id)),
                Set([first.id, second.id])
            )
            XCTAssertNil(fixture.session.pendingSelection)
            XCTAssertNil(fixture.session.selectionUIRequestID)

            fixture.session.pendingSelection = selection(
                documentID: fixture.document.id, text: "Stale before redo"
            )
            _ = fixture.session.beginSelectionUIRequest()
            fixture.session.unifiedRedo(in: fixture.store)
            XCTAssertTrue(fixture.database.listAnnotations(studySetID: fixture.study.id).isEmpty)
            XCTAssertNil(fixture.session.pendingSelection)
            XCTAssertNil(fixture.session.selectionUIRequestID)
        }
    }

    func testCommittedTextGeometryAnchorSurvivesPersistenceAndUndoRedoForBothOwners() async throws {
        for studyMode in [false, true] {
            try await withWorkspace(studyMode: studyMode) { fixture in
                let anchor = sampleTextGeometryAnchor(sectionIndex: 1)
                let rectangles = [
                    CodableRect(x: 0.12, y: 0.25, width: 0.3, height: 0.08, isNormalized: true)
                ]
                let pending = PendingReaderSelection(
                    sourceKind: .textSelection, documentID: fixture.document.id,
                    pageIndex: 1, selectedText: "Anchored excerpt 🧭",
                    pageRects: rectangles, overlayAnchorRect: .zero,
                    textGeometryAnchor: anchor
                )
                XCTAssertNil(selection(documentID: fixture.document.id, text: "Legacy").textGeometryAnchor)

                let (excerpt, node) = fixture.session.commitSelectionAsExcerpt(
                    selection: pending, colorIndex: 4, autoAddNode: true,
                    insertAsChild: false, store: fixture.store
                )
                let persisted = try XCTUnwrap(fixture.database.getExcerpt(id: excerpt.id))
                XCTAssertEqual(persisted.textGeometryAnchor, anchor)
                XCTAssertEqual(persisted.rects, rectangles,
                               "Durable anchors supplement the existing fallback geometry.")
                XCTAssertEqual(persisted.text, pending.selectedText)
                XCTAssertEqual(persisted.studySetID, studyMode ? fixture.study.id : "")
                if studyMode { XCTAssertNotNil(node) }
                else { XCTAssertNil(node) }

                fixture.session.unifiedUndo(in: fixture.store)
                XCTAssertNil(fixture.database.getExcerpt(id: excerpt.id))
                if let node { XCTAssertNil(fixture.database.getNode(id: node.id)) }

                fixture.session.unifiedRedo(in: fixture.store)
                let restored = try XCTUnwrap(fixture.database.getExcerpt(id: excerpt.id))
                XCTAssertEqual(restored.textGeometryAnchor, anchor)
                XCTAssertEqual(restored.rects, rectangles)
                XCTAssertEqual(restored.linkedNodeID, persisted.linkedNodeID)
                if let node {
                    XCTAssertEqual(fixture.database.getNode(id: node.id)?.excerptID, excerpt.id)
                }
            }
        }
    }

    func testFocusedMergePreservesTextGeometryAnchorAndCardLinkAcrossUndoRedo() async throws {
        try await withWorkspace(studyMode: true) { fixture in
            fixture.store.focusedNodeID = fixture.card.id
            let anchor = sampleTextGeometryAnchor(sectionIndex: 2)
            let pending = PendingReaderSelection(
                sourceKind: .textSelection, documentID: fixture.document.id,
                pageIndex: 2, selectedText: "Merged anchored passage",
                pageRects: [
                    CodableRect(x: 0.2, y: 0.3, width: 0.45, height: 0.12, isNormalized: true)
                ],
                overlayAnchorRect: .zero, textGeometryAnchor: anchor
            )
            fixture.session.mergeSelectionIntoFocusedNode(
                selection: pending, colorIndex: 5, store: fixture.store
            )

            let mergedCard = try XCTUnwrap(fixture.database.getNode(id: fixture.card.id))
            let excerptID = try XCTUnwrap(mergedCard.mergedExcerptIDs.first {
                !fixture.card.mergedExcerptIDs.contains($0)
            })
            let persisted = try XCTUnwrap(fixture.database.getExcerpt(id: excerptID))
            let mergedBody = fixture.card.bodyText + "\n\n" + pending.selectedText
            XCTAssertEqual(persisted.textGeometryAnchor, anchor)
            XCTAssertEqual(persisted.rects, pending.pageRects)
            XCTAssertEqual(persisted.linkedNodeID, fixture.card.id)
            XCTAssertEqual(mergedCard.bodyText, mergedBody)

            fixture.session.unifiedUndo(in: fixture.store)
            XCTAssertNil(fixture.database.getExcerpt(id: excerptID))
            let undoneCard = try XCTUnwrap(fixture.database.getNode(id: fixture.card.id))
            XCTAssertEqual(undoneCard.bodyText, fixture.card.bodyText)
            XCTAssertEqual(undoneCard.mergedExcerptIDs, fixture.card.mergedExcerptIDs)

            fixture.session.unifiedRedo(in: fixture.store)
            let restored = try XCTUnwrap(fixture.database.getExcerpt(id: excerptID))
            let restoredCard = try XCTUnwrap(fixture.database.getNode(id: fixture.card.id))
            XCTAssertEqual(restored.textGeometryAnchor, anchor)
            XCTAssertEqual(restored.rects, pending.pageRects)
            XCTAssertEqual(restored.linkedNodeID, fixture.card.id)
            XCTAssertEqual(restoredCard.bodyText, mergedBody)
            XCTAssertEqual(restoredCard.mergedExcerptIDs, mergedCard.mergedExcerptIDs)
        }
    }

    /// Nontrivial synthetic metadata for persistence; no text projection is performed.
    private func sampleTextGeometryAnchor(sectionIndex: Int) -> ReaderTextGeometryAnchor {
        let topLeft = ReaderTextAnchorPoint(
            utf16Offset: 42, dxInLineHeights: -0.25, dyInLineHeights: -0.5
        )
        let topRight = ReaderTextAnchorPoint(
            utf16Offset: 42, dxInLineHeights: 2.5, dyInLineHeights: -0.5
        )
        let bottomRight = ReaderTextAnchorPoint(
            utf16Offset: 42, dxInLineHeights: 2.5, dyInLineHeights: 1.75
        )
        let bottomLeft = ReaderTextAnchorPoint(
            utf16Offset: 42, dxInLineHeights: -0.25, dyInLineHeights: 1.75
        )
        return ReaderTextGeometryAnchor(
            sectionIndex: sectionIndex, utf16Length: 256,
            sourceTextDigest: String(repeating: "a", count: 64),
            points: [topLeft, bottomRight],
            rectCorners: [[topLeft, topRight, bottomRight, bottomLeft]]
        )
    }

    private struct Fixture {
        let database: MarginDatabase
        let document: MarginDocument
        let study: StudySet
        let card: MindMapNode
        let store: MarginWorkspaceStore
        let session: ReaderAnnotationSessionController
    }

    private func withWorkspace(
        studyMode: Bool = false,
        _ body: (Fixture) throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-toc-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }

        let preferences = try ["excerpt.continuous", "excerpt.bind-ink-to-card"].map { key -> (String, Any?) in
            let storageKey = try MarginPreferenceCatalog.definition(for: key).storageKey
            return (storageKey, UserDefaults.standard.object(forKey: storageKey))
        }
        defer {
            for (key, previous) in preferences {
                if let previous { UserDefaults.standard.set(previous, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }

        NSApplication.shared.setActivationPolicy(.prohibited)
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(
            title: "Session source",
            filePath: directory.appendingPathComponent("source.tiff").path,
            format: .image, pageCount: 3
        )
        let study = StudySet(
            title: "Session study", documentIDs: [document.id], activeDocumentID: document.id
        )
        let card = MindMapNode(
            studySetID: study.id, title: "Existing card", bodyText: "Independent baseline"
        )
        try database.upsertDocument(document)
        try database.upsertStudySet(study)
        try database.upsertNode(card)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let session = ReaderAnnotationSessionController()
        session.continuousExcerptMode = false
        session.bindInkToFocusedCard = false
        if studyMode { store.openStudySet(study) }
        else { store.openDocument(document) }
        let fixture = Fixture(
            database: database, document: document, study: study, card: card,
            store: store, session: session
        )
        defer {
            MarginUndoManager.shared.clearHistory(forStudySetID: study.id)
            MarginUndoManager.shared.clearHistory(forDocumentID: document.id)
        }

        do {
            try body(fixture)
            try await store.flushPendingReaderProgress()
            try await store.flushPendingPreferences()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        } catch {
            try? await store.flushPendingReaderProgress()
            try? await store.flushPendingPreferences()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

    private func selection(
        documentID: String, text: String, pageIndex: Int = 0
    ) -> PendingReaderSelection {
        PendingReaderSelection(
            sourceKind: .textSelection, documentID: documentID,
            pageIndex: pageIndex, selectedText: text,
            pageRects: [CodableRect(x: 0.1, y: 0.2, width: 0.4, height: 0.1, isNormalized: true)],
            overlayAnchorRect: CGRect(x: 20, y: 30, width: 80, height: 20)
        )
    }

    private func annotation(in fixture: Fixture, pageIndex: Int) -> PageAnnotation {
        PageAnnotation(
            studySetID: fixture.study.id, documentID: fixture.document.id,
            pageIndex: pageIndex, kind: .inkPen,
            points: [CodablePoint(x: 0.1, y: 0.2), CodablePoint(x: 0.3, y: 0.4)],
            rect: CodableRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2, isNormalized: true),
            colorIndex: 2, lineWidth: 3, opacity: 0.8
        )
    }
}
