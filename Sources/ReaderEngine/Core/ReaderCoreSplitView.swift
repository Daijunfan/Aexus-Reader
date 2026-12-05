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
                            .padding(.top, store.isReaderImmersive && readerPenBoxDockEdge == "top" ? 76 : 0)
                            .padding(.bottom, readerPenBoxDockEdge == "bottom"
                                ? (store.isReaderImmersive ? 84 : MarginTokens.readerPageHUDHeight + MarginTokens.Spacing.sm + readerProgressHeight)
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

    private var showsReaderProgress: Bool {
        store.readerShowsProgress && !store.isReaderImmersive
    }

    private var readerProgressHeight: CGFloat { showsReaderProgress ? MarginTokens.readerFloatingProgressClearance : 0 }

    private var showsReaderToolPalette: Bool {
        if !store.isReaderImmersive { return true }
        return annotationSession.isPenBoxPinnedVisible
            || [.pen, .highlighter, .eraser, .shapeRect, .shapeArrow].contains(store.readerToolMode)
    }

    private func primaryDocumentPane(document: MarginDocument, palette: MarginThemePalette) -> some View {
        singleDocumentHostPane(document: document, isPrimary: true)
            .id(document.id)
            .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if document.format != .media && showsReaderProgress {
                    readerProgressStrip(for: document, palette: palette)
                        .transition(.identity)
                }
            }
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

// MARK: - High-Performance 120Hz AppKit PDFView + Interactive Excerpt/Ink/Pulse Host

private struct NativeHighPerformancePDFContainer: NSViewRepresentable {
    @ObservedObject var store: MarginWorkspaceStore
    @ObservedObject var controller: ReaderCoreController
    @ObservedObject var annotationSession = ReaderAnnotationSessionController.shared
    let document: MarginDocument
    let isPrimary: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, controller: controller, document: document, isPrimary: isPrimary)
    }

    func makeNSView(context: Context) -> PDFHostWrapperNSView {
        let host = PDFHostWrapperNSView()
        let pdfView = MarginInteractivePDFView()
        pdfView.minScaleFactor = CGFloat(ReaderZoomLimits.range.lowerBound)
        pdfView.maxScaleFactor = CGFloat(ReaderZoomLimits.range.upperBound)
        pdfView.autoScales = false
        pdfView.displayMode = switch store.readerDisplayMode {
        case .continuous: store.readerTwoPageContinuous ? .twoUpContinuous : .singlePageContinuous
        case .singlePage: .singlePage
        case .twoPage: .twoUp
        }
        pdfView.displayDirection = store.readerDisplayMode == .continuous ? .vertical : .horizontal
        pdfView.displaysPageBreaks = true
        // Official macOS screenshots show edge-to-edge paper directly below tabs.
        // The document supplies its own margins; the host must not add a gray frame.
        pdfView.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 0)
        pdfView.displayBox = .cropBox
        pdfView.interpolationQuality = .high
        pdfView.coordinator = context.coordinator
        pdfView.installExtendedNotePress()

        let pulseView = PDFPulseOverlayNSView()
        pulseView.pdfView = pdfView
        pulseView.isHidden = true

        host.install(pdfView: pdfView, pulseOverlay: pulseView)
        let primaryFlag = isPrimary
        host.onRefreshThemeFilters = { [weak coordinator = context.coordinator, weak pdfView, weak host] in
            guard let coordinator, let pdfView, let host else { return }
            PDFThemeFilterPipeline.apply(
                theme: coordinator.store.theme,
                preserveImageColors: coordinator.store.darkModePreserveImageColors,
                to: pdfView,
                filterHostView: host
            )
        }
        host.onMoveToWindow = { [weak coordinator = context.coordinator, weak pdfView, weak pulseView, weak host] win in
            guard win != nil, let coordinator, coordinator.representsRequestedDocument,
                  let controller = coordinator.controller, let pdfView, let pulseView else { return }
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseView, isPrimary: primaryFlag)
            if let host {
                PDFThemeFilterPipeline.apply(
                    theme: coordinator.store.theme,
                    preserveImageColors: coordinator.store.darkModePreserveImageColors,
                    to: pdfView,
                    filterHostView: host
                )
            }
            if primaryFlag {
                DispatchQueue.main.async { [weak coordinator, weak pdfView, weak host] in
                    guard let coordinator, let pdfView, let host,
                          coordinator.isCurrentMount(pdfView) else { return }
                    PDFThemeFilterPipeline.apply(
                        theme: coordinator.store.theme,
                        preserveImageColors: coordinator.store.darkModePreserveImageColors,
                        to: pdfView,
                        filterHostView: host
                    )
                }
                coordinator.schedulePendingPulseReplay(for: pdfView)
            }
            if coordinator.loadedFilePath != coordinator.document.filePath || pdfView.document == nil {
                coordinator.requestSourceProbe(for: pdfView, debounce: false)
            }
        }

        if context.coordinator.representsRequestedDocument {
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseView, isPrimary: isPrimary)
            if isPrimary {
                Self.installPrimaryPDFScrollHandler(pdfView: pdfView, coordinator: context.coordinator)
            }
        }
        context.coordinator.bindNotifications(to: pdfView)
        return host
    }

    private static func openUnlockedPDFDocument(
        primaryURL: URL,
        fallbackOriginalPath: String?
    ) -> (document: PDFDocument?, failureReason: String?) {
        func tryOpen(_ url: URL) -> (document: PDFDocument?, failureReason: String?) {
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                return (nil, "找不到 PDF 文件（文件可能已被移动或删除）。")
            }
            if isDir.boolValue {
                return (nil, "该路径是一个文件夹，无法作为 PDF 打开。")
            }
            guard let pdf = MarginThemedPDFDocument(url: url) else {
                return (nil, "无法解析该 PDF 文件（文件可能已损坏或格式不受支持）。")
            }
            PDFThemeFilterPipeline.installThemedPages(on: pdf)
            if pdf.isLocked {
                _ = pdf.unlock(withPassword: "")
            }
            if pdf.isLocked {
                return (nil, "该 PDF 已加密，需要密码才能查看。")
            }
            guard pdf.pageCount > 0 else {
                return (nil, "该 PDF 文档不包含任何页面（0 页）。")
            }
            return (pdf, nil)
        }

        let primary = tryOpen(primaryURL)
        if primary.document != nil { return primary }

        if let origPath = fallbackOriginalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !origPath.isEmpty,
           URL(fileURLWithPath: origPath).standardizedFileURL != primaryURL.standardizedFileURL {
            let fallback = tryOpen(URL(fileURLWithPath: origPath))
            if fallback.document != nil { return fallback }
        }
        return primary
    }

    private static func installPrimaryPDFScrollHandler(
        pdfView: MarginInteractivePDFView,
        coordinator: Coordinator
    ) {
        MarginLiveTelemetryBridge.shared.registerScrollHandler { [weak pdfView, weak coordinator] req in
            guard let pdfView, let coordinator, coordinator.isCurrentMount(pdfView),
                  let pdfDoc = pdfView.document, pdfDoc.pageCount > 0 else { return false }

            PDFThemeFilterPipeline.noteInteractiveScroll(for: pdfDoc)
            (pdfView.superview as? PDFHostWrapperNSView)?.offscreenThemeMirror?.scheduleDeferredMirrorDisplay()

            if let targetPage = req.pageIndex ?? req.chapterIndex {
                let clamped = max(0, min(targetPage, pdfView.readerPageCount - 1))
                if let page = pdfView.readerPage(at: clamped) {
                    pdfView.goToVisualPageStart(page)
                    pdfView.syncPrimaryProgressAndTelemetry(force: true)
                    return true
                }
            }

            guard let scroll = pdfView.documentView?.enclosingScrollView,
                  let content = scroll.documentView else { return false }
            let vpH = scroll.contentView.bounds.height
            let minY = content.bounds.minY
            let maxScroll = max(0, content.bounds.height - vpH)
            let curRawY = scroll.contentView.bounds.origin.y - minY
            let curLogicalY = min(maxScroll, max(0, content.isFlipped ? curRawY : maxScroll - curRawY))

            var nextLogicalY = curLogicalY
            if let frac = req.fraction {
                nextLogicalY = min(maxScroll, max(0, maxScroll * CGFloat(min(1, max(0, frac)))))
            } else if let delta = req.deltaY {
                nextLogicalY = min(maxScroll, max(0, curLogicalY + CGFloat(delta)))
            } else if let dir = req.direction?.lowercased() {
                let step = max(120, vpH * 0.85)
                switch dir {
                case "down", "pagedown": nextLogicalY = min(maxScroll, curLogicalY + step)
                case "up", "pageup": nextLogicalY = max(0, curLogicalY - step)
                case "bottom", "end": nextLogicalY = maxScroll
                case "top", "home": nextLogicalY = 0
                default: break
                }
            }

            let targetRawY = minY + (content.isFlipped ? nextLogicalY : (maxScroll - nextLogicalY))
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x, y: targetRawY))
            scroll.reflectScrolledClipView(scroll.contentView)
            pdfView.layoutDocumentView()
            pdfView.syncPrimaryProgressAndTelemetry(force: true)
            return true
        }
    }

    func updateNSView(_ host: PDFHostWrapperNSView, context: Context) {
        context.coordinator.store = store
        context.coordinator.controller = controller
        context.coordinator.document = document
        guard context.coordinator.representsRequestedDocument,
              let pdfView = host.pdfView else { return }

        if let pulseOverlay = host.pulseOverlay {
            controller.registerMountedPDFView(pdfView, pulseOverlay: pulseOverlay, isPrimary: isPrimary)
        }
        if isPrimary {
            Self.installPrimaryPDFScrollHandler(pdfView: pdfView, coordinator: context.coordinator)
        }

        context.coordinator.observeSourceUpdates(for: pdfView)

        let reloadGen = isPrimary ? controller.primaryPDFReloadGeneration : controller.secondaryPDFReloadGeneration
        if context.coordinator.lastReloadGeneration != reloadGen {
            context.coordinator.lastReloadGeneration = reloadGen
            context.coordinator.invalidateForExplicitReload()
        }

        // 1. Load only after a source preflight, including same-path byte replacements.
        let url = URL(fileURLWithPath: document.filePath)
        let allFolds = document.pdfReadingFolds ?? []
        let folds = allFolds.filter { !store.previewedPDFReadingFolds.contains($0.id) }
        let noteOwner = store.isDocumentReaderVisible ? "" : (store.activeStudySet?.id ?? "")
        let notes = store.pdfExtendedNotes.filter { $0.documentID == document.id && $0.studySetID == noteOwner }
        let placement = store.pdfExtendedPlacement
        let noteAnchor = context.coordinator.loadedFilePath == document.filePath && context.coordinator.loadedNotes != notes
            ? pdfView.noteReflowAnchor(from: context.coordinator.loadedNotes, to: notes) : nil
        host.extendedNotes.update(store: store, document: document, notes: notes, in: pdfView)
        if context.coordinator.loadedFilePath == document.filePath, context.coordinator.loadedFolds == folds,
           context.coordinator.loadedNotePlacement == placement, context.coordinator.loadedNotes != notes,
           pdfView.foldPresentation?.fitsContentChanges(from: context.coordinator.loadedNotes, to: notes) == true {
            context.coordinator.loadedNotes = notes
        }
        pdfView.foldEdges.update(previews: allFolds.filter { store.previewedPDFReadingFolds.contains($0.id) },
                                 pageCount: document.pageCount)
        if context.coordinator.loadedFilePath != document.filePath || context.coordinator.loadedFolds != folds
            || context.coordinator.loadedNotes != notes || context.coordinator.loadedNotePlacement != placement {
            guard let sourceRevision = context.coordinator.sourceRevisionForLoading(in: pdfView) else { return }
            let preparation = context.coordinator.prepareFolds(folds, notes: notes, placement: placement, url: url, revision: sourceRevision)
            guard preparation.ready else { return }
            pdfView.foldEdges.cancel()
            let changingFolds = context.coordinator.loadedFilePath == document.filePath &&
                (context.coordinator.loadedFolds != folds || context.coordinator.loadedNotes != notes || context.coordinator.loadedNotePlacement != placement)
            let manualZoom = changingFolds && !pdfView.fitsDocumentWidth ? pdfView.scaleFactor : nil
            let requestedStartPage = isPrimary ? store.activePageIndex : (store.readerPageIndex(for: document.id) ?? document.currentPage)
            let paperAnchor = changingFolds ? pdfView.currentDestination.flatMap { pdfView.readerFolds?.paperAnchor(at: $0) } : nil
            let readingPoint = changingFolds ? pdfView.currentDestination.flatMap { destination -> CGPoint? in
                guard let page = destination.page, pdfView.readerPageIndex(for: page) == requestedStartPage,
                      pdfView.readerFolds?.slot(for: page)?.isSource != false else { return nil }
                return destination.point
            } : nil
            context.coordinator.loadedFilePath = document.filePath
            context.coordinator.loadedFolds = folds
            context.coordinator.loadedNotePlacement = placement
            context.coordinator.loadedNotes = notes
            context.coordinator.appliedSmartCropEnabled = nil
            context.coordinator.appliedMarginExpansion = nil
            pdfView.foldPresentation = preparation.presentation
            let openedResult: (document: PDFDocument?, failureReason: String?) = {
                if let foldDoc = preparation.presentation?.output {
                    return (foldDoc, nil)
                }
                return Self.openUnlockedPDFDocument(primaryURL: url, fallbackOriginalPath: document.originalFilePath)
            }()
            if let loadedDoc = openedResult.document {
                let docIDForClear = document.id
                Task { @MainActor [weak controller] in
                    guard let controller else { return }
                    if isPrimary {
                        if controller.primaryPDFLoadError?.documentID == docIDForClear {
                            controller.primaryPDFLoadError = nil
                        }
                    } else if controller.secondaryPDFLoadError?.documentID == docIDForClear {
                        controller.secondaryPDFLoadError = nil
                    }
                }
                context.coordinator.isProgrammaticPageSync = true
                context.coordinator.isProgrammaticZoomSync = true
                pdfView.fitsDocumentWidth = true
                PDFThemeFilterPipeline.installThemedPages(
                    on: loadedDoc,
                    theme: store.theme,
                    preserveImageColors: store.darkModePreserveImageColors,
                    scaleFactor: pdfView.scaleFactor
                )
                pdfView.document = loadedDoc
                context.coordinator.schedulePageCountReconciliation(for: pdfView, loadedDocument: loadedDoc)
                if let manualZoom {
                    pdfView.beginManualZoom()
                    pdfView.scaleFactor = manualZoom
                    pdfView.layoutDocumentView()
                } else {
                    pdfView.fitDocumentToWidth()
                }
                let startPage = min(max(0, requestedStartPage), max(0, pdfView.readerPageCount - 1))
                if let noteAnchor, pdfView.restoreNoteReflow(noteAnchor) {
                    pdfView.pendingInitialPageIndex = nil
                    DispatchQueue.main.async { [weak pdfView] in
                        guard let pdfView, pdfView.document === loadedDoc else { return }
                        _ = pdfView.restoreNoteReflow(noteAnchor)
                    }
                } else if let paperAnchor, let destination = pdfView.readerFolds?.destination(for: paperAnchor) {
                    pdfView.pendingInitialPageIndex = nil
                    pdfView.go(to: destination)
                } else if let readingPoint, pdfView.bounds.width > 10, pdfView.bounds.height > 10,
                   let page = pdfView.readerPage(at: startPage, containing: CGRect(origin: readingPoint, size: CGSize(width: 1, height: 1))) {
                    pdfView.pendingInitialPageIndex = nil
                    pdfView.go(to: PDFDestination(page: page, at: readingPoint))
                } else if let p = pdfView.readerPage(at: startPage) {
                    if pdfView.bounds.width > 10 && pdfView.bounds.height > 10 {
                        pdfView.pendingInitialPageIndex = nil
                        pdfView.goToVisualPageStart(p)
                    } else {
                        pdfView.pendingInitialPageIndex = loadedDoc.index(for: p)
                    }
                } else {
                    pdfView.pendingInitialPageIndex = nil
                }
                context.coordinator.isProgrammaticZoomSync = false
                context.coordinator.isProgrammaticPageSync = false

                if isPrimary {
                    controller.mountedPrimaryFilePath = document.filePath
                    // Keep PDF auto-width-fit scale internal to PDFView so it never pollutes
                    // workspace-global `store.readerZoomScale` shared by EPUB/Markdown readers.
                    context.coordinator.lastSyncedStoreZoom = store.readerZoomScale
                    let loadedDocID = document.id
                    Task { @MainActor [weak controller, weak store] in
                        guard let controller, let store,
                              store.activeDocument?.id == loadedDocID else { return }
                        controller.clearActiveSelection()
                        // The page finder owns TOC loading; mounting must not rescan the PDF on the main actor.
                        if controller.isFindBarVisible {
                            let trimmedFind = controller.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmedFind.isEmpty {
                                controller.performFind(query: trimmedFind, in: store, navigateToFirstMatch: false)
                            } else {
                                controller.clearFind()
                            }
                        } else {
                            controller.clearFind()
                        }
                    }
                }
                if isPrimary {
                    DispatchQueue.main.async { [weak pdfView] in
                        guard let pdfView, pdfView.document === loadedDoc, let coordinator = pdfView.coordinator else { return }
                        // Default opens follow PDFKit's dominant page. An explicitly requested page
                        // stays authoritative while its first deferred layout publishes geometry.
                        pdfView.syncPrimaryProgressAndTelemetry(force: true, updateProgress: coordinator.store.explicitReaderOpenID == nil)
                    }
                }
            } else {
                pdfView.pendingInitialPageIndex = nil
                if isPrimary { controller.mountedPrimaryFilePath = nil }
                pdfView.document = nil
                let docIDForErr = document.id
                let reasonText = openedResult.failureReason ?? "无法打开该 PDF 文件。"
                Task { @MainActor [weak controller] in
                    guard let controller else { return }
                    if isPrimary {
                        controller.primaryPDFLoadError = (docIDForErr, reasonText)
                    } else {
                        controller.secondaryPDFLoadError = (docIDForErr, reasonText)
                    }
                }
            }
            context.coordinator.didLoadSourceRevision(sourceRevision, in: pdfView)
            host.extendedNotes.scheduleFrameUpdate()
        }

        // 1b. Live SmartCrop & Margin Expansion Sync (from Tab Bar, `Aa` Popover, or Reader Menu)
        if let pdfDoc = pdfView.document, pdfView.foldPresentation == nil {
            let desiredExpansion = annotationSession.marginExpansion(for: document.id)
            if context.coordinator.appliedSmartCropEnabled != document.smartCropEnabled
                || context.coordinator.appliedMarginExpansion != desiredExpansion {
                let hadPriorConfig = context.coordinator.appliedSmartCropEnabled != nil
                context.coordinator.appliedSmartCropEnabled = document.smartCropEnabled
                context.coordinator.appliedMarginExpansion = desiredExpansion

                if document.smartCropEnabled || desiredExpansion.isActive || hadPriorConfig {
                    let centerPage = isPrimary ? store.activePageIndex : (store.readerPageIndex(for: document.id) ?? document.currentPage)
                    SmartCropEngine.shared.applyConfiguration(
                        to: pdfDoc,
                        filePath: document.filePath,
                        smartCropEnabled: document.smartCropEnabled,
                        marginExpansion: desiredExpansion,
                        aroundPage: centerPage
                    ) { [weak pdfView] in
                        guard let pdfView else { return }
                        pdfView.layoutDocumentView()
                        pdfView.applyWidthFitIfNeeded()
                        if pdfView.autoScales {
                            pdfView.autoScales = true
                        }
                        pdfView.needsDisplay = true
                    }
                    pdfView.layoutDocumentView()
                    pdfView.needsDisplay = true
                }
            }
        }

        // 1c. Live Bidirectional Zoom Sync (`Aa` Popover & `⌘+`/`⌘-`/`⌘9` -> `pdfView.scaleFactor`)
        if isPrimary, pdfView.document != nil {
            let targetZoom = ReaderZoomLimits.clamp(store.readerZoomScale)
            if abs(context.coordinator.lastSyncedStoreZoom - targetZoom) > 0.005
                && abs(Double(pdfView.scaleFactor) - targetZoom) > 0.008 {
                context.coordinator.isProgrammaticZoomSync = true
                context.coordinator.isProgrammaticPageSync = true
                pdfView.applyAnchoredZoom(CGFloat(targetZoom), at: CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY))
                context.coordinator.lastSyncedStoreZoom = Double(pdfView.scaleFactor)
                context.coordinator.isProgrammaticPageSync = false
                context.coordinator.isProgrammaticZoomSync = false
            }
        }

        // Replay only while this native mount still represents the requested document.
        if isPrimary {
            context.coordinator.schedulePendingPulseReplay(for: pdfView)
        }

        // Two-page reading supports both horizontal paginated spread (.twoUp) and vertical continuous spread (.twoUpContinuous).
        let targetMode: PDFDisplayMode = switch store.readerDisplayMode {
        case .continuous: store.readerTwoPageContinuous ? .twoUpContinuous : .singlePageContinuous
        case .singlePage: .singlePage
        case .twoPage: .twoUp
        }
        let targetDirection: PDFDisplayDirection = store.readerDisplayMode == .continuous ? .vertical : .horizontal
        if pdfView.displayMode != targetMode || pdfView.displayDirection != targetDirection {
            let anchorDestination = pdfView.currentDestination
            let anchorPage = pdfView.currentPage
            let keepWidthFit = pdfView.fitsDocumentWidth
            let previousPageSync = context.coordinator.isProgrammaticPageSync
            let previousZoomSync = context.coordinator.isProgrammaticZoomSync
            context.coordinator.isProgrammaticPageSync = true
            context.coordinator.isProgrammaticZoomSync = true
            pdfView.displayDirection = targetDirection
            pdfView.displayMode = targetMode
            pdfView.layoutDocumentView()
            if keepWidthFit { pdfView.fitDocumentToWidth() }
            if let anchorDestination {
                pdfView.go(to: anchorDestination)
            } else if let anchorPage {
                pdfView.go(to: anchorPage)
            }
            context.coordinator.isProgrammaticPageSync = previousPageSync
            context.coordinator.isProgrammaticZoomSync = previousZoomSync
        }

        // 3. Apply <1ms GPU 5-Theme Filter Pipeline (also installs/updates MarginThemedPDFDocumentDelegate)
        PDFThemeFilterPipeline.apply(
            theme: store.theme,
            preserveImageColors: store.darkModePreserveImageColors,
            to: pdfView,
            filterHostView: host
        )
        host.pageGuides?.needsDisplay = true

        // 4. Sync Active Page when changed externally (e.g. TOC click, CLI jump, Thumbnail click)
        let requestedSecondaryPage = store.readerPageIndex(for: document.id) ?? document.currentPage
        if isPrimary, let currentPDFPage = pdfView.currentPage {
            if !pdfView.readerPage(currentPDFPage, represents: store.activePageIndex),
               let targetPage = pdfView.readerPage(at: store.activePageIndex) {
                context.coordinator.isProgrammaticPageSync = true
                pdfView.goToVisualPageStart(targetPage)
                context.coordinator.isProgrammaticPageSync = false
                // PDFKit's synchronous bounds notifications were suppressed during this jump.
                pdfView.syncPrimaryProgressAndTelemetry(force: false, updateProgress: false)
                let session = ReaderAnnotationSessionController.shared
                if let pending = session.pendingSelection, pending.documentID == document.id {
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
            }
        } else if !isPrimary, let currentPDFPage = pdfView.currentPage {
            if !pdfView.readerPage(currentPDFPage, represents: requestedSecondaryPage),
               let targetPage = pdfView.readerPage(at: requestedSecondaryPage) {
                context.coordinator.isProgrammaticPageSync = true
                pdfView.goToVisualPageStart(targetPage)
                context.coordinator.isProgrammaticPageSync = false
            }
        }

        // 5. Push live excerpts & annotations snapshot into interactive overlay for 120Hz vector drawing
        let session = ReaderAnnotationSessionController.shared
        pdfView.syncOverlayData(
            documentID: document.id,
            excerpts: store.excerpts,
            annotations: store.annotations,
            inkLayers: store.readerInkLayers(for: document.id),
            recallMaskEnabled: store.recallMaskEnabled,
            revealedMaskIDs: controller.revealedRecallExcerptIDs,
            toolMode: store.readerToolMode,
            activeColorIndex: store.activeColorIndex,
            theme: store.theme,
            preserveImageColors: store.darkModePreserveImageColors,
            excerptFillStyle: session.excerptFillStyle,
            activeMarginExpansion: annotationSession.marginExpansion(for: document.id),
            externalOverlayActive: ReaderCoreOverlayRegistry.shared.makePDFAnnotationOverlay != nil
        )
        host.offscreenThemeMirror?.updatePaperBrightness(store.readerBrightness)
        host.offscreenThemeMirror?.scheduleDeferredMirrorDisplay(immediate: store.readerBrightness < 0.999)
        context.coordinator.observeViewportChanges(in: pdfView)
    }

    static func dismantleNSView(_ nsView: PDFHostWrapperNSView, coordinator: Coordinator) {
        coordinator.unbindNotifications()
        nsView.offscreenThemeMirror?.stopObservingDimming()
        nsView.pulseOverlay?.stopPulse()
        nsView.onMoveToWindow = nil
        nsView.onRefreshThemeFilters = nil
        if let pdfView = nsView.pdfView {
            NSObject.cancelPreviousPerformRequests(withTarget: pdfView)
            pdfView.clearSelection()
            pdfView.document = nil
            NSObject.cancelPreviousPerformRequests(withTarget: pdfView)
        }
        if let ctrl = coordinator.controller, let pdfView = nsView.pdfView {
            if coordinator.isPrimary {
                let wasMountedPrimary = (ctrl.primaryPDFView === pdfView)
                if wasMountedPrimary {
                    ctrl.primaryPDFView = nil
                    ctrl.primaryPulseOverlay = nil
                    ctrl.mountedPrimaryFilePath = nil
                    MarginLiveTelemetryBridge.shared.registerScrollHandler(nil)
                }
                let departingDocumentID = coordinator.document.id
                Task { @MainActor [weak ctrl, weak store = coordinator.store] in
                    guard wasMountedPrimary, let ctrl, ctrl.primaryPDFView == nil else { return }
                    // A replacement reader may already own the controller by the next turn.
                    if store?.activeDocument?.id == departingDocumentID {
                        ctrl.clearActiveSelection()
                    }
                    ctrl.pdfViewReadyGeneration &+= 1
                }
            } else if ctrl.secondaryPDFView === pdfView {
                ctrl.secondaryPDFView = nil
                Task { @MainActor [weak ctrl] in
                    guard let ctrl, ctrl.secondaryPDFView == nil else { return }
                    ctrl.pdfViewReadyGeneration &+= 1
                }
            }
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject {
        var store: MarginWorkspaceStore
        weak var controller: ReaderCoreController?
        var document: MarginDocument
        let isPrimary: Bool
        var loadedFilePath: String?
        var lastReloadGeneration: Int = 0
        var loadedFolds: [PDFReadingFold] = []
        var loadedNotes: [PDFExtendedNote] = []
        var loadedNotePlacement = PDFExtendedNotePlacement()
        private struct FoldInput: Equatable {
            let url: URL
            let revision: ReaderDocumentSourceRevision
            let folds: [PDFReadingFold]
            let notes: [PDFExtendedNote]
            let placement: PDFExtendedNotePlacement
        }
        private var foldInput: FoldInput?
        private var foldResult: ReaderPDFFoldPresentation?
        private var foldTask: Task<Void, Never>?
        var appliedSmartCropEnabled: Bool?
        var appliedMarginExpansion: PageMarginExpansion?
        var lastSyncedStoreZoom: Double = 1.0
        var isProgrammaticPageSync: Bool = false
        var isProgrammaticZoomSync: Bool = false
        private var observers: [NSObjectProtocol] = []
        private weak var observedViewportClip: NSClipView?
        private var viewportObserver: NSObjectProtocol?
        private var zoomPublication: DispatchWorkItem?
        private var scheduledPulseJumpID: UUID?
        private var sourceMetadataSubscription: AnyCancellable?
        private weak var observedMetadataStore: MarginWorkspaceStore?
        private var sourceProbeTask: Task<Void, Never>?
        private var sourceProbeGeneration: UInt64 = 0
        private var sourceProbeDocumentID: String?
        private var sourceProbeFilePath: String?
        private var sourceProbeAgain = false
        private var virtualSourceWarning: String?
        private var notificationsAreBound = false
        private var loadedSourceRevision: ReaderDocumentSourceRevision?
        private var preparedSource: (
            documentID: String, filePath: String, revision: ReaderDocumentSourceRevision
        )?

        init(store: MarginWorkspaceStore, controller: ReaderCoreController, document: MarginDocument, isPrimary: Bool) {
            self.store = store
            self.controller = controller
            self.document = document
            self.isPrimary = isPrimary
        }

        /// Only the existing offscreen renderer needs a synchronous first mount.
        /// Live readers never stat their source from updateNSView or layout.
        private var requiresSynchronousSourcePreparation: Bool {
            ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1"
                || NSApp?.activationPolicy() == .prohibited
        }

        func prepareFolds(_ folds: [PDFReadingFold], notes: [PDFExtendedNote], placement: PDFExtendedNotePlacement, url: URL, revision: ReaderDocumentSourceRevision)
            -> (ready: Bool, presentation: ReaderPDFFoldPresentation?) {
            let input = FoldInput(url: url, revision: revision, folds: folds, notes: notes, placement: placement)
            if input == foldInput { return (foldTask == nil, foldResult) }
            foldTask?.cancel()
            foldTask = nil
            foldInput = input
            foldResult = nil
            guard !folds.isEmpty || !notes.isEmpty || placement.opensMargin else { return (true, nil) }
            if requiresSynchronousSourcePreparation {
                foldResult = ReaderPDFFoldPresentation(url: url, folds: folds, notes: notes, placement: placement)
                return (true, foldResult)
            }
            let worker = Task.detached(priority: .userInitiated) { ReaderPDFFoldPresentation(url: url, folds: folds, notes: notes, placement: placement) }
            foldTask = Task { @MainActor [weak self] in
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, self.foldInput == input else { return }
                self.foldResult = result
                self.foldTask = nil
                if result == nil { self.store.showToast("无法显示折叠书页，已打开完整文档") }
                self.store.objectWillChange.send()
            }
            return (false, nil)
        }

        func observeSourceUpdates(for pdfView: PDFView) {
            guard observedMetadataStore !== store else { return }
            sourceMetadataSubscription?.cancel()
            cancelSourceProbe()
            observedMetadataStore = store
            sourceMetadataSubscription = store.libraryMetadataUpdates.sink { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.requestSourceProbe(for: pdfView, debounce: true)
                }
            }
        }

        func sourceRevisionForLoading(in pdfView: PDFView) -> ReaderDocumentSourceRevision? {
            if let preparedSource,
               preparedSource.documentID == document.id,
               preparedSource.filePath == document.filePath {
                return preparedSource.revision
            }
            if loadedFilePath == document.filePath, let loadedSourceRevision { return loadedSourceRevision }
            if requiresSynchronousSourcePreparation {
                let revision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
                AsyncPDFTileCache.shared.purgeDocument(filePath: document.filePath)
                return revision
            }
            requestSourceProbe(for: pdfView, debounce: false, checkAgainIfRunning: false)
            return nil
        }

        func invalidateForExplicitReload() {
            cancelSourceProbe()
            loadedFilePath = nil
            loadedSourceRevision = nil
            preparedSource = nil
        }

        func didLoadSourceRevision(_ revision: ReaderDocumentSourceRevision, in pdfView: PDFView) {
            loadedSourceRevision = revision
            preparedSource = nil
            // A replacement between preflight and PDFDocument(url:) must never be
            // accepted as the old handle's baseline. Verify after the actual open.
            requestSourceProbe(for: pdfView, debounce: false)
        }

        private func ownsRequestedPDFView(_ pdfView: PDFView) -> Bool {
            guard notificationsAreBound, representsRequestedDocument, let controller else { return false }
            return isPrimary ? controller.primaryPDFView === pdfView : controller.secondaryPDFView === pdfView
        }

        func requestSourceProbe(
            for pdfView: PDFView, debounce: Bool, checkAgainIfRunning: Bool = true
        ) {
            guard ownsRequestedPDFView(pdfView) else { return }
            let documentID = document.id
            let filePath = document.filePath
            if sourceProbeTask != nil,
               sourceProbeDocumentID == documentID, sourceProbeFilePath == filePath {
                if checkAgainIfRunning { sourceProbeAgain = true }
                return
            }
            cancelSourceProbe()
            sourceProbeDocumentID = documentID
            sourceProbeFilePath = filePath
            let generation = sourceProbeGeneration
            let baseline = loadedFilePath == filePath ? loadedSourceRevision : nil
            let requestedDocument = document
            let database = store.database
            sourceProbeTask = Task { @MainActor [weak self, weak pdfView] in
                if debounce {
                    do { try await Task.sleep(nanoseconds: 45_000_000) } catch { return }
                }
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .utility) {
                    var updated: MarginDocument?
                    var warning: String?
                    if requestedDocument.virtualPDF != nil {
                        do {
                            let checked = try MarginVirtualPDFService(database: database).refreshIfNeeded(requestedDocument)
                            if checked.filePath != filePath { updated = checked }
                        } catch is CancellationError {
                        } catch MarginVirtualPDFError.sourceChanged {
                            // A concurrent layout change owns the next metadata publication.
                        } catch {
                            warning = error.localizedDescription
                        }
                    }
                    let revision = ReaderDocumentSourceRevision.read(filePath: filePath)
                    if !Task.isCancelled, baseline != revision {
                        // Cached bitmap/CGPDF handles are also keyed by path.
                        // Their lane locks are kept off the interactive actor.
                        AsyncPDFTileCache.shared.purgeDocument(filePath: filePath)
                    }
                    return (revision, updated, warning)
                }
                let (revision, updated, warning) = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self,
                      self.sourceProbeGeneration == generation else { return }
                self.sourceProbeTask = nil
                self.sourceProbeDocumentID = nil
                self.sourceProbeFilePath = nil
                let checkAgain = self.sourceProbeAgain
                self.sourceProbeAgain = false
                guard let pdfView, self.ownsRequestedPDFView(pdfView),
                      self.document.id == documentID,
                      self.document.filePath == filePath else { return }
                if let updated, updated.filePath != filePath {
                    self.virtualSourceWarning = nil
                    self.store.reloadAll()
                    return
                }
                if warning != self.virtualSourceWarning {
                    self.virtualSourceWarning = warning
                    if let warning { self.store.showToast(warning) }
                }
                if self.loadedFilePath != filePath || self.loadedSourceRevision != revision {
                    self.preparedSource = (documentID, filePath, revision)
                    self.loadedFilePath = nil
                    self.scheduledPulseJumpID = nil
                    self.zoomPublication?.cancel()
                    self.zoomPublication = nil
                    if let staleDocument = pdfView.document {
                        SmartCropEngine.shared.cancelConfiguration(for: staleDocument)
                    }
                    if self.isPrimary, let controller = self.controller,
                       controller.primaryPDFView === pdfView {
                        controller.mountedPrimaryFilePath = nil
                        controller.clearFind()
                        controller.clearActiveSelection()
                        controller.primaryPulseOverlay?.stopPulse()
                    }
                    if ReaderAnnotationSessionController.shared.pendingSelection?.documentID == documentID {
                        ReaderAnnotationSessionController.shared.pendingSelection = nil
                    }
                    pdfView.clearSelection()
                    // The next representable update consumes this pre-open revision
                    // and runs the existing restoration/search/theme loading path.
                    self.controller?.pdfViewReadyGeneration &+= 1
                    self.store.objectWillChange.send()
                }
                if checkAgain {
                    self.requestSourceProbe(for: pdfView, debounce: true)
                }
            }
        }

        private func cancelSourceProbe() {
            sourceProbeGeneration &+= 1
            sourceProbeTask?.cancel()
            sourceProbeTask = nil
            sourceProbeDocumentID = nil
            sourceProbeFilePath = nil
            sourceProbeAgain = false
        }

        var representsRequestedDocument: Bool {
            if isPrimary {
                return store.activeDocument?.id == document.id
                    && store.activeDocument?.filePath == document.filePath
            }
            return store.secondaryReferenceDocumentID == document.id
                && store.activeDocument?.id != document.id
        }

        func isCurrentMount(_ pdfView: PDFView) -> Bool {
            guard notificationsAreBound, representsRequestedDocument, let controller,
                  loadedFilePath == document.filePath, pdfView.document != nil else { return false }
            if isPrimary {
                return controller.primaryPDFView === pdfView
                    && controller.mountedPrimaryFilePath == document.filePath
            }
            return controller.secondaryPDFView === pdfView
        }

        /// Mount, layout and update can observe the same request in one turn.
        /// Coalesce it and verify the document again after the deferred callback.
        func schedulePendingPulseReplay(for pdfView: PDFView) {
            guard isPrimary, isCurrentMount(pdfView), let controller,
                  let mountedDocument = pdfView.document,
                  let jump = controller.pendingPulseJump ?? store.latestPulseJump,
                  jump.documentID == document.id,
                  !controller.hasConsumedPulse(jump.id),
                  abs(jump.timestamp.timeIntervalSinceNow) < 5.0,
                  scheduledPulseJumpID != jump.id else { return }
            let documentID = document.id
            let filePath = document.filePath
            scheduledPulseJumpID = jump.id
            DispatchQueue.main.async { [weak self, weak controller, weak pdfView, weak mountedDocument] in
                guard let self, self.scheduledPulseJumpID == jump.id else { return }
                defer { self.scheduledPulseJumpID = nil }
                guard let controller, let pdfView, let mountedDocument,
                      self.controller === controller,
                      self.document.id == documentID,
                      self.document.filePath == filePath,
                      self.isCurrentMount(pdfView),
                      pdfView.document === mountedDocument,
                      (controller.pendingPulseJump ?? self.store.latestPulseJump)?.id == jump.id,
                      !controller.hasConsumedPulse(jump.id),
                      abs(jump.timestamp.timeIntervalSinceNow) < 5.0 else { return }
                controller.handlePulseJump(jump, in: self.store)
            }
        }

        func schedulePageCountReconciliation(for pdfView: PDFView, loadedDocument: PDFDocument) {
            let documentID = document.id
            let filePath = document.filePath
            let count = pdfView.readerPageCount
            guard count > 0 else { return }
            DispatchQueue.main.async { [weak self, weak pdfView, weak loadedDocument] in
                guard let self, let pdfView, let loadedDocument,
                      self.document.id == documentID, self.document.filePath == filePath,
                      self.isCurrentMount(pdfView), pdfView.document === loadedDocument else { return }
                if self.store.reconcileReaderPageCount(documentID: documentID, pageCount: count, expectedFilePath: filePath) {
                    self.document.pageCount = count
                    self.document.currentPage = min(count - 1, max(0, self.document.currentPage))
                }
                self.observeViewportChanges(in: pdfView)
                if self.isPrimary { self.controller?.refreshPrimaryTOC(in: self.store) }
                (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
            }
        }

        func observeViewportChanges(in pdfView: PDFView) {
            let clip = pdfView.documentView?.enclosingScrollView?.contentView
            guard observedViewportClip !== clip else { return }
            if let viewportObserver { NotificationCenter.default.removeObserver(viewportObserver) }
            viewportObserver = nil
            observedViewportClip = clip
            guard let clip else { return }
            clip.postsBoundsChangedNotifications = true
            viewportObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
            ) { [weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let view = pdfView as? MarginInteractivePDFView else { return }
                    if let doc = view.document {
                        PDFThemeFilterPipeline.noteInteractiveScroll(for: doc)
                    }
                    view.foldEdges.overlay?.needsDisplay = true
                    view.extendedNoteOverlay?.scheduleFrameUpdate()
                    view.recordViewportLocation()
                }
            }
        }

        func bindNotifications(to pdfView: PDFView) {
            unbindNotifications()
            notificationsAreBound = true
            observeSourceUpdates(for: pdfView)
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: .readerRevealExtendedPaper, object: store, queue: .main) { [weak pdfView] message in
                MainActor.assumeIsolated {
                    guard let note = message.userInfo?["note"] as? PDFExtendedNote else { return }
                    (pdfView as? MarginInteractivePDFView)?.revealExtendedPaper(note)
                }
            })
            observers.append(nc.addObserver(forName: .marginFlushNotebookVersion, object: store, queue: .main) { [weak pdfView] message in
                MainActor.assumeIsolated {
                    guard let request = message.userInfo?["request"] as? NotebookVersionEditFlush else { return }
                    (pdfView as? MarginInteractivePDFView)?.extendedNoteOverlay?.flushVersionDraft(request)
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView, self.isCurrentMount(pdfView),
                          let doc = pdfView.document, let page = pdfView.currentPage else { return }
                    // Relayout may publish a transient page before its saved destination is restored.
                    // Preserve both native selection and the floating selection session during that sync.
                    guard !self.isProgrammaticPageSync,
                          pdfView.bounds.width > 10, pdfView.bounds.height > 10,
                          (pdfView as? MarginInteractivePDFView)?.pendingInitialPageIndex == nil else { return }
                    guard page.document === doc, let idx = pdfView.readerPageIndex(for: page) else { return }
                    (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
                    let session = ReaderAnnotationSessionController.shared
                    if let pending = session.pendingSelection,
                       pending.documentID == self.document.id {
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
                    if self.isPrimary {
                        self.store.recordReaderProgress(documentID: self.document.id, pageIndex: idx)
                    } else if self.document.id != self.store.activeDocument?.id {
                        self.document.currentPage = idx
                        self.store.recordReaderProgress(documentID: self.document.id, pageIndex: idx)
                    }
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                MainActor.assumeIsolated {
                    guard let self, let pdfView, self.isCurrentMount(pdfView),
                          !self.isProgrammaticZoomSync,
                          pdfView.bounds.width > 10, pdfView.bounds.height > 10 else { return }
                    (pdfView as? MarginInteractivePDFView)?.fitsDocumentWidth = false
                    guard self.isPrimary else { return }
                    let s = Double(pdfView.scaleFactor)
                    guard s.isFinite else { return }
                    (pdfView as? MarginInteractivePDFView)?.recordViewportLocation()
                    self.zoomPublication?.cancel()
                    // Keep pinch-frame state in PDFKit. Publish/persist a settled zoom once,
                    // while lastSyncedStoreZoom continues to identify the previous store value.
                    let publication = DispatchWorkItem { [weak self, weak pdfView] in
                        guard let self, let pdfView, self.isCurrentMount(pdfView),
                              !self.isProgrammaticZoomSync,
                              abs(Double(pdfView.scaleFactor) - s) < 0.0001 else { return }
                        self.lastSyncedStoreZoom = s
                        if abs(self.store.readerZoomScale - s) > 0.01 {
                            self.store.readerZoomScale = s
                        }
                        self.zoomPublication = nil
                    }
                    self.zoomPublication = publication
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: publication)
                }
            })

            observers.append(nc.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self, weak pdfView] _ in
                Task { @MainActor in
                    guard let self, let pdfView, self.isPrimary,
                          self.isCurrentMount(pdfView), let ctrl = self.controller else { return }
                    guard let selection = pdfView.currentSelection else {
                        ctrl.clearActiveSelection()
                        return
                    }
                    let pieces = ReaderPDFSelectionContent.sourceContents(of: selection, in: pdfView)
                    guard let firstPage = pieces.first?.0, let pageIdx = pdfView.readerPageIndex(for: firstPage) else {
                        ctrl.clearActiveSelection()
                        return
                    }
                    let rects = pieces.flatMap { $0.1.rects }
                    ctrl.activeSelectedText = pdfView.readerFolds == nil
                        ? (selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                        : pieces.map { $0.1.text }.joined(separator: "\n")
                    ctrl.activeSelectionPageIndex = pageIdx
                    ctrl.activeSelectionBounds = rects.reduce(CGRect.null) { $0.union($1.cgRect) }
                    ctrl.activeSelectionPDFRects = rects
                }
            })
        }

        func unbindNotifications() {
            notificationsAreBound = false
            if let viewportObserver { NotificationCenter.default.removeObserver(viewportObserver) }
            viewportObserver = nil
            observedViewportClip = nil
            cancelSourceProbe()
            foldTask?.cancel()
            foldTask = nil
            foldInput = nil
            foldResult = nil
            sourceMetadataSubscription?.cancel()
            sourceMetadataSubscription = nil
            observedMetadataStore = nil
            preparedSource = nil
            loadedSourceRevision = nil
            scheduledPulseJumpID = nil
            zoomPublication?.cancel()
            zoomPublication = nil
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }
    }
}

