import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
import MarginCore
import ReviewEngine

/// End-to-end PDF contracts use real temporary source PDFs with distinct page text.
/// These tests do not invoke the CLI, activate an application, or touch user documents.
@MainActor
final class V14ExportContractTests: XCTestCase {
    private struct Fixture {
        let directory: URL
        let document: MarginDocument
        let excerpts: [Excerpt]
        let annotations: [PageAnnotation]
        let sourceBytes: Data
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-pdf-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.pdf")
        try writeSource(at: sourceURL)
        let sourcePDF = try XCTUnwrap(PDFDocument(url: sourceURL))
        let originalNote = PDFAnnotation(bounds: CGRect(x: 28, y: 280, width: 18, height: 18), forType: .text, withProperties: nil)
        originalNote.contents = "OriginalSourceAnnotationV14"
        try XCTUnwrap(sourcePDF.page(at: 1)).addAnnotation(originalNote)
        XCTAssertTrue(sourcePDF.write(to: sourceURL))
        let document = MarginDocument(title: "Source contract", filePath: sourceURL.path, pageCount: 3)
        let excerpt = Excerpt(
            studySetID: "", documentID: document.id, pageIndex: 0,
            text: "InjectedReaderHighlightV14",
            rects: [CodableRect(x: 40, y: 350, width: 180, height: 22)],
            commentText: "InjectedReaderCommentV14"
        )
        let ink = PageAnnotation(
            studySetID: "", documentID: document.id, pageIndex: 2, kind: .inkPen,
            points: [CodablePoint(x: 50, y: 220), CodablePoint(x: 110, y: 245), CodablePoint(x: 180, y: 215)],
            rect: CodableRect(x: 50, y: 215, width: 130, height: 30),
            colorIndex: 2, lineWidth: 3
        )
        try body(Fixture(
            directory: directory, document: document, excerpts: [excerpt], annotations: [ink],
            sourceBytes: Data(contentsOf: sourceURL)
        ))
    }

    private func export(
        _ fixture: Fixture,
        name: String,
        mode: AnnotatedPDFExportOptions.OutputMode,
        selection: AnnotatedPDFExportOptions.PageSelection = .allPages,
        renderMarks: Bool = true
    ) throws -> (PDFDocument, AnnotatedPDFExportSummary) {
        let url = fixture.directory.appendingPathComponent(name + ".pdf")
        let summary = try AnnotatedPDFExporter.exportAnnotatedPDF(
            document: fixture.document, excerpts: fixture.excerpts, annotations: fixture.annotations,
            to: url,
            options: AnnotatedPDFExportOptions(
                pageSelection: selection, includeMarginColumn: false,
                includeExcerpts: renderMarks, includePageAnnotations: renderMarks,
                outputMode: mode
            )
        )
        return (try XCTUnwrap(PDFDocument(url: url)), summary)
    }

