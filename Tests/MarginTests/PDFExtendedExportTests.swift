import AppKit
import CoreText
import PDFKit
import XCTest
import MarginCore
import ReaderEngine
import ReviewEngine
import MarginUI
import ImageIO
import UniformTypeIdentifiers

final class PDFExtendedExportTests: XCTestCase {
    func testReadingPDFAndPNGReflowTheSameNoteWithoutDuplicatingSourceWords() throws {
        try withLibrary { db, doc, folder in
            let paper = try db.savePDFExtendedNote(PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.4, y: 0.5),
                                      blocks: [CommentBlock(content: "PAPER WORDS")], minimumHeight: 100))
            let path = folder.appendingPathComponent("visible.pdf")
            let png = folder.appendingPathComponent("visible.png")
            for mode: PDFExtendedNote.Mode in [.embedded, .margin, .collapsed] {
                var note = try XCTUnwrap(db.pdfExtendedNote(id: paper.id))
                note.mode = mode
                _ = try db.savePDFExtendedNote(note)
                _ = try FoldedPDFExporter.export(documentID: doc.id, to: path, database: db, scale: 1)
                let image = try FoldedPDFExporter.export(documentID: doc.id, to: png, database: db, scale: 1)
                let result = try XCTUnwrap(PDFDocument(url: path))
                let page = try XCTUnwrap(result.page(at: 0))
                let box = page.bounds(for: .mediaBox)
                let content = page.string ?? ""
                XCTAssertEqual(content.components(separatedBy: "UPPER WORDS").count, 2, "\(mode) \(content)")
                XCTAssertEqual(content.components(separatedBy: "LOWER WORDS").count, 2, "\(mode) \(content)")
                XCTAssertEqual(content.contains("PAPER WORDS"), mode != .collapsed)
                XCTAssertEqual(Int(ceil(box.width)), image.pixelWidth)
                XCTAssertEqual(Int(ceil(box.height)), image.pixelHeight)
                if mode == .margin {
                    XCTAssertGreaterThan(box.width, 400)
                    XCTAssertEqual(box.height, 400, accuracy: 0.1)
                } else {
                    XCTAssertEqual(box.width, 400, accuracy: 0.1)
                    XCTAssertEqual(box.height, mode == .embedded ? 500 : 426, accuracy: 0.1)
                }
                let lower = try XCTUnwrap(result.findString("LOWER WORDS", withOptions: []).first)
                let upper = try XCTUnwrap(result.findString("UPPER WORDS", withOptions: []).first)
                XCTAssertLessThan(lower.bounds(for: page).midY, upper.bounds(for: page).midY)
            }
            var note = try XCTUnwrap(db.pdfExtendedNote(id: paper.id))
            note.mode = .embedded
            _ = try db.savePDFExtendedNote(note)
            let fold = PDFReadingFold(title: "Middle", bands: [.init(pageIndex: 0, from: 0.3, to: 0.7)])
            _ = try db.changePDFReadingFolds(documentID: doc.id, change: .save(fold))
            _ = try FoldedPDFExporter.export(documentID: doc.id, to: path, database: db, scale: 1)
            let folded = try XCTUnwrap(PDFDocument(url: path)?.string)
            XCTAssertFalse(folded.contains("PAPER WORDS"))
            XCTAssertFalse(folded.contains("MIDDLE HIDDEN"))
            XCTAssertTrue(folded.contains("UPPER WORDS"))
            _ = try FoldedPDFExporter.export(documentID: doc.id, foldID: fold.id, to: path, database: db)
            let band = try XCTUnwrap(PDFDocument(url: path)?.string)
            XCTAssertTrue(band.contains("PAPER WORDS"))
            XCTAssertTrue(band.contains("MIDDLE HIDDEN"))
            XCTAssertFalse(band.contains("UPPER WORDS"))
        }
    }

    func testEditableNotesAndSourceAnnotationsAreTransportedWithAndWithoutMarginColumn() throws {
        try withLibrary { db, doc, folder in
            let ss = StudySet(title: "Study scope", documentIDs: [doc.id], activeDocumentID: doc.id)
            try db.upsertStudySet(ss)
            _ = try db.savePDFExtendedNote(PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.5, y: 0.7),
                                                          blocks: [CommentBlock(content: "PRIVATE")]))
            let note = PDFExtendedNote(documentID: doc.id, studySetID: ss.id, pageIndex: 0, anchor: .init(x: 0.4, y: 0.5),
                                      blocks: [CommentBlock(content: "EDITABLE BODY")],
                                      strokes: [.init(points: [.init(x: 20, y: 60), .init(x: 70, y: 70)], width: 3)])
            _ = try db.savePDFExtendedNote(note)
            try db.upsertExcerpt(Excerpt(studySetID: ss.id, documentID: doc.id, pageIndex: 0, text: "UPPER WORDS", rects: [.init(x: 10, y: 315, width: 95, height: 18)]))
            let output = folder.appendingPathComponent("editable.pdf")
            for margin in [false,true] {
                var options = ExportRequestOptions(documentID: doc.id)
                options.pdfOptions = .init(pageSelection: .annotatedPagesOnly, includeMarginColumn: margin, outputMode: .editableAnnotations)
                _ = try ExportCoordinator.exportWithReport(format: .annotatedPDF, studySetID: ss.id, destinationURL: output, database: db, options: options)
                let page = try XCTUnwrap(PDFDocument(url: output)?.page(at: 0))
                XCTAssertEqual(page.bounds(for: .mediaBox).height, 496, accuracy: 0.1)
                let body = page.annotations.filter { $0.type == "FreeText" && $0.contents == "EDITABLE BODY" }
                XCTAssertEqual(body.count, 1, "margin=\(margin) annotations=\(page.annotations.map { $0.type ?? "" })")
                XCTAssertTrue(page.annotations.contains { $0.type == "Ink" })
                XCTAssertTrue(page.annotations.contains { $0.type == "Highlight" && $0.bounds.midY > 400 })
                XCTAssertFalse((page.string ?? "").contains("PRIVATE"))
            }
            var source = ExportRequestOptions(documentID: doc.id)
            source.pdfOptions = .init(outputMode: .source)
            _ = try ExportCoordinator.exportWithReport(format: .annotatedPDF, studySetID: ss.id, destinationURL: output, database: db, options: source)
            XCTAssertEqual(try Data(contentsOf: output), try Data(contentsOf: URL(fileURLWithPath: doc.filePath)))
        }
    }

    func testRotatedLinkAndInkFollowTheTwoSourceSlices() throws {
        try withLibrary { db, doc, folder in
            let url = URL(fileURLWithPath: doc.filePath)
            let source = try XCTUnwrap(PDFDocument(url: url))
            let original = try XCTUnwrap(source.page(at: 0))
            original.rotation = 90
            original.setBounds(CGRect(x: 10, y: 20, width: 340, height: 360), for: .cropBox)
            let link = PDFAnnotation(bounds: CGRect(x: 40, y: 180, width: 40, height: 16), forType: .link, withProperties: nil)
            link.url = URL(string: "https://example.org/note")
            original.addAnnotation(link)
            XCTAssertTrue(source.write(to: url))
            let note = PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.5, y: 0.5), minimumHeight: 120)
            _ = try db.savePDFExtendedNote(note)
            let pen = PageAnnotation(studySetID: "", documentID: doc.id, pageIndex: 0, kind: .inkPen,
                                     points: [.init(x: 30, y: 150), .init(x: 330, y: 150)],
                                     rect: .init(x: 30, y: 148, width: 300, height: 4))
            let out = folder.appendingPathComponent("rotated.pdf")
            _ = try AnnotatedPDFExporter.exportAnnotatedPDF(document: doc, excerpts: [], annotations: [pen], extendedNotes: [note],
                                                          to: out, options: .init(includeMarginColumn: false, outputMode: .editableAnnotations))
            let result = try XCTUnwrap(PDFDocument(url: out)?.page(at: 0))
            XCTAssertEqual(result.bounds(for: .mediaBox).size, CGSize(width: 360, height: 460))
            let transformedLink = try XCTUnwrap(result.annotations.first { $0.url == link.url })
            XCTAssertEqual(transformedLink.bounds, CGRect(x: 160, y: 390, width: 16, height: 40))
            let fragments = result.annotations.filter { $0.type == "Ink" }
            XCTAssertEqual(fragments.count, 2)
            let paths = fragments.flatMap { annotation in
                (annotation.paths ?? []).map { $0.bounds.offsetBy(dx: annotation.bounds.minX, dy: annotation.bounds.minY) }
            }.sorted { $0.minY < $1.minY }
            XCTAssertEqual(paths.count, 2)
            if paths.count == 2 {
                XCTAssertEqual(paths[0].maxY, 150, accuracy: 0.01)
                XCTAssertEqual(paths[1].minY, 270, accuracy: 0.01)
            }
        }
    }

    @MainActor
    func testOffscreenReaderSnapshotRetainsTheMountedNoteAbovePDFKit() throws {
        try withLibrary { db, doc, folder in
            let source = folder.appendingPathComponent("marker.png")
            let g = try XCTUnwrap(CGContext(data: nil, width: 48, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.setFillColor(CGColor(red: 0.93, green: 0.04, blue: 0.90, alpha: 1))
            g.fill(CGRect(x: 0, y: 0, width: 48, height: 36))
            let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(writer, try XCTUnwrap(g.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(writer))

            let note = try db.savePDFExtendedNote(PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.3, y: 0.85),
                                                       blocks: [CommentBlock(kind: .image, imagePath: source.path)]))
            let store = MarginWorkspaceStore(database: db)
            let output = folder.appendingPathComponent("viewport.png")
            let report = try HeadlessUISnapshotEngine.renderSnapshot(scene: .documentReader, theme: .lightWhite, store: store,
                                              size: .init(width: 1000, height: 760), scale: 1, outputPNGURL: output)
            let frame = try XCTUnwrap(report.elements.first { $0.identifier == "reader.extendedNote." + note.id })
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: output)))
            let patch = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: source)))
            let magenta = try XCTUnwrap(patch.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(magenta.redComponent - magenta.greenComponent, 0.4)
            var marker = 0
            for y in stride(from: max(0, Int(frame.y)), to: min(bitmap.pixelsHigh, Int(frame.y + frame.height)), by: 2) {
                for x in stride(from: max(0, Int(frame.x)), to: min(bitmap.pixelsWide, Int(frame.x + frame.width)), by: 2) {
                    if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                       abs(c.redComponent - magenta.redComponent) < 0.04,
                       abs(c.greenComponent - magenta.greenComponent) < 0.04,
                       abs(c.blueComponent - magenta.blueComponent) < 0.04 { marker += 1 }
                }
            }
            XCTAssertGreaterThan(marker, 100, "The PDF raster must not cover the mounted note's image")
        }
    }

    private func withLibrary(_ check: (MarginDatabase, MarginDocument, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("source.pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (text, y) in [("UPPER WORDS", 320), ("MIDDLE HIDDEN", 185), ("LOWER WORDS", 70)] {
            context.textPosition = CGPoint(x: 18, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)])), context)
        }
        context.endPDFPage()
        context.closePDF()
        let db = try MarginDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Source", filePath: file.path, pageCount: 1)
        try db.upsertDocument(doc)
        try check(db, doc, dir)
    }
}
