import CoreGraphics
import Foundation
import MarginCore
import ReviewEngine
import XCTest
import XmindCore

final class LibraryBackupMergeTests: XCTestCase {
    func testSelfMergeTwicePreservesBothGraphsNativeLinksAndIndependentHistory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let database = try MarginDatabase(path: root.appendingPathComponent("active/library.sqlite").path)
        let pdf = root.appendingPathComponent("original.pdf")
        var box = CGRect(x: 0,y: 0,width: 230,height: 300)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil); context.stroke(box.insetBy(dx: 8,dy: 8)); context.endPDFPage(); context.closePDF()
        let folder = CategoryFolder(name: "Course")
        let subfolder = CategoryFolder(name: "Handouts", parentID: folder.id)
        try database.upsertFolder(folder); try database.upsertFolder(subfolder)
        let doc = MarginDocument(title: "Study packet", filePath: pdf.path, folderID: subfolder.id, bookmarks: [0])
        try database.upsertDocument(doc)
        let study = StudySet(title: "Course notes", documentIDs: [doc.id], folderID: folder.id)
        try database.upsertStudySet(study)
        _ = try MarginLibraryCategoryCatalog.create(name: "Science", in: database)
        _ = try MarginLibraryCategoryCatalog.create(name: "Unassigned", parent: "Science", in: database)
        var studyExcerpt = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 0, text: "Historical worksheet")
        let local = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: study.id)
        let node = MindMapNode(studySetID: study.id, title: "Original map topic", excerptID: studyExcerpt.id, documentID: doc.id)
        studyExcerpt.linkedNodeID = node.id
        try database.upsertNode(node); try database.upsertExcerpt(studyExcerpt); try database.upsertExcerpt(local)
        let initialBook = try StudyXmindMigration.openWorkbook(studyID: study.id, database: database)
        XCTAssertTrue(initialBook.workbook.sheets.flatMap(\.allTopics).contains(where: { StudyXmindMigration.excerptIDs(for: $0).contains(studyExcerpt.id) }))
        let hist = NotebookVersionStore(database: database)
        let oldVersion = try hist.save(owner: .init(kind: .study,id: study.id), label: "Original title")
        let docVersion = try hist.save(owner: .init(kind: .document,id: doc.id), label: "Document notes")
        studyExcerpt.text = "Current worksheet"; try database.upsertExcerpt(studyExcerpt)
        let card = Flashcard(studySetID: study.id, deckName: "Cards", sourceNodeID: node.id, sourceExcerptID: studyExcerpt.id,
                             documentID: doc.id, pageIndex: 0, frontTitle: "Facts", frontPrompt: "Question", backContent: doc.id)
        try database.upsertFlashcard(card)
        let archive = root.appendingPathComponent("whole.aexusbackup")
        let package = try MarginLibraryArchive.export(database: database, mode: .full, to: archive)
        try database.setSettingChecked("destination", forKey: "merge.my.destination.preference")
        var copies = Set<String>()
        for _ in 0..<2 {
            let merged = try MarginLibraryArchive.merge(from: archive, into: database, expectedPackageDigest: package.packageDigest)
            let newStudy = try XCTUnwrap(merged.studyIDs[study.id]), newDoc = try XCTUnwrap(merged.documentIDs[doc.id])
            XCTAssertTrue(copies.insert(newStudy).inserted); XCTAssertNotEqual(newStudy,study.id); XCTAssertNotEqual(newDoc,doc.id)
            XCTAssertEqual(database.getStudySet(id: newStudy)?.documentIDs,[newDoc])
            XCTAssertEqual(database.getStudySet(id: newStudy)?.folderID, merged.folderIDs[folder.id])
            let restoredDoc = try XCTUnwrap(database.getDocument(id: newDoc))
            XCTAssertEqual(restoredDoc.folderID, merged.folderIDs[subfolder.id]); XCTAssertEqual(restoredDoc.bookmarks,[0])
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restoredDoc.filePath)),try Data(contentsOf: pdf))
            let docNotes = database.listDocumentExcerpts(documentID: newDoc)
            XCTAssertEqual(docNotes.map(\.text),[study.id]); XCTAssertNotEqual(docNotes[0].id,local.id)
            let imported = try XCTUnwrap(database.listExcerpts(studySetID: newStudy, documentID: newDoc).first)
            XCTAssertNotEqual(imported.id,studyExcerpt.id); XCTAssertEqual(imported.text,"Current worksheet")
            let importedMap = try StudyXmindMigration.openWorkbook(studyID: newStudy,database: database)
            let topics = importedMap.workbook.sheets.flatMap(\.allTopics)
            XCTAssertEqual(topics.count, initialBook.workbook.sheets.flatMap(\.allTopics).count)
            XCTAssertEqual(topics.filter { StudyXmindMigration.excerptIDs(for: $0).contains(imported.id) }.count,1)
            let copiedCard = try XCTUnwrap(database.listFlashcards(studySetID: newStudy).first)
            XCTAssertEqual(copiedCard.sourceExcerptID,imported.id); XCTAssertEqual(copiedCard.documentID,newDoc)
            XCTAssertEqual(copiedCard.backContent,doc.id)
            let versionID = try XCTUnwrap(merged.versionIDs[oldVersion.id])
            XCTAssertNotEqual(versionID,oldVersion.id)
            XCTAssertEqual(try hist.list(owner: .init(kind: .document,id: newDoc)).map(\.id),[try XCTUnwrap(merged.versionIDs[docVersion.id])])
            try hist.restore(id: versionID)
            XCTAssertEqual(database.getExcerpt(id: imported.id)?.text,"Historical worksheet")
            XCTAssertEqual(database.getExcerpt(id: studyExcerpt.id)?.text,"Current worksheet")
            XCTAssertEqual(database.getExcerpt(id: local.id)?.text,study.id)
        }
        XCTAssertEqual(database.listStudySets().count,3); XCTAssertEqual(database.listDocuments().count,3)
        XCTAssertEqual(database.getSetting(forKey: "merge.my.destination.preference"),"destination")
        XCTAssertEqual(try MarginLibraryCategoryCatalog.list(in: database).first(where: { $0.name=="Unassigned" })?.parentName,"Science")
    }
}
