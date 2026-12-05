import CoreGraphics
import Foundation
import MarginCore
import ReviewEngine
import XCTest

final class NotebookVersionPackageTests: XCTestCase {
    private var root: URL!
    private var db: MarginDatabase!
    private var doc: MarginDocument!
    private var source: URL!
    private var study: StudySet!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        db = try library("source")
        source = root.appendingPathComponent("paper.pdf")
        var box = CGRect(x: 0, y: 0, width: 240, height: 360)
        let ctx = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &box, nil))
        for _ in 0..<2 { ctx.beginPDFPage(nil); ctx.fill(CGRect(x: 20, y: 40, width: 10, height: 15)); ctx.endPDFPage() }
        ctx.closePDF()
        doc = MarginDocument(title: "Paper", filePath: source.path, pageCount: 2)
        study = StudySet(title: "Study", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
    }

    override func tearDownWithError() throws {
        db = nil
        if let root { try fm.removeItem(at: root) }
    }

    private func library(_ folder: String) throws -> MarginDatabase {
        try MarginDatabase(path: root.appendingPathComponent(folder + "/library.sqlite").path)
    }

    private func export(_ owner: NotebookVersionOwner, _ name: String, _ options: MarginPackageExportOptions) throws -> URL {
        let url = root.appendingPathComponent(name)
        let report = try ExportCoordinator.exportWithReport(format: .marginPkg, studySetID: owner.id, destinationURL: url, database: db,
                                                           options: .init(packageOptions: options))
        return URL(fileURLWithPath: report.outputPath)
    }

    func testPortableDocumentRoundTripIncludesPaperMediaAndOnlyItsOwnHistory() throws {
        let owner = NotebookVersionOwner(kind: .document, id: doc.id)
        let store = NotebookVersionStore(database: db)
        let privateNote = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Private version")
        let inStudy = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 1, text: "Study only")
        try db.upsertExcerpt(privateNote); try db.upsertExcerpt(inStudy)
        let media = root.appendingPathComponent("chart.png")
        let pixels = Data([0, 21, 31, 124])
        try pixels.write(to: media)
        let paper = try db.savePDFExtendedNote(.init(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.2, y: 0.4),
                                                      blocks: [.init(kind: .image, content: "Diagram", imagePath: media.path)]))
        let version = try store.save(owner: owner, reason: .manual, label: "Old notes")
        _ = try store.save(owner: .init(kind: .study, id: study.id), reason: .manual)
        var edited = privateNote; edited.text = "Current document"; try db.upsertExcerpt(edited)
        let full = try export(owner, "document.marginpkg", .init(includeSourceDocuments: true))
        let directory = try export(owner, "folder.marginpkg", .init(includeSourceDocuments: true, exportAsDirectoryBundle: true))
        let json = try export(owner, "document.json", .init(includeSourceDocuments: true))
        let physical = try Data(contentsOf: source)
        try fm.removeItem(at: source); try fm.removeItem(at: media)

        for (n, url) in [full, directory, json].enumerated() {
            let target = try library("destination-\(n)")
            let history = NotebookVersionStore(database: target)
            for _ in 0..<2 {
                guard case .document(let imported) = try ExportCoordinator.importNotebookPackage(from: url, database: target) else {
                    return XCTFail("Expected a standalone document")
                }
                XCTAssertEqual(imported.id, owner.id)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: imported.filePath)), physical)
                XCTAssertEqual(try history.list().map(\.id), [version.id])
                XCTAssertEqual(target.getExcerpt(id: privateNote.id)?.text, edited.text)
                let path = try XCTUnwrap(target.pdfExtendedNote(id: paper.id)?.blocks.first?.imagePath)
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), pixels)
                XCTAssertNil(target.getExcerpt(id: inStudy.id)); XCTAssertTrue(target.listStudySets().isEmpty)
            }
            let preview = try history.preview(id: version.id)
            try history.restore(id: version.id, expectedCurrent: preview.currentDigest)
            XCTAssertEqual(target.getExcerpt(id: privateNote.id)?.text, privateNote.text)
        }
    }

    func testNotesOnlyRelinksRenamedContentAndProtectsDestinationNotebook() throws {
        let docOwner = NotebookVersionOwner(kind: .document, id: doc.id)
        let studyOwner = NotebookVersionOwner(kind: .study, id: study.id)
        let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 1, text: "Private")
        let other = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Shared in study")
        try db.upsertExcerpt(local); try db.upsertExcerpt(other)
        _ = try NotebookVersionStore(database: db).save(owner: docOwner, reason: .manual)
        let small = try export(docOwner, "notes.marginpkg", .init(exportAsDirectoryBundle: true))
        let studyPackage = try export(studyOwner, "study-notes.marginpkg", .init())
        XCTAssertFalse(fm.fileExists(atPath: small.appendingPathComponent("History/index.json").path))
        let copy = root.appendingPathComponent("renamed.pdf")
        try fm.moveItem(at: source, to: copy)
        let target = try library("other")
        XCTAssertThrowsError(try ExportCoordinator.importNotebookPackage(from: small, database: target))
        let alias = MarginDocument(title: "Different owner", filePath: copy.path, pageCount: 2, bookmarks: [1])
        try target.upsertDocument(alias)
        let sibling = Excerpt(studySetID: "", documentID: alias.id, pageIndex: 0, text: "Keep")
        try target.upsertExcerpt(sibling)
        _ = try ExportCoordinator.importNotebookPackage(from: small, database: target)
        let recovered = try XCTUnwrap(target.getDocument(id: doc.id))
        XCTAssertNotEqual(recovered.filePath, copy.path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: recovered.filePath)), try Data(contentsOf: copy))
        XCTAssertEqual(target.getExcerpt(id: local.id)?.text, "Private")
        XCTAssertNil(target.getExcerpt(id: other.id))
        XCTAssertTrue(try NotebookVersionStore(database: target).list().isEmpty)
        var marked = recovered; marked.bookmarks = [1]; marked.readingProgress = 0.75; try target.upsertDocument(marked)
        _ = try ExportCoordinator.importNotebookPackage(from: studyPackage, database: target)
        XCTAssertEqual(target.getExcerpt(id: other.id)?.text, other.text)
        XCTAssertEqual(target.getExcerpt(id: sibling.id)?.text, sibling.text)
        XCTAssertEqual(target.getDocument(id: alias.id)?.bookmarks, [1])
        XCTAssertEqual(target.getDocument(id: doc.id)?.bookmarks, [1])
        XCTAssertEqual(target.getDocument(id: doc.id)?.readingProgress, 0.75)
    }

    func testStudyHistoryIncludesHistoricalOnlySourceAndRollsBackOnCorruptObject() throws {
        let owner = NotebookVersionOwner(kind: .study, id: study.id)
        let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Keep private")
        try db.upsertExcerpt(local)
        let formerly = root.appendingPathComponent("historic.pdf")
        try fm.copyItem(at: source, to: formerly)
        let past = MarginDocument(title: "Historical document", filePath: formerly.path, pageCount: 2)
        try db.upsertDocument(past)
        study.documentIDs.append(past.id); try db.upsertStudySet(study)
        let history = NotebookVersionStore(database: db)
        let saved = try history.save(owner: owner, reason: .manual)
        study.documentIDs = [doc.id]; try db.upsertStudySet(study)
        try db.deleteDocumentPermanently(id: past.id)
        XCTAssertNil(db.getDocument(id: past.id))
        let directory = try export(owner, "study.marginpkg", .init(includeSourceDocuments: true, exportAsDirectoryBundle: true))
        let noHistory = try export(owner, "study-lite.marginpkg", .init(includeSourceDocuments: true, exportAsDirectoryBundle: true, includeVersionHistory: false))
        XCTAssertFalse(fm.fileExists(atPath: noHistory.appendingPathComponent("History/index.json").path))
        try fm.removeItem(at: source); try fm.removeItem(at: formerly)
        let target = try library("fresh")
        let versions = NotebookVersionStore(database: target)
        _ = try ExportCoordinator.importNotebookPackage(from: directory, database: target)
        XCTAssertEqual(target.getStudySet(id: study.id)?.documentIDs, [doc.id])
        XCTAssertNil(target.getExcerpt(id: local.id))
        XCTAssertEqual(try versions.list().map(\.id), [saved.id])
        let historicPath = try XCTUnwrap(target.getDocument(id: past.id)?.filePath)
        XCTAssertTrue(fm.fileExists(atPath: historicPath))
        try versions.restore(id: saved.id)
        XCTAssertEqual(target.getStudySet(id: study.id)?.documentIDs, [doc.id, past.id])

        let objects = directory.appendingPathComponent("History/Objects")
        let object = try XCTUnwrap(fm.contentsOfDirectory(at: objects, includingPropertiesForKeys: nil).first)
        try Data("corrupt".utf8).write(to: object)
        let before = try versions.list()
        XCTAssertThrowsError(try ExportCoordinator.importNotebookPackage(from: directory, database: target))
        XCTAssertEqual(try versions.list(), before)
        XCTAssertEqual(target.getStudySet(id: study.id)?.documentIDs, [doc.id, past.id])
    }

    func testPackagePublicationAndRestorePreserveUnrelatedFilesAndOuterRollback() throws {
        let owner = NotebookVersionOwner(kind: .document, id: doc.id)
        let path = root.appendingPathComponent("personal.marginpkg")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        for name in ["manifest.json", "document.json", "my-notes.txt"] {
            try Data("unrelated".utf8).write(to: path.appendingPathComponent(name))
        }
        XCTAssertThrowsError(try export(owner, "personal.marginpkg", .init(includeSourceDocuments: true, exportAsDirectoryBundle: true)))
        XCTAssertEqual(try String(contentsOf: path.appendingPathComponent("my-notes.txt"), encoding: .utf8), "unrelated")
        let original = try Data(contentsOf: source)
        XCTAssertThrowsError(try export(owner, "paper.pdf", .init(includeSourceDocuments: true)))
        XCTAssertThrowsError(try export(.init(kind: .study, id: study.id), "paper.pdf", .init(includeSourceDocuments: true)))
        XCTAssertEqual(try Data(contentsOf: source), original)
        let pkg = try export(owner, "restore.marginpkg", .init(includeSourceDocuments: true))
        let target = try library("rollback")
        enum Abort: Error { case test }
        XCTAssertThrowsError(try target.inTransaction {
            _ = try ExportCoordinator.importNotebookPackage(from: pkg, database: target)
            throw Abort.test
        })
        XCTAssertTrue(target.listDocuments().isEmpty)
        let media = target.managedDocumentsDirectory.appendingPathComponent("NotebookBackups")
        XCTAssertTrue((try? fm.contentsOfDirectory(atPath: media.path))?.isEmpty ?? true)
        _ = try ExportCoordinator.importNotebookPackage(from: pkg, database: target)
        let installed = try XCTUnwrap(target.getDocument(id: doc.id)).filePath
        let altered = Data("Changed since first import".utf8)
        try altered.write(to: URL(fileURLWithPath: installed))
        _ = try ExportCoordinator.importNotebookPackage(from: pkg, database: target)
        let repaired = try XCTUnwrap(target.getDocument(id: doc.id)).filePath
        XCTAssertNotEqual(installed, repaired)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: repaired)), original)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: installed)), altered)
    }
}