// MARK: - Host Container NSView & Interactive Vector Overlay Subclass

/// Passive paper overlay: theme snapshots offscreen and local paper dimming when requested.
/// Dimming follows page geometry after the theme filter and never covers reader chrome.
private final class OffscreenPDFThemeSnapshotNSView: NSView {
    weak var pdfView: MarginInteractivePDFView?
    private var paperBrightness: CGFloat = 1
    private weak var observedDimmingPDFView: PDFView?
    private weak var observedDimmingClipView: NSClipView?
    private var dimmingObservers: [NSObjectProtocol] = []
    private var deferredMirrorWork: DispatchWorkItem?
    private static let mirrorSettleDelayMs: Int = 140

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Debounces offscreen mirror repaints during rapid `.prohibited` scroll ticks
    /// so live scroll stays on the fast PDFKit tile path while settled `cacheDisplay`
    /// screenshots always have a fresh, faithful themed backing store.
    func scheduleDeferredMirrorDisplay(immediate: Bool = false) {
        guard NSApp?.activationPolicy() == .prohibited || paperBrightness < 0.999 else { return }
        deferredMirrorWork?.cancel()
        if immediate {
            deferredMirrorWork = nil
            needsDisplay = true
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.deferredMirrorWork = nil
                self?.needsDisplay = true
            }
        }
        deferredMirrorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.mirrorSettleDelayMs), execute: work)
    }

    func updatePaperBrightness(_ brightness: Double) {
        let next = CGFloat(brightness.isFinite ? min(1, max(0.25, brightness)) : 1)
        if paperBrightness != next {
            paperBrightness = next
            needsDisplay = true
        }
        guard next < 1, let pdfView else {
            stopObservingDimming()
            return
        }
        let clipView = pdfView.documentView?.enclosingScrollView?.contentView
        guard observedDimmingPDFView !== pdfView || observedDimmingClipView !== clipView else { return }
        stopObservingDimming()
        observedDimmingPDFView = pdfView
        observedDimmingClipView = clipView
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            dimmingObservers.append(center.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
        if let clipView {
            clipView.postsBoundsChangedNotifications = true
            dimmingObservers.append(center.addObserver(
                forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            })
        }
    }

    func stopObservingDimming() {
        deferredMirrorWork?.cancel()
        deferredMirrorWork = nil
        for observer in dimmingObservers { NotificationCenter.default.removeObserver(observer) }
        dimmingObservers.removeAll()
        observedDimmingPDFView = nil
        observedDimmingClipView = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopObservingDimming() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func drawPaperDimming() {
        guard paperBrightness < 1, let pdfView, let document = pdfView.document,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let pages = pdfView.visiblePages.isEmpty
            ? (pdfView.currentPage.map { [$0] } ?? document.page(at: 0).map { [$0] } ?? [])
            : pdfView.visiblePages
        context.saveGState()
        context.clip(to: bounds)
        context.setFillColor(CGColor(gray: 0, alpha: 1 - paperBrightness))
        for page in pages {
            let pageRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let visiblePaper = convert(pageRect, from: pdfView).intersection(bounds)
            if !visiblePaper.isNull && !visiblePaper.isEmpty { context.fill(visiblePaper) }
        }
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        defer { drawPaperDimming() }
        // In live `.regular` user windows, `MarginThemedPDFPage.draw(with:to:)` renders directly into
        // PDFKit's Metal `PDFTileLayer` backing store. AppKit's `cacheDisplay(in:to:)` (used by
        // `.prohibited` headless `aexus-margin app screenshot`) does not composite Metal tile surfaces,
        // so mirror the themed page into the layer backing store in `.prohibited` headless mode
        // (debounced via `scheduleDeferredMirrorDisplay` so active scroll ticks never double-draw).
        guard NSApp?.activationPolicy() == .prohibited,
              let pdfView,
              let doc = pdfView.document,
              doc.pageCount > 0 else { return }

        let theme = pdfView.offscreenTheme
        let expansion = pdfView.offscreenMarginExpansion
        guard theme != .lightWhite || expansion.isActive else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: self.bounds)

        let palette = MarginTokens.palette(for: theme)
        if theme != .lightWhite {
            ctx.saveGState()
            ctx.setFillColor(palette.readerBackdrop.cgColor)
            ctx.fill(self.bounds)
            ctx.restoreGState()
        }

        let visiblePages: [PDFPage] = {
            let vp = pdfView.visiblePages
            if !vp.isEmpty { return vp }
            if let cur = pdfView.currentPage { return [cur] }
            if let p0 = doc.page(at: 0) { return [p0] }
            return []
        }()

        for page in visiblePages {
            let cropBox = page.bounds(for: pdfView.displayBox)
            guard cropBox.width > 4, cropBox.height > 4 else { continue }
            let rectInPDFView = pdfView.convert(cropBox, from: page)
            let rectInSelf = self.convert(rectInPDFView, from: pdfView)
            guard rectInSelf.intersects(self.bounds.insetBy(dx: -32, dy: -32)) else { continue }

            if theme != .lightWhite {
                ctx.saveGState()
                PDFThemeFilterPipeline.drawPaperSheetShadow(in: ctx, rect: rectInSelf, theme: theme)
                ctx.clip(to: rectInSelf)
                ctx.translateBy(x: rectInSelf.minX, y: rectInSelf.minY)
                ctx.scaleBy(x: rectInSelf.width / cropBox.width, y: rectInSelf.height / cropBox.height)
                ctx.translateBy(x: -cropBox.minX, y: -cropBox.minY)
                page.draw(with: pdfView.displayBox, to: ctx)
                ctx.restoreGState()
                PDFThemeFilterPipeline.drawPaperSheetHairline(in: ctx, rect: rectInSelf, theme: theme)
            }

            if expansion.isActive {
                ctx.saveGState()
                let rotated = abs(page.rotation % 180) == 90
                let scaleX = rectInSelf.width / max(1, rotated ? cropBox.height : cropBox.width)
                let scaleY = rectInSelf.height / max(1, rotated ? cropBox.width : cropBox.height)
                let sepCG = palette.divider.cgColor
                let zoneTintCG = palette.primaryText.withOpacity(0.02).cgColor
                ctx.setStrokeColor(sepCG)
                ctx.setLineWidth(MarginTokens.Stroke.hairline)
                ctx.setLineDash(phase: 0, lengths: [4.5, 3.2])
                let visibleMargins = PageMarginExpansion(
                    left: expansion.left * scaleX, right: expansion.right * scaleX,
                    top: expansion.top * scaleY, bottom: expansion.bottom * scaleY)
                for zone in ReaderPDFGeometry.marginZones(in: rectInSelf, margins: visibleMargins) {
                    ctx.setFillColor(zoneTintCG)
                    ctx.fill(zone.rect)
                    ctx.move(to: zone.separatorStart)
                    ctx.addLine(to: zone.separatorEnd)
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }
    }
}

private final class PDFPageGuideOverlayNSView: NSView {
    weak var pdfView: MarginInteractivePDFView? {
        didSet { attachObservers() }
    }
    private var observerTokens: [NSObjectProtocol] = []

    deinit {
        detachObservers()
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func detachObservers() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll(keepingCapacity: true)
    }

    private func attachObservers() {
        detachObservers()
        guard let pdfView else { return }
        let center = NotificationCenter.default
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.needsDisplay = true
                self?.pdfView?.extendedNoteOverlay?.scheduleFrameUpdate()
            }
        }
        observerTokens.append(center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main, using: repaint))
        observerTokens.append(center.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main, using: repaint))
        observerTokens.append(center.addObserver(forName: .PDFViewDisplayModeChanged, object: pdfView, queue: .main, using: repaint))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView else { return }
        if let folds = pdfView.foldPresentation {
            let color = pdfView.coordinator.map { PDFThemeFilterPipeline.paperBackgroundRGBA(for: $0.store.theme).nsColor } ?? .white
            color.setFill()
            for page in pdfView.visiblePages {
                guard let slot = folds.slot(for: page), slot.marginWidth > 0, let crop = slot.crop else { continue }
                let full = convert(pdfView.convert(page.bounds(for: .cropBox), from: page), from: pdfView)
                let source = convert(pdfView.convert(crop, from: page), from: pdfView)
                CGRect(x: source.maxX, y: full.minY, width: max(0, full.maxX - source.maxX), height: full.height).fill()
            }
        }
        if let context = NSGraphicsContext.current?.cgContext { pdfView.foldEdges.draw(in: pdfView, to: context) }
        pdfView.extendTool.draw(in: self, for: pdfView)
        guard pdfView.displayMode == .twoUp || pdfView.displayMode == .twoUpContinuous else { return }
        let isDark = pdfView.coordinator.map { MarginTokens.palette(for: $0.store.theme).isDark } ?? false
        let seamColor = isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.14)
        seamColor.setFill()

        // Find adjacent side-by-side visible pages to place the 1pt spine seam exactly between them.
        let pageRects: [CGRect] = pdfView.visiblePages.map { page in
            let pageBox = page.bounds(for: pdfView.displayBox)
            let inPDF = pdfView.convert(pageBox, from: page)
            return convert(inPDF, from: pdfView)
        }.filter { !$0.isNull && !$0.isEmpty }

        var drawn = false
        if pageRects.count >= 2 {
            // Pair pages sharing a horizontal band (left page + right page).
            let sorted = pageRects.sorted { $0.minX < $1.minX }
            for i in 0..<sorted.count {
                let left = sorted[i]
                for j in (i + 1)..<sorted.count {
                    let right = sorted[j]
                    let vOverlap = min(left.maxY, right.maxY) - max(left.minY, right.minY)
                    guard vOverlap > min(left.height, right.height) * 0.45,
                          right.minX >= left.maxX - 2 else { continue }
                    let seamX = floor((left.maxX + right.minX) * 0.5)
                    let minY = max(0, min(left.minY, right.minY))
                    let maxY = min(bounds.height, max(left.maxY, right.maxY))
                    if maxY > minY {
                        CGRect(x: seamX, y: minY, width: 1.0, height: maxY - minY).fill(using: .sourceOver)
                        drawn = true
                    }
                    break
                }
            }
        }
        if !drawn && pageRects.count >= 2 {
            let seamX = floor(bounds.midX)
            CGRect(x: seamX, y: 0, width: 1.0, height: bounds.height).fill(using: .sourceOver)
        }
    }
}

