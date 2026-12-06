import AppKit
import Foundation
import SwiftUI
import XCTest
import ReviewEngine
@testable import MarginCore
@testable import ReaderEngine

/// Production spread + overlay integration. Only Manager runs this suite.
/// Windows are attached for real AppKit coordinates but are never ordered on screen.
@MainActor
final class V16InkEPUBSurfaceTests: XCTestCase {
    @MainActor
    private struct ReaderHost: View {
        let sheet: NativeRichTextSelectableSheet
        let store: MarginWorkspaceStore
        let session: ReaderAnnotationSessionController
        let document: MarginDocument

        var body: some View {
            ZStack {
                NativeEPUBTextSheet(sheet: sheet)
                ReaderInteractiveOverlayBridge(
                    store: store, session: session, targetDocument: document
                )
            }
        }
    }

    private enum FixtureError: Error {
        case layoutDidNotSettle
        case selectionCallbackDidNotArrive
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let sourceURL: URL
        let databaseURL: URL
        var database: MarginDatabase
        var document: MarginDocument
        var store: MarginWorkspaceStore
        var session: ReaderAnnotationSessionController
        var source: String
        var sourceIdentity: String
        var fontSize: CGFloat = 16
        var viewport = NSSize(width: 1_000, height: 620)
        var initialOffset: Int?
        var host: NSHostingView<ReaderHost>?
        var window: NSWindow?
        var selectedRange: NSRange?
        var selectedText = ""
        var selectionRect = CGRect.zero
        private let selectionToken = UUID()
        private let scrollTrigger = UUID()

        init(directory: URL) throws {
            let sourceURL = directory.appendingPathComponent("source.epub")
            let databaseURL = directory.appendingPathComponent("surface.sqlite")
            let source = (1...100).map {
                "Paragraph \($0): Alpha source anchors keep every reader mark beside its own words through pagination and native text reflow.\n"
            }.joined()
            try Self.archive(source).write(to: sourceURL, options: .atomic)
            let sourceIdentity = try XCTUnwrap(NativeReaderSourceVersion(url: sourceURL)).cacheIdentity
            let database = try MarginDatabase(path: databaseURL.path)
            let document = MarginDocument(
                title: "EPUB surface integration",
                filePath: sourceURL.path,
                format: .epub,
                pageCount: 1
            )
            try database.upsertDocument(document)
            let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            self.directory = directory
            self.sourceURL = sourceURL
            self.databaseURL = databaseURL
            self.source = source
            self.sourceIdentity = sourceIdentity
            self.database = database
            self.document = document
            self.store = store
            self.session = ReaderAnnotationSessionController()
            configureStore()
            mount()
        }

        private static func archive(_ source: String) throws -> Data {
            let stamp = Date(timeIntervalSince1970: 1_700_000_000)
            let entries = [
                ("mimetype", "application/epub+zip"),
                ("META-INF/container.xml", "<container><rootfiles><rootfile full-path='OPS/package.opf'/></rootfiles></container>"),
                ("OPS/package.opf", "<package><metadata><title>Surface fixture</title></metadata><manifest><item id='chapter' href='chapter.xhtml' media-type='application/xhtml+xml'/></manifest><spine><itemref idref='chapter'/></spine></package>"),
                ("OPS/chapter.xhtml", "<html><body><p>\(source)</p></body></html>")
            ]
            return try MarginZipArchive.archive(
                entries: entries.map {
                    MarginZipEntry(path: $0.0, data: Data($0.1.utf8), modifiedAt: stamp)
                },
                compress: false
            )
        }

        private func configureStore() {
            store.openDocument(document)
            store.readerToolMode = .pen
            store.readerDisplayMode = .twoPage
            store.readerZoomScale = 1
            store.readerShowsAnnotations = true
            session.continuousExcerptMode = false
        }

