import CoreGraphics
import Foundation
import MarginCore
import PDFKit
import XCTest

final class VirtualPDFRecoveryTests: XCTestCase {
    func testOldPageExplicitlyAdoptsLiveCaptureAndIndependentDataWithoutWritingPDFs() throws {
        try fixture { f in
            let scope = f.db
            let originalValue = try inputRecords(f, owner: "")
            let own = try scope.savePDFExtendedNote(.init(documentID: f.target.id, pageIndex: 1, anchor: .init(x: 0.2, y: 0.2),
                                                          blocks: [.init(content: "Written on the old virtual page")]))
            let ownMark = PageAnnotation(studySetID: "", documentID: f.target.id, pageIndex: 1, kind: .inkPen,
                                         points: [.init(x: 20, y: 9), .init(x: 22, y: 16)])
            try scope.upsertAnnotation(ownMark)
            let initialBytes = try [f.source.filePath, f.target.filePath, f.base.path].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
            let cacheContents = try FileManager.default.contentsOfDirectory(atPath: f.cache.path)
            XCTAssertEqual(try f.service.recoverableSourceNoteIDs(in: f.target), [f.a, f.b])
            XCTAssertTrue(scope.listDocumentExcerpts(documentID: f.target.id).isEmpty)
            let result = try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a], kind: .selection, rects: [f.region])
            XCTAssertEqual(result.filePath, f.target.filePath)
            XCTAssertEqual(result.virtualPDF?.pages.map(\.id), [f.baseID, f.a, f.b])
            XCTAssertEqual(result.virtualPDF?.pages.map { $0.recoveredSourceNotes == true }, [false, true, false])
            let mirror = try XCTUnwrap(scope.listDocumentExcerpts(documentID: result.id).first)
            let paper = try XCTUnwrap(scope.pdfExtendedNote(sourceExcerptID: mirror.id))
            XCTAssertEqual(mirror.pageIndex, 1)
            XCTAssertEqual(paper.blocks.first?.content, "Source paper")
            XCTAssertEqual(try scope.listPDFExtendedNotes(documentID: result.id, pageIndex: 1).count, 2)
            XCTAssertEqual(scope.getAnnotation(id: ownMark.id)?.points, ownMark.points)
            XCTAssertEqual(try scope.pdfExtendedNote(id: own.id)?.blocks.first?.content, "Written on the old virtual page")
            XCTAssertEqual(scope.listDocumentAnnotations(documentID: result.id, pageIndex: 1).count, 2)
            XCTAssertTrue(scope.listDocumentAnnotations(documentID: result.id, pageIndex: 2).isEmpty)
            XCTAssertEqual(try f.service.recoverableSourceNoteIDs(in: result), [f.b])

