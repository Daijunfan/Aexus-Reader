import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import XCTest
import MarginCore
import ReviewEngine
import ReaderEngine

final class FoldedPDFExportTests: XCTestCase {
    func testRotatedSlicesUseOriginalCoordinatesAndExcludeOutsidePixels() throws {
        let directory = try workDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let source = directory.appendingPathComponent("rotations.pdf")
        let media = CGRect(x: 14, y: 22, width: 80, height: 120)
        try pdf(at: source, media: media, count: 4) { ctx, _ in
            let colors: [(CGFloat, CGFloat, CGFloat)] = [(0, 0, 1), (1, 1, 0), (1, 0, 0), (0, 1, 0)]
            for (i, color) in colors.enumerated() {
                ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
                ctx.fill(CGRect(x: media.minX + CGFloat(i % 2) * 40, y: media.minY + CGFloat(i / 2) * 60,
                                width: 40, height: 60))
            }
        }
        let rotated = try XCTUnwrap(PDFDocument(url: source))
        for i in 0..<4 {
            let page = try XCTUnwrap(rotated.page(at: i))
            page.rotation = i * 90
            page.setBounds(media.insetBy(dx: 10, dy: 10), for: .cropBox)
        }
        let file = directory.appendingPathComponent("cropped.pdf")
        XCTAssertTrue(rotated.write(to: file))
        let original = try Data(contentsOf: file)
        let fold = PDFReadingFold(title: "Upper halves", bands: (0..<4).map { .init(pageIndex: $0, from: 0, to: 0.5) })
        let doc = MarginDocument(title: "Geometry", filePath: file.path, pageCount: 4, pdfReadingFolds: [fold])
        try db.upsertDocument(doc)

        let visible = directory.appendingPathComponent("visible.png")
        let kept = try FoldedPDFExporter.export(documentID: doc.id, to: visible, database: db, scale: 1)
        XCTAssertEqual(kept.pixelWidth, 100)
        XCTAssertEqual(kept.pixelHeight, 160)
        let lower = try bitmap(at: visible)
        // The narrow 0°/180° pages are centered in the long image.
        for (y, left, right) in [(25, 0x0000FF, 0xFFFF00), (65, 0xFFFF00, 0x00FF00),
                                 (105, 0x00FF00, 0xFF0000), (145, 0xFF0000, 0x0000FF)] {
            XCTAssertEqual(rgb(in: lower, x: 35, y: y), left)
            XCTAssertEqual(rgb(in: lower, x: 65, y: y), right)
        }
        XCTAssertEqual(rgb(in: lower, x: 4, y: 25), 0xFFFFFF)
        let hidden = directory.appendingPathComponent("upper.png")
        _ = try FoldedPDFExporter.export(documentID: doc.id, foldID: fold.id, to: hidden, database: db, scale: 1)
        let upper = try bitmap(at: hidden)
        XCTAssertEqual(rgb(in: upper, x: 35, y: 25), 0xFF0000)
        XCTAssertEqual(rgb(in: upper, x: 65, y: 25), 0x00FF00)

        let out = directory.appendingPathComponent("visible.pdf")
        _ = try FoldedPDFExporter.export(documentID: doc.id, to: out, database: db, scale: 1)
        let result = try XCTUnwrap(PDFDocument(url: out))
        let sizes = (0..<result.pageCount).compactMap { result.page(at: $0)?.bounds(for: .mediaBox).size }
        XCTAssertEqual(sizes, [CGSize(width: 60, height: 50), CGSize(width: 100, height: 30),
                               CGSize(width: 60, height: 50), CGSize(width: 100, height: 30)])
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    @MainActor
    func testHiddenTextAndInkScopeAndAtomicFailure() throws {
        let directory = try workDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let source = directory.appendingPathComponent("source.pdf")
        try pdf(at: source, media: CGRect(x: 0, y: 0, width: 200, height: 200), count: 3) { ctx, index in
            let text = ["SECRET-ALPHA", "CHAPTER-BETA", "INTACT-TEXT"][index]
            let label = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
            ])
            ctx.textPosition = CGPoint(x: 10, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(label), ctx)
        }
        let partial = PDFReadingFold(title: "Middle", bands: [.init(pageIndex: 0, from: 0.25, to: 0.75)])
        let chapter = PDFReadingFold(title: "Chapter", bands: [.init(pageIndex: 1, from: 0, to: 1)])
        let doc = MarginDocument(title: "Source", filePath: source.path, pageCount: 3, pdfReadingFolds: [partial, chapter])
        let study = StudySet(title: "Study", documentIDs: [doc.id])
        try db.upsertDocument(doc)
        try db.upsertStudySet(study)
        for (owner, y) in [("", 20.0), (study.id, 36.0)] {
            let annotation = PageAnnotation(studySetID: owner, documentID: doc.id, pageIndex: 0, kind: .inkPen,
                                           points: [.init(x: 20, y: y), .init(x: 100, y: y)],
                                           rect: .init(x: 20, y: y - 3, width: 80, height: 6),
                                           colorIndex: 2, lineWidth: 6)
            try db.upsertAnnotation(annotation)
        }
        for (name, owner) in [("standalone", nil), ("study", study.id)] as [(String, String?)] {
            let url = directory.appendingPathComponent(name).appendingPathExtension("png")
            let summary = try FoldedPDFExporter.export(documentID: doc.id, studySetID: owner, to: url, database: db, scale: 1)
            XCTAssertEqual(summary.pixelHeight, 300)
            let image = try bitmap(at: url)
            XCTAssertEqual(rgb(in: image, x: 50, y: 80) == 0xFFFFFF, owner != nil)
            XCTAssertEqual(rgb(in: image, x: 50, y: 64) == 0xFFFFFF, owner == nil)
        }
        let out = directory.appendingPathComponent("kept.pdf")
        ExportCoordinator.installBridgeHandlers()
        let exportFromReadingMenu = try XCTUnwrap(ReaderEngineBridgeRegistry.shared.exportPDFFold)
        try exportFromReadingMenu(doc.id, nil, nil, out, db)
        let visible = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(visible.pageCount, 2)
        XCTAssertTrue(visible.string?.contains("INTACT-TEXT") == true)
        XCTAssertFalse(visible.string?.contains("SECRET-ALPHA") == true)
        XCTAssertFalse(visible.string?.contains("CHAPTER-BETA") == true)
        let band = directory.appendingPathComponent("chapter.pdf")
        _ = try FoldedPDFExporter.export(documentID: doc.id, foldID: chapter.id, to: band, database: db)
        let selected = try XCTUnwrap(PDFDocument(url: band))
        XCTAssertEqual(selected.pageCount, 1)
        XCTAssertTrue(selected.string?.contains("CHAPTER-BETA") == true)

        let bytes = try Data(contentsOf: out)
        XCTAssertThrowsError(try FoldedPDFExporter.export(documentID: doc.id, foldID: UUID(), to: out, database: db))
        XCTAssertEqual(try Data(contentsOf: out), bytes)
        let alias = directory.appendingPathComponent("alias.pdf")
        try FileManager.default.linkItem(at: source, to: alias)
        XCTAssertThrowsError(try FoldedPDFExporter.export(documentID: doc.id, to: alias, database: db))
    }

    private func workDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pdf(at url: URL, media: CGRect, count: Int, draw: (CGContext, Int) -> Void) throws {
        var box = media
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for index in 0..<count {
            ctx.beginPDFPage(nil)
            draw(ctx, index)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func bitmap(at url: URL) throws -> CGContext {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
    }

    private func rgb(in bitmap: CGContext, x: Int, y: Int) -> Int {
        guard x >= 0, y >= 0, x < bitmap.width, y < bitmap.height, let bytes = bitmap.data else { return -1 }
        let p = bytes.advanced(by: y * bitmap.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
        return Int(p[0]) << 16 | Int(p[1]) << 8 | Int(p[2])
    }
}