        private func sheet() -> NativeRichTextSelectableSheet {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = 1.2
            paragraph.paragraphSpacing = 4
            let content = NSAttributedString(
                string: source,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
                    .paragraphStyle: paragraph
                ]
            )
            return NativeRichTextSelectableSheet(
                attributedContent: content,
                contentCacheKey: "\(sourceIdentity)|\(fontSize)",
                paperColor: .white,
                backdropColor: .lightGray,
                horizontalInset: 30,
                verticalInset: 28,
                bottomReadingInset: 73,
                documentID: document.id,
                readerSourceIdentity: sourceIdentity,
                pageIndex: 0,
                readerToolMode: store.readerToolMode,
                readerDisplayMode: .twoPage,
                sectionIdentity: "\(document.id)#0",
                clearSelectionToken: selectionToken,
                scrollTrigger: scrollTrigger,
                initialCharacterOffset: initialOffset,
                onSelectionRangeChanged: { [weak self] range in self?.selectedRange = range },
                onSelectionChanged: { [weak self] text, rect in
                    self?.selectedText = text
                    self?.selectionRect = rect
                }
            )
        }

        private func rootView() -> ReaderHost {
            ReaderHost(sheet: sheet(), store: store, session: session, document: document)
        }

        private func mount() {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let host = NSHostingView(rootView: rootView())
            host.frame = CGRect(origin: .zero, size: viewport)
            let window = NSWindow(
                contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            self.host = host
            self.window = window
        }

        private func refreshRoot() {
            host?.rootView = rootView()
            window?.setContentSize(viewport)
            host?.setFrameSize(viewport)
        }

        private func unmount() {
            if let host {
                for overlay in Self.views(ReaderInteractiveOverlayNSView.self, in: host) {
                    overlay.detachAllObservers()
                }
            }
            window?.contentView = nil
            window?.close()
            window = nil
            host = nil
        }

        private static func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
            var result = (root as? T).map { [$0] } ?? []
            for child in root.subviews { result.append(contentsOf: views(type, in: child)) }
            return result
        }

        func overlay() throws -> ReaderInteractiveOverlayNSView {
            let host = try XCTUnwrap(host)
            let overlays = Self.views(ReaderInteractiveOverlayNSView.self, in: host)
            XCTAssertEqual(overlays.count, 1, "The real mount has one overlay for the whole spread.")
            return try XCTUnwrap(overlays.first)
        }

        func scroll() throws -> MarginReaderScrollView {
            let host = try XCTUnwrap(host)
            return try XCTUnwrap(
                Self.views(MarginReaderScrollView.self, in: host).first {
                    $0.readerDocumentID == document.id && !$0.readerTextSurfaces.isEmpty
                }
            )
        }

        func surfaces() throws -> [EPUBRichTextSurface] {
            try scroll().readerTextSurfaces.sorted { $0.pageOrdinal < $1.pageOrdinal }
        }

        var annotations: [PageAnnotation] {
            database.listDocumentAnnotations(documentID: document.id)
        }

        var undoDepth: Int {
            MarginUndoManager.shared.undoStacks[MarginUndoManager.documentOwnerKey(document.id)]?.count ?? 0
        }

