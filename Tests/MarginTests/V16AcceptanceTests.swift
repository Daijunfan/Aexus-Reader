import AppKit
import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// V16 behavioral acceptance. Prepared statically by M4; execution belongs to Manager.
/// Fixtures are synthetic and isolated. No window is shown and no installed app is launched.
@MainActor
final class V16AcceptanceTests: XCTestCase {
    // MARK: - EPUB content fidelity

    func testEPUBBlockquoteRetainsContainerAcrossParagraphs() {
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: "<blockquote><p>First.</p><p>Second.</p></blockquote><p>Outside.</p>",
            sectionArchivePath: "OPS/Text/chapter.xhtml"
        )
        XCTAssertEqual(parsed.blocks.map(\.plainText), ["First.", "Second.", "Outside."])
        XCTAssertEqual(parsed.blocks.map(\.kind), [.blockquote, .blockquote, .paragraph],
                       "A nested paragraph must inherit its surrounding quotation.")
    }

    func testEPUBListItemsKeepTheirNumbersWhenParagraphsAreNested() {
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: "<ol><li><p>First item</p></li><li><p>Second item</p></li></ol><p>After list</p>",
            sectionArchivePath: "OPS/Text/chapter.xhtml"
        )
        XCTAssertEqual(parsed.blocks.map(\.plainText), ["First item", "Second item", "After list"])
        guard parsed.blocks.count == 3 else { return }
        for (offset, block) in parsed.blocks.prefix(2).enumerated() {
            guard case let .listItem(ordered, index, _) = block.kind else {
                XCTFail("Item \(offset + 1) lost its list semantics: \(block.kind)")
                continue
            }
            XCTAssertTrue(ordered)
            XCTAssertEqual(index, offset + 1)
        }
        XCTAssertEqual(parsed.blocks[2].kind, .paragraph)
    }

    func testEPUBCharacterReferencesDecodeExactlyOnce() {
        XCTAssertEqual(
            NativeEPUBParser.decodeHTMLEntities("&amp;lt;code&amp;gt; &amp;#65;"),
            "&lt;code&gt; &#65;",
            "A displayed literal entity must not be interpreted a second time."
        )
        XCTAssertEqual(
            NativeEPUBParser.decodeHTMLEntities("&#X1F642; &#x1F642; &#128578;"),
            "🙂 🙂 🙂"
        )
        XCTAssertEqual(
            NativeEPUBParser.decodeHTMLEntities("10&nbsp;kg"),
            "10\u{00A0}kg",
            "The nonbreaking space controls line wrapping in the published text."
        )
    }

    func testEPUBImageAttributesResolveEntitiesBeforeArchiveLookup() {
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: #"<p>Before</p><img src="../Images/part&amp;whole.png" alt="A &amp; B"/><p>After</p>"#,
            sectionArchivePath: "OPS/Text/chapter.xhtml"
        )
        let images = parsed.blocks.compactMap { block -> (String, String)? in
            guard case let .image(path, alt) = block.kind else { return nil }
            return (path, alt)
        }
        XCTAssertEqual(images.count, 1)
        guard let image = images.first else { return }
        XCTAssertEqual(image.0, "OPS/Images/part&whole.png")
        XCTAssertEqual(image.1, "A & B")
        XCTAssertEqual(parsed.blocks.filter { $0.kind == .paragraph }.map(\.plainText),
                       ["Before", "After"])
    }

    func testEPUBQuotedAttributeDelimiterDoesNotLeakIntoVisibleText() {
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: #"<p title="one > zero"><a href="next.xhtml#author's-note">Read the note</a></p>"#,
            sectionArchivePath: "OPS/Text/chapter.xhtml"
        )
        XCTAssertEqual(parsed.blocks.map(\.plainText), ["Read the note"])
        let linkedRuns = parsed.blocks.flatMap(\.runs).filter { $0.linkHref != nil }
        XCTAssertFalse(linkedRuns.isEmpty, "An apostrophe inside a double-quoted href is valid.")
        XCTAssertTrue(linkedRuns.allSatisfy { $0.linkHref == "next.xhtml#author's-note" })
    }

    func testEPUBRelativeReferencesKeepEncodedFilenameDelimiters() {
        XCTAssertEqual(
            EPUBArchiveReader.resolveRelativePath(
                "../Images/rate%2525%23detail.png?rev=2#figure",
                relativeTo: "OPS/Text/chapter.xhtml"
            ),
            "OPS/Images/rate%25#detail.png"
        )
        XCTAssertEqual(
            EPUBArchiveReader.resolveRelativePath("#figure", relativeTo: "OPS/Text/chapter.xhtml"),
            "OPS/Text/chapter.xhtml"
        )
        XCTAssertEqual(
            EPUBArchiveReader.normalizeArchivePath("OPS/Text/a%2520b.xhtml#note"),
            "OPS/Text/a%20b.xhtml"
        )
    }

    // MARK: - Actual rich-text responder behavior

    func testViewportPagingKeepsOverlapAndReportsChapterBoundaries() throws {
        let (scroll, text) = makeRichTextViewport()
        scroll.readerDisplayMode = .singlePage
        var boundaries: [Int] = []
        scroll.onViewportBoundary = { boundaries.append($0) }
        let pageDown = try keyEvent(code: 121)
        XCTAssertTrue(scroll.handleViewportPagingKey(pageDown, hasTextSelection: false))
        let firstOffset = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(firstOffset, 0)
        XCTAssertLessThan(firstOffset, scroll.contentView.bounds.height,
                          "Adjacent viewport pages need overlapping text at the edge.")
        XCTAssertTrue(boundaries.isEmpty, "Scrolling within a chapter must not turn the chapter.")

        let bottom = max(0, text.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertTrue(scroll.handleViewportPagingKey(pageDown, hasTextSelection: false))
        XCTAssertEqual(boundaries, [1])
        XCTAssertEqual(scroll.contentView.bounds.minY, bottom, accuracy: 0.01)

        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertTrue(scroll.handleViewportPagingKey(try keyEvent(code: 116), hasTextSelection: false))
        XCTAssertEqual(boundaries, [1, -1])
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.01)
    }

    func testViewportPagingLeavesSelectedTextAndCommandKeysWithTheirOwner() throws {
        let (scroll, text) = makeRichTextViewport()
        scroll.readerDisplayMode = .singlePage
        text.setSelectedRange(NSRange(location: 0, length: 5))
        let originalSelection = text.selectedRange()
        let initialOrigin = scroll.contentView.bounds.origin
        for code in [UInt16(49), 123, 124] {
            XCTAssertFalse(scroll.handleViewportPagingKey(try keyEvent(code: code), hasTextSelection: true))
        }
        for modifiers in [NSEvent.ModifierFlags.command, .control, .option, .shift] {
            XCTAssertFalse(scroll.handleViewportPagingKey(
                try keyEvent(code: 121, modifiers: modifiers), hasTextSelection: false
            ))
        }
        XCTAssertEqual(text.selectedRange(), originalSelection)
        XCTAssertEqual(scroll.contentView.bounds.origin, initialOrigin)
        scroll.readerDisplayMode = .continuous
        // V17: Continuous EPUB mode supports PageDown/Space/Arrow keyboard scrolling when no text is selected.
        XCTAssertTrue(scroll.handleViewportPagingKey(try keyEvent(code: 121), hasTextSelection: false))
    }

    func testTrackpadMomentumCannotSkipAdditionalReflowViewports() throws {
        let (scroll, _) = makeRichTextViewport()
        scroll.readerDisplayMode = .singlePage
        scroll.scrollWheel(with: try wheelEvent(delta: -32, phase: 1, timestamp: 10_000_000_000))
        let firstOffset = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(firstOffset, 0)
        scroll.scrollWheel(with: try wheelEvent(delta: -160, phase: 2, timestamp: 10_010_000_000))
        scroll.scrollWheel(with: try wheelEvent(delta: -160, momentum: 1, timestamp: 10_020_000_000))
        XCTAssertEqual(scroll.contentView.bounds.minY, firstOffset, accuracy: 0.01,
                       "A single gesture, including momentum, advances only one viewport.")
        scroll.scrollWheel(with: try wheelEvent(delta: -32, phase: 1, timestamp: 10_030_000_000))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, firstOffset,
                             "A new gesture must still be able to advance.")
    }

    func testContinuousChapterMomentumCannotCrossAgainAfterEnteringNewChapter() throws {
        let (scroll, text) = makeRichTextViewport()
        scroll.readerDisplayMode = .continuous
        let bottom = max(0, text.frame.height - scroll.contentView.bounds.height)
        var boundaries: [Int] = []
        scroll.onViewportBoundary = { direction in
            boundaries.append(direction)
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
        scroll.scrollWheel(with: try wheelEvent(delta: -32, phase: 1, timestamp: 10_000_000_000))
        XCTAssertEqual(boundaries, [1])
        scroll.scrollWheel(with: try wheelEvent(delta: -160, momentum: 1, timestamp: 10_500_000_000))
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 0.01)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
        scroll.scrollWheel(with: try wheelEvent(delta: -160, momentum: 1, timestamp: 10_510_000_000))
        XCTAssertEqual(boundaries, [1], "Inertia must retain the one-chapter gesture latch.")
        scroll.scrollWheel(with: try wheelEvent(delta: -32, phase: 1, timestamp: 10_530_000_000))
        XCTAssertEqual(boundaries, [1, 1], "A fresh gesture still crosses the next boundary.")
    }

    // MARK: - Store, toolbar, and native mount integration

    func testHistoryNoOpPreservesForwardWhileNewJumpCreatesABranch() async throws {
        try await withWorkspace { fixture in
            let store = fixture.store
            let controller = ReaderCoreController()
            defer { controller.clearFind() }
            store.openDocument(fixture.first)
            controller.jumpToPage(5, in: store)
            controller.jumpToPage(9, in: store)
            XCTAssertTrue(store.navigateReadingBack())
            XCTAssertEqual(store.activePageIndex, 5)
            XCTAssertTrue(store.canNavigateReadingForward)

            controller.jumpToPage(5, in: store)
            XCTAssertTrue(store.canNavigateReadingForward,
                          "Selecting the current page is not a new history branch.")
            controller.jumpToPage(2, in: store)
            XCTAssertFalse(store.canNavigateReadingForward)
            XCTAssertFalse(store.navigateReadingForward())
            XCTAssertEqual(store.activePageIndex, 2)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.first.id))
            XCTAssertNil(store.activeStudySet)
        }
    }

    func testSecondaryJumpNeverNavigatesAStaleNativePDFMount() async throws {
        try await withWorkspace { fixture in
            let store = fixture.store
            store.openDocument(fixture.first)
            store.secondaryReferenceDocumentID = fixture.second.id
            let staleURL = fixture.directory.appendingPathComponent("stale.pdf")
            try makePDF(pageCount: 4, at: staleURL)
            let staleDocument = try XCTUnwrap(PDFDocument(url: staleURL))
            let staleView = makePDFView(document: staleDocument)
            let firstStalePage = try XCTUnwrap(staleDocument.page(at: 0))
            staleView.go(to: firstStalePage)
            let controller = ReaderCoreController()
            controller.secondaryPDFView = staleView
            defer { controller.secondaryPDFView = nil; controller.clearFind() }
            let primaryPageBefore = store.activePageIndex
            let historyBefore = store.canNavigateReadingBack

            controller.jumpSecondaryDocumentToPage(2, documentID: fixture.second.id, in: store)
            XCTAssertEqual(fixture.database.getDocument(id: fixture.second.id)?.currentPage, 2)
            XCTAssertEqual(store.activeDocument?.id, fixture.first.id)
            XCTAssertEqual(store.activePageIndex, primaryPageBefore)
            XCTAssertTrue(staleView.currentPage === firstStalePage,
                          "A queued jump for B must not move the previously mounted C PDF.")
            XCTAssertEqual(store.canNavigateReadingBack, historyBefore)
        }
    }

    func testToolbarZoomPersistsBoundsWithoutScalingAnOldPDF() async throws {
        try await withWorkspace { fixture in
            let store = fixture.store
            let staleDocument = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: fixture.first.filePath)))
            let staleView = makePDFView(document: staleDocument)
            staleView.scaleFactor = 1.3
            let originalNativeScale = staleView.scaleFactor
            let controller = ReaderCoreController()
            controller.primaryPDFView = staleView
            controller.mountedPrimaryFilePath = fixture.first.filePath
            defer { controller.primaryPDFView = nil; controller.clearFind() }
            store.openDocument(fixture.markdown)
            let definition = try MarginPreferenceCatalog.definition(for: "reader.zoom")
            let lower = try XCTUnwrap(definition.minimum)
            let upper = try XCTUnwrap(definition.maximum)

            store.readerZoomScale = upper
            controller.zoomIn(store: store)
            try await store.flushPendingPreferences()
            XCTAssertEqual(store.readerZoomScale, upper, accuracy: 0.000_001)
            XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: fixture.database).value, .number(upper))

            store.readerZoomScale = lower
            controller.zoomOut(store: store)
            try await store.flushPendingPreferences()
            XCTAssertEqual(store.readerZoomScale, lower, accuracy: 0.000_001)
            XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: fixture.database).value, .number(lower))
            XCTAssertEqual(staleView.scaleFactor, originalNativeScale, accuracy: 0.000_001)

            controller.zoomActualSize(store: store)
            XCTAssertEqual(store.readerZoomScale, 1, accuracy: 0.000_001)
            XCTAssertEqual(staleView.scaleFactor, originalNativeScale, accuracy: 0.000_001)
        }
    }

    func testDisjointOffscreenPDFRectsDoNotKeepSelectionVisible() throws {
        let directory = try temporaryDirectory(label: "selection")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("selection.pdf")
        try makePDF(pageCount: 1, at: url)
        let document = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(document.page(at: 0))
        let view = makePDFView(document: document)
        view.scaleFactor = 2
        view.layoutDocumentView()
        let viewport = view.bounds
        let leftInView = CGRect(x: viewport.minX - 36, y: viewport.midY - 8, width: 12, height: 16)
        let rightInView = CGRect(x: viewport.maxX + 24, y: viewport.midY - 8, width: 12, height: 16)
        let visibleInView = CGRect(x: viewport.midX - 8, y: viewport.midY - 8, width: 16, height: 16)
        let left = CodableRect(view.convert(leftInView, to: page), isNormalized: false)
        let right = CodableRect(view.convert(rightInView, to: page), isNormalized: false)
        let visible = CodableRect(view.convert(visibleInView, to: page), isNormalized: false)

        XCTAssertFalse(view.isSelectionVisibleInViewport(pageIndex: 0, rects: [left]))
        XCTAssertFalse(view.isSelectionVisibleInViewport(pageIndex: 0, rects: [right]))
        XCTAssertFalse(view.isSelectionVisibleInViewport(pageIndex: 0, rects: [left, right]),
                       "Empty space between separated selection rects is not selected text.")
        XCTAssertTrue(view.isSelectionVisibleInViewport(pageIndex: 0, rects: [visible]))
        XCTAssertTrue(view.isSelectionVisibleInViewport(pageIndex: 0, rects: [left, visible, right]))
    }

    func testSearchingMaskedMarkdownKeepsTheAnswerCoveredInEveryTheme() throws {
        let answer = "masked answer"
        let excerpt = Excerpt(studySetID: "fixture-study", documentID: "fixture-document",
                              pageIndex: 0, text: answer, colorIndex: 2)
        for theme in ThemePreset.allCases {
            let attributed = NativeMarkdownReaderView.renderMarkdownAttributedString(
                markdown: "Before \(answer) after.", excerpts: [excerpt],
                palette: MarginTokens.palette(for: theme), zoomScale: 1,
                searchQuery: answer, recallMaskEnabled: true, theme: theme
            )
            let range = (attributed.string as NSString).range(of: answer)
            XCTAssertNotEqual(range.location, NSNotFound)
            guard range.location != NSNotFound else { continue }
            for location in range.location..<(range.location + range.length) {
                let foreground = try XCTUnwrap(
                    (attributed.attribute(.foregroundColor, at: location, effectiveRange: nil) as? NSColor)?
                        .usingColorSpace(.sRGB)
                )
                let background = try XCTUnwrap(
                    (attributed.attribute(.backgroundColor, at: location, effectiveRange: nil) as? NSColor)?
                        .usingColorSpace(.sRGB)
                )
                XCTAssertEqual(foreground.redComponent, background.redComponent, accuracy: 0.001, theme.rawValue)
                XCTAssertEqual(foreground.greenComponent, background.greenComponent, accuracy: 0.001, theme.rawValue)
                XCTAssertEqual(foreground.blueComponent, background.blueComponent, accuracy: 0.001, theme.rawValue)
                XCTAssertEqual(foreground.alphaComponent, background.alphaComponent, accuracy: 0.001, theme.rawValue)
            }
        }
    }

    // MARK: - Isolated fixtures; no visible windows

    private struct Fixture {
        let directory: URL
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let first: MarginDocument
        let second: MarginDocument
        let markdown: MarginDocument
    }

    private func withWorkspace(_ body: (Fixture) async throws -> Void) async throws {
        let directory = try temporaryDirectory(label: "workspace")
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let firstURL = directory.appendingPathComponent("first.pdf")
        let secondURL = directory.appendingPathComponent("second.pdf")
        let markdownURL = directory.appendingPathComponent("notes.md")
        try makePDF(pageCount: 12, at: firstURL)
        try makePDF(pageCount: 9, at: secondURL)
        try "# Reader fixture\nIsolated text.".write(to: markdownURL, atomically: true, encoding: .utf8)
        let first = MarginDocument(title: "First", filePath: firstURL.path, format: .pdf, pageCount: 12)
        let second = MarginDocument(title: "Second", filePath: secondURL.path, format: .pdf, pageCount: 9)
        let markdown = MarginDocument(title: "Notes", filePath: markdownURL.path, format: .markdown, pageCount: 1)
        let database = try MarginDatabase(path: directory.appendingPathComponent("acceptance.sqlite").path)
        for document in [first, second, markdown] { try database.upsertDocument(document) }
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let fixture = Fixture(directory: directory, database: database, store: store,
                              first: first, second: second, markdown: markdown)
        do {
            try await body(fixture)
            try await store.flushPendingPreferences()
            try await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        } catch {
            try? await store.flushPendingPreferences()
            try? await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

    private func temporaryDirectory(label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v16-acceptance-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makePDF(pageCount: Int, at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 900, height: 1_200)
        let consumer = try XCTUnwrap(CGDataConsumer(url: url as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for index in 0..<pageCount {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(mediaBox)
            context.setFillColor(CGColor(gray: 0.2, alpha: 1))
            context.fill(CGRect(x: 72, y: 900, width: CGFloat(100 + index * 3), height: 12))
            context.endPDFPage()
        }
        context.closePDF()
    }

    private func makePDFView(document: PDFDocument) -> PDFView {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 420, height: 280))
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        view.autoScales = false
        view.minScaleFactor = 0.25
        view.maxScaleFactor = 5
        view.document = document
        view.scaleFactor = 1
        if let first = document.page(at: 0) { view.go(to: first) }
        view.layoutDocumentView()
        return view
    }

    private func makeRichTextViewport() -> (MarginReaderScrollView, NSTextView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let scroll = MarginReaderScrollView(frame: CGRect(x: 0, y: 0, width: 520, height: 240))
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 520, height: 2_400))
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = false
        text.isHorizontallyResizable = false
        text.textContainerInset = .zero
        text.string = String(repeating: "Readable text with a stable line.\n", count: 160)
        scroll.documentView = text
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        return (scroll, text)
    }

    private func keyEvent(code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: code == 49 ? " " : "", charactersIgnoringModifiers: code == 49 ? " " : "",
            isARepeat: false, keyCode: code
        ))
    }

    private func wheelEvent(delta: Int32, phase: Int64 = 0, momentum: Int64 = 0,
                            timestamp: CGEventTimestamp) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                         wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.timestamp = timestamp
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }
}
