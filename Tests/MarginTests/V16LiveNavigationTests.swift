import AppKit
import XCTest
@testable import MarginCore
@testable import ReaderEngine

@MainActor
final class V16LiveNavigationTests: XCTestCase {
    private func withStore(_ body: (MarginWorkspaceStore, MarginDatabase, MarginDocument) throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-live-nav-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(title: "Live reader", filePath: directory.appendingPathComponent("reader.pdf").path, pageCount: 12)
        try database.upsertDocument(document)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openDocument(document)
        do { try body(store, database, document) }
        catch {
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
        try await store.flushPendingPreferences()
        try await store.flushPendingReaderProgress()
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
    }

    func testLiveFractionAndPointDeltaUseMountedNativeCommandOwner() async throws {
        try await withStore { store, _, document in
            var commands: [ReaderViewportNavigationCommand] = []
            store.readerViewportNavigationHandler = { commands.append($0); return true }
            for (args, expected) in [
                (["fraction": "0.63"], ReaderViewportNavigationCommand.seek(0.63)),
                (["deltaY": "248.5"], ReaderViewportNavigationCommand.scroll(248.5))
            ] {
                let result = store.handleIPCRequest(IPCRequest(action: .setPresentation, documentID: document.id,
                    liveCommand: "scroll", liveArgs: args))
                XCTAssertTrue(result.ok, result.message)
                XCTAssertEqual(commands.last, expected)
            }
            XCTAssertEqual(commands.count, 2)
            store.readerViewportNavigationHandler = nil
            XCTAssertFalse(store.handleIPCRequest(IPCRequest(action: .setPresentation,
                liveCommand: "scroll", liveArgs: ["fraction": "0.5"])).ok)
            XCTAssertFalse(store.handleIPCRequest(IPCRequest(action: .setPresentation,
                liveCommand: "scroll", liveArgs: ["deltaY": "200"])).ok)
        }
    }

    func testInvalidLiveNavigationDoesNotMutateProgressOrInvokeRenderer() async throws {
        try await withStore { store, _, document in
            var called = false
            store.readerViewportNavigationHandler = { _ in called = true; return true }
            for args in [
                ["fraction": "0.4", "page": "3"],
                ["chapter": "2"], ["deltaY": "nan"], ["fraction": "inf"],
                ["fraction": "1.01"], ["direction": "sideways"], ["page": "12"], ["page": "-1"]
            ] {
                let result = store.handleIPCRequest(IPCRequest(action: .setPresentation, documentID: document.id,
                    liveCommand: "scroll", liveArgs: args))
                XCTAssertFalse(result.ok, "\(args): \(result.message)")
                XCTAssertEqual(store.activePageIndex, 0)
            }
            XCTAssertFalse(store.handleIPCRequest(IPCRequest(action: .setPresentation, documentID: "unmounted",
                liveCommand: "scroll", liveArgs: ["fraction": "0.2"])).ok)
            XCTAssertFalse(called)
            XCTAssertFalse(store.canNavigateReadingBack)
        }
    }

    func testLivePageJumpRecordsHistoryAndTabReorderRejectsUnknownDestination() async throws {
        try await withStore { store, _, document in
            let jump = store.handleIPCRequest(IPCRequest(action: .setPresentation, documentID: document.id,
                liveCommand: "scroll", liveArgs: ["page": "5"]))
            XCTAssertTrue(jump.ok, jump.message)
            XCTAssertEqual(store.activePageIndex, 5)
            XCTAssertEqual(store.latestPulseJump?.pageIndex, 5)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertEqual(store.activePageIndex, 0)
            let original = store.openReaderDocuments.map(\.id)
            for args in [["before": "missing"], ["after": "missing"], ["index": "0", "before": document.id]] {
                let result = store.handleIPCRequest(IPCRequest(action: .setPresentation, documentID: document.id,
                    liveCommand: "tab-reorder", liveArgs: args))
                XCTAssertFalse(result.ok)
                XCTAssertEqual(store.openReaderDocuments.map(\.id), original)
            }
        }
    }

    func testMountedEPUBBoundaryPointScrollPreservesForwardHistory() async throws {
        try await withStore { store, database, document in
            var epub = document
            epub.format = .epub
            epub.pageCount = 2
            try database.upsertDocument(epub)
            store.openDocument(epub)
            let controller = ReaderCoreController()
            controller.jumpToPage(1, in: store)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertTrue(store.canNavigateReadingForward)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 300),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close(); controller.clearFind() }
            let scroll = MarginReaderScrollView(frame: CGRect(x: 0, y: 0, width: 520, height: 300))
            let text = MarginReaderSelectableTextView(frame: CGRect(x: 0, y: 0, width: 520, height: 900))
            text.readerDocumentID = epub.id
            text.readerPageIndex = 0
            text.identifier = NSUserInterfaceItemIdentifier("reader.epub.live-boundary-test")
            text.string = String(repeating: "Boundary text.\n", count: 50)
            text.isVerticallyResizable = false
            scroll.documentView = text
            window.contentView = scroll
            scroll.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            store.readerDisplayMode = .continuous
            EPUBReaderNavigationCenter.shared.publish(EPUBReadingLocation(
                documentID: epub.id, sectionIndex: 0, sectionCount: 2, sectionTitle: "Start",
                metrics: EPUBViewportMetrics(characterOffset: 0, characterCount: text.string.utf16.count,
                    pageIndex: 0, pageCount: 4, fraction: 0)))
            XCTAssertTrue(controller.handleViewportNavigation(.scroll(-100), in: store))
            XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.01)
            XCTAssertTrue(store.canNavigateReadingForward, "A clamped native scroll is not a new reading jump.")
            XCTAssertTrue(store.navigateReadingForward())
            XCTAssertEqual(store.activePageIndex, 1)
        }
    }

    func testFloatingPaletteTelemetryUsesActualScreenGeometryAndClearsOwnedSelection() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: CGRect(x: 270, y: 340, width: 620, height: 440),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close(); MarginLiveTelemetryBridge.shared.clearSelection() }
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 620, height: 440))
        window.contentView = root
        let marker = ReaderLivePaletteGeometryMarker.PaletteGeometryView(frame: CGRect(x: 52, y: 81, width: 260, height: 46))
        root.addSubview(marker)
        let bridge = MarginLiveTelemetryBridge.shared
        bridge.updateSelection(text: "Selected text", documentID: "doc-a", pageIndex: 2)
        marker.publishFrame()
        var snapshot = bridge.currentSelectionSnapshot()
        let expected = window.convertToScreen(marker.convert(marker.bounds, to: nil))
        XCTAssertEqual(snapshot.paletteFrame, CodableRect(expected, isNormalized: false))
        XCTAssertTrue(snapshot.paletteVisible)
        XCTAssertNil(marker.hitTest(CGPoint(x: 10, y: 10)))
        bridge.clearSelection(forDocumentID: "doc-b")
        XCTAssertEqual(bridge.currentSelectionSnapshot().text, "Selected text")
        bridge.clearSelection(forDocumentID: "doc-a")
        snapshot = bridge.currentSelectionSnapshot()
        XCTAssertNil(snapshot.text)
        XCTAssertNil(snapshot.docID)
        XCTAssertFalse(snapshot.paletteVisible)
        XCTAssertNil(snapshot.paletteFrame)
    }
}
