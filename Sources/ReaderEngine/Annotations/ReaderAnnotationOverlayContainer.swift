import SwiftUI
import AppKit
import PDFKit
import MarginCore

// Keep excerpt text and source rectangles anchored to the same PDF page.
// A PendingReaderSelection carries one page index, while PDFKit selections may span pages.
@MainActor
enum ReaderPDFSelectionContent {
    struct PageContent {
        let text: String
        let rects: [CodableRect]
    }

    static func content(of selection: PDFSelection, on page: PDFPage, clip: CGRect? = nil) -> PageContent? {
        guard let document = page.document,
              selection.pages.contains(where: { $0 === page }) else { return nil }

        let scopedSelection: PDFSelection
        if selection.pages.allSatisfy({ $0 === page }) {
            scopedSelection = selection
        } else {
            let characterCount = page.numberOfCharacters
            let rangeCount = selection.numberOfTextRanges(on: page)
            guard characterCount > 0, rangeCount > 0 else { return nil }
            var parts: [PDFSelection] = []
            for index in 0..<rangeCount {
                let range = selection.range(at: index, on: page)
                // Reject invalid ranges instead of saving a clamped or partial selection.
                guard range.location != NSNotFound, range.location >= 0,
                      range.length > 0, range.location < characterCount,
                      range.length <= characterCount - range.location,
                      let part = page.selection(for: range) else { return nil }
                parts.append(part)
            }
            let reconstructed = PDFSelection(document: document)
            reconstructed.add(parts)
            scopedSelection = reconstructed
        }

        guard let text = scopedSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let lines = scopedSelection.selectionsByLine()
        let pieces = (lines.isEmpty ? [scopedSelection] : lines).compactMap { line -> (CodableRect, String)? in
            guard line.pages.contains(where: { $0 === page }) else { return nil }
            let rect = line.bounds(for: page)
            guard !rect.isNull, !rect.isEmpty,
                  rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.width.isFinite, rect.height.isFinite else { return nil }
            if let clip, !clip.contains(CGPoint(x: rect.midX, y: rect.midY)) { return nil }
            return (CodableRect(rect, isNormalized: false), line.string ?? "")
        }
        guard !pieces.isEmpty else { return nil }
        return PageContent(text: clip == nil ? text : pieces.map(\.1).joined(separator: "\n"), rects: pieces.map(\.0))
    }

    static func sourceContents(of selection: PDFSelection, in view: PDFView) -> [(PDFPage, PageContent)] {
        guard let first = selection.pages.first(where: { view.readerFolds?.slot(for: $0)?.isSource != false }),
              let sourceIndex = view.readerPageIndex(for: first) else { return [] }
        if view.readerFolds == nil { return content(of: selection, on: first).map { [(first, $0)] } ?? [] }
        return selection.pages.compactMap { page in
            guard view.readerPageIndex(for: page) == sourceIndex,
                  view.readerFolds?.slot(for: page)?.isSource == true,
                  let piece = content(of: selection, on: page, clip: view.readerSourceCrop(for: page)) else { return nil }
            return (page, piece)
        }
    }
}

// MARK: - Paired GPU-Blended Highlight + Interactive Annotation Host

private struct ReaderBlendedAnnotationOverlayHost: View {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var session: ReaderAnnotationSessionController
    var explicitPDFView: PDFView?
    var targetDocument: MarginDocument?
    @StateObject private var layerLink = ReaderOverlayLayerLink()

    private var effectiveDocID: String? {
        targetDocument?.id ?? store.activeDocument?.id
    }

