import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SwiftUI
import XCTest
import MarginCore
@testable import ReaderEngine

final class ReaderPDFFoldTests: XCTestCase {
    @MainActor
    func testPartialAndChapterFoldKeepSourceCoordinates() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("six-pages.pdf")
        try writePDF(to: file)
        let original = try Data(contentsOf: file)
        let partial = PDFReadingFold(title: "Answer band", bands: [.init(pageIndex: 0, from: 0.4, to: 0.6)])
        let chapter = PDFReadingFold(title: "Answers", bands: (2...4).map { .init(pageIndex: $0, from: 0, to: 1) })
        let display = try XCTUnwrap(ReaderPDFFoldPresentation(url: file, folds: [partial, chapter]))
        XCTAssertEqual(display.output.pageCount, 6)
        XCTAssertEqual(display.source.pageCount, 6)
        XCTAssertEqual(display.slots.map(\.sourcePages), [0...0, 0...0, 0...0, 1...1, 2...4, 5...5])
        XCTAssertEqual(display.pages(at: 0, includeMarkers: false).map { $0.bounds(for: .cropBox) }, [
            CGRect(x: 0, y: 480, width: 600, height: 320), CGRect(x: 0, y: 0, width: 600, height: 320)
        ])
        XCTAssertEqual(display.pages(at: 4, includeMarkers: true).first?.bounds(for: .cropBox).height, 26)
        XCTAssertTrue(display.pages(at: 4, includeMarkers: true).first?.string?.contains("展开折叠") == true)
        XCTAssertTrue(display.pages(at: 4, includeMarkers: false).isEmpty)
        XCTAssertEqual(display.foldsHiding(pageIndex: 0, sourceRect: CGRect(x: 100, y: 400, width: 20, height: 20)), [partial.id])
        XCTAssertEqual(display.foldsHiding(pageIndex: 4, sourceRect: nil), [chapter.id])
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    @MainActor
    func testRotatedBandsAndReorderingKeepOriginalAnchors() throws {
        let media = CGRect(x: 20, y: 40, width: 600, height: 800)
        for rotation in [0, 90, 180, 270] {
            let region = PDFReadingFoldLayout.bandRect(in: media, rotation: rotation, from: 0.25, to: 0.75)
            let band = try XCTUnwrap(PDFReadingFoldLayout.band(pageIndex: 2, media: media, rotation: rotation, rect: region))
            XCTAssertEqual(band, .init(pageIndex: 2, from: 0.25, to: 0.75))
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("source.pdf")
        try writePDF(to: file)
        let database = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let original = MarginDocument(title: "Source", filePath: file.path, pageCount: 6)
        try database.upsertDocument(original)
        let fold = PDFReadingFold(title: "Region", bands: [.init(pageIndex: 2, from: 0.25, to: 0.75)])
        let source = try database.changePDFReadingFolds(documentID: original.id, change: .save(fold))
        let excerpt = Excerpt(studySetID: "", documentID: source.id, pageIndex: 2, text: "Existing note")
        try database.upsertExcerpt(excerpt)
        let service = MarginVirtualPDFService(database: database)
        let appended = try service.append(service.pages(from: .init(documentID: source.id, firstPage: 1)), to: source)
        let order = try XCTUnwrap(appended.virtualPDF?.pages)
        let moved = try service.replacePages([order[2], order[0], order[1]] + order.dropFirst(3), in: appended)
        XCTAssertEqual(moved.pdfReadingFolds?.first?.id, fold.id)
        XCTAssertEqual(moved.pdfReadingFolds?.first?.bands, [.init(pageIndex: 0, from: 0.25, to: 0.75)])
        XCTAssertEqual(database.getExcerpt(id: excerpt.id)?.pageIndex, 0)
        _ = try database.changePDFReadingFolds(documentID: moved.id, change: .remove([fold.id]))
        XCTAssertNil(database.getDocument(id: moved.id)?.pdfReadingFolds)
        XCTAssertEqual(database.getExcerpt(id: excerpt.id)?.pageIndex, 0)
    }

    @MainActor
    func testMountedReaderCollapsesChapterAndRevealsAnExistingExcerptOffscreen() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("mounted.pdf")
        try writePDF(to: file)
        let database = try MarginDatabase(path: directory.appendingPathComponent("library.sqlite").path)
        let document = MarginDocument(title: "Mounted", filePath: file.path, pageCount: 6)
        let rect = CodableRect(x: 99, y: 351, width: 30, height: 50)
        let excerpt = Excerpt(studySetID: "", documentID: document.id, pageIndex: 3, text: "Existing note", rects: [rect])
        try database.upsertDocument(document)
        try database.upsertExcerpt(excerpt)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openDocument(document)
        let window = NSWindow(contentRect: CGRect(x: -24_000, y: -24_000, width: 1100, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ReaderCoreSplitView(store: store))
        window.contentView = host
        defer { window.contentView = nil; window.close() }

        func findReader(in view: NSView) -> MarginInteractivePDFView? {
            (view as? MarginInteractivePDFView) ?? view.subviews.lazy.compactMap { findReader(in: $0) }.first
        }
        func waitForReader(_ condition: (MarginInteractivePDFView) -> Bool) async throws -> MarginInteractivePDFView {
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                if let reader = findReader(in: host), condition(reader) { return reader }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            return try XCTUnwrap(Optional<MarginInteractivePDFView>.none,
                                 "The offscreen PDF view did not mount its expected presentation.")
        }

        _ = try await waitForReader { $0.document?.pageCount == 6 }
        let fold = PDFReadingFold(title: "Answers", bands: (2...4).map { .init(pageIndex: $0, from: 0, to: 1) })
        store.savePDFReadingFold(fold, for: document)
        let collapsed = try await waitForReader { $0.document?.pageCount == 4 }
        XCTAssertEqual(collapsed.readerPageCount, 6)
        XCTAssertEqual(collapsed.foldPresentation?.slots[2].sourcePages, 2...4)
        XCTAssertFalse(collapsed.isSelectionVisibleInViewport(pageIndex: excerpt.pageIndex, rects: excerpt.rects))

        store.updateDocumentProgress(documentID: document.id, pageIndex: excerpt.pageIndex)
        store.latestPulseJump = PulseJumpRequest(documentID: document.id, pageIndex: excerpt.pageIndex,
                                                 highlightRect: rect, excerptID: excerpt.id)
        let revealed = try await waitForReader {
            $0.foldPresentation == nil && $0.document?.pageCount == 6
                && $0.isSelectionVisibleInViewport(pageIndex: excerpt.pageIndex, rects: excerpt.rects)
        }
        XCTAssertEqual(store.activePageIndex, excerpt.pageIndex)
        XCTAssertTrue(store.previewedPDFReadingFolds.contains(fold.id))
        XCTAssertTrue(revealed.isSelectionVisibleInViewport(pageIndex: excerpt.pageIndex, rects: excerpt.rects))
        XCTAssertEqual(database.getDocument(id: document.id)?.pdfReadingFolds, [fold])
        XCTAssertEqual(database.getExcerpt(id: excerpt.id)?.pageIndex, excerpt.pageIndex)
        XCTAssertEqual(database.getExcerpt(id: excerpt.id)?.rects, excerpt.rects)
        XCTAssertFalse(window.isVisible)
    }

    private func writePDF(to url: URL) throws {
        var media = CGRect(x: 0, y: 0, width: 600, height: 800)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &media, nil))
        for index in 0..<6 {
            context.beginPDFPage(nil)
            context.fill(CGRect(x: 100 + index, y: 350, width: 30, height: 100))
            context.endPDFPage()
        }
        context.closePDF()
    }
}
