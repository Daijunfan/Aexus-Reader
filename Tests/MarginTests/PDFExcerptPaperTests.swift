import Foundation
import MarginCore
import PDFKit
import ReviewEngine
import XCTest
import XmindCore

final class PDFExcerptPaperTests: XCTestCase {
    @MainActor
    func testDeletingExcerptRestoresOnlyItsPaperAndRefusesExternalChangesInBothScopes() throws {
        for inStudy in [false, true] {
            let db = try MarginDatabase(path: ":memory:")
            let (doc, url) = try pdf(in: db, rotation: 0)
            defer { try? FileManager.default.removeItem(at: url) }
            let study = StudySet(title: "Undo scope", documentIDs: [doc.id])
            try db.upsertStudySet(study)
            let owner = inStudy ? study.id : ""
            let source = Excerpt(studySetID: owner, documentID: doc.id, pageIndex: 0, text: "Saved source")
            try db.upsertExcerpt(source)
            let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
            if inStudy { store.openStudySet(study) } else { store.openDocument(doc) }
            let original = try store.extendPDFExcerpt(source, text: "Keep my text", anchor: .init(x: 0.4, y: 0.6))
            var edited = original
            edited.mode = .margin
            edited.strokes = [.init(points: [.init(x: 8, y: 15), .init(x: 33, y: 48)])]
            let paper = try store.savePDFExtendedNote(edited)
            XCTAssertTrue(try store.deleteReaderExcerpt(id: source.id))
            XCTAssertNil(try db.pdfExtendedNote(id: paper.id)?.sourceExcerptID)

            let other = Excerpt(studySetID: owner, documentID: doc.id, pageIndex: 0, text: "Independent source")
            try db.upsertExcerpt(other)
            let otherPaper = try db.extendPDFExcerpt(other, text: "Independent paper", anchor: .init(x: 0.1, y: 0.9)).note
            let undo = MarginUndoManager.shared
            XCTAssertTrue(undo.undo(in: store))
            let restored = try XCTUnwrap(db.pdfExtendedNote(sourceExcerptID: source.id))
            XCTAssertEqual(restored.id, paper.id)
            XCTAssertEqual(restored.strokes, paper.strokes)
            XCTAssertEqual(restored.mode, .margin)
            XCTAssertTrue(undo.undo(in: store))
            XCTAssertEqual(try db.pdfExtendedNote(id: paper.id)?.mode, original.mode)
            XCTAssertTrue(undo.redo(in: store))
            XCTAssertTrue(undo.redo(in: store))
            XCTAssertNil(db.getExcerpt(id: source.id))
            XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: other.id)?.id, otherPaper.id)
            XCTAssertEqual(db.getExcerpt(id: other.id)?.text, other.text)