    var body: some View {
        ZStack {
            ReaderHighlightBlendBridge(
                link: layerLink,
                theme: store.theme,
                documentID: effectiveDocID
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blendMode(store.palette.isDark ? .screen : .multiply)
            .allowsHitTesting(false)

            ReaderInteractiveOverlayBridge(
                store: store,
                session: session,
                explicitPDFView: explicitPDFView,
                targetDocument: targetDocument,
                layerLink: layerLink
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Direct Slot Overlay Mounted Inside M1 `ReaderCoreSplitView` (`makePDFAnnotationOverlay`)

public struct ReaderPDFAnnotationSlotOverlayView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var session: ReaderAnnotationSessionController
    public var explicitPDFView: PDFView?
    public var targetDocument: MarginDocument?
    @State private var presentedRoute: ActiveWorkspaceRoute?

    @MainActor
    public init(
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController? = nil,
        explicitPDFView: PDFView? = nil,
        targetDocument: MarginDocument? = nil
    ) {
        self.store = store
        self.session = session ?? .shared
        self.explicitPDFView = explicitPDFView
        self.targetDocument = targetDocument
    }

    private var effectiveDocID: String? {
        targetDocument?.id ?? store.activeDocument?.id
    }

    private var isPrimaryPane: Bool {
        guard let targetID = targetDocument?.id else { return true }
        return targetID == store.activeDocument?.id
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                ReaderBlendedAnnotationOverlayHost(
                    store: store,
                    session: session,
                    explicitPDFView: explicitPDFView,
                    targetDocument: targetDocument
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let pending = session.pendingSelection,
                   pending.documentID == effectiveDocID,
                   (pending.existingExcerptID == nil || store.readerShowsAnnotations),
                   isPendingSelectionVisibleOnCurrentPage(pending) {
                    FloatingExcerptActionBar(
                        store: store,
                        session: session,
                        selection: pending,
                        containerSize: geo.size
                    )
                    .id(pending.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if isPrimaryPane {
                    ReaderAnnotationShortcutHotkeysView(store: store, session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { presentedRoute = store.activeRoute }
        .onChange(of: store.activeRoute) { _, route in
            presentedRoute = route
            ReaderAnnotationShortcutHotkeysView.cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            session.pendingSelection = nil
            session.revealedRecallExcerptIDs.removeAll()
            explicitPDFView?.clearSelection()
        }
        .onChange(of: effectiveDocID) { oldDocID, newDocID in
            if oldDocID != newDocID {
                if let oldDocID, session.pendingSelection?.documentID == oldDocID {
                    session.pendingSelection = nil
                } else if isPrimaryPane {
                    session.pendingSelection = nil
                }
                session.revealedRecallExcerptIDs.removeAll()
                explicitPDFView?.clearSelection()
            }
        }
        .onDisappear {
            explicitPDFView?.clearSelection()
            if let presentedRoute, presentedRoute != store.activeRoute {
                session.invalidateSelectionUIRequest()
                session.pendingSelection = nil
            }
            if let docID = effectiveDocID, session.pendingSelection?.documentID == docID {
                let stillActivePrimary = (store.activeDocument?.id == docID)
                let stillActiveSecondary = (store.secondaryReferenceDocumentID == docID)
                if (!isPrimaryPane && !stillActiveSecondary) || (isPrimaryPane && !stillActivePrimary) {
                    session.pendingSelection = nil
                }
            }
        }
        .onChange(of: store.readerToolMode) { _, newMode in
            ReaderAnnotationShortcutHotkeysView.cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            if newMode != .selectText {
                session.pendingSelection = nil
                explicitPDFView?.clearSelection()
                ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
            }
        }
        .onChange(of: store.activePageIndex) { oldIdx, newIdx in
            if isPrimaryPane && oldIdx != newIdx {
                reconcileSelectionOnPageIndexChange(newPageIndex: newIdx)
            }
        }
        .onChange(of: targetDocument?.currentPage) { oldIdx, newIdx in
            if !isPrimaryPane, let newIdx, oldIdx != newIdx {
                reconcileSelectionOnPageIndexChange(newPageIndex: newIdx)
            }
        }
    }

    private func reconcileSelectionOnPageIndexChange(newPageIndex: Int) {
        guard let docID = effectiveDocID else { return }
        if let pdfView = explicitPDFView, let pdfDoc = pdfView.document {
            let targetPage = (newPageIndex >= 0 && newPageIndex < pdfDoc.pageCount) ? pdfDoc.page(at: newPageIndex) : nil
            let pdfAlreadyShowingTarget: Bool = {
                guard let targetPage else { return false }
                if pdfView.displayMode == .singlePage {
                    return pdfView.currentPage === targetPage
                }
                let vis = pdfView.visiblePages
                return !vis.isEmpty && vis.contains(targetPage)
            }()

            if pdfAlreadyShowingTarget {
                if let pending = session.pendingSelection, pending.documentID == docID {
                    if !pdfView.isSelectionVisibleInViewport(pageIndex: pending.pageIndex, rects: pending.pageRects) {
                        session.pendingSelection = nil
                        if !pdfView.hasVisibleCurrentSelection {
                            pdfView.clearSelection()
                        }
                    }
                }
                if pdfView.currentSelection != nil && !pdfView.hasVisibleCurrentSelection {
                    pdfView.clearSelection()
                }
            } else {
                // External page jump (`store.activePageIndex` / `currentPage` changed before `PDFView.updateNSView` executed `go(to:)`)
                if let pending = session.pendingSelection,
                   pending.documentID == docID,
                   pending.pageIndex != newPageIndex {
                    session.pendingSelection = nil
                }
                pdfView.clearSelection()
            }
        } else {
            if let pending = session.pendingSelection,
               pending.documentID == docID,
               pending.pageIndex != newPageIndex {
                session.pendingSelection = nil
            }
        }
    }

    private func isPendingSelectionVisibleOnCurrentPage(_ pending: PendingReaderSelection) -> Bool {
        guard let document = targetDocument ?? store.activeDocument,
              pending.documentID == document.id else { return false }
        if document.format == .pdf, let pdfView = explicitPDFView {
            return pdfView.isSelectionVisibleInViewport(pageIndex: pending.pageIndex, rects: pending.pageRects)
        }
        let visiblePage = isPrimaryPane ? max(0, store.activePageIndex) : max(0, document.currentPage)
        return pending.pageIndex == visiblePage
    }
}

// MARK: - Composable Annotation Overlay Container (Wraps Any Reader View: PDF / EPUB / Markdown / Image)

public struct ReaderAnnotationOverlayContainer<Content: View>: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var session = ReaderAnnotationSessionController.shared
    public var showsFloatingToolbar: Bool
    private let content: () -> Content

    public init(
        store: MarginWorkspaceStore,
        showsFloatingToolbar: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.store = store
        self.showsFloatingToolbar = showsFloatingToolbar
        self.content = content
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                // 1. Underlying Document Reader
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 2. If ReaderCoreOverlayRegistry is not already hosting the slot inside ReaderCoreSplitView,
                //    provide the 120Hz interactive overlay & floating bars directly here.
                if ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay == nil {
                    ReaderBlendedAnnotationOverlayHost(store: store, session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showsFloatingToolbar
                        && !store.isReaderImmersive
                        && store.activeDocument != nil
                        && ReaderCoreOverlayRegistry.shared.makeFloatingAnnotationToolbar == nil {
                        AnnotationToolbarCapsule(store: store, session: session)
                    }

                    if !store.isReaderImmersive,
                       let pending = session.pendingSelection,
                       (pending.existingExcerptID == nil || store.readerShowsAnnotations) {
                        FloatingExcerptActionBar(
                            store: store,
                            session: session,
                            selection: pending,
                            containerSize: geo.size
                        )
                        .id(pending.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }

                    ReaderAnnotationShortcutHotkeysView(store: store, session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            ReaderAnnotationsBootstrap.registerSideDrawer()
        }
        .onChange(of: store.activeRoute) { _, _ in
            ReaderAnnotationShortcutHotkeysView.cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            session.pendingSelection = nil
            session.revealedRecallExcerptIDs.removeAll()
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            ReaderAnnotationShortcutHotkeysView.cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            session.pendingSelection = nil
            session.revealedRecallExcerptIDs.removeAll()
        }
        .onChange(of: store.readerToolMode) { _, newMode in
            ReaderAnnotationShortcutHotkeysView.cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            if newMode != .selectText {
                session.pendingSelection = nil
                ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
                ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
            }
        }
    }
}

// MARK: - Shared Keyboard Shortcut Receivers (`⌘E` / `⇧⌘O` / `⇧⌘C` / `Esc`)

public struct ReaderAnnotationShortcutHotkeysView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var session: ReaderAnnotationSessionController
    @MainActor private static var shortcutOCRTask: Task<Void, Never>?
    @MainActor private static var shortcutOCRRequestID: UUID?

    public init(store: MarginWorkspaceStore, session: ReaderAnnotationSessionController) {
        self.store = store
        self.session = session
    }

    public var body: some View {
        ZStack {
            // ⌘E: Save a document excerpt or add a study excerpt in the current route.
            Button("") {
                Self.performQuickExcerpt(store: store, session: session)
            }
            .keyboardShortcut("e", modifiers: [.command])

            // ⇧⌘O: Toggle Offline Vision OCR Box Mode (or trigger OCR on active selection)
            Button("") {
                Self.performVisionOCR(store: store, session: session)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            // ⇧⌘C: Quick Emphasis / Cloze ({{c1::...}}) on active selection, existing excerpt, or selected MindMap/Outline node
            Button("") {
                Self.performQuickCloze(store: store, session: session)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])

            // Delete / Backspace: Remove currently selected existing highlight/excerpt (undoable)
            Button("") {
                guard !Self.isEditableResponderActive(),
                      let existingID = session.pendingSelection?.existingExcerptID else { return }
                session.deleteExcerpt(id: existingID, store: store)
            }
            .keyboardShortcut(.delete, modifiers: [])

            Button("") {
                guard !Self.isEditableResponderActive(),
                      let existingID = session.pendingSelection?.existingExcerptID else { return }
                session.deleteExcerpt(id: existingID, store: store)
            }
            .keyboardShortcut(.deleteForward, modifiers: [])

            // Escape: Dismiss pending selection, clear native PDF/EPUB/MD text selection, or return tool to selectText
            Button("") {
                guard !Self.isEditableResponderActive() else { return }
                Self.cancelVisionOCR()
                session.invalidateSelectionUIRequest()
                let hadTextViewSel = Self.resolveSelectedNonEditableTextView(in: store) != nil
                if session.pendingSelection != nil || hadTextViewSel {
                    session.pendingSelection = nil
                    Self.clearAllWindowPDFSelections()
                    Self.clearOtherWindowSelectableTextViews(excluding: nil)
                } else if store.readerToolMode != .selectText {
                    store.readerToolMode = .selectText
                } else {
                    Self.clearAllWindowPDFSelections()
                    Self.clearOtherWindowSelectableTextViews(excluding: nil)
                }
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
    }

    // MARK: - Unified Workspace Actions (`⌘E` / `⇧⌘O` / `⇧⌘C` — Shared Across Reader, Pure MindMap & Pure Outline)

    @MainActor
    public static func performQuickExcerpt(
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController? = nil
    ) {
        let session = session ?? .shared
        guard !isEditableResponderActive() else { return }
        cancelVisionOCR()
        session.invalidateSelectionUIRequest()

        // Highest priority: active firstResponder non-editable MarginReaderSelectableTextView (EPUB / Markdown primary or secondary pane)
        if let (textView, docID, pageIdx) = resolveSelectedNonEditableTextView(in: store) {
            let selRange = textView.selectedRange()
            let fullStr = textView.string as NSString
            if selRange.location != NSNotFound, selRange.location >= 0,
               selRange.length > 0, selRange.location <= fullStr.length,
               selRange.length <= fullStr.length - selRange.location {
                let sub = fullStr.substring(with: selRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !sub.isEmpty {
                    let resolved = (textView as? MarginReaderSelectableTextView)?.onResolveSelectionSectionAndRange?(selRange)
                    let targetPageIdx = resolved?.sectionIndex ?? pageIdx
                    let (ex, node) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: targetPageIdx,
                        kind: .text,
                        text: sub,
                        colorIndex: store.activeColorIndex,
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: ex.id) != nil else { return }
                    if let resolved, let version = resolved.sourceVersion,
                       let anchor = EPUBExcerptTextAnchor.capture(
                        selection: resolved.localRange,
                        selectedText: fullStr.substring(with: selRange),
                        sectionIndex: targetPageIdx,
                        version: version
                       ) {
                        anchor.save(excerptID: ex.id, database: store.database)
                    }
                    session.recordExcerptCreation(excerpt: ex, node: node)
                    session.pendingSelection = nil
                    clearAllWindowPDFSelections()
                    textView.setSelectedRange(NSRange(location: 0, length: 0))
                    (textView as? MarginReaderSelectableTextView)?.onCommitExcerptClearSelection?()
                    store.showToast(store.isDocumentReaderVisible ? "已保存文档摘录" : "已摘录并加入脑图")
                    return
                }
            }
        }

        // Second priority: active firstResponder PDFView whose live selection belongs to a different pane than a stale pendingSelection
        if let (focusedPDF, docID, pageIdx, text, rects) = resolveFocusedResponderPDFViewSelection(in: store),
           session.pendingSelection == nil || session.pendingSelection?.documentID != docID {
            let (ex, node) = store.createExcerpt(
                documentID: docID,
                pageIndex: pageIdx,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: store.activeColorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard store.database.getExcerpt(id: ex.id) != nil else { return }
            session.recordExcerptCreation(excerpt: ex, node: node)
            session.pendingSelection = nil
            focusedPDF.clearSelection()
            clearAllWindowPDFSelections()
            store.showToast(store.isDocumentReaderVisible ? "已保存文档摘录" : "已摘录并加入脑图")
            return
        }

        if let pending = session.pendingSelection {
            if store.isDocumentReaderVisible, let existingID = pending.existingExcerptID {
                guard session.updateExcerptColor(
                    id: existingID,
                    colorIndex: store.activeColorIndex,
                    store: store
                ) else { return }
                store.showToast("已更新文档高亮")
                return
            }
            let (ex, _) = session.commitSelectionAsExcerpt(
                selection: pending,
                colorIndex: store.activeColorIndex,
                autoAddNode: !store.isDocumentReaderVisible,
                insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                store: store
            )
            guard store.database.getExcerpt(id: ex.id) != nil else { return }
            clearAllWindowPDFSelections()
            store.showToast(store.isDocumentReaderVisible ? "已保存文档摘录" : "已摘录并加入脑图")
        } else if let (pdfView, docID, pageIdx, text, rects) = resolveDirectPDFViewSelection(in: store) {
            let (ex, node) = store.createExcerpt(
                documentID: docID,
                pageIndex: pageIdx,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: store.activeColorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard store.database.getExcerpt(id: ex.id) != nil else { return }
            session.recordExcerptCreation(excerpt: ex, node: node)
            pdfView.clearSelection()
            store.showToast(store.isDocumentReaderVisible ? "已保存文档摘录" : "已摘录并加入脑图")
        }
    }

    @MainActor
    static func cancelVisionOCR() {
        // Keep the cancelled handle until its worker drains so a replacement can wait.
        shortcutOCRTask?.cancel()
        shortcutOCRRequestID = nil
    }

    @MainActor
    static func ocrCropRect(for rects: [CodableRect]) -> CodableRect? {
        guard let first = rects.first else { return nil }
        var union = CGRect.null
        for rect in rects {
            let value = rect.cgRect
            guard rect.isNormalized == first.isNormalized,
                  value.origin.x.isFinite, value.origin.y.isFinite,
                  value.width.isFinite, value.height.isFinite,
                  value.width > 0, value.height > 0 else { return nil }
            union = union.isNull ? value : union.union(value)
        }
        guard !union.isNull, !union.isEmpty,
              union.origin.x.isFinite, union.origin.y.isFinite,
              union.width.isFinite, union.height.isFinite else { return nil }
        return CodableRect(union, isNormalized: first.isNormalized)
    }

    @MainActor
    private static func matchesSelectionPayload(
        _ current: PendingReaderSelection,
        _ captured: PendingReaderSelection
    ) -> Bool {
        var lhs = current
        var rhs = captured
        // Scrolling may move the popup anchor without changing selected source content.
        lhs.overlayAnchorRect = .zero
        rhs.overlayAnchorRect = .zero
        return lhs == rhs
    }

    @MainActor
    public static func performVisionOCR(
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController? = nil
    ) {
        let session = session ?? .shared
        guard !isEditableResponderActive() else { return }
        guard let pending = session.pendingSelection else {
            cancelVisionOCR()
            session.invalidateSelectionUIRequest()
            let nextMode: ReaderToolMode = (store.readerToolMode == .ocrBox) ? .selectText : .ocrBox
            store.readerToolMode = nextMode
            if nextMode != .selectText {
                clearAllWindowPDFSelections()
                clearOtherWindowSelectableTextViews(excluding: nil)
            }
            store.showToast("当前工具：\(store.readerToolMode.displayTitle)")
            return
        }
        guard let document = store.database.getDocument(id: pending.documentID),
              !document.isTrashed, pending.pageIndex >= 0,
              let sourceOwner = store.readerAnnotationStudySetID else { return }

        let sourceRoute = store.activeRoute
        let sourceToolMode = store.readerToolMode
        let filePath = document.filePath
        let sourceRevision = ReaderDocumentSourceRevision.read(filePath: filePath)
        guard sourceRevision != .missing else {
            store.showToast("无法读取文档，请重新打开后识别")
            return
        }
        let existingCropPath = pending.croppedImagePath
        let cropRevision = existingCropPath.map { ReaderDocumentSourceRevision.read(filePath: $0) }
        let usesExistingCrop = cropRevision.map { $0 != .missing } ?? false
        let rect = ocrCropRect(for: pending.pageRects)
        guard usesExistingCrop || rect != nil else {
            store.showToast("请先选择需要识别的文字或图像区域")
            return
        }
        let sourceExcerpt = pending.existingExcerptID.flatMap { store.database.getExcerpt(id: $0) }
        if let existingID = pending.existingExcerptID {
            guard let sourceExcerpt, sourceExcerpt.id == existingID,
                  sourceExcerpt.studySetID == sourceOwner,
                  sourceExcerpt.documentID == pending.documentID,
                  sourceExcerpt.pageIndex == pending.pageIndex else { return }
        }
        let requestedColorIndex = store.activeColorIndex
        let requestedInsertAsChild = store.activeStudySet?.autoInsertAsChild ?? true
        let mediaDirectory = store.database.mediaDirectoryURL
        let previousTask = shortcutOCRTask
        previousTask?.cancel()
        let requestID = session.beginSelectionUIRequest()
        shortcutOCRRequestID = requestID

        shortcutOCRTask = Task.detached(priority: .userInitiated) {
            // Vision is synchronous; let a cancelled predecessor release its resources
            // before processing the newest shortcut request.
            if let previousTask { await previousTask.value }
            let requestStillCurrent = await MainActor.run {
                session.selectionUIRequestID == requestID
            }
            let sourceUnchanged = ReaderDocumentSourceRevision.read(filePath: filePath) == sourceRevision
            let cropUnchanged = !usesExistingCrop
                || existingCropPath.map { ReaderDocumentSourceRevision.read(filePath: $0) } == cropRevision
            var result: OCRPageResult?
            if !Task.isCancelled, requestStillCurrent, sourceUnchanged, cropUnchanged {
                if usesExistingCrop, let existingCropPath {
                    result = try? VisionOCREngine.recognizeImage(
                        at: existingCropPath,
                        cropRect: nil,
                        accurate: true,
                        saveSnapshot: false,
                        mediaDirectoryURL: mediaDirectory
                    )
                } else {
                    result = try? VisionOCREngine.recognizePage(
                        filePath: filePath,
                        pageIndex: pending.pageIndex,
                        cropRect: rect,
                        lassoNormalizedPoints: pending.lassoNormalizedPoints,
                        scale: 3.0,
                        accurate: true,
                        saveSnapshot: true,
                        mediaDirectoryURL: mediaDirectory
                    )
                }
            }
            let completedResult = result
            await MainActor.run {
                if shortcutOCRRequestID == requestID {
                    shortcutOCRTask = nil
                    shortcutOCRRequestID = nil
                }
                guard !Task.isCancelled,
                      session.selectionUIRequestID == requestID,
                      store.activeRoute == sourceRoute,
                      store.readerToolMode == sourceToolMode,
                      store.readerAnnotationStudySetID == sourceOwner,
                      let currentPending = session.pendingSelection,
                      matchesSelectionPayload(currentPending, pending),
                      let currentDocument = store.database.getDocument(id: pending.documentID),
                      !currentDocument.isTrashed, currentDocument.filePath == filePath else { return }
                session.invalidateSelectionUIRequest(matching: requestID)
                guard ReaderDocumentSourceRevision.read(filePath: filePath) == sourceRevision,
                      !usesExistingCrop
                        || existingCropPath.map({ ReaderDocumentSourceRevision.read(filePath: $0) }) == cropRevision else {
                    store.showToast("文档或选区图片已更新，请重新选择后识别")
                    return
                }
                guard let completedResult else {
                    store.showToast("文字识别失败，请重试")
                    return
                }
                let recognized = completedResult.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !recognized.isEmpty else {
                    store.showToast("未识别到文字，请调整选区后重试")
                    return
                }
                if let sourceExcerpt {
                    saveRecognizedText(
                        recognized,
                        snapshotPath: completedResult.croppedImagePath,
                        to: sourceExcerpt,
                        selection: currentPending,
                        store: store,
                        session: session
                    )
                    return
                }
                var updated = currentPending
                updated.sourceKind = .ocrSelection
                updated.ocrText = recognized
                updated.selectedText = recognized
                if !usesExistingCrop {
                    updated.croppedImagePath = completedResult.croppedImagePath
                }
                session.pendingSelection = updated
                let (excerpt, _) = session.commitSelectionAsExcerpt(
                    selection: updated,
                    colorIndex: requestedColorIndex,
                    autoAddNode: !store.isDocumentReaderVisible,
                    insertAsChild: requestedInsertAsChild,
                    store: store
                )
                guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
                clearAllWindowPDFSelections()
                store.showToast(store.isDocumentReaderVisible ? "已保存离线 OCR 文档摘录" : "已通过离线 Vision OCR 摘录入脑图")
            }
        }
    }

    @MainActor
    private static func saveRecognizedText(
        _ text: String,
        snapshotPath: String?,
        to sourceExcerpt: Excerpt,
        selection: PendingReaderSelection,
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController
    ) {
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "更新 OCR 文本")
        let saved: Excerpt?
        do {
            saved = try store.database.inTransaction { () throws -> Excerpt? in
                guard var excerpt = store.database.getExcerpt(id: sourceExcerpt.id),
                      excerpt == sourceExcerpt else { return nil }
                let previousBody = excerpt.text
                let isImageSource = excerpt.kind == .rectImage || excerpt.kind == .lassoImage || excerpt.kind == .ocrText
                let hasPriorOCR = !(excerpt.ocrText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let isPlaceholder = isImageSource && !hasPriorOCR
                    && (previousBody == "区域摘录 · P.\(excerpt.pageIndex + 1)"
                        || previousBody == "截图摘录 · P.\(excerpt.pageIndex + 1)")
                let replacesBody = excerpt.clozeSpans.isEmpty
                    && (isPlaceholder || previousBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                excerpt.ocrText = text
                excerpt.kind = .ocrText
                if replacesBody { excerpt.text = text }
                let existingImageMissing = excerpt.imagePath.map {
                    ReaderDocumentSourceRevision.read(filePath: $0) == .missing
                } ?? true
                if existingImageMissing { excerpt.imagePath = snapshotPath }
                excerpt.updatedAt = Date()
                try store.database.upsertExcerpt(excerpt)
                if replacesBody, let nodeID = excerpt.linkedNodeID,
                   var node = store.database.getNode(id: nodeID),
                   node.studySetID == excerpt.studySetID,
                   node.bodyText == previousBody || node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    node.bodyText = text
                    node.updatedAt = Date()
                    try store.database.upsertNode(node)
                }
                return excerpt
            }
        } catch {
            store.showToast("OCR 文本保存失败，请重试")
            return
        }
        guard let saved else {
            store.showToast("摘录已变更，请重新选择后识别")
            return
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
        var updated = selection
        updated.selectedText = saved.text
        updated.ocrText = saved.ocrText
        updated.croppedImagePath = saved.imagePath
        session.pendingSelection = updated
        store.showToast("已更新摘录 OCR 文本")
    }

    @MainActor
    public static func performQuickCloze(
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController? = nil
    ) {
        let session = session ?? .shared
        guard !isEditableResponderActive() else { return }
        cancelVisionOCR()
        session.invalidateSelectionUIRequest()
        if let (textView, docID, pageIdx) = resolveSelectedNonEditableTextView(in: store) {
            let selRange = textView.selectedRange()
            let fullStr = textView.string as NSString
            if selRange.location != NSNotFound, selRange.location >= 0,
               selRange.length > 0, selRange.location <= fullStr.length,
               selRange.length <= fullStr.length - selRange.location {
                let sub = fullStr.substring(with: selRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !sub.isEmpty {
                    let resolved = (textView as? MarginReaderSelectableTextView)?.onResolveSelectionSectionAndRange?(selRange)
                    let targetPageIdx = resolved?.sectionIndex ?? pageIdx
                    let span = ClozeSpan(clozeIndex: 1, location: 0, length: (sub as NSString).length, answerText: sub)
                    let (ex, node) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: targetPageIdx,
                        kind: .text,
                        text: sub,
                        colorIndex: store.activeColorIndex,
                        clozeSpans: [span],
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: ex.id) != nil else { return }
                    if let resolved, let version = resolved.sourceVersion,
                       let anchor = EPUBExcerptTextAnchor.capture(
                        selection: resolved.localRange,
                        selectedText: fullStr.substring(with: selRange),
                        sectionIndex: targetPageIdx,
                        version: version
                       ) {
                        anchor.save(excerptID: ex.id, database: store.database)
                    }
                    session.recordExcerptCreation(excerpt: ex, node: node)
                    _ = try? ClozeMarkupEngine.applyCloze(excerptID: ex.id, substring: sub, clozeIndex: 1, database: store.database)
                    if store.isDocumentReaderVisible {
                        store.reloadActiveDocumentContents()
                    } else if let ss = store.activeStudySet {
                        store.reloadActiveStudySetContents(for: ss)
                    }
                    session.pendingSelection = nil
                    clearAllWindowPDFSelections()
                    textView.setSelectedRange(NSRange(location: 0, length: 0))
                    (textView as? MarginReaderSelectableTextView)?.onCommitExcerptClearSelection?()
                    store.showToast(store.isDocumentReaderVisible ? "已保存文档重点标记" : "已创建重点挖空卡片 {{c1::…}}")
                    return
                }
            }
        }
        if let (focusedPDF, docID, pageIdx, text, rects) = resolveFocusedResponderPDFViewSelection(in: store),
           session.pendingSelection == nil || session.pendingSelection?.documentID != docID {
            let span = ClozeSpan(clozeIndex: 1, location: 0, length: (text as NSString).length, answerText: text)
            let (ex, node) = store.createExcerpt(
                documentID: docID,
                pageIndex: pageIdx,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: store.activeColorIndex,
                clozeSpans: [span],
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard store.database.getExcerpt(id: ex.id) != nil else { return }
            session.recordExcerptCreation(excerpt: ex, node: node)
            _ = try? ClozeMarkupEngine.applyCloze(excerptID: ex.id, substring: text, clozeIndex: 1, database: store.database)
            if store.isDocumentReaderVisible {
                store.reloadActiveDocumentContents()
            } else if let ss = store.activeStudySet {
                store.reloadActiveStudySetContents(for: ss)
            }
            session.pendingSelection = nil
            focusedPDF.clearSelection()
            clearAllWindowPDFSelections()
            store.showToast(store.isDocumentReaderVisible ? "已保存文档重点标记" : "已创建重点挖空卡片 {{c1::…}}")
            return
        }
        if let pending = session.pendingSelection {
            if let existingID = pending.existingExcerptID {
                MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为重点挖空")
                _ = try? ClozeMarkupEngine.applyCloze(excerptID: existingID, database: store.database)
                if store.isDocumentReaderVisible {
                    store.reloadActiveDocumentContents()
                } else if let ss = store.activeStudySet {
                    store.reloadActiveStudySetContents(for: ss)
                }
                store.layoutRefreshTrigger = UUID()
                store.showToast("已设为重点挖空")
            } else {
                let base = (pending.ocrText?.isEmpty == false ? pending.ocrText! : pending.selectedText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !base.isEmpty else { return }
                let span = ClozeSpan(clozeIndex: 1, location: 0, length: (base as NSString).length, answerText: base)
                let (ex, _) = session.commitSelectionAsExcerpt(
                    selection: pending,
                    colorIndex: store.activeColorIndex,
                    autoAddNode: !store.isDocumentReaderVisible,
                    insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                    clozeSpans: [span],
                    store: store
                )
                guard store.database.getExcerpt(id: ex.id) != nil else { return }
                _ = try? ClozeMarkupEngine.applyCloze(excerptID: ex.id, substring: base, clozeIndex: 1, database: store.database)
                if store.isDocumentReaderVisible {
                    store.reloadActiveDocumentContents()
                } else if let ss = store.activeStudySet {
                    store.reloadActiveStudySetContents(for: ss)
                }
                clearAllWindowPDFSelections()
                store.showToast(store.isDocumentReaderVisible ? "已保存文档重点标记" : "已创建重点挖空卡片 {{c1::…}}")
            }
            return
        }
        if let (pdfView, docID, pageIdx, text, rects) = resolveDirectPDFViewSelection(in: store) {
            let span = ClozeSpan(clozeIndex: 1, location: 0, length: (text as NSString).length, answerText: text)
            let (ex, node) = store.createExcerpt(
                documentID: docID,
                pageIndex: pageIdx,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: store.activeColorIndex,
                clozeSpans: [span],
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard store.database.getExcerpt(id: ex.id) != nil else { return }
            session.recordExcerptCreation(excerpt: ex, node: node)
            _ = try? ClozeMarkupEngine.applyCloze(excerptID: ex.id, substring: text, clozeIndex: 1, database: store.database)
            if store.isDocumentReaderVisible {
                store.reloadActiveDocumentContents()
            } else if let ss = store.activeStudySet {
                store.reloadActiveStudySetContents(for: ss)
            }
            pdfView.clearSelection()
            clearAllWindowPDFSelections()
            store.showToast(store.isDocumentReaderVisible ? "已保存文档重点标记" : "已创建重点挖空卡片 {{c1::…}}")
            return
        }

        // A document shortcut must never act on a stale study selection.
        guard !store.isDocumentReaderVisible else { return }
        // MindMap / Outline selected-node fallback.
        let visibleIDSet = Set(store.visibleMindMapNodes.map(\.id))
        let candidateIDs: [String] = {
            let orderedSelected = store.nodes.map(\.id).filter { store.selectedNodeIDs.contains($0) && visibleIDSet.contains($0) }
            if !orderedSelected.isEmpty { return orderedSelected }
            if let fid = store.focusedNodeID, store.nodes.contains(where: { $0.id == fid }) { return [fid] }
            return []
        }()
        guard !candidateIDs.isEmpty else { return }

        MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为重点挖空")
        var didMutateAny = false
        for nid in candidateIDs {
            guard let node = store.nodes.first(where: { $0.id == nid }) else { continue }
            if let exID = node.excerptID,
               let ex = store.database.getExcerpt(id: exID),
               !ex.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let hadCloze = ex.text.contains("{{") || !ex.clozeSpans.isEmpty
                _ = try? ClozeMarkupEngine.applyCloze(excerptID: exID, database: store.database)
                if !hadCloze || !node.bodyText.contains("{{") {
                    didMutateAny = true
                }
            } else {
                let rawText = !node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? node.bodyText
                    : node.title
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if MarginWorkspaceStore.blockedClozeRanges(in: rawText).isEmpty {
                    store.addClozeToNodeOrExcerpt(nodeID: nid, selectedSubstring: trimmed)
                    didMutateAny = true
                }
            }
        }
        if let ss = store.activeStudySet {
            store.reloadActiveStudySetContents(for: ss)
        }
        store.layoutRefreshTrigger = UUID()
        store.showToast(didMutateAny ? "已设为重点挖空 {{c1::…}}" : "当前卡片已包含重点挖空标记")
    }

    // MARK: - Pane-Aware Responder & Selection Resolution Helpers

    @MainActor
    private static func candidateWindows() -> [NSWindow] {
        var result: [NSWindow] = []
        if let key = NSApplication.shared.keyWindow { result.append(key) }
        if let main = NSApplication.shared.mainWindow, !result.contains(where: { $0 === main }) {
            result.append(main)
        }
        for win in NSApplication.shared.windows where win.isVisible && !result.contains(where: { $0 === win }) {
            result.append(win)
        }
        return result
    }

    @MainActor
    static func clearAllWindowPDFSelections() {
        clearOtherWindowPDFSelections(excluding: nil)
    }

    @MainActor
    static func clearOtherWindowPDFSelections(excluding activePDFView: PDFView?) {
        func clearIn(_ view: NSView) {
            if let pdf = view as? PDFView {
                if pdf !== activePDFView {
                    pdf.clearSelection()
                }
                return
            }
            for sub in view.subviews {
                clearIn(sub)
            }
        }
        for win in candidateWindows() {
            if let root = win.contentView {
                clearIn(root)
            }
        }
    }

    @MainActor
    static func clearOtherWindowSelectableTextViews(excluding activeTextView: NSTextView?) {
        func clearIn(_ view: NSView) {
            if let tv = view as? MarginReaderSelectableTextView {
                if tv !== activeTextView && tv.selectedRange().length > 0 {
                    tv.setSelectedRange(NSRange(location: 0, length: 0))
                    tv.onCommitExcerptClearSelection?()
                }
                return
            }
            for sub in view.subviews {
                clearIn(sub)
            }
        }
        for win in candidateWindows() {
            if let root = win.contentView {
                clearIn(root)
            }
        }
    }

    @MainActor
    static func isEditableResponderActive() -> Bool {
        // A background search field must not suppress the foreground reader command.
        for win in candidateWindows().prefix(1) {
            if let tv = win.firstResponder as? NSTextView {
                return tv.isEditable
            }
            if let tf = win.firstResponder as? NSTextField {
                return tf.isEditable
            }
        }
        return false
    }

    @MainActor
    private static func resolvePaneOverlayTargetDocument(from view: NSView) -> MarginDocument? {
        func findOverlay(in root: NSView) -> ReaderInteractiveOverlayNSView? {
            if let ov = root as? ReaderInteractiveOverlayNSView { return ov }
            for sub in root.subviews {
                if let found = findOverlay(in: sub) { return found }
            }
            return nil
        }
        var cur: NSView? = view
        while let candidate = cur {
            if candidate is NSSplitView || NSStringFromClass(type(of: candidate)).contains("SplitView") {
                break
            }
            if let ov = findOverlay(in: candidate), let doc = ov.targetDocument {
                return doc
            }
            cur = candidate.superview
        }
        return nil
    }

    @MainActor
    private static func resolveSelectedNonEditableTextView(in store: MarginWorkspaceStore) -> (NSTextView, String, Int)? {
        for win in candidateWindows().prefix(1) {
            // Reader sheets carry their own document/page identity. An unrelated
            // noneditable inspector or a background window cannot supply an excerpt.
            guard let textView = win.firstResponder as? MarginReaderSelectableTextView,
                  !textView.isEditable, !textView.isHiddenOrHasHiddenAncestor,
                  textView.selectedRange().length > 0,
                  !textView.readerDocumentID.isEmpty,
                  textView.readerPageIndex >= 0 else { continue }
            let documentID = textView.readerDocumentID
            guard let document = store.mountedDocuments.first(where: { $0.id == documentID })
                    ?? store.documents.first(where: { $0.id == documentID }),
                  !document.isTrashed else { return nil }
            return (textView, documentID, textView.readerPageIndex)
        }
        return nil
    }

    @MainActor
    private static func resolveFocusedResponderPDFViewSelection(in store: MarginWorkspaceStore) -> (PDFView, String, Int, String, [CodableRect])? {
        for win in candidateWindows().prefix(1) {
            guard let responderView = win.firstResponder as? NSView else { continue }
            var cur: NSView? = responderView
            var owningPDFView: PDFView? = nil
            while let v = cur {
                if let pdf = v as? PDFView {
                    owningPDFView = pdf
                    break
                }
                cur = v.superview
            }
            guard let pdfView = owningPDFView else { continue }
            guard pdfView.hasVisibleCurrentSelection else {
                if pdfView.currentSelection != nil {
                    pdfView.clearSelection()
                }
                continue
            }
            guard let sel = pdfView.currentSelection,
                  let pdfDoc = pdfView.document,
                  let firstPage = pdfView.firstVisibleSelectedPage ?? sel.pages.first,
                  firstPage.document === pdfDoc,
                  let pageContent = ReaderPDFSelectionContent.content(of: sel, on: firstPage) else { continue }
            let pageIdx = pdfDoc.index(for: firstPage)
            guard pageIdx != NSNotFound, pageIdx >= 0, pageIdx < pdfDoc.pageCount else { continue }
            let raw = pageContent.text
            let rects = pageContent.rects
            let resolvedDocID: String? = {
                if let paneDoc = resolvePaneOverlayTargetDocument(from: pdfView) {
                    return paneDoc.id
                }
                if let urlPath = pdfDoc.documentURL?.standardizedFileURL.path {
                    if let secID = store.secondaryReferenceDocumentID,
                       let secDoc = store.documents.first(where: { $0.id == secID }),
                       URL(fileURLWithPath: secDoc.filePath).standardizedFileURL.path == urlPath {
                        return secDoc.id
                    }
                    if let matched = store.mountedDocuments.first(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == urlPath })
                        ?? store.documents.first(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == urlPath }) {
                        return matched.id
                    }
                }
                return store.activeDocument?.id
            }()
            if let docID = resolvedDocID {
                return (pdfView, docID, pageIdx, raw, rects)
            }
        }
        return nil
    }

    @MainActor
    private static func resolveDirectPDFViewSelection(in store: MarginWorkspaceStore) -> (PDFView, String, Int, String, [CodableRect])? {
        func collectPDFViews(in view: NSView, into list: inout [PDFView]) {
            if let pdf = view as? PDFView {
                list.append(pdf)
                return
            }
            for sub in view.subviews {
                collectPDFViews(in: sub, into: &list)
            }
        }
        for win in candidateWindows().prefix(1) {
            guard let root = win.contentView else { continue }
            var pdfViews: [PDFView] = []
            collectPDFViews(in: root, into: &pdfViews)

            let responderView = win.firstResponder as? NSView
            // If focus is explicitly inside a non-PDF selectable reader sheet (EPUB/Markdown) with empty selection, never steal stale PDF selection from the opposite pane.
            if responderView is MarginReaderSelectableTextView {
                continue
            }
            // If focus is explicitly inside one specific PDFView pane, inspect ONLY that focused PDFView so an empty selection in the focused pane never silently excerpts stale text from the unfocused pane.
            let focusedPDFView = pdfViews.first { pdf in
                responderView.map { $0 === pdf || $0.isDescendant(of: pdf) } ?? false
            }
            let candidatesToInspect = focusedPDFView.map { [$0] } ?? pdfViews

            for pdfView in candidatesToInspect {
                guard pdfView.hasVisibleCurrentSelection else {
                    if pdfView.currentSelection != nil {
                        pdfView.clearSelection()
                    }
                    continue
                }
                guard let sel = pdfView.currentSelection,
                      let pdfDoc = pdfView.document,
                      let firstPage = pdfView.firstVisibleSelectedPage ?? sel.pages.first,
                      firstPage.document === pdfDoc,
                      let pageContent = ReaderPDFSelectionContent.content(of: sel, on: firstPage) else { continue }
                let pageIdx = pdfDoc.index(for: firstPage)
                guard pageIdx != NSNotFound, pageIdx >= 0, pageIdx < pdfDoc.pageCount else { continue }
                let raw = pageContent.text
                let rects = pageContent.rects

                let resolvedDocID: String? = {
                    if let paneDoc = resolvePaneOverlayTargetDocument(from: pdfView) {
                        return paneDoc.id
                    }
                    if let urlPath = pdfDoc.documentURL?.standardizedFileURL.path {
                        if let secID = store.secondaryReferenceDocumentID,
                           let secDoc = store.documents.first(where: { $0.id == secID }),
                           URL(fileURLWithPath: secDoc.filePath).standardizedFileURL.path == urlPath {
                            return secDoc.id
                        }
                        if let matched = store.mountedDocuments.first(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == urlPath })
                            ?? store.documents.first(where: { URL(fileURLWithPath: $0.filePath).standardizedFileURL.path == urlPath }) {
                            return matched.id
                        }
                    }
                    return store.activeDocument?.id
                }()

                if let docID = resolvedDocID {
                    return (pdfView, docID, pageIdx, raw, rects)
                }
            }
        }
        return nil
    }
}

// MARK: - Unified M1 + M2 Annotated Reader Workbench View

public struct ReaderAnnotationWorkbenchView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public var includeSideDrawer: Bool

    public init(store: MarginWorkspaceStore, includeSideDrawer: Bool = false) {
        self.store = store
        self.includeSideDrawer = includeSideDrawer
        ReaderAnnotationsBootstrap.installAll()
    }

    public var body: some View {
        HStack(spacing: 0) {
            if includeSideDrawer && store.isLeftDrawerOpen {
                ReaderSideDrawerView(store: store)
                Rectangle()
                    .fill(store.palette.divider.color)
                    .frame(width: MarginTokens.hairlineWidth)
            }

            ReaderCoreSplitView(store: store)
        }
        .onAppear {
            ReaderAnnotationsBootstrap.installAll()
        }
        .onReceive(store.$uiPresentationRequest) { request in
            guard let request, request.surface == .readerPenBox else { return }
            // Published emits before storage changes; handle the queued request on the next actor turn.
            Task { @MainActor in
                guard store.uiPresentationRequest?.id == request.id,
                      handlePenBoxPresentationRequest(request) else { return }
                if store.uiPresentationRequest?.id == request.id {
                    store.uiPresentationRequest = nil
                }
            }
        }
    }

    @MainActor
    private func handlePenBoxPresentationRequest(_ request: MarginUIPresentationRequest) -> Bool {
        guard request.surface == .readerPenBox,
              let document = store.activeDocument,
              !document.isTrashed else { return false }
        if let documentID = request.documentID, documentID != document.id { return false }

        switch store.activeRoute {
        case .documentReader(let documentID):
            guard documentID == document.id, request.studySetID == nil else { return false }
        case .studySet(let studySetID):
            guard let study = store.activeStudySet,
                  study.id == studySetID,
                  !study.isTrashed,
                  study.documentIDs.contains(document.id),
                  request.studySetID == nil || request.studySetID == studySetID,
                  study.viewMode == .docOnly || study.viewMode == .splitDocAndMindMap
                    || study.viewMode == .splitDocAndOutline else { return false }
        case .library, .reviewDeck:
            return false
        }

        ReaderAnnotationSessionController.shared.setPenBoxVisible(request.isPresented, in: store)
        return true
    }
}

public extension View {
    func marginReaderAnnotations(
        store: MarginWorkspaceStore,
        showsFloatingToolbar: Bool = true
    ) -> some View {
        ReaderAnnotationOverlayContainer(store: store, showsFloatingToolbar: showsFloatingToolbar) {
            self
        }
    }
}

// MARK: - Automatic M1 <-> M2 & Facade Bridge Registration

public enum ReaderAnnotationsBootstrap {
    @MainActor private static var didInstallTestDriveObserver = false

    @MainActor
    public static func registerSideDrawer() {
        ReaderEngineBridgeRegistry.shared.makeSideDrawerView = { store in
            AnyView(ReaderSideDrawerView(store: store))
        }
    }

    /// Wires M2's 120Hz Annotation Overlay, 16-Color Floating Excerpt Bar, Annotation Mode Capsule,
    /// and 4-Tab Side Drawer directly into M1's `ReaderCoreOverlayRegistry` and `ReaderEngineBridgeRegistry`.
    @MainActor
    public static func installAll() {
        registerSideDrawer()

        ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay = { store, doc, pdfView in
            AnyView(
                ReaderPDFAnnotationSlotOverlayView(
                    store: store,
                    session: .shared,
                    explicitPDFView: pdfView,
                    targetDocument: doc
                )
            )
        }

        ReaderCoreOverlayRegistry.shared.makeFloatingAnnotationToolbar = { store, _ in
            AnyView(
                AnnotationToolbarCapsule(
                    store: store,
                    session: .shared
                )
            )
        }

        if !didInstallTestDriveObserver,
           ProcessInfo.processInfo.environment["AEXUS_ENABLE_UI_TEST_DRIVE"] == "1" {
            didInstallTestDriveObserver = true
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.aexus.marginreader.uiTestDrive"),
                object: nil,
                queue: .main
            ) { note in
                let cmd = (note.object as? String) ?? ""
                Task { @MainActor in
                    let store = MarginWorkspaceStore.shared
                    switch cmd {
                    case "library.documents":
                        store.closeStudySet()
                        store.showingTrash = false
                        store.workspaceMode = .documents
                        store.libraryViewStyle = .grid
                    case "library.documents.list":
                        store.closeStudySet()
                        store.showingTrash = false
                        store.workspaceMode = .documents
                        store.libraryViewStyle = .list
                    case "library.mindmap":
                        store.closeStudySet()
                        store.showingTrash = false
                        store.workspaceMode = .studySets
                        store.libraryViewStyle = .grid
                    case "library.review":
                        store.closeStudySet()
                        store.showingTrash = false
                        store.workspaceMode = .review
                    case "library.trash":
                        store.closeStudySet()
                        store.showingTrash = true
                    case "reader.clean":
                        ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = false
                        store.readerToolMode = .selectText
                        store.isLeftDrawerOpen = false
                    case "reader.penbox.open":
                        UserDefaults.standard.set("top", forKey: "mn4.readerPenBoxDockEdge")
                        ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
                    case "reader.penbox.close":
                        ReaderAnnotationSessionController.shared.setPenBoxVisible(false, in: store)
                    case "reader.penbox.top":
                        UserDefaults.standard.set("top", forKey: "mn4.readerPenBoxDockEdge")
                        ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
                        store.readerToolMode = .pen
                    case "reader.penbox.side":
                        UserDefaults.standard.set("trailing", forKey: "mn4.readerPenBoxDockEdge")
                        ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
                        store.readerToolMode = .highlighter
                    case "reader.extend.right":
                        ReaderAnnotationSessionController.shared.activeMarginExpansion = .rightNoteMargin
                    case "reader.extend.bilateral":
                        ReaderAnnotationSessionController.shared.activeMarginExpansion = .wideBilateralMargin
                    case "reader.extend.none":
                        ReaderAnnotationSessionController.shared.activeMarginExpansion = .none
                    case "reader.drawer.toc":
                        store.activeDrawerTab = .toc
                        store.isLeftDrawerOpen = true
                    case "reader.drawer.thumbnails":
                        store.activeDrawerTab = .thumbnails
                        store.isLeftDrawerOpen = true
                    case "reader.drawer.bookmarks":
                        store.activeDrawerTab = .bookmarks
                        store.isLeftDrawerOpen = true
                    case "reader.drawer.annotations":
                        store.activeDrawerTab = .annotations
                        store.isLeftDrawerOpen = true
                    case "reader.drawer.excerpts":
                        store.activeDrawerTab = .excerpts
                        store.isLeftDrawerOpen = true
                    case "reader.drawer.close":
                        store.isLeftDrawerOpen = false
                    default:
                        break
                    }
                }
            }
        }
    }
}