private final class PDFHostWrapperNSView: NSView {
    private(set) var pdfView: MarginInteractivePDFView?
    fileprivate(set) var offscreenThemeMirror: OffscreenPDFThemeSnapshotNSView?
    private(set) var pageGuides: PDFPageGuideOverlayNSView?
    private(set) var pulseOverlay: PDFPulseOverlayNSView?
    let extendedNotes = ReaderPDFExtendedNoteOverlay()
    var onMoveToWindow: ((NSWindow?) -> Void)?
    var onRefreshThemeFilters: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?(window)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onRefreshThemeFilters?()
        DispatchQueue.main.async { [weak self] in
            self?.onRefreshThemeFilters?()
        }
    }

    override func layout() {
        super.layout()
        onRefreshThemeFilters?()
        if let brightness = pdfView?.coordinator?.store.readerBrightness {
            offscreenThemeMirror?.updatePaperBrightness(brightness)
            offscreenThemeMirror?.scheduleDeferredMirrorDisplay(immediate: brightness < 0.999)
        }
        pageGuides?.needsDisplay = true
        extendedNotes.scheduleFrameUpdate()
    }

    func install(pdfView: MarginInteractivePDFView, pulseOverlay: PDFPulseOverlayNSView) {
        let mirror = OffscreenPDFThemeSnapshotNSView()
        mirror.pdfView = pdfView
        let guides = PDFPageGuideOverlayNSView()
        guides.pdfView = pdfView
        pdfView.foldEdges.overlay = guides
        self.pdfView = pdfView
        self.offscreenThemeMirror = mirror
        self.pageGuides = guides
        self.pulseOverlay = pulseOverlay
        extendedNotes.identifier = NSUserInterfaceItemIdentifier("reader.extendedNoteOverlay")
        pdfView.extendedNoteOverlay = extendedNotes

        pdfView.translatesAutoresizingMaskIntoConstraints = false
        mirror.translatesAutoresizingMaskIntoConstraints = false
        guides.translatesAutoresizingMaskIntoConstraints = false
        pulseOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pdfView)
        addSubview(mirror)
        addSubview(guides)
        addSubview(pulseOverlay)
        extendedNotes.frame = bounds
        extendedNotes.autoresizingMask = [.width, .height]
        addSubview(extendedNotes)

        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: bottomAnchor),

            mirror.leadingAnchor.constraint(equalTo: leadingAnchor),
            mirror.trailingAnchor.constraint(equalTo: trailingAnchor),
            mirror.topAnchor.constraint(equalTo: topAnchor),
            mirror.bottomAnchor.constraint(equalTo: bottomAnchor),

            guides.leadingAnchor.constraint(equalTo: leadingAnchor),
            guides.trailingAnchor.constraint(equalTo: trailingAnchor),
            guides.topAnchor.constraint(equalTo: topAnchor),
            guides.bottomAnchor.constraint(equalTo: bottomAnchor),

            pulseOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            pulseOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            pulseOverlay.topAnchor.constraint(equalTo: topAnchor),
            pulseOverlay.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

