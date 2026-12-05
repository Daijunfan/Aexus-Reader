import AppKit
import Foundation
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Exercises the production mouse-event path against document-owned SQLite records.
/// The image canvas needs only document metadata and a viewport for these contracts:
/// no NSWindow, image decoder, app launch, renderer snapshot, or timing wait is used.
@MainActor
final class V16InkGestureTests: XCTestCase {
    private static let canvasFrame = CGRect(x: 0, y: 0, width: 100, height: 100)

    @MainActor
    private final class Fixture {
        let directory: URL
        let database: MarginDatabase
        let document: MarginDocument
        let otherDocument: MarginDocument
        let store: MarginWorkspaceStore
        let session: ReaderAnnotationSessionController
        let overlay: ReaderInteractiveOverlayNSView
        var additionalStores: [MarginWorkspaceStore] = []
        var additionalSessions: [ReaderAnnotationSessionController] = []
        var additionalOverlays: [ReaderInteractiveOverlayNSView] = []

        init(directory: URL, frame: CGRect) throws {
            self.directory = directory
            let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
            self.database = database
            let document = MarginDocument(
                title: "Ink source A",
                filePath: directory.appendingPathComponent("a.tiff").path,
                format: .image,
                pageCount: 3
            )
            let otherDocument = MarginDocument(
                title: "Ink source B",
                filePath: directory.appendingPathComponent("b.tiff").path,
                format: .image,
                pageCount: 3
            )
            self.document = document
            self.otherDocument = otherDocument
            try database.upsertDocument(document)
            try database.upsertDocument(otherDocument)

            let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            self.store = store
            store.openDocument(document)
            store.readerToolMode = .pen
            store.readerZoomScale = 1
            store.readerShowsAnnotations = true

            let session = ReaderAnnotationSessionController()
            self.session = session
            session.activeImageViewportFrames = [document.id: frame, otherDocument.id: frame]
            let overlay = ReaderInteractiveOverlayNSView(frame: frame)
            self.overlay = overlay
            overlay.store = store
            overlay.session = session
            overlay.targetDocument = document
        }

        func annotations(for documentID: String) -> [PageAnnotation] {
            database.listDocumentAnnotations(documentID: documentID)
        }

        var undoDepth: Int {
            MarginUndoManager.shared.undoStacks[MarginUndoManager.documentOwnerKey(document.id)]?.count ?? 0
        }
    }

    private enum Interruption: String, CaseIterable {
        case document
        case sourcePath
        case page
        case tool
        case store
        case session
        case imageViewport
        case overlaySize
        case detach
        case zoom
        case route
    }

