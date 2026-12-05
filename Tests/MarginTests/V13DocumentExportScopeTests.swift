import XCTest
import Foundation
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import MarginCore
import ReviewEngine
import MarginUI

/// Regressions for the document-menu export entry point. A linked study set must
/// not redirect a document export to study scope or drop the document's own marks.
@MainActor
final class V13DocumentExportScopeTests: XCTestCase {
    func testAnnotatedPDFKeepsDocumentOwnedMarksAndForcesRequestedDocumentScope() throws {
        try withFixture { fixture in
            let destination = fixture.directory.appendingPathComponent("document-export.pdf")
            let output = try LibraryImportExportCoordinator.performDocumentExport(
                format: .annotatedPDF,
                document: fixture.target,
                destinationURL: destination,
                database: fixture.database,
                options: ExportRequestOptions(
                    documentID: fixture.foreign.id,
                    pdfOptions: AnnotatedPDFExportOptions(includeMarginColumn: false, outputMode: .editableAnnotations)
                )
            )

            XCTAssertEqual(output.standardizedFileURL, destination.standardizedFileURL)
            let pdf = try XCTUnwrap(PDFDocument(url: output))
            XCTAssertEqual(pdf.pageCount, 2, "The requested document, not the study's active document, supplies the PDF.")
            let sourceText = pdf.string ?? ""
            XCTAssertTrue(sourceText.contains(Mark.targetSource))
            XCTAssertFalse(sourceText.contains(Mark.foreignSource))

            let page = try XCTUnwrap(pdf.page(at: 0))
            // PDFAnnotation.type exposes unprefixed PDF names; the initializer's
            // PDFAnnotationSubtype raw values use PDF name tokens with a leading slash.
            let actualTypes = page.annotations.map { $0.type ?? "<nil>" }.joined(separator: ", ")
            let highlights = page.annotations.filter { $0.type == "Highlight" }
            let ink = page.annotations.filter { $0.type == "Ink" }
            XCTAssertEqual(highlights.count, 2, "Export includes the document-owned highlight and this document's linked-study highlight. Actual annotation types: \(actualTypes)")
            XCTAssertEqual(ink.count, 1, "Export includes standalone reader ink, without the foreign document's ink. Actual annotation types: \(actualTypes)")

            let noteContents = page.annotations.compactMap(\.contents).joined(separator: "\n")
            XCTAssertTrue(noteContents.contains(Mark.localHighlight))
            XCTAssertTrue(noteContents.contains(Mark.localComment), "Document annotation comments must survive PDF export.")
            XCTAssertTrue(noteContents.contains(Mark.targetStudyExcerpt))
            XCTAssertTrue(noteContents.contains(Mark.targetNode))
            for forbidden in Mark.foreignContent {
                XCTAssertFalse(noteContents.contains(forbidden), "Foreign document content leaked into PDF: \(forbidden)")
            }
            XCTAssertTrue(try XCTUnwrap(pdf.page(at: 1)).annotations.isEmpty)
            try assertFixtureUnchanged(fixture)
        }
    }

