import XCTest
import CoreGraphics
@testable import MarginCore
import ReviewEngine

final class PDFExtendedNotePersistenceTests: XCTestCase {
    private var directory: URL!
    private var db: MarginDatabase!
    private var doc: MarginDocument!
    private var study: StudySet!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pdf = directory.appendingPathComponent("Source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        for _ in 0..<3 { context.beginPDFPage(nil); context.fill(box); context.endPDFPage() }
        context.closePDF()
        db = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        doc = MarginDocument(title: "Source", filePath: pdf.path, format: .pdf, pageCount: 3)
        study = StudySet(title: "Local study", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testScopedCASValidationAndPurge() throws {
        let raw = PDFExtendedNote(documentID: doc.id, pageIndex: 2, anchor: .init(x: 0.2, y: 0.78))
        let local = try db.savePDFExtendedNote(raw)
        XCTAssertEqual(local.revision, 1)
        XCTAssertThrowsError(try db.savePDFExtendedNote(raw))
        var scoped = PDFExtendedNote(documentID: doc.id, studySetID: study.id, pageIndex: 1, anchor: raw.anchor)
        scoped = try db.savePDFExtendedNote(scoped)
        var stale = scoped
        scoped.mode = .margin
        scoped = try db.savePDFExtendedNote(scoped)
        stale.mode = .collapsed
        XCTAssertThrowsError(try db.savePDFExtendedNote(stale))
        XCTAssertThrowsError(try db.deletePDFExtendedNote(stale))
        XCTAssertEqual(try db.listPDFExtendedNotes(documentID: doc.id), [local])
        XCTAssertEqual(try db.listPDFExtendedNotes(documentID: doc.id, studySetID: study.id), [scoped])
        var invalid = scoped
        invalid.anchor.x = .infinity
        XCTAssertThrowsError(try db.savePDFExtendedNote(invalid))
        invalid = scoped
        invalid.strokes = [.init(points: [.init(x: 2, y: -1)])]
        XCTAssertThrowsError(try db.savePDFExtendedNote(invalid))
        invalid = scoped
        invalid.studySetID = ""
        XCTAssertThrowsError(try db.savePDFExtendedNote(invalid))
        XCTAssertEqual(try db.pdfExtendedNote(id: scoped.id), scoped)
        try db.deleteStudySetPermanently(id: study.id)
        XCTAssertNil(try db.pdfExtendedNote(id: scoped.id))
        XCTAssertEqual(try db.pdfExtendedNote(id: local.id), local)
        try db.deleteDocumentPermanently(id: doc.id)
        XCTAssertNil(try db.pdfExtendedNote(id: local.id))
    }

    @MainActor
    func testGUIUndoAndRedoAnIsolatedNoteAndRejectAnExternalEdit() throws {
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(doc)
        let draft = PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.5, y: 0.8))
        var note = try store.savePDFExtendedNote(draft)
        note.mode = .margin
        note.strokes = [.init(points: [.init(x: 10, y: 15), .init(x: 50, y: 80)], colorIndex: 5, width: 3)]
        note = try store.savePDFExtendedNote(note)
        let extra = try db.savePDFExtendedNote(.init(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.5, y: 0.2)))
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertEqual(try db.pdfExtendedNote(id: note.id)?.mode, .embedded)
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertNil(try db.pdfExtendedNote(id: note.id))
        XCTAssertThrowsError(try db.savePDFExtendedNote(draft))
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        var current = try XCTUnwrap(db.pdfExtendedNote(id: note.id))
        XCTAssertEqual(current.strokes, note.strokes)
        XCTAssertEqual(store.pdfExtendedNotes.first(where: { $0.id == note.id })?.revision, current.revision)
        try store.deletePDFExtendedNote(current)
        XCTAssertNil(try db.pdfExtendedNote(id: current.id))
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        current = try XCTUnwrap(db.pdfExtendedNote(id: note.id))
        current.mode = .collapsed
        current = try db.savePDFExtendedNote(current)
        XCTAssertFalse(MarginUndoManager.shared.redo(in: store))
        XCTAssertEqual(try db.pdfExtendedNote(id: current.id), current)
        XCTAssertEqual(try db.pdfExtendedNote(id: extra.id), extra)
    }

    func testReorderTracksThePageOccurrenceAndProtectsItsRemoval() throws {
        let service = MarginVirtualPDFService(database: db)
        let pages = (0..<3).map { VirtualPDFPage(documentID: doc.id, pageIndex: $0) }
        let arranged = try service.create(title: "Virtual", pages: pages)
        let note = try db.savePDFExtendedNote(.init(documentID: arranged.id, pageIndex: 1, anchor: .init(x: 0.42, y: 0.68)))
        let moved = try service.replacePages([pages[2], pages[0], pages[1]], in: arranged)
        let relocated = try XCTUnwrap(db.pdfExtendedNote(id: note.id))
        XCTAssertEqual(relocated.pageIndex, 2)
        XCTAssertEqual(relocated.anchor, note.anchor)
        XCTAssertGreaterThan(relocated.revision, note.revision)
        XCTAssertThrowsError(try db.savePDFExtendedNote(note))
        XCTAssertThrowsError(try service.replacePages([pages[2], pages[0]], in: moved))
        XCTAssertEqual(try db.pdfExtendedNote(id: note.id), relocated)
    }

    func testPackageAndMergePreserveImagesAndSeparateOwners() throws {
        let bytes = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9WBPk4sAAAAASUVORK5CYII="))
        let original = directory.appendingPathComponent("figure.png")
        try bytes.write(to: original)
        let path = try PDFExtendedNote.importImage(at: original, into: db.mediaDirectoryURL)
        XCTAssertEqual(try PDFExtendedNote.importImage(at: original, into: db.mediaDirectoryURL), path)
        let note = try db.savePDFExtendedNote(.init(documentID: doc.id, studySetID: study.id, pageIndex: 0,
                    anchor: .init(x: 0.7, y: 0.5), mode: .collapsed,
                    blocks: [.init(kind: .image, content: "Diagram", imagePath: path, createdAt: Date(timeIntervalSince1970: 5.375))],
                    strokes: [.init(points: [.init(x: 4, y: 16)], colorIndex: 3, width: 2)]))
        let local = try db.savePDFExtendedNote(.init(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0, y: 1)))
        let clone = try MarginStudySetMergeService.merge(sourceStudySetIDs: [study.id], in: db).studySet
        let copied = try XCTUnwrap(db.listPDFExtendedNotes(studySetID: clone.id).first)
        XCTAssertNotEqual(copied.id, note.id)
        XCTAssertEqual(copied.blocks.first?.imagePath, path)
        XCTAssertEqual(copied.strokes.first?.points, note.strokes.first?.points)

        let url = directory.appendingPathComponent("study.marginpkg")
        var detached = try XCTUnwrap(db.getStudySet(id: study.id))
        detached.documentIDs = []
        detached.activeDocumentID = nil
        try db.upsertStudySet(detached)
        _ = try MarginPackageArchive.exportPackage(studySetID: study.id, database: db, to: url)
        _ = try MarginPackageArchive.importPackage(from: url, database: db, mediaDestinationDirectory: directory.appendingPathComponent("SameLibraryMedia"))
        XCTAssertEqual(try db.listPDFExtendedNotes(studySetID: study.id).map(\.id), [note.id])
        let other = try MarginDatabase(path: directory.appendingPathComponent("imported.sqlite").path)
        try other.upsertDocument(doc)
        var collision = note
        collision.studySetID = ""
        collision.revision = 0
        collision.mode = .margin
        _ = try other.savePDFExtendedNote(collision)
        let dest = directory.appendingPathComponent("RestoredMedia")
        for _ in 0..<2 { _ = try MarginPackageArchive.importPackage(from: url, database: other, mediaDestinationDirectory: dest) }
        let imported = try other.listPDFExtendedNotes(studySetID: study.id)
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(other.getStudySet(id: study.id)?.documentIDs, [])
        let restored = try XCTUnwrap(imported.first)
        XCTAssertNotEqual(restored.id, note.id)
        XCTAssertEqual(restored.mode, note.mode)
        XCTAssertEqual(restored.strokes, note.strokes)
        let asset = try XCTUnwrap(restored.blocks.first?.imagePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: asset)), bytes)
        XCTAssertFalse(asset == path)
        XCTAssertEqual(try other.pdfExtendedNote(id: collision.id)?.mode, .margin)
        XCTAssertNil(try other.pdfExtendedNote(id: local.id))
    }
}
