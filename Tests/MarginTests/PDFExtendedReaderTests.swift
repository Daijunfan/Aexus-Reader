import AppKit
import CoreText
import PDFKit
import SwiftUI
import XCTest
import MarginCore
import ReviewEngine
@testable import ReaderEngine

final class PDFExtendedReaderTests: XCTestCase {
    private func fixture(in directory: URL) throws -> URL {
        var media = CGRect(x: 20, y: 40, width: 360, height: 480)
        let data = NSMutableData()
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &media, nil))
        for _ in 0..<4 {
            context.beginPDFPage(nil)
            for (x, text) in [(65, "Alpha"), (265, "Beta")] {
                context.textPosition = CGPoint(x: x, y: 180)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil)
                ])), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let raw = try XCTUnwrap(PDFDocument(data: data as Data))
        for (i, angle) in [90, 270, 180, 0].enumerated() {
            let page = try XCTUnwrap(raw.page(at: i))
            page.rotation = angle
            page.setBounds(media.insetBy(dx: 12, dy: 8), for: .cropBox)
        }
        let url = directory.appendingPathComponent("rotated.pdf")
        XCTAssertTrue(raw.write(to: url))
        return url
    }

    @MainActor
    func testEmptyMarginAndDividerFollowTheReaderAndExportAcrossZoomLevels() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try fixture(in: directory)
        let db = try MarginDatabase(path: directory.appendingPathComponent("gutter.sqlite").path)
        let doc = MarginDocument(title: "Margin", filePath: file.path, pageCount: 4)
        try db.upsertDocument(doc)
        _ = try MarginPreferenceCatalog.set("reader.extended-note-mode", value: "margin", in: db)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(doc)
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        let window = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: 1050, height: 850),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap(views) }
        func settle(_ check: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if check() { return true }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            return false
        }
        let ready = await settle { views(host).contains { $0 is ReaderPDFNoteGutterHandle } }
        XCTAssertTrue(ready, "A margin should be available even before the first note is created")
        let reader = try XCTUnwrap(views(host).compactMap { $0 as? MarginInteractivePDFView }.first)
        func event(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
        }
        for (zoom, target) in [(1.0, 260.0), (1.35, 220.0)] {
            reader.autoScales = false
            reader.scaleFactor = zoom
            var drag: (ReaderPDFFoldPresentation.Gutter, ReaderPDFNoteGutterHandle)?
            let updated = await settle {
                let mounted = views(host).compactMap { $0 as? ReaderPDFNoteGutterHandle }
                for edge in reader.foldPresentation?.visibleGutters(in: reader) ?? [] {
                    if abs(edge.scale - zoom) < 0.02, edge.edge.intersection(reader.bounds).height > 8,
                       let handle = mounted.first(where: { $0.slotIndex == edge.index && !$0.isHidden }) {
                        drag = (edge, handle)
                        return true
                    }
                }
                return false
            }
            XCTAssertTrue(updated, "Wait for a mounted divider on the zoomed visible page")
            let (edge, handle) = try XCTUnwrap(drag)
            let visible = edge.edge.intersection(reader.bounds)
            let point = reader.convert(CGPoint(x: edge.edge.midX, y: visible.midY), to: nil)
            let end = CGPoint(x: point.x - (target - edge.width) * edge.scale, y: point.y)
            handle.mouseDown(with: try event(.leftMouseDown, at: point))
            handle.mouseDragged(with: try event(.leftMouseDragged, at: end))
            handle.mouseUp(with: try event(.leftMouseUp, at: end))
            let persisted = await settle {
                store.pdfExtendedMarginWidth == target && reader.foldPresentation?.placement.preferredWidth == target
            }
            XCTAssertTrue(persisted, "A drag at zoom \(zoom) must store \(target) PDF points; got \(store.pdfExtendedMarginWidth)")
            XCTAssertEqual(try PDFExtendedNotePlacement(database: db).preferredWidth, target)
        }
        let stored = PDFExtendedNote(documentID: doc.id, pageIndex: 0, anchor: .init(x: 0.5, y: 0.5),
                                     mode: .collapsed, blocks: [CommentBlock(content: "Marginal detail")])
        _ = try db.savePDFExtendedNote(stored)
        let export = directory.appendingPathComponent("reading.pdf")
        _ = try FoldedPDFExporter.export(documentID: doc.id, to: export, database: db, scale: 1)
        let side = try XCTUnwrap(PDFDocument(url: export)?.page(at: 0))
        XCTAssertEqual(side.bounds(for: .mediaBox).width, 464 + 220, accuracy: 0.05)
        XCTAssertTrue((side.string ?? "").contains("Marginal detail"))
        XCTAssertEqual(try db.pdfExtendedNote(id: stored.id)?.mode, .collapsed)
        store.pdfExtendedDefaultMode = .embedded
        _ = try FoldedPDFExporter.export(documentID: doc.id, to: export, database: db, scale: 1)
        let normal = try XCTUnwrap(PDFDocument(url: export)?.page(at: 0))
        XCTAssertEqual(normal.bounds(for: .mediaBox).width, 464, accuracy: 0.05)
        XCTAssertFalse((normal.string ?? "").contains("Marginal detail"))
        XCTAssertFalse(window.isVisible)
    }

    func testSharedPlanRotatesSourceAnchorsAndSelectsOnlyTheRequestedOverlap() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try fixture(in: directory)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        for index in 0..<4 {
            let page = try XCTUnwrap(pdf.page(at: index))
            func note(_ id: String, _ fraction: CGFloat, _ mode: PDFExtendedNote.Mode) -> PDFExtendedNote {
                let anchor: CodablePoint
                switch page.rotation {
                case 90: anchor = .init(x: fraction, y: 0.5)
                case 180: anchor = .init(x: 0.5, y: fraction)
                case 270: anchor = .init(x: 1 - fraction, y: 0.5)
                default: anchor = .init(x: 0.5, y: 1 - fraction)
                }
                return .init(id: id, documentID: "d", pageIndex: index, anchor: anchor, mode: mode)
            }
            let notes = [note("top", 0.1, .embedded), note("inside-a", 0.4, .embedded), note("only-b", 0.7, .margin),
                         note("margin", 0.88, .margin), note("marker", 0.96, .collapsed)]
            let first = PDFReadingFold(title: "A", bands: [.init(pageIndex: index, from: 0.23, to: 0.55)])
            let other = PDFReadingFold(title: "B", bands: [.init(pageIndex: index, from: 0.48, to: 0.8)])
            let folds = PDFReadingFoldLayout(folds: [first, other], pageCount: pdf.pageCount)
            let visible = PDFExtendedPagePlan(page: page, pageIndex: index, folds: folds, notes: notes)
            XCTAssertEqual(Set(visible.placements.map(\.noteID)), ["top", "margin", "marker"])
            XCTAssertEqual(visible.placements.first { $0.noteID == "marker" }?.frame.height, 26)
            let margin = try XCTUnwrap(visible.placements.first { $0.noteID == "margin" })
            XCTAssertEqual(margin.frame.maxX, visible.size.width, accuracy: 0.001)
            XCTAssertLessThanOrEqual(margin.frame.maxY, visible.size.height)
            let only = PDFExtendedPagePlan(page: page, pageIndex: index, folds: folds, notes: notes, onlyFoldID: first.id)
            XCTAssertEqual(only.placements.map(\.noteID), ["inside-a"])
            let media = page.bounds(for: .mediaBox)
            let expected = PDFReadingFoldLayout.bandRect(in: media, rotation: page.rotation, from: 0.23, to: 0.55)
            let union = only.slices.reduce(CGRect.null) { $0.union($1.sourceRect) }
            XCTAssertEqual(union.minX, expected.intersection(page.bounds(for: .cropBox)).minX, accuracy: 0.001)
            XCTAssertEqual(union.height, expected.intersection(page.bounds(for: .cropBox)).height, accuracy: 0.001)
        }
    }

    @MainActor
    func testMountedRotatedReaderInsertsSwitchesAndRemovesWritingSpaceWithoutLosingSourceText() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try fixture(in: directory)
        let bytes = try Data(contentsOf: file)
        let db = try MarginDatabase(path: directory.appendingPathComponent("study.sqlite").path)
        let doc = MarginDocument(title: "Rotated", filePath: file.path, pageCount: 4)
        try db.upsertDocument(doc)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(doc)
        let window = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: 1050, height: 850),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func find(_ view: NSView) -> MarginInteractivePDFView? {
            (view as? MarginInteractivePDFView) ?? view.subviews.lazy.compactMap(find).first
        }
        func wait(file: StaticString = #filePath, line: UInt = #line,
                  _ condition: (MarginInteractivePDFView) -> Bool) async throws -> MarginInteractivePDFView {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let view = find(host), condition(view) { return view }
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            let reader = find(host)
            return try XCTUnwrap(Optional<MarginInteractivePDFView>.none, "Visible \(reader?.visiblePages.compactMap { reader?.readerPageIndex(for: $0) } ?? []), paper \(reader?.readerExtendedNoteFrames() ?? [:]), zoom \(reader?.scaleFactor ?? 0), current \(reader?.currentPage.flatMap { reader?.readerPageIndex(for: $0) } as Any), active \(store.activePageIndex)", file: file, line: line)
        }
        let reader = try await wait { $0.readerPageCount == 4 }
        reader.beginManualZoom()
        reader.scaleFactor = 0.82
        reader.layoutDocumentView()
        let firstPage = try XCTUnwrap(reader.readerPage(at: 0))
        let media = firstPage.bounds(for: .mediaBox)
        let point = reader.convert(CGPoint(x: media.midX, y: media.midY), from: firstPage)
        let menu = try XCTUnwrap(reader.extendedNoteMenu(at: point))
        let item = try XCTUnwrap(menu.item(withTitle: "在此插入笔记空间"))
        menu.performActionForItem(at: menu.index(of: item))
        var note = try XCTUnwrap(store.pdfExtendedNotes.first)
        XCTAssertEqual(note.anchor.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(note.anchor.y, 0.5, accuracy: 0.001)
        _ = try await wait { $0.readerExtendedNoteFrames()[note.id] != nil && $0.readerPages(at: 0).count == 2 }
        let presentation = try XCTUnwrap(reader.foldPresentation)
        let paper = try XCTUnwrap(reader.readerExtendedNoteFrames()[note.id])
        let paperPoint = CGPoint(x: paper.midX, y: paper.midY)
        XCTAssertTrue(reader.readerIsNotePaper(at: paperPoint))
        XCTAssertNil(reader.readerContentPage(at: 0, near: paperPoint))
        XCTAssertNil(reader.extendedNoteMenu(at: paperPoint))
        XCTAssertEqual(reader.readerPageCount, 4)
        XCTAssertEqual(reader.document?.pageCount, 6)
        XCTAssertEqual(reader.scaleFactor, 0.82, accuracy: 0.01)
        func checkSource() throws {
            let originalPage = try XCTUnwrap(reader.readerSourceDocument?.page(at: 0))
            let anchor = try XCTUnwrap(reader.readerSourceDocument?.findString("Beta", withOptions: []).first)
            let rect = anchor.bounds(for: originalPage)
            let fragment = try XCTUnwrap(reader.readerPage(at: 0, containing: rect))
            XCTAssertTrue(reader.readerSourceCrop(for: fragment).contains(CGPoint(x: rect.midX, y: rect.midY)))
            XCTAssertEqual(reader.readerMediaBox(for: fragment), media)
            let selection = try XCTUnwrap(fragment.selection(for: rect.insetBy(dx: -1, dy: -1)))
            let parts = ReaderPDFSelectionContent.sourceContents(of: selection, in: reader)
            XCTAssertEqual(parts.map { $0.1.text }, ["Beta"])
            XCTAssertEqual(try XCTUnwrap(parts.first?.1.rects.first).cgRect.midX, rect.midX, accuracy: 1)
        }
        try checkSource()
        note.strokes = [.init(points: [.init(x: 24, y: 42), .init(x: 50, y: 45)])]
        note = try store.savePDFExtendedNote(note)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(reader.foldPresentation === presentation)
        note.mode = .margin
        note = try store.savePDFExtendedNote(note)
        _ = try await wait {
            $0.foldPresentation != nil && $0.foldPresentation !== presentation && $0.readerPages(at: 0).count == 1
                && $0.readerExtendedNoteFrames()[note.id] != nil
        }
        let margin = try XCTUnwrap(reader.readerExtendedNoteFrames()[note.id])
        let content = try XCTUnwrap(reader.readerPage(at: 0))
        let sourceInView = reader.convert(reader.readerSourceCrop(for: content), from: content)
        XCTAssertEqual(margin.minX, sourceInView.maxX, accuracy: 1)
        XCTAssertTrue(reader.readerIsNotePaper(at: CGPoint(x: margin.midX, y: margin.midY)))
        try checkSource()
        note.mode = .collapsed
        note = try store.savePDFExtendedNote(note)
        _ = try await wait { abs(($0.readerExtendedNoteFrames()[note.id]?.height ?? 0) - 26 * $0.scaleFactor) < 1 }
        try store.deletePDFExtendedNote(note)
        _ = try await wait { $0.foldPresentation == nil && $0.document?.pageCount == 4 }
        store.readerToolMode = .hand
        store.updateDocumentProgress(documentID: doc.id, pageIndex: 2)
        let third = try XCTUnwrap(reader.readerPage(at: 2))
        reader.beginManualZoom()
        reader.scaleFactor = 1.18
        reader.goToVisualPageStart(third)
        _ = try await wait { $0.visiblePages.contains(third) }
        let visibleSource = reader.convert(reader.readerSourceCrop(for: third), from: third).intersection(reader.bounds)
        XCTAssertFalse(visibleSource.isEmpty)
        let hold = CGPoint(x: visibleSource.midX, y: visibleSource.midY)
        let hitPage = try XCTUnwrap(reader.page(for: hold, nearest: false))
        XCTAssertEqual(reader.readerPageIndex(for: hitPage), 2)
        let sourceHit = reader.convert(hold, to: hitPage)
        let hitMedia = reader.readerMediaBox(for: hitPage)
        let hitView = host.hitTest(host.convert(hold, from: reader))
        XCTAssertTrue(hitView === reader)
        XCTAssertNotNil(reader.gestureRecognizers.first(where: { $0 is NSPressGestureRecognizer }))
        // An unordered window receives no WindowServer gesture recognition.
        // Exercise the native recognizer's phase handler at the actual hit point.
        reader.handleExtendedNotePress(.began, at: hold)
        reader.handleExtendedNotePress(.cancelled, at: hold)
        XCTAssertTrue(store.pdfExtendedNotes.isEmpty)
        reader.handleExtendedNotePress(.began, at: hold)
        reader.handleExtendedNotePress(.ended, at: hold)
        _ = try await wait { _ in store.pdfExtendedNotes.count == 1 }
        let held = try XCTUnwrap(store.pdfExtendedNotes.first)
        XCTAssertEqual(held.pageIndex, 2)
        XCTAssertEqual(held.anchor.x, (sourceHit.x - hitMedia.minX) / hitMedia.width, accuracy: 0.01)
        XCTAssertEqual(held.anchor.y, (sourceHit.y - hitMedia.minY) / hitMedia.height, accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertFalse(window.isVisible)
    }
}
