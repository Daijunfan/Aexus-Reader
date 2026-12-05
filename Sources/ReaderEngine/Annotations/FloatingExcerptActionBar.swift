import SwiftUI
import AppKit
import AVFoundation
import PDFKit
import MarginCore

@MainActor
final class ReaderSpeechSynthesizerBridge {
    static let shared = ReaderSpeechSynthesizerBridge()
    private let synthesizer = AVSpeechSynthesizer()
    private init() {}

    func toggleSpeak(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            return false
        }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
        return true
    }
}

/// Shared by the live floating bar and geometry regression checks. Pane and
/// selection bounds are both in the overlay's top-left coordinate space.
struct ReaderExcerptBarPlacement {
    let frame: CGRect
    let isAboveAnchor: Bool
    let arrowOffsetX: CGFloat

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    static func resolve(
        anchor: CGRect,
        pane: CGRect,
        preferredHeight: CGFloat,
        minimumHeight: CGFloat,
        width: CGFloat,
        gap: CGFloat,
        arrowInset: CGFloat
    ) -> ReaderExcerptBarPlacement {
        let paneHeight = max(0, pane.height)
        let barWidth = min(max(0, width), max(0, pane.width))
        let minimumBarHeight = min(paneHeight, max(0, minimumHeight))
        let preferredBarHeight = min(paneHeight, max(minimumBarHeight, preferredHeight))
        let separation = max(0, gap)
        let aboveSpace = max(0, min(pane.maxY, anchor.minY - separation) - pane.minY)
        let belowSpace = max(0, pane.maxY - max(pane.minY, anchor.maxY + separation))

        let isAbove: Bool
        let heightLimit: CGFloat
        if aboveSpace >= preferredBarHeight {
            isAbove = true
            heightLimit = aboveSpace
        } else if belowSpace >= preferredBarHeight {
            isAbove = false
            heightLimit = belowSpace
        } else if max(aboveSpace, belowSpace) >= minimumBarHeight {
            // Keep the selected glyphs visible; expanded controls scroll inside
            // whichever side has room for at least the primary action row.
            isAbove = aboveSpace >= belowSpace
            heightLimit = isAbove ? aboveSpace : belowSpace
        } else {
            // A selection occupying almost the entire pane leaves no disjoint
            // primary row. Keep its actions reachable inside the pane.
            isAbove = aboveSpace >= belowSpace
            heightLimit = paneHeight
        }

        let barHeight = min(preferredBarHeight, heightLimit)
        let halfWidth = barWidth * 0.5
        let halfHeight = barHeight * 0.5
        let minCenterX = pane.minX + halfWidth
        let maxCenterX = max(minCenterX, pane.maxX - halfWidth)
        let minCenterY = pane.minY + halfHeight
        let maxCenterY = max(minCenterY, pane.maxY - halfHeight)
        let centerX = min(maxCenterX, max(minCenterX, anchor.midX))
        let desiredY = isAbove
            ? anchor.minY - separation - halfHeight
            : anchor.maxY + separation + halfHeight
        let centerY = min(maxCenterY, max(minCenterY, desiredY))
        let maxArrowShift = max(0, halfWidth - max(0, arrowInset))
        let arrowOffset = min(maxArrowShift, max(-maxArrowShift, anchor.midX - centerX))

        return ReaderExcerptBarPlacement(
            frame: CGRect(x: centerX - halfWidth, y: centerY - halfHeight, width: barWidth, height: barHeight),
            isAboveAnchor: isAbove,
            arrowOffsetX: arrowOffset
        )
    }
}

// A selection may be replaced repeatedly while recognition is still running.
// Keep one synchronous Vision request active for this surface. Canceled queued
// requests exit before loading or rasterizing another document.
private actor ReaderExcerptOCRWorker {
    static let shared = ReaderExcerptOCRWorker()

    func recognize(
        filePath: String,
        pageIndex: Int,
        cropRect: CodableRect?,
        lassoNormalizedPoints: [CodablePoint]?,
        existingCropPath: String?,
        mediaDirectory: URL
    ) throws -> OCRPageResult {
        try Task.checkCancellation()
        let result: OCRPageResult = try autoreleasepool {
            if let existingCropPath, FileManager.default.fileExists(atPath: existingCropPath) {
                return try VisionOCREngine.recognizeImage(
                    at: existingCropPath,
                    cropRect: nil,
                    accurate: true,
                    saveSnapshot: false,
                    mediaDirectoryURL: mediaDirectory
                )
            }
            return try VisionOCREngine.recognizePage(
                filePath: filePath,
                pageIndex: pageIndex,
                cropRect: cropRect,
                lassoNormalizedPoints: lassoNormalizedPoints,
                scale: 3.0,
                accurate: true,
                saveSnapshot: true,
                mediaDirectoryURL: mediaDirectory
            )
        }
        // Vision's synchronous call may finish after cancellation; never publish
        // that result to a newer selection or retain its unclaimed crop.
        if Task.isCancelled {
            discardUnclaimedSnapshot(result, existingCropPath: existingCropPath, mediaDirectory: mediaDirectory)
            throw CancellationError()
        }
        return result
    }

    func discardUnclaimedSnapshot(
        _ result: OCRPageResult,
        existingCropPath: String?,
        mediaDirectory: URL
    ) {
        guard let path = result.croppedImagePath, path != existingCropPath else { return }
        let generatedURL = URL(fileURLWithPath: path).standardizedFileURL
        guard generatedURL.deletingLastPathComponent() == mediaDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: generatedURL)
    }
}

// MARK: - MarginNote 4 macOS Floating Excerpt & OCR Action Bar