            var external = try XCTUnwrap(db.pdfExtendedNote(id: paper.id))
            external.blocks.append(.init(content: "Edited after detachment"))
            let changed = try db.savePDFExtendedNote(external)
            let action = undo.latestUndoActionName(in: store)
            XCTAssertFalse(undo.undo(in: store))
            XCTAssertNil(db.getExcerpt(id: source.id))
            XCTAssertEqual(try db.pdfExtendedNote(id: changed.id)?.revision, changed.revision)
            XCTAssertEqual(try db.pdfExtendedNote(id: changed.id)?.blocks.last?.content, "Edited after detachment")
            XCTAssertEqual(undo.latestUndoActionName(in: store), action)
        }
    }

    func testCreateOncePerExcerptChecksOwnerRevisionAndDetachesWithoutMovingPaper() throws {
        let db = try MarginDatabase(path: ":memory:")
        let (doc, url) = try pdf(in: db, rotation: 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let set = StudySet(title: "Study", documentIDs: [doc.id])
        try db.upsertStudySet(set)
        let rects = [CodableRect(x: 0.3, y: 0.66, width: 0.3, height: 0.05, isNormalized: true),
                     CodableRect(x: 0.1, y: 0.53, width: 0.4, height: 0.04, isNormalized: true)]
        let source = Excerpt(studySetID: set.id, documentID: doc.id, pageIndex: 0, text: "Two lines", rects: rects)
        try db.upsertExcerpt(source)
        let added = try db.extendPDFExcerpt(source, mode: .margin, text: "Preserve these comments", expectedRevision: 0)
        XCTAssertNotNil(added.undo)
        XCTAssertEqual(added.note.sourceExcerptID, source.id)
        XCTAssertEqual(added.note.anchor.y, 0.53, accuracy: 0.0001)
        XCTAssertEqual(added.note.anchor.x, 0.3, accuracy: 0.0001)
        let again = try db.extendPDFExcerpt(source, mode: .embedded, text: "Do not overwrite")
        XCTAssertNil(again.undo)
        XCTAssertEqual(added.note, again.note)
        XCTAssertThrowsError(try db.extendPDFExcerpt(source, expectedRevision: 0))
        var forged = source
        forged.studySetID = ""
        XCTAssertThrowsError(try db.extendPDFExcerpt(forged))
        var duplicate = added.note
        duplicate.id = UUID().uuidString
        duplicate.revision = 0
        XCTAssertThrowsError(try db.savePDFExtendedNote(duplicate))
        var wrongOwner = added.note
        wrongOwner.studySetID = ""
        XCTAssertThrowsError(try db.savePDFExtendedNote(wrongOwner))
        XCTAssertTrue(db.listNodes(studySetID: set.id).isEmpty)
        try db.deleteExcerpt(id: source.id)
        let detached = try XCTUnwrap(db.pdfExtendedNote(id: added.note.id))
        XCTAssertNil(detached.sourceExcerptID)
        XCTAssertEqual(detached.blocks, added.note.blocks)
        XCTAssertEqual(detached.anchor, added.note.anchor)
        XCTAssertEqual(detached.mode, .margin)
        XCTAssertEqual(detached.revision, added.note.revision + 1)
        XCTAssertThrowsError(try db.extendPDFExcerpt(source))
        let earlier = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(detached)) as? [String: Any])
        XCTAssertNil(earlier["sourceExcerptID"])
        _ = try JSONDecoder().decode(PDFExtendedNote.self, from: JSONSerialization.data(withJSONObject: earlier))
    }

    func testCloneRemapsSourceAndPackageImportLooksUpRestoredExcerpts() throws {
        let db = try MarginDatabase(path: ":memory:")
        let (doc, pdfURL) = try pdf(in: db, rotation: 0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: pdfURL) }
        let source = StudySet(title: "Source study", documentIDs: [doc.id])
        try db.upsertStudySet(source)
        let excerpt = Excerpt(studySetID: source.id, documentID: doc.id, pageIndex: 0, text: "First",
                              rects: [.init(x: 15, y: 35, width: 70, height: 25)])
        try db.upsertExcerpt(excerpt)
        let note = try db.extendPDFExcerpt(excerpt, text: "Note").note
        let clone = try MarginStudySetMergeService.merge(sourceStudySetIDs: [source.id], title: "Copy", in: db).studySet
        let copied = try XCTUnwrap(db.listPDFExtendedNotes(studySetID: clone.id).first)
        let copiedSource = try XCTUnwrap(db.getExcerpt(id: XCTUnwrap(copied.sourceExcerptID)))
        XCTAssertNotEqual(copiedSource.id, excerpt.id)
        XCTAssertEqual(copiedSource.studySetID, clone.id)
        XCTAssertEqual(try db.extendPDFExcerpt(copiedSource).note.id, copied.id)
        let archive = folder.appendingPathComponent("capture.marginpkg")
        try MarginPackageArchive.exportPackage(studySetID: source.id, database: db, to: archive)
        let other = try MarginDatabase(path: folder.appendingPathComponent("other.sqlite").path)
        for _ in 0..<2 {
            try MarginPackageArchive.importPackage(from: archive, database: other, mediaDestinationDirectory: folder.appendingPathComponent("restored"))
        }
        XCTAssertEqual(try other.pdfExtendedNote(sourceExcerptID: excerpt.id)?.id, note.id)
        XCTAssertEqual(try other.listPDFExtendedNotes(studySetID: source.id).count, 1)
    }

    func testRotatedRectangleAndArchiveReuseOrPreserveConflictingPapers() throws {
        let db = try MarginDatabase(path: ":memory:")
        let (doc, url) = try pdf(in: db, rotation: 90)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, kind: .rectImage, text: "",
                             rects: [.init(x: 25, y: 50, width: 50, height: 20)])
        try db.upsertExcerpt(source)
        let original = try db.extendPDFExcerpt(source, text: "Live").note
        XCTAssertEqual(original.anchor.x, 75.0 / 200, accuracy: 0.0001)
        XCTAssertEqual(original.anchor.y, 60.0 / 300, accuracy: 0.0001)
        try db.importArchivedPDFExtendedNote(original)
        var imported = original
        imported.blocks = [.init(content: "Archive variant")]
        try db.importArchivedPDFExtendedNote(imported)
        let firstImport = try db.listPDFExtendedNotes(documentID: doc.id)
        try db.importArchivedPDFExtendedNote(imported)
        let notes = try db.listPDFExtendedNotes(documentID: doc.id)
        XCTAssertEqual(notes, firstImport)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes.filter { $0.sourceExcerptID == source.id }.map(\.id), [original.id])
        let block = try XCTUnwrap(notes.first { $0.sourceExcerptID == nil }?.blocks.first)
        XCTAssertEqual(block.id, imported.blocks[0].id)
        XCTAssertEqual(block.content, imported.blocks[0].content)
        XCTAssertEqual(block.createdAt.timeIntervalSince1970, imported.blocks[0].createdAt.timeIntervalSince1970, accuracy: 0.000001)
    }

    @MainActor
    func testDocumentCaptureRollsBackAndStudyUndoOnlyTouchesItsOwnNativeTopic() throws {
        let db = try MarginDatabase(path: ":memory:")
        let (doc, url) = try pdf(in: db, rotation: 0)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(doc)
        defer { MarginUndoManager.shared.clearHistory(forDocumentID: doc.id) }
        let rects = [CodableRect(x: 0.1, y: 0.4, width: 0.3, height: 0.12, isNormalized: true)]
        let local = try store.extendPDFSelection(documentID: doc.id, pageIndex: 0, kind: .text, text: "Local", rects: rects)
        XCTAssertEqual(local.note.studySetID, "")
        XCTAssertNil(local.excerpt.linkedNodeID)
        XCTAssertTrue(db.listStudySets().isEmpty)
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertNil(db.getExcerpt(id: local.excerpt.id))
        XCTAssertNil(try db.pdfExtendedNote(id: local.note.id))
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: local.excerpt.id)?.id, local.note.id)

        let study = store.createStudySet(title: "Native", documentIDs: [doc.id])
        defer { MarginUndoManager.shared.clearHistory(forStudySetID: study.id) }
        store.updateActiveStudySet { $0.autoAddToMindMap = true }
        XCTAssertThrowsError(try store.extendPDFSelection(documentID: doc.id, pageIndex: 0, kind: .text,
                                                          text: "No matching geometry", rects: []))
        XCTAssertTrue(db.listExcerpts(studySetID: study.id).isEmpty)
        XCTAssertTrue(try db.listPDFExtendedNotes(studySetID: study.id).isEmpty)
        let added = try store.extendPDFSelection(documentID: doc.id, pageIndex: 0, kind: .text,
                                                 text: "Selected phrase", rects: rects)
        XCTAssertEqual(try store.extendPDFExcerpt(added.excerpt).id, added.note.id)
        func readMap() throws -> (workbook: Workbook, revision: Int) {
            try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
        }
        var snapshot = try readMap()
        let foreign = Topic(title: "Independent change")
        snapshot.workbook.sheets[0].root.children.append(foreign)
        try StudyXmindMigration.saveCommandWorkbook(snapshot.workbook, studyID: study.id, expectedRevision: snapshot.revision, database: db)
        func related(_ book: Workbook) -> [Topic] {
            book.sheets.flatMap(\.allTopics).filter { StudyXmindMigration.excerptIDs(for: $0).contains(added.excerpt.id) }
        }
        XCTAssertEqual(related(try readMap().workbook).count, 1)
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertNil(db.getExcerpt(id: added.excerpt.id))
        XCTAssertNil(try db.pdfExtendedNote(id: added.note.id))
        XCTAssertNil(db.getNode(id: try XCTUnwrap(added.excerpt.linkedNodeID)))
        snapshot = try readMap()
        XCTAssertTrue(related(snapshot.workbook).isEmpty)
        XCTAssertNotNil(snapshot.workbook.sheets[0].find(foreign.id))
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: added.excerpt.id)?.id, added.note.id)
        snapshot = try readMap()
        let topics = related(snapshot.workbook)
        XCTAssertEqual(topics.count, 1)
        let editedID = try XCTUnwrap(topics.first?.id)
        snapshot.workbook.sheets[0].update(editedID) { $0.title = "Another editor modified the capture" }
        try StudyXmindMigration.saveCommandWorkbook(snapshot.workbook, studyID: study.id,
                                                    expectedRevision: snapshot.revision, database: db)
        XCTAssertFalse(MarginUndoManager.shared.undo(in: store))
        XCTAssertNotNil(db.getExcerpt(id: added.excerpt.id))
        XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: added.excerpt.id)?.id, added.note.id)
        XCTAssertEqual(related(try readMap().workbook).first?.title, "Another editor modified the capture")
    }

    private func pdf(in db: MarginDatabase, rotation: Int) throws -> (MarginDocument, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 300)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 25, y: 50, width: 50, height: 20))
        context.endPDFPage()
        context.closePDF()
        if rotation != 0 {
            let src = try XCTUnwrap(PDFDocument(url: url)?.dataRepresentation())
            let pdf = try XCTUnwrap(PDFDocument(data: src))
            pdf.page(at: 0)?.rotation = rotation
            XCTAssertTrue(pdf.write(to: url))
        }
        let doc = MarginDocument(title: "Original", filePath: url.path, format: .pdf)
        try db.upsertDocument(doc)
        return (doc, url)
    }
}
