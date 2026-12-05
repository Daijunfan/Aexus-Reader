import AppKit
import CoreText
import PDFKit
import SwiftUI
import XCTest
import MarginCore
@testable import ReaderEngine

@MainActor
final class PDFExtendedToolTests: XCTestCase {
    private func exercise(study: Bool, rotation: Int = 0, _ body: (MarginWorkspaceStore, MarginDocument, MarginInteractivePDFView, NSWindow) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sheet.pdf")
        var box = CGRect(x: 15, y: 20, width: 430, height: 490)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 56, y: 371)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Alpha beta gamma", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 17, nil)
        ])), context)
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 98, y: 124, width: 88, height: 46))
        context.endPDFPage()
        context.closePDF()
        if rotation != 0 {
            let pdf = try XCTUnwrap(PDFDocument(data: Data(contentsOf: file)))
            let page = try XCTUnwrap(pdf.page(at: 0))
            page.rotation = rotation
            page.setBounds(box.insetBy(dx: 8, dy: 11), for: .cropBox)
            XCTAssertTrue(pdf.write(to: file))
        }
        let db = try MarginDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Sheet", filePath: file.path, pageCount: 1)
        try db.upsertDocument(doc)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        let ss = StudySet(title: "Linked", documentIDs: [doc.id], viewMode: .docOnly,
                          autoAddToMindMap: true, autoInsertAsChild: false, autoOCR: false)
        if study { try db.upsertStudySet(ss); store.openStudySet(ss) } else { store.openDocument(doc) }
        defer {
            MarginUndoManager.shared.clearHistory(forDocumentID: doc.id)
            MarginUndoManager.shared.clearHistory(forStudySetID: ss.id)
            ReaderAnnotationSessionController.shared.pendingSelection = nil
        }
        store.readerToolMode = .extendNote
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 1010, height: 790),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func find(_ base: NSView) -> MarginInteractivePDFView? {
            (base as? MarginInteractivePDFView) ?? base.subviews.lazy.compactMap(find).first
        }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if let reader = find(host), reader.readerPageCount == 1, reader.bounds.height > 100 {
                reader.beginManualZoom()
                reader.scaleFactor = 0.95
                reader.layoutDocumentView()
                try await body(store, doc, reader, window)
                XCTAssertFalse(window.isVisible)
                return
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTFail("The native reader did not mount")
    }

    private func drag(_ reader: MarginInteractivePDFView, _ window: NSWindow, page: PDFPage,
                      from start: CGPoint, to end: CGPoint, clicks: Int = 1) throws {
        let startView = reader.convert(start, from: page), endView = reader.convert(end, from: page)
        XCTAssertTrue(reader.hitTest(reader.convert(startView, to: reader.superview)) === reader)
        func event(_ type: NSEvent.EventType, at viewPoint: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: reader.convert(viewPoint, to: nil), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                              context: nil, eventNumber: 1, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
        }
        reader.mouseDown(with: try event(.leftMouseDown, at: startView))
        if end != start { reader.mouseDragged(with: try event(.leftMouseDragged, at: endView)) }
        reader.mouseUp(with: try event(.leftMouseUp, at: endView))
    }

    func testDedicatedToolSelectsExactTextAndReopensItsPaperWithoutDuplicateExcerpt() async throws {
        try await exercise(study: false) { store, doc, reader, window in
            let page = try XCTUnwrap(reader.readerPage(at: 0))
            let a = page.characterBounds(at: 0), end = page.characterBounds(at: 4)
            try self.drag(reader, window, page: page, from: CGPoint(x: a.midX, y: a.midY), to: CGPoint(x: end.midX, y: end.midY))
            let sources = store.database.listDocumentExcerpts(documentID: doc.id)
            XCTAssertEqual(sources.count, 1)
            let source = try XCTUnwrap(sources.first)
            XCTAssertEqual(source.kind, .text)
            XCTAssertEqual(source.text, "Alpha")
            XCTAssertNil(source.linkedNodeID)
            let paper = try XCTUnwrap(store.pdfExtendedNotes.first)
            XCTAssertEqual(paper.sourceExcerptID, source.id)
            let rect = try XCTUnwrap(source.rects.first).cgRect
            let media = reader.readerMediaBox(for: page)
            XCTAssertEqual(rect.minX, a.minX, accuracy: 2)
            XCTAssertEqual(rect.maxX, end.maxX, accuracy: 2)
            XCTAssertEqual(paper.anchor.y, (rect.minY - media.minY) / media.height, accuracy: 0.002)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            for _ in 0..<80 where reader.hitTestExcerpt(at: center, pageIndex: 0, mediaBounds: media) == nil {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            let fragment = try XCTUnwrap(reader.readerPage(at: 0, containing: rect))
            try self.drag(reader, window, page: fragment, from: center, to: center)
            XCTAssertEqual(store.database.listDocumentExcerpts(documentID: doc.id).map(\.id), [source.id])
            let existing = PendingReaderSelection(sourceKind: .existingExcerpt, documentID: doc.id, pageIndex: 0,
                selectedText: source.text, pageRects: source.rects, overlayAnchorRect: .zero, existingExcerptID: source.id)
            let session = ReaderAnnotationSessionController.shared
            XCTAssertEqual(try session.extendAsPaper(existing, in: store).id, paper.id)
            XCTAssertEqual(try session.extendAsPaper(existing, in: store).id, paper.id)
            XCTAssertEqual(store.database.listDocumentExcerpts(documentID: doc.id).count, 1)
            XCTAssertEqual(store.pdfExtendedNotes.count, 1)
            XCTAssertTrue(MarginUndoManager.shared.undo(in: store))
            XCTAssertNil(store.database.getExcerpt(id: source.id))
            XCTAssertNil(try store.database.pdfExtendedNote(id: paper.id))
        }
    }

    func testGraphicsCaptureAutoAddsStudyCardWhileBlankAndHandDoubleClickKeepNotesIndependent() async throws {
        try await exercise(study: true) { store, doc, reader, window in
            let page = try XCTUnwrap(reader.readerPage(at: 0))
            let feature = CGRect(x: 92, y: 120, width: 100, height: 52)
            try self.drag(reader, window, page: page, from: feature.origin, to: CGPoint(x: feature.maxX, y: feature.maxY))
            for _ in 0..<100 where store.pdfExtendedNotes.isEmpty { try await Task.sleep(nanoseconds: 15_000_000) }
            let ssID = try XCTUnwrap(store.activeStudySet?.id)
            let captures = store.database.listExcerpts(studySetID: ssID)
            XCTAssertEqual(captures.count, 1)
            let source = try XCTUnwrap(captures.first)
            XCTAssertEqual(source.kind, .rectImage)
            XCTAssertEqual(source.rects.first?.cgRect.minX ?? 0, feature.minX, accuracy: 0.5)
            XCTAssertEqual(source.rects.first?.cgRect.height ?? 0, feature.height, accuracy: 0.5)
            let png = try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(source.imagePath)))
            let image = try XCTUnwrap(NSBitmapImageRep(data: png))
            let pixel = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(pixel.blueComponent, pixel.redComponent + 0.15)
            XCTAssertNotNil(store.database.getNode(id: try XCTUnwrap(source.linkedNodeID)))
            XCTAssertEqual(store.pdfExtendedNotes.first?.sourceExcerptID, source.id)
            store.pdfExtendedDefaultMode = .margin
            let blank = CGPoint(x: 262, y: 350)
            @MainActor func blankPage() throws -> PDFPage {
                try XCTUnwrap(reader.readerPage(at: 0, containing: CGRect(origin: blank, size: .init(width: 1, height: 1))))
            }
            try self.drag(reader, window, page: try blankPage(), from: blank, to: blank)
            XCTAssertEqual(store.pdfExtendedNotes.filter { $0.sourceExcerptID == nil && $0.mode == .margin }.count, 1)
            store.readerToolMode = .hand
            try self.drag(reader, window, page: try blankPage(), from: blank, to: blank, clicks: 2)
            XCTAssertEqual(store.pdfExtendedNotes.count, 2)
            store.readerHandDoubleClickNote = true
            try self.drag(reader, window, page: try blankPage(), from: blank, to: blank, clicks: 2)
            XCTAssertEqual(store.pdfExtendedNotes.filter { $0.sourceExcerptID == nil && $0.mode == .margin }.count, 2)
            XCTAssertEqual(store.database.listExcerpts(studySetID: ssID).map(\.id), [source.id])
        }
    }

    func testEmptyGlobalGutterAnchorsOnRotatedCropAndNeverCapturesSourceInkOrImages() async throws {
        try await exercise(study: false, rotation: 90) { store, doc, reader, window in
            store.pdfExtendedDefaultMode = .margin
            for _ in 0..<100 where reader.readerFolds?.placement.opensMargin != true {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            let page = try XCTUnwrap(reader.readerPage(at: 0))
            let crop = reader.readerSourceCrop(for: page)
            let original = reader.convert(crop, from: page)
            let displayed = reader.convert(page.bounds(for: .cropBox), from: page)
            XCTAssertGreaterThan(displayed.maxX - original.maxX, 35)
            let y = original.minY + original.height * 0.61
            let click = CGPoint(x: (original.maxX + displayed.maxX) / 2, y: y)
            let outside = reader.convert(click, to: page)
            let edge = reader.convert(CGPoint(x: original.maxX, y: y), to: page)
            let media = reader.readerMediaBox(for: page)
            XCTAssertTrue(reader.readerIsNotePaper(at: click))
            XCTAssertNil(reader.readerContentPage(at: 0, near: click))
            XCTAssertFalse(crop.contains(outside))
            let menu = try XCTUnwrap(reader.extendedNoteMenu(at: click))
            XCTAssertEqual(menu.items.map(\.title), ["在此添加页边笔记"])
            for tool in [ReaderToolMode.pen, .rectExcerpt, .extendNote] {
                store.readerToolMode = tool
                let end = reader.convert(CGPoint(x: click.x + 15, y: click.y + 20), to: page)
                try self.drag(reader, window, page: page, from: outside, to: end)
            }
            XCTAssertTrue(store.database.listDocumentExcerpts(documentID: doc.id).isEmpty)
            XCTAssertTrue(store.database.listDocumentAnnotations(documentID: doc.id).isEmpty)
            XCTAssertTrue(store.pdfExtendedNotes.isEmpty)
            try self.drag(reader, window, page: page, from: outside, to: outside)
            let note = try XCTUnwrap(store.pdfExtendedNotes.first)
            XCTAssertEqual(note.mode, .margin)
            XCTAssertNil(note.sourceExcerptID)
            XCTAssertEqual(note.anchor.x, (edge.x - media.minX) / media.width, accuracy: 0.001)
            XCTAssertEqual(note.anchor.y, (edge.y - media.minY) / media.height, accuracy: 0.001)
            XCTAssertEqual(edge.y, crop.maxY, accuracy: 0.5)
            for _ in 0..<100 where reader.readerExtendedNoteFrames()[note.id] == nil {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            let occupied = try XCTUnwrap(reader.readerExtendedNoteFrames()[note.id])
            XCTAssertNil(reader.extendedNoteMenu(at: CGPoint(x: occupied.midX, y: occupied.midY)))
        }
    }
}
