import AppKit
import CoreText
import PDFKit
import SwiftUI
import XCTest
import MarginCore
@testable import ReaderEngine
@testable import MarginUI

@MainActor
final class VirtualPDFPageDragTests: XCTestCase {
    private func source(in folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("chapters.pdf")
        var media = CGRect(x: 20, y: 25, width: 380, height: 510)
        let ctx = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &media, nil))
        for page in 0..<5 {
            ctx.beginPDFPage(nil)
            ctx.textPosition = CGPoint(x: 55, y: 380)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Alpha beta page \(page+1)", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 15, nil)
            ])), ctx)
            ctx.fill(CGRect(x: 88, y: 112, width: 76, height: 35))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let source = try XCTUnwrap(PDFDocument(data: Data(contentsOf: file)))
        let outline = PDFOutline()
        for (i, index) in [0, 2, 3].enumerated() {
            let page = try XCTUnwrap(source.page(at: index))
            let chapter = PDFOutline()
            chapter.label = "Chapter \(i+1)"
            chapter.destination = PDFDestination(page: page, at: CGPoint(x: 40, y: 500))
            outline.insertChild(chapter, at: i)
        }
        source.outlineRoot = outline
        XCTAssertTrue(source.write(to: file))
        return file
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }

    private func wait(in host: NSView, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        XCTFail("The hidden native view did not finish the requested transition", file: file, line: line)
    }

    private func teardownWindow(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.contentView = nil
        window.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    private func commitEditor(_ request: VirtualPDFEditorRequest, store: MarginWorkspaceStore, title: String,
                              moveLeadingPair: Bool = false,
                              complete: @escaping @MainActor () -> Bool) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: VirtualPDFEditorView(store: store, request: request))
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 640, height: 580),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { teardownWindow(window) }
        if moveLeadingPair {
            try await wait(in: host) { self.find(NSTableView.self, in: host)?.numberOfRows == 4 }
            let list = try XCTUnwrap(find(NSTableView.self, in: host))
            window.makeFirstResponder(list)
            list.selectRowIndexes([0,1], byExtendingSelection: false)
            let down = String(UnicodeScalar(0xF701)!)
            let reorder = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: down, charactersIgnoringModifiers: down, isARepeat: false, keyCode: 125))
            var moved = false
            for _ in 0..<55 where !moved {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 12_000_000)
                moved = host.performKeyEquivalent(with: reorder) || window.performKeyEquivalent(with: reorder)
            }
            XCTAssertTrue(moved, "Move the selected occurrences together using the native keyboard command")
        }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        var handled = false
        for _ in 0..<80 where !handled {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 12_000_000)
            handled = host.performKeyEquivalent(with: event) || window.performKeyEquivalent(with: event)
        }
        XCTAssertTrue(handled, "The actual editor must accept Return for " + title)
        try await wait(in: host, complete)
        XCTAssertFalse(window.isVisible)
    }

    func testExpandedNativeNavigatorWritesNoncontiguousSectionsAndDecodesOrderedProvidersForBothTabTargets() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try source(in: folder)
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        var doc = MarginDocument(title: "Chapters", filePath: file.path, pageCount: 5)
        doc.bookmarks = [0, 3, 4]
        let target = MarginDocument(title: "Append target", filePath: file.path, pageCount: 5)
        let study = StudySet(title: "Study", documentIDs: [doc.id, target.id], activeDocumentID: doc.id)
        try db.upsertDocument(doc); try db.upsertDocument(target); try db.upsertStudySet(study)
        let mark = PageAnnotation(studySetID: study.id, documentID: doc.id, pageIndex: 3, kind: .rect,
                                  rect: .init(x: 92, y: 118, width: 0.75, height: 44))
        try db.upsertAnnotation(mark)
        let excerpt = Excerpt(studySetID: study.id, documentID: doc.id, pageIndex: 1, text: "Area",
                              rects: [.init(x: 0.18, y: 0.31, width: 0.22, height: 0.06, isNormalized: true)])
        try db.upsertExcerpt(excerpt)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        store.isPDFPageOrganizerExpanded = true
        let host = NSHostingView(rootView: StudySplitStageContainerView(store: store))
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 1050, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await wait(in: host) { self.find(NSTableView.self, in: host)?.numberOfRows == 3 }
        let table = try XCTUnwrap(find(NSTableView.self, in: host))
        let dataSource = try XCTUnwrap(table.dataSource as? ReaderPDFOrganizerTable.Coordinator)
        XCTAssertTrue(table.allowsMultipleSelection)
        XCTAssertGreaterThan(table.convert(table.bounds, to: host).width, 700, "Full-screen selection must use the workspace, not the compact drawer")
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap)
        table.selectRowIndexes([2], byExtendingSelection: false)
        table.selectRowIndexes([0], byExtendingSelection: true)
        if let path = ProcessInfo.processInfo.environment["AEXUS_PAGE_ORGANIZER_SNAPSHOT_PATH"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        let writer = try XCTUnwrap(dataSource.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        XCTAssertNil(dataSource.tableView(table, pasteboardWriterForRow: 2))
        let pb = NSPasteboard(name: .init("aexus.qa.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        XCTAssertTrue(pb.writeObjects([writer]))
        let type = NSPasteboard.PasteboardType(VirtualPDFSelection.dragType.identifier)
        let data = try XCTUnwrap(pb.data(forType: type))
        func provider(_ data: Data, delay: Double) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .ownProcess) { completion in
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { completion(data, nil) }
                return nil
            }
            return provider
        }
        XCTAssertTrue(store.acceptVirtualPDFDrop([provider(data, delay: 0.03)], mode: .create))
        try await wait(in: host) { store.virtualPDFEditorRequest != nil }
        let first = try XCTUnwrap(store.virtualPDFEditorRequest)
        XCTAssertEqual(first.selections.map(\.kind), [.contents, .contents])
        XCTAssertEqual(first.selections.map(\.firstPage), [0,3])
        XCTAssertEqual(first.selections.map(\.lastPage), [1,4])
        store.virtualPDFEditorRequest = nil
        let extra = VirtualPDFSelection(documentID: doc.id, firstPage: 2)
        XCTAssertTrue(store.acceptVirtualPDFDrop([provider(data, delay: 0.04), extra.dragProvider()], mode: .append(target.id)))
        try await wait(in: host) { store.virtualPDFEditorRequest != nil }
        let second = try XCTUnwrap(store.virtualPDFEditorRequest)
        guard case .append(let targetID) = second.mode else { return XCTFail("Existing tab must append") }
        XCTAssertEqual(targetID, target.id)
        let service = MarginVirtualPDFService(database: db)
        XCTAssertEqual(try second.selections.flatMap { try service.pages(from: $0).map(\.pageIndex) }, [0,1,3,4,2])
        store.activeDrawerTab = .bookmarks
        try await wait(in: host) { dataSource.parent.mode == .bookmarks }
        table.selectRowIndexes([0,2], byExtendingSelection: false)
        let bookmarkWriter = try XCTUnwrap(dataSource.tableView(table, pasteboardWriterForRow: 0) as? NSPasteboardItem)
        let bookmarks = try JSONDecoder().decode([VirtualPDFSelection].self, from: XCTUnwrap(bookmarkWriter.data(forType: type)))
        XCTAssertEqual(bookmarks.map(\.firstPage), [0,4])
        XCTAssertEqual(bookmarks.map(\.kind), [.pages,.pages])
        for tab in [ReaderDrawerTab.thumbnails, .annotations, .excerpts] {
            store.activeDrawerTab = tab
            try await wait(in: host) { dataSource.parent.mode == tab }
            let indexes: IndexSet = tab == .thumbnails ? [1,4] : [0]
            table.selectRowIndexes(indexes, byExtendingSelection: false)
            let item = try XCTUnwrap(dataSource.tableView(table, pasteboardWriterForRow: try XCTUnwrap(indexes.first)) as? NSPasteboardItem)
            let batch = try JSONDecoder().decode([VirtualPDFSelection].self, from: XCTUnwrap(item.data(forType: type)))
            switch tab {
            case .thumbnails: XCTAssertEqual(batch.map(\.firstPage), [1,4])
            case .annotations:
                XCTAssertEqual(batch.first?.firstPage, mark.pageIndex)
                let normalized = try XCTUnwrap(batch.first?.rects.first)
                XCTAssertTrue(normalized.isNormalized)
                let source = try XCTUnwrap(PDFDocument(url: file)?.page(at: mark.pageIndex))
                let media = source.bounds(for: .mediaBox)
                XCTAssertEqual(normalized.x, (mark.rect.x - media.minX) / media.width, accuracy: 0.001)
                XCTAssertEqual(normalized.width, mark.rect.width / media.width, accuracy: 0.00001)
            case .excerpts:
                XCTAssertEqual(batch.first?.excerptIDs, [excerpt.id])
                XCTAssertEqual(batch.first?.rects, excerpt.rects)
            default: XCTFail("Unexpected source")
            }
        }
        try await commitEditor(first, store: store, title: "创建并打开") {
            store.activeDocument?.id != doc.id && store.activeDocument?.virtualPDF?.pages.count == 4
        }
        let made = try XCTUnwrap(store.activeDocument)
        XCTAssertEqual(made.virtualPDF?.pages.map(\.pageIndex), [0,1,3,4])
        XCTAssertTrue(store.activeStudySet?.documentIDs.contains(made.id) == true)
        try await commitEditor(.init(mode: .edit(made.id)), store: store, title: "保存页序", moveLeadingPair: true) {
            store.activeDocument?.virtualPDF?.pages.map(\.pageIndex) == [3,0,1,4]
        }
        XCTAssertEqual(store.database.getDocument(id: made.id)?.virtualPDF?.pages.map(\.pageIndex), [3,0,1,4])
        try await commitEditor(second, store: store, title: "追加并打开") {
            store.activeDocument?.id == target.id && store.activeDocument?.virtualPDF?.pages.count == 10
        }
        XCTAssertEqual(store.activeDocument?.virtualPDF?.pages.suffix(5).map(\.pageIndex), [0,1,3,4,2])
        XCTAssertFalse(store.isPDFPageOrganizerExpanded)
        XCTAssertFalse(window.isVisible)
    }

    func testHandTextAndAreaSelectionsTransferOriginalPageGeometryWithoutCreatingNewExcerpts() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder); ReaderAnnotationSessionController.shared.pendingSelection = nil }
        let file = try source(in: folder)
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let doc = MarginDocument(title: "Text and graphic", filePath: file.path, pageCount: 5)
        try db.upsertDocument(doc)
        let original = try XCTUnwrap(PDFDocument(url: file))
        let page = try XCTUnwrap(original.page(at: 0))
        let alpha = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 5)))
        let ex = Excerpt(studySetID: "", documentID: doc.id, pageIndex: 0, text: "Alpha", rects: [.init(alpha.bounds(for: page))])
        try db.upsertExcerpt(ex)
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openDocument(doc); store.readerToolMode = .hand
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 1010, height: 770),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.contentView = nil; window.close() }
        try await wait(in: host) { self.find(MarginInteractivePDFView.self, in: host)?.readerPageCount == 5 }
        let reader = try XCTUnwrap(find(MarginInteractivePDFView.self, in: host))
        let live = try XCTUnwrap(reader.readerPage(at: 0))
        reader.beginManualZoom(); reader.scaleFactor = 1.07; reader.layoutDocumentView()
        func pointer(_ type: NSEvent.EventType, at source: CGPoint) throws -> NSEvent {
            let point = reader.convert(source, from: live)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: reader.convert(point, to: nil), modifierFlags: [.shift],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                  eventNumber: 4, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let a = live.characterBounds(at: 0), z = live.characterBounds(at: 4)
        let start = CGPoint(x:a.midX, y:a.midY), end = CGPoint(x:z.midX,y:z.midY)
        reader.mouseDown(with: try pointer(.leftMouseDown, at: start))
        reader.mouseDragged(with: try pointer(.leftMouseDragged, at: end))
        reader.mouseUp(with: try pointer(.leftMouseUp, at: end))
        let text = try XCTUnwrap(ReaderAnnotationSessionController.shared.pendingSelection)
        XCTAssertEqual(text.selectedText, "Alpha")
        let selected = try XCTUnwrap(reader.handPageSelection(at: reader.convert(start, from: live)))
        XCTAssertEqual(selected.kind, .selection); XCTAssertEqual(selected.excerptIDs, [ex.id])
        XCTAssertTrue(try XCTUnwrap(selected.rects.first).isNormalized)
        let rect = CGRect(x: 85, y: 109, width: 82, height: 41)
        reader.mouseDown(with: try pointer(.leftMouseDown, at: rect.origin))
        reader.mouseDragged(with: try pointer(.leftMouseDragged, at: CGPoint(x:rect.maxX, y:rect.maxY)))
        reader.mouseUp(with: try pointer(.leftMouseUp, at: CGPoint(x:rect.maxX, y:rect.maxY)))
        try await wait(in: host) { ReaderAnnotationSessionController.shared.pendingSelection?.sourceKind == .rectSelection }
        let image = try XCTUnwrap(ReaderAnnotationSessionController.shared.pendingSelection)
        XCTAssertNotNil(NSImage(contentsOfFile: try XCTUnwrap(image.croppedImagePath)))
        let scoped = try XCTUnwrap(ReaderPDFPageSelections.pending(image, in: store))
        let media = live.bounds(for:.mediaBox), band = try XCTUnwrap(scoped.rects.first)
        XCTAssertEqual(band.x, (rect.minX-media.minX)/media.width, accuracy: 0.001)
        XCTAssertEqual(band.height, rect.height/media.height, accuracy: 0.001)
        XCTAssertTrue(scoped.excerptIDs.isEmpty)
        let service = MarginVirtualPDFService(database: db)
        let rebuilt = try service.create(title: "Original sheet", pages: service.pages(from: scoped))
        let result = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: rebuilt.filePath)))
        XCTAssertTrue(result.string?.contains("Alpha beta") == true)
        XCTAssertEqual(db.listDocumentExcerpts(documentID: doc.id).map(\.id), [ex.id])
        XCTAssertFalse(window.isVisible)
    }

    func testLegacyRecoveryRequiresSelectedOldPageAndPreservesAnUnsavedGroupMove() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceFile = try source(in: folder)
        let sourcePDF = try XCTUnwrap(PDFDocument(url: sourceFile))
        let db = try MarginDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let origin = MarginDocument(title: "Source pages", filePath: sourceFile.path, pageCount: 5)
        let reading = PDFDocument()
        for i in 0..<4 { reading.insert(try XCTUnwrap(sourcePDF.page(at: i)?.copy() as? PDFPage), at: i) }
        let readingFile = folder.appendingPathComponent("old-reading.pdf")
        XCTAssertTrue(reading.write(to: readingFile))
        let base = folder.appendingPathComponent("original.pdf")
        try FileManager.default.copyItem(at: sourceFile, to: base)
        var target = MarginDocument(title: "Old virtual book", filePath: readingFile.path, pageCount: 4)
        let first = VirtualPDFPage(documentID: origin.id, pageIndex: 0)
        let next = VirtualPDFPage(documentID: origin.id, pageIndex: 1)
        let own = VirtualPDFPage(documentID: target.id, pageIndex: 2)
        let modern = VirtualPDFPage(documentID: origin.id, pageIndex: 3, sourceSelection: .init(documentID: origin.id, firstPage: 3))
        let original = [first, next, own, modern]
        target.virtualPDF = .init(pages: original, basePDFPath: base.path)
        try db.upsertDocument(origin); try db.upsertDocument(target)
        let current = StudySet(title: "Current", documentIDs: [origin.id, target.id], activeDocumentID: target.id)
        let other = StudySet(title: "Other", documentIDs: [origin.id, target.id])
        try db.upsertStudySet(current); try db.upsertStudySet(other)
        let local = Excerpt(studySetID: "", documentID: target.id, pageIndex: 1, text: "Local edit")
        try db.upsertExcerpt(local)
        for (owner, page, text) in [("",0,"Document source"), ("",1,"Unselected source"),
                                    (current.id,0,"Study source"), (other.id,0,"Foreign source")] {
            try db.upsertExcerpt(.init(studySetID: owner, documentID: origin.id, pageIndex: page, text: text))
        }
        try db.upsertAnnotation(.init(studySetID: current.id, documentID: origin.id, pageIndex: 0,
                                      kind: .rect, rect: .init(x: 34, y: 52, width: 98, height: 12)))
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openStudySet(current)
        let host = NSHostingView(rootView: VirtualPDFEditorView(store: store, request: .init(mode: .edit(target.id))))
        let window = NSWindow(contentRect: .init(x: -24_000, y: -24_000, width: 670, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { teardownWindow(window) }
        try await wait(in: host) { self.find(NSTableView.self, in: host)?.numberOfRows == 4 }
        let table = try XCTUnwrap(find(NSTableView.self, in: host))
        window.makeFirstResponder(table)
        func command(_ text: String, code: UInt16, modifiers: NSEvent.ModifierFlags) async throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            var handled = false
            for _ in 0..<80 where !handled {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 12_000_000)
                handled = host.performKeyEquivalent(with: key) || window.performKeyEquivalent(with: key)
            }
            XCTAssertTrue(handled)
        }
        XCTAssertEqual(db.listDocumentExcerpts(documentID: target.id).map(\.id), [local.id])
        table.selectRowIndexes([0,1], byExtendingSelection: false)
        try await command(String(UnicodeScalar(0xF701)!), code: 125, modifiers: [.command,.option])
        try await wait(in: host) { table.selectedRowIndexes == [1,2] }
        XCTAssertEqual(db.getDocument(id: target.id)?.virtualPDF?.pages.map(\.id), original.map(\.id))
        table.selectRowIndexes([0,1,3], byExtendingSelection: false) // The unsaved draft is now own, first, next, modern.
        XCTAssertEqual(table.selectedRowIndexes, [0,1,3])
        try await command("r", code: 15, modifiers: [.command,.option])
        try await wait(in: host) { db.listDocumentExcerpts(documentID: target.id).contains { $0.text == "Document source" } }
        let recovered = try XCTUnwrap(db.getDocument(id: target.id)?.virtualPDF?.pages)
        XCTAssertEqual(recovered.map(\.id), original.map(\.id))
        XCTAssertEqual(recovered.first { $0.id == first.id }?.sourceSelection?.kind, .contents)
        XCTAssertNil(recovered.first { $0.id == next.id }?.sourceSelection)
        XCTAssertNil(recovered.first { $0.id == own.id }?.sourceSelection)
        XCTAssertEqual(recovered.first { $0.id == modern.id }, modern)
        XCTAssertEqual(Set(db.listDocumentExcerpts(documentID: target.id).map(\.text)), ["Local edit", "Document source"])
        XCTAssertEqual(db.listExcerpts(studySetID: current.id).filter { $0.documentID == target.id }.map(\.text), ["Study source"])
        XCTAssertTrue(db.listExcerpts(studySetID: other.id).filter { $0.documentID == target.id }.isEmpty)
        XCTAssertEqual(db.listAnnotations(studySetID: current.id).filter { $0.documentID == target.id }.count, 1)
        try await command("\r", code: 36, modifiers: [])
        try await wait(in: host) {
            db.getDocument(id: target.id)?.virtualPDF?.pages.map(\.id) == [own.id, first.id, next.id, modern.id]
                && store.activeDocument?.id == target.id
                && store.activeDocument?.virtualPDF?.pages.map(\.id) == [own.id, first.id, next.id, modern.id]
        }
        XCTAssertEqual(db.getExcerpt(id: local.id)?.text, local.text)
        XCTAssertEqual(db.getExcerpt(id: local.id)?.pageIndex, 2)
        XCTAssertFalse(window.isVisible)
    }
}
