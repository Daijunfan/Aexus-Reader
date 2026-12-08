import AppKit
import PDFKit
import XCTest
import AexusCore
import ReaderEngine
import ReviewEngine
import MindMapCore
@testable import AexusUI

final class VirtualPDFPortableGraphTests: XCTestCase {
    @MainActor
    func testVirtualSourcesFilterOneNativeTopicAndRoundTripAcrossStudyOwners() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try AexusDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        func document(_ name: String) throws -> AexusDocument {
            let file = dir.appendingPathComponent(name + ".pdf")
            var bounds = CGRect(x: 0, y: 0, width: 300, height: 420)
            let ctx = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &bounds, nil))
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
            ctx.fill(CGRect(x: 10, y: 20, width: 70, height: 20))
            ctx.endPDFPage()
            ctx.closePDF()
            let value = AexusDocument(title: name, filePath: file.path, pageCount: 1)
            try db.upsertDocument(value)
            return value
        }
        let original = try document("Paper")
        let target = try document("Notes")
        let study = StudySet(title: "Reading", documentIDs: [original.id, target.id], activeDocumentID: target.id)
        try db.upsertStudySet(study)
        var source = Excerpt(studySetID: study.id, documentID: original.id, pageIndex: 0, text: "Shared evidence",
                             rects: [.init(x: 0.1, y: 0.2, width: 0.4, height: 0.1, isNormalized: true)])
        source.tags = ["signal"]
        try db.upsertExcerpt(source)
        var topic = Topic(title: "Native synthesis")
        topic.notes = "A finding"
        StudyMindMapMigration.link(&topic, to: [source.id])
        let book = Workbook(sheets: [MindMapCore.Sheet(title: "First"), MindMapCore.Sheet(title: "Evidence", root: topic)])
        _ = try db.saveStudyMindMap(id: study.id, payload: JSONEncoder().encode(book), expectedRevision: nil)

        let service = AexusVirtualPDFService(database: db)
        let selection = VirtualPDFSelection(documentID: original.id, firstPage: 0, kind: .contents)
        let updated = try service.append(try service.pages(from: selection) + service.pages(from: selection), to: target, studySetID: study.id)
        let aliases = db.listExcerpts(studySetID: study.id, documentID: target.id)
        XCTAssertEqual(Set(aliases.map(\.pageIndex)), [1, 2])
        XCTAssertTrue(aliases.allSatisfy { $0.linkedNodeID == nil })
        let session = StudyMindMapSession(study: study, database: db, persistencePolicy: .synchronous)
        session.open()
        let editor = try XCTUnwrap(session.editor)
        let beforeRevision = try db.studyMindMapRevision(id: study.id)
        let displayed = try XCTUnwrap(aliases.first)
        session.addOrReveal(displayed)
        XCTAssertEqual(editor.sheetIndex, 1)
        XCTAssertEqual(editor.selectedID, topic.id)
        XCTAssertEqual(editor.workbook.sheets.flatMap(\.allTopics).count, 2)
        let groups = try db.virtualExcerptGroups(studySetID: study.id)
        XCTAssertEqual(StudyMindMapMigration.topicIDs(in: editor.sheet, matching: Set(aliases.map(\.id)), virtualGroups: groups), [topic.id])
        XCTAssertEqual(try db.studyMindMapRevision(id: study.id), beforeRevision)
        XCTAssertTrue(db.listNodes(studySetID: study.id).isEmpty)

        // Before any saved review cards, synthetic Anki export should cover the source once.
        let apkg = try ExportCoordinator.exportWithReport(format: .anki, studySetID: study.id,
                                                        destinationURL: dir.appendingPathComponent("review.apkg"), database: db)
        XCTAssertEqual(apkg.itemCount, 1)
        _ = try FlashcardDeckGenerator.generateDeck(options: .init(studySetID: study.id, deckName: "Explicit",
                                                                  rootBranchNodeID: topic.id.uuidString), in: db)
        let deck = db.listFlashcards(studySetID: study.id).filter { $0.deckName == "Explicit" }
        XCTAssertEqual(deck.count, 1)
        XCTAssertEqual(deck.first?.sourceNodeID, topic.id.uuidString)
        XCTAssertEqual(deck.first?.sourceExcerptID, source.id)

        let clone = try AexusStudySetMergeService.merge(sourceStudySetIDs: [study.id], title: "Independent", in: db).studySet
        let independent = try XCTUnwrap(db.listExcerpts(studySetID: clone.id, documentID: target.id).first)
        var changed = independent
        changed.tags = ["clone-only"]
        try db.upsertExcerpt(changed)
        XCTAssertEqual(db.listExcerpts(studySetID: clone.id, documentID: original.id).map(\.tags), [["clone-only"]])
        XCTAssertEqual(db.getExcerpt(id: source.id)?.tags, ["signal"])

        let pkg = dir.appendingPathComponent("portable.marginpkg")
        _ = try AexusPackageArchive.exportPackage(studySetID: study.id, database: db, to: pkg,
                                                    options: .init(includeSourceDocuments: true))
        let fresh = try AexusDatabase(path: dir.appendingPathComponent("restored/library.sqlite").path)
        _ = try AexusPackageArchive.importPackage(from: pkg, database: fresh)
        _ = try AexusPackageArchive.importPackage(from: pkg, database: fresh)
        XCTAssertEqual(try fresh.virtualExcerptGroupIDs(for: [source.id]), Set([source.id] + aliases.map(\.id)))
        var freshSource = try XCTUnwrap(fresh.getExcerpt(id: source.id))
        freshSource.text = "After portable restore"
        try fresh.upsertExcerpt(freshSource)
        XCTAssertEqual(Set(fresh.listExcerpts(studySetID: study.id, documentID: updated.id).map(\.text)), ["After portable restore"])
        // A workbook can reference the displayed occurrence. Reopening it after
        // the real source is captured must still produce one topic for that excerpt.
        let originalBook = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: fresh)
        var imported = originalBook.workbook
        imported.sheets[1].update(topic.id) { StudyMindMapMigration.link(&$0, to: [displayed.id]) }
        try StudyMindMapMigration.saveCommandWorkbook(imported, studyID: study.id, expectedRevision: originalBook.revision, database: fresh)
        freshSource.linkedNodeID = "one-capture"
        try fresh.upsertExcerpt(freshSource)
        let reopened = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: fresh)
        XCTAssertEqual(reopened.workbook.sheets.flatMap(\.allTopics).count, 2)
        let newCapture = Excerpt(studySetID: study.id, documentID: original.id, pageIndex: 0, text: "Newly captured")
        try fresh.upsertExcerpt(newCapture)
        XCTAssertEqual(try fresh.virtualExcerptGroupIDs(for: [newCapture.id]).count, 3)
    }

    func testBulkChapterRangesMatchNextEligibleSectionInCustomAndLargeOutlines() {
        let child = TOCItem(title: "Child", pageIndex: 4)
        let parent = TOCItem(title: "Parent", pageIndex: 4, children: [child])
        let before = TOCItem(title: "An earlier page", pageIndex: 2, children: [TOCItem(title: "Later child", pageIndex: 7)])
        let last = TOCItem(title: "End", pageIndex: 10)
        let ranges = DocumentTOCEngine.chapterPageRanges(in: [parent, before, last], pageCount: 12)
        XCTAssertEqual(ranges[parent.id], 4...9)
        XCTAssertEqual(ranges[child.id], 4...6)
        let flat = (0..<5000).map { TOCItem(id: String($0), title: "Section", pageIndex: $0) }
        let dense = DocumentTOCEngine.chapterPageRanges(in: flat, pageCount: flat.count)
        XCTAssertEqual(dense.count, flat.count)
        XCTAssertTrue(flat.allSatisfy { dense[$0.id] == $0.pageIndex...$0.pageIndex })
    }
}
