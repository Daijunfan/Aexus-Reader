import CoreGraphics
import Foundation
import PDFKit
import XCTest
import MarginCore
import MarginUI
import ReaderEngine
import ReviewEngine

final class AttachedNotebookTests: XCTestCase {
    @MainActor
    func testCreationNavigationInkAndPortableExport() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let source = try makePDF("Course", pageCount: 3, in: directory, database: database)
        let sourceURL = URL(fileURLWithPath: source.filePath)
        let original = try Data(contentsOf: sourceURL)
        let study = StudySet(title: "Attached", documentIDs: [source.id])
        try database.upsertStudySet(study)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }
        store.updateDocumentProgress(documentID: source.id, pageIndex: 2)
        let pair = try await LibraryBlankNotebookCreator.createAttached(source: source, studySetID: study.id, store: store)
        let notebook = try XCTUnwrap(database.getDocument(id: pair.notebookDocumentID))
        XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: notebook.filePath))?.pageCount, 3)
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
        store.showAttachedNotebook(pair)
        XCTAssertEqual(store.attachedNotebookComparison, pair)
        XCTAssertEqual(store.readerPageIndex(for: notebook.id), 2)
        store.recordReaderProgress(documentID: notebook.id, pageIndex: 1)
        XCTAssertEqual(store.activePageIndex, 1)
        store.updateDocumentProgress(documentID: notebook.id, pageIndex: 2)
        XCTAssertEqual(store.activePageIndex, 2)

        let rect = CodableRect(x: 0.2, y: 0.35, width: 0.3, height: 0.12, isNormalized: true)
        let ink = PageAnnotation(studySetID: study.id, documentID: notebook.id, pageIndex: 2, kind: .inkPen,
                                 points: [.init(x: 0.2, y: 0.35), .init(x: 0.5, y: 0.47)], rect: rect)
        ReaderAnnotationSessionController().recordAndPersistAnnotation(ink, store: store)
        let savedInk = try XCTUnwrap(database.getAnnotation(id: ink.id))
        XCTAssertEqual(savedInk.attachedNotebookAnchor, .init(source: source, pageIndex: 2))
        let excerpt = store.createExcerpt(documentID: notebook.id, pageIndex: 1, text: "Note",
                                          rects: [rect], autoAddNode: false).0
        XCTAssertEqual(excerpt.attachedNotebookAnchor, .init(source: source, pageIndex: 1))
        XCTAssertTrue(store.followAttachedNotebookSource(of: excerpt))
        XCTAssertEqual(store.latestPulseJump?.pageIndex, 1)
        XCTAssertTrue(store.followAttachedNotebookSource(of: savedInk))
        XCTAssertEqual(store.latestPulseJump?.highlightRect, rect)
        XCTAssertEqual(store.latestPulseJump?.pageIndex, 2)

        let output = directory.appendingPathComponent("annotated.pdf")
        try ExportCoordinator.exportWithReport(format: .annotatedPDF, studySetID: study.id,
                                               destinationURL: output, database: database,
                                               options: .init(documentID: notebook.id, pdfOptions: .init(includeMarginColumn: false)))
        XCTAssertEqual(PDFDocument(url: output)?.pageCount, 3)
        XCTAssertNotEqual(try Data(contentsOf: output), try Data(contentsOf: URL(fileURLWithPath: notebook.filePath)))

        let package = directory.appendingPathComponent("attached.marginpkg")
        try MarginPackageArchive.exportPackage(studySetID: study.id, database: database, to: package,
                                               options: .init(includeSourceDocuments: true))
        let separate = try MarginDatabase(path: directory.appendingPathComponent("portable/new.sqlite").path)
        let imported = try MarginPackageArchive.importPackage(from: package, database: separate)
        XCTAssertEqual(imported.attachedNotebook(forSource: source.id), pair)
        let reopened = MarginWorkspaceStore(database: separate, preferencePersistencePolicy: .synchronous)
        reopened.openStudySet(imported)
        XCTAssertTrue(reopened.followAttachedNotebookSource(of: try XCTUnwrap(separate.getAnnotation(id: ink.id))))
        XCTAssertEqual(reopened.activePageIndex, 2)
        XCTAssertEqual(reopened.secondaryReferenceDocumentID, notebook.id)
    }

    @MainActor
    func testExistingPairKeepsNotesAndResolvesReorderedSource() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let source = try makePDF("Source", pageCount: 4, in: directory, database: database)
        let notebook = try makePDF("Notebook", pageCount: 2, in: directory, database: database)
        let study = StudySet(title: "Paired", documentIDs: [source.id, notebook.id])
        try database.upsertStudySet(study)
        let priorInk = PageAnnotation(studySetID: study.id, documentID: notebook.id, pageIndex: 1, kind: .inkPen)
        try database.upsertAnnotation(priorInk)
        let pair = AttachedPDFNotebook(sourceDocumentID: source.id, notebookDocumentID: notebook.id, pageOffset: 1)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        store.secondaryReferenceDocumentID = notebook.id
        store.recordReaderProgress(documentID: notebook.id, pageIndex: 1)
        XCTAssertEqual(store.activePageIndex, 0)
        try database.bindAttachedNotebook(pair, studySetID: study.id)
        let savedInk = try XCTUnwrap(database.getAnnotation(id: priorInk.id))
        XCTAssertEqual(savedInk.attachedNotebookAnchor, .init(source: source, pageIndex: 2))
        store.reloadAll()
        store.showAttachedNotebook(pair)
        store.updateDocumentProgress(documentID: notebook.id, pageIndex: 0)
        XCTAssertEqual(store.activePageIndex, 1)
        store.updateDocumentProgress(documentID: source.id, pageIndex: 2)
        XCTAssertEqual(store.readerPageIndex(for: notebook.id), 1)

        let service = MarginVirtualPDFService(database: database)
        let extra = try service.pages(from: .init(documentID: notebook.id, firstPage: 0))
        let appended = try service.append(extra, to: try XCTUnwrap(database.getDocument(id: source.id)))
        let order = try XCTUnwrap(appended.virtualPDF?.pages)
        _ = try service.replacePages([order[2], order[0], order[1], order[3], order[4]], in: appended)
        store.reloadAll()
        XCTAssertTrue(store.followAttachedNotebookSource(of: savedInk))
        XCTAssertEqual(store.activePageIndex, 0)

        let copy = try MarginStudySetMergeService.merge(sourceStudySetIDs: [study.id], in: database).studySet
        XCTAssertEqual(copy.attachedNotebook(forNotebook: notebook.id), pair)
        XCTAssertThrowsError(try database.unbindAttachedNotebook(pair, studySetID: study.id, trashNotebook: true))
        try database.unbindAttachedNotebook(pair, studySetID: study.id, trashNotebook: false)
        XCTAssertEqual(database.getStudySet(id: study.id)?.documentIDs, [source.id, notebook.id])
        XCTAssertNil(database.getStudySet(id: study.id)?.attachedNotebooks)
        XCTAssertNotNil(database.getAnnotation(id: priorInk.id))
        store.reloadAll()
        XCTAssertFalse(store.followAttachedNotebookSource(of: savedInk))
        XCTAssertEqual(database.getStudySet(id: copy.id)?.attachedNotebooks, [pair])
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makePDF(_ title: String, pageCount: Int, in directory: URL, database: MarginDatabase) throws -> MarginDocument {
        let url = directory.appendingPathComponent(title).appendingPathExtension("pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(red: 0.2, green: 0.3, blue: 0.6, alpha: 1)
            context.fill(CGRect(x: 60, y: 50 + page * 100, width: 200, height: 30))
            context.endPDFPage()
        }
        context.closePDF()
        let document = MarginDocument(title: title, filePath: url.path, pageCount: pageCount)
        try database.upsertDocument(document)
        return document
    }
}
