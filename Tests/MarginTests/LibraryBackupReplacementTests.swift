import CoreGraphics
import Foundation
@testable import MarginCore
import ReviewEngine
import XCTest
import XmindCore

final class LibraryBackupReplacementTests: XCTestCase {
    private var root: URL!
    private var database: MarginDatabase!
    private var document: MarginDocument!
    private var study: StudySet!
    private var pdf: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        database = try MarginDatabase(path: root.appendingPathComponent("active/library.sqlite").path)
        pdf = root.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 240, height: 300)
        let ctx = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil); ctx.fill(CGRect(x: 5, y: 5, width: 20, height: 20)); ctx.endPDFPage(); ctx.closePDF()
        document = MarginDocument(title: "Fixture", filePath: pdf.path)
        study = StudySet(title: "Study", documentIDs: [document.id])
        try database.upsertDocument(document); try database.upsertStudySet(study)
    }
    override func tearDownWithError() throws {
        database = nil
        if let root { try fm.removeItem(at: root) }
    }

    func testActiveConnectionSurvivesReplacementAndPreviousStateCanBeReopened() throws {
        let owner = NotebookVersionOwner(kind: .study, id: study.id)
        let old = Excerpt(studySetID: study.id, documentID: document.id, pageIndex: 0, text: "In backup")
        try database.upsertExcerpt(old)
        let media = database.mediaDirectoryURL.appendingPathComponent("figure.png")
        let pixels = Data([0,10,55,255]); try pixels.write(to: media)
        var paper = try database.savePDFExtendedNote(.init(documentID: document.id, studySetID: study.id, pageIndex: 0,
                     anchor: .init(x: 0.5,y: 0.5), blocks: [.init(kind: .image, content: "Archived drawing", imagePath: media.path)]))
        let book = Workbook(sheets: [.init(title: "Archive", root: .init(title: "Original map"))])
        let rev = try XCTUnwrap(database.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil))
        let version = try NotebookVersionStore(database: database).save(owner: owner, label: "Version in archive")
        let pack = root.appendingPathComponent("all.aexusbackup")
        _ = try MarginLibraryArchive.export(database: database, mode: .full, to: pack)

        paper.blocks[0].content = "New live drawing"; paper = try database.savePDFExtendedNote(paper)
        let newer = Workbook(sheets: [.init(title: "Edited", root: .init(title: "New map"))])
        let lateRevision = try XCTUnwrap(database.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(newer), expectedRevision: rev))
        let late = Excerpt(studySetID: study.id, documentID: document.id, pageIndex: 0, text: "After backup")
        try database.upsertExcerpt(late)
        let extraDoc = MarginDocument(title: "Created after backup", filePath: pdf.path)
        try database.upsertDocument(extraDoc)
        let extra = StudySet(title: "Only in former library", documentIDs: [extraDoc.id])
        try database.upsertStudySet(extra)
        let newerPaper = try database.savePDFExtendedNote(.init(documentID: extraDoc.id, studySetID: extra.id, pageIndex: 0,
                                                                 anchor: .init(x: 0.3, y: 0.3)))
        let observer = try MarginDatabase(path: database.databasePath)
        let result = try MarginLibraryArchive.replaceCurrent(from: pack, database: database)
        XCTAssertEqual(result.databasePath, database.databasePath)
        XCTAssertEqual(result.archive.libraryPath, database.databasePath)
        for db in [database!, observer] {
            XCTAssertNil(db.getStudySet(id: extra.id)); XCTAssertNil(db.getExcerpt(id: late.id))
            XCTAssertEqual(db.getExcerpt(id: old.id)?.text, old.text)
            let restored = try XCTUnwrap(db.pdfExtendedNote(id: paper.id))
            XCTAssertEqual(restored.blocks.first?.content, "Archived drawing")
            XCTAssertGreaterThan(restored.revision, paper.revision)
            let image = try XCTUnwrap(restored.blocks.first?.imagePath)
            XCTAssertNotEqual(image, media.path)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: image)), pixels)
            XCTAssertGreaterThan(try XCTUnwrap(db.studyMindMap(id: study.id)).revision, lateRevision)
            XCTAssertEqual(try NotebookVersionStore(database: db).list().map(\.id), [version.id])
        }
        XCTAssertTrue(try database.queryTextRows("SELECT id FROM pdf_extended_notes WHERE id=?", [newerPaper.id]).isEmpty)
        XCTAssertNil(database.getDocument(id: extraDoc.id))
        XCTAssertNil(try database.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(newer), expectedRevision: lateRevision))
        XCTAssertThrowsError(try database.savePDFExtendedNote(paper))
        let previous = try MarginDatabase(path: result.previousDatabasePath)
        XCTAssertEqual(previous.getExcerpt(id: late.id)?.text, late.text)
        XCTAssertNotNil(try previous.pdfExtendedNote(id: newerPaper.id))
        XCTAssertEqual(previous.getStudySet(id: extra.id)?.title, extra.title)
        XCTAssertEqual(try previous.pdfExtendedNote(id: paper.id)?.blocks.first?.content, "New live drawing")
        XCTAssertEqual(try Data(contentsOf: media), pixels)
        let after = try database.studyMindMap(id: study.id)
        let recovered = try StudyXmindMigration.decodeWorkbook(XCTUnwrap(after).payload)
        XCTAssertEqual(recovered.sheets.first?.root.title, "Original map")
        // Edits after replacement do not reach the saved previous SQLite image.
        try database.setSettingChecked("active", forKey: "test.currentOnly")
        XCTAssertNil(previous.getSetting(forKey: "test.currentOnly"))
    }

    func testConcurrentCommitAfterReviewBlocksReplacementAndRemovesUnpublishedRecovery() throws {
        let pack = root.appendingPathComponent("all.aexusbackup")
        _ = try MarginLibraryArchive.export(database: database, mode: .full, to: pack)
        let clone = root.appendingPathComponent("prepared")
        _ = try MarginLibraryArchive.restoreNew(from: pack, to: clone)
        let operation = try MarginLibraryReplacement(database: database)
        let other = try MarginDatabase(path: database.databasePath)
        try other.setSettingChecked("keep", forKey: "new-while-restoring")
        let recovery = URL(fileURLWithPath: database.databasePath).deletingLastPathComponent().appendingPathComponent("previous.sqlite")
        XCTAssertThrowsError(try operation.commit(verifiedDatabase: clone.appendingPathComponent("library.sqlite"), previousDatabase: recovery))
        XCTAssertFalse(fm.fileExists(atPath: recovery.path))
        XCTAssertEqual(database.getSetting(forKey: "new-while-restoring"),"keep")
    }
}