            var editedPaper = paper
            editedPaper.blocks[0].content = "My edited snapshot"
            _ = try scope.savePDFExtendedNote(editedPaper)
            var changed = originalValue
            changed.text = "Source changed after recovery"
            try scope.upsertExcerpt(changed)
            XCTAssertEqual(scope.getExcerpt(id: mirror.id)?.text, changed.text)
            let stable = try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a], kind: .selection, rects: [f.region])
            XCTAssertEqual(stable, scope.getDocument(id: f.target.id))
            XCTAssertEqual(try scope.pdfExtendedNote(id: paper.id)?.blocks.first?.content, "My edited snapshot")
            XCTAssertEqual(try scope.listPDFExtendedNotes(documentID: result.id).count, 2)
            XCTAssertThrowsError(try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a], kind: .contents))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.cache.path), cacheContents)
            XCTAssertEqual(try [f.source.filePath, result.filePath, f.base.path].map { try Data(contentsOf: URL(fileURLWithPath: $0)) }, initialBytes)
        }
    }

    func testRecoverOnlyMissingScopesAndDoNotRecreateDeletedDocumentFold() throws {
        try fixture { f in
            _ = try inputRecords(f, owner: "")
            let a = StudySet(title: "First", documentIDs: [f.source.id, f.target.id])
            let b = StudySet(title: "Second", documentIDs: [f.source.id, f.target.id])
            try f.db.upsertStudySet(a)
            try f.db.upsertStudySet(b)
            _ = try inputRecords(f, owner: a.id)
            _ = try inputRecords(f, owner: b.id)
            var current = try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a], kind: .selection)
            XCTAssertEqual(current.pdfReadingFolds?.count, 1)
            current.pdfReadingFolds = []
            try f.db.upsertDocument(current)
            XCTAssertTrue(try f.service.recoverableSourceNoteIDs(in: current, studySetID: a.id).contains(f.a))
            for owner in [a.id, b.id] {
                current = try f.service.recoverSourceNotes(in: current, occurrenceIDs: [f.a], kind: .selection, studySetID: owner)
                current = try f.service.recoverSourceNotes(in: current, occurrenceIDs: [f.a], kind: .selection, studySetID: owner)
                XCTAssertFalse(try f.service.recoverableSourceNoteIDs(in: current, studySetID: owner).contains(f.a))
                XCTAssertEqual(try f.db.listPDFExtendedNotes(documentID: f.target.id, studySetID: owner).count, 1)
                let scoped = f.db.listExcerpts(studySetID: owner, documentID: f.target.id)
                XCTAssertEqual(scoped.count, 1)
                XCTAssertEqual(try f.db.pdfExtendedNote(sourceExcerptID: XCTUnwrap(scoped.first?.id))?.studySetID, owner)
                XCTAssertEqual(f.db.listAnnotations(studySetID: owner, documentID: f.target.id).count, 1)
                XCTAssertEqual(f.db.listDocumentAnnotations(documentID: f.target.id).count, 1)
                XCTAssertEqual(try f.db.listPDFExtendedNotes(documentID: f.target.id).count, 1)
                XCTAssertTrue(current.pdfReadingFolds?.isEmpty ?? true)
            }
        }
    }

    func testMixedInvalidAndStaleRequestsRollBackAndNewPagesAreExcluded() throws {
        try fixture { f in
            _ = try inputRecords(f, owner: "")
            XCTAssertThrowsError(try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a, f.baseID]))
            XCTAssertThrowsError(try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a, UUID()]))
            XCTAssertTrue(f.db.listDocumentExcerpts(documentID: f.target.id).isEmpty)
            let prior = try XCTUnwrap(f.target.virtualPDF?.pages)
            let moved = try f.service.replacePages([prior[0], prior[2], prior[1]], in: f.target)
            XCTAssertTrue(moved.virtualPDF?.pages.allSatisfy { $0.sourceSelection == nil } == true)
            XCTAssertThrowsError(try f.service.recoverSourceNotes(in: f.target, occurrenceIDs: [f.a]))
            XCTAssertTrue(f.db.listDocumentExcerpts(documentID: moved.id).isEmpty)
            let recovered = try f.service.recoverSourceNotes(in: moved, occurrenceIDs: [f.a])
            XCTAssertEqual(f.db.listDocumentExcerpts(documentID: moved.id).map(\.pageIndex), [2])
            XCTAssertEqual(f.db.listDocumentAnnotations(documentID: moved.id).map(\.pageIndex), [2])
            XCTAssertTrue(try f.db.listPDFExtendedNotes(documentID: moved.id).isEmpty)
            XCTAssertTrue(recovered.pdfReadingFolds?.isEmpty ?? true)
            let newer = try f.service.create(title: "New link", pages: [.init(documentID: f.source.id, pageIndex: 0)])
            let newID = try XCTUnwrap(newer.virtualPDF?.pages.first?.id)
            XCTAssertTrue(try f.service.recoverableSourceNoteIDs(in: newer).isEmpty)
            XCTAssertThrowsError(try f.service.recoverSourceNotes(in: newer, occurrenceIDs: [newID]))
        }
    }

    private struct Fixture {
        let db: MarginDatabase
        let source, target: MarginDocument
        let base, cache: URL
        let baseID, a, b: UUID
        var service: MarginVirtualPDFService { .init(database: db) }
        let region = CodableRect(x: 0.1, y: 0.1, width: 0.35, height: 0.35, isNormalized: true)
    }

    private func inputRecords(_ f: Fixture, owner: String) throws -> Excerpt {
        let region = CodableRect(x: 0.2, y: 0.2, width: 0.1, height: 0.1, isNormalized: true)
        let e = Excerpt(studySetID: owner, documentID: f.source.id, pageIndex: 0, text: "Source", rects: [region])
        try f.db.upsertExcerpt(e)
        _ = try f.db.extendPDFExcerpt(e, text: "Source paper")
        try f.db.upsertAnnotation(.init(studySetID: owner, documentID: f.source.id, pageIndex: 0, kind: .rect, rect: region))
        if owner.isEmpty {
            var source = f.source
            source.pdfReadingFolds = [.init(title: "Remembered fold", bands: [.init(pageIndex: 0, from: 0.7, to: 0.8)])]
            try f.db.upsertDocument(source)
        }
        return e
    }

    private func fixture(_ test: (Fixture) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let base = folder.appendingPathComponent("target-original.pdf")
        let input = folder.appendingPathComponent("source-original.pdf")
        func makePDF(_ url: URL) throws {
            var box = CGRect(x: 0, y: 0, width: 200, height: 300)
            let c = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
            c.beginPDFPage(nil); c.stroke(CGRect(x: 40, y: 60, width: 70, height: 40)); c.endPDFPage(); c.closePDF()
        }
        try makePDF(input)
        try makePDF(base)
        let source = MarginDocument(title: "Source", filePath: input.path, format: .pdf)
        try db.upsertDocument(source)
        let targetID = UUID().uuidString, own = UUID(), a = UUID(), b = UUID()
        let directory = db.managedDocumentsDirectory.appendingPathComponent(targetID).appendingPathComponent("VirtualPDF")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = directory.appendingPathComponent("legacy.pdf")
        let assembly = try XCTUnwrap(PDFDocument(url: base))
        let sourcePDF = try XCTUnwrap(PDFDocument(url: input))
        for i in 1...2 { assembly.insert(try XCTUnwrap(sourcePDF.page(at: 0)?.copy() as? PDFPage), at: i) }
        XCTAssertTrue(assembly.write(to: cache))
        // This is the schema used before action provenance or subscriptions existed.
        let raw: [String: Any] = ["basePDFPath":base.path, "pages":[
            ["id":own.uuidString, "documentID":targetID, "pageIndex":0],
            ["id":a.uuidString, "documentID":source.id, "pageIndex":0],
            ["id":b.uuidString, "documentID":source.id, "pageIndex":0]
        ]]
        let layout = try JSONDecoder().decode(VirtualPDFLayout.self, from: JSONSerialization.data(withJSONObject: raw))
        var target = MarginDocument(id: targetID, title: "Old virtual", filePath: cache.path, format: .pdf, pageCount: 3)
        target.virtualPDF = layout
        try db.upsertDocument(target)
        try test(Fixture(db: db, source: source, target: target, base: base, cache: directory, baseID: own, a: a, b: b))
    }
}
