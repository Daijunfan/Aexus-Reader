import AppKit
import Combine
import CoreGraphics
import Foundation
import XCTest
@testable import MarginCore
@testable import ReaderEngine

@MainActor
final class V16InkCaptureFailureTests: XCTestCase {
    private static let canvasFrame = CGRect(x: 0, y: 0, width: 120, height: 120)
    private static let captureFailureMessage = "未能读取选区内容，请重新框选"

    private enum Source: Equatable {
        case missingImage
        case invalidImage
        case markdown
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let database: MarginDatabase
        let document: MarginDocument
        let store: MarginWorkspaceStore
        let session: ReaderAnnotationSessionController
        let overlay: ReaderInteractiveOverlayNSView
        let window: NSWindow

        init(directory: URL, source: Source) throws {
            self.directory = directory
            let sourceURL = directory.appendingPathComponent(source == .markdown ? "source.md" : "source.tiff")
            let bytes: Data?
            switch source {
            case .missingImage:
                bytes = nil
            case .invalidImage:
                bytes = Data("This is deliberately not a TIFF or another image format.".utf8)
            case .markdown:
                bytes = Data("# Source text\nA rectangle in this reader has no persisted image snapshot.\n".utf8)
            }
            if let bytes { try bytes.write(to: sourceURL) }

            let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
            self.database = database
            let document = MarginDocument(
                title: "Capture failure fixture",
                filePath: sourceURL.path,
                format: source == .markdown ? .markdown : .image,
                pageCount: 1,
                fileSize: Int64(bytes?.count ?? 0)
            )
            self.document = document
            try database.upsertDocument(document)

            let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            self.store = store
            store.openDocument(document)
            store.readerShowsAnnotations = true
            store.readerZoomScale = 1
            store.readerToolMode = .rectExcerpt

            let session = ReaderAnnotationSessionController()
            self.session = session
            session.continuousExcerptMode = true
            session.activeImageViewportFrames[document.id] = V16InkCaptureFailureTests.canvasFrame

            let overlay = ReaderInteractiveOverlayNSView(frame: V16InkCaptureFailureTests.canvasFrame)
            self.overlay = overlay
            overlay.store = store
            overlay.session = session
            overlay.targetDocument = document

            // The production completion guard requires an attached view, but no visible window.
            // Only the Manager's test execution instantiates this hidden host.
            NSApplication.shared.setActivationPolicy(.prohibited)
            let window = NSWindow(
                contentRect: V16InkCaptureFailureTests.canvasFrame,
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            self.window = window
            window.isReleasedWhenClosed = false
            window.contentView = overlay
        }

        var undoDepth: Int {
            MarginUndoManager.shared.undoStacks[MarginUndoManager.documentOwnerKey(document.id)]?.count ?? 0
        }

        var excerpts: [Excerpt] {
            database.listDocumentExcerpts(documentID: document.id)
        }
    }

    private func withFixture(
        source: Source,
        _ body: @MainActor (Fixture) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-capture-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let preference = try MarginPreferenceCatalog.definition(for: "excerpt.continuous")
        let previousContinuous = UserDefaults.standard.object(forKey: preference.storageKey)
        defer {
            if let previousContinuous {
                UserDefaults.standard.set(previousContinuous, forKey: preference.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: preference.storageKey)
            }
        }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = try Fixture(directory: directory, source: source)
        var failure: Error?
        do {
            try await body(fixture)
        } catch {
            failure = error
        }

        XCTAssertFalse(fixture.window.isVisible)
        XCTAssertFalse(fixture.window.isKeyWindow)
        XCTAssertFalse(fixture.window.isMainWindow)
        fixture.overlay.detachAllObservers()
        fixture.window.contentView = nil
        fixture.window.close()
        do { try await fixture.store.flushPendingReaderProgress() }
        catch { if failure == nil { failure = error } }
        do { try await fixture.store.flushPendingPreferences() }
        catch { if failure == nil { failure = error } }
        await fixture.store.documentIndexingScope.closeAndJoin(cancelPending: true)
        MarginUndoManager.shared.clearHistory(forDocumentID: fixture.document.id)
        if let failure { throw failure }
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint, on overlay: ReaderInteractiveOverlayNSView
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: overlay.convert(point, to: nil),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: overlay.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
    }

