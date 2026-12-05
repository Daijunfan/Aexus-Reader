import CoreGraphics
import CoreText
import Foundation
import MarginCore
import PDFKit
import XCTest

final class VirtualPDFInheritanceTests: XCTestCase {
    func testContentsCreationAndAppendUseDifferentPoliciesAndLeavePhysicalFilesIntact() throws {
        try fixture { db, source, target in
            let service = MarginVirtualPDFService(database: db)
            let sourceBytes = try Data(contentsOf: URL(fileURLWithPath: source.filePath))
            let targetBytes = try Data(contentsOf: URL(fileURLWithPath: target.filePath))
            let selection = VirtualPDFSelection(documentID: source.id, firstPage: 0, kind: .contents)
            let original = try addRecords(to: source, in: db)
            let created = try service.create(title: "New chapter", pages: service.pages(from: selection))
            XCTAssertTrue(db.listDocumentExcerpts(documentID: created.id).isEmpty)
            XCTAssertTrue(db.listDocumentAnnotations(documentID: created.id).isEmpty)
            XCTAssertTrue(try db.listPDFExtendedNotes(documentID: created.id).isEmpty)
            XCTAssertTrue(created.pdfReadingFolds?.isEmpty ?? true)
            let appended = try service.append(service.pages(from: selection), to: target)
            XCTAssertEqual(appended.pageCount, 2)
            let inherited = try XCTUnwrap(db.listDocumentExcerpts(documentID: target.id).first)
            XCTAssertEqual(inherited.pageIndex, 1)
            XCTAssertNotEqual(inherited.id, original.excerpt.id)
            XCTAssertEqual(inherited.text, original.excerpt.text)
            var ink = try XCTUnwrap(db.listDocumentAnnotations(documentID: target.id, pageIndex: 1).first)
            XCTAssertNotEqual(ink.id, original.mark.id)
            ink.colorIndex = 8
            try db.upsertAnnotation(ink)
            XCTAssertEqual(db.getAnnotation(id: original.mark.id)?.colorIndex, original.mark.colorIndex)
            XCTAssertTrue(try db.listPDFExtendedNotes(documentID: target.id).isEmpty)
            XCTAssertTrue(appended.pdfReadingFolds?.isEmpty ?? true)
            var changed = original.excerpt
            changed.text = "Updated in source"
            try db.upsertExcerpt(changed)
            XCTAssertEqual(db.getExcerpt(id: inherited.id)?.text, changed.text)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: source.filePath)), sourceBytes)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target.filePath)), targetBytes)
            XCTAssertEqual(service.source(of: appended, pageIndex: 1)?.document.id, source.id)
            let rendered = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: appended.filePath))?.page(at: 1))
            XCTAssertEqual(rendered.bounds(for: .mediaBox).width, 200)
            XCTAssertTrue(rendered.string?.contains("Source PDF") == true)
        }
    }

    func testSelectedRegionsResolveInkFoldsPapersAndScopedExcerptIdentities() throws {
        try fixture { db, source, _ in
            let service = MarginVirtualPDFService(database: db)
            let study = StudySet(title: "Only this study", documentIDs: [source.id])
            let other = StudySet(title: "Unrelated", documentIDs: [source.id])
            try db.upsertStudySet(study)
            try db.upsertStudySet(other)
            let local = try addRecords(to: source, in: db)
            let scope = try addRecords(to: source, in: db, owner: study.id)
            _ = try addRecords(to: source, in: db, owner: other.id)
            let outside = Excerpt(studySetID: "", documentID: source.id, pageIndex: 0, text: "Outside",
                                  rects: [.init(x: 0.77, y: 0.79, width: 0.1, height: 0.05, isNormalized: true)])
            try db.upsertExcerpt(outside)
            _ = try db.extendPDFExcerpt(outside, text: "Outside note")
            let independent = try db.savePDFExtendedNote(.init(documentID: source.id, pageIndex: 0, anchor: .init(x: 0.38, y: 0.17),
                                                               blocks: [.init(content: "Independent")]))
            let outsideInk = PageAnnotation(studySetID: "", documentID: source.id, pageIndex: 0, kind: .inkPen,
                                            points: [.init(x: 0.02,y: 0.8), .init(x: 0.8,y: 0.02)],
                                            rect: .init(x: 0.02,y: 0.02,width: 0.78,height: 0.78,isNormalized: true))
            try db.upsertAnnotation(outsideInk)
            let region = VirtualPDFSelection(documentID: source.id, firstPage: 0, kind: .selection,
                                             rects: [.init(x: 0.11, y: 0.10, width: 0.29, height: 0.27, isNormalized: true)])
            let dest = try service.create(title: "Selected", pages: service.pages(from: region), studySetID: study.id)
            XCTAssertTrue(db.getStudySet(id: study.id)?.documentIDs.contains(dest.id) == true)
            XCTAssertFalse(db.getStudySet(id: other.id)?.documentIDs.contains(dest.id) == true)
            let localSources = db.listDocumentExcerpts(documentID: dest.id)
            XCTAssertEqual(localSources.map(\.text), [local.excerpt.text])
            let localNotes = try db.listPDFExtendedNotes(documentID: dest.id)
            XCTAssertEqual(localNotes.count, 2)
            XCTAssertEqual(localNotes.first { $0.sourceExcerptID != nil }?.sourceExcerptID, localSources.first?.id)
            XCTAssertEqual(localNotes.first { $0.sourceExcerptID == nil }?.blocks.first?.content, independent.blocks.first?.content)
            XCTAssertFalse(localNotes.contains { $0.id == local.note.id || $0.id == independent.id })
            XCTAssertEqual(db.listDocumentAnnotations(documentID: dest.id).count, 1)
            XCTAssertEqual(dest.pdfReadingFolds?.map(\.title), ["Intersecting fold"])
            let studyPapers = try db.listPDFExtendedNotes(documentID: dest.id, studySetID: study.id)
            let studySources = db.listExcerpts(studySetID: study.id, documentID: dest.id)
            XCTAssertEqual(studySources.map(\.text), [scope.excerpt.text])
            XCTAssertEqual(studyPapers.map(\.sourceExcerptID), [studySources.first?.id])
            XCTAssertEqual(try db.listPDFExtendedNotes(documentID: dest.id, studySetID: other.id), [])
            // Geometry identifies data to carry; the original PDF media box is unchanged.
            XCTAssertEqual(PDFDocument(url: URL(fileURLWithPath: dest.filePath))?.page(at: 0)?.bounds(for: .mediaBox).height, 300)
            _ = try service.refreshIfNeeded(dest)
            XCTAssertEqual(try db.listPDFExtendedNotes(documentID: dest.id).count, 2)
            let specific = VirtualPDFSelection(documentID: source.id, firstPage: 0, kind: .selection, excerptIDs: [scope.excerpt.id])
            let targeted = try service.create(title: "One study excerpt", pages: service.pages(from: specific), studySetID: study.id)
            XCTAssertTrue(db.listDocumentExcerpts(documentID: targeted.id).isEmpty)
            XCTAssertTrue(try db.listPDFExtendedNotes(documentID: targeted.id).isEmpty)
            XCTAssertEqual(try db.listPDFExtendedNotes(documentID: targeted.id, studySetID: study.id).count, 1)
        }
    }

    func testNestedSelectionsFollowTheSpecificOccurrenceAcrossReorders() throws {
        try fixture { db, source, _ in
            let service = MarginVirtualPDFService(database: db)
            let page = VirtualPDFSelection(documentID: source.id, firstPage: 0, kind: .contents)
            let first = try service.pages(from: page)
            let second = try service.pages(from: page)
            let middle = try service.create(title: "Two occurrences", pages: first + second)
            XCTAssertNotEqual(first[0].id, second[0].id)
            let a = Excerpt(studySetID: "", documentID: middle.id, pageIndex: 0, text: "First occurrence",
                            rects: [.init(x: 0.2, y: 0.2, width: 0.1, height: 0.1, isNormalized: true)])
            let b = Excerpt(studySetID: "", documentID: middle.id, pageIndex: 1, text: "Second occurrence",
                            rects: a.rects)
            try db.upsertExcerpt(a)
            try db.upsertExcerpt(b)
            _ = try db.extendPDFExcerpt(a, text: "Wrong occurrence")
            _ = try db.extendPDFExcerpt(b, text: "Selected occurrence")
            let selected = VirtualPDFSelection(documentID: middle.id, firstPage: 1, kind: .selection, excerptIDs: [b.id])
            let chosen = try service.pages(from: selected)
            XCTAssertEqual(chosen[0].documentID, source.id)
            XCTAssertEqual(chosen[0].sourceOccurrenceID, second[0].id)
            XCTAssertEqual(chosen[0].sourceSelection?.documentID, middle.id)
            let moved = try service.replacePages(second + first, in: middle)
            XCTAssertEqual(db.getExcerpt(id: b.id)?.pageIndex, 0)
            let nested = try service.create(title: "Retained choice", pages: chosen)
            let mirrored = try XCTUnwrap(db.listDocumentExcerpts(documentID: nested.id).first)
            XCTAssertEqual(mirrored.text, b.text)
            let paper = try XCTUnwrap(db.listPDFExtendedNotes(documentID: nested.id).first)
            XCTAssertEqual(paper.blocks.first?.content, "Selected occurrence")
            XCTAssertEqual(paper.sourceExcerptID, mirrored.id)
            XCTAssertNil(db.getExcerpt(id: b.id)?.linkedNodeID)
            XCTAssertTrue(db.listDocumentExcerpts(documentID: source.id).isEmpty)

            let unlinked = Excerpt(studySetID: "", documentID: moved.id, pageIndex: 0, text: "Another capture", rects: b.rects)
            try db.upsertExcerpt(unlinked)
            let all = VirtualPDFSelection(documentID: moved.id, firstPage: 0, kind: .selection)
            let repeated = try service.append(service.pages(from: all) + service.pages(from: all), to: nested)
            XCTAssertEqual(repeated.pageCount, 3)
            let mirrors = db.listDocumentExcerpts(documentID: nested.id)
            XCTAssertEqual(mirrors.count, 5)
            XCTAssertEqual(Set(mirrors.map(\.id)).count, 5)
            XCTAssertEqual(Set(mirrors.filter { $0.text == unlinked.text }.map(\.pageIndex)), [1, 2])
            let papers = try db.listPDFExtendedNotes(documentID: nested.id)
            XCTAssertEqual(Set(papers.compactMap(\.sourceExcerptID)), Set(mirrors.filter { $0.text == b.text }.map(\.id)))
            XCTAssertEqual(Set(papers.map(\.pageIndex)), [0, 1, 2])
        }
    }

    func testOldOccurrenceAndDragPayloadsDecodeWithoutProvenance() throws {
        let id = UUID()
        let row = try JSONSerialization.data(withJSONObject: ["id":id.uuidString, "documentID":"Archive", "pageIndex":5])
        let page = try JSONDecoder().decode(VirtualPDFPage.self, from: row)
        XCTAssertNil(page.sourceSelection)
        XCTAssertNil(page.sourceOccurrenceID)
        let old = try JSONSerialization.data(withJSONObject: ["documentID":"Archive", "firstPage":2, "lastPage":5])
        let drag = try JSONDecoder().decode(VirtualPDFSelection.self, from: old)
        XCTAssertEqual(drag, .init(documentID: "Archive", firstPage: 2, lastPage: 5))
    }

    private func addRecords(to doc: MarginDocument, in db: MarginDatabase, owner: String = "") throws
        -> (excerpt: Excerpt, mark: PageAnnotation, note: PDFExtendedNote) {
        let geometry = CodableRect(x: 0.16, y: 0.18, width: 0.09, height: 0.06, isNormalized: true)
        let excerpt = Excerpt(studySetID: owner, documentID: doc.id, pageIndex: 0, text: owner.isEmpty ? "Local" : "Scoped", rects: [geometry])
        let mark = PageAnnotation(studySetID: owner, documentID: doc.id, pageIndex: 0, kind: .rect, rect: geometry, colorIndex: 3)
        try db.upsertExcerpt(excerpt)
        try db.upsertAnnotation(mark)
        let note = try db.extendPDFExcerpt(excerpt, text: "Linked paper").note
        if owner.isEmpty {
            var updated = try XCTUnwrap(db.getDocument(id: doc.id))
            updated.pdfReadingFolds = [.init(title: "Intersecting fold", bands: [.init(pageIndex: 0, from: 0.72, to: 0.78)]),
                                       .init(title: "Outside fold", bands: [.init(pageIndex: 0, from: 0.10, to: 0.16)])]
            try db.upsertDocument(updated)
        }
        return (excerpt, mark, note)
    }

    private func fixture(_ body: (MarginDatabase, MarginDocument, MarginDocument) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try MarginDatabase(path: root.appendingPathComponent("library.sqlite").path)
        func doc(_ name: String) throws -> MarginDocument {
            let url = root.appendingPathComponent(name + ".pdf")
            var box = CGRect(x: 0, y: 0, width: 200, height: 300)
            let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
            ctx.beginPDFPage(nil)
            let text = NSAttributedString(string: name, attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil)])
            ctx.textPosition = CGPoint(x: 15, y: 244)
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            let document = MarginDocument(title: name, filePath: url.path, format: .pdf)
            try db.upsertDocument(document)
            return document
        }
        try body(db, doc("Source PDF"), doc("Destination PDF"))
    }
}