public struct FloatingExcerptActionBar: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject public var session: ReaderAnnotationSessionController
    public let selection: PendingReaderSelection
    public let containerSize: CGSize
    public let isWorkspaceRootOverlay: Bool
    private var presentsOverflowSnapshot: Bool = false

    @State private var showFull16Palette: Bool = false
    @State private var showOverflowActions: Bool = false
    @State private var hoveredOverflowAction: String? = nil
    @State private var showCommentComposer: Bool = false
    @State private var showOCRPreviewEditor: Bool = false
    @State private var isTranslationPresented: Bool = false
    @State private var translationText: String = ""
    @State private var draftComment: String = ""
    @State private var draftTag: String = ""
    @State private var draftClozeSub: String = ""
    @State private var draftClozeHint: String = ""
    @State private var editableOCRText: String = ""
    @State private var hasEditedPreviewText: Bool = false
    @State private var isPerformingLiveOCR: Bool = false
    @State private var isAddingToTOC: Bool = false
    @State private var liveOCRRequestID: UUID? = nil
    @State private var liveOCRTask: Task<Void, Never>? = nil
    @State private var measuredCapsuleSize: CGSize = .zero
    @State private var hoveredActionKey: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MN4 macOS reference: one compact action row with four quick colors.
    // The complete excerpt palette remains available from its own control.
    private var quickSwatchIndices: [Int] { Array(MarginTokens.quickExcerptSwatchIndices.prefix(4)) }
    private static let qbCornerRadius: CGFloat = MarginTokens.ExcerptHUD.cornerRadius
    private let primaryRowHeight: CGFloat = MarginTokens.ExcerptHUD.primaryRowHeight

    private var hudBg: Color { store.palette.darkFloatingHUD.color }
    private var hudElevatedBg: Color { store.palette.darkFloatingHUDHover.color }
    private var hudHoverBg: Color { store.palette.darkFloatingHUDHover.color }
    private var hudBorder: Color { store.palette.darkFloatingHUDDivider.color }
    private var hudDivider: Color { store.palette.darkFloatingHUDDivider.color }
    private var hudPrimaryText: Color { store.palette.darkFloatingHUDText.color }
    private var hudSecondaryText: Color { store.palette.darkFloatingHUDSecondaryText.color }
    private var hudAccent: Color { store.palette.accent.color }
    private var selectedMarginExpansion: PageMarginExpansion {
        get { session.marginExpansion(for: selection.documentID) }
        nonmutating set { session.setMarginExpansion(newValue, documentID: selection.documentID) }
    }
    private var compactSlotWidth: CGFloat { MarginTokens.ExcerptHUD.compactSlotWidth }
    private var narrowSlotWidth: CGFloat { MarginTokens.ExcerptHUD.narrowSlotWidth }
    private var compactRowWidth: CGFloat {
        // Reference text commands occupy four wider cells; colors and utilities
        // retain square cells. Match exact 1.0pt divider width so ViewThatFits
        // never overflows and drops the 4 Chinese labels.
        let extraDeleteSlots: CGFloat = existingExcerpt != nil ? 1 : 0
        let totalSquareSlots: CGFloat = 6 + extraDeleteSlots
        let dividerCount: CGFloat = 9 + extraDeleteSlots
        return MarginTokens.ExcerptHUD.textActionWidth * 4 + compactSlotWidth * totalSquareSlots + 1.0 * dividerCount
    }
    private var hudShadowPad: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? 4 : 0
    }
    private var hudHostInset: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? (MarginTokens.Spacing.xxs + 4) : 0
    }
    private var hudPointerHeight: CGFloat { MarginTokens.Popover.arrowHeight }
    private var placementFlipAnimation: Animation? {
        guard NSApplication.shared.activationPolicy() != .prohibited else { return nil }
        return MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)
    }

    public init(
        store: MarginWorkspaceStore,
        session: ReaderAnnotationSessionController,
        selection: PendingReaderSelection,
        containerSize: CGSize,
        isWorkspaceRootOverlay: Bool = false,
        initiallyExpandedPalette: Bool = false
    ) {
        self.store = store
        self.session = session
        self.selection = selection
        self.containerSize = containerSize
        self.isWorkspaceRootOverlay = isWorkspaceRootOverlay
        _showFull16Palette = State(initialValue: initiallyExpandedPalette)
    }

    /// Mounts the production overflow content for an excerpt in the current reader scope.
    @MainActor
    public static func snapshotOverflowView(store: MarginWorkspaceStore) -> AnyView? {
        guard let ownerID = store.readerAnnotationStudySetID else { return nil }
        let mountedDocumentIDs = Set(store.mountedDocuments.filter { !$0.isTrashed }.map(\.id))
        guard let excerpt = store.excerpts.first(where: {
            $0.studySetID == ownerID && mountedDocumentIDs.contains($0.documentID)
                && (!store.isDocumentReaderVisible || $0.documentID == store.activeDocument?.id)
        }) else { return nil }
        let selection = PendingReaderSelection(
            sourceKind: .existingExcerpt,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            selectedText: excerpt.text,
            ocrText: excerpt.ocrText,
            croppedImagePath: excerpt.imagePath,
            pageRects: excerpt.rects,
            overlayAnchorRect: .zero,
            existingExcerptID: excerpt.id,
            textGeometryAnchor: excerpt.textGeometryAnchor
        )
        let session = ReaderAnnotationSessionController()
        session.pendingSelection = selection
        var view = FloatingExcerptActionBar(
            store: store,
            session: session,
            selection: selection,
            containerSize: CGSize(width: 244, height: 448)
        )
        view.presentsOverflowSnapshot = true
        view._showOverflowActions = State(initialValue: true)
        return AnyView(view)
    }

    private var existingExcerpt: Excerpt? {
        guard let exID = selection.existingExcerptID else { return nil }
        return store.excerpts.first(where: { $0.id == exID })
    }

    private var editableOCRTextBinding: Binding<String> {
        Binding(
            get: { editableOCRText },
            set: { newValue in
                editableOCRText = newValue
                hasEditedPreviewText = true
            }
        )
    }

    private func nonemptyOCRText(_ text: String?) -> String? {
        guard let text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private var hasCommentOrTagDraft: Bool {
        let comment = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = draftTag.replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if store.isDocumentReaderVisible, let existingExcerpt {
            return comment != (existingExcerpt.commentText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                || !tag.isEmpty
        }
        return !comment.isEmpty || !tag.isEmpty
    }

    private func isGeneratedImagePlaceholder(
        _ text: String,
        pageIndex: Int,
        imagePath: String?,
        ocrText: String?,
        isImageSource: Bool
    ) -> Bool {
        guard isImageSource,
              let imagePath,
              !imagePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              nonemptyOCRText(ocrText) == nil else { return false }
        return text == "区域摘录 · P.\(pageIndex + 1)"
            || text == "截图摘录 · P.\(pageIndex + 1)"
    }

    private func savedExcerptContentText(_ excerpt: Excerpt) -> String? {
        if let ocr = nonemptyOCRText(excerpt.ocrText) { return ocr }
        let isImageSource = excerpt.kind == .rectImage
            || excerpt.kind == .lassoImage || excerpt.kind == .ocrText
        if isGeneratedImagePlaceholder(
            excerpt.text,
            pageIndex: excerpt.pageIndex,
            imagePath: excerpt.imagePath,
            ocrText: excerpt.ocrText,
            isImageSource: isImageSource
        ) {
            return nil
        }
        return nonemptyOCRText(excerpt.text)
    }

    private func isImagePlaceholderBody(_ excerpt: Excerpt) -> Bool {
        let isImageSource = excerpt.kind == .rectImage
            || excerpt.kind == .lassoImage || excerpt.kind == .ocrText
        return isGeneratedImagePlaceholder(
            excerpt.text,
            pageIndex: excerpt.pageIndex,
            imagePath: excerpt.imagePath,
            ocrText: nil,
            isImageSource: isImageSource
        )
    }

    private func canUseSavedBodyForCloze(_ excerpt: Excerpt) -> Bool {
        guard nonemptyOCRText(excerpt.text) != nil else { return false }
        guard isImagePlaceholderBody(excerpt) else { return true }
        // The cloze engine consumes the saved body, not OCR metadata. A literal
        // that was actually recognized is usable; an old source label is not.
        guard let ocr = nonemptyOCRText(excerpt.ocrText) else { return false }
        return excerpt.text == ocr.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func resolvedUneditedPreviewText(for sel: PendingReaderSelection) -> String {
        if let ocr = nonemptyOCRText(sel.ocrText) { return ocr }
        if let exID = sel.existingExcerptID,
           let ex = store.excerpts.first(where: { $0.id == exID }) {
            // Existing selections repeat the saved text; never fall back to the
            // pending copy after excluding a generated image placeholder.
            return savedExcerptContentText(ex) ?? ""
        }
        let isImageSource = sel.sourceKind == .rectSelection
            || sel.sourceKind == .lassoSelection || sel.sourceKind == .ocrSelection
        if isGeneratedImagePlaceholder(
            sel.selectedText,
            pageIndex: sel.pageIndex,
            imagePath: sel.croppedImagePath,
            ocrText: sel.ocrText,
            isImageSource: isImageSource
        ) {
            return ""
        }
        return sel.selectedText
    }

    private var effectivePreviewText: String {
        if hasEditedPreviewText { return editableOCRText }
        return resolvedUneditedPreviewText(for: selection)
    }

    private func paletteToggleButton(slotWidth: CGFloat) -> some View {
        Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                showFull16Palette.toggle()
            }
        } label: {
            MarginMN4Icon(showFull16Palette ? .chevronUp : .colorPalette, size: 18)
                .foregroundStyle(showFull16Palette ? hudAccent : hudPrimaryText)
                .frame(width: slotWidth, height: primaryRowHeight)
                .background(showFull16Palette || hoveredActionKey == "palette" ? hudHoverBg : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .onHover { inside in
            hoveredActionKey = inside ? "palette" : (hoveredActionKey == "palette" ? nil : hoveredActionKey)
        }
        .help(showFull16Palette ? "收起 16 色摘录色板" : "展开 16 色摘录色板")
        .accessibilityLabel("摘录颜色")
        .accessibilityValue(showFull16Palette ? "已展开" : "已收起")
    }

    private func overflowMenu(slotWidth: CGFloat) -> some View {
        Button {
            hoveredOverflowAction = nil
            showOverflowActions.toggle()
        } label: {
            MarginMN4Icon(.ellipsis, size: 18)
                .foregroundStyle(showOverflowActions ? hudAccent : hudPrimaryText)
                .frame(width: slotWidth, height: primaryRowHeight)
                .background(showOverflowActions || hoveredActionKey == "more" ? hudHoverBg : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .onHover { inside in
            hoveredActionKey = inside ? "more" : (hoveredActionKey == "more" ? nil : hoveredActionKey)
        }
        .help("更多摘录操作")
        .accessibilityLabel("更多摘录操作")
        .accessibilityValue(showOverflowActions ? "已展开" : "已收起")
        .accessibilityIdentifier("reader.excerpt.more")
    }

    private var overflowActionsPopover: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if !store.isDocumentReaderVisible {
                    overflowActionButton("合并至卡片") {
                        if let existing = existingExcerpt {
                            mergeExistingExcerptIntoTargetNode(existing)
                        } else {
                            mergeIntoFocusedOrLatestCard()
                        }
                    }
                    overflowActionButton("设为标题") {
                        if let existing = existingExcerpt {
                            applyExistingExcerptAsCardTitle(existing)
                        } else {
                            applySelectionAsFocusedCardTitle()
                        }
                    }
                }
                overflowActionButton("划重点 / 填空") { prepareClozeFromMenu() }
                overflowActionButton("评论与填空选项…") {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        showCommentComposer = true
                    }
                }
                if selectionDocumentForTOC?.format == .pdf {
                    overflowActionButton("折叠选中区域") { foldPDFSelection() }
                    overflowActionButton("将选区原页加入重组清单") {
                        showOverflowActions = false
                        if let scoped = ReaderPDFPageSelections.pending(selection, in: store) {
                            store.virtualPDFEditorRequest = .init(mode: .create, selection: scoped)
                        }
                    }
                }
                overflowSectionDivider
                Text("页面外边距")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(hudSecondaryText)
                    .frame(height: 18, alignment: .leading)
                    .padding(.horizontal, 8)
                HStack(spacing: 4) {
                    overflowActionButton("右侧", isSelected: selectedMarginExpansion == .rightNoteMargin) {
                        selectedMarginExpansion = .rightNoteMargin
                    }
                    .accessibilityLabel("右侧页边距")
                    overflowActionButton("两侧", isSelected: selectedMarginExpansion == .wideBilateralMargin) {
                        selectedMarginExpansion = .wideBilateralMargin
                    }
                    .accessibilityLabel("双侧页边距")
                    overflowActionButton("收起", isSelected: selectedMarginExpansion == .none) {
                        selectedMarginExpansion = .none
                    }
                    .accessibilityLabel("还原页边距")
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
                overflowSectionDivider
                overflowActionButton("插入目录", isEnabled: selectionDocumentForTOC?.format == .pdf && !isAddingToTOC) { addSelectionToDocumentTOC() }
                overflowActionButton("识别文字…", isEnabled: !isPerformingLiveOCR) { triggerLiveVisionOCR() }
                if !store.isDocumentReaderVisible {
                    overflowActionButton("编辑关联卡片…") { openLinkedCardInInspector() }
                }
                if store.isDocumentReaderVisible {
                    overflowActionButton("查找释义", isEnabled: nonemptyOCRText(effectivePreviewText) != nil) {
                        lookupSelectionDefinition()
                    }
                    overflowActionButton("搜索选中文字", isEnabled: nonemptyOCRText(effectivePreviewText) != nil) {
                        searchSelection()
                    }
                    if ReaderTranslationSupport.isAvailable {
                        overflowActionButton("翻译选中文字", isEnabled: nonemptyOCRText(effectivePreviewText) != nil) {
                            guard let text = nonemptyOCRText(effectivePreviewText) else { return }
                            translationText = text
                            isTranslationPresented = true
                        }
                    }
                }
                overflowActionButton("朗读选中文字", isEnabled: nonemptyOCRText(effectivePreviewText) != nil) {
                    guard let text = nonemptyOCRText(effectivePreviewText) else { return }
                    let started = ReaderSpeechSynthesizerBridge.shared.toggleSpeak(text)
                    store.showToast(started ? "开始离线朗读" : "已停止朗读")
                }
                overflowActionButton("打开研究视图", isEnabled: nonemptyOCRText(effectivePreviewText) != nil) {
                    lookupInResearchDrawer()
                }
                overflowSectionDivider
                if let existing = existingExcerpt {
                    overflowActionButton("删除摘录", isDestructive: true) {
                        session.deleteExcerpt(id: existing.id, store: store)
                    }
                }
                overflowActionButton("清除选区") { dismissAndClearNativeSelections() }
            }
            .padding(6)
        }
        .frame(
            width: 244,
            height: min(max(120, containerSize.height - 80), existingExcerpt == nil ? 340 : 368)
        )
        .background(hudBg)
        .mn4ReaderArrowCursor()
        .preferredColorScheme(.dark)
        .onExitCommand {
            showOverflowActions = false
            hoveredOverflowAction = nil
        }
    }

    private var overflowSectionDivider: some View {
        Rectangle()
            .fill(hudDivider)
            .frame(height: MarginTokens.Stroke.hairline)
            .padding(.vertical, 4)
    }

    private func overflowActionButton(
        _ title: String,
        isEnabled: Bool = true,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: isDestructive ? .destructive : nil) {
            showOverflowActions = false
            hoveredOverflowAction = nil
            action()
        } label: {
            Text(title)
                .font(MarginTokens.Typography.subbarTitle)
                .lineLimit(1)
                .foregroundStyle(
                    !isEnabled ? hudSecondaryText
                        : (isDestructive ? MarginTokens.ExcerptHUD.deleteTint.color
                            : (isSelected ? MarginTokens.ExcerptHUD.linkTint.color : hudPrimaryText))
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(isSelected || hoveredOverflowAction == title ? hudHoverBg : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand(enabled: isEnabled)
        .disabled(!isEnabled)
        .onHover { inside in
            hoveredOverflowAction = inside ? title : (hoveredOverflowAction == title ? nil : hoveredOverflowAction)
        }
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "已选中" : "")
    }

    private func dismissAndClearNativeSelections() {
        cancelLiveOCR()
        showOverflowActions = false
        hoveredOverflowAction = nil
        session.pendingSelection = nil
        ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
        ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
    }

    @ViewBuilder
    public var body: some View {
        if presentsOverflowSnapshot {
            if showOverflowActions {
                overflowActionsPopover
            }
        } else {
            floatingBarBody
        }
    }

    @ViewBuilder
    private var floatingBarBody: some View {
        let paneRange = effectivePaneHorizontalRange(for: selection.overlayAnchorRect, in: containerSize)
        let paneWidth = max(0, paneRange.upperBound - paneRange.lowerBound)
        let outerWidth = min(paneWidth, compactRowWidth + hudHostInset * 2)
        let placement = anchoredPlacement(
            for: selection.overlayAnchorRect,
            in: containerSize,
            paneRange: paneRange,
            outerWidth: outerWidth
        )
        let horizontalArrowInset: CGFloat = placement.resolvedEdge.isVertical ? 0 : hudPointerHeight
        let verticalArrowInset: CGFloat = placement.resolvedEdge.isVertical ? hudPointerHeight : 0
        let maxAllowedWidth = max(0, placement.size.width - horizontalArrowInset - hudHostInset * 2)
        let maxAllowedHeight = max(0, placement.size.height - verticalArrowInset - hudHostInset * 2)
        let bubbleArrowOffset = max(
            0,
            placement.arrowOffset - hudShadowPad
        )

        MN4HeadlessCompactHUDHost(palette: store.palette) {
            MarginAnchoredPopoverBubble(
                palette: store.palette,
                placementEdge: placement.resolvedEdge,
                arrowOffset: bubbleArrowOffset,
                cornerRadius: Self.qbCornerRadius,
                showsArrow: true,
                backgroundFill: hudBg
            ) {
                boundedCapsule(
                    maxAllowedWidth: maxAllowedWidth,
                    maxAllowedHeight: maxAllowedHeight
                )
            }
            .mn4ReaderArrowCursor()
            .padding(hudShadowPad)
        }
        .frame(maxWidth: placement.size.width)
        .fixedSize(horizontal: false, vertical: true)
        .opacity(maxAllowedWidth > 0 && maxAllowedHeight > 0 ? 1 : 0)
        .allowsHitTesting(maxAllowedWidth > 0 && maxAllowedHeight > 0)
        .popover(isPresented: $showOverflowActions, attachmentAnchor: .point(.trailing), arrowEdge: .bottom) {
            overflowActionsPopover
        }
        .readerTranslationPresentation(isPresented: $isTranslationPresented, text: translationText)
        .background(ReaderLivePaletteGeometryMarker().allowsHitTesting(false))
        .position(x: placement.center.x, y: placement.center.y)
        .animation(placementFlipAnimation, value: placement.resolvedEdge)
        .onAppear {
            MarginLiveTelemetryBridge.shared.updateSelection(
                text: selection.selectedText,
                documentID: selection.documentID,
                pageIndex: selection.pageIndex,
                rect: CodableRect(selection.overlayAnchorRect, isNormalized: false)
            )
            draftComment = store.isDocumentReaderVisible ? (existingExcerpt?.commentText ?? "") : ""
            hasEditedPreviewText = false
            showOCRPreviewEditor = selection.sourceKind == .ocrSelection
            editableOCRText = resolvedUneditedPreviewText(for: selection)
            if selection.sourceKind == .ocrSelection && (selection.ocrText ?? "").isEmpty {
                triggerLiveVisionOCR()
            }
        }
        .onChange(of: selection.id) { _, _ in
            MarginLiveTelemetryBridge.shared.updateSelection(text: selection.selectedText,
                documentID: selection.documentID, pageIndex: selection.pageIndex,
                rect: CodableRect(selection.overlayAnchorRect, isNormalized: false))
            isTranslationPresented = false
            translationText = ""
            showOverflowActions = false
            hoveredOverflowAction = nil
            cancelLiveOCR()
            showFull16Palette = false
            showCommentComposer = false
            showOCRPreviewEditor = selection.sourceKind == .ocrSelection
            draftComment = store.isDocumentReaderVisible ? (existingExcerpt?.commentText ?? "") : ""
            draftTag = ""
            draftClozeSub = ""
            draftClozeHint = ""
            hoveredActionKey = nil
            measuredCapsuleSize = .zero
            hasEditedPreviewText = false
            editableOCRText = resolvedUneditedPreviewText(for: selection)
            if selection.sourceKind == .ocrSelection && (selection.ocrText ?? "").isEmpty {
                triggerLiveVisionOCR()
            }
        }
        .onChange(of: selection.selectedText) { _, _ in
            MarginLiveTelemetryBridge.shared.updateSelection(text: selection.selectedText,
                documentID: selection.documentID, pageIndex: selection.pageIndex,
                rect: CodableRect(selection.overlayAnchorRect, isNormalized: false))
            if !hasEditedPreviewText {
                editableOCRText = resolvedUneditedPreviewText(for: selection)
            }
        }
        .onChange(of: selection.ocrText) { _, _ in
            if !hasEditedPreviewText {
                editableOCRText = resolvedUneditedPreviewText(for: selection)
            }
        }
        .onDisappear {
            MarginLiveTelemetryBridge.shared.clearSelection(forDocumentID: selection.documentID)
            showOverflowActions = false
            hoveredOverflowAction = nil
            cancelLiveOCR()
        }
        .onExitCommand {
            if isTranslationPresented {
                isTranslationPresented = false
            } else if showOverflowActions {
                showOverflowActions = false
                hoveredOverflowAction = nil
            } else if showFull16Palette || showCommentComposer || showOCRPreviewEditor || isPerformingLiveOCR {
                showFull16Palette = false
                showCommentComposer = false
                showOCRPreviewEditor = false
                cancelLiveOCR()
            } else {
                dismissAndClearNativeSelections()
            }
        }
    }

    // MARK: - Primary Row & Pointer

    private func measuredCapsuleContents(
        maxAllowedWidth: CGFloat,
        fixedWidth: CGFloat? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            primaryCapsuleRow(maxAllowedWidth: maxAllowedWidth)
            if showFull16Palette {
                paletteGridSection(maxAllowedWidth: maxAllowedWidth)
                    .overlay(alignment: .top) { hudHorizontalHairline }
            }
            if showOCRPreviewEditor || isPerformingLiveOCR {
                ocrPreviewSection(maxAllowedWidth: maxAllowedWidth)
                    .overlay(alignment: .top) { hudHorizontalHairline }
            }
            if showCommentComposer {
                commentAndClozeComposerSection(maxAllowedWidth: maxAllowedWidth)
                    .overlay(alignment: .top) { hudHorizontalHairline }
            }
        }
        .frame(width: fixedWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear { measuredCapsuleSize = geometry.size }
                    .onChange(of: geometry.size) { _, size in measuredCapsuleSize = size }
                    .allowsHitTesting(false)
            }
        )
    }

    @ViewBuilder
    private func boundedCapsule(maxAllowedWidth: CGFloat, maxAllowedHeight: CGFloat) -> some View {
        let scrollWidth = maxAllowedWidth
        if measuredCapsuleSize.height > maxAllowedHeight && scrollWidth > 0 {
            ScrollView(.vertical, showsIndicators: true) {
                measuredCapsuleContents(maxAllowedWidth: scrollWidth, fixedWidth: scrollWidth)
            }
            .frame(width: scrollWidth, height: maxAllowedHeight)
        } else {
            measuredCapsuleContents(maxAllowedWidth: maxAllowedWidth)
                .frame(maxHeight: maxAllowedHeight, alignment: .top)
                .clipped()
        }
    }

    private func primaryIconRow(slotWidth: CGFloat, showsLabels: Bool = false) -> some View {
        HStack(spacing: 0) {
            mn4VectorActionButton(
                id: "copy", glyph: .copyClip, label: showsLabels ? "复制" : nil,
                tooltip: "复制文本或截图 (⌘C)；拖到文档标签可重组选区原页", slotWidth: slotWidth
            ) {
                copySelectionToClipboard()
            }
            .onDrag {
                guard let scoped = ReaderPDFPageSelections.pending(selection, in: store) else { return NSItemProvider() }
                return scoped.dragProvider()
            }
            capsuleDivider

            mn4VectorActionButton(
                id: "excerpt", glyph: store.isDocumentReaderVisible ? .highlighter : .autoAddMindMap, label: showsLabels ? "摘录" : nil,
                tooltip: store.isDocumentReaderVisible
                    ? (existingExcerpt == nil ? "保存文档高亮 (⌘E)" : "修改高亮颜色")
                    : (existingExcerpt?.linkedNodeID == nil ? "摘录并加入脑图 (⌘E)" : "在脑图中定位卡片"),
                slotWidth: slotWidth
            ) {
                if store.isDocumentReaderVisible {
                    if existingExcerpt != nil {
                        withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) { showFull16Palette.toggle() }
                    } else {
                        commitNewExcerpt(autoAddNode: false, insertAsChild: false)
                    }
                } else if let existing = existingExcerpt {
                    if let nodeID = existing.linkedNodeID {
                        store.jumpToMindMapNode(nodeID)
                    } else {
                        promoteExistingExcerptToMindMap(existing)
                    }
                } else {
                    commitNewExcerpt(autoAddNode: true, insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true)
                }
            }
            capsuleDivider

            if selectionDocumentForTOC?.format == .pdf {
                let linked = selection.existingExcerptID.map { id in store.pdfExtendedNotes.contains { $0.sourceExcerptID == id } } ?? false
                mn4VectorActionButton(id: "extend", glyph: .extendNote, label: showsLabels ? "留白" : nil,
                    tooltip: linked ? "查看此摘录的扩展笔记" : "为选区创建扩展笔记", slotWidth: slotWidth) {
                    do { try session.extendAsPaper(selection, in: store) }
                    catch { store.showToast(error.localizedDescription) }
                }
            } else {
                mn4VectorActionButton(id: "extend", glyph: .extendMargin, label: showsLabels ? "边距" : nil,
                    tooltip: selectedMarginExpansion == .none ? "展开右侧页边距" : "还原页边距", slotWidth: slotWidth) {
                    selectedMarginExpansion = selectedMarginExpansion == .none ? .rightNoteMargin : .none
                }
            }
            capsuleDivider

            mn4VectorActionButton(
                id: "comment", glyph: .commentBubble, label: showsLabels ? "评论" : nil,
                tooltip: store.isDocumentReaderVisible ? "编辑文档备注或标签" : "添加评论或标签", slotWidth: slotWidth
            ) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showCommentComposer.toggle()
                }
            }
            capsuleDivider

            paletteToggleButton(slotWidth: slotWidth)
            capsuleDivider
            ForEach(quickSwatchIndices, id: \.self) { index in
                swatchCircleButton(index: index, size: 16, hitWidth: slotWidth)
                capsuleDivider
            }
            if let existing = existingExcerpt {
                Button {
                    session.deleteExcerpt(id: existing.id, store: store)
                } label: {
                    let isDangerHover = hoveredActionKey == "delete"
                    MarginMN4Icon(.libraryTrash, size: 16.5, lineWidth: 1.50)
                        .foregroundStyle(isDangerHover ? store.palette.statusDanger.color : hudPrimaryText)
                        .frame(width: slotWidth, height: primaryRowHeight)
                        .background(isDangerHover ? store.palette.statusDanger.opacity(0.22) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .onHover { inside in
                    hoveredActionKey = inside ? "delete" : (hoveredActionKey == "delete" ? nil : hoveredActionKey)
                }
                .help("删除摘录高亮 (Delete)")
                .accessibilityLabel("删除摘录")
                .accessibilityIdentifier("reader.excerpt.delete")
                capsuleDivider
            }
            overflowMenu(slotWidth: slotWidth)
        }
        .frame(height: primaryRowHeight)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func primaryCapsuleRow(maxAllowedWidth: CGFloat) -> some View {
        let width = min(compactRowWidth, maxAllowedWidth)
        return ViewThatFits(in: .horizontal) {
            primaryIconRow(slotWidth: compactSlotWidth, showsLabels: true)
            primaryIconRow(slotWidth: compactSlotWidth)
            primaryIconRow(slotWidth: narrowSlotWidth)
            ScrollView(.horizontal, showsIndicators: false) {
                primaryIconRow(slotWidth: narrowSlotWidth)
            }
            .frame(width: width, height: primaryRowHeight)
        }
        .frame(width: width, height: primaryRowHeight)
    }

    private var hudHorizontalHairline: some View {
        Rectangle()
            .fill(hudDivider)
            .frame(height: MarginTokens.Stroke.hairline)
    }

    private func paletteGridSection(maxAllowedWidth: CGFloat) -> some View {
        let panelInset = min(MarginTokens.Spacing.md, maxAllowedWidth * 0.5)
        let contentWidth = max(0, maxAllowedWidth - panelInset * 2)
        let gap: CGFloat = 6
        let preferredCellWidth: CGFloat = 28
        let columnCount = max(1, min(8, Int((contentWidth + gap) / (preferredCellWidth + gap))))
        let fittedCellWidth = max(0, min(preferredCellWidth, (contentWidth - CGFloat(columnCount - 1) * gap) / CGFloat(columnCount)))
        let gridWidth = fittedCellWidth * CGFloat(columnCount) + gap * CGFloat(columnCount - 1)
        return VStack(alignment: .center, spacing: MarginTokens.Spacing.sm) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(fittedCellWidth), spacing: gap), count: columnCount),
                alignment: .center,
                spacing: MarginTokens.Spacing.xxs
            ) {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    swatchCircleButton(index: swatch.index, size: min(18, fittedCellWidth), hitWidth: fittedCellWidth)
                }
            }
            .frame(width: gridWidth)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text("样式")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(hudSecondaryText)
                    HStack(spacing: MarginTokens.Stroke.hairline) { fillStyleButtons }
                }
                .fixedSize(horizontal: true, vertical: false)
                HStack(spacing: MarginTokens.Stroke.hairline) { fillStyleButtons }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: MarginTokens.Spacing.xxs) { fillStyleButtons }
            }
            .frame(width: contentWidth)
        }
        .frame(width: contentWidth)
        .padding(.horizontal, panelInset)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private var fillStyleButtons: some View {
        ForEach(MN4ExcerptFillStyle.allCases, id: \.rawValue) { style in
            let selected = session.excerptFillStyle == style
            Button {
                session.excerptFillStyle = style
            } label: {
                MN4ReaderVectorIcon(MN4ReaderVectorGlyphKind.forFillStyle(style), size: 18, lineWidth: 1.50)
                    .foregroundStyle(selected ? hudAccent : hudPrimaryText)
                    .frame(width: 36, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(selected ? hudAccent.opacity(0.20) : hudHoverBg)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mn4ReaderPointingHand()
            .help(style.displayTitle)
            .accessibilityLabel(style.displayTitle)
            .accessibilityValue(selected ? "已选中" : "")
        }
    }

    private func ocrPreviewSection(maxAllowedWidth: CGFloat) -> some View {
        let panelInset = min(MarginTokens.Spacing.md, maxAllowedWidth * 0.5)
        let subPanelWidth = max(0, maxAllowedWidth - panelInset * 2)
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.excerptVisionOCR, size: 14)
                    .foregroundStyle(hudAccent)
                Text(isPerformingLiveOCR ? "离线文字识别中…" : "OCR 文本")
                    .lineLimit(1)
                    .font(MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(hudSecondaryText)
                Spacer()
                if isPerformingLiveOCR {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        copyToPasteboard(effectivePreviewText)
                        store.showToast("已复制识别文本")
                    } label: {
                        Text("复制")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(hudAccent)
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand(enabled: nonemptyOCRText(effectivePreviewText) != nil)
                    .disabled(nonemptyOCRText(effectivePreviewText) == nil)
                }
            }
            .frame(width: subPanelWidth)

            TextEditor(text: editableOCRTextBinding)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(hudPrimaryText)
                .scrollContentBackground(.hidden)
                .padding(MarginTokens.Spacing.xs)
                .frame(width: subPanelWidth, height: 64)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(hudElevatedBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(hudBorder, lineWidth: MarginTokens.Stroke.hairline)
                )

            HStack(spacing: MarginTokens.Spacing.xs) {
                Spacer()
                if let existing = existingExcerpt {
                    let saveAsNew = shouldSaveOCRAsNewExcerpt(existing)
                    hudPillConfirmButton(saveAsNew ? "另存为文字摘录" : "保存 OCR 文本") {
                        if saveAsNew {
                            commitOCRAsNewTextExcerpt()
                        } else {
                            saveEditedOCRToExistingExcerpt(existing)
                        }
                    }
                } else {
                    hudPillConfirmButton(store.isDocumentReaderVisible ? "保存文字摘录" : "转文字摘录入脑图") {
                        commitOCRAsNewTextExcerpt()
                    }
                    .disabled(nonemptyOCRText(editableOCRText) == nil)
                }
            }
            .frame(width: subPanelWidth)
        }
        .padding(.horizontal, panelInset)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func commentAndClozeComposerSection(maxAllowedWidth: CGFloat) -> some View {
        let panelInset = min(MarginTokens.Spacing.md, maxAllowedWidth * 0.5)
        let composerMaxW = max(0, maxAllowedWidth - panelInset * 2)
        let stacksFields = composerMaxW < 196
        let fieldLayout = stacksFields
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: MarginTokens.Spacing.xs))
            : AnyLayout(HStackLayout(spacing: MarginTokens.Spacing.xs))
        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            fieldLayout {
                hudDarkTextField(
                    store.isDocumentReaderVisible ? "文档备注…" : "添加批注（支持 Markdown / $公式$）…",
                    text: $draftComment
                )
                    .frame(maxWidth: .infinity)
                    .onSubmit { commitCommentAndTag() }

                hudDarkTextField("#标签", text: $draftTag)
                    .frame(width: stacksFields ? nil : 78)
                    .onSubmit { commitCommentAndTag() }

                hudPillConfirmButton("保存") {
                    commitCommentAndTag()
                }
                .disabled(!hasCommentOrTagDraft)

                if !store.isDocumentReaderVisible {
                    hudPillSecondaryButton("详情") {
                        openLinkedCardInInspector()
                    }
                }
            }
            .frame(width: composerMaxW)

            if !effectivePreviewText.isEmpty {
                fieldLayout {
                    hudDarkTextField("填空关键词（留空则整段设为填空）", text: $draftClozeSub)
                        .frame(maxWidth: .infinity)
                        .onSubmit { createClozeWithCustomSubstring() }

                    hudDarkTextField("提示词", text: $draftClozeHint)
                        .frame(width: stacksFields ? nil : 70)
                        .onSubmit { createClozeWithCustomSubstring() }

                    hudPillSecondaryButton("设为填空") {
                        createClozeWithCustomSubstring()
                    }
                }
                .frame(width: composerMaxW)
            }
        }
        .padding(.horizontal, panelInset)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func hudDarkTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(
            "",
            text: text,
            prompt: Text(placeholder).foregroundStyle(hudSecondaryText)
        )
            .textFieldStyle(.plain)
            .font(MarginTokens.Typography.subbarTitle)
            .foregroundStyle(hudPrimaryText)
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill(hudElevatedBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .strokeBorder(hudBorder, lineWidth: MarginTokens.Stroke.hairline)
            )
    }

    private func hudPillConfirmButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(store.palette.onAccentForeground.color)
                .padding(.horizontal, MarginTokens.Spacing.md)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(hudAccent)
                )
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
    }

    private func hudPillSecondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .font(MarginTokens.Typography.subbarTitle)
                .foregroundStyle(hudPrimaryText)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(hudHoverBg)
                )
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
    }

    // MARK: - Compact action controls

    private func mn4VectorActionButton(
        id: String,
        glyph: MN4ReaderVectorGlyphKind,
        label: String?,
        tooltip: String,
        slotWidth: CGFloat = 27,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = (hoveredActionKey == id)
        let isActive = (id == "comment" && showCommentComposer)
            || (id == "extend" && selectionDocumentForTOC?.format != .pdf && selectedMarginExpansion != .none)
        return Button(action: action) {
            Group {
                if let label {
                    Text(label)
                        .font(MarginTokens.Typography.subbarTitle)
                        .lineLimit(1)
                } else {
                    MN4ReaderVectorIcon(glyph, size: 18, lineWidth: 1.50)
                }
            }
            .foregroundStyle(hudPrimaryText)
            .frame(width: label == nil ? slotWidth : MarginTokens.ExcerptHUD.textActionWidth, height: primaryRowHeight)
            .background(isHovered || isActive ? hudHoverBg : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .onHover { inside in
            hoveredActionKey = inside ? id : (hoveredActionKey == id ? nil : hoveredActionKey)
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityValue(isActive ? "已开启" : "")
        .accessibilityIdentifier("reader.excerpt.\(id)")
    }

    private func swatchCircleButton(index: Int, size: CGFloat, hitWidth: CGFloat? = nil) -> some View {
        let swatch = MarginTokens.swatch(index)
        let isSelected = (existingExcerpt?.colorIndex ?? store.activeColorIndex) == index
        return Button {
            if let existingID = selection.existingExcerptID {
                session.updateExcerptColor(id: existingID, colorIndex: index, store: store)
            } else {
                store.activeColorIndex = index
                commitNewExcerpt(
                    colorOverride: index,
                    autoAddNode: store.activeStudySet?.autoAddToMindMap,
                    insertAsChild: store.activeStudySet?.autoInsertAsChild
                )
            }
        } label: {
            MarginMN4SwatchDot(colorIndex: index, size: size, isSelected: isSelected, onDarkSurface: true)
                .frame(width: hitWidth ?? (size + MarginTokens.Spacing.xxs), height: primaryRowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .help(swatch.name)
        .accessibilityLabel(swatch.name)
        .accessibilityValue(isSelected ? "已选中" : "")
    }

    private var capsuleDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.48))
            .frame(width: 1.0, height: primaryRowHeight)
    }

    // MARK: - Action Handlers

    private func lookupInResearchDrawer() {
        guard let query = nonemptyOCRText(effectivePreviewText),
              store.requestResearch(query: query) else { return }
        dismissAndClearNativeSelections()
    }

    private func lookupSelectionDefinition() {
        guard let text = nonemptyOCRText(effectivePreviewText),
              let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let anchor = contentView.convert(windowPoint, from: nil)
        contentView.showDefinition(for: NSAttributedString(string: text), at: anchor)
        dismissAndClearNativeSelections()
    }

    private func searchSelection() {
        guard let text = nonemptyOCRText(effectivePreviewText) else { return }
        store.omniSearchQuery = text
        store.isOmniSearchPresented = true
        dismissAndClearNativeSelections()
    }

    private func foldPDFSelection() {
        guard let document = selectionDocumentForTOC, document.format == .pdf,
              let pdf = PDFDocument(url: URL(fileURLWithPath: document.filePath)),
              let page = pdf.page(at: selection.pageIndex) else { return }
        let media = page.bounds(for: .mediaBox)
        let region = selection.pageRects.reduce(CGRect.null) { bounds, item in
            let rect = ReaderPDFGeometry.resolvedHighlight(item, mediaBounds: media) ?? .null
            return bounds.union(rect)
        }
        guard let band = PDFReadingFoldLayout.band(pageIndex: selection.pageIndex, media: media,
                                                        rotation: page.rotation, rect: region) else { return }
        showOverflowActions = false
        session.clearCrossPaneTextSelections(exceptDocumentID: nil)
        session.pendingSelection = nil
        store.savePDFReadingFold(.init(title: "第 \(selection.pageIndex + 1) 页 · 区域", bands: [band]), for: document)
    }

    private func prepareClozeFromMenu() {
        if existingExcerpt != nil {
            createClozeWithCustomSubstring()
        } else {
            commitNewClozeExcerpt()
        }
    }

    private func updatedSelectionWithEditedOCR() -> PendingReaderSelection {
        var sel = selection
        let trimmed = editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasEditedPreviewText {
            sel.ocrText = trimmed
            sel.selectedText = trimmed
        } else if let recognized = nonemptyOCRText(sel.ocrText) {
            sel.ocrText = recognized
            if sel.selectedText.isEmpty {
                sel.selectedText = recognized
            }
        }
        return sel
    }

    private func commitNewExcerpt(colorOverride: Int? = nil, autoAddNode: Bool?, insertAsChild: Bool?) {
        let sel = updatedSelectionWithEditedOCR()
        let color = colorOverride ?? store.activeColorIndex
        _ = session.commitSelectionAsExcerpt(
            selection: sel,
            colorIndex: color,
            autoAddNode: autoAddNode,
            insertAsChild: insertAsChild,
            store: store
        )
    }

    private func ensureClozeFlashcardSynced(for excerpt: Excerpt) -> Bool {
        // A reading annotation can contain recall markup without creating a deck.
        guard !store.isDocumentReaderVisible else { return true }
        let studySetID = excerpt.studySetID.isEmpty ? (store.activeStudySet?.id ?? "") : excerpt.studySetID
        guard !studySetID.isEmpty else { return false }
        let deckName = store.studySets.first(where: { $0.id == studySetID })?.title
            ?? store.activeStudySet?.title
            ?? "默认卡片组"
        let markup = excerpt.effectiveClozeMarkup
        let plainBack = ClozeMarkupEngine.renderDisplayString(from: markup, maskUnrevealed: false)
        let maskedFront = ClozeMarkupEngine.renderDisplayString(from: markup, maskUnrevealed: true)
        let linkedNode = excerpt.linkedNodeID.flatMap { store.database.getNode(id: $0) }
        let frontTitle = linkedNode?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (linkedNode?.title ?? "")
            : String(plainBack.prefix(48))

        let existingCards = store.database.listFlashcards(studySetID: studySetID)
        var card = existingCards.first(where: {
            $0.sourceExcerptID == excerpt.id
                || (excerpt.linkedNodeID != nil && $0.sourceNodeID == excerpt.linkedNodeID && $0.questionMode == .cloze)
        }) ?? Flashcard(
            studySetID: studySetID,
            deckName: deckName,
            sourceNodeID: excerpt.linkedNodeID,
            sourceExcerptID: excerpt.id,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first,
            questionMode: .cloze,
            frontTitle: frontTitle,
            frontPrompt: maskedFront,
            backContent: plainBack,
            clozeMarkup: markup,
            imagePath: excerpt.imagePath,
            tags: linkedNode?.tags ?? [],
            colorIndex: excerpt.colorIndex
        )
        if card.isQuestionManuallyEdited != true {
            card.questionMode = .cloze
            card.clozeMarkup = markup
            card.frontTitle = frontTitle
            card.frontPrompt = maskedFront
        }
        card.backContent = plainBack
        card.colorIndex = excerpt.colorIndex
        card.documentID = excerpt.documentID
        card.pageIndex = excerpt.pageIndex
        card.highlightRect = excerpt.rects.first
        do {
            try store.database.upsertFlashcard(card)
        } catch {
            return false
        }
        store.allFlashcards = store.database.listFlashcards()
        return true
    }

    private func openLinkedCardInInspector() {
        if let existing = existingExcerpt {
            if let nodeID = existing.linkedNodeID {
                store.focusedNodeID = nodeID
                store.selectedNodeIDs = [nodeID]
                store.isCardInspectorOpen = true
                dismissAndClearNativeSelections()
                return
            }
            if let promoted = promoteExistingExcerptToMindMap(existing) {
                store.focusedNodeID = promoted.id
                store.selectedNodeIDs = [promoted.id]
                store.isCardInspectorOpen = true
                dismissAndClearNativeSelections()
                return
            }
        } else {
            let (_, createdNode) = session.commitSelectionAsExcerpt(
                selection: updatedSelectionWithEditedOCR(),
                colorIndex: store.activeColorIndex,
                autoAddNode: true,
                insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                store: store
            )
            if let node = createdNode {
                store.focusedNodeID = node.id
                store.selectedNodeIDs = [node.id]
                store.isCardInspectorOpen = true
            }
            dismissAndClearNativeSelections()
        }
    }

    private func commitNewClozeExcerpt() {
        commitCloze(substring: "", hint: "")
    }

    private func createClozeWithCustomSubstring() {
        commitCloze(substring: draftClozeSub, hint: draftClozeHint)
    }

    private func commitCloze(substring: String, hint: String) {
        let targetSub = substring.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedExcerpt: Excerpt?
        if let existingID = selection.existingExcerptID {
            guard let saved = store.database.getExcerpt(id: existingID) else {
                store.showToast("摘录已不存在，填空草稿尚未保存")
                return
            }
            guard canUseSavedBodyForCloze(saved) else {
                showOCRPreviewEditor = true
                if nonemptyOCRText(effectivePreviewText) == nil {
                    triggerLiveVisionOCR()
                } else {
                    store.showToast("请先保存识别或输入的文本，再添加填空")
                }
                return
            }
            savedExcerpt = saved
        } else {
            guard nonemptyOCRText(effectivePreviewText) != nil else {
                triggerLiveVisionOCR()
                return
            }
            savedExcerpt = nil
        }

        let originalText = savedExcerpt?.text
            ?? effectivePreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasInlineMarkup = originalText.contains("{{")
        let sourceText = hasInlineMarkup ? (savedExcerpt?.effectiveClozeMarkup ?? originalText) : originalText
        let sourceSpans: [ClozeSpan] = hasInlineMarkup ? [] : (savedExcerpt?.clozeSpans ?? [])
        let clozeAnswers = (savedExcerpt?.clozeSpans.map(\.answerText) ?? [])
            + ClozeMarkupEngine.parseTokens(in: sourceText).map(\.answer)
        let canApply: Bool
        if targetSub.isEmpty {
            canApply = !clozeAnswers.isEmpty
                || MarginWorkspaceStore.blockedClozeRanges(in: sourceText, existingSpans: sourceSpans).isEmpty
        } else {
            canApply = MarginWorkspaceStore.findUnclozedRange(
                of: targetSub, in: sourceText, existingSpans: sourceSpans
            ) != nil || clozeAnswers.contains(where: { $0.contains(targetSub) })
        }
        guard canApply else {
            showCommentComposer = true
            store.showToast(targetSub.isEmpty
                ? "正文没有可设置填空的内容，请调整后重试"
                : "已保存正文中未找到该关键词，填空草稿已保留")
            return
        }

        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "添加重点填空")
        var retrySelection = selection
        func preserveDraftAndReport(_ message: String) {
            if session.pendingSelection == nil || session.pendingSelection?.id == selection.id {
                session.pendingSelection = retrySelection
            }
            showCommentComposer = true
            store.showToast(message)
        }

        let excerpt: Excerpt
        if let savedExcerpt {
            excerpt = savedExcerpt
        } else {
            let (created, _) = session.commitSelectionAsExcerpt(
                selection: updatedSelectionWithEditedOCR(),
                colorIndex: store.activeColorIndex,
                autoAddNode: true,
                insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                store: store
            )
            guard let persisted = store.database.getExcerpt(id: created.id) else {
                preserveDraftAndReport("未能创建摘录，填空草稿尚未保存")
                return
            }
            excerpt = persisted
            retrySelection.sourceKind = .existingExcerpt
            retrySelection.existingExcerptID = persisted.id
            retrySelection.selectedText = persisted.text
            retrySelection.ocrText = persisted.ocrText
            retrySelection.croppedImagePath = persisted.imagePath
        }

        let updated: Excerpt
        do {
            guard let result = try ClozeMarkupEngine.applyCloze(
                excerptID: excerpt.id,
                substring: targetSub.isEmpty ? nil : targetSub,
                hint: cleanHint.isEmpty ? nil : cleanHint,
                database: store.database
            ), !result.clozeSpans.isEmpty
                || !ClozeMarkupEngine.parseTokens(in: result.effectiveClozeMarkup).isEmpty else {
                preserveDraftAndReport("未能添加填空，草稿已保留")
                return
            }
            updated = result
        } catch {
            preserveDraftAndReport("填空保存失败，请重试")
            return
        }
        retrySelection.selectedText = updated.text
        retrySelection.ocrText = updated.ocrText
        let didChangeCloze = updated.effectiveClozeMarkup != excerpt.effectiveClozeMarkup
        if savedExcerpt != nil, didChangeCloze, let undoSnapshot {
            MarginUndoManager.shared.pushSnapshot(undoSnapshot)
        }
        let didSync = ensureClozeFlashcardSynced(for: updated)
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
        guard didSync else {
            preserveDraftAndReport("填空已保存，复习卡同步失败，请重试")
            return
        }
        if savedExcerpt != nil, !didChangeCloze, let undoSnapshot {
            MarginUndoManager.shared.pushSnapshot(undoSnapshot)
        }
        draftClozeSub = ""
        draftClozeHint = ""
        if store.isDocumentReaderVisible {
            store.showToast(didChangeCloze ? "已保存文档重点标记" : "文档重点标记已存在")
        } else {
            store.showToast(didChangeCloze
                ? "已添加填空并同步复习卡组"
                : "填空已存在，已同步复习卡组")
        }
    }

    private func mergeIntoFocusedOrLatestCard() {
        if store.focusedNodeID == nil,
           let fallbackID = store.nodes.max(by: { $0.updatedAt < $1.updatedAt })?.id {
            store.focusedNodeID = fallbackID
        }
        session.mergeSelectionIntoFocusedNode(
            selection: updatedSelectionWithEditedOCR(),
            colorIndex: store.activeColorIndex,
            store: store
        )
    }

    private func mergeExistingExcerptIntoTargetNode(_ excerpt: Excerpt) {
        guard let source = store.database.getExcerpt(id: excerpt.id) else {
            store.showToast("摘录已不存在，请重新选择")
            return
        }
        let candidateID = store.focusedNodeID
            ?? store.nodes.filter { $0.studySetID == source.studySetID && $0.id != source.linkedNodeID }
                .max(by: { $0.updatedAt < $1.updatedAt })?.id
        guard let targetID = candidateID, targetID != source.linkedNodeID else {
            if source.linkedNodeID == nil {
                guard let promoted = promoteExistingExcerptToMindMap(source),
                      store.database.getNode(id: promoted.id) != nil,
                      store.database.getExcerpt(id: source.id)?.linkedNodeID == promoted.id else {
                    store.showToast("未能将摘录加入脑图，请重试")
                    return
                }
            } else {
                store.showToast("请先在脑图中点击选择要合并入的目标卡片")
            }
            return
        }

        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "合并摘录至卡片")
        let targetTitle: String?
        do {
            targetTitle = try store.database.inTransaction { () throws -> String? in
                guard var updated = store.database.getExcerpt(id: source.id),
                      updated.linkedNodeID == source.linkedNodeID,
                      var target = store.database.getNode(id: targetID),
                      target.studySetID == updated.studySetID,
                      target.id != updated.linkedNodeID else { return nil }
                let oldLinkedNodeID = updated.linkedNodeID
                let alreadyAttached = target.excerptID == updated.id || target.mergedExcerptIDs.contains(updated.id)
                let text = (nonemptyOCRText(updated.ocrText) ?? updated.text)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !alreadyAttached && !text.isEmpty {
                    target.bodyText = [target.bodyText, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                }
                if target.excerptID != updated.id && !target.mergedExcerptIDs.contains(updated.id) {
                    target.mergedExcerptIDs.append(updated.id)
                }
                if target.imagePath == nil { target.imagePath = updated.imagePath }
                updated.linkedNodeID = target.id
                updated.updatedAt = Date()
                target.updatedAt = Date()
                try store.database.upsertExcerpt(updated)
                try store.database.upsertNode(target)
                if let oldID = oldLinkedNodeID, oldID != target.id,
                   var oldNode = store.database.getNode(id: oldID),
                   oldNode.studySetID == updated.studySetID {
                    oldNode.mergedExcerptIDs.removeAll { $0 == updated.id }
                    if oldNode.excerptID == updated.id { oldNode.excerptID = nil }
                    oldNode.updatedAt = Date()
                    try store.database.upsertNode(oldNode)
                }
                return target.title
            }
        } catch {
            store.showToast("合并摘录失败，请重试")
            return
        }
        guard let targetTitle else {
            store.showToast("摘录或目标卡片已变更，请重新选择")
            return
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
        store.layoutRefreshTrigger = UUID()
        dismissAndClearNativeSelections()
        store.showToast("已合并至卡片「\(targetTitle)」")
    }

    private func applyExistingExcerptAsCardTitle(_ excerpt: Excerpt) {
        let newTitle = effectivePreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else {
            showOCRPreviewEditor = true
            store.showToast("请先识别或输入文字，再设为标题")
            triggerLiveVisionOCR()
            return
        }
        let targetID = store.focusedNodeID ?? excerpt.linkedNodeID
        if let tid = targetID, var node = store.nodes.first(where: { $0.id == tid }) {
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为卡片标题")
            node.title = String(newTitle.prefix(80))
            store.updateNode(node)
            dismissAndClearNativeSelections()
            store.showToast("已设为卡片标题")
        } else if var promoted = promoteExistingExcerptToMindMap(excerpt) {
            promoted.title = String(newTitle.prefix(80))
            promoted.bodyText = ""
            store.updateNode(promoted)
            dismissAndClearNativeSelections()
        }
    }

    private func applySelectionAsFocusedCardTitle() {
        let newTitle = effectivePreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty else {
            showOCRPreviewEditor = true
            store.showToast("请先识别或输入文字，再设为标题")
            triggerLiveVisionOCR()
            return
        }
        if let focusID = store.focusedNodeID,
           var node = store.nodes.first(where: { $0.id == focusID }) {
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为卡片标题")
            node.title = String(newTitle.prefix(80))
            store.updateNode(node)
            dismissAndClearNativeSelections()
            store.showToast("已设为卡片标题")
        } else {
            let (_, createdNode) = session.commitSelectionAsExcerpt(
                selection: updatedSelectionWithEditedOCR(),
                colorIndex: store.activeColorIndex,
                autoAddNode: true,
                insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                store: store
            )
            if var node = createdNode {
                node.title = String(newTitle.prefix(80))
                node.bodyText = ""
                store.updateNode(node)
            }
            dismissAndClearNativeSelections()
            store.showToast("已创建纯标题卡片")
        }
    }

    private func cancelLiveOCR() {
        liveOCRRequestID = nil
        liveOCRTask?.cancel()
        liveOCRTask = nil
        isPerformingLiveOCR = false
    }

    private func triggerLiveVisionOCR() {
        guard !isPerformingLiveOCR else { return }
        guard let doc = store.documents.first(where: { $0.id == selection.documentID }) ?? store.activeDocument,
              doc.id == selection.documentID else { return }
        let requestID = UUID()
        let selectionID = selection.id
        let sourceRoute = store.activeRoute
        liveOCRRequestID = requestID
        showOCRPreviewEditor = true
        isPerformingLiveOCR = true

        let filePath = doc.filePath
        let pageIdx = selection.pageIndex
        let cropRect = selection.pageRects.first
        let lassoPts = selection.lassoNormalizedPoints
        let existingCropPath = selection.croppedImagePath
        let mediaDir = store.database.mediaDirectoryURL

        liveOCRTask = Task.detached(priority: .userInitiated) {
            let result = try? await ReaderExcerptOCRWorker.shared.recognize(
                filePath: filePath,
                pageIndex: pageIdx,
                cropRect: cropRect,
                lassoNormalizedPoints: lassoPts,
                existingCropPath: existingCropPath,
                mediaDirectory: mediaDir
            )
            guard !Task.isCancelled else {
                if let result {
                    await ReaderExcerptOCRWorker.shared.discardUnclaimedSnapshot(
                        result, existingCropPath: existingCropPath, mediaDirectory: mediaDir
                    )
                }
                return
            }
            let keepsSnapshot = await MainActor.run { () -> Bool in
                guard liveOCRRequestID == requestID else { return false }
                liveOCRRequestID = nil
                liveOCRTask = nil
                isPerformingLiveOCR = false
                guard store.activeRoute == sourceRoute,
                      var current = session.pendingSelection,
                      current.id == selectionID,
                      current.documentID == doc.id else { return false }
                guard let result else {
                    store.showToast("未能识别选区文字，请重试")
                    return false
                }
                let recognizedText = nonemptyOCRText(result.fullText)
                if hasEditedPreviewText {
                    current.ocrText = editableOCRText
                } else if let recognizedText {
                    editableOCRText = recognizedText
                    current.ocrText = recognizedText
                }
                if current.croppedImagePath == nil {
                    current.croppedImagePath = result.croppedImagePath
                }
                session.pendingSelection = current
                if hasEditedPreviewText {
                    store.showToast("识别完成，已保留编辑文本")
                } else if recognizedText == nil {
                    store.showToast("选区内未检测到文字")
                } else {
                    store.showToast("已完成离线文字识别")
                }
                return current.croppedImagePath == result.croppedImagePath
            }
            if !keepsSnapshot, let result {
                await ReaderExcerptOCRWorker.shared.discardUnclaimedSnapshot(
                    result, existingCropPath: existingCropPath, mediaDirectory: mediaDir
                )
            }
        }
    }

    private func shouldSaveOCRAsNewExcerpt(_ excerpt: Excerpt) -> Bool {
        let trimmed = editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != excerpt.text
            && !excerpt.clozeSpans.isEmpty && isImagePlaceholderBody(excerpt)
    }

    private func commitOCRAsNewTextExcerpt() {
        guard let text = nonemptyOCRText(editableOCRText) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceExcerpt = existingExcerpt
        var updatedSel = selection
        if let sourceExcerpt {
            updatedSel.id = UUID()
            updatedSel.existingExcerptID = nil
            updatedSel.sourceKind = .textSelection
            if updatedSel.croppedImagePath == nil {
                updatedSel.croppedImagePath = sourceExcerpt.imagePath
            }
        }
        updatedSel.ocrText = trimmed
        updatedSel.selectedText = trimmed
        let (created, _) = session.commitSelectionAsExcerpt(
            selection: updatedSel,
            colorIndex: store.activeColorIndex,
            autoAddNode: !store.isDocumentReaderVisible,
            insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
            store: store
        )
        guard store.database.getExcerpt(id: created.id) != nil else { return }
        if sourceExcerpt != nil {
            dismissAndClearNativeSelections()
        }
    }

    private func saveEditedOCRToExistingExcerpt(_ excerpt: Excerpt) {
        let trimmed = editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "编辑 OCR 摘录")
        let saved: Excerpt?
        do {
            saved = try store.database.inTransaction { () throws -> Excerpt? in
                guard var updated = store.database.getExcerpt(id: excerpt.id),
                      updated.studySetID == excerpt.studySetID,
                      updated.documentID == excerpt.documentID,
                      updated.pageIndex == excerpt.pageIndex,
                      updated.rects == excerpt.rects else { return nil }
                let previousBody = updated.text
                let replacesPlaceholderBody = isImagePlaceholderBody(updated)
                if replacesPlaceholderBody, !trimmed.isEmpty, trimmed != updated.text,
                   !updated.clozeSpans.isEmpty {
                    return nil
                }
                updated.ocrText = trimmed.isEmpty ? nil : trimmed
                if !trimmed.isEmpty {
                    updated.kind = .ocrText
                    if replacesPlaceholderBody || updated.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        updated.text = trimmed
                    }
                }
                if updated.imagePath == nil { updated.imagePath = selection.croppedImagePath }
                updated.updatedAt = Date()
                try store.database.upsertExcerpt(updated)
                if !trimmed.isEmpty,
                   let nodeID = updated.linkedNodeID,
                   var node = store.database.getNode(id: nodeID),
                   node.studySetID == updated.studySetID,
                   node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                       || node.bodyText == "图片摘录"
                        || (replacesPlaceholderBody && node.bodyText == previousBody) {
                    node.bodyText = trimmed
                    node.updatedAt = Date()
                    try store.database.upsertNode(node)
                }
                return updated
            }
        } catch {
            store.showToast("OCR 文本保存失败，请重试")
            return
        }
        guard let saved else {
            store.showToast("摘录或来源已变更，请重新选择后保存")
            return
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
        if var current = session.pendingSelection, current.existingExcerptID == saved.id {
            current.selectedText = saved.text
            current.ocrText = saved.ocrText
            current.croppedImagePath = saved.imagePath
            session.pendingSelection = current
        }
        hasEditedPreviewText = false
        showOCRPreviewEditor = false
        store.showToast("已保存 OCR 文本")
    }

    private func commitCommentAndTag() {
        let comment = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = draftTag.replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasCommentOrTagDraft else { return }
        if store.isDocumentReaderVisible {
            commitDocumentCommentAndTag(comment: comment, tag: tag)
            return
        }

        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "添加批注评论")
        var retrySelection = selection
        func preserveDraftAndReport(_ message: String) {
            if session.pendingSelection == nil { session.pendingSelection = retrySelection }
            store.showToast(message)
        }

        let targetNodeID: String?
        let targetStudySetID: String
        if let existingID = selection.existingExcerptID {
            guard let existing = store.database.getExcerpt(id: existingID) else {
                preserveDraftAndReport("摘录已不存在，批注草稿尚未保存")
                return
            }
            targetStudySetID = existing.studySetID
            if let nodeID = existing.linkedNodeID {
                targetNodeID = nodeID
            } else {
                guard store.activeStudySet?.id == existing.studySetID else {
                    preserveDraftAndReport("请先打开摘录所属学习集，批注草稿尚未保存")
                    return
                }
                targetNodeID = promoteExistingExcerptToMindMap(existing)?.id
            }
        } else {
            let (createdExcerpt, node) = session.commitSelectionAsExcerpt(
                selection: updatedSelectionWithEditedOCR(),
                colorIndex: store.activeColorIndex,
                autoAddNode: true,
                insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
                store: store
            )
            guard let persisted = store.database.getExcerpt(id: createdExcerpt.id) else {
                preserveDraftAndReport("未能创建摘录，批注草稿尚未保存")
                return
            }
            retrySelection.sourceKind = .existingExcerpt
            retrySelection.existingExcerptID = persisted.id
            retrySelection.selectedText = persisted.text
            retrySelection.ocrText = persisted.ocrText
            retrySelection.croppedImagePath = persisted.imagePath
            targetStudySetID = persisted.studySetID
            targetNodeID = persisted.linkedNodeID ?? node?.id
        }
        guard let targetNodeID else {
            preserveDraftAndReport("未找到目标卡片，批注草稿尚未保存")
            return
        }

        let didSave: Bool
        do {
            didSave = try store.database.inTransaction { () throws -> Bool in
                guard var node = store.database.getNode(id: targetNodeID),
                      node.studySetID == targetStudySetID else { return false }
                if !comment.isEmpty {
                    let kind: CommentBlockKind = (comment.contains("$")
                        || comment.contains("\\frac") || comment.contains("\\sum"))
                        ? .latex : (comment.contains("**") || comment.contains("- ") ? .markdown : .plainText)
                    node.comments.append(CommentBlock(kind: kind, content: comment))
                }
                if !tag.isEmpty && !node.tags.contains(tag) { node.tags.append(tag) }
                node.updatedAt = Date()
                try store.database.upsertNode(node)
                return true
            }
        } catch {
            preserveDraftAndReport("批注保存失败，请重试")
            return
        }
        guard didSave else {
            preserveDraftAndReport("目标卡片已不存在，批注草稿尚未保存")
            return
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let studySet = store.activeStudySet {
            store.reloadActiveStudySetContents(for: studySet)
        }
        draftComment = ""
        draftTag = ""
        showCommentComposer = false
        store.showToast("已保存批注")
    }

    private func commitDocumentCommentAndTag(comment: String, tag: String) {
        guard store.isDocumentReaderVisible,
              store.activeDocument?.id == selection.documentID else { return }

        var retrySelection = updatedSelectionWithEditedOCR()
        let targetExcerpt: Excerpt
        if let existingID = selection.existingExcerptID {
            guard let saved = store.database.getExcerpt(id: existingID),
                  saved.studySetID.isEmpty,
                  saved.documentID == selection.documentID else {
                store.showToast("摘录已不存在，备注草稿尚未保存")
                return
            }
            targetExcerpt = saved
        } else {
            let (created, _) = session.commitSelectionAsExcerpt(
                selection: retrySelection,
                colorIndex: store.activeColorIndex,
                autoAddNode: false,
                insertAsChild: false,
                store: store
            )
            guard let saved = store.database.getExcerpt(id: created.id) else {
                session.pendingSelection = retrySelection
                store.showToast("未能创建摘录，备注草稿尚未保存")
                return
            }
            targetExcerpt = saved
        }

        retrySelection.sourceKind = .existingExcerpt
        retrySelection.existingExcerptID = targetExcerpt.id
        retrySelection.selectedText = targetExcerpt.text
        retrySelection.ocrText = targetExcerpt.ocrText
        retrySelection.croppedImagePath = targetExcerpt.imagePath
        session.pendingSelection = retrySelection
        guard store.updateExcerptComment(excerptID: targetExcerpt.id, comment: comment) else { return }

        if !tag.isEmpty {
            guard var saved = store.database.getExcerpt(id: targetExcerpt.id),
                  saved.studySetID.isEmpty,
                  saved.documentID == selection.documentID else {
                store.showToast("摘录已不存在，标签草稿尚未保存")
                return
            }
            if !saved.tags.contains(tag) {
                let snapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "编辑摘录标签")
                saved.tags.append(tag)
                saved.updatedAt = Date()
                do {
                    try store.database.upsertExcerpt(saved)
                } catch {
                    store.showToast("标签保存失败，草稿已保留")
                    return
                }
                if let snapshot { MarginUndoManager.shared.pushSnapshot(snapshot) }
                store.reloadActiveDocumentContents()
            }
        }

        draftComment = comment
        draftTag = ""
        showCommentComposer = false
        store.showToast("已保存文档备注")
    }

    @discardableResult
    private func promoteExistingExcerptToMindMap(_ excerpt: Excerpt) -> MindMapNode? {
        guard !store.isDocumentReaderVisible, let ss = store.activeStudySet else { return nil }
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "摘录加入脑图")
        var updatedEx = excerpt
        let anchorNode = store.focusedNodeID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
            ?? store.activeChildMindMapOwnerID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
            ?? store.nodes.first(where: { $0.parentID == nil })
        let parentID: String? = ss.autoInsertAsChild ? anchorNode?.id : (anchorNode?.parentID ?? anchorNode?.id)
        let parentObj = parentID.flatMap { pid in store.nodes.first(where: { $0.id == pid }) }
        let resolvedOwnerID = parentObj.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? store.activeChildMindMapOwnerID
        let siblings = store.nodes.filter { $0.parentID == parentID && $0.childMindMapOwnerID == resolvedOwnerID }
        let basePosX = (anchorNode?.x ?? 80) + (ss.autoInsertAsChild ? 290 : 0)
        let basePosY = (siblings.last?.y ?? (anchorNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 118)
        let title = String((nonemptyOCRText(excerpt.ocrText) ?? excerpt.text).prefix(26))
        let node = MindMapNode(
            studySetID: ss.id,
            parentID: parentID,
            childMindMapOwnerID: resolvedOwnerID,
            title: title.isEmpty ? "摘录 · P.\(excerpt.pageIndex + 1)" : title,
            bodyText: nonemptyOCRText(excerpt.ocrText) ?? excerpt.text,
            excerptID: excerpt.id,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first,
            imagePath: excerpt.imagePath,
            tags: excerpt.tags,
            colorIndex: excerpt.colorIndex,
            x: basePosX,
            y: basePosY,
            sortOrder: siblings.count
        )
        updatedEx.linkedNodeID = node.id
        do {
            try store.database.inTransaction {
                if let pid = parentID, var pNode = store.database.getNode(id: pid), pNode.isCollapsed {
                    pNode.isCollapsed = false
                    pNode.updatedAt = Date()
                    try store.database.upsertNode(pNode)
                }
                try store.database.upsertExcerpt(updatedEx)
                try store.database.upsertNode(node)
            }
        } catch {
            store.showToast("加入脑图失败，请重试")
            return nil
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        store.reloadActiveStudySetContents(for: ss)
        store.focusedNodeID = node.id
        store.selectedNodeIDs = [node.id]
        store.layoutRefreshTrigger = UUID()
        store.showToast("已加入脑图")
        return node
    }

    private var selectionDocumentForTOC: MarginDocument? {
        if let document = store.activeDocument, document.id == selection.documentID { return document }
        return store.mountedDocuments.first { $0.id == selection.documentID && !$0.isTrashed }
            ?? store.documents.first { $0.id == selection.documentID && !$0.isTrashed }
    }

    private func addSelectionToDocumentTOC() {
        guard let document = selectionDocumentForTOC, document.format == .pdf,
              !document.isTrashed, !isAddingToTOC else { return }
        let firstLine = effectivePreviewText
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageIndex = selection.pageIndex
        let requestID = selection.id
        let title = firstLine.isEmpty ? "章节 · P.\(pageIndex + 1)" : firstLine
        isAddingToTOC = true
        Task { @MainActor in
            let source = await Task.detached(priority: .utility) {
                DocumentTOCEngine.loadSourceTOC(for: document, includeHeuristicFallback: true)
            }.value
            defer { isAddingToTOC = false }
            guard let current = store.database.getDocument(id: document.id),
                  !current.isTrashed, current.format == .pdf,
                  current.filePath == document.filePath else { return }
            do {
                var undoWarning: String?
                do {
                    _ = try DocumentTOCEngine.applyTOCEdit(
                        .insert(title: title, pageIndex: pageIndex, parentID: nil),
                        to: current, sourceItems: source, store: store
                    )
                } catch let error as DocumentTOCEditError where error.persistenceSucceeded {
                    undoWarning = error.localizedDescription
                }
                if store.activeDocument?.id == current.id {
                    store.isLeftDrawerOpen = true
                    store.activeDrawerTab = .toc
                }
                if session.pendingSelection?.id == requestID {
                    dismissAndClearNativeSelections()
                }
                store.showToast(undoWarning ?? "已加入目录：\(title)")
            } catch {
                store.showToast("加入目录失败：\(error.localizedDescription)")
            }
        }
    }

    private func copySelectionToClipboard() {
        let txt = effectivePreviewText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !txt.isEmpty {
            copyToPasteboard(txt)
            store.showToast("已复制选中文本")
        } else if let imgPath = [selection.croppedImagePath, existingExcerpt?.imagePath]
                    .compactMap({ $0 })
                    .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  let img = NSImage(contentsOfFile: imgPath) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([img])
            store.showToast("已复制截图")
        } else {
            store.showToast("选区暂无可复制的文字或图像")
            return
        }
        dismissAndClearNativeSelections()
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func effectivePaneHorizontalRange(for anchor: CGRect, in bounds: CGSize) -> ClosedRange<CGFloat> {
        let width = max(0, bounds.width)
        var lower: CGFloat = 0
        var upper = width
        if isWorkspaceRootOverlay,
           let studySet = store.activeStudySet,
           studySet.viewMode == .splitDocAndMindMap || studySet.viewMode == .splitDocAndOutline {
            let splitX = width * CGFloat(min(0.82, max(0.18, studySet.splitRatio)))
            switch studySet.splitOrientation {
            case .leftMapRightDoc: lower = splitX
            case .leftDocRightMap: upper = splitX
            case .topMapBottomDoc, .topDocBottomMap: break
            }
        }
        let inset = min(MarginTokens.Spacing.sm, (upper - lower) * 0.5)
        return (lower + inset)...(upper - inset)
    }

    private func effectivePaneVerticalRange(in bounds: CGSize) -> ClosedRange<CGFloat> {
        let height = max(0, bounds.height)
        var lower: CGFloat = 0
        var upper = height
        if isWorkspaceRootOverlay {
            if !store.isReaderImmersive {
                lower = max(lower, MarginTokens.topToolbarHeight + MarginTokens.Spacing.xs)
            }
            if let studySet = store.activeStudySet,
               studySet.viewMode == .splitDocAndMindMap || studySet.viewMode == .splitDocAndOutline {
                let splitY = height * CGFloat(min(0.82, max(0.18, studySet.splitRatio)))
                switch studySet.splitOrientation {
                case .topMapBottomDoc: lower = max(lower, splitY)
                case .topDocBottomMap: upper = splitY
                case .leftMapRightDoc, .leftDocRightMap: break
                }
            }
        }
        let inset = min(MarginTokens.Spacing.sm, max(0, (upper - lower) * 0.5))
        let minimumHeight = primaryRowHeight + hudPointerHeight + hudHostInset * 2
        let preferredBottomReserve = MarginTokens.floatingToolCapsuleHeight + MarginTokens.Spacing.sm
        let bottomReserve = min(preferredBottomReserve, max(0, upper - lower - inset * 2 - minimumHeight))
        let resolvedLower = lower + inset
        let resolvedUpper = max(resolvedLower, upper - inset - bottomReserve)
        return resolvedLower...resolvedUpper
    }

    private func anchoredPlacement(
        for anchor: CGRect,
        in bounds: CGSize,
        paneRange: ClosedRange<CGFloat>,
        outerWidth: CGFloat
    ) -> MarginAnchoredPopoverPlacement {
        let verticalRange = effectivePaneVerticalRange(in: bounds)
        let readerPaneBounds = CGRect(
            x: paneRange.lowerBound,
            y: verticalRange.lowerBound,
            width: max(0, paneRange.upperBound - paneRange.lowerBound),
            height: max(0, verticalRange.upperBound - verticalRange.lowerBound)
        )
        let chromeHeight = hudPointerHeight + hudHostInset * 2
        // Measure intrinsic content, not the bounded scroll view, so expanding
        // or collapsing panels cannot make placement feed back into its height.
        let naturalHeight = max(primaryRowHeight, measuredCapsuleSize.height) + chromeHeight
        let minimumHeight = primaryRowHeight + chromeHeight
        let aboveSpace = max(0, anchor.minY - 10 - readerPaneBounds.minY)
        let belowSpace = max(0, readerPaneBounds.maxY - (anchor.maxY + 10))
        let bestVerticalSpace = max(aboveSpace, belowSpace)
        let clampedHeight: CGFloat
        if bestVerticalSpace >= naturalHeight {
            clampedHeight = naturalHeight
        } else if bestVerticalSpace >= minimumHeight {
            clampedHeight = bestVerticalSpace
        } else {
            clampedHeight = min(naturalHeight, max(minimumHeight, readerPaneBounds.height))
        }
        let barSize = CGSize(
            width: max(1, outerWidth),
            height: max(1, min(readerPaneBounds.height, clampedHeight))
        )
        return MarginAnchoredPopoverLayout.resolve(
            anchor: anchor,
            contentSize: barSize,
            containerBounds: readerPaneBounds,
            preferredEdge: .top,
            fallbackOrder: [.bottom, .top],
            gap: 10,
            padding: 0,
            arrowEdgeMargin: compactSlotWidth
        )
    }
}