    private func withFixture(_ body: (Fixture) throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-ink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = try Fixture(directory: directory, frame: Self.canvasFrame)
        var failure: Error?
        do {
            try body(fixture)
            XCTAssertNil(fixture.overlay.window)
            XCTAssertNil(fixture.overlay.superview)
        } catch {
            failure = error
        }
        for overlay in [fixture.overlay] + fixture.additionalOverlays {
            overlay.detachAllObservers()
        }
        for store in [fixture.store] + fixture.additionalStores {
            do { try await store.flushPendingReaderProgress() }
            catch { if failure == nil { failure = error } }
            do { try await store.flushPendingPreferences() }
            catch { if failure == nil { failure = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        MarginUndoManager.shared.clearHistory(forDocumentID: fixture.document.id)
        MarginUndoManager.shared.clearHistory(forDocumentID: fixture.otherDocument.id)
        if let failure { throw failure }
    }

    /// Convert from the canvas to the event's coordinate space so an unattached,
    /// flipped NSView uses the same inverse conversion as production mouseDown/up.
    private func send(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        to overlay: ReaderInteractiveOverlayNSView,
        modifiers: NSEvent.ModifierFlags = []
    ) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: overlay.convert(point, to: nil),
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        switch type {
        case .leftMouseDown: overlay.mouseDown(with: event)
        case .leftMouseDragged: overlay.mouseDragged(with: event)
        case .leftMouseUp: overlay.mouseUp(with: event)
        default: XCTFail("Unexpected event kind in the ink fixture")
        }
    }

    private func beginStroke(in fixture: Fixture) throws {
        try send(.leftMouseDown, at: CGPoint(x: 12, y: 18), to: fixture.overlay)
        try send(.leftMouseDragged, at: CGPoint(x: 31, y: 33), to: fixture.overlay)
        XCTAssertNotNil(fixture.session.selectionUIRequestID)
    }

    private func interrupt(_ interruption: Interruption, fixture: Fixture) {
        switch interruption {
        case .document:
            fixture.store.openDocument(fixture.otherDocument)
            fixture.overlay.targetDocument = fixture.otherDocument
        case .sourcePath:
            var replacement = fixture.document
            replacement.filePath = fixture.directory.appendingPathComponent("replacement.tiff").path
            fixture.overlay.targetDocument = replacement
        case .page:
            fixture.store.updateDocumentProgress(documentID: fixture.document.id, pageIndex: 1)
        case .tool:
            fixture.store.readerToolMode = .shapeArrow
        case .store:
            let replacement = MarginWorkspaceStore(
                database: fixture.database,
                preferencePersistencePolicy: .synchronous
            )
            replacement.openDocument(fixture.document)
            replacement.readerToolMode = .pen
            replacement.readerZoomScale = 1
            fixture.additionalStores.append(replacement)
            fixture.overlay.store = replacement
        case .session:
            let replacement = ReaderAnnotationSessionController()
            replacement.activeImageViewportFrames = fixture.session.activeImageViewportFrames
            fixture.additionalSessions.append(replacement)
            fixture.overlay.session = replacement
        case .imageViewport:
            fixture.session.activeImageViewportFrames[fixture.document.id] =
                CGRect(x: 10, y: 10, width: 80, height: 80)
        case .overlaySize:
            fixture.overlay.setFrameSize(NSSize(width: 130, height: 100))
        case .detach:
            fixture.overlay.detachAllObservers()
        case .zoom:
            fixture.store.readerZoomScale = 1.5
        case .route:
            fixture.store.openLibrary(section: .documents)
        }
    }

    private func restoreBaseContext(_ fixture: Fixture, tool: ReaderToolMode = .pen) {
        fixture.overlay.detachAllObservers()
        fixture.store.openDocument(fixture.document)
        fixture.store.updateDocumentProgress(documentID: fixture.document.id, pageIndex: 0)
        fixture.store.readerToolMode = tool
        fixture.store.readerZoomScale = 1
        fixture.store.readerShowsAnnotations = true
        fixture.session.activeImageViewportFrames = [
            fixture.document.id: Self.canvasFrame,
            fixture.otherDocument.id: Self.canvasFrame
        ]
        fixture.overlay.store = fixture.store
        fixture.overlay.session = fixture.session
        fixture.overlay.targetDocument = fixture.document
        fixture.overlay.setFrameSize(Self.canvasFrame.size)
    }

    func testPenAndHighlighterPersistTheMouseUpEndpointExactlyOnce() async throws {
        for tool in [ReaderToolMode.pen, .highlighter] {
            try await withFixture { fixture in
                fixture.store.readerToolMode = tool
                try beginStroke(in: fixture)
                XCTAssertTrue(fixture.annotations(for: fixture.document.id).isEmpty)
                try send(.leftMouseUp, at: CGPoint(x: 79, y: 66), to: fixture.overlay)

                let saved = fixture.annotations(for: fixture.document.id)
                XCTAssertEqual(saved.count, 1, tool.rawValue)
                let annotation = try XCTUnwrap(saved.first)
                XCTAssertEqual(annotation.kind, tool == .pen ? .inkPen : .highlighterStroke)
                XCTAssertEqual(annotation.documentID, fixture.document.id)
                XCTAssertEqual(annotation.studySetID, "")
                XCTAssertEqual(annotation.pageIndex, 0)
                XCTAssertNil(annotation.linkedNodeID)
                XCTAssertEqual(annotation.points.count, 3)
                let endpoint = try XCTUnwrap(annotation.points.last)
                XCTAssertEqual(endpoint.x, 0.79, accuracy: 0.000_001)
                XCTAssertEqual(endpoint.y, 0.34, accuracy: 0.000_001)
                XCTAssertEqual(fixture.undoDepth, 1)

                try send(.leftMouseUp, at: CGPoint(x: 90, y: 90), to: fixture.overlay)
                XCTAssertEqual(fixture.annotations(for: fixture.document.id), saved)
                XCTAssertEqual(fixture.undoDepth, 1, "A repeated release must not create a second edit.")
                XCTAssertTrue(fixture.database.listStudySets(includeTrashed: true).isEmpty)
            }
        }
    }

    func testSparseStrokeCanFinishWithoutAnIntermediateDragEvent() async throws {
        try await withFixture { fixture in
            try send(.leftMouseDown, at: CGPoint(x: 10, y: 20), to: fixture.overlay)
            try send(.leftMouseUp, at: CGPoint(x: 45, y: 60), to: fixture.overlay)
            let saved = fixture.annotations(for: fixture.document.id)
            XCTAssertEqual(saved.count, 1)
            let points = try XCTUnwrap(saved.first).points
            XCTAssertEqual(points.count, 2)
            let endpoint = try XCTUnwrap(points.last)
            XCTAssertEqual(endpoint.x, 0.45, accuracy: 0.000_001)
            XCTAssertEqual(endpoint.y, 0.40, accuracy: 0.000_001)
        }
    }

    func testContextChangesCancelTheOldStrokeAndAllowTheNextStroke() async throws {
        for interruption in Interruption.allCases {
            try await withFixture { fixture in
                try beginStroke(in: fixture)
                interrupt(interruption, fixture: fixture)
                try send(.leftMouseDragged, at: CGPoint(x: 55, y: 50), to: fixture.overlay)
                try send(.leftMouseUp, at: CGPoint(x: 79, y: 66), to: fixture.overlay)
                XCTAssertTrue(fixture.annotations(for: fixture.document.id).isEmpty, interruption.rawValue)
                XCTAssertTrue(fixture.annotations(for: fixture.otherDocument.id).isEmpty, interruption.rawValue)
                XCTAssertEqual(fixture.undoDepth, 0, interruption.rawValue)

                restoreBaseContext(fixture)
                try beginStroke(in: fixture)
                try send(.leftMouseUp, at: CGPoint(x: 79, y: 66), to: fixture.overlay)
                let saved = fixture.annotations(for: fixture.document.id)
                XCTAssertEqual(saved.count, 1, "\(interruption.rawValue) must not disable later gestures.")
                XCTAssertEqual(saved.first?.pageIndex, 0, interruption.rawValue)
                XCTAssertEqual(saved.first?.kind, .inkPen, interruption.rawValue)
                XCTAssertEqual(fixture.undoDepth, 1, interruption.rawValue)
            }
        }
    }

    private func seedEraserAnnotations(in fixture: Fixture) throws -> [PageAnnotation] {
        func stroke(x: Double, y: Double, page: Int = 0) -> PageAnnotation {
            PageAnnotation(
                studySetID: "",
                documentID: fixture.document.id,
                pageIndex: page,
                kind: .inkPen,
                points: [
                    CodablePoint(x: x, y: y),
                    CodablePoint(x: x + 0.2, y: y)
                ],
                rect: CodableRect(x: x, y: y, width: 0.2, height: 0.002, isNormalized: true),
                lineWidth: 2,
                opacity: 1
            )
        }
        let annotations = [
            stroke(x: 0.15, y: 0.75), // View: x 15...35, y 25.
            stroke(x: 0.65, y: 0.25), // View: x 65...85, y 75.
            stroke(x: 0.65, y: 0.85), // Untouched: x 65...85, y 15.
            stroke(x: 0.15, y: 0.75, page: 1) // Same geometry on another image page.
        ]
        for annotation in annotations { try fixture.database.upsertAnnotation(annotation) }
        fixture.store.reloadActiveDocumentContents()
        fixture.store.readerToolMode = .eraser
        return try annotations.map { try XCTUnwrap(fixture.database.getAnnotation(id: $0.id)) }
    }

    func testEraserWaitsForMouseUpAndCreatesOneDocumentUndoStep() async throws {
        try await withFixture { fixture in
            let originals = try seedEraserAnnotations(in: fixture)
            let originalSet = Set(originals)
            try send(.leftMouseDown, at: CGPoint(x: 25, y: 25), to: fixture.overlay)
            try send(.leftMouseDragged, at: CGPoint(x: 75, y: 75), to: fixture.overlay)
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), originalSet)
            XCTAssertEqual(Set(fixture.store.annotations), originalSet)
            XCTAssertEqual(fixture.undoDepth, 0, "Eraser preview must not persist partial edits.")

            try send(.leftMouseUp, at: CGPoint(x: 75, y: 75), to: fixture.overlay)
            let survivors = Set([originals[2], originals[3]])
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), survivors)
            XCTAssertEqual(fixture.undoDepth, 1)
            try send(.leftMouseUp, at: CGPoint(x: 75, y: 75), to: fixture.overlay)
            XCTAssertEqual(fixture.undoDepth, 1)
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), survivors)

            XCTAssertTrue(MarginUndoManager.shared.undo(in: fixture.store))
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), originalSet)
            XCTAssertTrue(MarginUndoManager.shared.redo(in: fixture.store))
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), survivors)
        }
    }

    func testCancelledEraserDoesNotDeleteOrLeakItsPreviewIntoTheNextGesture() async throws {
        for interruption in [Interruption.document, .imageViewport, .detach] {
            try await withFixture { fixture in
                let originals = try seedEraserAnnotations(in: fixture)
                let originalSet = Set(originals)
                try send(.leftMouseDown, at: CGPoint(x: 25, y: 25), to: fixture.overlay)
                try send(.leftMouseDragged, at: CGPoint(x: 75, y: 75), to: fixture.overlay)
                interrupt(interruption, fixture: fixture)
                try send(.leftMouseUp, at: CGPoint(x: 75, y: 75), to: fixture.overlay)
                XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), originalSet, interruption.rawValue)
                XCTAssertEqual(fixture.undoDepth, 0, interruption.rawValue)

                restoreBaseContext(fixture, tool: .eraser)
                try send(.leftMouseDown, at: CGPoint(x: 75, y: 15), to: fixture.overlay)
                try send(.leftMouseUp, at: CGPoint(x: 75, y: 15), to: fixture.overlay)
                XCTAssertEqual(
                    Set(fixture.annotations(for: fixture.document.id)),
                    Set([originals[0], originals[1], originals[3]]),
                    "Cancelled IDs must not leak into a later erasure: \(interruption.rawValue)"
                )
                XCTAssertEqual(fixture.undoDepth, 1, interruption.rawValue)
            }
        }
    }

    func testStationaryPenPressPersistsOneUndoableDot() async throws {
        try await withFixture { fixture in
            let location = CGPoint(x: 42, y: 57)
            try send(.leftMouseDown, at: location, to: fixture.overlay)
            XCTAssertTrue(fixture.annotations(for: fixture.document.id).isEmpty)
            XCTAssertEqual(fixture.undoDepth, 0)
            try send(.leftMouseUp, at: location, to: fixture.overlay)

            let saved = fixture.annotations(for: fixture.document.id)
            XCTAssertEqual(saved.count, 1, "A stationary press is an ink dot, not an empty gesture.")
            let dot = try XCTUnwrap(saved.first)
            XCTAssertEqual(dot.kind, .inkPen)
            XCTAssertEqual(dot.documentID, fixture.document.id)
            XCTAssertEqual(dot.pageIndex, 0)
            XCTAssertEqual(dot.studySetID, "")
            XCTAssertEqual(dot.points.count, 1)
            let point = try XCTUnwrap(dot.points.first)
            XCTAssertEqual(point.x, 0.42, accuracy: 0.000_001)
            XCTAssertEqual(point.y, 0.43, accuracy: 0.000_001)
            XCTAssertGreaterThan(dot.lineWidth, 0)
            XCTAssertGreaterThan(dot.rect.width, 0)
            XCTAssertGreaterThan(dot.rect.height, 0)
            XCTAssertEqual(fixture.undoDepth, 1)

            try send(.leftMouseUp, at: location, to: fixture.overlay)
            XCTAssertEqual(fixture.annotations(for: fixture.document.id), saved)
            XCTAssertEqual(fixture.undoDepth, 1)
            XCTAssertTrue(MarginUndoManager.shared.undo(in: fixture.store))
            XCTAssertTrue(fixture.annotations(for: fixture.document.id).isEmpty)
            XCTAssertTrue(MarginUndoManager.shared.redo(in: fixture.store))
            XCTAssertEqual(fixture.annotations(for: fixture.document.id), saved)
        }
    }

    func testEraserReleaseSweepsAcrossThinInkWithoutIntermediateEvents() async throws {
        try await withFixture { fixture in
            let crossed = PageAnnotation(
                studySetID: "",
                documentID: fixture.document.id,
                pageIndex: 0,
                kind: .inkPen,
                points: [CodablePoint(x: 0.5, y: 0.45), CodablePoint(x: 0.5, y: 0.55)],
                rect: CodableRect(x: 0.5, y: 0.45, width: 0.002, height: 0.1, isNormalized: true),
                lineWidth: 1
            )
            let distant = PageAnnotation(
                studySetID: "",
                documentID: fixture.document.id,
                pageIndex: 0,
                kind: .inkPen,
                points: [CodablePoint(x: 0.5, y: 0.8), CodablePoint(x: 0.5, y: 0.9)],
                rect: CodableRect(x: 0.5, y: 0.8, width: 0.002, height: 0.1, isNormalized: true),
                lineWidth: 1
            )
            try fixture.database.upsertAnnotation(crossed)
            try fixture.database.upsertAnnotation(distant)
            fixture.store.reloadActiveDocumentContents()
            fixture.store.readerToolMode = .eraser
            let originalSet = Set(fixture.annotations(for: fixture.document.id))
            let distantSaved = try XCTUnwrap(fixture.database.getAnnotation(id: distant.id))

            // Both samples are 40 points from the crossed vertical stroke. Only
            // the swept segment intersects it; the upper stroke stays 30+ points away.
            try send(.leftMouseDown, at: CGPoint(x: 10, y: 50), to: fixture.overlay)
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), originalSet)
            XCTAssertEqual(fixture.undoDepth, 0)
            try send(.leftMouseUp, at: CGPoint(x: 90, y: 50), to: fixture.overlay)
            XCTAssertNil(fixture.database.getAnnotation(id: crossed.id))
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), Set([distantSaved]))
            XCTAssertEqual(fixture.undoDepth, 1)

            try send(.leftMouseUp, at: CGPoint(x: 90, y: 50), to: fixture.overlay)
            XCTAssertEqual(fixture.undoDepth, 1)
            XCTAssertTrue(MarginUndoManager.shared.undo(in: fixture.store))
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), originalSet)
            XCTAssertTrue(MarginUndoManager.shared.redo(in: fixture.store))
            XCTAssertEqual(Set(fixture.annotations(for: fixture.document.id)), Set([distantSaved]))
        }
    }

    func testDetachingOldPaneCannotInvalidateTheNewPaneSelectionRequest() async throws {
        try await withFixture { fixture in
            try beginStroke(in: fixture)
            let oldRequest = try XCTUnwrap(fixture.session.selectionUIRequestID)

            fixture.store.openDocument(fixture.otherDocument)
            fixture.store.readerToolMode = .pen
            let nextPane = ReaderInteractiveOverlayNSView(frame: Self.canvasFrame)
            nextPane.store = fixture.store
            nextPane.session = fixture.session
            nextPane.targetDocument = fixture.otherDocument
            fixture.additionalOverlays.append(nextPane)
            try send(.leftMouseDown, at: CGPoint(x: 15, y: 20), to: nextPane)
            let newRequest = try XCTUnwrap(fixture.session.selectionUIRequestID)
            XCTAssertNotEqual(newRequest, oldRequest)

            fixture.overlay.detachAllObservers()
            XCTAssertEqual(fixture.session.selectionUIRequestID, newRequest)
            try send(.leftMouseUp, at: CGPoint(x: 80, y: 80), to: fixture.overlay)
            XCTAssertEqual(fixture.session.selectionUIRequestID, newRequest)
            try send(.leftMouseDragged, at: CGPoint(x: 35, y: 40), to: nextPane)
            try send(.leftMouseUp, at: CGPoint(x: 70, y: 60), to: nextPane)
            XCTAssertTrue(fixture.annotations(for: fixture.document.id).isEmpty)
            XCTAssertEqual(fixture.annotations(for: fixture.otherDocument.id).count, 1)
            XCTAssertNil(nextPane.window)
        }
    }
}
