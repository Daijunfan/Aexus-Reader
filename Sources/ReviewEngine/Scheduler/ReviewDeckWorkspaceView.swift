import SwiftUI
import AppKit
import AexusCore

/// The review route owns its navigation and presentation. It deliberately does
/// not instantiate the study workspace or its document/mind-map split shell.
public struct ReviewDeckWorkspaceView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    public let deckID: String

    public init(store: AexusWorkspaceStore, deckID: String) {
        self.store = store
        self.deckID = deckID
    }

    public var body: some View {
        ReviewStudioView(store: store, deckID: deckID)
            .id(deckID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(store.palette.windowBackground.color)
            .preferredColorScheme(store.palette.isDark ? .dark : .light)
            .accessibilityIdentifier("workspace.reviewDeck")
    }
}

extension ReviewStudioView {
    var isIndependentReviewWorkspace: Bool { standaloneDeckID != nil }

    var reviewDeckTitle: String {
        selectedDeckName
            ?? standaloneDeckID.flatMap { id in
                store.studySets.first(where: { $0.id == id && !$0.isTrashed })?.title
            }
            ?? currentCard?.deckName
            ?? store.activeStudySet?.title
            ?? "复习"
    }

    var isReviewCardStage: Bool {
        activeTab == .dueStage || activeTab == .cramAllStage
    }

    /// Keep the denominator stable while reviewed cards leave the due queue.
    var reviewSessionProgressText: String {
        let queue = activeQueueCards
        let total = max(sessionInitialCardCount, sessionReviewedCount + queue.count)
        guard total > 0 else { return "0 / 0" }
        let position: Int
        if let card = currentCard, let index = queue.firstIndex(where: { $0.id == card.id }) {
            position = min(total, sessionReviewedCount + index + 1)
        } else {
            position = min(total, sessionReviewedCount)
        }
        return "\(position) / \(total)"
    }

    var reviewSessionCompletedAll: Bool {
        isReviewCardStage && currentCard == nil && (sessionReviewedCount > 0 || !filteredCards.isEmpty)
    }

    var reviewCompletedTotalCount: Int {
        max(sessionReviewedCount, sessionInitialCardCount, filteredCards.count)
    }

    var reviewTitleRailText: String {
        guard isReviewCardStage else { return "复习工作区" }
        if reviewSessionCompletedAll {
            let total = reviewCompletedTotalCount
            return "已完成 \(total) / \(total)"
        }
        return "复习 · \(reviewSessionProgressText)"
    }

