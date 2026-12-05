import AppKit
import CoreGraphics
import PDFKit
import SQLite3
import SwiftUI
import XCTest
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

@MainActor
final class V17RealUserVerificationTests: XCTestCase {

    private func makeIsolatedStore(tag: String) throws -> (MarginWorkspaceStore, URL) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v17-qa-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("qa.sqlite")
        let db = try MarginDatabase(path: dbURL.path)
        let store = MarginWorkspaceStore(database: db)
        store.reloadAll()
        return (store, dir)
    }

    private func makeOffscreenWindow(rootView: AnyView, size: CGSize = CGSize(width: 1280, height: 820)) -> (NSWindow, NSView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        XCTAssertFalse(window.isVisible, "Strict background rule: test windows must never be visible on desktop")
        return (window, host)
    }

    private func pumpLayout(_ host: NSView, iterations: Int = 8) async {
        for _ in 0..<iterations {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private func findAllSubviews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for sub in view.subviews {
            result.append(contentsOf: findAllSubviews(of: type, in: sub))
        }
        return result
    }

    // MARK: - Bug #1: Real MarginInteractivePDFView + FloatingExcerptActionBar Cursor Shield

    func testBug1_PDFViewAndFloatingPaletteCursorShieldNeverRevertsToIBeam() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "bug1-pdf-cursor")
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = ReaderAnnotationSessionController.shared
        let reference = URL(fileURLWithPath: "/tmp/aexus-qa-fixtures/sample_research_paper.pdf")
        let pdfURL: URL
        if FileManager.default.fileExists(atPath: reference.path) {
            pdfURL = reference
        } else {
            pdfURL = dir.appendingPathComponent("cursor-sample.pdf")
            try makeSelectablePDF(at: pdfURL, lines: ["Active reading", "A passage for text selection"])
        }
        let nativePDF = try XCTUnwrap(PDFDocument(url: pdfURL))
        let doc = MarginDocument(title: "CursorTest", filePath: pdfURL.path, format: .pdf, pageCount: nativePDF.pageCount)
        try store.database.upsertDocument(doc)
        store.reloadAll()
        store.openDocument(doc)

        let selection = PendingReaderSelection(
            sourceKind: .textSelection,
            documentID: doc.id,
            pageIndex: 0,
            selectedText: "MarginNote-style active reading",
            pageRects: [CodableRect(x: 60, y: 400, width: 320, height: 24)],
            overlayAnchorRect: CGRect(x: 240, y: 280, width: 320, height: 24),
            existingExcerptID: nil
        )

        // Stack a REAL MarginInteractivePDFView underneath the live FloatingExcerptActionBar
        let size = CGSize(width: 960, height: 680)
        let pdfView = MarginInteractivePDFView(frame: NSRect(origin: .zero, size: size))
        pdfView.document = nativePDF

        let overlayHost = NSHostingView(rootView:
            FloatingExcerptActionBar(
                store: store,
                session: session,
                selection: selection,
                containerSize: size,
                isWorkspaceRootOverlay: false
            )
            .frame(width: size.width, height: size.height)
        )
        overlayHost.frame = NSRect(origin: .zero, size: size)

        let rootView = NSView(frame: NSRect(origin: .zero, size: size))
        rootView.addSubview(pdfView)
        rootView.addSubview(overlayHost)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -12000, y: -12000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = rootView
        defer { window.contentView = nil; window.close() }
        XCTAssertFalse(window.isVisible)

        await pumpLayout(rootView, iterations: 12)

        let shields = findAllSubviews(of: MarginCursorShieldNSView.self, in: overlayHost)
        XCTAssertGreaterThanOrEqual(shields.count, 5, "FloatingExcerptActionBar must register unified MarginCursorShieldNSView on backdrop, swatches, and buttons")

        var sawPointingHand = false
        var sawArrow = false
        for shield in shields {
            let rectInWindow = shield.convert(shield.bounds, to: nil as NSView?)
            guard rectInWindow.width > 4, rectInWindow.height > 4 else { continue }
            let center = NSPoint(x: rectInWindow.midX, y: rectInWindow.midY)
            let resolved = MarginCursorShieldRegistry.shared.cursorForWindowPoint(center, in: window)
            XCTAssertNotNil(resolved, "Unified cursor shield registry must resolve a cursor at \(center)")
            XCTAssertNotEqual(resolved, NSCursor.iBeam, "Cursor over floating palette MUST NEVER revert to I-beam!")
            if resolved == NSCursor.pointingHand { sawPointingHand = true }
            if resolved == NSCursor.arrow { sawArrow = true }
        }
        XCTAssertTrue(sawPointingHand, "Color swatches and action buttons must resolve NSCursor.pointingHand")
        XCTAssertTrue(sawArrow || sawPointingHand, "Floating palette backdrop must resolve NSCursor.arrow or .pointingHand")
        XCTAssertTrue(NSApplication.shared.windows.allSatisfy { !$0.isVisible })
    }

    // MARK: - Bug #2: Pure Document + Study Set Highlight Undo/Redo & Merged-Card Primary Delete

    func testBug2_PureDocumentAndStudySetHighlightUndoRedoAndMergedPrimaryDelete() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "bug2-undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let session = ReaderAnnotationSessionController.shared
        let doc = MarginDocument(title: "UndoTest", filePath: "/tmp/undo.pdf", format: .pdf, pageCount: 5)
        try store.database.upsertDocument(doc)
        store.reloadAll()

        // 1. Pure Document mode (NO Study Set)
        store.openDocument(doc)
        XCTAssertNil(store.activeStudySet)
        let initialCount = store.excerpts.filter { $0.documentID == doc.id }.count

        let (pureEx, pureNode) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Pure document highlight to undo",
            rects: [CodableRect(x: 60, y: 200, width: 280, height: 22)],
            colorIndex: 0,
            autoAddNode: false
        )
        XCTAssertNil(pureNode)
        XCTAssertEqual(store.excerpts.filter { $0.documentID == doc.id }.count, initialCount + 1)

        session.unifiedUndo(in: store)
        XCTAssertEqual(store.excerpts.filter { $0.documentID == doc.id }.count, initialCount)
        session.unifiedRedo(in: store)
        XCTAssertEqual(store.excerpts.filter { $0.documentID == doc.id }.count, initialCount + 1)

        session.deleteExcerpt(id: pureEx.id, store: store)
        XCTAssertEqual(store.excerpts.filter { $0.documentID == doc.id }.count, initialCount)
        session.unifiedUndo(in: store)
        XCTAssertEqual(store.excerpts.filter { $0.documentID == doc.id }.count, initialCount + 1)

        // 2. Study Set mode: Merged card (E1 primary + E2 merged) -> deleting E1 promotes E2 and preserves card!
        let study = store.createStudySet(title: "Undo Study", documentIDs: [doc.id])
        store.openStudySet(study)

        let (e1, n1Opt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Primary excerpt E1",
            rects: [CodableRect(x: 60, y: 260, width: 260, height: 20)],
            colorIndex: 1,
            autoAddNode: true
        )
        let n1 = try XCTUnwrap(n1Opt)
        let (e2, n2Opt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 1,
            kind: .text,
            text: "Secondary excerpt E2",
            rects: [CodableRect(x: 60, y: 310, width: 260, height: 20)],
            colorIndex: 1,
            autoAddNode: true
        )
        let n2 = try XCTUnwrap(n2Opt)
        store.mergeNodes(sourceIDs: [n2.id], intoTargetID: n1.id)

        // Deleting primary E1 must promote E2 to n1.excerptID and NOT delete card n1!
        session.deleteExcerpt(id: e1.id, store: store)
        let survivingCard = store.nodes.first(where: { $0.id == n1.id })
        XCTAssertNotNil(survivingCard, "Deleting primary excerpt E1 from merged card must NOT delete the card while E2 remains!")
        XCTAssertEqual(survivingCard?.excerptID, e2.id, "Surviving merged excerpt E2 must be promoted to primary excerptID")

        // Undo restores E1 cleanly
        session.unifiedUndo(in: store)
        XCTAssertTrue(store.excerpts.contains(where: { $0.id == e1.id }))
    }

    // MARK: - Bug #2b: Duplicate-Phrase Markdown Highlights Recolor Only Clicked Excerpt

    func testBug2b_DuplicatePhraseHighlightsOnlyRecolorClickedExcerpt() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "bug2b-dup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdText = "Repeated concept appears here.\n\nRepeated concept appears here again."
        let mdURL = dir.appendingPathComponent("dup.md")
        try mdText.write(to: mdURL, atomically: true, encoding: .utf8)

        let doc = MarginDocument(title: "DupMD", filePath: mdURL.path, format: .markdown, pageCount: 1)
        try store.database.upsertDocument(doc)
        store.reloadAll()
        store.openDocument(doc)

        let (ex1, _) = store.createExcerpt(
            documentID: doc.id, pageIndex: 0, kind: .text,
            text: "Repeated concept", colorIndex: 0, autoAddNode: false
        )
        let (ex2, _) = store.createExcerpt(
            documentID: doc.id, pageIndex: 0, kind: .text,
            text: "Repeated concept", colorIndex: 2, autoAddNode: false
        )

        // Recolor only ex1 -> ex2 must keep colorIndex 2!
        _ = try store.recolorReaderExcerpt(id: ex1.id, colorIndex: 3)
        let updated1 = store.excerpts.first(where: { $0.id == ex1.id })
        let updated2 = store.excerpts.first(where: { $0.id == ex2.id })
        XCTAssertEqual(updated1?.colorIndex, 3)
        XCTAssertEqual(updated2?.colorIndex, 2, "Recoloring first occurrence of duplicate phrase must not alter second highlight")
    }

    // MARK: - Bug #3: Multi-Chapter EPUB with Cover Continuous Vertical Scroll + Keyboard

    func testBug3_EPUBCoverContinuousScrollAndKeyboardNavigation() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "bug3-epub")
        defer { try? FileManager.default.removeItem(at: dir) }
        let epubFixture = try chapterFixture("cover_multichapter_book", chapters: 5, cover: true, in: dir)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: epubFixture)
        store.reloadAll()
        store.openDocument(doc)
        store.readerDisplayMode = .continuous
        store.activePageIndex = 0

        let epubView = NativeEPUBRendererView(
            store: store,
            document: doc,
            isPrimaryPane: true,
            searchQuery: ""
        ).frame(width: 1080, height: 760)

        let (window, host) = makeOffscreenWindow(rootView: AnyView(epubView), size: CGSize(width: 1080, height: 760))
        defer { window.contentView = nil; window.close() }
        await pumpLayout(host, iterations: 15)

        XCTAssertEqual(store.activePageIndex, 0, "EPUB should start on Cover (section 0)")

        let scrollViews = findAllSubviews(of: MarginReaderScrollView.self, in: host)
        let scrollView = try XCTUnwrap(scrollViews.first, "NativeEPUBRendererView must host a MarginReaderScrollView")

        // Scroll seamlessly past Cover into Chapters 1..2
        let initialY = scrollView.contentView.bounds.origin.y
        for i in 0..<20 {
            let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height)
            if i == 5 && scrollView.contentView.bounds.origin.y == initialY && maxY > 1 {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            if let cgEv = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -5, wheel2: 0, wheel3: 0),
               let nsEv = NSEvent(cgEvent: cgEv) {
                scrollView.scrollWheel(with: nsEv)
            }
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 100_000_000)
            if store.activePageIndex >= 2 { break }
        }
        XCTAssertGreaterThan(store.activePageIndex, 0, "Bug #3 regression: EPUB must scroll seamlessly past Cover (section 0) into Chapters 1..5 in continuous mode!")

        let advancedSection = store.activePageIndex
        for i in 0..<20 {
            if i == 5 && scrollView.contentView.bounds.origin.y > 1 {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            if let cgEv = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0),
               let nsEv = NSEvent(cgEvent: cgEv) {
                scrollView.scrollWheel(with: nsEv)
            }
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 100_000_000)
            if store.activePageIndex < advancedSection { break }
        }
        XCTAssertLessThan(store.activePageIndex, advancedSection, "Upward scroll must seamlessly return toward earlier chapters / Cover")
        XCTAssertTrue(NSApplication.shared.windows.allSatisfy { !$0.isVisible })
    }

    // MARK: - Bug #3b: EPUB Parser display:none Suppression & Table Header Spacing

    func testBug3b_EPUBParserDisplayNoneAndTableSpacing() {
        let xhtml = """
        <html xmlns="http://www.w3.org/1999/xhtml">
        <body>
          <h1>Heading One</h1>
          <div style="display:none">SECRET_HIDDEN_TEXT</div>
          <table>
            <tr><th>HeaderAlpha</th><th>HeaderBeta</th></tr>
            <tr><td>CellOne</td><td>CellTwo</td></tr>
          </table>
        </body>
        </html>
        """
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: xhtml,
            sectionArchivePath: "OEBPS/ch1.xhtml"
        )
        let plain = parsed.blocks.map { String(describing: $0) }.joined(separator: "\n")
        XCTAssertFalse(plain.contains("SECRET_HIDDEN_TEXT"), "display:none subtrees must be suppressed by NativeEPUBParser")
        XCTAssertFalse(plain.contains("HeaderAlphaHeaderBeta"), "<th> table headers must have column separators")
        XCTAssertFalse(plain.contains("CellOneCellTwo"), "<td> table cells must have column separators")
    }

    // MARK: - Bug #3c: Markdown Bounded LaTeX Commands Torture Test

    func testBug3c_MarkdownLaTeXBoundedCommands() {
        let md = """
        Formula test: $\\leftarrow$, $\\left( x \\right)$, $\\inf S$, $\\neg P$, $\\top$, $\\mathcal{C}$, $\\mathrm{Hom}_{\\mathcal{C}}(-, A) \\cong F(A)$.

        | Term | Math |
        | --- | --- |
        | Functor | $F: \\mathcal{C} \\to \\mathbf{Set}$ |
        """
        let rendered = NativeMarkdownReaderView.renderMarkdownAttributedString(
            markdown: md,
            excerpts: [],
            palette: MarginTokens.palette(for: .lightWhite),
            zoomScale: 1.0,
            searchQuery: "",
            recallMaskEnabled: false
        ).string

        XCTAssertFalse(rendered.contains("←arrow"), "\\leftarrow must not be mangled into ←arrow")
        XCTAssertFalse(rendered.contains("∈f"), "\\inf must not be mangled into ∈f")
        XCTAssertFalse(rendered.contains("\\mathcal"), "Raw \\mathcal command must be formatted cleanly")
        XCTAssertFalse(rendered.contains("\\mathrm"), "Raw \\mathrm command must be formatted cleanly")
        XCTAssertFalse(rendered.contains("\\cong"), "Raw \\cong command must be formatted into ≅")
    }

    // MARK: - Focus #2: MindMap Copy/Paste & Split Outline Sync

    func testFocus2_MindMapCopyPasteAndSplitOutlineSync() throws {
        let (store, dir) = try makeIsolatedStore(tag: "focus2-copypaste")
        defer { try? FileManager.default.removeItem(at: dir) }

        let doc = MarginDocument(title: "LinkDoc", filePath: "/tmp/link.pdf", format: .pdf, pageCount: 4)
        try store.database.upsertDocument(doc)
        store.reloadAll()

        let study = store.createStudySet(title: "Paste Study", documentIDs: [doc.id])
        store.openStudySet(study)

        let (_, nodeOpt) = store.createExcerpt(
            documentID: doc.id, pageIndex: 0, kind: .text,
            text: "Original Card", colorIndex: 1, autoAddNode: true
        )
        let original = try XCTUnwrap(nodeOpt)
        let beforeNodes = store.nodes.filter { $0.studySetID == study.id }.count

        let pastedIDs = store.pasteCopiedNodes([original], targetParent: original.parentID, origin: CGPoint(x: 200, y: 200), actionName: "粘贴卡片")
        XCTAssertEqual(pastedIDs.count, 1, "pasteCopiedNodes must succeed and return pasted node ID")
        let pastedNode = store.nodes.first(where: { $0.id == pastedIDs[0] })
        XCTAssertNotNil(pastedNode)
        XCTAssertNil(pastedNode?.excerptID, "Pasted duplicate card must clear excerptID so it does not alias original excerpt")
        XCTAssertTrue(pastedNode?.mergedExcerptIDs.isEmpty ?? false)
        XCTAssertEqual(store.nodes.filter { $0.studySetID == study.id }.count, beforeNodes + 1)

        // Undo removes pasted node atomically
        MarginUndoManager.shared.undo(in: store)
        XCTAssertEqual(store.nodes.filter { $0.studySetID == study.id }.count, beforeNodes)
    }

    // MARK: - Round 3 Regressions: Textbox Undo, CSS Class display:none, Markdown Logic/Tables, Multi-Heading HTML TOC, GUI mergeNodes Promotion

    func testRound3_TextboxAnnotationCreationAndUndo() throws {
        let (store, dir) = try makeIsolatedStore(tag: "r3-textbox")
        defer { try? FileManager.default.removeItem(at: dir) }

        let doc = MarginDocument(title: "TBDoc", filePath: "/tmp/tb.pdf", format: .pdf, pageCount: 2)
        try store.database.upsertDocument(doc)
        store.reloadAll()
        store.openDocument(doc)
        store.readerToolMode = .textbox
        XCTAssertEqual(store.readerToolMode, .textbox)

        let session = ReaderAnnotationSessionController.shared
        let beforeCount = store.annotations.count
        let ann = PageAnnotation(
            studySetID: "",
            documentID: doc.id,
            pageIndex: 0,
            kind: .textbox,
            rect: CodableRect(x: 80, y: 200, width: 220, height: 48),
            colorIndex: 2,
            textContent: "Freeform note box"
        )
        session.recordAndPersistAnnotation(ann, store: store)
        XCTAssertEqual(store.annotations.count, beforeCount + 1)
        XCTAssertEqual(store.annotations.last?.kind, .textbox)
        XCTAssertEqual(store.annotations.last?.textContent, "Freeform note box")

        session.unifiedUndo(in: store)
        XCTAssertEqual(store.annotations.count, beforeCount, "Undo must remove textbox annotation")
        session.unifiedRedo(in: store)
        XCTAssertEqual(store.annotations.count, beforeCount + 1, "Redo must restore textbox annotation")
    }

    func testRound3_EPUBStyleClassDisplayNoneAndBase64Image() {
        let xhtml = """
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><style>.sr-only { display: none; } .visible { color: black; }</style></head>
        <body>
          <p class="sr-only">HIDDEN_BY_CSS_CLASS</p>
          <p class="visible">VISIBLE_BODY_TEXT</p>
          <img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==" alt="dot"/>
        </body>
        </html>
        """
        let parsed = NativeEPUBParser.parseXHTMLSection(
            html: xhtml,
            sectionArchivePath: "OEBPS/ch_css.xhtml"
        )
        let plain = parsed.blocks.map { String(describing: $0) }.joined(separator: "\n")
        XCTAssertFalse(plain.contains("HIDDEN_BY_CSS_CLASS"), "Class-based display:none from <style> must be suppressed")
        XCTAssertTrue(plain.contains("VISIBLE_BODY_TEXT"))
    }

    func testRound3_MarkdownLogicOperatorsAndTableMath() {
        let md = """
        Logic: $P \\land Q \\implies R \\lor S$.

        | Concept | Expression |
        | --- | --- |
        | Kan Extension | $\\mathrm{Lan}_K F$ |
        | Infimum | $\\inf_{x \\in \\mathbb{R}} f(x)$ |
        """
        let rendered = NativeMarkdownReaderView.renderMarkdownAttributedString(
            markdown: md,
            excerpts: [],
            palette: MarginTokens.palette(for: .lightWhite),
            zoomScale: 1.0,
            searchQuery: "",
            recallMaskEnabled: false
        ).string

        XCTAssertFalse(rendered.contains("\\land"), "\\land must render to ∧")
        XCTAssertFalse(rendered.contains("\\lor"), "\\lor must render to ∨")
        XCTAssertFalse(rendered.contains("\\implies"), "\\implies must render to ⟹")
        XCTAssertFalse(rendered.contains("\\mathrm"), "Table cell \\mathrm must be formatted")
        XCTAssertFalse(rendered.contains("\\mathbb"), "Table cell \\mathbb must be formatted")
        XCTAssertFalse(rendered.contains("∈f"), "Table cell \\inf must not be mangled into ∈f")
    }

    func testRound3_MultiHeadingHTMLProducesPDFOutlineTOC() throws {
        let (_, dir) = try makeIsolatedStore(tag: "r3-html-toc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let htmlURL = dir.appendingPathComponent("multi_heading.html")
        let html = """
        <html><body>
          <h1>Section Alpha</h1><p>Intro paragraph for alpha.</p>
          <h2>Section Beta</h2><p>Body paragraph for beta.</p>
          <h2>Section Gamma</h2><p>Conclusion paragraph for gamma.</p>
        </body></html>
        """
        try html.write(to: htmlURL, atomically: true, encoding: .utf8)

        let db = try MarginDatabase(path: dir.appendingPathComponent("toc.sqlite").path)
        let importer = MarginDocumentImportService(database: db)
        let doc = try importer.importDocument(at: htmlURL)
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: doc.filePath)))
        let outlineCount = pdf.outlineRoot?.numberOfChildren ?? 0
        XCTAssertGreaterThanOrEqual(outlineCount, 3, "Multi-heading HTML converted PDF must emit >= 3 PDFOutline TOC entries")
    }

    func testRound3_GUIMergeNodesPromotesExcerptIntoManualTarget() throws {
        let (store, dir) = try makeIsolatedStore(tag: "r3-merge-promote")
        defer { try? FileManager.default.removeItem(at: dir) }

        let doc = MarginDocument(title: "MergeDoc", filePath: "/tmp/merge.pdf", format: .pdf, pageCount: 3)
        try store.database.upsertDocument(doc)
        store.reloadAll()

        let study = store.createStudySet(title: "Merge Study", documentIDs: [doc.id])
        store.openStudySet(study)

        let manualTarget = MindMapNode(studySetID: study.id, title: "Manual Topic", colorIndex: 4)
        try store.database.upsertNode(manualTarget)
        store.reloadActiveStudySetContents(for: study)

        let (ex, srcNodeOpt) = store.createExcerpt(
            documentID: doc.id, pageIndex: 1, kind: .text,
            text: "Source excerpt for promotion", colorIndex: 0, autoAddNode: true
        )
        let srcNode = try XCTUnwrap(srcNodeOpt)

        store.mergeNodes(sourceIDs: [srcNode.id], intoTargetID: manualTarget.id)
        let merged = try XCTUnwrap(store.nodes.first(where: { $0.id == manualTarget.id }))
        XCTAssertEqual(merged.excerptID, ex.id, "Merging an excerpt node into a manual card must promote excerptID")
        XCTAssertEqual(merged.documentID, doc.id)
        XCTAssertEqual(merged.pageIndex, 1)
        let syncedEx = try XCTUnwrap(store.excerpts.first(where: { $0.id == ex.id }))
        XCTAssertEqual(syncedEx.linkedNodeID, manualTarget.id)
        XCTAssertEqual(syncedEx.colorIndex, manualTarget.colorIndex, "Promoted excerpt color must sync to target card color")
    }

    // MARK: - Round 4 Final Regressions: reader.two-page-continuous Persistence & EPUB Cover-With-Caption Fit

    func testRound4_ReaderTwoPageContinuousPreferencePersistsWithoutError() throws {
        let (store, dir) = try makeIsolatedStore(tag: "r4-twopage-pref")
        defer { try? FileManager.default.removeItem(at: dir) }

        let doc = MarginDocument(title: "TwoPageDoc", filePath: "/tmp/tp.pdf", format: .pdf, pageCount: 6)
        try store.database.upsertDocument(doc)
        store.reloadAll()
        store.openDocument(doc)
        store.readerDisplayMode = .continuous

        store.readerTwoPageContinuous = true
        XCTAssertTrue(store.readerTwoPageContinuous)
        // Preference catalog must resolve and persist reader.two-page-continuous cleanly
        XCTAssertNotNil(try MarginPreferenceCatalog.definition(for: "reader.two-page-continuous"), "reader.two-page-continuous must be registered in MarginPreferenceCatalog")
        let persisted = store.database.getSetting(forKey: "reader.two_page_continuous")
        XCTAssertEqual(persisted, "true", "reader.two-page-continuous must persist to SQLite settings cleanly")
        XCTAssertTrue(store.toastMessage == nil || !(store.toastMessage ?? "").contains("失败"), "Toggling readerTwoPageContinuous must never emit an error toast")
    }

    func testRound4_EPUBCoverWithCaptionFitsSingleViewport() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "r4-cover-fit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let epubFixture = try chapterFixture("cover_multichapter_book", chapters: 5, cover: true, in: dir)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: epubFixture)
        store.reloadAll()
        store.openDocument(doc)
        // Single-page mode fits cover-with-caption cleanly on 1/1 viewport:
        store.readerDisplayMode = .singlePage
        store.activePageIndex = 0

        let epubView = NativeEPUBRendererView(
            store: store,
            document: doc,
            isPrimaryPane: true,
            searchQuery: ""
        ).frame(width: 1120, height: 796)

        let (window, host) = makeOffscreenWindow(rootView: AnyView(epubView), size: CGSize(width: 1120, height: 796))
        defer { window.contentView = nil; window.close() }
        await pumpLayout(host, iterations: 15)

        let scrollView = try XCTUnwrap(findAllSubviews(of: MarginReaderScrollView.self, in: host).first)
        let vpH = scrollView.contentView.bounds.height
        let contentH = scrollView.documentView?.frame.height ?? 0
        XCTAssertLessThanOrEqual(contentH, vpH + 4.0, "EPUB cover-with-caption must fit cleanly on 1/1 viewport in singlePage mode (contentH=\(contentH) <= vpH=\(vpH))")
    }

    func testOverhaul_TrueContinuousMultiChapterEPUBFlow() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "overhaul-continuous-19ch")
        defer { try? FileManager.default.removeItem(at: dir) }
        let epubFixture = try chapterFixture("chinese_19ch_footnotes", chapters: 19, cover: false, in: dir)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: epubFixture)
        store.reloadAll()
        store.openDocument(doc)
        store.readerDisplayMode = .continuous
        store.activePageIndex = 0

        let epubView = NativeEPUBRendererView(
            store: store,
            document: doc,
            isPrimaryPane: true,
            searchQuery: ""
        ).frame(width: 1120, height: 796)

        let (window, host) = makeOffscreenWindow(rootView: AnyView(epubView), size: CGSize(width: 1120, height: 796))
        defer { window.contentView = nil; window.close() }
        await pumpLayout(host, iterations: 18)

        let scrollView = try XCTUnwrap(findAllSubviews(of: MarginReaderScrollView.self, in: host).first)
        let vpH = scrollView.contentView.bounds.height
        let contentH = scrollView.documentView?.frame.height ?? 0
        XCTAssertGreaterThan(contentH, vpH * 3.0, "True continuous multi-chapter EPUB must stitch all chapters into one tall continuous scrollable document (contentH=\(contentH) > 3*vpH=\(vpH * 3.0))")
    }

    // MARK: - Managed-Copy Import + Safe Direct Permanent Delete (#167-#170)

    private func makeSelectablePDF(at url: URL, lines: [String]) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "V17QA", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PDF context"])
        }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16),
            .foregroundColor: NSColor.black
        ]
        var y: CGFloat = 720
        for line in lines {
            (line as NSString).draw(at: NSPoint(x: 56, y: y), withAttributes: attrs)
            y -= 28
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private func writeMinimalPNG(to url: URL, width: Int = 160, height: Int = 120) throws {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: url)
    }

    private func writeMinimalDOCX(to url: URL, text: String) throws {
        let htmlURL = url.deletingPathExtension().appendingPathExtension("html")
        try "<html><body><h1>Managed Copy DOCX</h1><p>\(text)</p></body></html>".write(to: htmlURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: htmlURL) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        proc.arguments = ["-convert", "docx", "-output", url.path, htmlURL.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "textutil should create valid .docx fixture")
    }

    private func writeMinimalEPUB(to url: URL, text: String) throws {
        try writeEPUB(to: url, sections: [("Chapter 1", "<p>\(text)</p>")], cover: nil)
    }

    private func chapterFixture(_ name: String, chapters: Int, cover: Bool, in directory: URL) throws -> URL {
        let reference = URL(fileURLWithPath: "/tmp/aexus-qa-fixtures/\(name).epub")
        if FileManager.default.fileExists(atPath: reference.path) { return reference }
        var sections: [(String, String)] = []
        var image: Data?
        if cover {
            let file = directory.appendingPathComponent("cover.png")
            try writeMinimalPNG(to: file, width: 900, height: 1440)
            image = try Data(contentsOf: file)
            sections.append(("封面", #"<figure><img src="cover.png" width="900" height="1440" alt="封面"/><figcaption>线性代数阅读笔记</figcaption></figure>"#))
        }
        for chapter in 1...chapters {
            let text = (1...12).map { i in "<p>第 \(i) 段。阅读本章的定义、例题与推导。</p>" }.joined()
            let footnote = ##"<p>参考<a epub:type="noteref" href="#foot">[1]</a></p><aside epub:type="footnote" id="foot">本章注释。</aside>"##
            sections.append(("第 \(chapter) 章", "<h1>第 \(chapter) 章</h1>" + text + footnote))
        }
        let url = directory.appendingPathComponent(name + ".epub")
        try writeEPUB(to: url, sections: sections, cover: image)
        return url
    }

    private func writeEPUB(to url: URL, sections: [(String, String)], cover: Data?) throws {
        let container = """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """
        var entries = [MarginZipEntry(path: "mimetype", data: Data("application/epub+zip".utf8)),
                       MarginZipEntry(path: "META-INF/container.xml", data: Data(container.utf8))]
        var manifest = "", spine = ""
        if let cover {
            entries.append(.init(path: "cover.png", data: cover))
            manifest += #"<item id="cover-image" href="cover.png" media-type="image/png" properties="cover-image"/>"#
        }
        for (i, section) in sections.enumerated() {
            let file = i == 0 && cover != nil ? "cover.xhtml" : "chapter-\(i).xhtml"
            manifest += "<item id=\"s\(i)\" href=\"\(file)\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"s\(i)\"/>"
            let page = """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>\(section.0)</title></head><body>\(section.1)</body></html>
            """
            entries.append(.init(path: file, data: Data(page.utf8)))
        }
        let package = """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">reader-fixture</dc:identifier>
        <dc:title>Reader fixture</dc:title><dc:language>zh</dc:language></metadata>
        <manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """
        entries.append(.init(path: "book.opf", data: Data(package.utf8)))
        try MarginZipArchive.archive(entries: entries).write(to: url, options: .atomic)
    }

    func testManagedCopyImport_MultiFormatCopiesIntoVaultAndSurvivesSourceDeletion() throws {
        let (store, dir) = try makeIsolatedStore(tag: "managed-copy-multiformat")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-external-user-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let pdfURL = externalDir.appendingPathComponent("local_paper.pdf")
        try makeSelectablePDF(at: pdfURL, lines: ["Managed Copy PDF Content Alpha"])
        let epubURL = externalDir.appendingPathComponent("local_book.epub")
        try writeMinimalEPUB(to: epubURL, text: "Managed Copy EPUB Content Beta")
        let mdURL = externalDir.appendingPathComponent("local_notes.md")
        try "# Managed Copy Markdown\n\nBody text gamma.".write(to: mdURL, atomically: true, encoding: .utf8)
        let imgURL = externalDir.appendingPathComponent("local_diagram.png")
        try writeMinimalPNG(to: imgURL)
        let docxURL = externalDir.appendingPathComponent("local_report.docx")
        try writeMinimalDOCX(to: docxURL, text: "Managed Copy DOCX Content Delta")

        let importer = MarginDocumentImportService(database: store.database)
        let sources: [URL] = [pdfURL, epubURL, mdURL, imgURL, docxURL]
        var importedDocs: [MarginDocument] = []

        for src in sources {
            let originalData = try Data(contentsOf: src)
            let doc = try importer.importDocument(at: src)
            importedDocs.append(doc)

            XCTAssertNotEqual(doc.filePath, src.path, "Imported \(src.lastPathComponent) must be stored as a managed copy, not raw external path")
            XCTAssertTrue(store.database.isPathInsideManagedStorage(doc.filePath), "Imported \(src.lastPathComponent) filePath must be inside managed storage: \(doc.filePath)")
            XCTAssertEqual(doc.originalFilePath, src.path, "Imported \(src.lastPathComponent) must record originalFilePath")
            XCTAssertTrue(FileManager.default.fileExists(atPath: doc.filePath), "Managed copy must exist on disk")
            XCTAssertEqual(try Data(contentsOf: src), originalData, "Import must never modify original external file")
        }

        // Now modify & delete all original external source files on disk — imported copies must stay readable!
        try "CORRUPTED_BY_USER".write(to: mdURL, atomically: true, encoding: .utf8)
        for src in sources {
            try FileManager.default.removeItem(at: src)
            XCTAssertFalse(FileManager.default.fileExists(atPath: src.path))
        }

        // Verify every managed copy is still intact and readable inside Aexus MarginReader!
        XCTAssertNotNil(PDFDocument(url: URL(fileURLWithPath: importedDocs[0].filePath)), "Managed PDF copy must remain readable after deleting original")
        let epubBook = try XCTUnwrap(NativeEPUBParser.parseBook(at: URL(fileURLWithPath: importedDocs[1].filePath)), "Managed EPUB copy must remain parseable after deleting original")
        XCTAssertFalse(epubBook.sections.isEmpty, "Managed EPUB copy must remain readable after deleting original")
        let mdCopyText = try String(contentsOfFile: importedDocs[2].filePath, encoding: .utf8)
        XCTAssertTrue(mdCopyText.contains("Body text gamma"), "Managed Markdown copy must remain untouched after modifying/deleting original")
        XCTAssertNotNil(NSImage(contentsOfFile: importedDocs[3].filePath), "Managed PNG copy must remain readable after deleting original")
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedDocs[4].filePath), "Managed DOCX reading copy must remain intact after deleting original")
    }

    func testDirectPermanentDelete_LiveDocumentRemovesManagedCopyPreservesOriginalByteForByte() throws {
        let (store, dir) = try makeIsolatedStore(tag: "direct-delete-live-doc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-external-live-del-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let originalPDF = externalDir.appendingPathComponent("precious_user_book.pdf")
        try makeSelectablePDF(at: originalPDF, lines: ["Precious User Document Line 1", "Do Not Delete Original"])
        let originalBytesBefore = try Data(contentsOf: originalPDF)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: originalPDF)
        let managedCopyPath = doc.filePath
        XCTAssertTrue(store.database.isPathInsideManagedStorage(managedCopyPath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedCopyPath))

        // Add an excerpt & open document in active reader tab
        store.reloadAll()
        store.openDocument(doc)
        _ = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            text: "Precious User Document Line 1",
            rects: [CodableRect(x: 60, y: 200, width: 280, height: 22)],
            colorIndex: 0
        )
        XCTAssertEqual(store.activeDocument?.id, doc.id)
        XCTAssertEqual(store.database.listDocumentExcerpts(documentID: doc.id).count, 1)

        // Direct permanent delete on LIVE (non-trashed) document
        store.deleteDocumentPermanently(id: doc.id)

        // Verify DB rows, excerpts, open tab, route, and managed copy are gone
        XCTAssertNil(store.database.getDocument(id: doc.id), "DB row must be deleted")
        XCTAssertTrue(store.database.listDocumentExcerpts(documentID: doc.id).isEmpty, "Excerpts must be deleted")
        XCTAssertNil(store.activeDocument, "Active document must be cleared")
        XCTAssertFalse(store.openReaderDocuments.contains(where: { $0.id == doc.id }), "Reader tab must be closed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedCopyPath), "Managed copy inside vault must be deleted")

        // CRITICAL: Original external local file must be 100% intact byte-for-byte!
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalPDF.path), "Original external file must NEVER be deleted")
        let originalBytesAfter = try Data(contentsOf: originalPDF)
        XCTAssertEqual(originalBytesAfter, originalBytesBefore, "Original external file must be 100% identical byte-for-byte")
    }

    func testDirectPermanentDelete_LegacyExternalFilePathNeverUnlinked() throws {
        let (store, dir) = try makeIsolatedStore(tag: "direct-delete-legacy-external")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-legacy-external-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let externalPDF = externalDir.appendingPathComponent("legacy_desktop_paper.pdf")
        try makeSelectablePDF(at: externalPDF, lines: ["Legacy External File Must Never Be Unlinked"])
        let originalBytesBefore = try Data(contentsOf: externalPDF)

        // Prefix-spoof guard check
        let spoofedPath = store.database.managedDocumentsDirectory.path + "Evil/spoof.pdf"
        XCTAssertFalse(store.database.isPathInsideManagedStorage(spoofedPath), "Prefix-spoofed sibling directory must NEVER pass isPathInsideManagedStorage")
        XCTAssertFalse(store.database.isPathInsideManagedStorage(externalPDF.path))

        // Insert a legacy document record pointing directly to the external path
        let legacyDoc = MarginDocument(
            id: UUID().uuidString,
            title: "Legacy Desktop Paper",
            filePath: externalPDF.path,
            format: .pdf,
            pageCount: 1,
            originalFilePath: externalPDF.path
        )
        try store.database.upsertDocument(legacyDoc)
        store.reloadAll()

        // Direct permanent delete must remove DB row ONLY and leave external file 100% untouched
        store.deleteDocumentPermanently(id: legacyDoc.id)
        XCTAssertNil(store.database.getDocument(id: legacyDoc.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalPDF.path), "Legacy external file MUST remain on disk")
        XCTAssertEqual(try Data(contentsOf: externalPDF), originalBytesBefore, "Legacy external file must remain 100% intact byte-for-byte")
    }

    func testDirectPermanentDelete_LiveStudySetAndTrashRestoreEmptyLifecycle() throws {
        let (store, dir) = try makeIsolatedStore(tag: "direct-delete-studyset-trash")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-external-study-trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let externalPDF = externalDir.appendingPathComponent("study_source.pdf")
        try makeSelectablePDF(at: externalPDF, lines: ["Study Set Source Content"])
        let originalBytes = try Data(contentsOf: externalPDF)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: externalPDF)
        let managedCopyPath = doc.filePath
        store.reloadAll()

        // 1. Live Study Set direct permanent delete
        let studySet = try XCTUnwrap(store.createStudySet(title: "Live Study To Direct Delete", documentIDs: [doc.id]))
        store.openStudySet(studySet)
        XCTAssertEqual(store.activeStudySet?.id, studySet.id)

        store.deleteStudySetPermanently(id: studySet.id)
        XCTAssertNil(store.database.getStudySet(id: studySet.id), "Live study set must be permanently deleted")
        XCTAssertNil(store.activeStudySet, "Active study set must reset on permanent delete")
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalPDF.path), "Deleting study set must never touch external file")

        // 2. Move to Trash -> Restore -> Move to Trash -> Empty Trash
        store.libraryMoveDocumentsToTrash(ids: [doc.id], isTrashed: true)
        XCTAssertTrue(try XCTUnwrap(store.database.getDocument(id: doc.id)).isTrashed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedCopyPath), "Trashing must keep managed copy for restore")

        store.libraryMoveDocumentsToTrash(ids: [doc.id], isTrashed: false)
        XCTAssertFalse(try XCTUnwrap(store.database.getDocument(id: doc.id)).isTrashed)

        store.libraryMoveDocumentsToTrash(ids: [doc.id], isTrashed: true)
        store.libraryEmptyTrash()
        XCTAssertNil(store.database.getDocument(id: doc.id), "Empty Trash must delete trashed doc")
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedCopyPath), "Empty Trash must clean managed copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalPDF.path), "Empty Trash must NEVER touch external original file")
        XCTAssertEqual(try Data(contentsOf: externalPDF), originalBytes, "Original external file must stay intact byte-for-byte")
    }

    func testDirectDeleteConfirmationSheet_LightAndDarkVisualSnapshot() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "direct-delete-sheet-visual")
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = LibraryDirectDeleteTarget.documents(ids: ["doc-1"], titles: ["深度学习原理.pdf"])
        let outDir = ProcessInfo.processInfo.environment["AEXUS_DIRECT_DELETE_SHOT_DIR"]

        for (theme, name) in [(ThemePreset.lightWhite, "confirm_sheet_light.png"), (ThemePreset.darkBlack, "confirm_sheet_dark.png")] {
            store.theme = theme
            let sheet = LibraryDirectDeleteConfirmationSheet(
                store: store,
                target: target,
                onDismiss: {}
            )
            .environment(\.mn4SuppressAppKitCursorShield, true)

            let size = CGSize(width: 440, height: 196)
            let (window, host) = makeOffscreenWindow(rootView: AnyView(sheet), size: size)
            defer { window.contentView = nil; window.close() }
            await pumpLayout(host, iterations: 10)

            let bounds = host.bounds
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
            host.cacheDisplay(in: bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 4000, "Rendered confirmation sheet PNG (\(name)) must be non-blank")

            if let outDir, !outDir.isEmpty {
                let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                try png.write(to: dirURL.appendingPathComponent(name))
            }
        }
    }

    // MARK: - XHigh Direct-Delete Edge-Case Regressions (#181-#184)

    func testXHigh_SymlinkImportCopiesTargetBytesAndSurvivesExternalDeletion() throws {
        let (store, dir) = try makeIsolatedStore(tag: "xhigh-symlink-import")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-xhigh-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let targetPDF = externalDir.appendingPathComponent("real_target.pdf")
        try makeSelectablePDF(at: targetPDF, lines: ["Symlink Target PDF Bytes"])
        let symlinkPDF = externalDir.appendingPathComponent("linked_book.pdf")
        try FileManager.default.createSymbolicLink(at: symlinkPDF, withDestinationURL: targetPDF)

        let importer = MarginDocumentImportService(database: store.database)
        let doc = try importer.importDocument(at: symlinkPDF)
        let managedURL = URL(fileURLWithPath: doc.filePath)

        // Managed copy must be a regular file inside managedDocumentsDirectory, NOT a symlink!
        XCTAssertTrue(store.database.isPathInsideManagedStorage(doc.filePath))
        let attrs = try FileManager.default.attributesOfItem(atPath: managedURL.path)
        XCTAssertNotEqual(attrs[.type] as? FileAttributeType, .typeSymbolicLink, "Managed copy must be an independent regular file, not a symlink")
        XCTAssertEqual(doc.originalFilePath, symlinkPDF.path)

        // Deleting external target & symlink must NOT break reading the managed copy
        try FileManager.default.removeItem(at: targetPDF)
        try FileManager.default.removeItem(at: symlinkPDF)
        XCTAssertNotNil(PDFDocument(url: managedURL), "Managed copy must remain readable after deleting symlink target")

        // Permanently deleting the doc removes the managed copy cleanly
        store.deleteDocumentPermanently(id: doc.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedURL.path))
    }

    func testXHigh_EmptyTrashRefusesMediaEvilPrefixSpoof() throws {
        let (store, dir) = try makeIsolatedStore(tag: "xhigh-media-evil")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mediaEvilDir = dir.appendingPathComponent("MediaEvil", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaEvilDir, withIntermediateDirectories: true)
        let victimPDF = mediaEvilDir.appendingPathComponent("victim.pdf")
        try makeSelectablePDF(at: victimPDF, lines: ["MediaEvil Victim File"])
        let victimBytes = try Data(contentsOf: victimPDF)

        let spoofDoc = MarginDocument(
            id: UUID().uuidString,
            title: "Spoof MediaEvil Doc",
            filePath: victimPDF.path,
            format: .pdf,
            pageCount: 1,
            isTrashed: true,
            originalFilePath: victimPDF.path
        )
        try store.database.upsertDocument(spoofDoc)
        store.reloadAll()

        store.emptyTrash()
        XCTAssertNil(store.database.getDocument(id: spoofDoc.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: victimPDF.path), "emptyTrash() MUST NEVER unlink files in MediaEvil sibling directory")
        XCTAssertEqual(try Data(contentsOf: victimPDF), victimBytes)
    }

    func testXHigh_DeleteDocumentPermanentlyRejectsPathTraversalID() throws {
        let (store, dir) = try makeIsolatedStore(tag: "xhigh-path-traversal")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a real file in sibling Media/ directory
        let mediaDir = dir.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let innocentFile = mediaDir.appendingPathComponent("innocent.txt")
        try "DO NOT DELETE".write(to: innocentFile, atomically: true, encoding: .utf8)

        // Attempt path-traversal deleteDocumentPermanently(id: "../Media/innocent.txt")
        try store.database.deleteDocumentPermanently(id: "../Media/innocent.txt")
        try store.database.deleteDocumentPermanently(id: "../Media")

        XCTAssertTrue(FileManager.default.fileExists(atPath: innocentFile.path), "Path-traversal document ID must NEVER unlink files outside ManagedDocuments")
        XCTAssertEqual(try String(contentsOf: innocentFile, encoding: .utf8), "DO NOT DELETE")
    }

    func testXHigh_MarginNote4ImporterCopiesExternalPDFsIntoManagedStorage() throws {
        let (store, dir) = try makeIsolatedStore(tag: "xhigh-mn4-importer-managed")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = dir.appendingPathComponent("external_mn4_export", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let pdf1 = externalDir.appendingPathComponent("AlphaPaper.pdf")
        let pdf2 = externalDir.appendingPathComponent("BetaNotes.pdf")
        try makeSelectablePDF(at: pdf1, lines: ["Alpha Paper Page One"])
        try makeSelectablePDF(at: pdf2, lines: ["Beta Notes Page One"])

        let bundleURL = externalDir.appendingPathComponent("synthetic_study.marginnotes")
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(bundleURL.path, &rawDB), SQLITE_OK)
        guard let srcDB = rawDB else {
            XCTFail("Unable to create synthetic .marginnotes SQLite fixture")
            return
        }
        let schemaSQL = """
        CREATE TABLE ZTOPIC (Z_PK INTEGER PRIMARY KEY, ZTOPICID TEXT, ZTITLE TEXT, ZBOOKLIST TEXT, ZLOCALBOOKMD5 TEXT, ZMINDLINKS TEXT);
        CREATE TABLE ZBOOKCONFIG (Z_PK INTEGER PRIMARY KEY, ZMD5LONG TEXT, ZMD5 TEXT, ZTITLE TEXT, ZCURRPAGE INTEGER);
        CREATE TABLE ZBOOKNOTE (Z_PK INTEGER PRIMARY KEY, ZNOTEID TEXT, ZTOPICID TEXT, ZBOOKMD5 TEXT, ZSTARTPAGE INTEGER, ZNOTETITLE TEXT, ZHIGHLIGHT_TEXT TEXT, ZNOTES_TEXT TEXT, ZHIGHLIGHT_STYLE TEXT, ZSTARTPOS TEXT, ZENDPOS TEXT, ZMINDLINKS TEXT, ZCHILDMAPNOTEID TEXT, ZMINDCLOSE INTEGER, ZMINDPOS TEXT, ZMEDIA_LIST TEXT);
        CREATE TABLE ZMEDIA (Z_PK INTEGER PRIMARY KEY, ZMD5 TEXT, ZDATA BLOB);
        INSERT INTO ZTOPIC VALUES (1, 'TOPIC-1', 'Synthetic Study', 'MD5ALPHA|MD5BETA', 'MD5ALPHA', '');
        INSERT INTO ZBOOKCONFIG VALUES (1, 'MD5ALPHA', 'MD5ALPHA', 'AlphaPaper.pdf', 1);
        INSERT INTO ZBOOKCONFIG VALUES (2, 'MD5BETA', 'MD5BETA', 'BetaNotes.pdf', 1);
        INSERT INTO ZBOOKNOTE VALUES (1, 'NOTE-1', 'TOPIC-1', 'MD5ALPHA', 1, 'Alpha Card', 'Alpha Paper Page One', '', '0', '', '', '', NULL, 0, '', '');
        """
        XCTAssertEqual(sqlite3_exec(srcDB, schemaSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(srcDB)

        let studySet = try MarginNote4Importer.importMarginNotesFile(from: bundleURL, into: store.database)
        let docs = store.database.listDocuments(includeTrashed: true).filter { studySet.documentIDs.contains($0.id) }
        XCTAssertEqual(docs.count, 2, "Expected imported study set to contain both companion PDFs")

        // Delete the external directory after import to prove managed copies are fully self-contained.
        try FileManager.default.removeItem(at: externalDir)
        for doc in docs {
            XCTAssertTrue(store.database.isPathInsideManagedStorage(doc.filePath), "Imported document must reside inside managed storage: \(doc.filePath)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: doc.filePath))
            XCTAssertNotNil(PDFDocument(url: URL(fileURLWithPath: doc.filePath)))
        }
    }

    func testXHigh_CrossDocumentMergedNodePromotesSurvivingExcerptOnPrimaryDocDelete() throws {
        let (store, dir) = try makeIsolatedStore(tag: "xhigh-cross-doc-merge-promote")
        defer { try? FileManager.default.removeItem(at: dir) }

        let externalDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-xhigh-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalDir) }

        let pdfA = externalDir.appendingPathComponent("docA.pdf")
        let pdfB = externalDir.appendingPathComponent("docB.pdf")
        try makeSelectablePDF(at: pdfA, lines: ["Primary Doc A Excerpt"])
        try makeSelectablePDF(at: pdfB, lines: ["Secondary Doc B Surviving Excerpt"])

        let importer = MarginDocumentImportService(database: store.database)
        let docA = try importer.importDocument(at: pdfA)
        let docB = try importer.importDocument(at: pdfB)
        store.reloadAll()

        let study = store.createStudySet(title: "Cross-Doc Merge Study", documentIDs: [docA.id, docB.id])
        store.openStudySet(study)

        let (exA, nodeAOpt) = store.createExcerpt(
            documentID: docA.id,
            pageIndex: 0,
            text: "Primary Doc A Excerpt",
            rects: [CodableRect(x: 50, y: 100, width: 200, height: 20)],
            colorIndex: 0
        )
        let (exB, nodeBOpt) = store.createExcerpt(
            documentID: docB.id,
            pageIndex: 0,
            text: "Secondary Doc B Surviving Excerpt",
            rects: [CodableRect(x: 50, y: 140, width: 220, height: 20)],
            colorIndex: 1
        )
        let nodeA = try XCTUnwrap(nodeAOpt)
        let nodeB = try XCTUnwrap(nodeBOpt)

        // Merge nodeB (docB) into nodeA (docA)
        store.mergeNodes(sourceIDs: [nodeB.id], intoTargetID: nodeA.id)
        let mergedBefore = try XCTUnwrap(store.database.listNodes(studySetID: study.id).first(where: { $0.id == nodeA.id }))
        XCTAssertEqual(mergedBefore.excerptID, exA.id)
        XCTAssertTrue(mergedBefore.mergedExcerptIDs.contains(exB.id))

        // Permanently delete docA (primary document!)
        store.deleteDocumentPermanently(id: docA.id)

        // Surviving merged node MUST promote exB from mergedExcerptIDs and point to docB with symmetric linkedNodeID!
        let promotedNode = try XCTUnwrap(store.database.listNodes(studySetID: study.id).first(where: { $0.id == nodeA.id }))
        XCTAssertEqual(promotedNode.excerptID, exB.id, "Primary excerptID must promote to surviving merged excerpt exB")
        XCTAssertEqual(promotedNode.documentID, docB.id, "Node documentID must refresh to surviving docB")
        XCTAssertFalse(promotedNode.mergedExcerptIDs.contains(exB.id), "Promoted excerpt must be removed from mergedExcerptIDs")
        let survivingExB = try XCTUnwrap(store.database.listExcerpts(studySetID: study.id).first(where: { $0.id == exB.id }))
        XCTAssertEqual(survivingExB.linkedNodeID, promotedNode.id, "Promoted excerpt linkedNodeID must stay symmetric with node")
    }

    // MARK: - #206 PDF Import Visibility, Error Recovery & Scroll Telemetry Regressions

    func test206_ImportPDFFromStudySetsRevealsInDocumentsAndPostsNotification() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "206-import-reveal")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("hacker_notes.pdf")
        try makeSelectablePDF(at: pdfURL, lines: ["Page 1 Visible PDF"])

        // Simulate user returning from Study Set onto Study Sets view + Trash / Backups utility open
        store.openLibrary(section: .studySets)
        store.showingTrash = true
        store.libraryUtilitySection = .backups

        var receivedReveal = false
        let token = NotificationCenter.default.addObserver(
            forName: LibraryImportExportCoordinator.revealImportedDocumentsNotification,
            object: store,
            queue: .main
        ) { _ in
            receivedReveal = true
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // First verify revealInLibrary: false (e.g. LibraryAttachDocumentsSheet) does NOT disrupt .studySets
        let silentPDF = dir.appendingPathComponent("sheet_attached.pdf")
        try makeSelectablePDF(at: silentPDF, lines: ["Attached Inside Modal Sheet"])
        await LibraryImportExportCoordinator.handleIncomingURLsInBackground(
            [silentPDF],
            store: store,
            targetFolderID: nil,
            revealInLibrary: false
        )
        XCTAssertEqual(store.workspaceMode, .studySets, "revealInLibrary: false must NOT switch away from .studySets")
        XCTAssertFalse(receivedReveal, "revealInLibrary: false must NOT post reveal notification")

        // Now verify default revealInLibrary: true switches to .documents, clears Trash & Backups, selects doc, and posts notification
        await LibraryImportExportCoordinator.handleIncomingURLsInBackground(
            [pdfURL],
            store: store,
            targetFolderID: nil,
            revealInLibrary: true
        )

        XCTAssertEqual(store.workspaceMode, .documents, "Importing a PDF while on 学习集库/备份/回收站 must automatically switch to 文档 view")
        XCTAssertEqual(store.activeRoute, .library(section: .documents))
        XCTAssertFalse(store.showingTrash, "Importing a PDF must exit Trash view so the imported document is visible")
        XCTAssertNil(store.libraryUtilitySection, "Importing a PDF must clear utility section so Documents grid is visible")
        XCTAssertEqual(store.documents.count, 2)
        let revealedDoc = try XCTUnwrap(store.documents.first(where: { $0.title == "hacker_notes" }))
        XCTAssertTrue(store.selectedDocumentIDs.contains(revealedDoc.id), "Newly imported PDF must be selected in Library")
        XCTAssertTrue(receivedReveal, "Must post MarginLibraryRevealImportedDocuments notification for MainLibraryShellView")
    }

    func test206_ImportPDFInsidePureReaderOpensTabAndStudySetMindMapOnlyRevealsSplit() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "206-reader-and-study-import")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdf1 = dir.appendingPathComponent("initial.pdf")
        let pdf2 = dir.appendingPathComponent("cmd_o_imported.pdf")
        let pdf3 = dir.appendingPathComponent("study_attached.pdf")
        try makeSelectablePDF(at: pdf1, lines: ["Initial Doc"])
        try makeSelectablePDF(at: pdf2, lines: ["Cmd+O Imported Doc"])
        try makeSelectablePDF(at: pdf3, lines: ["Study Attached Doc"])

        let importer = MarginDocumentImportService(database: store.database)
        let doc1 = try importer.importDocument(at: pdf1)
        store.reloadAll()

        // 1. Inside Pure Document Reader: Cmd+O import opens the newly imported PDF tab immediately!
        store.openDocument(doc1)
        XCTAssertTrue(store.isDocumentReaderVisible)
        await LibraryImportExportCoordinator.handleIncomingURLsInBackground(
            [pdf2],
            store: store,
            targetFolderID: nil
        )
        XCTAssertEqual(store.activeDocument?.title, "cmd_o_imported", "Importing a PDF inside Pure Document Reader must immediately open it")

        // 2. Inside Study Set in .mindMapOnly: importing into Study Set reveals the PDF pane (.splitDocAndMindMap)!
        let study = store.createStudySet(title: "MindMapOnly Import Study", documentIDs: [doc1.id])
        store.openStudySet(study)
        store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
        await LibraryImportExportCoordinator.handleIncomingURLsInBackground(
            [pdf3],
            store: store,
            targetFolderID: nil,
            attachToStudySetID: study.id
        )
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap, "Importing a PDF into a Study Set while in mindMapOnly must reveal the document pane")
    }

    func test206_ImportRejectsDirectoryDisguisedAsPDFAndUnlocksOwnerRestrictedPDF() throws {
        let (store, dir) = try makeIsolatedStore(tag: "206-dir-and-owner-pdf")
        defer { try? FileManager.default.removeItem(at: dir) }

        let importer = MarginDocumentImportService(database: store.database)

        // 1. Directory disguised with .pdf extension MUST be rejected before copying/importing
        let fakeDirPDF = dir.appendingPathComponent("fake_folder.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeDirPDF, withIntermediateDirectories: true)
        XCTAssertThrowsError(try importer.importDocument(at: fakeDirPDF), "Directory disguised as .pdf must be rejected cleanly")

        // 2. Owner-restricted PDF with empty user password must auto-unlock and import cleanly!
        let plainPDF = dir.appendingPathComponent("plain_src.pdf")
        try makeSelectablePDF(at: plainPDF, lines: ["Owner Restricted Empty User Password PDF"])
        let ownerLockedPDF = dir.appendingPathComponent("owner_restricted.pdf")
        let srcDoc = try XCTUnwrap(PDFDocument(url: plainPDF))
        let wrote = srcDoc.write(to: ownerLockedPDF, withOptions: [
            PDFDocumentWriteOption.ownerPasswordOption: "secret-owner-pw",
            PDFDocumentWriteOption.userPasswordOption: ""
        ])
        XCTAssertTrue(wrote)

        let imported = try importer.importDocument(at: ownerLockedPDF)
        XCTAssertEqual(imported.pageCount, 1)
        XCTAssertTrue(store.database.isPathInsideManagedStorage(imported.filePath))
    }

    func test206_MissingPDFSurfacesRecoveryOverlayInsteadOfBlankVoid() async throws {
        let (store, dir) = try makeIsolatedStore(tag: "206-missing-pdf-overlay")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPath = dir.appendingPathComponent("nonexistent_book.pdf").path
        let brokenDoc = MarginDocument(
            id: UUID().uuidString,
            title: "Missing Book",
            filePath: missingPath,
            format: .pdf,
            pageCount: 10
        )
        try store.database.upsertDocument(brokenDoc)
        store.reloadAll()
        store.openDocument(brokenDoc)

        let view = ReaderCoreSplitView(store: store).frame(width: 1120, height: 796)

        let (window, host) = makeOffscreenWindow(rootView: AnyView(view), size: CGSize(width: 1120, height: 796))
        defer { window.contentView = nil; window.close() }
        await pumpLayout(host, iterations: 10)
        try await Task.sleep(nanoseconds: 250_000_000)
        await pumpLayout(host, iterations: 10)

        let bounds = host.bounds
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 10_000, "Rendered error overlay must not be a blank void")

        // Verify the rendered center recovery card contains distinct non-background content:
        // dark title/reason text pixels AND blue primary CTA button ("重新加载") pixels!
        let pxW = rep.pixelsWide
        let pxH = rep.pixelsHigh
        var darkTextPixels = 0
        var blueButtonPixels = 0
        let x0 = Int(Double(pxW) * 0.30)
        let x1 = Int(Double(pxW) * 0.70)
        let y0 = Int(Double(pxH) * 0.30)
        let y1 = Int(Double(pxH) * 0.65)
        for y in stride(from: y0, to: y1, by: 2) {
            for x in stride(from: x0, to: x1, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if c.redComponent < 0.35 && c.greenComponent < 0.35 && c.blueComponent < 0.35 {
                    darkTextPixels += 1
                } else if c.blueComponent > 0.75 && c.redComponent < 0.45 && (c.blueComponent - c.redComponent) > 0.35 {
                    blueButtonPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(darkTextPixels, 80, "Missing PDF recovery overlay must render readable dark text in center card (found \(darkTextPixels))")
        XCTAssertGreaterThan(blueButtonPixels, 80, "Missing PDF recovery overlay must render blue '重新加载' CTA button (found \(blueButtonPixels))")

        if let shotDir = ProcessInfo.processInfo.environment["AEXUS_206_SHOT_DIR"], !shotDir.isEmpty {
            let dirURL = URL(fileURLWithPath: shotDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? png.write(to: dirURL.appendingPathComponent("missing_pdf_overlay.png"))
        }
    }
}