    private func assertFailedContinuousCapture(_ fixture: Fixture, tool: ReaderToolMode) async throws {
        XCTAssertTrue(fixture.store.isDocumentReaderVisible)
        XCTAssertTrue(fixture.session.continuousExcerptMode)
        XCTAssertTrue(fixture.excerpts.isEmpty)
        XCTAssertEqual(fixture.undoDepth, 0)
        fixture.store.readerToolMode = tool

        // Wait for the real failure publication. Checking an empty DB immediately after mouseUp
        // would pass while Task.detached is still preparing the invalid placeholder.
        let completed = expectation(description: "The actual capture failure reaches its current reader")
        let failureMessage = Self.captureFailureMessage
        let observation = fixture.store.$toastMessage
            .compactMap { $0 }
            .filter { $0 == failureMessage }
            .prefix(1)
            .sink { _ in completed.fulfill() }
        defer { observation.cancel() }

        fixture.overlay.mouseDown(with: try mouseEvent(
            .leftMouseDown, at: CGPoint(x: 15, y: 20), on: fixture.overlay
        ))
        fixture.overlay.mouseDragged(with: try mouseEvent(
            .leftMouseDragged, at: CGPoint(x: 55, y: 60), on: fixture.overlay
        ))
        fixture.overlay.mouseUp(with: try mouseEvent(
            .leftMouseUp, at: CGPoint(x: 100, y: 105), on: fixture.overlay
        ))
        await fulfillment(of: [completed], timeout: 5)

        XCTAssertTrue(fixture.excerpts.isEmpty, "A failed crop/OCR must not persist an empty placeholder excerpt.")
        XCTAssertTrue(fixture.store.excerpts.isEmpty)
        XCTAssertTrue(fixture.database.listDocumentAnnotations(documentID: fixture.document.id).isEmpty)
        XCTAssertNil(fixture.session.pendingSelection)
        XCTAssertEqual(fixture.undoDepth, 0, "A rejected capture must not record a document undo snapshot.")
        XCTAssertTrue(fixture.session.undoStack.isEmpty)
    }

    func testMissingAndInvalidImageRectCapturesDoNotCreateContinuousPlaceholders() async throws {
        for source in [Source.missingImage, .invalidImage] {
            try await withFixture(source: source) { fixture in
                XCTAssertEqual(FileManager.default.fileExists(atPath: fixture.document.filePath), source == .invalidImage)
                try await assertFailedContinuousCapture(fixture, tool: .rectExcerpt)
            }
        }
    }

    func testMissingAndInvalidImageOCRCapturesDoNotCreateContinuousPlaceholders() async throws {
        for source in [Source.missingImage, .invalidImage] {
            try await withFixture(source: source) { fixture in
                XCTAssertEqual(FileManager.default.fileExists(atPath: fixture.document.filePath), source == .invalidImage)
                try await assertFailedContinuousCapture(fixture, tool: .ocrBox)
            }
        }
    }

    func testRichTextOCRMenuRequiresAnExistingSnapshotAndKeepsManualEnablement() async throws {
        try await withFixture(source: .markdown) { fixture in
            let missingSnapshot = fixture.directory.appendingPathComponent("missing-snapshot.png").path
            let validSnapshot = try makeSnapshot(in: fixture.directory)
            var excerpt = Excerpt(
                studySetID: "", documentID: fixture.document.id, pageIndex: 0,
                kind: .rectImage, text: "Existing rich-text rectangle",
                rects: [CodableRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6, isNormalized: true)]
            )
            let cases: [(snapshot: String?, enabled: Bool)] = [
                (nil, false), (missingSnapshot, false), (validSnapshot.path, true)
            ]
            for scenario in cases {
                excerpt.imagePath = scenario.snapshot
                try fixture.database.upsertExcerpt(excerpt)
                fixture.store.reloadActiveDocumentContents()
                let event = try mouseEvent(.rightMouseDown, at: CGPoint(x: 60, y: 60), on: fixture.overlay)
                // V17: Stock AppKit NSMenu is replaced by custom MN4 NSPopover on rightMouseDown.
                XCTAssertNil(fixture.overlay.menu(for: event), "Stock AppKit NSMenu must not be returned; rightMouseDown hosts custom MN4 popover.")
                fixture.overlay.rightMouseDown(with: event)
            }
            XCTAssertEqual(fixture.excerpts.count, 1)
            XCTAssertEqual(fixture.undoDepth, 0, "Opening and validating a context menu is read-only.")
        }
    }

    private func makeSnapshot(in directory: URL) throws -> URL {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let url = directory.appendingPathComponent("valid-snapshot.png")
        try png.write(to: url)
        return url
    }
}
