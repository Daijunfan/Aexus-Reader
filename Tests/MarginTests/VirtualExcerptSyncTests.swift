import XCTest
import CoreGraphics
import XmindCore
@testable import MarginCore

final class VirtualExcerptSyncTests: XCTestCase {
    private var dir: URL!
    private var db: MarginDatabase!
    private var source: MarginDocument!
    private var target: MarginDocument!
    private var study: StudySet!
    private var pages: [VirtualPDFPage]!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        db = try MarginDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let url = dir.appendingPathComponent("original.pdf")
        var media = CGRect(x: 0, y: 0, width: 200, height: 300)
        let pdf = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &media, nil))
        for _ in 0..<2 { pdf.beginPDFPage(nil); pdf.fill(media); pdf.endPDFPage() }
        pdf.closePDF()
        source = MarginDocument(title: "Original", filePath: url.path, format: .pdf, pageCount: 2)
        try db.upsertDocument(source)
        pages = [VirtualPDFPage(documentID: source.id, pageIndex: 0), VirtualPDFPage(documentID: source.id, pageIndex: 0)]
        target = try MarginVirtualPDFService(database: db).create(title: "Two occurrences", pages: pages)
        study = StudySet(title: "Scope", documentIDs: [source.id, target.id])
        try db.upsertStudySet(study)
    }

    override func tearDownWithError() throws {
        db = nil
        try FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    private func bind(_ scope: String, index: Int = 0, rects: [CodableRect] = [], ids: [String] = []) throws -> [String:String] {
        try db.registerVirtualExcerptPage(sourceDocumentID: source.id, sourcePageIndex: 0, destinationDocumentID: target.id,
                                          destinationPageIndex: index, occurrenceID: pages[index].id, studySetID: scope,
                                          rects: rects, excerptIDs: ids)
    }

    private func row(_ document: MarginDocument, _ text: String, scope: String = "", page: Int = 0,
                     x: Double = 0.1, linked: String? = nil) -> Excerpt {
        Excerpt(studySetID: scope, documentID: document.id, pageIndex: page, text: text,
                rects: [.init(x: x, y: 0.2, width: 0.07, height: 0.06, isNormalized: true)],
                linkedNodeID: linked)
    }

    func testRepeatedOccurrencesStayBidirectionalScopedAndHaveOneCaptureOwner() throws {
        let input = row(source, "Original", scope: study.id, linked: "first-card")
        let local = row(source, "Standalone")
        try db.upsertExcerpt(input)
        try db.upsertExcerpt(local)
        let first = try XCTUnwrap(bind(study.id)[input.id])
        let second = try XCTUnwrap(bind(study.id, index: 1)[input.id])
        XCTAssertEqual(try bind(study.id)[input.id], first)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(db.listDocumentExcerpts(documentID: target.id).isEmpty)
        var changed = try XCTUnwrap(db.getExcerpt(id: second))
        changed.text = "Edited from the second occurrence"
        changed.tags = ["shared"]
        changed.colorIndex = 6
        changed.commentText = "Reader note"
        changed.clozeSpans = [.init(clozeIndex: 1, location: 0, length: 6, answerText: "Edited")]
        changed.rects = [.init(x: 0.3, y: 0.45, width: 0.2, height: 0.1, isNormalized: true)]
        let reopened = try MarginDatabase(path: db.databasePath)
        try reopened.upsertExcerpt(changed)
        for id in [input.id, first, second] {
            let actual = try XCTUnwrap(db.getExcerpt(id: id))
            XCTAssertEqual(actual.text, changed.text)
            XCTAssertEqual(actual.rects, changed.rects)
            XCTAssertEqual(actual.tags, changed.tags)
            XCTAssertEqual(actual.clozeSpans, changed.clozeSpans)
            XCTAssertEqual(actual.commentText, changed.commentText)
            XCTAssertEqual(actual.linkedNodeID, id == input.id ? "first-card" : nil)
        }
        let reverse = row(target, "Captured on derived page", scope: study.id, page: 1, linked: "second-card")
        try db.upsertExcerpt(reverse)
        let reverseGroup = try reopened.virtualExcerptGroupIDs(for: [reverse.id])
        XCTAssertEqual(reverseGroup.count, 3)
        let copies = reverseGroup.compactMap(db.getExcerpt)
        XCTAssertEqual(Set(copies.map(\.documentID)), [source.id, target.id])
        XCTAssertEqual(copies.compactMap(\.linkedNodeID), ["second-card"])
        let physical = try XCTUnwrap(copies.first { $0.documentID == source.id })
        XCTAssertEqual(try db.virtualExcerptOrigin(for: physical.id)?.id, reverse.id)
        XCTAssertTrue(try db.virtualExcerptMirrorIDs(studySetID: study.id).contains(physical.id))
        XCTAssertEqual(db.getExcerpt(id: local.id)?.text, "Standalone")
    }

    func testSelectionFiltersNestedEditsAndReorderingFollowTheOccurrence() throws {
        var selected = row(source, "Selected")
        selected.rects = [.init(x: 20, y: 55, width: 15, height: 15)]
        let excluded = row(source, "Outside", x: 0.8)
        let explicit = row(source, "Explicit", x: 0.8)
        for value in [selected, excluded, explicit] { try db.upsertExcerpt(value) }
        let selection = CodableRect(x: 0.05, y: 0.1, width: 0.3, height: 0.3, isNormalized: true)
        let first = try bind("", rects: [selection], ids: [explicit.id])
        XCTAssertEqual(Set(first.keys), [selected.id,explicit.id])
        XCTAssertTrue(try bind("", index: 1, ids: ["unknown-in-this-scope"]).isEmpty)
        let service = MarginVirtualPDFService(database: db)
        let nestedPage = VirtualPDFPage(documentID: source.id, pageIndex: 0)
        let nested = try service.create(title: "Nested", pages: [nestedPage])
        let nestedMapping = try db.registerVirtualExcerptPage(sourceDocumentID: target.id, sourcePageIndex: 0,
                            destinationDocumentID: nested.id, destinationPageIndex: 0,
                            occurrenceID: nestedPage.id, studySetID: "", excerptIDs: [try XCTUnwrap(first[selected.id])])
        let nestedID = try XCTUnwrap(nestedMapping[try XCTUnwrap(first[selected.id])])
        XCTAssertEqual(nestedMapping.count, 1)
        target = try service.replacePages([pages[1],pages[0]], in: target)
        XCTAssertEqual(db.getExcerpt(id: try XCTUnwrap(first[selected.id]))?.pageIndex, 1)
        var edit = try XCTUnwrap(db.getExcerpt(id: nestedID))
        edit.text = "Nested edit"
        try db.upsertExcerpt(edit)
        XCTAssertEqual(db.getExcerpt(id: selected.id)?.text, edit.text)
        try db.upsertExcerpt(row(source, "New inside"))
        try db.upsertExcerpt(row(source, "New outside", x: 0.8))
        XCTAssertEqual(Set(db.listDocumentExcerpts(documentID: target.id).map(\.text)), ["Nested edit","Explicit","New inside"])
        target = try service.replacePages([pages[1]], in: target)
        XCTAssertTrue(db.listDocumentExcerpts(documentID: target.id).isEmpty)
        edit.text = "Survives intermediate removal"
        try db.upsertExcerpt(edit)
        XCTAssertEqual(db.getExcerpt(id: selected.id)?.text, edit.text)
        XCTAssertEqual(try db.virtualExcerptGroupIDs(for: [nestedID]), [selected.id, nestedID])
        XCTAssertNotNil(db.getExcerpt(id: excluded.id))
    }

    func testConcurrentWritersAndAnAbortedMirrorWriteKeepAllRowsConsistent() async throws {
        let value = row(source, "Atomic")
        try db.upsertExcerpt(value)
        let first = try XCTUnwrap(bind("")[value.id])
        let second = try XCTUnwrap(bind("", index: 1)[value.id])
        let read = db!
        let writers = [try MarginDatabase(path: read.databasePath), try MarginDatabase(path: read.databasePath)]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (writer, id) in zip(writers, [first,second]) {
                var edited = try XCTUnwrap(writer.getExcerpt(id: id))
                edited.text = id
                let draft = edited
                group.addTask { try writer.upsertExcerpt(draft) }
            }
            try await group.waitForAll()
        }
        let saved = try XCTUnwrap(read.getExcerpt(id: value.id)?.text)
        XCTAssertTrue([first,second].contains(saved))
        XCTAssertEqual(read.getExcerpt(id: first)?.text, saved)
        XCTAssertEqual(read.getExcerpt(id: second)?.text, saved)
        try read.executeRaw("""
            CREATE TRIGGER abort_sync_test BEFORE INSERT ON excerpts WHEN NEW.id='\(second)'
            BEGIN SELECT RAISE(ABORT,'stop mirror write'); END;
            """)
        var failing = value
        failing.text = "Must roll back"
        XCTAssertThrowsError(try read.upsertExcerpt(failing))
        for id in [value.id,first,second] { XCTAssertEqual(read.getExcerpt(id: id)?.text, saved) }
    }

    func testPurgingDerivedDocumentRehomesItsCaptureWithoutDestroyingOriginals() throws {
        try bind(study.id)
        let original = row(source, "Surviving original", scope: study.id)
        try db.upsertExcerpt(original)
        var captured = row(target, "Derived capture", scope: study.id)
        let card = MindMapNode(studySetID: study.id, title: captured.text, excerptID: captured.id, documentID: target.id, pageIndex: 0)
        captured.linkedNodeID = card.id
        try db.upsertNode(card)
        try db.upsertExcerpt(captured)
        let physical = try XCTUnwrap(db.listExcerpts(studySetID: study.id, documentID: source.id).first { $0.text == captured.text })
        _ = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
        try db.deleteDocumentPermanently(id: target.id)
        XCTAssertNotNil(db.getExcerpt(id: original.id))
        XCTAssertEqual(db.getExcerpt(id: physical.id)?.linkedNodeID, card.id)
        XCTAssertEqual(db.getNode(id: card.id)?.excerptID, physical.id)
        XCTAssertEqual(db.getNode(id: card.id)?.documentID, source.id)
        XCTAssertFalse(try db.virtualExcerptMirrorIDs(studySetID: study.id).contains(physical.id))
        let saved = try StudyXmindMigration.openWorkbook(studyID: study.id, database: db)
        let linked = saved.workbook.sheets.flatMap(\.allTopics).filter { StudyXmindMigration.excerptIDs(for: $0).contains(physical.id) }
        XCTAssertEqual(linked.count, 1)
    }

    @MainActor
    func testGUIMirrorEditsSurviveLaterCapturesAndRejectStaleOccurrenceHistory() throws {
        let selected = row(source, "Selected")
        let unrelated = row(source, "Unrelated")
        try db.upsertExcerpt(selected)
        try db.upsertExcerpt(unrelated)
        let map = try bind("")
        let alias = try XCTUnwrap(map[selected.id])
        let otherAlias = try XCTUnwrap(map[unrelated.id])
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(target)
        XCTAssertTrue(try store.recolorReaderExcerpt(id: alias, colorIndex: 7))
        XCTAssertTrue(store.updateExcerptComment(excerptID: alias, comment: "Scoped edit"))
        let later = row(source, "Later independent capture")
        try db.upsertExcerpt(later)
        let laterAlias = try XCTUnwrap(db.listDocumentExcerpts(documentID: target.id).first { $0.text == later.text }?.id)
        var other = try XCTUnwrap(db.getExcerpt(id: unrelated.id))
        other.commentText = "External edit"
        try db.upsertExcerpt(other)

        let undo = MarginUndoManager.shared
        XCTAssertTrue(undo.undo(in: store))
        XCTAssertNil(db.getExcerpt(id: selected.id)?.commentText)
        XCTAssertTrue(undo.undo(in: store))
        XCTAssertEqual(db.getExcerpt(id: selected.id)?.colorIndex, selected.colorIndex)
        XCTAssertEqual(db.getExcerpt(id: alias)?.colorIndex, selected.colorIndex)
        XCTAssertTrue(undo.redo(in: store))
        XCTAssertTrue(undo.redo(in: store))
        for id in [later.id,laterAlias] { XCTAssertEqual(db.getExcerpt(id: id)?.text, later.text) }
        for id in [unrelated.id,otherAlias] { XCTAssertEqual(db.getExcerpt(id: id)?.commentText, other.commentText) }

        let legacy = MarginUndoManager()
        legacy.recordSnapshot(in: store, actionName: "Whole-document history from before the reorder")
        let reordered = try MarginVirtualPDFService(database: db).replacePages([pages[1],pages[0]], in: target)
        XCTAssertEqual(db.getExcerpt(id: alias)?.pageIndex, 1)
        XCTAssertFalse(legacy.undo(in: store))
        XCTAssertFalse(undo.undo(in: store))
        XCTAssertEqual(db.getExcerpt(id: alias)?.commentText, "Scoped edit")
        XCTAssertEqual(db.getExcerpt(id: laterAlias)?.pageIndex, 1)
        XCTAssertEqual(db.getExcerpt(id: selected.id)?.pageIndex, 0)
        XCTAssertEqual(db.getDocument(id: reordered.id)?.virtualPDF?.pages.first?.id, pages[1].id)
    }

    @MainActor
    func testGroupedDeletionRestoresAllIndependentPapersAndRefusesAnyStalePaper() throws {
        let original = row(source, "One source")
        try db.upsertExcerpt(original)
        let alias = try XCTUnwrap(bind("")[original.id])
        let aliasRow = try XCTUnwrap(db.getExcerpt(id: alias))
        let first = try db.extendPDFExcerpt(original, text: "Original draft").note
        let second = try db.extendPDFExcerpt(aliasRow, text: "Derived independent draft").note
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(target)
        XCTAssertTrue(try store.deleteReaderExcerpt(id: alias))
        XCTAssertNil(db.getExcerpt(id: original.id))
        XCTAssertNil(try db.pdfExtendedNote(id: first.id)?.sourceExcerptID)
        XCTAssertNil(try db.pdfExtendedNote(id: second.id)?.sourceExcerptID)
        XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
        XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: original.id)?.id, first.id)
        XCTAssertEqual(try db.pdfExtendedNote(sourceExcerptID: alias)?.id, second.id)
        XCTAssertTrue(MarginUndoManager.shared.redo(in: store))
        var external = try XCTUnwrap(db.pdfExtendedNote(id: first.id))
        external.mode = .collapsed
        _ = try db.savePDFExtendedNote(external)
        XCTAssertFalse(MarginUndoManager.shared.undo(in: store))
        XCTAssertNil(db.getExcerpt(id: alias))
        XCTAssertNil(db.getExcerpt(id: original.id))
        XCTAssertNil(try db.pdfExtendedNote(id: second.id)?.sourceExcerptID)
        XCTAssertEqual(try db.pdfExtendedNote(id: second.id)?.blocks.first?.content, "Derived independent draft")
    }
}
