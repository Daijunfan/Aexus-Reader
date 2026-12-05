import AppKit
import PDFKit
import SwiftUI
import XCTest
import MarginCore
@testable import ReaderEngine

final class ReaderPDFFoldEdgeTests: XCTestCase {
    func testChangingOneSpanPreservesGapsAndRejectsStaleEdits() throws {
        let separate = PDFReadingFold.Band(pageIndex: 3, from: 0.25, to: 0.75)
        let fold = PDFReadingFold(title: "Fold", chapterID: "chapter", bands: [
            .init(pageIndex: 0, from: 0.5, to: 1), .init(pageIndex: 1, from: 0, to: 0.75), separate
        ])
        let spans = ReaderPDFFoldSpan.spans(of: fold, pageCount: 4)
        XCTAssertEqual(spans.map(\.range), [0.5...1.75, 3.25...3.75])
        let span = try XCTUnwrap(spans.first)
        XCTAssertEqual(span.boundedPosition(2.001, start: false), 2)
        XCTAssertEqual(span.boundedPosition(3.9, start: false), 3.25)
        let moved = span.bands(movingStart: false, to: 2.5)
        XCTAssertEqual(moved, [.init(pageIndex: 0, from: 0.5, to: 1), .init(pageIndex: 1, from: 0, to: 1),
                               .init(pageIndex: 2, from: 0, to: 0.5), separate])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Source", filePath: directory.appendingPathComponent("source.pdf").path, pageCount: 4)
        try db.upsertDocument(doc)
        _ = try db.changePDFReadingFolds(documentID: doc.id, change: .save(fold))
        var external = fold
        external.bands = [separate]
        _ = try db.changePDFReadingFolds(documentID: doc.id, change: .save(external))
        var draft = fold
        draft.bands = moved
        XCTAssertThrowsError(try db.changePDFReadingFolds(documentID: doc.id, change: .save(draft), replacing: fold))
        XCTAssertEqual(db.getDocument(id: doc.id)?.pdfReadingFolds, [external])
    }