        func settle(after oldRevision: UUID? = nil) async throws {
            var previous: UUID?
            var stablePasses = 0
            for _ in 0..<100 {
                host?.layoutSubtreeIfNeeded()
                if let host,
                   let scroll = Self.views(MarginReaderScrollView.self, in: host).first(where: {
                       $0.readerDocumentID == document.id && !$0.readerTextSurfaces.isEmpty
                   }),
                   let overlay = Self.views(ReaderInteractiveOverlayNSView.self, in: host).first,
                   oldRevision == nil || scroll.readerTextLayoutRevision != oldRevision {
                    let revision = scroll.readerTextLayoutRevision
                    stablePasses = revision == previous ? stablePasses + 1 : 0
                    previous = revision
                    if stablePasses >= 3 {
                        overlay.rebindSiblingPDFViewIfNeeded()
                        XCTAssertFalse(window?.isVisible ?? true)
                        XCTAssertTrue(overlay.window === window)
                        return
                    }
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("The real native spread did not publish a stable surface revision.")
            throw FixtureError.layoutDidNotSettle
        }

        func setTool(_ tool: ReaderToolMode) async throws {
            store.readerToolMode = tool
            refreshRoot()
            try await settle()
        }

        func step(_ direction: Int) async throws {
            let scroll = try scroll()
            let oldRevision = scroll.readerTextLayoutRevision
            scroll.pageViewport(direction)
            try await settle(after: oldRevision)
        }

        func reflow(fontSize: CGFloat, width: CGFloat) async throws {
            let oldRevision = try scroll().readerTextLayoutRevision
            self.fontSize = fontSize
            viewport.width = width
            refreshRoot()
            try await settle(after: oldRevision)
        }

        func replaceSource(with text: String) async throws {
            let oldRevision = try scroll().readerTextLayoutRevision
            let stamp = try FileManager.default.attributesOfItem(atPath: sourceURL.path)[.modificationDate]
            try Self.archive(text).write(to: sourceURL, options: .atomic)
            if let stamp {
                try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: sourceURL.path)
            }
            source = text
            sourceIdentity = try XCTUnwrap(NativeReaderSourceVersion(url: sourceURL)).cacheIdentity
            refreshRoot()
            try await settle(after: oldRevision)
        }

        func reopen(fontSize: CGFloat = 16, width: CGFloat = 1_000, initialOffset: Int? = nil) async throws {
            unmount()
            try await finishStore()
            database = try MarginDatabase(path: databaseURL.path)
            document = try XCTUnwrap(database.getDocument(id: document.id))
            store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            session = ReaderAnnotationSessionController()
            self.fontSize = fontSize
            viewport.width = width
            self.initialOffset = initialOffset
            selectedRange = nil
            selectedText = ""
            selectionRect = .zero
            configureStore()
            mount()
            try await settle()
        }

        func awaitSelection(_ range: NSRange) async throws {
            for _ in 0..<100 {
                if selectedRange == range && !selectedText.isEmpty { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTFail("NSTextView's real delegate did not publish the selected source range.")
            throw FixtureError.selectionCallbackDidNotArrive
        }

        private func finishStore() async throws {
            var failure: Error?
            do { try await store.flushPendingReaderProgress() } catch { failure = error }
            do { try await store.flushPendingPreferences() } catch { if failure == nil { failure = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            if let failure { throw failure }
        }

        func close() async throws {
            unmount()
            do {
                try await finishStore()
                MarginUndoManager.shared.clearHistory(forDocumentID: document.id)
            } catch {
                MarginUndoManager.shared.clearHistory(forDocumentID: document.id)
                throw error
            }
        }
    }

    private func withFixture(_ body: @MainActor (Fixture) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-epub-surface-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = try Fixture(directory: directory)
        var failure: Error?
        do {
            try await fixture.settle()
            try await body(fixture)
        } catch {
            failure = error
        }
        do { try await fixture.close() } catch { if failure == nil { failure = error } }
        if let failure { throw failure }
    }

    private func send(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        to overlay: ReaderInteractiveOverlayNSView
    ) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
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
        switch type {
        case .leftMouseDown: overlay.mouseDown(with: event)
        case .leftMouseDragged: overlay.mouseDragged(with: event)
        case .leftMouseUp: overlay.mouseUp(with: event)
        default: XCTFail("Unexpected fixture mouse event.")
        }
    }

    private func localReadingPoint(on surface: EPUBRichTextSurface, overlay: NSView) -> CGPoint {
        let origin = surface.textView.textContainerOrigin
        return overlay.convert(CGPoint(x: origin.x + 90, y: origin.y + 96), from: surface.textView)
    }

    @discardableResult
    private func drawDot(at point: CGPoint, in fixture: Fixture) throws -> PageAnnotation {
        let existing = Set(fixture.annotations.map(\.id))
        let overlay = try fixture.overlay()
        try send(.leftMouseDown, at: point, to: overlay)
        try send(.leftMouseUp, at: point, to: overlay)
        let added = fixture.annotations.filter { !existing.contains($0.id) }
        XCTAssertEqual(added.count, 1, "A complete native gesture creates one persisted annotation.")
        return try XCTUnwrap(added.first)
    }

    private func erase(at point: CGPoint, in fixture: Fixture) throws {
        let overlay = try fixture.overlay()
        try send(.leftMouseDown, at: point, to: overlay)
        try send(.leftMouseUp, at: point, to: overlay)
    }

    private func projectedPoint(for annotation: PageAnnotation, in fixture: Fixture) throws -> CGPoint {
        let anchor = try XCTUnwrap(annotation.textGeometryAnchor)
        let point = try XCTUnwrap(anchor.points.first)
        let surface = try XCTUnwrap(try fixture.surfaces().first {
            $0.sectionIndex == anchor.sectionIndex
                && $0.utf16Length == anchor.utf16Length
                && $0.sourceTextDigest == anchor.sourceTextDigest
                && NSLocationInRange(point.utf16Offset, $0.sourceRange)
        })
        return try XCTUnwrap(surface.viewPoint(
            for: EPUBRichTextSourceAnchor(
                characterOffset: point.utf16Offset,
                horizontalOffset: point.dxInLineHeights,
                verticalOffset: point.dyInLineHeights
            ),
            in: fixture.overlay()
        ))
    }

    func testLeftAndRightInkAndCrossGutterGesturesKeepTheirOwnSurface() async throws {
        try await withFixture { fixture in
            let surfaces = try fixture.surfaces()
            XCTAssertEqual(surfaces.count, 2)
            guard surfaces.count == 2 else { return }
            let overlay = try fixture.overlay()
            let leftPoint = localReadingPoint(on: surfaces[0], overlay: overlay)
            let rightPoint = localReadingPoint(on: surfaces[1], overlay: overlay)
            let left = try drawDot(at: leftPoint, in: fixture)
            let right = try drawDot(at: rightPoint, in: fixture)
            XCTAssertEqual(fixture.annotations.count, 2)
            XCTAssertEqual(Set(fixture.annotations.map(\.pageIndex)), [0])
            XCTAssertEqual(Set(fixture.annotations.map(\.documentID)), [fixture.document.id])
            let leftAnchor = try XCTUnwrap(left.textGeometryAnchor?.points.first)
            let rightAnchor = try XCTUnwrap(right.textGeometryAnchor?.points.first)
            XCTAssertTrue(NSLocationInRange(leftAnchor.utf16Offset, surfaces[0].sourceRange))
            XCTAssertTrue(NSLocationInRange(rightAnchor.utf16Offset, surfaces[1].sourceRange))

            try await fixture.setTool(.eraser)
            try erase(at: leftPoint, in: fixture)
            XCTAssertEqual(fixture.annotations.map(\.id), [right.id], "A left eraser must leave right-page ink intact.")

            try await fixture.setTool(.pen)
            try send(.leftMouseDown, at: leftPoint, to: overlay)
            try send(.leftMouseDragged, at: rightPoint, to: overlay)
            try send(.leftMouseUp, at: rightPoint, to: overlay)
            let crossing = try XCTUnwrap(fixture.annotations.first { $0.id != right.id })
            let crossingAnchor = try XCTUnwrap(crossing.textGeometryAnchor)
            XCTAssertFalse(crossingAnchor.points.isEmpty)
            XCTAssertTrue(crossingAnchor.points.allSatisfy {
                NSLocationInRange($0.utf16Offset, surfaces[0].sourceRange)
            }, "A cross-gutter drag remains anchored to its originating source page.")
            let leftFrame = overlay.convert(surfaces[0].textView.bounds, from: surfaces[0].textView)
            for point in crossingAnchor.points {
                let projected = try XCTUnwrap(surfaces[0].viewPoint(
                    for: EPUBRichTextSourceAnchor(
                        characterOffset: point.utf16Offset,
                        horizontalOffset: point.dxInLineHeights,
                        verticalOffset: point.dyInLineHeights
                    ),
                    in: overlay
                ))
                XCTAssertTrue(leftFrame.insetBy(dx: -0.5, dy: -0.5).contains(projected))
            }
            try await fixture.setTool(.eraser)
            try erase(at: rightPoint, in: fixture)
            XCTAssertEqual(fixture.annotations.map(\.id), [crossing.id], "Clamped left ink must not be hit from the right page.")
        }
    }

    func testEarlierInkDoesNotRepeatOnLaterSpreadsAfterDatabaseRemount() async throws {
        try await withFixture { fixture in
            let firstSurface = try XCTUnwrap(try fixture.surfaces().first)
            let firstPoint = localReadingPoint(on: firstSurface, overlay: try fixture.overlay())
            let first = try drawDot(at: firstPoint, in: fixture)
            try await fixture.step(1)
            let nextSurface = try XCTUnwrap(try fixture.surfaces().first)
            XCTAssertGreaterThan(nextSurface.pageOrdinal, firstSurface.pageOrdinal)
            XCTAssertGreaterThanOrEqual(nextSurface.sourceRange.location, NSMaxRange(firstSurface.sourceRange))
            XCTAssertEqual(nextSurface.sectionIndex, first.pageIndex)

            try await fixture.setTool(.eraser)
            try erase(at: firstPoint, in: fixture)
            XCTAssertEqual(fixture.annotations.map(\.id), [first.id])
            XCTAssertEqual(fixture.undoDepth, 1, "An empty later-spread erasure must not record an edit.")
            try await fixture.setTool(.pen)
            let secondPoint = localReadingPoint(on: nextSurface, overlay: try fixture.overlay())
            let second = try drawDot(at: secondPoint, in: fixture)

            try await fixture.reopen()
            XCTAssertEqual(Set(fixture.annotations), Set([first, second]), "A new SQLite connection must recover both complete anchors.")
            XCTAssertEqual(try fixture.surfaces().first?.pageOrdinal, 0)
            try await fixture.setTool(.eraser)
            try erase(at: projectedPoint(for: first, in: fixture), in: fixture)
            XCTAssertEqual(fixture.annotations.map(\.id), [second.id], "Remounting must not project a later source anchor onto the first spread.")
        }
    }

    func testPersistedGlyphAnchorCanBeErasedAfterFontAndWidthReflow() async throws {
        try await withFixture { fixture in
            let surface = try XCTUnwrap(try fixture.surfaces().first)
            let manager = try XCTUnwrap(surface.textView.layoutManager)
            let container = try XCTUnwrap(surface.textView.textContainer)
            let character = surface.sourceRange.location + min(230, surface.sourceRange.length - 1)
            let glyph = manager.glyphIndexForCharacter(at: character)
            let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let origin = surface.textView.textContainerOrigin
            let oldPoint = try fixture.overlay().convert(
                CGPoint(x: origin.x + glyphRect.midX, y: origin.y + line.midY),
                from: surface.textView
            )
            let saved = try drawDot(at: oldPoint, in: fixture)
            let anchor = try XCTUnwrap(saved.textGeometryAnchor)
            let sourcePoint = try XCTUnwrap(anchor.points.first)
            XCTAssertEqual(anchor.utf16Length, (fixture.source as NSString).length)
            XCTAssertFalse(anchor.sourceTextDigest.isEmpty)

            try await fixture.reopen(fontSize: 23, width: 760, initialOffset: sourcePoint.utf16Offset)
            let loaded = try XCTUnwrap(fixture.database.getAnnotation(id: saved.id))
            XCTAssertEqual(loaded.textGeometryAnchor, anchor)
            let newPoint = try projectedPoint(for: loaded, in: fixture)
            XCTAssertGreaterThan(hypot(newPoint.x - oldPoint.x, newPoint.y - oldPoint.y), 18,
                                 "The fixture must actually move the glyph enough to distinguish stale screen coordinates.")
            try await fixture.setTool(.eraser)
            try erase(at: newPoint, in: fixture)
            XCTAssertTrue(fixture.annotations.isEmpty, "Real eraser hit testing must use the persisted source glyph after reflow.")
        }
    }

    func testSpreadReflowAndSamePathSourceChangesCancelOnlyTheInterruptedGesture() async throws {
        for interruption in ["spread", "reflow", "source"] {
            try await withFixture { fixture in
                let surface = try XCTUnwrap(try fixture.surfaces().first)
                let overlay = try fixture.overlay()
                let point = localReadingPoint(on: surface, overlay: overlay)
                try send(.leftMouseDown, at: point, to: overlay)
                try send(.leftMouseDragged, at: CGPoint(x: point.x + 12, y: point.y + 4), to: overlay)
                XCTAssertTrue(fixture.annotations.isEmpty)
                switch interruption {
                case "spread":
                    try await fixture.step(1)
                case "reflow":
                    try await fixture.reflow(fontSize: 21, width: 820)
                default:
                    let oldIdentity = fixture.sourceIdentity
                    try await fixture.replaceSource(with: fixture.source.replacingOccurrences(of: "Alpha", with: "Bravo"))
                    XCTAssertNotEqual(fixture.sourceIdentity, oldIdentity)
                    XCTAssertNotEqual(try fixture.surfaces().first?.sourceTextDigest, surface.sourceTextDigest)
                }
                try send(.leftMouseUp, at: CGPoint(x: point.x + 30, y: point.y + 8), to: overlay)
                XCTAssertTrue(fixture.annotations.isEmpty, interruption)
                XCTAssertEqual(fixture.undoDepth, 0, interruption)
                let freshSurface = try XCTUnwrap(try fixture.surfaces().first)
                let freshPoint = localReadingPoint(on: freshSurface, overlay: try fixture.overlay())
                let fresh = try drawDot(at: freshPoint, in: fixture)
                XCTAssertEqual(fresh.pageIndex, 0, interruption)
                XCTAssertNotNil(fresh.textGeometryAnchor, interruption)
                XCTAssertEqual(fixture.undoDepth, 1, "\(interruption) must not poison the next gesture.")
            }
        }
    }

    func testNativeRightPageSelectionAndBlankFinalSideKeepCorrectRouting() async throws {
        try await withFixture { fixture in
            try await fixture.setTool(.selectText)
            for pass in 0..<2 {
                if pass == 1 { try await fixture.step(1) }
                let surfaces = try fixture.surfaces()
                XCTAssertEqual(surfaces.count, 2)
                guard surfaces.count == 2 else { return }
                let right = surfaces[1]
                let overlay = try fixture.overlay()
                let point = localReadingPoint(on: right, overlay: overlay)
                XCTAssertNil(overlay.hitTest(overlay.convert(point, to: overlay.superview)),
                             "The overlay must pass native selection through on the right page.")
                let range = NSRange(location: right.sourceRange.location + 3, length: min(18, right.sourceRange.length - 3))
                fixture.selectedRange = nil
                fixture.selectedText = ""
                right.textView.setSelectedRange(range)
                try await fixture.awaitSelection(range)
                XCTAssertEqual(fixture.selectedText, (fixture.source as NSString).substring(with: range))
                let canvas = try XCTUnwrap(try fixture.scroll().documentView)
                let rightFrame = canvas.convert(right.textView.bounds, from: right.textView)
                XCTAssertTrue(rightFrame.intersects(fixture.selectionRect))
                XCTAssertGreaterThanOrEqual(fixture.selectionRect.minX, rightFrame.minX - 0.5)
            }

            try await fixture.replaceSource(with: "A short final chapter occupies only the left text page.\n")
            try await fixture.setTool(.pen)
            let finalSurfaces = try fixture.surfaces()
            XCTAssertEqual(finalSurfaces.count, 1)
            let overlay = try fixture.overlay()
            let blankPoint = CGPoint(x: overlay.bounds.maxX - 60, y: overlay.bounds.midY)
            let left = try XCTUnwrap(finalSurfaces.first)
            XCTAssertFalse(overlay.convert(left.textView.bounds, from: left.textView).contains(blankPoint))
            try send(.leftMouseDown, at: blankPoint, to: overlay)
            try send(.leftMouseUp, at: blankPoint, to: overlay)
            XCTAssertTrue(fixture.annotations.isEmpty, "The absent right page must not fall back to the left text surface.")
            XCTAssertEqual(fixture.undoDepth, 0)
        }
    }
}