/// Native AppKit `PDFView` subclass that renders 16-color Excerpts, Recall Mode masks,
/// MarginNote page-margin card link badges, and vector `PageAnnotation` strokes at 120Hz,
/// and handles interactive Rect/Lasso/Vision-OCR excerpting & Pen/Highlighter/Shape/Eraser drawing.
@MainActor
final class MarginInteractivePDFView: PDFView, NSDraggingSource {
    var foldPresentation: ReaderPDFFoldPresentation?
    let foldEdges = ReaderPDFFoldEdges()
    let extendTool = ReaderExtendedNoteTool()
    weak var extendedNoteOverlay: ReaderPDFExtendedNoteOverlay?
    private var pressedNote: (draft: PDFExtendedNote, point: CGPoint)?
    private var handPageDrag: (point: CGPoint, selection: VirtualPDFSelection)?
    fileprivate weak var coordinator: NativeHighPerformancePDFContainer.Coordinator?
    fileprivate var pendingInitialPageIndex: Int?
    private var lastLayoutSize: CGSize = .zero
    private var applyingWidthFit = false
    var fitsDocumentWidth = true

    // Interruptible 120Hz display-synchronized zoom ease state (discrete shortcuts & smartMagnify)
    private var zoomAnimationTimer: Timer?
    private var zoomAnimationStartTime: CFTimeInterval = 0
    private var zoomAnimationStartScale: CGFloat = 1.0
    private var zoomAnimationTargetScale: CGFloat?
    private var zoomAnimationAnchor: CGPoint = .zero
    private var zoomAnimationEndsInWidthFit = false

    private static let comfortableDefaultFitMaxScale: CGFloat = 1.32
    private static let comfortableDefaultFitMinPaperWidth: CGFloat = 420

