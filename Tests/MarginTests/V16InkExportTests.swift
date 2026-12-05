import AppKit
import CoreGraphics
import PDFKit
import XCTest
import MarginCore
import ReviewEngine

@MainActor
final class V16InkExportTests: XCTestCase {
    func testSinglePointInkAndHighlighterSurviveEditableAndFlattenedExports() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-dot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.pdf")
        var media = CGRect(x: 0, y: 0, width: 300, height: 400)
        let consumer = try XCTUnwrap(CGDataConsumer(url: source as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(media)
        context.endPDFPage()
        context.closePDF()
        let original = try Data(contentsOf: source)
        let document = MarginDocument(title: "Single point", filePath: source.path, pageCount: 1)
        let marks = [
            PageAnnotation(studySetID: "", documentID: document.id, pageIndex: 0, kind: .inkPen,
                           points: [CodablePoint(x: 80, y: 90)], colorIndex: 2, lineWidth: 16),
            PageAnnotation(studySetID: "", documentID: document.id, pageIndex: 0, kind: .highlighterStroke,
                           points: [CodablePoint(x: 170, y: 230)], colorIndex: 4, lineWidth: 24, opacity: 0.3)
        ]
        for selectedMarks in [[marks[0]], [marks[1]], marks] {
        for margin in [false, true] {
            for mode in [AnnotatedPDFExportOptions.OutputMode.editableAnnotations, .flattened] {
                let suffix = "\(selectedMarks.map(\.kind.rawValue).joined(separator: "-"))-\(margin)-\(mode.rawValue)"
                let output = directory.appendingPathComponent("dots-\(suffix).pdf")
                let baseline = directory.appendingPathComponent("empty-\(suffix).pdf")
                let options = AnnotatedPDFExportOptions(includeMarginColumn: margin,
                    includeExcerpts: false, includePageAnnotations: true, outputMode: mode)
                let summary = try AnnotatedPDFExporter.exportAnnotatedPDF(document: document,
                    excerpts: [], annotations: selectedMarks, to: output, options: options)
                _ = try AnnotatedPDFExporter.exportAnnotatedPDF(document: document,
                    excerpts: [], annotations: [], to: baseline, options: options)
                XCTAssertEqual(summary.bakedStrokeCount, selectedMarks.count, suffix)
                let pdf = try XCTUnwrap(PDFDocument(url: output))
                let empty = try XCTUnwrap(PDFDocument(url: baseline))
                let page = try XCTUnwrap(pdf.page(at: 0))
                let blankPage = try XCTUnwrap(empty.page(at: 0))
                if mode == .editableAnnotations {
                    XCTAssertEqual(page.annotations.filter { $0.type == "Circle" }.count, selectedMarks.count, suffix)
                } else {
                    XCTAssertTrue(page.annotations.isEmpty, suffix)
                }
                let actualPixels = try raster(page), blankPixels = try raster(blankPage)
                XCTAssertEqual(actualPixels.count, blankPixels.count, suffix)
                let changed = zip(actualPixels, blankPixels).filter { abs(Int($0.0) - Int($0.1)) > 12 }.count
                XCTAssertGreaterThan(changed, 100, "Each stored dot must affect visible exported pixels: \(suffix)")
            }
        }
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    private func raster(_ page: PDFPage) throws -> [UInt8] {
        let box = page.bounds(for: .mediaBox)
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(ceil(box.width * 2)),
            height: Int(ceil(box.height * 2)), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: 2, y: 2)
        page.draw(with: .mediaBox, to: context)
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }
}