    func testSourceModePreservesExactOriginalWithoutInjectingReaderNotes() throws {
        try withFixture { fixture in
            let (pdf, summary) = try export(fixture, name: "source-export", mode: .source)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: summary.outputPath)), fixture.sourceBytes)
            XCTAssertEqual(pdf.pageCount, 3)
            XCTAssertEqual(summary.bakedExcerptCount, 0)
            XCTAssertEqual(summary.bakedStrokeCount, 0)
            XCTAssertFalse(summary.includedMarginColumn)
            let contents = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations.compactMap(\.contents) ?? [] }.joined(separator: "\n")
            XCTAssertTrue(contents.contains("OriginalSourceAnnotationV14"))
            XCTAssertFalse(contents.contains("InjectedReader"))
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.document.filePath)), fixture.sourceBytes)
        }
    }

    func testEditableModePreservesPagesSourceAnnotationsAndInjectedMarks() throws {
        try withFixture { fixture in
            let (pdf, summary) = try export(fixture, name: "editable", mode: .editableAnnotations)
            XCTAssertEqual(pdf.pageCount, 3)
            XCTAssertEqual(summary.exportedPageCount, 3)
            XCTAssertEqual(summary.bakedExcerptCount, 1)
            XCTAssertEqual(summary.bakedStrokeCount, 1)
            XCTAssertTrue(try XCTUnwrap(pdf.page(at: 0)).annotations.contains { $0.type == "Highlight" })
            XCTAssertTrue(try XCTUnwrap(pdf.page(at: 2)).annotations.contains { $0.type == "Ink" })
            XCTAssertTrue(try XCTUnwrap(pdf.page(at: 1)).annotations.contains { $0.contents == "OriginalSourceAnnotationV14" })
            try assertPageIdentity(pdf, sourcePageNumbers: [1, 2, 3])
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.document.filePath)), fixture.sourceBytes)
        }
    }

    func testFlattenedModeBurnsMarksIntoContentInsteadOfDeletingThem() throws {
        try withFixture { fixture in
            let source = try XCTUnwrap(PDFDocument(data: fixture.sourceBytes))
            let (pdf, summary) = try export(fixture, name: "flattened", mode: .flattened)
            XCTAssertEqual(summary.exportedPageCount, 3)
            try assertPageIdentity(pdf, sourcePageNumbers: [1, 2, 3])
            for pageIndex in 0..<pdf.pageCount {
                XCTAssertTrue(try XCTUnwrap(pdf.page(at: pageIndex)).annotations.isEmpty, "Flattened page \(pageIndex + 1) must have no editable annotations.")
            }
            // Source page 1 has no native annotation. A surviving rendered change
            // proves that removing the editable object did not discard the highlight.
            let originalPixels = try raster(try XCTUnwrap(source.page(at: 0)))
            let flattenedPixels = try raster(try XCTUnwrap(pdf.page(at: 0)))
            XCTAssertEqual(originalPixels.count, flattenedPixels.count)
            XCTAssertNotEqual(originalPixels, flattenedPixels, "Flattened highlight must remain visible in page content.")
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.document.filePath)), fixture.sourceBytes)
        }
    }

    func testUnicodePageRangeExportsExactlyRequestedPagesInEveryMode() throws {
        try withFixture { fixture in
            for mode in AnnotatedPDFExportOptions.OutputMode.allCases {
                let (pdf, summary) = try export(
                    fixture, name: "subset-\(mode.rawValue)", mode: mode,
                    selection: .pageRangeExpression("３，１－１，３")
                )
                XCTAssertEqual(summary.exportedPageCount, 2, mode.rawValue)
                try assertPageIdentity(pdf, sourcePageNumbers: [1, 3])
                XCTAssertFalse(pdf.string?.contains("SourcePageV14_2") == true, "Unselected content must not leak into a selected-range export.")
            }
        }
    }

    func testInvalidRangeFailsWithoutReplacingExistingDestination() throws {
        try withFixture { fixture in
            let destination = fixture.directory.appendingPathComponent("keep-existing.pdf")
            let sentinel = Data("ExistingExportMustSurvive".utf8)
            try sentinel.write(to: destination)
            for range in ["", "1,4", "3-1", "1,,2", "-1", "2-", "1-2-3", "one", "1,2junk"] {
                XCTAssertThrowsError(try AnnotatedPDFExporter.exportAnnotatedPDF(
                    document: fixture.document, excerpts: fixture.excerpts, annotations: fixture.annotations,
                    to: destination,
                    options: AnnotatedPDFExportOptions(
                        pageSelection: .pageRangeExpression(range), includeMarginColumn: false,
                        outputMode: .source
                    )
                ), range) { error in
                    guard case AnnotatedPDFExportError.invalidPageRange = error else {
                        return XCTFail("Expected invalid range, got \(error) for \(range)")
                    }
                }
                XCTAssertEqual(try Data(contentsOf: destination), sentinel, range)
            }
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.document.filePath)), fixture.sourceBytes)
        }
    }

    func testAnnotatedPageScopeSurvivesHiddenRenderingLayers() throws {
        try withFixture { fixture in
            let (pdf, summary) = try export(
                fixture, name: "annotated-source", mode: .source,
                selection: .annotatedPagesOnly, renderMarks: false
            )
            XCTAssertEqual(summary.exportedPageCount, 2)
            XCTAssertEqual(summary.bakedExcerptCount, 0)
            XCTAssertEqual(summary.bakedStrokeCount, 0)
            try assertPageIdentity(pdf, sourcePageNumbers: [1, 3])
        }
    }

    func testNoMatchingAnnotatedPagesThrowsWithoutFabricatingFirstPage() throws {
        try withFixture { fixture in
            let destination = fixture.directory.appendingPathComponent("empty-scope.pdf")
            XCTAssertThrowsError(try AnnotatedPDFExporter.exportAnnotatedPDF(
                document: fixture.document, excerpts: [], annotations: [], to: destination,
                options: AnnotatedPDFExportOptions(pageSelection: .annotatedPagesOnly, outputMode: .source)
            )) { error in
                guard case AnnotatedPDFExportError.noPagesSelected = error else {
                    return XCTFail("Expected empty selection error, got \(error)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    private func assertPageIdentity(_ pdf: PDFDocument, sourcePageNumbers: [Int], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(pdf.pageCount, sourcePageNumbers.count, file: file, line: line)
        for (outputIndex, sourceNumber) in sourcePageNumbers.enumerated() {
            let page = try XCTUnwrap(pdf.page(at: outputIndex))
            XCTAssertTrue(page.string?.contains("SourcePageV14_\(sourceNumber)") == true, "Page order/content changed.", file: file, line: line)
            XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 360, height: 480), file: file, line: line)
        }
    }

    private func writeSource(at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 360, height: 480)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 16, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for number in 1...3 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(mediaBox)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 40, y: 410)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "SourcePageV14_\(number)", attributes: attributes)), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func raster(_ page: PDFPage) throws -> Data {
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width), height = Int(box.height), rowBytes = width * 4
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        page.draw(with: .mediaBox, to: context)
        return Data(bytes: try XCTUnwrap(context.data), count: rowBytes * height)
    }
}