    override var document: PDFDocument? {
        get { super.document }
        set {
            // Cancel any pending PDFKit delayed performs (e.g. `-[PDFView _axPostPageChangeNotification:]`)
            // before replacing or clearing the document so a queued accessibility timer cannot index
            // into a stale or replaced page array with `NSNotFound` (`NSRangeException`).
            NSObject.cancelPreviousPerformRequests(withTarget: self)
            super.document = newValue
            if newValue == nil {
                NSObject.cancelPreviousPerformRequests(withTarget: self)
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            NSObject.cancelPreviousPerformRequests(withTarget: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private var shouldAnimateZoom: Bool {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        guard NSApp?.activationPolicy() != .prohibited, (window?.isVisible ?? false) else { return false }
        return true
    }

    func cancelAnimatedZoom() {
        zoomAnimationTimer?.invalidate()
        zoomAnimationTimer = nil
        zoomAnimationTargetScale = nil
        zoomAnimationEndsInWidthFit = false
    }

    /// Discrete zoom commands (`⌘+`, `⌘-`, `⌘9`, toolbar buttons, `smartMagnify`) ease smoothly
    /// over `MarginTokens.Motion.zoomEaseDuration` around the anchor point; settles immediately in
    /// Reduce Motion or headless/prohibited mode.
    func animateAnchoredZoom(_ requestedScale: CGFloat, at proposedAnchor: CGPoint, endsInWidthFit: Bool = false) {
        let target = CGFloat(ReaderZoomLimits.clamp(Double(requestedScale)))
        guard target.isFinite else { return }
        if !shouldAnimateZoom {
            cancelAnimatedZoom()
            applyAnchoredZoom(target, at: proposedAnchor)
            if endsInWidthFit { fitsDocumentWidth = true }
            return
        }
        guard abs(target - scaleFactor) > 0.0005 else {
            cancelAnimatedZoom()
            if endsInWidthFit { fitsDocumentWidth = true }
            return
        }
        zoomAnimationTimer?.invalidate()
        zoomAnimationStartTime = CACurrentMediaTime()
        zoomAnimationStartScale = scaleFactor
        zoomAnimationTargetScale = target
        zoomAnimationAnchor = bounds.contains(proposedAnchor)
            ? proposedAnchor : CGPoint(x: bounds.midX, y: bounds.midY)
        zoomAnimationEndsInWidthFit = endsInWidthFit

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepAnimatedZoom()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        zoomAnimationTimer = timer
    }

    private func stepAnimatedZoom() {
        guard let target = zoomAnimationTargetScale else {
            cancelAnimatedZoom()
            return
        }
        let duration = max(0.05, MarginTokens.Motion.zoomEaseDuration)
        let elapsed = CACurrentMediaTime() - zoomAnimationStartTime
        let progress = min(1.0, max(0.0, elapsed / duration))
        // Cubic ease-out for Apple-native deceleration
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let interpolated = zoomAnimationStartScale + (target - zoomAnimationStartScale) * CGFloat(eased)
        let finishInWidthFit = zoomAnimationEndsInWidthFit

        if progress >= 1.0 || abs(target - interpolated) <= 0.0005 {
            cancelAnimatedZoom()
            applyAnchoredZoom(target, at: zoomAnimationAnchor)
            if finishInWidthFit { fitsDocumentWidth = true }
        } else {
            applyAnchoredZoom(interpolated, at: zoomAnimationAnchor)
        }
    }

    /// Base scale for relative discrete zoom steps (accumulates cleanly on rapid `⌘+`/`⌘-` taps).
    var effectiveDiscreteZoomBaseScale: CGFloat {
        zoomAnimationTargetScale ?? scaleFactor
    }

    struct NoteReflowAnchor {
        let note: PDFExtendedNote
        let source: CGPoint
        let viewport: CGPoint
    }

    func noteReflowAnchor(from old: [PDFExtendedNote], to new: [PDFExtendedNote]) -> NoteReflowAnchor? {
        let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let removed = Set(old.map(\.id)).subtracting(new.map(\.id))
        let changes = new.filter { previous[$0.id] != $0 } + old.filter { removed.contains($0.id) }
        for note in changes {
            guard let page = readerSourceDocument?.page(at: note.pageIndex) else { continue }
            let media = page.bounds(for: .mediaBox)
            let source = CGPoint(x: media.minX + note.anchor.x * media.width, y: media.minY + note.anchor.y * media.height)
            let viewport: CGPoint
            if let paper = readerFolds?.paperPosition(note, in: self), paper.frame.intersects(bounds) {
                viewport = CGPoint(x: max(bounds.minX, min(bounds.maxX, paper.frame.midX)),
                                   y: max(bounds.minY, min(bounds.maxY, paper.frame.midY)))
            } else if let fragment = readerPage(at: note.pageIndex, containing: CGRect(origin: source, size: CGSize(width: 1, height: 1))) {
                viewport = convert(source, from: fragment)
                if !bounds.contains(viewport) { continue }
            } else { continue }
            return .init(note: note, source: source, viewport: viewport)
        }
        return nil
    }

    func restoreNoteReflow(_ anchor: NoteReflowAnchor) -> Bool {
        let paper = readerFolds?.paperPosition(anchor.note, in: self)
        guard let page = paper?.page ?? readerPage(at: anchor.note.pageIndex, containing: CGRect(origin: anchor.source, size: CGSize(width: 1, height: 1))),
              let scroll = nativeContentScrollView else { return false }
        if !visiblePages.contains(page) { super.go(to: page) }
        layoutDocumentView()
        let actual: CGPoint
        if let rect = readerFolds?.paperPosition(anchor.note, in: self)?.frame { actual = CGPoint(x: rect.midX, y: rect.midY) }
        else { actual = convert(anchor.source, from: page) }
        let clip = scroll.contentView
        let from = clip.convert(actual, from: self), to = clip.convert(anchor.viewport, from: self)
        var target = clip.bounds
        target.origin.y += from.y - to.y
        if abs(target.origin.y - clip.bounds.origin.y) > 0.5 {
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        extendedNoteOverlay?.scheduleFrameUpdate()
        return true
    }

    func beginManualZoom() {
        fitsDocumentWidth = false
        autoScales = false
    }

    func fitDocumentToWidth(animated: Bool = false) {
        if animated, let target = computeWidthFitTargetScale() {
            animateAnchoredZoom(target, at: CGPoint(x: bounds.midX, y: bounds.midY), endsInWidthFit: true)
            return
        }
        cancelAnimatedZoom()
        let saved = currentDestination.flatMap { destination -> PDFDestination? in
            guard let page = destination.page,
                  destination.point.x.isFinite, destination.point.y.isFinite else { return nil }
            return PDFDestination(page: page, at: destination.point)
        }
        fitsDocumentWidth = true
        applyWidthFitIfNeeded()
        if let saved { go(to: saved) }
    }

    /// Default page entry follows the displayed top-left, including CropBox origins
    /// and page rotation. Explicit saved viewport destinations deliberately bypass this.
    func goToVisualPageStart(_ page: PDFPage) {
        guard page.document === document else { return }
        // Paginated layouts may not have mounted the target page yet.
        super.go(to: page)
        layoutDocumentView()
        let pageBounds = page.bounds(for: displayBox)
        guard ReaderPDFGeometry.isUsable(pageBounds) else { return }
        let displayedBounds = convert(pageBounds, from: page)
        guard ReaderPDFGeometry.isUsable(displayedBounds) else { return }
        let displayedStart = CGPoint(
            x: displayedBounds.minX,
            y: isFlipped ? displayedBounds.minY : displayedBounds.maxY)
        let pageStart = convert(displayedStart, to: page)
        guard pageStart.x.isFinite, pageStart.y.isFinite else { return }
        super.go(to: PDFDestination(page: page, at: pageStart))
    }

    /// View history is a transient value; scrolling never writes a PDF or a database row here.
    func recordViewportLocation() {
        syncPrimaryProgressAndTelemetry(force: false)
    }

    func syncPrimaryProgressAndTelemetry(force: Bool, updateProgress: Bool = true) {
        guard let coordinator, coordinator.isCurrentMount(self),
              force || (!coordinator.isProgrammaticPageSync && !coordinator.isProgrammaticZoomSync),
              force || pendingInitialPageIndex == nil,
              bounds.width > 10, bounds.height > 10,
              let document,
              scaleFactor.isFinite else { return }

        let destination = currentDestination
        let centerPage = page(for: CGPoint(x: bounds.midX, y: bounds.midY), nearest: true)
        guard let page = centerPage ?? destination?.page ?? currentPage ?? document.page(at: 0),
              page.document === document,
              let index = readerPageIndex(for: page) else { return }
        let count = readerPageCount

        if let destination, destination.point.x.isFinite, destination.point.y.isFinite,
           foldPresentation?.slot(for: page)?.isSource ?? true {
            coordinator.store.recordReaderViewport(documentID: coordinator.document.id, pageIndex: index,
                anchor: ReaderViewportAnchor(kind: "pdf", x: destination.point.x, y: destination.point.y, zoom: scaleFactor))
        }

        if coordinator.isPrimary {
            let docID = coordinator.document.id
            if updateProgress && coordinator.store.activePageIndex != index {
                if force {
                    let prevSync = coordinator.isProgrammaticPageSync
                    coordinator.isProgrammaticPageSync = true
                    coordinator.store.activePageIndex = index
                    coordinator.store.recordReaderProgress(documentID: docID, pageIndex: index)
                    coordinator.isProgrammaticPageSync = prevSync
                } else {
                    let openID = coordinator.store.explicitReaderOpenID
                    let observedStorePage = coordinator.store.activePageIndex
                    DispatchQueue.main.async { [weak self, weak coordinator] in
                        guard let self, let coordinator, coordinator.isCurrentMount(self),
                              self.document === document, coordinator.document.id == docID,
                              coordinator.store.explicitReaderOpenID == openID,
                              coordinator.store.activePageIndex != index else { return }
                        if openID != nil {
                            guard coordinator.store.activePageIndex == observedStorePage,
                                  let visible = self.page(for: CGPoint(x: self.bounds.midX, y: self.bounds.midY), nearest: true),
                                  self.readerPageIndex(for: visible) == index else { return }
                        }
                        let prevSync = coordinator.isProgrammaticPageSync
                        coordinator.isProgrammaticPageSync = true
                        coordinator.store.activePageIndex = index
                        coordinator.store.recordReaderProgress(documentID: docID, pageIndex: index)
                        coordinator.isProgrammaticPageSync = prevSync
                    }
                }
            }
            if let scroll = documentView?.enclosingScrollView, let content = scroll.documentView {
                let height = scroll.contentView.bounds.height
                let minY = content.bounds.minY
                let maximum = max(0, content.bounds.height - height)
                let rawY = scroll.contentView.bounds.origin.y - minY
                let y = min(maximum, max(0, content.isFlipped ? rawY : maximum - rawY))
                MarginLiveTelemetryBridge.shared.updateViewport(LiveViewportTelemetry(
                    documentID: coordinator.document.id, format: "pdf", pageIndex: index, pageCount: count,
                    scrollY: Double(y), scrollableHeight: Double(maximum), viewportHeight: Double(height),
                    scrollFraction: maximum > 0 ? Double(y / maximum) : 0,
                    isAtCover: index == 0 && y < 1, canScrollUp: index > 0 || y > 1,
                    canScrollDown: index + 1 < count || y < maximum - 1,
                    zoomScale: Double(scaleFactor), displayMode: coordinator.store.readerDisplayMode.rawValue, source: "renderer"
                ))
            }
        }
    }

    func restoreViewportLocation(_ anchor: ReaderViewportAnchor, on page: PDFPage) {
        guard anchor.kind == "pdf", page.document === document else { return }
        let previousPageSync = coordinator?.isProgrammaticPageSync ?? false
        let previousZoomSync = coordinator?.isProgrammaticZoomSync ?? false
        coordinator?.isProgrammaticPageSync = true
        coordinator?.isProgrammaticZoomSync = true
        beginManualZoom()
        scaleFactor = CGFloat(ReaderZoomLimits.clamp(anchor.zoom))
        layoutDocumentView()
        go(to: PDFDestination(page: page, at: CGPoint(x: anchor.x, y: anchor.y)))
        if let coordinator, coordinator.isPrimary {
            coordinator.lastSyncedStoreZoom = Double(scaleFactor)
            if abs(coordinator.store.readerZoomScale - Double(scaleFactor)) > 0.001 {
                coordinator.store.readerZoomScale = Double(scaleFactor)
            }
        }
        coordinator?.isProgrammaticPageSync = previousPageSync
        coordinator?.isProgrammaticZoomSync = previousZoomSync
        recordViewportLocation()
    }

    private func computeWidthFitTargetScale() -> CGFloat? {
        guard bounds.width > 10,
              let document, let page = currentPage ?? document.page(at: 0) else { return nil }
        func displayedWidth(of page: PDFPage) -> CGFloat {
            let box = page.bounds(for: displayBox)
            return abs(page.rotation % 180) == 90 ? box.height : box.width
        }
        var paperWidth = displayedWidth(of: page)
        let isTwoUp = (displayMode == .twoUp || displayMode == .twoUpContinuous)
        if isTwoUp {
            let index = document.index(for: page)
            let companion = displaysAsBook
                ? (index.isMultiple(of: 2) ? index - 1 : index + 1)
                : (index.isMultiple(of: 2) ? index + 1 : index - 1)
            if companion >= 0, companion < document.pageCount,
               let other = document.page(at: companion) {
                paperWidth += displayedWidth(of: other)
            }
        }
        guard paperWidth > 1 else { return nil }
        let horizontalPadding: CGFloat = bounds.width >= 980 ? 32 : 0
        let available = max(1, bounds.width - pageBreakMargins.left - pageBreakMargins.right - horizontalPadding)
        var rawScale = available / paperWidth
        // On wide standalone windows, cap comfortable default single-page fit so standard US Letter / A4
        // pages never stretch into a 235% billboard; narrow/split panes still fit edge-to-edge cleanly.
        if !isTwoUp && paperWidth >= Self.comfortableDefaultFitMinPaperWidth {
            rawScale = min(rawScale, Self.comfortableDefaultFitMaxScale)
        }
        return CGFloat(ReaderZoomLimits.clamp(Double(rawScale)))
    }

    /// PDFKit's autoScales fits a complete page inside the viewport. The reader
    /// instead starts with comfortable bounded width fit and keeps that width while
    /// its split changes. A user zoom immediately leaves this fitting mode.
    func applyWidthFitIfNeeded() {
        guard fitsDocumentWidth, !applyingWidthFit,
              let target = computeWidthFitTargetScale() else { return }
        autoScales = false
        guard abs(scaleFactor - target) > 0.001 else { return }

        applyingWidthFit = true
        let previousZoomSync = coordinator?.isProgrammaticZoomSync ?? false
        let previousPageSync = coordinator?.isProgrammaticPageSync ?? false
        coordinator?.isProgrammaticZoomSync = true
        coordinator?.isProgrammaticPageSync = true
        scaleFactor = target
        layoutDocumentView()
        coordinator?.isProgrammaticZoomSync = previousZoomSync
        coordinator?.isProgrammaticPageSync = previousPageSync
        applyingWidthFit = false
    }

    private var pendingWidthFitWorkItem: DispatchWorkItem?
    private var lastBoundsResizeTimestamp: CFTimeInterval = 0
    private var coalescedResizeDestination: PDFDestination?

    private func scheduleCoalescedWidthFit(preserving destination: PDFDestination?) {
        if coalescedResizeDestination == nil, let destination {
            coalescedResizeDestination = destination
        }
        pendingWidthFitWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window != nil else { return }
                self.pendingWidthFitWorkItem = nil
                let restored = self.coalescedResizeDestination
                self.coalescedResizeDestination = nil
                let prevPageSync = self.coordinator?.isProgrammaticPageSync ?? false
                if restored != nil {
                    self.coordinator?.isProgrammaticPageSync = true
                }
                self.applyWidthFitIfNeeded()
                if let restored {
                    self.layoutDocumentView()
                    self.go(to: restored)
                }
                if restored != nil {
                    self.coordinator?.isProgrammaticPageSync = prevPageSync
                }
            }
        }
        pendingWidthFitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(55), execute: work)
    }

    override func layout() {
        let widthDelta = abs(bounds.width - lastLayoutSize.width)
        let heightDelta = abs(bounds.height - lastLayoutSize.height)
        let sizeChanged = widthDelta > 0.5 || heightDelta > 0.5
        let initialPage = pendingInitialPageIndex
        let savedDestination: PDFDestination? = {
            guard initialPage == nil, sizeChanged,
                  lastLayoutSize.width > 10, lastLayoutSize.height > 10,
                  let destination = currentDestination, let page = destination.page,
                  page.document === document,
                  destination.point.x.isFinite, destination.point.y.isFinite else { return nil }
            return PDFDestination(page: page, at: destination.point)
        }()
        let preservesPosition = initialPage != nil || savedDestination != nil
        let prevPageSync = coordinator?.isProgrammaticPageSync ?? false
        if preservesPosition {
            coordinator?.isProgrammaticPageSync = true
        }
        super.layout()

        if bounds.width > 10, bounds.height > 10 {
            let hadPriorLayout = lastLayoutSize.width > 10 && lastLayoutSize.height > 10
            lastLayoutSize = bounds.size
            if initialPage != nil {
                pendingWidthFitWorkItem?.cancel()
                pendingWidthFitWorkItem = nil
                coalescedResizeDestination = nil
                applyWidthFitIfNeeded()
            } else if sizeChanged {
                let now = CACurrentMediaTime()
                let isAnimatingWidthStep = hadPriorLayout
                    && widthDelta > 0.5
                    && (inLiveResize || (now - lastBoundsResizeTimestamp) < 0.09 || widthDelta < 60.0)
                lastBoundsResizeTimestamp = now
                if isAnimatingWidthStep && fitsDocumentWidth {
                    // Coalesce width-fit tile invalidations while TOC drawer / split animations run.
                    scheduleCoalescedWidthFit(preserving: savedDestination)
                } else {
                    pendingWidthFitWorkItem?.cancel()
                    pendingWidthFitWorkItem = nil
                    coalescedResizeDestination = nil
                    applyWidthFitIfNeeded()
                    if let savedDestination {
                        self.layoutDocumentView()
                        self.go(to: savedDestination)
                    }
                }
            }
            if let targetIdx = initialPage, let doc = self.document {
                pendingInitialPageIndex = nil
                self.layoutDocumentView()
                if targetIdx >= 0, targetIdx < doc.pageCount, let page = doc.page(at: targetIdx) {
                    self.goToVisualPageStart(page)
                }
            }
            if let coord = coordinator, coord.isPrimary, self.window != nil {
                coord.schedulePendingPulseReplay(for: self)
            }
            if let coord = coordinator, coord.isPrimary, self.autoScales {
                let s = Double(self.scaleFactor)
                coord.lastSyncedStoreZoom = s
                if abs(coord.store.readerZoomScale - s) > 0.01 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self,
                              self.autoScales,
                              let currentCoordinator = self.coordinator,
                              currentCoordinator.isPrimary,
                              currentCoordinator.controller?.primaryPDFView === self,
                              currentCoordinator.document.id == currentCoordinator.store.activeDocument?.id else { return }
                        let currentScale = Double(self.scaleFactor)
                        guard currentScale.isFinite else { return }
                        currentCoordinator.lastSyncedStoreZoom = currentScale
                        if abs(currentCoordinator.store.readerZoomScale - currentScale) > 0.01 {
                            currentCoordinator.store.readerZoomScale = currentScale
                        }
                    }
                }
            }
        }
        if preservesPosition {
            coordinator?.isProgrammaticPageSync = prevPageSync
        }
    }

    private var overlayDocumentID: String?
    private var sourceExcerpts: [Excerpt] = []
    private var sourceAnnotations: [PageAnnotation] = []
    private var excerptsByPage: [Int: [Excerpt]] = [:]
    private var annotationsByPage: [Int: [PageAnnotation]] = [:]
    private var inkLayers = ReaderInkLayerState()
    private var recallMaskEnabled: Bool = false
    private var revealedMaskIDs: Set<String> = []
    private var toolMode: ReaderToolMode = .selectText
    private var activeColorIndex: Int = 0
    private var currentTheme: ThemePreset = .lightWhite
    private var preserveImageColors: Bool = true
    private var excerptFillStyle: MN4ExcerptFillStyle = .borderAndFill
    private var activeMarginExpansion: PageMarginExpansion = .none
    private var externalOverlayActive: Bool = false

    fileprivate var offscreenTheme: ThemePreset { currentTheme }
    fileprivate var offscreenPreserveImageColors: Bool { preserveImageColors }
    fileprivate var offscreenMarginExpansion: PageMarginExpansion { activeMarginExpansion }