    var independentReviewToolbar: some View {
        let titleRailHeight: CGFloat = reviewWindowIsFullScreen ? 0 : 28
        let controlRowHeight: CGFloat = 32

        return VStack(spacing: 0) {
            if !reviewWindowIsFullScreen {
                ZStack {
                    ReviewTitleRailDragHandle()
                    Text(reviewTitleRailText)
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.secondaryText.color)
                        .lineLimit(1)
                        .padding(.horizontal, 84)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity)
                .frame(height: titleRailHeight)
            }

            HStack(spacing: AexusTokens.Spacing.sm) {
                Button {
                    finishIndependentReview()
                } label: {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.chevronLeft, size: 13, lineWidth: 1.55)
                        Text("复习")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .padding(.horizontal, AexusTokens.Spacing.xs)
                    .frame(minWidth: 48, minHeight: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.96))
                .help("返回复习主库")
                .accessibilityIdentifier("review.workspace.back")
                .readerLiveTestableControl(id: "review.workspace.back", label: "返回复习主库") {
                    finishIndependentReview()
                }

                if isReviewCardStage {
                    reviewWorkspaceIcon(
                        isActive: isLeftSidebarOpen,
                        help: "复习队列"
                    ) {
                        withAnimation(reviewAnimation(AexusTokens.Motion.panelSpring)) {
                            isLeftSidebarOpen.toggle()
                            if isLeftSidebarOpen { isRightContextOpen = false }
                        }
                    } content: {
                        ReaderIcon(.listView, size: 16)
                    }
                    .accessibilityIdentifier("review.workspace.queue")
                    .readerLiveTestableControl(id: "review.toolbar.queue", label: "复习队列") {
                        withAnimation(reviewAnimation(AexusTokens.Motion.panelSpring)) {
                            isLeftSidebarOpen.toggle()
                            if isLeftSidebarOpen { isRightContextOpen = false }
                        }
                    }
                } else {
                    Button {
                        activeTab = .dueStage
                        syncCurrentCardSelection()
                    } label: {
                        Text("继续复习")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, AexusTokens.Spacing.sm)
                            .frame(height: 26)
                    }
                    .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.96))
                    .help("返回到期卡片队列")
                }

                Spacer(minLength: AexusTokens.Spacing.md)

                if !undoStack.isEmpty {
                    reviewWorkspaceIcon(help: "撤销上一次评分 (⌘Z)") {
                        performUndoLastReview()
                    } content: {
                        ReaderReviewVectorGlyph(kind: .undoArc, size: 16, lineWidth: 1.5)
                    }
                }

                if isReviewCardStage {
                    reviewSpeechControls
                    reviewSortMenu
                    reviewFilterMenu

                    reviewWorkspaceIcon(
                        isActive: isBackRevealed,
                        help: isBackRevealed ? "翻回正面 (Space)" : "显示答案 (Space)"
                    ) {
                        toggleReviewCardFace()
                    } content: {
                        ReaderReviewVectorGlyph(kind: .flipCard, size: 16, lineWidth: 1.5)
                    }
                    .disabled(currentCard == nil)
                    .accessibilityLabel(isBackRevealed ? "正面" : "翻转")
                    .accessibilityIdentifier("review.workspace.flip")
                    .readerLiveTestableControl(id: "review.toolbar.flip", label: isBackRevealed ? "正面" : "翻转") {
                        guard currentCard != nil else { return }
                        toggleReviewCardFace()
                    }

                    reviewWorkspaceIcon(
                        isActive: isScratchPadPresented,
                        help: "手写草稿演练"
                    ) {
                        isScratchPadPresented.toggle()
                    } content: {
                        ReaderIcon(.renamePencil, size: 16)
                    }
                    .disabled(currentCard == nil)
                    .accessibilityLabel("手写草稿演练")
                    .accessibilityIdentifier("review.workspace.scratch")
                    .readerLiveTestableControl(id: "review.toolbar.scratchpad", label: "手写草稿演练") {
                        guard currentCard != nil else { return }
                        isScratchPadPresented.toggle()
                    }

                    reviewWorkspaceIcon(
                        isActive: isRightContextOpen,
                        help: "查看原卡片、脑图与文档上下文 (C)"
                    ) {
                        withAnimation(reviewAnimation(AexusTokens.Motion.panelSpring)) {
                            isRightContextOpen.toggle()
                            if isRightContextOpen {
                                isLeftSidebarOpen = false
                            }
                        }
                        if isRightContextOpen { loadSourceCropPreview() }
                    } content: {
                        ReaderIcon(.mindMapTree, size: 17)
                    }
                    .disabled(currentCard == nil)
                    .accessibilityLabel("查看上下文")
                    .accessibilityIdentifier("review.workspace.context")
                    .readerLiveTestableControl(id: "review.toolbar.context", label: "查看上下文") {
                        guard currentCard != nil else { return }
                        withAnimation(reviewAnimation(AexusTokens.Motion.panelSpring)) {
                            isRightContextOpen.toggle()
                            if isRightContextOpen {
                                isLeftSidebarOpen = false
                            }
                        }
                        if isRightContextOpen { loadSourceCropPreview() }
                    }
                }

                reviewWorkspaceIcon(
                    isActive: isStatsPopoverPresented,
                    help: "FSRS 统计与复习进度"
                ) {
                    isStatsPopoverPresented.toggle()
                } content: {
                    ReaderReviewVectorGlyph(kind: .barChart, size: 16, lineWidth: 1.5)
                }
                .popover(isPresented: $isStatsPopoverPresented, arrowEdge: .bottom) {
                    reviewStatsQuickPopover
                        .presentationBackground(palette.cardElevatedBackground.color)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                        .onExitCommand { isStatsPopoverPresented = false }
                }
                .accessibilityIdentifier("review.workspace.statistics")
                .readerLiveTestableControl(id: "review.toolbar.statistics", label: "FSRS 统计与复习进度") {
                    isStatsPopoverPresented.toggle()
                }

                reviewWorkspaceIcon(
                    isActive: isSettingsPopoverPresented,
                    help: "翻卡与记忆调度设置"
                ) {
                    isSettingsPopoverPresented.toggle()
                } content: {
                    ReaderIcon(.ellipsis, size: 17)
                }
                .popover(isPresented: $isSettingsPopoverPresented, arrowEdge: .bottom) {
                    reviewSettingsPopover
                        .onExitCommand { isSettingsPopoverPresented = false }
                }
                .accessibilityIdentifier("review.workspace.settings")
                .readerLiveTestableControl(id: "review.toolbar.settings", label: "翻卡与记忆调度设置") {
                    isSettingsPopoverPresented.toggle()
                }
            }
            .foregroundStyle(palette.primaryText.color)
            .padding(.horizontal, AexusTokens.Spacing.md)
            .frame(maxWidth: .infinity)
            .frame(height: controlRowHeight)
            .overlay(alignment: .center) {
                Button {
                    isDeckSelectorPopoverPresented.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text(reviewDeckTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        ReaderIcon(.chevronDown, size: 9, lineWidth: 1.45)
                            .foregroundStyle(palette.mutedText.color)
                        if isReviewCardStage && reviewWindowIsFullScreen {
                            Text(reviewSessionCompletedAll
                                 ? "已完成 \(reviewCompletedTotalCount) / \(reviewCompletedTotalCount)"
                                 : reviewSessionProgressText)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(palette.secondaryText.color)
                                .padding(.leading, 4)
                        }
                    }
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .frame(maxWidth: 280, minHeight: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ReaderReviewTactileButtonStyle(surface: .ghost(palette: palette, isActive: isDeckSelectorPopoverPresented), cornerRadius: AexusTokens.Radius.control, pressedScale: 0.97))
                .popover(isPresented: $isDeckSelectorPopoverPresented, arrowEdge: .bottom) {
                    reviewDeckSelectorPopover
                        .onExitCommand { isDeckSelectorPopoverPresented = false }
                }
                .help("选择本学习集中的卡片组")
                .accessibilityIdentifier("review.workspace.deckProgress")
                .readerLiveTestableControl(id: "review.toolbar.deckProgress", label: reviewDeckTitle) {
                    isDeckSelectorPopoverPresented.toggle()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: titleRailHeight + controlRowHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.toolbarBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)
        }
        .popover(isPresented: $isGeneratePopoverPresented, arrowEdge: .bottom) {
            generateDeckPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
                .onExitCommand { isGeneratePopoverPresented = false }
        }
        .popover(isPresented: $isNewCardPopoverPresented, arrowEdge: .bottom) {
            newCardPopover
                .presentationBackground(palette.cardElevatedBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
                .onExitCommand { isNewCardPopoverPresented = false }
        }
        .accessibilityIdentifier("review.workspace.toolbar")
    }

    private func reviewWorkspaceIcon<Content: View>(
        isActive: Bool = false,
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let buttonCornerRadius: CGFloat = 7
        return Button(action: action) {
            content()
                .foregroundStyle(isActive ? palette.accent.color : palette.secondaryText.color)
                .frame(width: 30, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: buttonCornerRadius, style: .continuous))
        }
        .buttonStyle(ReaderReviewTactileButtonStyle(
            surface: .ghost(palette: palette, isActive: isActive),
            cornerRadius: buttonCornerRadius,
            pressedScale: 0.94
        ))
        .clipShape(RoundedRectangle(cornerRadius: buttonCornerRadius, style: .continuous))
        .help(help)
    }

    func finishIndependentReview() {
        isScratchPadPresented = false
        isLeftSidebarOpen = false
        isRightContextOpen = false
        isStatsPopoverPresented = false
        isSettingsPopoverPresented = false
        isReviewFilterPopoverPresented = false
        isDeckSelectorPopoverPresented = false
        isEditPopoverPresented = false
        isGeneratePopoverPresented = false
        isNewCardPopoverPresented = false
        isExportSheetPresented = false
        renameDeckSourceName = nil
        removeKeyboardShortcuts()
        ReviewSessionUndoBridge.shared.unregisterSession(store: store, sessionToken: undoSessionToken)
        store.openLibrary(section: .review)
    }
}

/// Native 28pt titlebar drag & double-click-zoom rail above the interactive toolbar row.
private struct ReviewTitleRailDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = TitleRailView()
        view.identifier = NSUserInterfaceItemIdentifier("review.workspaceTitleRail")
        view.setAccessibilityElement(true)
        view.setAccessibilityIdentifier("review.workspaceTitleRail")
        view.setAccessibilityLabel("复习工作区标题栏")
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TitleRailView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
}
