import SwiftUI
import AppKit
import Combine
import PDFKit
import MarginCore

/// Shared with ReaderCoreController so native gestures, controls and CLI use one catalog range.
enum ReaderZoomLimits {
    static var range: ClosedRange<Double> {
        let definition = try? MarginPreferenceCatalog.definition(for: "reader.zoom")
        return (definition?.minimum ?? 0.25)...(definition?.maximum ?? 5.0)
    }

    static func clamp(_ value: Double) -> Double {
        let limits = range
        return min(limits.upperBound, max(limits.lowerBound, value.isFinite ? value : 1.0))
    }
}

/// Native bounds are supplied by the live SwiftUI row, including window resizing.
private struct ReaderProgressRailNativeRegionMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = PassiveRegionView(frame: .zero)
        identify(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        identify(nsView)
    }

    private func identify(_ view: NSView) {
        view.identifier = NSUserInterfaceItemIdentifier("reader.progressRail")
        view.setAccessibilityIdentifier("reader.progressRail")
        view.setAccessibilityElement(false)
    }

    private final class PassiveRegionView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Primary 1:1 MarginNote Multi-Format Reader Core Split View (`ReaderCoreSplitView`)

public struct ReaderCoreSplitView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var annotationSession = ReaderAnnotationSessionController.shared
    @StateObject private var controller = ReaderCoreController()
    @FocusState private var isFindFieldFocused: Bool
    @State private var isCornerCapsuleHovered: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("mn4.readerPenBoxDockEdge") private var savedReaderPenBoxDockEdge: String = "top"

    private var readerPenBoxDockEdge: String {
        ReaderSnapshotRenderingContext.penBoxDockOverride?.rawValue ?? savedReaderPenBoxDockEdge
    }

    private struct PageJumpSnapshotContext {
        let document: MarginDocument
        let secondary: Bool
    }

    private let pageJumpSnapshot: PageJumpSnapshotContext?

    public init(store: MarginWorkspaceStore) {
        self.store = store
        self.pageJumpSnapshot = nil
        if ReaderCoreOverlayRegistry.shared.makeFloatingAnnotationToolbar == nil
            || ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay == nil {
            ReaderAnnotationsBootstrap.installAll()
        }
        if ReaderEngineBridgeRegistry.shared.makeMainReaderView == nil {
            ReaderEngineBridgeRegistry.shared.makeMainReaderView = { s in
                AnyView(ReaderAnnotationWorkbenchView(store: s, includeSideDrawer: false))
            }
        }
    }

    @MainActor
    private init(store: MarginWorkspaceStore, pageJumpSnapshot: PageJumpSnapshotContext) {
        self.store = store
        self.pageJumpSnapshot = pageJumpSnapshot
        let localController = ReaderCoreController()
        let totalPages = max(1, pageJumpSnapshot.document.pageCount)
        let currentPage = pageJumpSnapshot.secondary
            ? pageJumpSnapshot.document.currentPage : store.activePageIndex
        let currentOneBased = min(totalPages - 1, max(0, currentPage)) + 1
        if pageJumpSnapshot.secondary {
            localController.secondaryPageJumpInputText = "\(currentOneBased)"
        } else {
            localController.pageJumpInputText = "\(currentOneBased)"
        }
        self._controller = StateObject(wrappedValue: localController)
    }

    /// Mounts the live page-jump content with an isolated controller.
    /// Secondary snapshots require the configured, real secondary document.
    @MainActor
    public static func snapshotPageJumpView(
        store: MarginWorkspaceStore,
        secondary: Bool
    ) -> AnyView? {
        guard let primary = store.activeDocument, !primary.isTrashed else { return nil }
        let document: MarginDocument
        if secondary {
            guard let reference = resolvedSecondaryDocument(in: store),
                  reference.id != primary.id, !reference.isTrashed else { return nil }
            document = reference
        } else {
            document = primary
        }
        return AnyView(Self(
            store: store,
            pageJumpSnapshot: PageJumpSnapshotContext(document: document, secondary: secondary)
        ))
    }

    @MainActor
    private static func resolvedSecondaryDocument(in store: MarginWorkspaceStore) -> MarginDocument? {
        guard let secID = store.secondaryReferenceDocumentID else { return nil }
        return store.mountedDocuments.first(where: { $0.id == secID })
            ?? store.documents.first(where: { $0.id == secID && !$0.isTrashed })
    }

    private var secondaryDocument: MarginDocument? {
        Self.resolvedSecondaryDocument(in: store)
    }

    @ViewBuilder
    public var body: some View {
        if let snapshot = pageJumpSnapshot {
            pageJumpPopoverContent(
                for: snapshot.document,
                secondary: snapshot.secondary,
                palette: store.palette
            )
        } else {
            liveReaderContent
        }
    }

    @ViewBuilder
    private var liveReaderContent: some View {
        let palette = store.palette

        VStack(spacing: 0) {
            if let primaryDoc = store.activeDocument {
                // 1. Collapsible In-Document Search Strip (`⌘F`) — zero permanent sub-toolbar under DocumentTabStripView!
                if primaryDoc.format != .media && controller.isFindBarVisible && !store.isReaderImmersive {
                    inDocumentFindStrip(palette: palette)
                }

                // 2. Primary Reader Pane (+ Optional Secondary Reference Split Document Pane)
                ZStack(alignment: .bottom) {
                    if let secDoc = secondaryDocument, secDoc.id != primaryDoc.id {
                        HSplitView {
                            primaryDocumentPane(document: primaryDoc, palette: palette)
                            singleDocumentHostPane(document: secDoc, isPrimary: false)
                                .id(secDoc.id)
                                .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
                                .overlay(alignment: .topTrailing) {
                                    if !store.isReaderImmersive {
                                        MN4HeadlessCompactHUDHost(palette: palette) {
                                            referenceDocumentHeader(document: secDoc, palette: palette)
                                        }
                                        .padding(8)
                                    }
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    if secDoc.format != .media && !store.isReaderImmersive {
                                        MN4HeadlessCompactHUDHost(palette: palette) {
                                            mn4SecondaryCornerPageMicroCapsule(for: secDoc, palette: palette)
                                                .padding(3)
                                        }
                                        .padding(.trailing, MarginTokens.Spacing.md)
                                        .padding(.bottom, MarginTokens.Spacing.sm)
                                    }
                                }
                        }
                    } else {
                        // A single reader has no NSSplitView inset or divider. The paper
                        // starts at the exact same origin as its sibling mind-map pane.
                        primaryDocumentPane(document: primaryDoc, palette: palette)
                    }

                    // 3. Floating Selection Excerpt Bar (fallback when custom M4 overlay is not intercepting)
                    if !store.isReaderImmersive
                        && !controller.activeSelectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay == nil {
                        FloatingTextExcerptBar(
                            store: store,
                            documentID: primaryDoc.id,
                            pageIndex: controller.activeSelectionPageIndex,
                            selectedText: controller.activeSelectedText,
                            onCreateExcerpt: { colorIdx, asCloze in
                                let clean = controller.activeSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !clean.isEmpty else { return }
                                let spans: [ClozeSpan] = asCloze
                                    ? [ClozeSpan(clozeIndex: 1, location: 0, length: (clean as NSString).length, answerText: clean)]
                                    : []
                                _ = store.createExcerpt(
                                    documentID: primaryDoc.id,
                                    pageIndex: controller.activeSelectionPageIndex,
                                    kind: .text,
                                    text: clean,
                                    rects: controller.activeSelectionPDFRects,
                                    colorIndex: colorIdx,
                                    clozeSpans: spans,
                                    autoAddNode: store.isDocumentReaderVisible ? false : nil
                                )
                                controller.primaryPDFView?.clearSelection()
                                controller.activeSelectedText = ""
                            },
                            onDismiss: {
                                controller.primaryPDFView?.clearSelection()
                                controller.activeSelectedText = ""
                            },
                            onSaveComment: { colorIndex, comment in
                                savePDFSelectionComment(colorIndex: colorIndex, comment: comment)
                            }
                        )
                        .padding(.bottom, 38 + readerProgressHeight)
                    }

                    // 4. Active Pencil/Box Tool Capsule (full-pane overlay so top/left/right/bottom docking aligns 1:1 with MN4)
                    let bottomToolClearance = MarginTokens.readerPageHUDHeight + MarginTokens.Spacing.sm + MarginTokens.Spacing.md + readerProgressHeight
                    if primaryDoc.format != .media,
                       let customBar = ReaderCoreOverlayRegistry.shared.makeFloatingAnnotationToolbar, showsReaderToolPalette {
                        customBar(store, primaryDoc)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.top, store.isReaderImmersive && readerPenBoxDockEdge == "top" ? 4 : 0)
                            .padding(.bottom, readerPenBoxDockEdge == "bottom"
                                ? (store.isReaderImmersive ? 8 : MarginTokens.readerPageHUDHeight + MarginTokens.Spacing.sm + readerProgressHeight)
                                : 0)
                    } else if primaryDoc.format != .media && showsReaderToolPalette
                        && controller.showFloatingToolCapsule && store.readerToolMode != .selectText {
                        builtInFloatingToolCapsule(for: primaryDoc, palette: palette)
                            .padding(.bottom, bottomToolClearance)
                    }

                }
            } else {
                emptyReaderPlaceholder(palette: palette)
            }
        }
        .background(palette.readerBackdrop.color)
        // Reader keyboard shortcuts (`⌘F`, `⌘G`, `⌘+`, `⌘-`, `⌘0`, `⌘[`, `⌘]`, `⌘E`)
        .background(
            Group {
                Button("") {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        if store.isReaderImmersive {
                            store.isReaderImmersive = false
                            controller.isFindBarVisible = true
                        } else {
                            controller.isFindBarVisible.toggle()
                        }
                        if controller.isFindBarVisible {
                            isFindFieldFocused = true
                        } else {
                            controller.clearFind()
                        }
                    }
                }
                .keyboardShortcut("f", modifiers: [.command])

                Button("") {
                    controller.zoomIn(store: store)
                }
                .keyboardShortcut("+", modifiers: [.command])

                Button("") {
                    controller.zoomOut(store: store)
                }
                .keyboardShortcut("-", modifiers: [.command])

                Button("") {
                    controller.zoomActualSize(store: store)
                }
                .keyboardShortcut("9", modifiers: [.command])

                Button("") {
                    controller.navigateBack(in: store)
                }
                .keyboardShortcut("[", modifiers: [.command])

                Button("") {
                    controller.navigateForward(in: store)
                }
                .keyboardShortcut("]", modifiers: [.command])

                Button("") {
                    if controller.isFindBarVisible {
                        controller.findNext(in: store)
                    } else if let doc = store.activeDocument {
                        store.isReaderImmersive = false
                        controller.pageJumpInputText = "\(store.activePageIndex + 1)"
                        controller.isPageJumpPopoverPresented = true
                        _ = doc
                    }
                }
                .keyboardShortcut("g", modifiers: [.command])

                Button("") {
                    if controller.isFindBarVisible {
                        controller.findPrevious(in: store)
                    }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Button("") {
                    controller.setMarginExpansion(.rightNoteMargin, in: store)
                }
                .keyboardShortcut("e", modifiers: [.control, .shift])

                Button("") {
                    controller.setMarginExpansion(.none, in: store)
                }
                .keyboardShortcut("r", modifiers: [.control, .shift])

                if ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay == nil {
                    Button("") {
                        quickExcerptCurrentSelection()
                    }
                    .keyboardShortcut("e", modifiers: [.command])
                }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
        )
        .onAppear {
            if ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay == nil {
                ReaderAnnotationsBootstrap.installAll()
            }
            syncFindBridgeCallbacks()
            syncPrimaryMarginExpansion()
            controller.refreshPrimaryTOC(in: store)
            // Replay recent `latestPulseJump` when switching from MindMapOnly / OutlineOnly / ReviewMode back into Split!
            if let jump = store.latestPulseJump,
               !controller.hasConsumedPulse(jump.id),
               abs(jump.timestamp.timeIntervalSinceNow) < 5.0 {
                controller.pendingPulseJump = jump
                controller.handlePulseJump(jump, in: store)
            }
        }
        .onDisappear {
            let bridge = ReaderEngineBridgeRegistry.shared
            if bridge.findController === controller {
                bridge.isFindBarPresented = false
                bridge.showFindHandler = nil
                bridge.showPageJumpHandler = nil
                store.readerViewportNavigationHandler = nil
                bridge.findNextHandler = nil
                bridge.findPreviousHandler = nil
                bridge.findController = nil
            }
            controller.clearFind()
            controller.pendingPulseJump = nil
            controller.clearActiveSelection()
            controller.revealedRecallExcerptIDs.removeAll()
            controller.primaryPDFView?.clearSelection()
            controller.secondaryPDFView?.clearSelection()
        }
        .onChange(of: controller.isFindBarVisible) { _, visible in
            syncFindBridgeCallbacks()
            if visible {
                let trimmed = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    controller.performFind(query: trimmed, in: store)
                }
            } else {
                controller.clearFind()
            }
        }
        .onChange(of: store.activeDocument?.id) { oldID, newID in
            isCornerCapsuleHovered = false
            syncPrimaryMarginExpansion()
            controller.currentTOC = []
            controller.refreshPrimaryTOC(in: store)
            controller.isPageJumpPopoverPresented = false
            if let oldID, ReaderAnnotationSessionController.shared.pendingSelection?.documentID == oldID {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
            syncFindBridgeCallbacks()
            controller.clearActiveSelection()
            controller.primaryPDFView?.clearSelection()
            let trimmedFind = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            controller.clearFind()
            if let documentID = newID, controller.isFindBarVisible && !trimmedFind.isEmpty {
                let filePath = store.activeDocument?.filePath
                DispatchQueue.main.async { [weak controller, weak store] in
                    guard let controller, let store,
                          ReaderEngineBridgeRegistry.shared.findController === controller,
                          store.activeDocument?.id == documentID,
                          store.activeDocument?.filePath == filePath,
                          controller.isFindBarVisible,
                          controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedFind else { return }
                    controller.performFind(query: trimmedFind, in: store, navigateToFirstMatch: false)
                }
            }
        }
        .onChange(of: store.secondaryReferenceDocumentID) { oldSecID, newSecID in
            controller.isSecondaryPageJumpPopoverPresented = false
            controller.secondaryPDFView?.clearSelection()
            ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
            if let oldSecID,
               oldSecID != newSecID,
               oldSecID != store.activeDocument?.id,
               ReaderAnnotationSessionController.shared.pendingSelection?.documentID == oldSecID {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            } else if newSecID == nil,
                      let pendingDocID = ReaderAnnotationSessionController.shared.pendingSelection?.documentID,
                      pendingDocID != store.activeDocument?.id {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
            }
        }
        .onChange(of: store.readerToolMode) { _, newMode in
            if newMode != .selectText {
                ReaderAnnotationSessionController.shared.pendingSelection = nil
                controller.clearActiveSelection()
                controller.primaryPDFView?.clearSelection()
                controller.secondaryPDFView?.clearSelection()
                ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
            }
        }
        .onChange(of: store.latestPulseJump) { _, jump in
            guard let jump else { return }
            controller.handlePulseJump(jump, in: store)
        }
        .onReceive(store.libraryMetadataUpdates) { _ in
            controller.refreshPrimaryTOC(in: store)
        }
        .onChange(of: store.theme) { _, newTheme in
            AsyncPDFTileCache.shared.purgeIfThemeChanged(newTheme)
        }
        .onChange(of: store.readerZoomScale) { _, newZoom in
            handleStoreZoomChange(newZoom)
        }
        .onChange(of: annotationSession.activeMarginExpansion) { _, newExpansion in
            // A document switch can supersede an older compatibility publication in
            // the same SwiftUI update. Only the currently active value may be routed.
            guard newExpansion == annotationSession.activeMarginExpansion,
                  let doc = store.activeDocument else { return }
            annotationSession.setMarginExpansion(newExpansion, documentID: doc.id)
            if controller.marginExpansion != newExpansion {
                controller.marginExpansion = newExpansion
                controller.applySmartCropAndMargins(for: doc, in: store)
            }
        }
        .onChange(of: annotationSession.marginExpansionsByDocument) { _, _ in
            syncPrimaryMarginExpansion()
        }
    }

    private func syncPrimaryMarginExpansion() {
        let expansion = store.activeDocument.map { annotationSession.marginExpansion(for: $0.id) } ?? .none
        if controller.marginExpansion != expansion { controller.marginExpansion = expansion }
        if annotationSession.activeMarginExpansion != expansion { annotationSession.activeMarginExpansion = expansion }
    }

    private func handleStoreZoomChange(_ newZoom: Double) {
        let clamped = ReaderZoomLimits.clamp(newZoom)
        if let pdfView = controller.primaryPDFView as? MarginInteractivePDFView,
           store.activeDocument?.format == .pdf {
            if abs(Double(pdfView.scaleFactor) - clamped) > 0.008 {
                pdfView.applyAnchoredZoom(CGFloat(clamped), at: CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY))
            }
            pdfView.syncPrimaryProgressAndTelemetry(force: false, updateProgress: false)
        } else if let current = MarginLiveTelemetryBridge.shared.currentPublishedViewport(),
                  current.documentID == store.activeDocument?.id {
            MarginLiveTelemetryBridge.shared.updateViewport(LiveViewportTelemetry(
                documentID: current.documentID,
                format: current.format,
                pageIndex: current.pageIndex,
                pageCount: current.pageCount,
                chapterIndex: current.chapterIndex,
                chapterTitle: current.chapterTitle,
                scrollY: current.scrollY,
                scrollableHeight: current.scrollableHeight,
                viewportHeight: current.viewportHeight,
                scrollFraction: current.scrollFraction,
                visibleTextPreview: current.visibleTextPreview,
                isAtCover: current.isAtCover,
                canScrollUp: current.canScrollUp,
                canScrollDown: current.canScrollDown,
                zoomScale: clamped,
                displayMode: store.readerDisplayMode.rawValue,
                source: current.source
            ))
        }
    }

    private var showsReaderProgress: Bool {
        store.readerShowsProgress && !store.isReaderImmersive
    }

    private var readerProgressHeight: CGFloat { showsReaderProgress ? MarginTokens.readerFloatingProgressClearance : 0 }

    private var showsReaderToolPalette: Bool {
        if !store.isReaderImmersive { return true }
        return annotationSession.isPenBoxPinnedVisible
            || [.pen, .highlighter, .eraser, .shapeRect, .shapeArrow].contains(store.readerToolMode)
    }

    private var immersiveTopPenBoxClearance: CGFloat {
        guard store.isReaderImmersive,
              store.activeDocument?.format != .media,
              showsReaderToolPalette,
              readerPenBoxDockEdge == "top" else { return 0 }
        return MarginTokens.floatingToolCapsuleHeight + 20
    }

    private func primaryDocumentPane(document: MarginDocument, palette: MarginThemePalette) -> some View {
        VStack(spacing: 0) {
            singleDocumentHostPane(document: document, isPrimary: true)
                .id(document.id)
                .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, immersiveTopPenBoxClearance)
                .overlay(alignment: .bottomTrailing) {
                    if document.format != .media && !store.isReaderImmersive && !showsReaderProgress {
                        MN4HeadlessCompactHUDHost(palette: palette) {
                            mn4CornerPageMicroCapsule(for: document, palette: palette)
                                .padding(3)
                        }
                        .padding(.trailing, MarginTokens.Spacing.md)
                        .padding(.bottom, MarginTokens.Spacing.sm)
                    }
                }
                .overlay(alignment: .trailing) {
                    if document.format != .media && store.isReaderImmersive && store.readerShowsProgress {
                        ReaderImmersivePageLocator(store: store, controller: controller, document: document)
                            .id(document.id)
                            .frame(width: 30)
                            .padding(.trailing, 5)
                    }
                }

            if document.format != .media && showsReaderProgress {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(palette.divider.color.opacity(0.6))
                        .frame(height: MarginTokens.Stroke.hairline)
                    readerProgressStrip(for: document, palette: palette)
                        .padding(.top, 5)
                }
                .background(palette.readerBackdrop.color)
                .zIndex(2)
                .transition(.identity)
            }
        }
        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func readerProgressStrip(for document: MarginDocument, palette: MarginThemePalette) -> some View {
        ReaderProgressRailView(store: store, controller: controller, document: document) {
            pageJumpPopoverContent(for: document, secondary: false, palette: palette)
        }
        .id(document.id)
        .background {
            ReaderProgressRailNativeRegionMarker().allowsHitTesting(false)
        }
    }

    // MARK: - Single Document Format Router

    @ViewBuilder
    private func singleDocumentHostPane(document: MarginDocument, isPrimary: Bool) -> some View {
        switch document.format {
        case .media:
            MediaDocumentReaderView(store: store, document: document)
        case .pdf:
            ZStack {
                NativeHighPerformancePDFContainer(
                    store: store,
                    controller: controller,
                    document: document,
                    isPrimary: isPrimary
                )

                let _ = controller.pdfViewReadyGeneration
                if let makeOverlay = ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay {
                    makeOverlay(store, document, isPrimary ? controller.primaryPDFView : controller.secondaryPDFView)
                }

                let loadErr = isPrimary ? controller.primaryPDFLoadError : controller.secondaryPDFLoadError
                if let loadErr, loadErr.documentID == document.id {
                    pdfLoadErrorRecoveryOverlay(document: document, reason: loadErr.reason, isPrimary: isPrimary)
                }
            }

        case .epub:
            NativeEPUBRendererView(
                store: store,
                document: document,
                isPrimaryPane: isPrimary,
                searchQuery: isPrimary && controller.isFindBarVisible ? controller.findQuery : "",
                onTOCLoaded: { toc in
                    if isPrimary { controller.currentTOC = toc }
                }
            )

        case .markdown, .image:
            MarkdownAndImageReaderView(
                store: store,
                document: document,
                searchQuery: isPrimary && controller.isFindBarVisible ? controller.findQuery : "",
                onTOCLoaded: { toc in
                    if isPrimary { controller.currentTOC = toc }
                }
            )
        }
    }

    private func pdfLoadErrorRecoveryOverlay(document: MarginDocument, reason: String, isPrimary: Bool) -> some View {
        let palette = store.palette
        let fileName = URL(fileURLWithPath: document.originalFilePath ?? document.filePath).lastPathComponent
        return VStack(spacing: 12) {
            MarginMN4Icon(.studySegmentReader, size: 32, lineWidth: 1.5)
                .foregroundStyle(palette.mutedText.color)
            Text("无法加载 PDF 文档")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.primaryText.color)
            Text(fileName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(reason)
                .font(.system(size: 12))
                .foregroundStyle(palette.mutedText.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("在访达中显示") {
                    let fm = FileManager.default
                    let candidates = [document.filePath, document.originalFilePath].compactMap { $0 }
                    if let existing = candidates.first(where: { fm.fileExists(atPath: $0) }) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: existing)])
                    } else if let firstPath = candidates.first {
                        let parent = URL(fileURLWithPath: firstPath).deletingLastPathComponent()
                        NSWorkspace.shared.open(parent)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.primaryText.color)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(palette.subtleSurface.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder.color, lineWidth: 0.5))
                .mn4ReaderPointingHand()

                Button("重新加载") {
                    if isPrimary {
                        controller.primaryPDFLoadError = nil
                        controller.mountedPrimaryFilePath = nil
                        controller.primaryPDFReloadGeneration &+= 1
                    } else {
                        controller.secondaryPDFLoadError = nil
                        controller.secondaryPDFReloadGeneration &+= 1
                    }
                    controller.pdfViewReadyGeneration &+= 1
                    store.objectWillChange.send()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(palette.accent.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .mn4ReaderPointingHand()
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: 380)
        .background(palette.cardElevatedBackground.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.cardBorder.color, lineWidth: 0.5))
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        .mn4ReaderArrowCursor()
        .accessibilityIdentifier("reader.pdf.loadErrorOverlay")
    }

    // MARK: - 1:1 MarginNote 4 Translucent Corner Page & Zoom Micro-Capsule

    private func mn4CornerPageMicroCapsule(for doc: MarginDocument, palette: MarginThemePalette) -> some View {
        let totalPages = max(1, doc.pageCount)
        let currentOneBased = min(totalPages - 1, max(0, store.activePageIndex)) + 1
        let isBookmarked = doc.bookmarks.contains(store.activePageIndex)
        let expanded = isCornerCapsuleHovered || controller.isPageJumpPopoverPresented

        return HStack(spacing: MarginTokens.Spacing.xxs) {
            if expanded {
                Button {
                    controller.zoomOut(store: store)
                } label: {
                    MarginMN4Icon(.minus, size: 15.5, lineWidth: 1.58)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("缩小阅读视图 (⌘-)")

                Button {
                    controller.zoomToFitWidth(store: store)
                } label: {
                    Text("\(Int((store.readerZoomScale * 100).rounded()))%")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.xxs)
                }
                .buttonStyle(.plain)
                .help("点击自适应页宽")

                Button {
                    controller.zoomIn(store: store)
                } label: {
                    MarginMN4Icon(.plus, size: 15.5, lineWidth: 1.58)
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("放大阅读视图 (⌘+)")

                if doc.format == .pdf {
                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .top,
                        minWidth: 212,
                        sections: { [
                            MN4PopoverMenuSection(id: "crop", items: [
                                MN4PopoverMenuItem(
                                    id: "smart-crop",
                                    title: doc.smartCropEnabled ? "智能裁边已开启" : "开启智能裁边",
                                    iconKind: .cropTrim,
                                    isSelected: doc.smartCropEnabled,
                                    isToggle: true,
                                    action: { controller.toggleSmartCrop(in: store) }
                                )
                            ]),
                            MN4PopoverMenuSection(id: "margins", items: [
                                MN4PopoverMenuItem(
                                    id: "margin-none",
                                    title: "无页边留白",
                                    isSelected: controller.marginExpansion == .none,
                                    action: { controller.setMarginExpansion(.none, in: store) }
                                ),
                                MN4PopoverMenuItem(
                                    id: "margin-right",
                                    title: "右侧批注留白",
                                    isSelected: controller.marginExpansion == .rightNoteMargin,
                                    action: { controller.setMarginExpansion(.rightNoteMargin, in: store) }
                                ),
                                MN4PopoverMenuItem(
                                    id: "margin-wide",
                                    title: "双侧宽幅留白",
                                    isSelected: controller.marginExpansion == .wideBilateralMargin,
                                    action: { controller.setMarginExpansion(.wideBilateralMargin, in: store) }
                                )
                            ]),
                            MN4PopoverMenuSection(id: "dark-img", items: [
                                MN4PopoverMenuItem(
                                    id: "preserve-img",
                                    title: "暗黑模式智能保留插图原色",
                                    isSelected: store.darkModePreserveImageColors,
                                    isToggle: true,
                                    action: { store.darkModePreserveImageColors.toggle() }
                                )
                            ])
                        ] }
                    ) {
                        MarginMN4Icon(.cropTrim, size: 15.5, lineWidth: 1.58)
                            .foregroundStyle((doc.smartCropEnabled || controller.marginExpansion.isActive) ? palette.accent.color : palette.secondaryText.color)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .help("智能裁边与页边留白")
                }

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 14)
            }

            if isBookmarked {
                MarginMN4Icon(.bookmarkFilled, size: 11)
                    .foregroundStyle(palette.statusDanger.color)
                    .accessibilityLabel("已添加书签")
            }

            Button {
                controller.pageJumpInputText = "\(currentOneBased)"
                controller.isPageJumpPopoverPresented.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text("\(currentOneBased)")
                        .font(MarginTokens.Typography.microNumeric.weight(.semibold))
                        .foregroundStyle(palette.primaryText.color)
                    Text("/")
                        .foregroundStyle(palette.mutedText.color)
                    Text("\(totalPages)")
                        .foregroundStyle(palette.secondaryText.color)
                }
                .font(MarginTokens.Typography.microNumeric)
                .padding(.horizontal, MarginTokens.Spacing.xxs)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("当前第 \(currentOneBased) / \(totalPages) 页 · 点击跳转 (⌘G)")
            .popover(isPresented: $controller.isPageJumpPopoverPresented, arrowEdge: .top) {
                pageJumpPopoverContent(for: doc, secondary: false, palette: palette)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.readerPageHUDHeight)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous)
                .fill(expanded ? palette.cardElevatedBackground.color : palette.floatingBarBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: 0.75)
        )
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        .mn4ReaderArrowCursor()
        .contentShape(RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous))
        .onHover { hovering in
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                isCornerCapsuleHovered = hovering
            }
        }
        .accessibilityIdentifier("reader.pageHUD")
    }

    private func pageJumpPopoverContent(
        for doc: MarginDocument,
        secondary: Bool,
        palette: MarginThemePalette
    ) -> some View {
        ReaderPageJumpPanel(store: store, controller: controller, document: doc,
                            secondary: secondary, palette: palette)
    }

    private func mn4SecondaryCornerPageMicroCapsule(for doc: MarginDocument, palette: MarginThemePalette) -> some View {
        let totalPages = max(1, doc.pageCount)
        let clampedZeroBased = store.readerPageIndex(for: doc.id) ?? min(totalPages - 1, max(0, doc.currentPage))
        let currentOneBased = clampedZeroBased + 1
        let isBookmarked = doc.bookmarks.contains(clampedZeroBased)

        return HStack(spacing: MarginTokens.Spacing.xxs) {
            if isBookmarked {
                MarginMN4Icon(.bookmarkFilled, size: 11)
                    .foregroundStyle(palette.statusDanger.color)
                    .accessibilityLabel("副文档已添加书签")
            }

            Button {
                controller.secondaryPageJumpInputText = "\(currentOneBased)"
                controller.isSecondaryPageJumpPopoverPresented.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text("\(currentOneBased)")
                        .font(MarginTokens.Typography.microNumeric.weight(.semibold))
                        .foregroundStyle(palette.primaryText.color)
                    Text("/")
                        .foregroundStyle(palette.mutedText.color)
                    Text("\(totalPages)")
                        .foregroundStyle(palette.secondaryText.color)
                }
                .font(MarginTokens.Typography.microNumeric)
                .padding(.horizontal, MarginTokens.Spacing.xxs)
                .frame(height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("对照文档第 \(currentOneBased) / \(totalPages) 页 · 点击跳转")
            .popover(isPresented: $controller.isSecondaryPageJumpPopoverPresented, arrowEdge: .top) {
                pageJumpPopoverContent(for: doc, secondary: true, palette: palette)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.readerPageHUDHeight)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous)
                .fill(palette.floatingBarBackground.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: 0.75)
        )
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
        .mn4ReaderArrowCursor()
        .contentShape(RoundedRectangle(cornerRadius: MarginTokens.readerPageHUDCornerRadius, style: .continuous))
        .accessibilityIdentifier("reader.secondaryPageHUD")
    }

    private func referenceDocumentHeader(document: MarginDocument, palette: MarginThemePalette) -> some View {
        let notebook = store.attachedNotebookComparison?.notebookDocumentID == document.id
        return HStack(spacing: MarginTokens.Spacing.xs) {
            Image(systemName: notebook ? "book.closed" : "rectangle.split.2x1")
                .font(.system(size: 13))
                .foregroundStyle(palette.secondaryText.color)
            Text(document.title)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180, alignment: .leading)
            Button {
                store.secondaryReferenceDocumentID = nil
            } label: {
                MarginMN4Icon(.closeCross)
                    .foregroundStyle(palette.mutedText.color)
                    .frame(width: MarginTokens.Spacing.xxl, height: MarginTokens.Spacing.xxl)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mn4ReaderPointingHand()
            .help(notebook ? "关闭附属笔记本" : "关闭对照视图")
        }
        .padding(.leading, 8)
        .padding(.trailing, 3)
        .frame(height: 26)
        .background(palette.floatingBarBackground.color, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.divider.withOpacity(0.5).color, lineWidth: 0.5))
        .mn4ReaderArrowCursor()
        .help(notebook ? "附属笔记本 · \(document.title)" : "双文对照 · \(document.title)")
    }

    // MARK: - In-Document Search Bar

    private func inDocumentFindStrip(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            MarginMN4Icon(.search)
                .foregroundStyle(palette.mutedText.color)

            TextField(
                "",
                text: $controller.findQuery,
                prompt: Text("在当前文档中检索词句…").foregroundStyle(palette.mutedText.color)
            )
                .textFieldStyle(.plain)
                .font(MarginTokens.Typography.toolbarItem())
                .foregroundStyle(palette.primaryText.color)
                .focused($isFindFieldFocused)
                .onChange(of: controller.findQuery) { _, newValue in
                    controller.performFind(query: newValue, in: store)
                }
                .onSubmit {
                    controller.findNext(in: store)
                }

            if !controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if controller.isFinding {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
                Text(controller.findStatusText)
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(
                        controller.isFinding || (controller.findFailureMessage == nil && controller.findMatchCount > 0)
                            ? palette.secondaryText.color : palette.statusDanger.color
                    )
                    .fixedSize()
                    .help(controller.findFailureMessage ?? (
                        controller.findResultLimitReached ? "结果数量达到上限，请缩小搜索范围" : controller.findStatusText
                    ))
                    .accessibilityIdentifier("reader.find.status")

                Button {
                    controller.findPrevious(in: store)
                } label: {
                    MarginMN4Icon(.chevronUp)
                        .frame(width: MarginTokens.Spacing.xxl, height: MarginTokens.Spacing.xxl)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.secondaryText.color)
                .disabled(controller.findMatchCount == 0)
                .help("上一处匹配")

                Button {
                    controller.findNext(in: store)
                } label: {
                    MarginMN4Icon(.chevronDown)
                        .frame(width: MarginTokens.Spacing.xxl, height: MarginTokens.Spacing.xxl)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.secondaryText.color)
                .disabled(controller.findMatchCount == 0)
                .help("下一处匹配")
            }

            Button {
                controller.isFindBarVisible = false
                controller.findQuery = ""
                controller.clearFind()
            } label: {
                MarginMN4Icon(.closeCross)
                    .foregroundStyle(palette.mutedText.color)
                    .frame(width: MarginTokens.Spacing.xxl, height: MarginTokens.Spacing.xxl)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭文档检索")
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.cardElevatedBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.divider.color).frame(height: MarginTokens.Stroke.hairline)
        }
    }

    // MARK: - Built-in Floating MarginNote Tool Capsule

    private func builtInFloatingToolCapsule(for doc: MarginDocument, palette: MarginThemePalette) -> some View {
        let primaryTools: [ReaderToolMode] = [
            .selectText, .rectExcerpt, .lassoExcerpt, .ocrBox, .pen, .highlighter, .eraser, .hand
        ]

        return HStack(spacing: MarginTokens.Spacing.xs) {
            ForEach(primaryTools, id: \.self) { mode in
                let isSelected = store.readerToolMode == mode
                Button {
                    store.readerToolMode = mode
                } label: {
                    MarginMN4Icon(readerToolIcon(for: mode), size: 17.5, lineWidth: 1.60)
                        .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                        .frame(width: 28, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(isSelected ? palette.selectionFill.color : .clear)
                        )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .help(mode.displayTitle)
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(width: MarginTokens.Stroke.hairline, height: 20)

            MN4CustomPopoverButton(
                palette: palette,
                arrowEdge: .top,
                minWidth: 180,
                maxHeight: 360,
                items: { MarginTokens.highlightPalette.map { swatch in
                    MN4PopoverMenuItem(
                        id: "swatch-\(swatch.index)",
                        title: "\(swatch.index + 1). \(swatch.name)",
                        isSelected: store.activeColorIndex == swatch.index,
                        action: { store.activeColorIndex = swatch.index }
                    )
                } }
            ) {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MarginMN4SwatchDot(
                        colorIndex: store.activeColorIndex,
                        size: 15,
                        isSelected: true,
                        onDarkSurface: palette.isDark
                    )
                    MarginMN4Icon(.chevronDown, size: 10, lineWidth: 1.45)
                        .foregroundStyle(palette.mutedText.color)
                }
                .padding(.horizontal, MarginTokens.Spacing.xxs)
                .contentShape(Rectangle())
            }
            .help("选择摘录与批注颜色")

            if !store.isDocumentReaderVisible, let ss = store.activeStudySet {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 20)

                Button {
                    store.updateActiveStudySet { $0.autoAddToMindMap.toggle() }
                } label: {
                    MarginMN4Icon(.mindMapTree, size: 17.0, lineWidth: 1.60)
                        .foregroundStyle(ss.autoAddToMindMap ? palette.accent.color : palette.mutedText.color)
                        .frame(width: 28, height: 30)
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .help(ss.autoAddToMindMap ? "自动入脑图：已开启" : "自动入脑图：已关闭")
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 11.0, style: .continuous)
                .fill(palette.cardElevatedBackground.color.opacity(palette.isDark ? 0.94 : 0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11.0, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
        )
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
        .mn4ReaderArrowCursor()
    }

    private func readerToolIcon(for mode: ReaderToolMode) -> MarginMN4IconKind {
        switch mode {
        case .selectText: return .textCursor
        case .extendNote: return .extendMargin
        case .rectExcerpt: return .marqueeSelect
        case .shapeRect: return .shapeRect
        case .lassoExcerpt: return .lassoSelect
        case .ocrBox: return .excerptVisionOCR
        case .pen: return .inkPen
        case .highlighter: return .highlighter
        case .eraser: return .eraser
        case .shapeArrow: return .shapeArrow
        case .textbox: return .excerptCommentBubble
        case .hand: return .handPan
        }
    }

    private func emptyReaderPlaceholder(palette: MarginThemePalette) -> some View {
        VStack(spacing: MarginTokens.Spacing.lg) {
            MarginMN4Icon(.libraryDocuments, size: MarginTokens.emptyStateIconSize)
                .foregroundStyle(palette.mutedText.color)
            Text(store.isDocumentReaderVisible ? "暂无可阅读的文档" : "当前学习集尚未挂载文献")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)
            Text("添加 PDF、EPUB、Markdown 或图片后开始阅读")
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.secondaryText.color)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func savePDFSelectionComment(colorIndex: Int, comment: String) -> Bool {
        guard let document = store.activeDocument,
              let ownerID = store.readerAnnotationStudySetID else { return false }
        let text = controller.activeSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let pageIndex = controller.activeSelectionPageIndex
        let rects = controller.activeSelectionPDFRects
        let excerpt: Excerpt
        if let existing = store.excerpts.last(where: {
            $0.studySetID == ownerID && $0.documentID == document.id
                && $0.pageIndex == pageIndex && $0.text == text && $0.rects == rects
        }) {
            excerpt = existing
        } else {
            excerpt = store.createExcerpt(
                documentID: document.id,
                pageIndex: pageIndex,
                kind: .text,
                text: text,
                rects: rects,
                colorIndex: colorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            ).0
        }
        guard store.database.getExcerpt(id: excerpt.id) != nil,
              ReaderExcerptCommentPersistence.append(comment, to: excerpt, store: store) else {
            return false
        }
        controller.primaryPDFView?.clearSelection()
        controller.clearActiveSelection()
        return true
    }

    private func quickExcerptCurrentSelection() {
        guard !ReaderAnnotationShortcutHotkeysView.isEditableResponderActive() else { return }
        guard let doc = store.activeDocument else { return }
        let clean = controller.activeSelectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        _ = store.createExcerpt(
            documentID: doc.id,
            pageIndex: controller.activeSelectionPageIndex,
            kind: .text,
            text: clean,
            rects: controller.activeSelectionPDFRects,
            colorIndex: store.activeColorIndex,
            autoAddNode: store.isDocumentReaderVisible ? false : nil
        )
        controller.primaryPDFView?.clearSelection()
        controller.activeSelectedText = ""
    }

    private func syncFindBridgeCallbacks() {
        let storeRef = store
        let bridge = ReaderEngineBridgeRegistry.shared
        let findFieldFocus = $isFindFieldFocused
        bridge.findController = controller
        bridge.isFindBarPresented = controller.isFindBarVisible
        store.readerViewportNavigationHandler = { [weak controller, weak storeRef] command in
            guard let controller, let storeRef, bridge.findController === controller else { return false }
            return controller.handleViewportNavigation(command, in: storeRef)
        }
        bridge.showPageJumpHandler = { [weak controller] documentID in
            guard let controller, bridge.findController === controller,
                  storeRef.activeDocument?.id == documentID else { return }
            storeRef.isReaderImmersive = false
            controller.pageJumpInputText = "\(storeRef.activePageIndex + 1)"
            controller.isPageJumpPopoverPresented = true
        }
        bridge.showFindHandler = { [weak controller] in
            guard let controller, bridge.findController === controller else { return }
            storeRef.isReaderImmersive = false
            controller.isFindBarVisible = true
            findFieldFocus.wrappedValue = true
        }
        bridge.findNextHandler = { [weak controller] in
            guard let controller, bridge.findController === controller else { return }
            if controller.findMatchCount == 0 {
                let trimmed = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    controller.performFind(query: trimmed, in: storeRef)
                    return
                }
            }
            controller.findNext(in: storeRef)
        }
        bridge.findPreviousHandler = { [weak controller] in
            guard let controller, bridge.findController === controller else { return }
            if controller.findMatchCount == 0 {
                let trimmed = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    controller.performFind(query: trimmed, in: storeRef)
                    return
                }
            }
            controller.findPrevious(in: storeRef)
        }
    }
}