    func testMarkdownKeepsDocumentOwnedCommentsAndExcludesOtherStudyDocuments() throws {
        try withFixture { fixture in
            let destination = fixture.directory.appendingPathComponent("document-export.md")
            let output = try LibraryImportExportCoordinator.performDocumentExport(
                format: .markdown,
                document: fixture.target,
                destinationURL: destination,
                database: fixture.database,
                options: ExportRequestOptions(documentID: fixture.foreign.id)
            )

            XCTAssertEqual(output.standardizedFileURL, destination.standardizedFileURL)
            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains(Mark.targetTitle))
            XCTAssertTrue(markdown.contains("documents_count: 1"))
            XCTAssertTrue(markdown.contains(Mark.localHighlight), "An unmapped document highlight remains exportable after its document joins a study.")
            XCTAssertTrue(markdown.contains(Mark.localComment), "Standalone reader comments are document content, even without a mind-map node.")
            XCTAssertTrue(markdown.contains(Mark.targetStudyExcerpt))
            XCTAssertTrue(markdown.contains(Mark.targetNode))
            for forbidden in Mark.foreignContent + [Mark.studyTitle] {
                XCTAssertFalse(markdown.contains(forbidden), "Document export must retain canonical document scope: \(forbidden)")
            }
            try assertFixtureUnchanged(fixture)
        }
    }

    func testMarkdownCommentOptionControlsStandaloneCommentsWithoutDroppingHighlights() throws {
        try withFixture { fixture in
            let output = try LibraryImportExportCoordinator.performDocumentExport(
                format: .markdown,
                document: fixture.target,
                destinationURL: fixture.directory.appendingPathComponent("without-comments.md"),
                database: fixture.database,
                options: ExportRequestOptions(
                    markdownOptions: MarkdownExportOptions(includeComments: false)
                )
            )

            let markdown = try String(contentsOf: output, encoding: .utf8)
            XCTAssertTrue(markdown.contains(Mark.localHighlight))
            XCTAssertTrue(markdown.contains(Mark.targetStudyExcerpt))
            XCTAssertFalse(markdown.contains(Mark.localComment))
            for forbidden in Mark.foreignContent {
                XCTAssertFalse(markdown.contains(forbidden))
            }
            try assertFixtureUnchanged(fixture)
        }
    }

    private enum Mark {
        static let targetTitle = "RequestedDocumentV13"
        static let targetSource = "RequestedSourcePageV13"
        static let localHighlight = "DocumentOwnedHighlightV13"
        static let localComment = "DocumentOwnedCommentV13"
        static let targetStudyExcerpt = "RequestedStudyExcerptV13"
        static let targetNode = "RequestedStudyNodeV13"
        static let studyTitle = "LinkedStudyScopeV13"
        static let foreignTitle = "ForeignDocumentV13"
        static let foreignSource = "ForeignSourcePageV13"
        static let foreignLocalHighlight = "ForeignDocumentOwnedHighlightV13"
        static let foreignLocalComment = "ForeignDocumentOwnedCommentV13"
        static let foreignStudyExcerpt = "ForeignStudyExcerptV13"
        static let foreignNode = "ForeignStudyNodeV13"
        static let foreignContent = [
            foreignTitle, foreignSource, foreignLocalHighlight,
            foreignLocalComment, foreignStudyExcerpt, foreignNode
        ]
    }

    private struct Fixture {
        let directory: URL
        let database: MarginDatabase
        let target: MarginDocument
        let foreign: MarginDocument
        let state: DatabaseState
        let targetSourceBytes: Data
        let foreignSourceBytes: Data
    }

    private struct DatabaseState: Equatable {
        let documents: [MarginDocument]
        let studySets: [StudySet]
        let excerpts: [Excerpt]
        let annotations: [PageAnnotation]
        let nodes: [MindMapNode]

        init(database: MarginDatabase) {
            documents = database.listDocuments(includeTrashed: true).sorted { $0.id < $1.id }
            let sets = database.listStudySets(includeTrashed: true).sorted { $0.id < $1.id }
            studySets = sets
            excerpts = (
                database.listExcerpts(studySetID: "")
                + sets.flatMap { database.listExcerpts(studySetID: $0.id) }
            ).sorted { $0.id < $1.id }
            annotations = (
                database.listAnnotations(studySetID: "")
                + sets.flatMap { database.listAnnotations(studySetID: $0.id) }
            ).sorted { $0.id < $1.id }
            nodes = sets.flatMap { database.listNodes(studySetID: $0.id) }.sorted { $0.id < $1.id }
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v13-document-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let targetURL = directory.appendingPathComponent("requested-source.pdf")
        let foreignURL = directory.appendingPathComponent("foreign-source.pdf")
        try writeSourcePDF(at: targetURL, marker: Mark.targetSource, pageCount: 2)
        try writeSourcePDF(at: foreignURL, marker: Mark.foreignSource, pageCount: 1)
        let database = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let target = MarginDocument(title: Mark.targetTitle, filePath: targetURL.path, pageCount: 2)
        let foreign = MarginDocument(title: Mark.foreignTitle, filePath: foreignURL.path, pageCount: 1)
        try database.upsertDocument(target)
        try database.upsertDocument(foreign)

        // Put the other document first and make it active: accidental study-wide
        // export or ignored documentID overrides cannot pass by coincidence.
        let study = StudySet(
            title: Mark.studyTitle,
            documentIDs: [foreign.id, target.id],
            activeDocumentID: foreign.id
        )
        try database.upsertStudySet(study)
        let local = Excerpt(
            studySetID: "", documentID: target.id, pageIndex: 0,
            text: Mark.localHighlight,
            rects: [CodableRect(x: 48, y: 640, width: 240, height: 18)],
            commentText: Mark.localComment
        )
        let foreignLocal = Excerpt(
            studySetID: "", documentID: foreign.id, pageIndex: 0,
            text: Mark.foreignLocalHighlight,
            rects: [CodableRect(x: 48, y: 640, width: 240, height: 18)],
            commentText: Mark.foreignLocalComment
        )
        try database.upsertExcerpt(local)
        try database.upsertExcerpt(foreignLocal)

        var studyExcerpt = Excerpt(
            studySetID: study.id, documentID: target.id, pageIndex: 0,
            text: Mark.targetStudyExcerpt,
            rects: [CodableRect(x: 48, y: 600, width: 240, height: 18)]
        )
        let targetNode = MindMapNode(
            studySetID: study.id, title: Mark.targetNode,
            excerptID: studyExcerpt.id, documentID: target.id, pageIndex: 0
        )
        studyExcerpt.linkedNodeID = targetNode.id
        var foreignStudyExcerpt = Excerpt(
            studySetID: study.id, documentID: foreign.id, pageIndex: 0,
            text: Mark.foreignStudyExcerpt,
            rects: [CodableRect(x: 48, y: 600, width: 240, height: 18)]
        )
        let foreignNode = MindMapNode(
            studySetID: study.id, title: Mark.foreignNode,
            excerptID: foreignStudyExcerpt.id, documentID: foreign.id, pageIndex: 0
        )
        foreignStudyExcerpt.linkedNodeID = foreignNode.id
        try database.upsertExcerpt(studyExcerpt)
        try database.upsertExcerpt(foreignStudyExcerpt)
        try database.upsertNode(targetNode)
        try database.upsertNode(foreignNode)

        for document in [target, foreign] {
            try database.upsertAnnotation(PageAnnotation(
                studySetID: "", documentID: document.id, pageIndex: 0, kind: .inkPen,
                points: [CodablePoint(x: 60, y: 520), CodablePoint(x: 120, y: 540), CodablePoint(x: 180, y: 515)],
                rect: CodableRect(x: 60, y: 515, width: 120, height: 25),
                colorIndex: 2, lineWidth: 3
            ))
        }

        try body(Fixture(
            directory: directory,
            database: database,
            target: target,
            foreign: foreign,
            state: DatabaseState(database: database),
            targetSourceBytes: Data(contentsOf: targetURL),
            foreignSourceBytes: Data(contentsOf: foreignURL)
        ))
    }

    private func assertFixtureUnchanged(
        _ fixture: Fixture,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(DatabaseState(database: fixture.database), fixture.state, "Export must not change record ownership or persist a temporary study.", file: file, line: line)
        XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true).count, 1, file: file, line: line)
        XCTAssertNil(fixture.database.getStudySet(id: "temp-\(fixture.target.id)"), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.target.filePath)), fixture.targetSourceBytes, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.foreign.filePath)), fixture.foreignSourceBytes, file: file, line: line)
    }

    private func writeSourcePDF(at url: URL, marker: String, pageCount: Int) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 16, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ]
        for pageIndex in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(mediaBox)
            let text = NSAttributedString(string: "\(marker) Page \(pageIndex + 1)", attributes: attributes)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 48, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
    }
}
