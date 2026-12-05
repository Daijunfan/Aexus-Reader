import XCTest
import Foundation
import AppKit
import Combine
import CoreGraphics
import PDFKit
@testable import MarginCore
@testable import ReaderEngine

/// Behavioral coverage for asynchronous reader search and document ownership.
/// Manager runs these tests; fixtures never create or activate a visible window.
final class V12ReaderSearchTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var indexingScopes: [MarginDocumentIndexingScope] = []
    private var controllers: [ReaderCoreController] = []

    @MainActor
    override func setUpWithError() throws {
        try super.setUpWithError()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus_v12_reader_search_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectory = directory
    }

    @MainActor
    override func tearDown() async throws {
        for controller in controllers {
            controller.clearFind()
            controller.primaryPDFView = nil
            controller.primaryPulseOverlay = nil
            controller.mountedPrimaryFilePath = nil
        }
        controllers.removeAll()
        for scope in indexingScopes {
            await scope.closeAndJoin(cancelPending: true)
        }
        indexingScopes.removeAll()
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        XCTAssertTrue(NSApplication.shared.windows.filter(\.isVisible).isEmpty)
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        try await super.tearDown()
    }

    func testRestorationUsesFirstHitOnNearestPage() {
        func index(in pages: [Int], near page: Int) -> Int? {
            readerFindRestorationIndex(in: pages, nearestTo: page, pageIndex: \.self)
        }

        XCTAssertNil(index(in: [], near: 0))
        XCTAssertEqual(index(in: [7], near: 20), 0)
        let pages = [2, 2, 6, 6, 6, 10, 10]
        XCTAssertEqual(index(in: pages, near: 0), 0)
        XCTAssertEqual(index(in: pages, near: 6), 2)
        XCTAssertEqual(index(in: pages, near: 7), 2)
        XCTAssertEqual(index(in: pages, near: 8), 2)
        XCTAssertEqual(index(in: pages, near: 9), 5)
        XCTAssertEqual(index(in: pages, near: 20), 5)

        let extremes = [Int.min, Int.min, Int.max]
        XCTAssertEqual(index(in: extremes, near: Int.min), 0)
        XCTAssertEqual(index(in: extremes, near: -1), 0)
        XCTAssertEqual(index(in: extremes, near: 0), 2)
        XCTAssertEqual(index(in: extremes, near: Int.max), 2)
    }

    @MainActor
    func testClearingAnAlreadyEmptySelectionDoesNotPublishChanges() {
        let controller = makeController()
        controller.activeSelectedText = "Selected passage"
        controller.activeSelectionPageIndex = 2
        controller.activeSelectionBounds = CGRect(x: 20, y: 40, width: 160, height: 18)
        controller.activeSelectionPDFRects = [
            CodableRect(CGRect(x: 20, y: 40, width: 160, height: 18), isNormalized: false)
        ]

        var publicationCount = 0
        let observation = controller.objectWillChange.sink { _ in
            publicationCount += 1
        }
        defer { observation.cancel() }

        controller.clearActiveSelection()
        XCTAssertGreaterThan(publicationCount, 0)
        XCTAssertEqual(controller.activeSelectedText, "")
        XCTAssertEqual(controller.activeSelectionPageIndex, 0)
        XCTAssertNil(controller.activeSelectionBounds)
        XCTAssertTrue(controller.activeSelectionPDFRects.isEmpty)

        publicationCount = 0
        controller.clearActiveSelection()
        controller.clearActiveSelection()
        XCTAssertEqual(publicationCount, 0, "Repeated empty selection notifications must not redraw the reader.")
    }

    @MainActor
    func testPDFFindNavigatesLiveDocumentAndWrapsInBothDirections() async throws {
        let document = try makePDFDocument(name: "navigation", pages: [
            "Opening passage without the requested term.",
            "Unicode prefix: 😀 中文. Needle appears here.",
            "The final page contains another NEEDLE."
        ])
        let store = try makeStore(documents: [document])
        let controller = makeController()
        let pdfView = try mountPDF(document, on: controller)

        await performAndAwaitFind("needle", controller: controller, store: store)

        XCTAssertEqual(controller.findMatchCount, 2)
        XCTAssertFalse(controller.findResultLimitReached)
        XCTAssertFalse(controller.isFinding)
        XCTAssertEqual(controller.currentFindMatchIndex, 0)
        XCTAssertEqual(store.activePageIndex, 1)
        try assertCurrentPDFSelection(pdfView, pageIndex: 1, text: "needle")

        controller.findNext(in: store)
        XCTAssertEqual(controller.currentFindMatchIndex, 1)
        XCTAssertEqual(store.activePageIndex, 2)
        try assertCurrentPDFSelection(pdfView, pageIndex: 2, text: "needle")

        controller.findNext(in: store)
        XCTAssertEqual(controller.currentFindMatchIndex, 0)
        XCTAssertEqual(store.activePageIndex, 1)

        controller.findPrevious(in: store)
        XCTAssertEqual(controller.currentFindMatchIndex, 1)
        XCTAssertEqual(store.activePageIndex, 2)
        try assertCurrentPDFSelection(pdfView, pageIndex: 2, text: "needle")
    }

    @MainActor
    func testMarkdownFindPublishesDocumentScopedPulseAndWraps() async throws {
        let url = temporaryDirectory.appendingPathComponent("notes.md")
        try "# Field notes\n\nA Needle appears in this local document.\n"
            .write(to: url, atomically: true, encoding: .utf8)
        let document = MarginDocument(title: "Field notes", filePath: url.path, format: .markdown)
        let store = try makeStore(documents: [document])
        let controller = makeController()

        await performAndAwaitFind("needle", controller: controller, store: store)

        XCTAssertEqual(controller.findMatchCount, 1)
        XCTAssertFalse(controller.findResultLimitReached)
        XCTAssertEqual(controller.currentFindMatchIndex, 0)
        XCTAssertEqual(store.activePageIndex, 0)
        let firstPulse = try XCTUnwrap(store.latestPulseJump)
        XCTAssertEqual(firstPulse.documentID, document.id)
        XCTAssertEqual(firstPulse.studySetID, store.activeStudySet?.id)
        XCTAssertEqual(firstPulse.pageIndex, 0)
        XCTAssertEqual(firstPulse.searchKeyword, "needle")

        controller.findNext(in: store)
        let nextPulse = try XCTUnwrap(store.latestPulseJump)
        XCTAssertNotEqual(nextPulse.id, firstPulse.id)
        XCTAssertEqual(nextPulse.documentID, document.id)
        XCTAssertEqual(nextPulse.searchKeyword, "needle")
        XCTAssertEqual(controller.currentFindMatchIndex, 0)

        controller.findPrevious(in: store)
        let previousPulse = try XCTUnwrap(store.latestPulseJump)
        XCTAssertNotEqual(previousPulse.id, nextPulse.id)
        XCTAssertEqual(previousPulse.documentID, document.id)
        XCTAssertEqual(previousPulse.pageIndex, 0)
        XCTAssertEqual(controller.currentFindMatchIndex, 0)
    }

    @MainActor
    func testClearFindCancelsPendingSearchWithoutRevivingMatches() async throws {
        let document = try makePDFDocument(name: "cancelled", pages: [
            "Opening page.",
            "Needle on the second page.",
            "Needle on the third page."
        ])
        let store = try makeStore(documents: [document])
        let cancelledController = makeController()
        let cancelledPDFView = try mountPDF(document, on: cancelledController)
        var revivedCounts: [Int] = []
        let observation = cancelledController.$findMatchCount
            .dropFirst()
            .filter { $0 > 0 }
            .sink { revivedCounts.append($0) }
        defer { observation.cancel() }

        cancelledController.findQuery = "needle"
        cancelledController.performFind(query: "needle", in: store)
        XCTAssertTrue(cancelledController.isFinding)
        cancelledController.clearFind()
        XCTAssertFalse(cancelledController.isFinding)
        XCTAssertEqual(cancelledController.findMatchCount, 0)

        // A second controller completes real work on the shared serial search worker.
        // This observes work after the cancelled request without a timing-based sleep
        // or a replacement query that could hide a broken clearFind implementation.
        let barrierController = makeController()
        let barrierPDFView = try mountPDF(document, on: barrierController)
        await performAndAwaitFind("unfindabletoken", controller: barrierController, store: store)

        XCTAssertEqual(barrierController.findMatchCount, 0)
        XCTAssertNotNil(barrierPDFView.document)
        XCTAssertTrue(revivedCounts.isEmpty)
        XCTAssertFalse(cancelledController.isFinding)
        XCTAssertEqual(cancelledController.findMatchCount, 0)
        XCTAssertEqual(cancelledController.currentFindMatchIndex, 0)
        XCTAssertTrue(cancelledPDFView.highlightedSelections?.isEmpty ?? true)
        XCTAssertNil(cancelledPDFView.currentSelection)
        XCTAssertEqual(store.activePageIndex, 0)
    }

    @MainActor
    func testSwitchingDocumentsRejectsOldMountedPDFSearchAndNavigation() async throws {
        let first = try makePDFDocument(name: "first", pages: [
            "Opening page.",
            "Needle on the second page.",
            "Needle on the third page."
        ])
        let second = try makePDFDocument(name: "second", pages: [
            "The new document has no matching text."
        ])
        let store = try makeStore(documents: [first, second])
        let controller = makeController()
        let oldPDFView = try mountPDF(first, on: controller)
        await performAndAwaitFind("needle", controller: controller, store: store)
        XCTAssertEqual(controller.findMatchCount, 2)

        // Simulate the interval between store navigation and NSView document mounting.
        store.selectMountedDocument(second.id)
        XCTAssertEqual(store.activeDocument?.id, second.id)
        XCTAssertEqual(store.activePageIndex, 0)
        controller.findNext(in: store)
        controller.findPrevious(in: store)
        XCTAssertEqual(controller.findMatchCount, 0)
        XCTAssertEqual(store.activePageIndex, 0)

        await performAndAwaitFind(
            "needle", controller: controller, store: store, requiresAsyncWork: false
        )
        XCTAssertEqual(store.activeDocument?.id, second.id)
        XCTAssertEqual(store.activePageIndex, 0)
        XCTAssertEqual(store.database.getDocument(id: second.id)?.currentPage, 0)
        XCTAssertEqual(controller.findMatchCount, 0)
        XCTAssertTrue(oldPDFView.highlightedSelections?.isEmpty ?? true)
    }

    @MainActor
    func testReplacingPDFAtSamePathInvalidatesOldSelectionDescriptors() async throws {
        let document = try makePDFDocument(name: "remounted", pages: [
            "Opening page.",
            "Needle on the second page.",
            "Needle on the third page."
        ])
        let store = try makeStore(documents: [document])
        let controller = makeController()
        let pdfView = try mountPDF(document, on: controller)
        await performAndAwaitFind("needle", controller: controller, store: store)
        let previousPage = store.activePageIndex
        let oldPDF = try XCTUnwrap(pdfView.document)
        let replacement = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: document.filePath)))
        XCTAssertFalse(oldPDF === replacement)

        // IDs and paths match, but the live PDFKit page objects now belong to a new document.
        pdfView.document = replacement
        controller.findNext(in: store)

        XCTAssertEqual(store.activePageIndex, previousPage)
        XCTAssertEqual(controller.findMatchCount, 0)
        XCTAssertTrue(pdfView.highlightedSelections?.isEmpty ?? true)
        XCTAssertNil(pdfView.currentSelection)
    }

    @MainActor
    private func makeController() -> ReaderCoreController {
        let controller = ReaderCoreController()
        controllers.append(controller)
        return controller
    }

    @MainActor
    private func makeStore(documents: [MarginDocument]) throws -> MarginWorkspaceStore {
        let databaseURL = temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString).sqlite")
        let database = try MarginDatabase(path: databaseURL.path)
        for document in documents {
            try database.upsertDocument(document)
        }
        let scope = MarginDocumentIndexingScope()
        indexingScopes.append(scope)
        let store = MarginWorkspaceStore(database: database, indexingScope: scope)
        _ = store.createStudySet(
            title: "Reader search fixtures", documentIDs: documents.map(\.id), openImmediately: true
        )
        return store
    }

    @MainActor
    private func mountPDF(_ document: MarginDocument, on controller: ReaderCoreController) throws -> PDFView {
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: document.filePath)))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 720, height: 640))
        view.document = pdf
        view.displayMode = .singlePageContinuous
        controller.primaryPDFView = view
        controller.mountedPrimaryFilePath = document.filePath
        return view
    }

    @MainActor
    private func performAndAwaitFind(
        _ query: String,
        controller: ReaderCoreController,
        store: MarginWorkspaceStore,
        requiresAsyncWork: Bool = true
    ) async {
        let finished = expectation(description: "Search finished: \(query)")
        var observedStart = false
        var fulfilled = false
        let observation = controller.$isFinding.sink { isFinding in
            if isFinding {
                observedStart = true
            } else if observedStart && !fulfilled {
                fulfilled = true
                finished.fulfill()
            }
        }
        defer { observation.cancel() }

        controller.findQuery = query
        controller.performFind(query: query, in: store)
        if requiresAsyncWork {
            XCTAssertTrue(observedStart, "A mounted document search must expose its pending state.")
        }
        if !controller.isFinding && !fulfilled {
            // Immediate rejection, such as a store/PDFView document mismatch, is valid.
            fulfilled = true
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 8.0)
    }

    @MainActor
    private func assertCurrentPDFSelection(_ view: PDFView, pageIndex: Int, text: String) throws {
        let document = try XCTUnwrap(view.document)
        let selection = try XCTUnwrap(view.currentSelection)
        let page = try XCTUnwrap(selection.pages.first)
        XCTAssertTrue(page.document === document, "A worker-owned PDFSelection must never reach the live view.")
        XCTAssertEqual(document.index(for: page), pageIndex)
        XCTAssertEqual(selection.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), text)
        let bounds = selection.bounds(for: page)
        XCTAssertGreaterThan(bounds.width, 0)
        XCTAssertGreaterThan(bounds.height, 0)
    }

    @MainActor
    private func makePDFDocument(name: String, pages: [String]) throws -> MarginDocument {
        let url = temporaryDirectory.appendingPathComponent("\(name).pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for text in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (text as NSString).draw(
                in: CGRect(x: 48, y: 620, width: 490, height: 120),
                withAttributes: [.font: NSFont.systemFont(ofSize: 14)]
            )
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return MarginDocument(title: name, filePath: url.path, format: .pdf, pageCount: pages.count)
    }
}