    @MainActor
    func testMountedReaderDragsBothBordersAcrossRotatedPagesAndCancelsWithoutSaving() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var media = CGRect(x: 20, y: 40, width: 320, height: 460)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let ctx = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        for _ in 0..<3 {
            ctx.beginPDFPage(nil)
            ctx.fill(CGRect(x: 85, y: 120, width: 12, height: 8))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let source = try XCTUnwrap(PDFDocument(data: data as Data))
        for (i, angle) in [90, 270, 180].enumerated() {
            let page = try XCTUnwrap(source.page(at: i))
            page.rotation = angle
            page.setBounds(media.insetBy(dx: 7, dy: 9), for: .cropBox)
        }
        let file = directory.appendingPathComponent("rotated.pdf")
        XCTAssertTrue(source.write(to: file))
        let original = try Data(contentsOf: file)
        let db = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Rotated", filePath: file.path, pageCount: 3)
        try db.upsertDocument(doc)
        let fold = PDFReadingFold(title: "Answers", chapterID: "outline", bands: [.init(pageIndex: 0, from: 0.25, to: 0.75)])
        let foldedDoc = try db.changePDFReadingFolds(documentID: doc.id, change: .save(fold))
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(foldedDoc)
        let window = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: 1050, height: 850),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        func findReader(_ view: NSView) -> MarginInteractivePDFView? {
            (view as? MarginInteractivePDFView) ?? view.subviews.lazy.compactMap(findReader).first
        }
        func waitForReader(_ condition: (MarginInteractivePDFView) -> Bool) async throws -> MarginInteractivePDFView {
            for _ in 0..<80 {
                host.layoutSubtreeIfNeeded()
                if let reader = findReader(host), condition(reader) { return reader }
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            return try XCTUnwrap(Optional<MarginInteractivePDFView>.none, "Expected the offscreen reader to finish updating")
        }
        let reader = try await waitForReader { $0.foldPresentation != nil }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: reader.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func begin(at point: CGPoint) throws {
            let hit = try XCTUnwrap(reader.hitTest(reader.convert(point, to: reader.superview)))
            XCTAssertTrue(hit === reader, "The fold control must receive the mouse before PDFKit's text view")
            guard hit === reader else { return }
            hit.mouseDown(with: try mouse(.leftMouseDown, point))
        }
        func pagePoint(_ index: Int, _ position: Double) throws -> CGPoint {
            let page = try XCTUnwrap(reader.readerPage(at: index))
            let band = PDFReadingFoldLayout.bandRect(in: page.bounds(for: .mediaBox), rotation: page.rotation,
                                                     from: position, to: position)
            return reader.convert(CGPoint(x: band.midX, y: band.midY), from: page)
        }
        func guideDrawsBorder(at point: CGPoint) throws -> Bool {
            let guide = try XCTUnwrap(reader.foldEdges.overlay)
            let local = guide.convert(point, from: reader)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = graphics
            graphics.cgContext.clear(CGRect(x: 0, y: 0, width: 8, height: 8))
            graphics.cgContext.translateBy(x: 4 - local.x, y: 4 - local.y)
            guide.draw(guide.bounds)
            return (0..<8).contains { (bitmap.colorAt(x: 4, y: $0)?.alphaComponent ?? 0) > 0.5 }
        }

        reader.beginManualZoom()
        reader.scaleFactor = 0.9
        reader.layoutDocumentView()
        let marker = try XCTUnwrap(reader.readerPages(at: 0, includeMarkers: true).first {
            reader.foldPresentation?.slot(for: $0)?.foldIDs.contains(fold.id) == true
        })
        let markerBounds = reader.convert(marker.bounds(for: .cropBox), from: marker)
        try begin(at: CGPoint(x: markerBounds.midX, y: markerBounds.midY))
        _ = try await waitForReader { $0.foldPresentation == nil && $0.readerPageCount == 3 }
        XCTAssertTrue(store.previewedPDFReadingFolds.contains(fold.id))
        XCTAssertEqual(reader.scaleFactor, 0.9, accuracy: 0.01)

        let top = try pagePoint(0, 0.25)
        let newTop = try pagePoint(0, 0.375)
        XCTAssertTrue(try guideDrawsBorder(at: top))
        XCTAssertFalse(try guideDrawsBorder(at: newTop))
        try begin(at: top)
        reader.mouseDragged(with: try mouse(.leftMouseDragged, newTop))
        XCTAssertEqual(db.getDocument(id: doc.id)?.pdfReadingFolds, [fold])
        XCTAssertFalse(try guideDrawsBorder(at: top))
        XCTAssertTrue(try guideDrawsBorder(at: newTop))
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        reader.keyDown(with: escape)
        reader.mouseUp(with: try mouse(.leftMouseUp, newTop))
        XCTAssertEqual(db.getDocument(id: doc.id)?.pdfReadingFolds, [fold])
        XCTAssertTrue(reader.foldEdges.contains(top, in: reader))
        XCTAssertTrue(try guideDrawsBorder(at: top))
        try begin(at: top)
        reader.mouseDragged(with: try mouse(.leftMouseDragged, newTop))
        reader.mouseUp(with: try mouse(.leftMouseUp, newTop))
        let resized = try XCTUnwrap(db.getDocument(id: doc.id)?.pdfReadingFolds?.first)
        XCTAssertEqual(resized.id, fold.id)
        XCTAssertEqual(resized.bands[0].from, 0.375, accuracy: 0.002)
        _ = try await waitForReader { $0.foldEdges.contains(newTop, in: $0) }

        let bottom = try pagePoint(0, 0.75)
        let nextPage = try pagePoint(1, 0.5)
        try begin(at: bottom)
        reader.mouseDragged(with: try mouse(.leftMouseDragged, nextPage))
        reader.mouseUp(with: try mouse(.leftMouseUp, nextPage))
        let extended = try XCTUnwrap(db.getDocument(id: doc.id)?.pdfReadingFolds?.first)
        XCTAssertEqual(extended.id, fold.id)
        XCTAssertEqual(extended.chapterID, fold.chapterID)
        XCTAssertEqual(extended.bands.map(\.pageIndex), [0, 1])
        XCTAssertEqual(extended.bands.last?.to ?? 0, 0.5, accuracy: 0.002)
        XCTAssertTrue(store.previewedPDFReadingFolds.contains(fold.id))
        store.previewedPDFReadingFolds.remove(fold.id)
        _ = try await waitForReader { $0.foldPresentation?.slots.contains { $0.sourcePages == 0...1 && $0.foldIDs == [fold.id] } == true }
        XCTAssertEqual(reader.scaleFactor, 0.9, accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertFalse(window.isVisible)
    }
}