    // Active drag state in PDF page coordinates
    private var activeDragPage: PDFPage?
    private var activeDragPageIndex: Int = 0
    private var dragStartPDFPoint: CGPoint?
    private var dragCurrentPDFPoint: CGPoint?
    private var dragPDFPoints: [CGPoint] = []
    private var panStartViewPoint: CGPoint?

    func syncOverlayData(
        documentID: String? = nil,
        excerpts: [Excerpt],
        annotations: [PageAnnotation],
        inkLayers: ReaderInkLayerState = .init(),
        recallMaskEnabled: Bool,
        revealedMaskIDs: Set<String>,
        toolMode: ReaderToolMode,
        activeColorIndex: Int,
        theme: ThemePreset,
        preserveImageColors: Bool,
        excerptFillStyle: MN4ExcerptFillStyle,
        activeMarginExpansion: PageMarginExpansion,
        externalOverlayActive: Bool
    ) {
        // Swift arrays share storage until mutation. Page/zoom publications can reuse both indexes.
        let changedDocument = overlayDocumentID != documentID
        if changedDocument || sourceExcerpts != excerpts {
            sourceExcerpts = excerpts
            excerptsByPage = Dictionary(grouping: excerpts.lazy.filter { documentID == nil || $0.documentID == documentID },
                                        by: \.pageIndex)
        }
        if changedDocument || sourceAnnotations != annotations {
            sourceAnnotations = annotations
            annotationsByPage = Dictionary(grouping: annotations.lazy.filter { documentID == nil || $0.documentID == documentID },
                                           by: \.pageIndex)
        }
        overlayDocumentID = documentID
        self.inkLayers = inkLayers
        self.recallMaskEnabled = recallMaskEnabled
        self.revealedMaskIDs = revealedMaskIDs
        self.toolMode = toolMode
        self.activeColorIndex = activeColorIndex
        self.currentTheme = theme
        self.preserveImageColors = preserveImageColors
        self.excerptFillStyle = excerptFillStyle
        self.activeMarginExpansion = activeMarginExpansion
        self.externalOverlayActive = externalOverlayActive
        self.needsDisplay = true
        self.documentView?.needsDisplay = true
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        // Paper theming is rendered directly inside `MarginThemedPDFPage.draw(with:to:)`,
        // which runs inside macOS 14+ PDFKit Metal tile backing stores as well as offscreen snapshots.
        super.draw(page, to: context)
    }

    override func drawPagePost(_ page: PDFPage, to context: CGContext) {
        super.drawPagePost(page, to: context)

        // PDFKit explicitly supplies VIEW-space here (PDFView.h), unlike drawPage.
        // Every custom rect/stroke below is stored in unrotated PDF page coordinates.
        // Three observed points include live crop, rotation, zoom and scroll offsets.
        let origin = convert(CGPoint.zero, from: page)
        let xAxis = convert(CGPoint(x: 1, y: 0), from: page)
        let yAxis = convert(CGPoint(x: 0, y: 1), from: page)
        let pageTransform = CGAffineTransform(
            a: xAxis.x - origin.x, b: xAxis.y - origin.y,
            c: yAxis.x - origin.x, d: yAxis.y - origin.y,
            tx: origin.x, ty: origin.y)
        guard [pageTransform.a, pageTransform.b, pageTransform.c, pageTransform.d,
               pageTransform.tx, pageTransform.ty].allSatisfy(\.isFinite),
              abs(pageTransform.a * pageTransform.d - pageTransform.b * pageTransform.c) > 0.000001 else { return }
        context.saveGState()
        context.concatenate(pageTransform)
        defer { context.restoreGState() }

        if foldPresentation?.slot(for: page)?.isSource == false { return }

        // Subtle Retina hairline around each PDF page so paper edges separate cleanly from the canvas across all 5 themes.
        do {
            let cropBox = page.bounds(for: self.displayBox)
            let palette = MarginTokens.palette(for: currentTheme)
            context.saveGState()
            context.setStrokeColor(palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.45).cgColor)
            context.setLineWidth(MarginTokens.Stroke.hairline / max(0.01, scaleFactor))
            context.stroke(cropBox)
            context.restoreGState()
        }

        // Draw authentic MarginNote 4 `Extend` (`页边留白`) dashed margin separator & subtle note-zone tint
        if activeMarginExpansion.isActive {
            let cropBox = page.bounds(for: self.displayBox)
            let palette = MarginTokens.palette(for: currentTheme)
            let sepCG = palette.divider.cgColor
            let zoneTintCG = palette.primaryText.withOpacity(0.02).cgColor

            context.saveGState()
            context.setStrokeColor(sepCG)
            context.setLineWidth(MarginTokens.Stroke.hairline / max(0.01, scaleFactor))
            context.setLineDash(phase: 0, lengths: [4.5, 3.2])

            let margins = SmartCropEngine.pageSpaceMargins(activeMarginExpansion, rotation: page.rotation)
            for zone in ReaderPDFGeometry.marginZones(in: cropBox, margins: margins) {
                context.setFillColor(zoneTintCG)
                context.fill(zone.rect)
                context.move(to: zone.separatorStart)
                context.addLine(to: zone.separatorEnd)
                context.strokePath()
            }
            context.restoreGState()
        }

        // When M4's 120Hz `ReaderPDFAnnotationSlotOverlayView` is mounted on the primary pane,
        // let the overlay draw excerpts/ink once to avoid double-opacity blending; keep drawing when standalone.
        guard !externalOverlayActive, let pageIdx = readerPageIndex(for: page) else { return }
        if foldPresentation != nil { context.clip(to: readerSourceCrop(for: page)) }
        let mediaBounds = readerMediaBox(for: page)

        context.saveGState()

        // Visibility changes only painting; saved records and live editing remain intact.
        let showsPersistedAnnotations = coordinator?.store.readerShowsAnnotations ?? true

        // 1. Render persisted Excerpt highlights, Recall Masks & Margin Card Badges
        if showsPersistedAnnotations, let pageExcerpts = excerptsByPage[pageIdx] {
            let isDarkTheme = MarginTokens.palette(for: currentTheme).isDark
            for ex in pageExcerpts {
                let swatch = MarginTokens.swatch(ex.colorIndex)
                let isMasked = recallMaskEnabled && !revealedMaskIDs.contains(ex.id)
                let calibratedFill = MarginTokens.readerHighlightFill(
                    colorIndex: ex.colorIndex,
                    theme: currentTheme,
                    selected: excerptFillStyle == .fillOnly
                )
                let lineRects = ReaderPDFGeometry.tightPerLineRects(
                    for: ex.rects,
                    on: page,
                    kind: ex.kind,
                    mediaBounds: mediaBounds
                )

                var unionRect: CGRect = .null
                for pdfRect in lineRects {
                    guard pdfRect.width > 1 && pdfRect.height > 1 else { continue }
                    unionRect = unionRect.isNull ? pdfRect : unionRect.union(pdfRect)
                    let radius = min(3.0, min(pdfRect.width, pdfRect.height) * 0.45)

                    if isMasked {
                        context.setFillColor(swatch.cardHeader.withOpacity(0.97).cgColor)
                        let path = CGPath(roundedRect: pdfRect.insetBy(dx: -1.5, dy: -1.0), cornerWidth: 3, cornerHeight: 3, transform: nil)
                        context.addPath(path)
                        context.fillPath()
                    } else {
                        let rounded = CGPath(roundedRect: pdfRect.insetBy(dx: -0.5, dy: -0.25), cornerWidth: radius, cornerHeight: radius, transform: nil)
                        if excerptFillStyle != .borderOnly {
                            context.saveGState()
                            context.setBlendMode(isDarkTheme ? .screen : .multiply)
                            let effectiveFill: MarginRGBA = ex.kind == .text
                                ? calibratedFill
                                : calibratedFill.withOpacity(min(calibratedFill.a, excerptFillStyle == .fillOnly ? 0.24 : 0.16))
                            context.setFillColor(effectiveFill.cgColor)
                            context.addPath(rounded)
                            context.fillPath()
                            context.restoreGState()
                        }

                        if excerptFillStyle == .borderOnly {
                            context.setStrokeColor(swatch.cardHeader.withOpacity(0.85).cgColor)
                            context.setLineWidth(1.35)
                            if ex.kind == .text {
                                context.move(to: CGPoint(x: pdfRect.minX, y: pdfRect.minY))
                                context.addLine(to: CGPoint(x: pdfRect.maxX, y: pdfRect.minY))
                                context.strokePath()
                            } else {
                                context.addPath(rounded)
                                context.strokePath()
                            }
                        }
                    }
                }
            }
        }

        // 2. Render persisted PageAnnotations (Ink, Highlighter, Rect, Ellipse, Arrow, Line)
        if showsPersistedAnnotations, let pageAnns = annotationsByPage[pageIdx] {
            if inkLayers.referenceID != nil && !recallMaskEnabled {
                for ann in pageAnns where !inkLayers.isEditable(ann) {
                    if let opacity = inkLayers.displayOpacity(of: ann, recalling: false) {
                        drawAnnotation(ann, mediaBounds: mediaBounds, in: context, layerOpacity: opacity)
                    }
                }
            }
            for ann in pageAnns where inkLayers.isEditable(ann) {
                drawAnnotation(ann, mediaBounds: mediaBounds, in: context)
            }
        }

        // 3. Render live interactive preview stroke/marquee on the active drag page
        if activeDragPage === page, let start = dragStartPDFPoint, let current = dragCurrentPDFPoint {
            let swatch = MarginTokens.swatch(activeColorIndex)
            let dragRect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )

            switch toolMode {
            case .rectExcerpt, .ocrBox, .shapeRect:
                context.setFillColor(swatch.base.withOpacity(0.16).cgColor)
                context.fill(dragRect)
                context.setStrokeColor(swatch.cardHeader.cgColor)
                context.setLineWidth(1.6)
                if toolMode != .shapeRect {
                    context.setLineDash(phase: 0, lengths: [5, 3])
                }
                context.stroke(dragRect)
                context.setLineDash(phase: 0, lengths: [])

            case .lassoExcerpt, .pen, .highlighter:
                if dragPDFPoints.count >= 2 {
                    context.beginPath()
                    context.move(to: dragPDFPoints[0])
                    for pt in dragPDFPoints.dropFirst() {
                        context.addLine(to: pt)
                    }
                    if toolMode == .lassoExcerpt {
                        context.closePath()
                        context.setFillColor(swatch.base.withOpacity(0.15).cgColor)
                        context.fillPath()
                        context.beginPath()
                        context.move(to: dragPDFPoints[0])
                        for pt in dragPDFPoints.dropFirst() { context.addLine(to: pt) }
                        context.closePath()
                        context.setStrokeColor(swatch.cardHeader.cgColor)
                        context.setLineDash(phase: 0, lengths: [4, 3])
                        context.setLineWidth(1.5)
                        context.strokePath()
                        context.setLineDash(phase: 0, lengths: [])
                    } else {
                        context.setStrokeColor(swatch.cardHeader.withOpacity(toolMode == .highlighter ? 0.38 : 0.92).cgColor)
                        context.setLineWidth(toolMode == .highlighter ? 12.0 : 2.4)
                        context.setLineCap(.round)
                        context.setLineJoin(.round)
                        context.strokePath()
                    }
                }

            case .shapeArrow:
                drawArrowSegment(from: start, to: current, color: swatch.cardHeader.cgColor, lineWidth: 2.2, in: context)

            default:
                break
            }
        }

        context.restoreGState()
    }

    // MARK: - Interactive Mouse Handling for Custom Tools & Click-to-Jump

    var readerDocumentID: String? { coordinator?.document.id }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// PDFKit owns the document/clip/scroller responder chain. Only direct custom-tool
    /// mouse gestures belong to this outer view; capturing all hits here starves scrolling.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor, view !== self {
            if view is NSScroller { return hit }
            ancestor = view.superview
        }
        switch NSApp.currentEvent?.type {
        case .scrollWheel, .magnify, .smartMagnify, .swipe, .beginGesture, .endGesture, .rotate:
            return hit
        default:
            break
        }
        if isFoldControl(at: convert(point, from: superview)) { return self }
        let local = convert(point, from: superview)
        if readerIsNotePaper(at: local) || NSApp.currentEvent?.type == .rightMouseDown { return self }
        let activeTool = interactionToolMode
        if activeTool == .selectText { return hit }
        if activeTool == .hand || activeTool == .extendNote { return self }
        return externalOverlayActive ? hit : self
    }

    private weak var cachedContentScrollView: NSScrollView?
    private var isForwardingWheel = false
    private var isSpacePanning = false
    private var readerKeyMonitor: Any?
    private var readerFocusObservers: [NSObjectProtocol] = []

    var nativeContentScrollView: NSScrollView? {
        if let cachedContentScrollView, cachedContentScrollView.isDescendant(of: self) {
            return cachedContentScrollView
        }
        func find(in view: NSView) -> NSScrollView? {
            for child in view.subviews {
                if let scroll = child as? NSScrollView { return scroll }
                if let scroll = find(in: child) { return scroll }
            }
            return nil
        }
        let scroll = find(in: self)
        cachedContentScrollView = scroll
        return scroll
    }

    var isHandPanActive: Bool { interactionToolMode == .hand }

    func handPageSelection(at point: CGPoint) -> VirtualPDFSelection? {
        guard let coordinator, let selection = ReaderAnnotationSessionController.shared.pendingSelection,
              selection.documentID == coordinator.document.id, let page = page(for: point, nearest: false),
              readerPageIndex(for: page) == selection.pageIndex, !readerIsNotePaper(at: point),
              readerFolds?.slot(for: page)?.isSource != false else { return nil }
        let media = readerMediaBox(for: page), location = convert(point, to: page)
        guard selection.pageRects.contains(where: { ReaderPDFGeometry.resolvedHighlight($0, mediaBounds: media)?.contains(location) == true }) else { return nil }
        return ReaderPDFPageSelections.pending(selection, in: coordinator.store)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    func isFoldControl(at point: CGPoint) -> Bool {
        guard !isSpacePanning else { return false }
        if foldEdges.contains(point, in: self) { return true }
        guard let foldPresentation, let page = page(for: point, nearest: false) else { return false }
        return foldPresentation.slot(for: page)?.foldIDs.isEmpty == false
    }

    func installExtendedNotePress() {
        let press = NSPressGestureRecognizer(target: self, action: #selector(pressForExtendedNote(_:)))
        press.minimumPressDuration = 0.6
        press.allowableMovement = 4
        press.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(press)
    }

    @objc private func pressForExtendedNote(_ press: NSPressGestureRecognizer) {
        handleExtendedNotePress(press.state, at: press.location(in: self))
    }

    func handleExtendedNotePress(_ state: NSGestureRecognizer.State, at point: CGPoint) {
        switch state {
        case .began:
            guard !isSpacePanning, !extendTool.isTracking, handPageDrag == nil, interactionToolMode == .hand || interactionToolMode == .selectText,
                  let note = extendedNote(at: point) else { return }
            pressedNote = (note, point)
            if interactionToolMode == .hand { panStartViewPoint = nil }
        case .changed:
            if interactionToolMode == .hand, let hold = pressedNote, let coordinator,
               hypot(point.x - hold.point.x, point.y - hold.point.y) > 6 {
                pressedNote = nil
                panStartViewPoint = nil
                extendTool.begin(at: hold.point, in: self, document: coordinator.document, store: coordinator.store, selectingSource: true)
            }
            if extendTool.isSelectingHandSource { extendTool.move(to: point, in: self) }
        case .ended:
            defer { pressedNote = nil }
            if extendTool.isSelectingHandSource, let coordinator {
                extendTool.finish(at: point, in: self, document: coordinator.document, store: coordinator.store)
                return
            }
            guard let pressedNote, hypot(point.x - pressedNote.point.x, point.y - pressedNote.point.y) <= 6 else { return }
            saveExtendedNote(pressedNote.draft)
        case .cancelled, .failed: pressedNote = nil
        default: break
        }
    }

    private func extendedNote(at point: CGPoint) -> PDFExtendedNote? {
        guard let coordinator, coordinator.isCurrentMount(self),
              !isFoldControl(at: point), let hit = readerNoteInsertion(at: point) else { return nil }
        let media = readerMediaBox(for: hit.page), source = hit.source
        guard media.width > 0, media.height > 0 else { return nil }
        let anchor = CodablePoint(x: min(1, max(0, (source.x - media.minX) / media.width)),
                                  y: min(1, max(0, (source.y - media.minY) / media.height)))
        let store = coordinator.store
        let owner = store.isDocumentReaderVisible ? "" : (store.activeStudySet?.id ?? "")
        return PDFExtendedNote(documentID: coordinator.document.id, studySetID: owner, pageIndex: hit.index,
                               anchor: anchor, mode: hit.gutter ? .margin : store.pdfExtendedDefaultMode)
    }

    func representsPaperDocument(_ id: String) -> Bool {
        coordinator?.document.id == id && coordinator?.isCurrentMount(self) == true
    }

    func revealExtendedPaper(_ note: PDFExtendedNote) {
        guard representsPaperDocument(note.documentID), coordinator?.store.readerAnnotationStudySetID == note.studySetID else { return }
        if let paper = readerFolds?.paperPosition(note, in: self), !bounds.intersects(paper.frame),
           let destination = readerFolds?.destination(for: .init(sourcePage: note.pageIndex, noteID: note.id, offset: .zero)) {
            go(to: destination)
        }
        extendedNoteOverlay?.edit(noteID: note.id)
    }

    func extendedNoteMenu(at point: CGPoint, appending original: NSMenu? = nil) -> NSMenu? {
        guard var note = extendedNote(at: point) else { return original }
        let menu = original ?? NSMenu()
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let modes: [PDFExtendedNote.Mode] = readerIsNotePaper(at: point) ? [.margin] : [.embedded, .margin]
        for mode in modes {
            let item = NSMenuItem(title: mode == .embedded ? "在此插入笔记空间" : "在此添加页边笔记",
                                  action: #selector(insertExtendedNote(_:)), keyEquivalent: "")
            item.target = self
            note.mode = mode
            item.representedObject = note
            menu.addItem(item)
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        extendedNoteMenu(at: convert(event.locationInWindow, from: nil), appending: super.menu(for: event)?.copy() as? NSMenu)
    }

    @objc private func insertExtendedNote(_ sender: NSMenuItem) {
        if let note = sender.representedObject as? PDFExtendedNote { saveExtendedNote(note) }
    }

    private func saveExtendedNote(_ note: PDFExtendedNote) {
        guard let coordinator,
              coordinator.isCurrentMount(self), note.documentID == coordinator.document.id,
              note.studySetID == (coordinator.store.isDocumentReaderVisible ? "" : (coordinator.store.activeStudySet?.id ?? "")) else { return }
        do {
            let saved = try coordinator.store.savePDFExtendedNote(note, actionName: "插入扩展笔记")
            extendedNoteOverlay?.edit(noteID: saved.id)
        } catch { coordinator.store.showToast(error.localizedDescription) }
    }

    private var interactionToolMode: ReaderToolMode {
        if isSpacePanning || panStartViewPoint != nil { return .hand }
        return coordinator?.store.readerToolMode ?? toolMode
    }

    override func scrollWheel(with event: NSEvent) {
        // Preserve the original precise delta, phase, momentum and horizontal components.
        // A boundary handoff from NSScrollView must not recurse back into itself.
        guard !isForwardingWheel else { return }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            // Trackpad momentum guard: holding Cmd right after a flick must never violently zoom.
            guard event.momentumPhase.isEmpty else { return }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 6.0
            guard dy.isFinite, abs(dy) > 0.001 else { return }
            let factor = CGFloat(exp(Double(dy) * 0.0045))
            let anchor = convert(event.locationInWindow, from: nil)
            cancelAnimatedZoom()
            applyAnchoredZoom(scaleFactor * factor, at: anchor)
            return
        }
        if let doc = document {
            PDFThemeFilterPipeline.noteInteractiveScroll(for: doc)
        }
        guard let scroll = nativeContentScrollView else {
            super.scrollWheel(with: event)
            return
        }
        isForwardingWheel = true
        defer { isForwardingWheel = false }
        scroll.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification.isFinite else { return }
        if event.phase == .cancelled || event.phase == .ended { return }
        cancelAnimatedZoom()
        let anchor = convert(event.locationInWindow, from: nil)
        applyAnchoredZoom(scaleFactor * max(0.1, 1 + event.magnification), at: anchor)
    }

    override func smartMagnify(with event: NSEvent) {
        if fitsDocumentWidth {
            animateAnchoredZoom(effectiveDiscreteZoomBaseScale * 1.8, at: convert(event.locationInWindow, from: nil))
        } else {
            fitDocumentToWidth(animated: true)
        }
    }

    override func swipe(with event: NSEvent) {
        if event.deltaX > 0 || event.deltaY > 0 {
            goToPreviousPage(nil)
        } else if event.deltaX < 0 || event.deltaY < 0 {
            goToNextPage(nil)
        }
    }

    /// Keep the same PDF page point under the fingers instead of jumping to its centre.
    func applyAnchoredZoom(_ requestedScale: CGFloat, at proposedAnchor: CGPoint) {
        let target = CGFloat(ReaderZoomLimits.clamp(Double(requestedScale)))
        guard target.isFinite, abs(target - scaleFactor) > 0.0001 else { return }
        let anchor = bounds.contains(proposedAnchor)
            ? proposedAnchor : CGPoint(x: bounds.midX, y: bounds.midY)
        let anchorPage = page(for: anchor, nearest: true)
        let pagePoint = anchorPage.map { convert(anchor, to: $0) }
        beginManualZoom()
        scaleFactor = target
        layoutDocumentView()
        guard let anchorPage, let pagePoint,
              let destination = currentDestination, let destinationPage = destination.page else { return }

        // PDFKit can transform its document view's bounds while scaling, so raw
        // NSClipView offsets are not necessarily in rendered viewport pixels.
        // Express both the native destination and the observed anchor error in
        // the same page coordinate system, then let PDFKit perform the scroll.
        let destinationInAnchorPage = convert(convert(destination.point, from: destinationPage), to: anchorPage)
        let observedPagePoint = convert(anchor, to: anchorPage)
        let correctedDestination = CGPoint(
            x: destinationInAnchorPage.x + pagePoint.x - observedPagePoint.x,
            y: destinationInAnchorPage.y + pagePoint.y - observedPagePoint.y)
        guard correctedDestination.x.isFinite, correctedDestination.y.isFinite else { return }
        go(to: PDFDestination(page: anchorPage, at: correctedDestination))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelAnimatedZoom()
        if let readerKeyMonitor { NSEvent.removeMonitor(readerKeyMonitor) }
        readerKeyMonitor = nil
        for token in readerFocusObservers { NotificationCenter.default.removeObserver(token) }
        readerFocusObservers.removeAll()
        isSpacePanning = false
        panStartViewPoint = nil
        foldEdges.cancel()
        guard let window else { return }
        let center = NotificationCenter.default
        readerFocusObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelPointerGestures() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApplication.shared, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelPointerGestures() }
            }
        ]
        // PDFDocumentView can be first responder while selecting text; intercept only
        // reader navigation keys in this exact pane, never a text editor elsewhere.
        readerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp, event.keyCode == 49, self.isSpacePanning {
                let belongsToReaderWindow = event.window === self.window
                self.finishSpacePan()
                return belongsToReaderWindow ? nil : event
            }
            guard let window = self.window, event.window === window,
                  event.type == .keyDown, self.ownsReaderKeyboardFocus(in: window) else { return event }
            return self.handleReaderKey(event) ? nil : event
        }
    }

    deinit {
        if let readerKeyMonitor { NSEvent.removeMonitor(readerKeyMonitor) }
        for token in readerFocusObservers { NotificationCenter.default.removeObserver(token) }
    }

    private func ownsReaderKeyboardFocus(in window: NSWindow) -> Bool {
        guard let focusedView = window.firstResponder as? NSView,
              focusedView === self || focusedView.isDescendant(of: self) else { return false }
        // PDF form widgets and annotation editors may also live inside this PDFView.
        // Their editable text responder owns its shortcuts until editing ends.
        if let textView = focusedView as? NSTextView, textView.isEditable { return false }
        if let textField = focusedView as? NSTextField, textField.isEditable { return false }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        // AppKit visits views outside the focused pane during key-equivalent traversal.
        // Do not consume another document's shortcut or intercept an active text editor.
        guard let window, event.window === window, ownsReaderKeyboardFocus(in: window) else { return false }
        if handleReaderKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleReaderKey(event) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, isSpacePanning {
            finishSpacePan()
        } else {
            super.keyUp(with: event)
        }
    }

    private func finishSpacePan() {
        isSpacePanning = false
        panStartViewPoint = nil
        window?.invalidateCursorRects(for: self)
    }

    private func cancelPointerGestures() {
        extendTool.cancel(in: self)
        foldEdges.cancel()
        finishSpacePan()
    }

    @discardableResult
    private func handleReaderKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        if flags.contains(.command), !flags.contains(.control), !flags.contains(.option) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": animateAnchoredZoom(effectiveDiscreteZoomBaseScale * 1.2, at: centre); return true
            case "-", "_": animateAnchoredZoom(effectiveDiscreteZoomBaseScale / 1.2, at: centre); return true
            case "0": fitDocumentToWidth(animated: true); return true
            case "9": animateAnchoredZoom(1, at: centre); return true
            case "g":
                guard !flags.contains(.shift), let coordinator, let controller = coordinator.controller,
                      !controller.isFindBarVisible, document != nil else { return false }
                let index = currentPage.flatMap { readerPageIndex(for: $0) } ?? 0
                coordinator.store.isReaderImmersive = false
                if coordinator.isPrimary {
                    controller.pageJumpInputText = "\(max(0, index) + 1)"
                    controller.isPageJumpPopoverPresented = true
                } else {
                    controller.secondaryPageJumpInputText = "\(max(0, index) + 1)"
                    controller.isSecondaryPageJumpPopoverPresented = true
                }
                return true
            default: return false
            }
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if extendTool.isTracking { extendTool.cancel(in: self); return true }
            return foldEdges.cancel()
        case 49:
            isSpacePanning = true
            window?.invalidateCursorRects(for: self)
            return true
        case 116, 123, 126: goToPreviousPage(nil); return true
        case 121, 124, 125: goToNextPage(nil); return true
        case 115: goToFirstPage(nil); return true
        case 119: goToLastPage(nil); return true
        default: return false
        }
    }

    private func paperCursor(at windowPoint: CGPoint) -> NSCursor? {
        let point = convert(windowPoint, from: nil)
        if foldEdges.contains(point, in: self) { return .resizeUpDown }
        return interactionToolMode == .extendNote ? extendTool.cursor(at: point, in: self) : nil
    }

    override func setCursorFor(_ areaOfInterest: PDFAreaOfInterest) {
        if let window {
            let eventPoint = (NSApp.currentEvent?.window === window)
                ? NSApp.currentEvent!.locationInWindow
                : window.mouseLocationOutsideOfEventStream
            if let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(eventPoint, in: window)
                ?? MarginCursorShieldRegistry.shared.cursorForWindowPoint(window.mouseLocationOutsideOfEventStream, in: window) {
                shieldCursor.set()
                return
            }
            if let cursor = paperCursor(at: eventPoint) {
                cursor.set()
                return
            }
        }
        super.setCursorFor(areaOfInterest)
    }

    override func areaOfInterest(forMouse event: NSEvent) -> PDFAreaOfInterest {
        if let window,
           MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) != nil {
            return []
        }
        return super.areaOfInterest(forMouse: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if let window, let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        if let cursor = paperCursor(at: event.locationInWindow) {
            cursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if let window, let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        if let cursor = paperCursor(at: event.locationInWindow) {
            cursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        let myDocID = coordinator?.document.id
        let activeTool = interactionToolMode
        session.clearCrossPaneTextSelections(exceptDocumentID: myDocID, excludingPDFView: self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        if readerIsNotePaper(at: viewPoint) {
            let noteClick = activeTool == .extendNote || (activeTool == .hand && !isSpacePanning && event.clickCount == 2
                && coordinator?.store.readerHandDoubleClickNote == true)
            guard noteClick, readerNoteInsertion(at: viewPoint)?.gutter == true else { return }
        }
        if !isSpacePanning, foldEdges.begin(at: viewPoint, in: self) {
            window?.makeFirstResponder(self)
            return
        }
        if !isSpacePanning, let page = page(for: viewPoint, nearest: false), let slot = foldPresentation?.slot(for: page),
           !slot.foldIDs.isEmpty, let coordinator {
            coordinator.store.previewedPDFReadingFolds.formUnion(slot.foldIDs)
            return
        }

        if activeTool == .extendNote, let coordinator {
            window?.makeFirstResponder(self)
            extendTool.begin(at: viewPoint, in: self, document: coordinator.document, store: coordinator.store)
            return
        }

        if externalOverlayActive && activeTool != .selectText && activeTool != .hand {
            super.mouseDown(with: event)
            return
        }

        if activeTool == .hand {
            if !isSpacePanning, event.modifierFlags.contains(.shift), let coordinator {
                window?.makeFirstResponder(self)
                extendTool.begin(at: viewPoint, in: self, document: coordinator.document, store: coordinator.store, selectingSource: true)
                return
            }
            if !isSpacePanning, event.clickCount == 1, let selection = handPageSelection(at: viewPoint) {
                handPageDrag = (viewPoint, selection)
                return
            }
            if !isSpacePanning, event.clickCount == 2, coordinator?.store.readerHandDoubleClickNote == true,
               let draft = extendedNote(at: viewPoint) {
                saveExtendedNote(draft)
                return
            }
            self.clearSelection()
            session.pendingSelection = nil
            window?.makeFirstResponder(self)
            panStartViewPoint = viewPoint
            if window?.isVisible == true { NSCursor.closedHand.set() }
            return
        }

        guard let page = self.page(for: viewPoint, nearest: true),
              let pageIdx = readerPageIndex(for: page) else {
            if activeTool == .selectText {
                session.pendingSelection = nil
            }
            super.mouseDown(with: event)
            if activeTool == .selectText {
                let selStr = self.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if selStr.isEmpty {
                    session.pendingSelection = nil
                }
            }
            return
        }
        let pdfPoint = convert(viewPoint, to: page)
        let mediaBounds = readerMediaBox(for: page)

        // Check click on existing Excerpt when M2 overlay is not intercepting: reveal Recall Mask or jump to linked MindMap Card!
        if activeTool == .selectText {
            if !externalOverlayActive, coordinator?.store.readerShowsAnnotations != false,
               let hitExcerpt = hitTestExcerpt(at: pdfPoint, pageIndex: pageIdx, mediaBounds: mediaBounds) {
                if recallMaskEnabled {
                    if let ctrl = coordinator?.controller {
                        if ctrl.revealedRecallExcerptIDs.contains(hitExcerpt.id) {
                            ctrl.revealedRecallExcerptIDs.remove(hitExcerpt.id)
                        } else {
                            ctrl.revealedRecallExcerptIDs.insert(hitExcerpt.id)
                        }
                        self.needsDisplay = true
                    }
                    return
                } else if event.clickCount == 1 && (event.modifierFlags.contains(.option) || hitExcerpt.kind != .text),
                          coordinator?.store.isDocumentReaderVisible == false,
                          coordinator?.store.studyLinkMode.linksDocumentToMap == true,
                          let nodeID = hitExcerpt.linkedNodeID {
                    if coordinator?.store.focusLinkedMindMapNodeGently(nodeID) == true { return }
                } else if event.clickCount == 2,
                          coordinator?.store.isDocumentReaderVisible == false,
                          coordinator?.store.studyLinkMode.linksDocumentToMap == true,
                          let nodeID = hitExcerpt.linkedNodeID {
                    if coordinator?.store.focusLinkedMindMapNodeGently(nodeID) == true { return }
                }
            }
            session.pendingSelection = nil
            super.mouseDown(with: event)
            let selStr = self.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if selStr.isEmpty {
                session.pendingSelection = nil
            }
            return
        }

        if activeTool == .eraser {
            eraseAnnotationsNear(pdfPoint: pdfPoint, pageIndex: pageIdx, mediaBounds: mediaBounds)
            return
        }

        activeDragPage = page
        activeDragPageIndex = pageIdx
        dragStartPDFPoint = pdfPoint
        dragCurrentPDFPoint = pdfPoint
        dragPDFPoints = [pdfPoint]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if foldEdges.move(with: event, in: self) { return }
        if let handPageDrag {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - handPageDrag.point.x, point.y - handPageDrag.point.y) >= 5 {
                self.handPageDrag = nil
                if window?.isVisible == true, let writer = VirtualPDFSelection.pasteboardItem(for: [handPageDrag.selection]) {
                    let item = NSDraggingItem(pasteboardWriter: writer)
                    item.setDraggingFrame(CGRect(x: point.x - 22, y: point.y - 12, width: 44, height: 24), contents: nil)
                    beginDraggingSession(with: [item], event: event, source: self)
                }
            }
            return
        }
        if extendTool.isTracking {
            if interactionToolMode == .extendNote || (interactionToolMode == .hand && extendTool.isSelectingHandSource) { extendTool.move(to: convert(event.locationInWindow, from: nil), in: self) }
            else { extendTool.cancel(in: self) }
            return
        }
        let toolMode = interactionToolMode
        if externalOverlayActive && toolMode != .selectText && toolMode != .hand {
            super.mouseDragged(with: event)
            return
        }

        if toolMode == .selectText {
            super.mouseDragged(with: event)
            return
        }

        let viewPoint = convert(event.locationInWindow, from: nil)
        if toolMode == .hand {
            if let prev = panStartViewPoint,
               let scrollView = nativeContentScrollView {
                let clip = scrollView.contentView
                let previousClipPoint = clip.convert(prev, from: self)
                let currentClipPoint = clip.convert(viewPoint, from: self)
                let dx = currentClipPoint.x - previousClipPoint.x
                let dy = currentClipPoint.y - previousClipPoint.y
                var newOrigin = clip.bounds.origin
                newOrigin.x -= dx
                newOrigin.y -= dy
                var targetBounds = clip.bounds
                targetBounds.origin = newOrigin
                clip.scroll(to: clip.constrainBoundsRect(targetBounds).origin)
                scrollView.reflectScrolledClipView(clip)
                panStartViewPoint = viewPoint
            }
            return
        }

        if toolMode == .eraser {
            if let page = self.page(for: viewPoint, nearest: true) {
                let pt = convert(viewPoint, to: page)
                if let index = readerPageIndex(for: page) {
                    eraseAnnotationsNear(pdfPoint: pt, pageIndex: index, mediaBounds: readerMediaBox(for: page))
                }
            }
            return
        }

        guard let page = activeDragPage else { return }
        let pdfPoint = convert(viewPoint, to: page)
        dragCurrentPDFPoint = pdfPoint
        if let last = dragPDFPoints.last, hypot(pdfPoint.x - last.x, pdfPoint.y - last.y) >= 1.5 {
            dragPDFPoints.append(pdfPoint)
        }
        needsDisplay = true
        documentView?.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if handPageDrag != nil { handPageDrag = nil; return }
        if foldEdges.end(with: event, in: self, commit: { [weak coordinator] previous, bands in
            guard let coordinator, coordinator.representsRequestedDocument else { return }
            coordinator.store.resizePDFReadingFold(previous, to: bands, for: coordinator.document)
        }) { return }
        if extendTool.isTracking, let coordinator {
            if interactionToolMode == .extendNote || (interactionToolMode == .hand && extendTool.isSelectingHandSource) {
                extendTool.finish(at: convert(event.locationInWindow, from: nil), in: self, document: coordinator.document, store: coordinator.store)
            } else { extendTool.cancel(in: self) }
            return
        }
        let toolMode = interactionToolMode
        if externalOverlayActive && toolMode != .selectText && toolMode != .hand {
            super.mouseUp(with: event)
            return
        }

        if toolMode == .selectText {
            super.mouseUp(with: event)
            return
        }

        if toolMode == .hand {
            if panStartViewPoint != nil {
                panStartViewPoint = nil
                if window?.isVisible == true { NSCursor.arrow.set() }
                window?.invalidateCursorRects(for: self)
            }
            return
        }

        defer {
            activeDragPage = nil
            dragStartPDFPoint = nil
            dragCurrentPDFPoint = nil
            dragPDFPoints.removeAll()
            needsDisplay = true
            documentView?.needsDisplay = true
        }

        guard let coordinator,
              let start = dragStartPDFPoint,
              let end = dragCurrentPDFPoint else { return }

        let store = coordinator.store
        let doc = coordinator.document
        let pageIdx = activeDragPageIndex
        guard let annotationStudySetID = store.readerAnnotationStudySetID else { return }
        let sourceRoute = store.activeRoute
        let sourceStudySetID = store.activeStudySet?.id

        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )

        switch toolMode {
        case .rectExcerpt, .ocrBox:
            guard rect.width >= 8 && rect.height >= 8 else { return }
            let codableRect = CodableRect(rect, isNormalized: false)
            let runOCR = (toolMode == .ocrBox) || (store.activeStudySet?.autoOCR == true)
            let filePath = doc.filePath
            let docID = doc.id
            let colorIdx = store.activeColorIndex

            Task.detached(priority: .userInitiated) {
                let result = try? ReaderEngineServices.performOfflineOCR(
                    filePath: filePath,
                    pageIndex: pageIdx,
                    cropRect: codableRect,
                    scale: 2.8
                )
                await MainActor.run {
                    guard store.activeRoute == sourceRoute,
                          store.activeStudySet?.id == sourceStudySetID else { return }
                    guard let result else {
                        store.showToast("截图摘录失败，请重试")
                        return
                    }
                    let ocrStr = result.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let imgPath = result.croppedImagePath
                    guard !ocrStr.isEmpty || imgPath != nil else {
                        store.showToast("未能读取选中的页面区域")
                        return
                    }
                    let finalText: String
                    let kind: ExcerptKind
                    if runOCR && !ocrStr.isEmpty {
                        finalText = ocrStr
                        kind = .ocrText
                    } else {
                        finalText = ocrStr.isEmpty ? "截图摘录 · P.\(pageIdx + 1)" : ocrStr
                        kind = .rectImage
                    }
                    let (excerpt, node) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: pageIdx,
                        kind: kind,
                        text: finalText,
                        ocrText: ocrStr.isEmpty ? nil : ocrStr,
                        imagePath: imgPath,
                        rects: [codableRect],
                        colorIndex: colorIdx,
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
                    let savedMessage = runOCR && !ocrStr.isEmpty ? "已保存 OCR 摘录" : "已保存截图摘录"
                    store.showToast(node == nil ? savedMessage : savedMessage + "并加入脑图")
                }
            }

        case .lassoExcerpt:
            guard dragPDFPoints.count >= 4 else { return }
            let xs = dragPDFPoints.map(\.x)
            let ys = dragPDFPoints.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }
            let lassoBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            guard lassoBounds.width >= 10 && lassoBounds.height >= 10 else { return }
            let codableRect = CodableRect(lassoBounds, isNormalized: false)
            let filePath = doc.filePath
            let docID = doc.id
            let colorIdx = store.activeColorIndex

            Task.detached(priority: .userInitiated) {
                let result = try? ReaderEngineServices.performOfflineOCR(
                    filePath: filePath,
                    pageIndex: pageIdx,
                    cropRect: codableRect,
                    scale: 2.5
                )
                await MainActor.run {
                    guard store.activeRoute == sourceRoute,
                          store.activeStudySet?.id == sourceStudySetID else { return }
                    guard let result else {
                        store.showToast("套索摘录失败，请重试")
                        return
                    }
                    let ocrStr = result.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !ocrStr.isEmpty || result.croppedImagePath != nil else {
                        store.showToast("未能读取套索选区")
                        return
                    }
                    let (excerpt, _) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: pageIdx,
                        kind: .lassoImage,
                        text: ocrStr.isEmpty ? "套索摘录 · P.\(pageIdx + 1)" : ocrStr,
                        ocrText: ocrStr.isEmpty ? nil : ocrStr,
                        imagePath: result.croppedImagePath,
                        rects: [codableRect],
                        colorIndex: colorIdx,
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
                    store.showToast("已完成自由套索摘录")
                }
            }

        case .pen, .highlighter:
            guard dragPDFPoints.count >= 2 else { return }
            let xs = dragPDFPoints.map(\.x)
            let ys = dragPDFPoints.map(\.y)
            let bounding = CGRect(
                x: xs.min() ?? 0,
                y: ys.min() ?? 0,
                width: max(2, (xs.max() ?? 0) - (xs.min() ?? 0)),
                height: max(2, (ys.max() ?? 0) - (ys.min() ?? 0))
            )
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: toolMode == .highlighter ? .highlighterStroke : .inkPen,
                points: dragPDFPoints.map { CodablePoint($0) },
                rect: CodableRect(bounding, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: toolMode == .highlighter ? 12.0 : 2.4,
                opacity: toolMode == .highlighter ? 0.36 : 0.94,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        case .shapeRect:
            guard rect.width >= 6 && rect.height >= 6 else { return }
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: .rect,
                rect: CodableRect(rect, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: 2.0,
                opacity: 0.92,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        case .shapeArrow:
            guard hypot(end.x - start.x, end.y - start.y) >= 8 else { return }
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: .arrow,
                points: [CodablePoint(start), CodablePoint(end)],
                rect: CodableRect(rect, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: 2.2,
                opacity: 0.95,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        default:
            break
        }
    }

    // MARK: - Drawing & Geometry Helpers

    private func resolveRect(_ r: CodableRect, mediaBounds: CGRect) -> CGRect {
        if r.isNormalized {
            return CGRect(
                x: mediaBounds.minX + CGFloat(r.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(r.y) * mediaBounds.height,
                width: CGFloat(r.width) * mediaBounds.width,
                height: CGFloat(r.height) * mediaBounds.height
            )
        }
        return r.cgRect
    }

    private func resolvePoint(_ p: CodablePoint, isNormalized: Bool, mediaBounds: CGRect) -> CGPoint {
        if isNormalized {
            return CGPoint(
                x: mediaBounds.minX + CGFloat(p.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(p.y) * mediaBounds.height
            )
        }
        return p.cgPoint
    }

    func hitTestExcerpt(at pdfPoint: CGPoint, pageIndex: Int, mediaBounds: CGRect) -> Excerpt? {
        guard let list = excerptsByPage[pageIndex] else { return nil }
        for ex in list.reversed() {
            for r in ex.rects {
                let rect = resolveRect(r, mediaBounds: mediaBounds).insetBy(dx: -4, dy: -3)
                if rect.contains(pdfPoint) {
                    return ex
                }
            }
        }
        return nil
    }

    private func eraseAnnotationsNear(pdfPoint: CGPoint, pageIndex: Int, mediaBounds: CGRect) {
        guard let coordinator, let list = annotationsByPage[pageIndex] else { return }

        func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let lenSq = dx * dx + dy * dy
            guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        var toDelete: [String] = []
        for ann in list where inkLayers.isEditable(ann) {
            let tol = max(14.0, CGFloat(ann.lineWidth) * 0.5 + 8.0)
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds).standardized
            let isNorm = ann.rect.isNormalized

            switch ann.kind {
            case .rect, .textbox:
                if r.width < 20 || r.height < 20 {
                    if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) { toDelete.append(ann.id) }
                } else if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) {
                    let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY)
                    let br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
                    let minEdge = min(segDist(pdfPoint, tl, tr), segDist(pdfPoint, tr, br), segDist(pdfPoint, br, bl), segDist(pdfPoint, bl, tl))
                    if minEdge <= tol { toDelete.append(ann.id) }
                }

            case .ellipse:
                if r.width < 20 || r.height < 20 {
                    if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) { toDelete.append(ann.id) }
                } else {
                    let rx = max(1.0, r.width * 0.5), ry = max(1.0, r.height * 0.5)
                    let dx = pdfPoint.x - r.midX, dy = pdfPoint.y - r.midY
                    let outRx = rx + tol, outRy = ry + tol
                    if (dx * dx) / (outRx * outRx) + (dy * dy) / (outRy * outRy) <= 1.0 {
                        let inRx = rx - tol, inRy = ry - tol
                        if inRx <= 2.0 || inRy <= 2.0 || (dx * dx) / (inRx * inRx) + (dy * dy) / (inRy * inRy) >= 1.0 {
                            toDelete.append(ann.id)
                        }
                    }
                }

            case .inkPen, .highlighterStroke, .arrow, .line:
                let pts = ann.points.map { resolvePoint($0, isNormalized: isNorm, mediaBounds: mediaBounds) }
                if pts.count == 1 {
                    if hypot(pts[0].x - pdfPoint.x, pts[0].y - pdfPoint.y) <= tol { toDelete.append(ann.id) }
                } else if pts.count >= 2 {
                    for i in 0..<(pts.count - 1) {
                        if segDist(pdfPoint, pts[i], pts[i + 1]) <= tol {
                            toDelete.append(ann.id)
                            break
                        }
                    }
                } else if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) {
                    toDelete.append(ann.id)
                }
            }
        }

        guard !toDelete.isEmpty else { return }
        ReaderAnnotationSessionController.shared.eraseAnnotations(ids: toDelete, store: coordinator.store)
    }

    private func drawAnnotation(
        _ ann: PageAnnotation, mediaBounds: CGRect, in ctx: CGContext, layerOpacity: Double = 1
    ) {
        let swatch = MarginTokens.swatch(ann.colorIndex)
        let color = swatch.cardHeader.withOpacity(ann.opacity).cgColor
        let isNorm = ann.rect.isNormalized

        ctx.saveGState()
        if layerOpacity < 1 { ctx.setAlpha(layerOpacity) }
        if ann.kind == .highlighterStroke {
            ctx.setBlendMode(.multiply)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(CGFloat(max(1.0, ann.lineWidth)))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch ann.kind {
        case .inkPen, .highlighterStroke:
            let pts = ann.points.map { resolvePoint($0, isNormalized: isNorm, mediaBounds: mediaBounds) }
            guard let firstPoint = pts.first else { break }
            if pts.count == 1 {
                let diameter = CGFloat(max(1.0, ann.lineWidth))
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(
                    x: firstPoint.x - diameter * 0.5, y: firstPoint.y - diameter * 0.5,
                    width: diameter, height: diameter))
                break
            }
            ctx.beginPath()
            ctx.move(to: pts[0])
            if pts.count == 2 {
                ctx.addLine(to: pts[1])
            } else {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    ctx.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last {
                    ctx.addLine(to: last)
                }
            }
            ctx.strokePath()

        case .rect:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.stroke(r)

        case .ellipse:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.strokeEllipse(in: r)

        case .textbox:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.setFillColor(NSColor(white: 1.0, alpha: 0.90).cgColor)
            ctx.fill(r)
            ctx.stroke(r)

        case .line:
            if ann.points.count >= 2 {
                let p0 = resolvePoint(ann.points[0], isNormalized: isNorm, mediaBounds: mediaBounds)
                let p1 = resolvePoint(ann.points[1], isNormalized: isNorm, mediaBounds: mediaBounds)
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.strokePath()
            }

        case .arrow:
            if ann.points.count >= 2 {
                let p0 = resolvePoint(ann.points[0], isNormalized: isNorm, mediaBounds: mediaBounds)
                let p1 = resolvePoint(ann.points[1], isNormalized: isNorm, mediaBounds: mediaBounds)
                drawArrowSegment(from: p0, to: p1, color: color, lineWidth: CGFloat(ann.lineWidth), in: ctx)
            }
        }
        ctx.restoreGState()
    }

    private func drawArrowSegment(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.move(to: start)
        ctx.addLine(to: end)
        ctx.strokePath()

        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLen: CGFloat = max(9.0, lineWidth * 4.2)
        let wing1 = CGPoint(
            x: end.x - headLen * cos(angle - .pi / 6),
            y: end.y - headLen * sin(angle - .pi / 6)
        )
        let wing2 = CGPoint(
            x: end.x - headLen * cos(angle + .pi / 6),
            y: end.y - headLen * sin(angle + .pi / 6)
        )
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: wing1)
        ctx.addLine(to: wing2)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }
}
