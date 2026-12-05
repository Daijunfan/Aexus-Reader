import CoreGraphics
import Foundation
import MarginCore
import PDFKit
import XCTest
import XmindCore

final class NotebookVersionStateTests: XCTestCase {
    @MainActor
    func testStudyRestoresExactAuthoredStateMediaWorkbookAndHistoryFences() throws {
        try library { db, dir, doc in
            let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            let study = store.createStudySet(title: "Versioned study", documentIDs: [doc.id])
            defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }
            let other = StudySet(title: "Other", documentIDs: [doc.id])
            try db.upsertStudySet(other)
            let owner = NotebookVersionOwner(kind: .study, id: study.id)
            let file = dir.appendingPathComponent("authored.png")
            let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aI20AAAAASUVORK5CYII=")!
            try pixels.write(to: file)
            let excerpt = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Version one",
                                  imagePath: file.path, rects: [.init(x: 0.1, y: 0.2, width: 0.2, height: 0.12, isNormalized: true)])
            try db.upsertExcerpt(excerpt)
            var node = MindMapNode(studySetID: study.id, title: "Original card", excerptID: excerpt.id,
                                   documentID: doc.id, pageIndex: 0, imagePath: file.path,
                                   comments: [.init(kind: .image, content: "Comment", imagePath: file.path)])
            try db.upsertNode(node)
            let annotation = PageAnnotation(studySetID: study.id, documentID: doc.id, pageIndex: 0, kind: .textbox, textContent: "Retained")
            try db.upsertAnnotation(annotation)
            var paper = try db.extendPDFExcerpt(excerpt, text: "Paper").note
            paper.blocks.append(.init(kind: .image, content: "Diagram", imagePath: file.path))
            paper = try db.savePDFExtendedNote(paper)
            let card = Flashcard(studySetID: study.id, deckName: "Reviews", sourceNodeID: node.id, sourceExcerptID: excerpt.id,
                                 documentID: doc.id, pageIndex: 0, frontTitle: "Prompt", frontPrompt: "What?", backContent: "Answer",
                                 imagePath: file.path, dueAt: Date(timeIntervalSince1970: 1_780_000_000))
            try db.upsertFlashcard(card)
            let log = ReviewLog(cardID: card.id, studySetID: study.id, rating: .good, stateBefore: .new,
                                stabilityBefore: 0, stabilityAfter: 3, difficultyBefore: 0, difficultyAfter: 5,
                                scheduledDays: 2, durationMs: 419, reviewedAt: Date(timeIntervalSince1970: 1_700_000_000))
            try db.insertReviewLog(log)
            let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Document private")
            let otherExcerpt = Excerpt(studySetID: other.id, documentID: doc.id, pageIndex: 0, text: "Other study")
            try db.upsertExcerpt(local); try db.upsertExcerpt(otherExcerpt)
            var imageTopic = Topic(title: "Rich native topic")
            imageTopic.image = pixels
            imageTopic.equation = "x^2"
            var body = Workbook(sheets: [.init(title: "First", root: imageTopic), .init(title: "Second")])
            body.sheets[0].theme = "Ocean"
            body.resources["resources/source.txt"] = Data("attachment".utf8)
            var revision = try XCTUnwrap(db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(body), expectedRevision: nil))
            let first = try db.captureNotebookState(for: owner)
            XCTAssertEqual(first.referencedDocumentIDs, [doc.id])
            XCTAssertGreaterThanOrEqual(first.assetFiles.count, 4)
            XCTAssertFalse(first.records.values.contains { String(data: $0, encoding: .utf8)?.contains(file.path) == true })
            var opened = doc
            opened.currentPage = 1; opened.readingProgress = 0.9; opened.lastOpenedAt = Date()
            try db.upsertDocument(opened)
            body.metadata["activeSheetId"] = .string(body.sheets[1].id.uuidString)
            revision = try XCTUnwrap(db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(body), expectedRevision: revision))
            XCTAssertEqual(try db.captureNotebookState(for: owner).records, first.records)

            let materialized = dir.appendingPathComponent("restored-media.png")
            try pixels.write(to: materialized)
            let portable = NotebookVersionSnapshot(owner: owner, title: first.title, records: first.records,
                                                  assetFiles: first.assetFiles.mapValues { _ in materialized })
            try FileManager.default.removeItem(at: file)
            node.title = "Later title"
            try db.upsertNode(node)
            body.sheets[0].root.title = "Later native change"
            let staleRevision = try XCTUnwrap(db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(body), expectedRevision: revision))
            let extra = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 1, text: "Remove on restore")
            try db.upsertExcerpt(extra)
            try db.deletePDFExtendedNote(paper)
            store.reloadAll()
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "Prior workspace edit")
            XCTAssertTrue(MarginUndoManager.shared.canUndo(in: store))
            let missing = NotebookVersionSnapshot(owner: owner, title: first.title, records: first.records, assetFiles: [:])
            XCTAssertThrowsError(try db.restoreNotebookState(missing))
            XCTAssertEqual(db.getNode(id: node.id)?.title, "Later title")
            XCTAssertNotNil(db.getExcerpt(id: extra.id))
            XCTAssertNil(db.notebookRestoreGeneration(for: owner))
            try db.restoreNotebookState(portable)

            XCTAssertNil(db.getExcerpt(id: extra.id))
            XCTAssertEqual(db.getNode(id: node.id)?.title, "Original card")
            XCTAssertEqual(db.getNode(id: node.id)?.comments.first?.imagePath, materialized.path)
            XCTAssertEqual(db.getFlashcard(id: card.id)?.imagePath, materialized.path)
            XCTAssertEqual(db.getFlashcard(id: card.id)?.dueAt, card.dueAt)
            XCTAssertEqual(db.listReviewLogs(studySetID: study.id).map(\.id), [log.id])
            XCTAssertEqual(try db.pdfExtendedNote(id: paper.id)?.blocks.last?.imagePath, materialized.path)
            XCTAssertEqual(db.getExcerpt(id: local.id)?.text, local.text)
            XCTAssertEqual(db.getExcerpt(id: otherExcerpt.id)?.text, otherExcerpt.text)
            XCTAssertEqual(db.getDocument(id: doc.id)?.currentPage, 1)
            XCTAssertEqual(db.getDocument(id: doc.id)?.readingProgress, 0.9)
            XCTAssertFalse(MarginUndoManager.shared.canUndo(in: store))
            XCTAssertFalse(MarginUndoManager.shared.undo(in: store))
            let restored = try StudyXmindMigration.decodeWorkbook(XCTUnwrap(db.studyMindMap(id: study.id)).payload)
            XCTAssertEqual(restored.sheets.map(\.id), body.sheets.map(\.id))
            XCTAssertEqual(restored.sheets[0].root.title, "Rich native topic")
            XCTAssertEqual(restored.sheets[0].root.image, pixels)
            XCTAssertEqual(restored.sheets[0].root.equation, "x^2")
            XCTAssertEqual(restored.resources, body.resources)
            XCTAssertEqual(restored.storedActiveSheetIndex, 1)
            XCTAssertNil(try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(body), expectedRevision: staleRevision))
            XCTAssertEqual(try db.captureNotebookState(for: owner).records, first.records)
            let fence = db.notebookRestoreGeneration(for: owner)
            try db.restoreNotebookState(portable)
            XCTAssertEqual(db.notebookRestoreGeneration(for: owner), fence)
        }
    }

    func testDocumentVersionMapsOldOccurrencesWithoutChangingOtherOwnersOrPhysicalOrder() throws {
        try library { db, _, source in
            let service = MarginVirtualPDFService(database: db)
            let pages = try service.pages(from: .init(documentID: source.id, firstPage: 0, lastPage: 1))
            var doc = try service.create(title: "Ordered", pages: pages)
            let owner = NotebookVersionOwner(kind: .document, id: doc.id)
            let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "On occurrence one",
                                rects: [.init(x: 0.1, y: 0.1, width: 0.4, height: 0.2, isNormalized: true)])
            try db.upsertExcerpt(local)
            let paper = try db.extendPDFExcerpt(local, text: "Versioned paper").note
            try db.upsertAnnotation(.init(studySetID: "", documentID: doc.id, pageIndex: 0, kind: .textbox, textContent: "Old text"))
            // Preserve duplicate legacy bookmarks and the single note for their page.
            doc.bookmarks = [0, 1, 0]
            doc.pdfReadingFolds = [.init(title: "Fold", bands: [.init(pageIndex: 0, from: 0.3, to: 0.4)])]
            try db.upsertDocument(doc)
            try db.setSettingChecked("Bookmark label", forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: 0))
            let study = StudySet(title: "Unaffected", documentIDs: [doc.id])
            try db.upsertStudySet(study)
            let other = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 1, text: "Private to study")
            try db.upsertExcerpt(other)
            let version = try db.captureNotebookState(for: owner)
            XCTAssertFalse(version.records.values.contains { String(data: $0, encoding: .utf8)?.contains(other.text) == true })
            let moved = try service.replacePages([pages[1], pages[0]], in: doc)
            let file = try Data(contentsOf: URL(fileURLWithPath: moved.filePath))
            var changed = try XCTUnwrap(db.getExcerpt(id: local.id))
            changed.text = "Later"
            try db.upsertExcerpt(changed)
            let extra = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Extra")
            try db.upsertExcerpt(extra)
            try db.restoreNotebookState(version)
            XCTAssertEqual(db.getExcerpt(id: local.id)?.text, local.text)
            XCTAssertEqual(db.getExcerpt(id: local.id)?.pageIndex, 1)
            XCTAssertNil(db.getExcerpt(id: extra.id))
            XCTAssertEqual(db.getExcerpt(id: other.id)?.text, other.text)
            XCTAssertEqual(try db.pdfExtendedNote(id: paper.id)?.pageIndex, 1)
            let intact = try XCTUnwrap(db.getDocument(id: doc.id))
            XCTAssertEqual(intact.virtualPDF?.pages.map(\.id), [pages[1].id, pages[0].id])
            XCTAssertEqual(intact.bookmarks, [1, 0, 1])
            XCTAssertEqual(intact.pdfReadingFolds?.first?.bands.first?.pageIndex, 1)
            XCTAssertEqual(db.getSetting(forKey: MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: 1)), "Bookmark label")
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: intact.filePath)), file)
        }
    }

    func testExternalMirroredEditAndMissingAssetsRollbackEntireRestore() throws {
        try library { db, _, source in
            let original = Excerpt(studySetID: "", documentID: source.id, pageIndex: 0, text: "Original",
                                   rects: [.init(x: 0.1, y: 0.1, width: 0.2, height: 0.2, isNormalized: true)])
            try db.upsertExcerpt(original)
            let service = MarginVirtualPDFService(database: db)
            let target = try service.create(title: "Alias", pages: service.pages(from: .init(documentID: source.id, firstPage: 0, kind: .selection)))
            let owner = NotebookVersionOwner(kind: .document, id: target.id)
            let snapshot = try db.captureNotebookState(for: owner)
            let localInk = PageAnnotation(studySetID: "", documentID: target.id, pageIndex: 0, kind: .inkPen)
            try db.upsertAnnotation(localInk)
            var changed = original
            changed.text = "Another notebook changed the canonical source"
            try db.upsertExcerpt(changed)
            XCTAssertThrowsError(try db.restoreNotebookState(snapshot))
            XCTAssertNotNil(db.getAnnotation(id: localInk.id))
            XCTAssertEqual(db.getExcerpt(id: original.id)?.text, changed.text)
            XCTAssertNil(db.notebookRestoreGeneration(for: owner))
            try db.upsertExcerpt(original)
            try db.restoreNotebookState(snapshot)
            XCTAssertNil(db.getAnnotation(id: localInk.id))
            let alias = try XCTUnwrap(db.listDocumentExcerpts(documentID: target.id).first)
            XCTAssertEqual(try db.virtualExcerptOrigin(for: alias.id)?.id, original.id)
            XCTAssertEqual(db.getExcerpt(id: original.id)?.text, original.text)
        }
    }

    func testMissingStudyRelinksRealOriginalAndWorkbookRevisionNeverRepeats() throws {
        try library { db, _, doc in
            let study = StudySet(title: "Recover study", documentIDs: [doc.id])
            try db.upsertStudySet(study)
            let owner = NotebookVersionOwner(kind: .study, id: study.id)
            let paper = try db.savePDFExtendedNote(.init(documentID: doc.id, studySetID: study.id, pageIndex: 0,
                                                         anchor: .init(x: 0.4, y: 0.7)))
            let snapshot = try db.captureNotebookState(for: owner)
            let live = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
            try db.restoreNotebookState(snapshot)
            XCTAssertNil(try db.studyMindMapRevision(id: study.id))
            let later = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
            XCTAssertGreaterThan(later.revision, live.revision)
            try db.deleteStudySetPermanently(id: study.id)
            try db.deleteDocumentPermanently(id: doc.id)
            try db.restoreNotebookState(snapshot)
            XCTAssertEqual(db.getStudySet(id: study.id)?.documentIDs, [doc.id])
            XCTAssertEqual(db.getDocument(id: doc.id)?.filePath, doc.filePath)
            XCTAssertGreaterThan(try XCTUnwrap(db.pdfExtendedNote(id: paper.id)).revision, paper.revision)
            XCTAssertThrowsError(try db.savePDFExtendedNote(paper))
            let reinstated = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
            XCTAssertGreaterThan(reinstated.revision, later.revision)
        }
    }

    private func library(_ run: (MarginDatabase, URL, MarginDocument) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("paper.pdf")
        var box = CGRect(x: 0, y: 0, width: 210, height: 305)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.stroke(CGRect(x: 20, y: 40, width: 90, height: 34))
            context.endPDFPage()
        }
        context.closePDF()
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Source", filePath: file.path, format: .pdf, pageCount: 2)
        try db.upsertDocument(doc)
        try run(db, folder, doc)
    }
}
