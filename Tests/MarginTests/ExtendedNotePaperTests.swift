import AppKit
import CoreText
import ImageIO
import MarginCore
import PDFKit
@testable import ReaderEngine
import UniformTypeIdentifiers
import XCTest

final class ExtendedNotePaperTests: XCTestCase {
    func testSharedPaperMetricsSelectableTextEmbeddedImageAndHiddenContent() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("picture.png")
        try writeImage(image)
        let text = CommentBlock(content: "Selected text can be copied.")
        let markdown = CommentBlock(kind: .markdown, content: "**Strong** and ordinary")
        let formula = CommentBlock(kind: .latex, content: #"\frac{x^2}{\sqrt{2}}"#)
        let picture = CommentBlock(kind: .image, content: "Caption", imagePath: image.path)
        var note = PDFExtendedNote(documentID: "doc", pageIndex: 0, anchor: .init(x: 0, y: 0.5),
                                   blocks: [text, markdown, formula, picture],
                                   strokes: [.init(points: [.init(x: 10, y: 120), .init(x: 301, y: 300)], colorIndex: 8)])
        let width: CGFloat = 320
        let frames = PDFExtendedNoteRenderer.blockFrames(of: note, width: width)
        let ordered = try note.blocks.map { try XCTUnwrap(frames[$0.id]) }
        for (a, b) in zip(ordered, ordered.dropFirst()) { XCTAssertLessThan(a.maxY, b.minY) }
        XCTAssertGreaterThan(ordered[2].height, 20)
        let height = PDFExtendedNoteRenderer.height(of: note, width: width)
        XCTAssertGreaterThan(height, 300)
        XCTAssertEqual(PDFExtendedNoteRenderer.inkScale(of: note, width: width), 1)
        XCTAssertLessThan(PDFExtendedNoteRenderer.inkScale(of: note, width: 100), 0.34)
        let page = try XCTUnwrap(PDFDocument(data: pageData(note, width: width))?.page(at: 0))
        XCTAssertTrue(page.string?.contains(text.content) == true)
        XCTAssertTrue(page.string?.contains("Strong and ordinary") == true)
        XCTAssertTrue(page.string?.contains("Caption") == true)
        XCTAssertEqual(page.bounds(for: .mediaBox).height, height, accuracy: 0.1)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
                                             bytesPerRow: Int(width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        PDFExtendedNoteRenderer.draw(note, in: CGRect(x: 0, y: 0, width: width, height: height), context: bitmap)
        let bytes = try XCTUnwrap(bitmap.data?.assumingMemoryBound(to: UInt8.self))
        let magenta = (0..<(Int(width) * Int(height))).filter {
            bytes[$0 * 4] > 205 && bytes[$0 * 4 + 1] < 60 && bytes[$0 * 4 + 2] > 205
        }.count
        XCTAssertGreaterThan(magenta, 20)
        let editable = try XCTUnwrap(PDFDocument(data: pageData(note, width: width, textAndInk: false))?.page(at: 0)?.string)
        XCTAssertFalse(editable.contains(text.content))
        XCTAssertTrue(editable.contains("Caption"))
        note.mode = .collapsed
        XCTAssertEqual(PDFExtendedNoteRenderer.height(of: note, width: width), 26)
        let hidden = try XCTUnwrap(PDFDocument(data: pageData(note, width: width))?.page(at: 0)?.string)
        XCTAssertFalse(hidden.contains(text.content))
        XCTAssertFalse(hidden.contains("Caption"))
        XCTAssertTrue(PDFExtendedNoteRenderer.blockFrames(of: note, width: width).isEmpty)
        note.mode = .embedded
        note.strokes = []
        note.blocks = [.init(content: String(repeating: "Wrapped text on a paper note.\n", count: 38))]
        let expanded = PDFExtendedNoteRenderer.height(of: note, width: 100)
        note.blocks = [.init(content: "Short")]
        XCTAssertGreaterThan(expanded, PDFExtendedNoteRenderer.height(of: note, width: 100) * 4)
    }

    @MainActor
    func testEditingAndDrawingThroughAnOffscreenPDFKitPaper() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source.pdf")
        let media = dir.appendingPathComponent("image.png")
        try writeImage(media)
        var box = CGRect(x: 0, y: 0, width: 380, height: 380)
        let pdfContext = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &box, nil))
        pdfContext.beginPDFPage(nil)
        pdfContext.setFillColor(CGColor(gray: 1, alpha: 1))
        pdfContext.fill(box)
        pdfContext.endPDFPage()
        pdfContext.closePDF()
        let db = try MarginDatabase(path: dir.appendingPathComponent("test.sqlite").path)
        let document = MarginDocument(title: "Draft", filePath: source.path)
        try db.upsertDocument(document)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(document)
        defer { MarginUndoManager.shared.clearHistory(forDocumentID: document.id) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let note = try store.savePDFExtendedNote(.init(documentID: document.id, pageIndex: 0,
                                                        anchor: .init(x: 0.24, y: 0.82), minimumHeight: 165))
        let frame = CGRect(x: 0, y: 0, width: 720, height: 790)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let root = NSView(frame: frame)
        window.contentView = root
        let pdf = MarginInteractivePDFView(frame: frame)
        root.addSubview(pdf)
        let overlay = ReaderPDFExtendedNoteOverlay(frame: frame)
        root.addSubview(overlay)
        let presentation = try XCTUnwrap(ReaderPDFFoldPresentation(url: source, folds: [], notes: [note]))
        pdf.displayMode = .singlePageContinuous
        pdf.displaysPageBreaks = false
        pdf.foldPresentation = presentation
        pdf.document = presentation.output
        pdf.autoScales = false
        pdf.scaleFactor = 1
        pdf.layoutDocumentView()
        root.layoutSubtreeIfNeeded()
        overlay.update(store: store, document: document, notes: [note], in: pdf)
        overlay.updateFrames()
        let paper = try XCTUnwrap(overlay.subviews.compactMap { $0 as? ReaderPDFNotePaper }.first)
        let sourcePage = try XCTUnwrap(presentation.source.page(at: 0))
        let plan = PDFExtendedPagePlan(page: sourcePage, pageIndex: 0,
                                       folds: .init(folds: [], pageCount: 1), notes: [note])
        let paperPoints = try XCTUnwrap(plan.placements.first { $0.noteID == note.id }?.frame.width)
        let displayedScale = paper.bounds.width / paperPoints
        XCTAssertTrue(paper.frame.intersects(overlay.bounds))
        XCTAssertNil(overlay.hitTest(CGPoint(x: frame.minX + 1, y: frame.minY + 1)))
        XCTAssertFalse(window.isVisible)

        func event(_ type: NSEvent.EventType, _ pos: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: paper.convert(pos, to: nil), modifierFlags: [],
                                            timestamp: 1, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 0.6))
        }
        func stored() throws -> PDFExtendedNote { try XCTUnwrap(db.pdfExtendedNote(id: note.id)) }
        func typeText(_ text: String) throws {
            let responder = try XCTUnwrap(window.firstResponder as? NSTextView)
            responder.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(paper.finishText())
        }

        let at = CGPoint(x: 40, y: 60)
        XCTAssertTrue(root.hitTest(root.convert(at, from: paper)) === paper)
        paper.mouseDown(with: try event(.leftMouseDown, at))
        try typeText("An editable note")
        XCTAssertEqual(try stored().blocks.first?.content, "An editable note")
        let menu = try XCTUnwrap(paper.menu(for: event(.rightMouseDown, CGPoint(x: 16, y: 12))))
        let addFormula = try XCTUnwrap(menu.item(withTitle: "添加公式"))
        XCTAssertTrue(app.sendAction(try XCTUnwrap(addFormula.action), to: addFormula.target, from: addFormula))
        try typeText(#"\frac{1}{3}"#)
        paper.insertImage(from: media)
        var changed = try stored()
        XCTAssertEqual(changed.blocks.map(\.kind), [.plainText, .latex, .image])
        let imagePath = try XCTUnwrap(changed.blocks.last?.imagePath)
        XCTAssertNotEqual(imagePath, media.path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: imagePath)), try Data(contentsOf: media))

        func press(_ id: String) throws {
            func locate(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.accessibilityIdentifier() == "reader.extendedNote.\(id)" { return button }
                return view.subviews.lazy.compactMap(locate).first
            }
            try XCTUnwrap(locate(paper)).performClick(nil)
        }
        try press("pencil.tip")
        paper.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 39, y: 110)))
        paper.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 98, y: 149)))
        paper.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 150, y: 134)))
        changed = try stored()
        let stroke = try XCTUnwrap(changed.strokes.first)
        XCTAssertEqual(stroke.points.count, 3)
        XCTAssertEqual(stroke.points[0].x, 39 / displayedScale, accuracy: 0.1)
        XCTAssertEqual(stroke.points[0].y, 110 / displayedScale, accuracy: 0.1)
        paper.setMode(.margin)
        XCTAssertEqual(try stored().strokes, [stroke])
        paper.setMode(.embedded)
        try press("eraser")
        paper.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 90, y: 105)))
        paper.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: 90, y: 157)))
        paper.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 90, y: 157)))
        XCTAssertTrue(try stored().strokes.isEmpty)
        XCTAssertEqual(try stored().blocks.count, 3)

        paper.beginDefaultEditing()
        let editing = try XCTUnwrap(window.firstResponder as? NSTextView)
        editing.insertText("Local draft", replacementRange: NSRange(location: 0, length: (editing.string as NSString).length))
        var external = try stored()
        external.blocks[0].content = "Remote revision"
        let remote = try db.savePDFExtendedNote(external)
        paper.update(remote, scale: displayedScale)
        XCTAssertTrue(paper.finishText())
        let merged = try stored()
        XCTAssertEqual(Array(merged.blocks.prefix(2).map(\.content)), ["Remote revision", "Local draft"])
        XCTAssertEqual(merged.blocks.count, 4)
        paper.setMode(.collapsed)
        XCTAssertEqual(try stored().mode, .collapsed)
        XCTAssertEqual(try stored().blocks, merged.blocks)
        paper.deleteNote()
        XCTAssertNil(try db.pdfExtendedNote(id: note.id))
        XCTAssertFalse(window.isVisible)
    }

    private func pageData(_ note: PDFExtendedNote, width: CGFloat, textAndInk: Bool = true) throws -> Data {
        let data = NSMutableData()
        var rect = CGRect(x: 0, y: 0, width: width, height: PDFExtendedNoteRenderer.height(of: note, width: width))
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, nil))
        context.beginPDFPage(nil)
        PDFExtendedNoteRenderer.draw(note, in: rect, context: context, includingEditableContent: textAndInk)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private func writeImage(_ url: URL) throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 120,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        image.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        let sink = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(sink, try XCTUnwrap(image.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(sink))
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
