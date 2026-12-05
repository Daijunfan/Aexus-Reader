import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import MarginCore
import XmindCore

public typealias CardRichInspectorView = RichCardEditorView



// MARK: - MarginNote 4 reference-based rich card editor

@MainActor
public struct RichCardEditorView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public let nodeID: String
    public var showsHeaderBar: Bool
    private var snapshotSurface: RichCardPopoverSnapshotSurface? = nil

    @State private var draftNodeID: String?
    @State private var draftStudySetID: String?
    @State private var draftTitle: String = ""
    @State private var draftBodyText: String = ""
    @State private var persistedDraftTitle: String = ""
    @State private var persistedDraftBodyText: String = ""
    @State private var commentDrafts: [String: String] = [:]
    @State private var isExcerptClozeSelectMode: Bool = false
    @State private var isEditingBodyRaw: Bool = false
    @State private var excerptSelectedRange: NSRange = NSRange(location: 0, length: 0)
    @State private var quickClozeHint: String = ""
    @State private var showClozeHintInput: Bool = false
    @State private var isSwatchGridExpanded: Bool = false

    // Inline Comment Composer & Bottom Monochrome Toolbar Popovers
    @State private var composerDraft: String = ""
    @State private var composerAsLatexBlock: Bool = false
    @State private var showFormulaPopover: Bool = false
    @State private var showImagePopover: Bool = false
    @State private var showHierarchyPopover: Bool = false
    @State private var showCardMorePopover: Bool = false
    @State private var showCardActionsPopover: Bool = false
    @State private var activeCommentPopoverID: String? = nil

    // Drag-and-Drop Reordering State (Comments & Merged Excerpts)
    @State private var draggedCommentID: String? = nil
    @State private var dropTargetCommentID: String? = nil
    @State private var draggedMergedExcerptID: String? = nil
    @State private var dropTargetMergedExcerptID: String? = nil
    @State private var commentDragIdentifier = "com.aexus.marginreader.card-comment." + UUID().uuidString.lowercased()
    @State private var mergedExcerptDragIdentifier = "com.aexus.marginreader.card-excerpt." + UUID().uuidString.lowercased()

    // Inline Comment Editing & Tags / CrossLinks State
    @State private var editingCommentBlockIDs: Set<String> = []
    @State private var newTagInput: String = ""
    @State private var linkSearchQuery: String = ""
    @State private var newLinkLabel: String = "关联"
    @State private var newLinkStyle: CrossLinkStyle = .curvedArrow
    @State private var isLinkPickerExpanded: Bool = false
    @State private var lastUndoCoalesceKey: String = ""
    @State private var lastUndoTimestamp: Date = .distantPast
    @FocusState private var isComposerFocused: Bool
    @FocusState private var isTagInputFocused: Bool
    @State private var isTagEditorVisible: Bool = false
    @State private var pendingCardDrafts: [String: PendingCardDraft] = [:]

    private struct PendingCardDraft {
        var studySetID: String
        var comment: String
        var isLatex: Bool
        var tag: String
        var title: String?
        var body: String?
        var comments: [String: String]

        var hasContent: Bool {
            !comment.isEmpty || !tag.isEmpty || title != nil || body != nil || !comments.isEmpty
        }
    }

    private final class CardDraftRecoveryBucket {
        weak var store: MarginWorkspaceStore?
        var drafts: [String: PendingCardDraft] = [:]

        init(store: MarginWorkspaceStore) { self.store = store }
    }

    private static var recoveryByStore: [ObjectIdentifier: CardDraftRecoveryBucket] = [:]

    public init(store: MarginWorkspaceStore, nodeID: String, showsHeaderBar: Bool = true) {
        self.store = store
        self.nodeID = nodeID
        self.showsHeaderBar = showsHeaderBar
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    @MainActor
    init(
        store: MarginWorkspaceStore,
        nodeID: String,
        snapshotSurface: RichCardPopoverSnapshotSurface,
        commentID: String? = nil
    ) {
        self.init(store: store, nodeID: nodeID)
        self.snapshotSurface = snapshotSurface
        self._showCardActionsPopover = State(initialValue: snapshotSurface == .reviewActions)
        self._isSwatchGridExpanded = State(initialValue: snapshotSurface == .color)
        self._showImagePopover = State(initialValue: snapshotSurface == .image)
        self._showFormulaPopover = State(initialValue: snapshotSurface == .formula)
        self._showHierarchyPopover = State(initialValue: snapshotSurface == .hierarchy)
        self._showCardMorePopover = State(initialValue: snapshotSurface == .more)
        if snapshotSurface == .commentActions, let commentID {
            self._activeCommentPopoverID = State(initialValue: commentID)
            self._editingCommentBlockIDs = State(initialValue: Set([commentID]))
        }
    }

    private var palette: MarginThemePalette { store.palette }

    private var currentNode: MindMapNode? {
        guard case .studySet(let studySetID) = store.activeRoute,
              store.activeStudySet?.id == studySetID else { return nil }
        return store.nodes.first { $0.id == nodeID && $0.studySetID == studySetID }
    }

    private var primaryExcerpt: Excerpt? {
        guard let exID = currentNode?.excerptID else { return nil }
        return store.excerpts.first(where: { $0.id == exID })
    }

    private var mergedExcerpts: [Excerpt] {
        guard let node = currentNode, !node.mergedExcerptIDs.isEmpty else { return [] }
        let exMap = Dictionary(uniqueKeysWithValues: store.excerpts.map { ($0.id, $0) })
        return node.mergedExcerptIDs.compactMap { exMap[$0] }
    }

    private var relatedCrossLinks: (outgoing: [CrossLink], incoming: [CrossLink]) {
        let validIDs = Set(store.nodes.map(\.id))
        let out = store.crossLinks.filter { $0.sourceNodeID == nodeID && validIDs.contains($0.targetNodeID) }
        let inc = store.crossLinks.filter { $0.targetNodeID == nodeID && validIDs.contains($0.sourceNodeID) }
        return (out, inc)
    }

    private var linkedFlashcards: [Flashcard] {
        store.studySetFlashcards.filter { $0.sourceNodeID == nodeID }
    }

    private func resolvedBodyMarkup(for node: MindMapNode) -> String {
        if CardClozeMarkup.contains(node.bodyText) {
            return node.bodyText
        }
        if let ex = primaryExcerpt, !ex.clozeSpans.isEmpty, ex.text == node.bodyText {
            return ex.effectiveClozeMarkup
        }
        return node.bodyText
    }

    private var selectedExcerptSubstring: String? {
        guard let range = CardClozeMarkup.trimmedRange(excerptSelectedRange, in: draftBodyText) else { return nil }
        return (draftBodyText as NSString).substring(with: range)
    }

    private func dismissInspectorPopovers() {
        isSwatchGridExpanded = false
        showFormulaPopover = false
        showImagePopover = false
        showHierarchyPopover = false
        showCardMorePopover = false
        showCardActionsPopover = false
        activeCommentPopoverID = nil
    }

    private func resetEditorContext(previousNodeID: String) {
        retainEditorDraftsForRecovery()
        let unsavedTitle = draftNodeID == previousNodeID && draftTitle != persistedDraftTitle ? draftTitle : nil
        let unsavedBody = draftNodeID == previousNodeID && draftBodyText != persistedDraftBodyText ? draftBodyText : nil
        // Failed saves and unsubmitted text remain owned by their original card.
        if draftNodeID == previousNodeID, let previousStudySetID = draftStudySetID,
           store.nodes.contains(where: { $0.id == previousNodeID }),
           !composerDraft.isEmpty || !newTagInput.isEmpty || !commentDrafts.isEmpty
            || unsavedTitle != nil || unsavedBody != nil {
            pendingCardDrafts[previousNodeID] = PendingCardDraft(
                studySetID: previousStudySetID,
                comment: composerDraft, isLatex: composerAsLatexBlock, tag: newTagInput,
                title: unsavedTitle, body: unsavedBody, comments: commentDrafts
            )
        } else {
            pendingCardDrafts.removeValue(forKey: previousNodeID)
        }
        draftNodeID = nil
        let pending = pendingCardDrafts.removeValue(forKey: nodeID).flatMap { draft in
            draft.studySetID == currentNode?.studySetID ? draft : nil
        }
        composerDraft = pending?.comment ?? ""
        composerAsLatexBlock = pending?.isLatex ?? false
        newTagInput = pending?.tag ?? ""
        commentDrafts = pending?.comments ?? [:]
        isTagEditorVisible = !newTagInput.isEmpty
        isComposerFocused = false
        isTagInputFocused = false
        dismissInspectorPopovers()
        lastUndoCoalesceKey = ""
        lastUndoTimestamp = .distantPast
        excerptSelectedRange = NSRange(location: 0, length: 0)
        quickClozeHint = ""
        isEditingBodyRaw = false
        isExcerptClozeSelectMode = false
        showClozeHintInput = false
        editingCommentBlockIDs.removeAll()
        draggedCommentID = nil
        dropTargetCommentID = nil
        draggedMergedExcerptID = nil
        dropTargetMergedExcerptID = nil
        linkSearchQuery = ""
        newLinkLabel = "关联"
        newLinkStyle = .curvedArrow
        isLinkPickerExpanded = false
        if let refreshed = currentNode {
            syncDrafts(from: refreshed)
            if let title = pending?.title { draftTitle = title }
            if let body = pending?.body {
                draftBodyText = body
                isEditingBodyRaw = true
            }
            editingCommentBlockIDs = Set(commentDrafts.keys)
        } else {
            draftTitle = ""
            draftBodyText = ""
            persistedDraftTitle = ""
            persistedDraftBodyText = ""
        }
    }

    @ViewBuilder
    private func snapshotPopoverContent(surface: RichCardPopoverSnapshotSurface, node: MindMapNode) -> some View {
        switch surface {
        case .reviewActions:
            if showCardActionsPopover { cardReviewActionsPopover(node: node) }
        case .color:
            if isSwatchGridExpanded { cardColorPopover(node: node) }
        case .commentActions:
            if let commentID = activeCommentPopoverID, node.comments.count >= 2,
               let index = node.comments.firstIndex(where: { $0.id == commentID }) {
                cardCommentActionsPopover(node: node, index: index, block: node.comments[index])
            }
        case .image:
            if showImagePopover { cardImagePopover(node: node) }
        case .formula:
            if showFormulaPopover { cardFormulaPopover(node: node) }
        case .hierarchy:
            if showHierarchyPopover { cardHierarchyPopover(node: node) }
        case .more:
            if showCardMorePopover { cardMorePopover(node: node) }
        }
    }

    public var body: some View {
        Group {
            if let snapshotSurface {
                if let node = currentNode {
                    snapshotPopoverContent(surface: snapshotSurface, node: node)
                        .onAppear { syncDrafts(from: node) }
                }
            } else if let node = currentNode {
                VStack(spacing: 0) {
                    if showsHeaderBar {
                        unifiedInspectorTopBar(node: node)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 0) {
                                unifiedMN4CardPaperStream(node: node)

                                if isLinkPickerExpanded || !relatedCrossLinks.outgoing.isEmpty || !relatedCrossLinks.incoming.isEmpty {
                                    MN4CardStreamHairlineDivider(color: palette.divider.color)
                                        .padding(.horizontal, MarginTokens.Spacing.lg)
                                    crossLinksCompactSection(node: node)
                                        .padding(MarginTokens.Spacing.lg)
                                        .id("card-links")
                                }
                            }
                            .padding(.top, MarginTokens.Spacing.xs)
                            .padding(.bottom, MarginTokens.Spacing.lg)
                        }
                        .onChange(of: isComposerFocused) { _, focused in
                            if focused {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    proxy.scrollTo("comment-composer", anchor: .bottom)
                                }
                            }
                        }
                        .onChange(of: isTagInputFocused) { _, focused in
                            if focused {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    proxy.scrollTo("card-tags", anchor: .bottom)
                                }
                            }
                        }
                        .onChange(of: isLinkPickerExpanded) { _, expanded in
                            if expanded {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    proxy.scrollTo("card-links", anchor: .bottom)
                                }
                            }
                        }
                        .onChange(of: node.comments.count) { oldCount, newCount in
                            if newCount > oldCount, let lastID = node.comments.last?.id {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    proxy.scrollTo(lastID, anchor: .bottom)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomMonochromeLightToolbar(node: node)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.cardBackground.color)
                .preferredColorScheme(palette.isDark ? .dark : .light)
                .onAppear {
                    MindMapEditorOutlineBootstrap.registerIfNeeded()
                    syncDrafts(from: node)
                }
                .onChange(of: node.updatedAt) { _, _ in
                    reconcilePersistedDrafts(from: node)
                }
            } else {
                emptyInspectorPlaceholder
            }
        }
        .onChange(of: nodeID) { previousNodeID, _ in
            resetEditorContext(previousNodeID: previousNodeID)
        }
        .onChange(of: store.activeRoute) { _, _ in
            retainEditorDraftsForRecovery()
            pendingCardDrafts.removeAll()
            composerDraft = ""
            newTagInput = ""
            commentDrafts.removeAll()
            draftNodeID = nil
            resetEditorContext(previousNodeID: nodeID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginWorkspaceWillChangeStudySet)) { notification in
            guard let owner = notification.object as? MarginWorkspaceStore, owner === store else { return }
            retainEditorDraftsForRecovery()
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginFlushNotebookVersion, object: store)) { message in
            guard let request = message.userInfo?["request"] as? NotebookVersionEditFlush,
                  let study = store.activeStudySet, request.owner == NotebookVersionOwner(kind: .study, id: study.id) else { return }
            if !commitPendingEditorDrafts() { request.decline("卡片编辑尚未提交。") }
        }
        .onDisappear { retainEditorDraftsForRecovery() }
    }

    private func syncDrafts(from node: MindMapNode) {
        draftNodeID = node.id
        draftStudySetID = node.studySetID
        draftTitle = node.title
        draftBodyText = resolvedBodyMarkup(for: node)
        persistedDraftTitle = node.title
        persistedDraftBodyText = draftBodyText
        if snapshotSurface == nil, let recovered = takeRecoveredDraft(for: node) {
            if let title = recovered.title { draftTitle = title }
            if let body = recovered.body {
                draftBodyText = body
                isEditingBodyRaw = true
            }
            composerDraft = recovered.comment
            composerAsLatexBlock = recovered.isLatex
            newTagInput = recovered.tag
            isTagEditorVisible = !newTagInput.isEmpty
            let validIDs = Set(node.comments.map(\.id))
            commentDrafts = recovered.comments.filter { validIDs.contains($0.key) }
            editingCommentBlockIDs = Set(commentDrafts.keys)
        }
    }

    private func reconcilePersistedDrafts(from node: MindMapNode) {
        guard draftNodeID == node.id else { return }
        let effectiveBody = resolvedBodyMarkup(for: node)
        let titleIsClean = draftTitle == persistedDraftTitle || draftTitle == node.title
        let bodyIsClean = draftBodyText == persistedDraftBodyText || draftBodyText == effectiveBody
        if titleIsClean && draftTitle != node.title {
            lastUndoCoalesceKey = ""
            draftTitle = node.title
        }
        if bodyIsClean && draftBodyText != effectiveBody {
            lastUndoCoalesceKey = ""
            draftBodyText = effectiveBody
        }
        persistedDraftTitle = node.title
        persistedDraftBodyText = effectiveBody
    }

    private func retainEditorDraftsForRecovery() {
        guard snapshotSurface == nil else { return }
        Self.recoveryByStore = Self.recoveryByStore.filter { $0.value.store != nil }
        let storeID = ObjectIdentifier(store)
        var drafts = pendingCardDrafts.filter { $0.value.hasContent }
        if let ownerNodeID = draftNodeID, let studySetID = draftStudySetID {
            let current = PendingCardDraft(
                studySetID: studySetID,
                comment: composerDraft, isLatex: composerAsLatexBlock, tag: newTagInput,
                title: draftTitle != persistedDraftTitle ? draftTitle : nil,
                body: draftBodyText != persistedDraftBodyText ? draftBodyText : nil,
                comments: commentDrafts
            )
            if current.hasContent {
                drafts[ownerNodeID] = current
            } else {
                drafts.removeValue(forKey: ownerNodeID)
                Self.recoveryByStore[storeID]?.drafts.removeValue(forKey: ownerNodeID)
            }
        }
        if !drafts.isEmpty {
            let bucket = Self.recoveryByStore[storeID] ?? CardDraftRecoveryBucket(store: store)
            for (ownerNodeID, draft) in drafts { bucket.drafts[ownerNodeID] = draft }
            Self.recoveryByStore[storeID] = bucket
        }
        if Self.recoveryByStore[storeID]?.drafts.isEmpty == true {
            Self.recoveryByStore.removeValue(forKey: storeID)
        }
    }

    private func takeRecoveredDraft(for node: MindMapNode) -> PendingCardDraft? {
        let storeID = ObjectIdentifier(store)
        guard let bucket = Self.recoveryByStore[storeID], bucket.store === store,
              let draft = bucket.drafts.removeValue(forKey: node.id) else { return nil }
        if bucket.drafts.isEmpty { Self.recoveryByStore.removeValue(forKey: storeID) }
        guard draft.studySetID == node.studySetID else { return nil }
        return draft
    }

    // MARK: - 1. Compact card type, color and close controls

    private func unifiedInspectorTopBar(node: MindMapNode) -> some View {
        let inReviewDeck = !linkedFlashcards.isEmpty

        return VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                Button {
                    let shouldPresent = !showCardActionsPopover
                    dismissInspectorPopovers()
                    showCardActionsPopover = shouldPresent
                } label: {
                    HStack(spacing: 4) {
                        Text(inReviewDeck ? "复习卡片" : "笔记卡片")
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                        MarginMN4Icon(.chevronDown, size: 8, lineWidth: 1.50)
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(
                        showCardActionsPopover
                            ? palette.accent.color
                            : palette.primaryText.color
                    )
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(showCardActionsPopover ? palette.selectionFill.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(MN4InspectorPressStyle())
                .fixedSize()
                .accessibilityLabel("卡片与复习操作")
                .accessibilityValue(showCardActionsPopover ? "已展开" : "已收起")
                .accessibilityIdentifier("mn4.cardEditor.reviewActions")
                .help("添加、同步或开始复习")
                .popover(isPresented: $showCardActionsPopover, arrowEdge: .bottom) {
                    cardReviewActionsPopover(node: node)
                }

                Spacer(minLength: MarginTokens.Spacing.sm)

                MN4InspectorIconButton(
                    palette: palette,
                    isActive: isSwatchGridExpanded,
                    size: 28,
                    helpText: "卡片颜色：\(MarginTokens.swatch(node.colorIndex).name)",
                    action: {
                        let shouldPresent = !isSwatchGridExpanded
                        dismissInspectorPopovers()
                        isSwatchGridExpanded = shouldPresent
                    }
                ) {
                    MarginMN4SwatchDot(
                        colorIndex: node.colorIndex,
                        size: 15,
                        isSelected: false,
                        onDarkSurface: palette.isDark
                    )
                }
                .popover(isPresented: $isSwatchGridExpanded, arrowEdge: .bottom) {
                    cardColorPopover(node: node)
                }

                MN4InspectorIconButton(
                    palette: palette,
                    size: 28,
                    helpText: "收起卡片编辑器 (⌥⌘I)",
                    action: {
                        guard commitPendingEditorDrafts() else { return }
                        dismissInspectorPopovers()
                        store.isCardInspectorOpen = false
                        store.editingNodeID = nil
                    }
                ) {
                    MarginMN4Icon(.chevronDown, size: 8.5, lineWidth: 1.50)
                        .foregroundStyle(palette.cardBackground.color)
                        .frame(width: 17, height: 17)
                        .background(Circle().fill(palette.secondaryText.color))
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: max(38, MarginTokens.mindMapSubToolbarHeight + 4))
            .background(palette.subtleSurface.withOpacity(palette.isDark ? 0.52 : 0.62).color)

            MN4CardStreamHairlineDivider(color: palette.divider.color)
        }
    }

    private func cardReviewActionsPopover(node: MindMapNode) -> some View {
        let inReviewDeck = !linkedFlashcards.isEmpty

        return VStack(alignment: .leading, spacing: 2) {
            Text(inReviewDeck ? "已添加到复习卡片组" : "笔记卡片")
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.vertical, MarginTokens.Spacing.xs)

            MN4CardStreamHairlineDivider(color: palette.divider.color)
                .padding(.vertical, 2)

            MN4PopoverMenuRow(
                title: inReviewDeck ? "同步最新内容至复习卡片" : "添加到复习",
                palette: palette,
                iconKind: inReviewDeck ? .refresh : .libraryAddReview
            ) {
                dismissInspectorPopovers()
                upsertFlashcardFromNode(node)
            }

            MN4PopoverMenuRow(
                title: "开始复习",
                palette: palette,
                iconKind: .play
            ) {
                guard commitPendingEditorDrafts() else { return }
                dismissInspectorPopovers()
                store.openReviewDeck(deckID: node.studySetID)
            }
            .disabled(!inReviewDeck)

            if inReviewDeck {
                MN4CardStreamHairlineDivider(color: palette.divider.color)
                    .padding(.vertical, 2)

                MN4PopoverMenuRow(
                    title: "从复习卡片组移除",
                    palette: palette,
                    iconKind: .libraryTrash,
                    isDestructive: true
                ) {
                    dismissInspectorPopovers()
                    removeFlashcardsForNode(node)
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 220)
        .background(palette.cardBackground.color)
        .presentationBackground(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("卡片与复习操作")
        .onExitCommand { showCardActionsPopover = false }
    }

    private func cardMorePopover(node: MindMapNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if node.documentID != nil || node.pageIndex != nil {
                MN4PopoverMenuRow(
                    title: node.pageIndex.map { "返回原文 · 第 \($0 + 1) 页" } ?? "返回原文",
                    palette: palette,
                    iconKind: .excerptJumpSource
                ) {
                    showCardMorePopover = false
                    store.jumpToPDFSource(ofNodeID: node.id)
                }
            }

            MN4PopoverMenuRow(
                title: isExcerptClozeSelectMode ? "完成划词填空" : "划词填空",
                palette: palette,
                iconKind: .excerptClozeBracket
            ) {
                guard commitTitleAndBody(), let current = currentNode else { return }
                showCardMorePopover = false
                if isExcerptClozeSelectMode {
                    isExcerptClozeSelectMode = false
                    excerptSelectedRange = NSRange(location: 0, length: 0)
                } else {
                    draftBodyText = resolvedBodyMarkup(for: current)
                    isEditingBodyRaw = false
                    isExcerptClozeSelectMode = true
                }
            }
            .disabled(resolvedBodyMarkup(for: node).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            MN4PopoverMenuRow(
                title: "复制卡片内容",
                palette: palette,
                iconKind: .copyClip
            ) {
                showCardMorePopover = false
                let text = ([node.title, resolvedBodyMarkup(for: node)] + node.comments.map(\.content))
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .joined(separator: "\n\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }

            MN4CardStreamHairlineDivider(color: palette.divider.color)
                .padding(.vertical, 3)

            MN4PopoverMenuRow(
                title: "关联卡片",
                palette: palette,
                iconKind: .mindMapCrossLinkArc
            ) {
                showCardMorePopover = false
                isLinkPickerExpanded = true
            }
            MN4PopoverMenuRow(
                title: store.recallMaskEnabled ? "关闭回忆遮罩" : "开启回忆遮罩",
                palette: palette,
                iconKind: .excerptRecallMask
            ) {
                showCardMorePopover = false
                store.recallMaskEnabled.toggle()
            }
            MN4PopoverMenuRow(
                title: store.focusedBranchNodeID == node.id ? "退出焦点分支" : "聚焦当前分支",
                palette: palette,
                iconKind: .mindMapFocusTarget
            ) {
                showCardMorePopover = false
                store.focusedBranchNodeID = (store.focusedBranchNodeID == node.id) ? nil : node.id
                store.layoutRefreshTrigger = UUID()
            }
            MN4PopoverMenuRow(
                title: node.hasChildMindMap ? "进入独立子脑图" : "转化为独立子脑图",
                palette: palette,
                iconKind: .mindMapChildMapPortal
            ) {
                showCardMorePopover = false
                store.enterChildMindMap(ownerNodeID: node.id)
            }

            MN4CardStreamHairlineDivider(color: palette.divider.color)
                .padding(.vertical, 3)

            MN4PopoverMenuRow(
                title: "删除此卡片",
                palette: palette,
                iconKind: .libraryTrash,
                isDestructive: true
            ) {
                showCardMorePopover = false
                store.deleteNodesWithUndo(ids: [node.id])
                store.isCardInspectorOpen = false
                store.editingNodeID = nil
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 216)
        .background(palette.cardBackground.color)
        .presentationBackground(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    // MARK: - 2. Official 16-Color 8×2 Swatch Palette (1:1 MarginNote 4 `defaultExcerptColorTemplate`)

    private func cardColorPopover(node: MindMapNode) -> some View {
        compactSwatchRow(node: node)
            .padding(MarginTokens.Spacing.lg)
            .frame(width: 248)
            .background(palette.cardBackground.color)
            .presentationBackground(palette.cardBackground.color)
            .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func compactSwatchRow(node: MindMapNode) -> some View {
        let activeSwatch = MarginTokens.swatch(node.colorIndex)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("卡片颜色")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.mutedText.color)
                Spacer(minLength: 4)
                Text(activeSwatch.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.secondaryText.color)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 8), spacing: 6) {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    Button {
                        guard applyCardColor(swatch.index, to: node) else { return }
                        isSwatchGridExpanded = false
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: swatch.index,
                            size: 16,
                            isSelected: node.colorIndex == swatch.index,
                            onDarkSurface: palette.isDark
                        )
                        .frame(height: 20)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(swatch.name)
                }
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
    }

    private func applyCardColor(_ colorIdx: Int, to node: MindMapNode) -> Bool {
        guard let current = currentNode, current.id == node.id else { return false }
        let clamped = max(0, min(15, colorIdx))
        guard current.colorIndex != clamped else { return true }
        return mutateNode(
            undoKey: "color_\(node.id)",
            actionName: "修改卡片颜色",
            coalesce: false,
            recordUndo: true
        ) { n in
            n.colorIndex = clamped
        }
    }

    // MARK: - 3. Continuous MarginNote 4 Card Paper Stream (0.5pt Hairline Border + Unified 12pt Grid)

    private func unifiedMN4CardPaperStream(node: MindMapNode) -> some View {
        let swatch = MarginTokens.swatch(node.colorIndex)
        let effectiveBody = resolvedBodyMarkup(for: node)
        let hasBody = !effectiveBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            // The editor is one continuous sheet; the excerpt color belongs to the canvas card.
            // 3A. Borderless title input and a quiet paper divider.
            HStack(alignment: .center, spacing: MarginTokens.Spacing.xs) {
                TextField("添加卡片标题…", text: $draftTitle, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1...3)
                    .foregroundStyle(palette.primaryText.color)
                    .onSubmit {
                        commitTitleAndBody()
                    }
                    .onChange(of: draftTitle) { _, newVal in
                        guard draftNodeID == node.id else { return }
                        if newVal != node.title {
                            mutateNode(undoKey: "title_\(node.id)", actionName: "编辑卡片标题", coalesce: true) {
                                $0.title = newVal
                            }
                        }
                    }

                if hasBody && draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        promoteFirstSentenceToTitle(from: node)
                    } label: {
                        HStack(spacing: 3) {
                            MarginMN4Icon(.setAsTitle, size: 11.5, lineWidth: 1.45)
                            Text("设为标题")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(palette.secondaryText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.subtleSurface.color)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("提取摘录首句作为卡片标题")
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.lg)
            .padding(.vertical, 10)
            .background(palette.cardBackground.color)

            MN4CardStreamHairlineDivider(color: palette.divider.color)
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .background(palette.cardBackground.color)

            // Only mounted paper blocks retain decoded thumbnails and active image tasks.
            // 3B–3F. Unified Card Paper Body Stream
            LazyVStack(alignment: .leading, spacing: 0) {
                // Primary source excerpt, with editing actions shown only when needed.
                primaryExcerptStreamBlock(node: node, swatch: swatch, effectiveBody: effectiveBody)

                // Merged excerpts remain independently reorderable and traceable to their source.
                if !mergedExcerpts.isEmpty {
                    ForEach(mergedExcerpts) { mex in
                        MN4CardStreamHairlineDivider(color: palette.divider.color)
                            .padding(.horizontal, MarginTokens.Spacing.lg)
                        mergedExcerptStreamRow(node: node, excerpt: mex)
                    }
                }

                // Comments retain their real text, image, formula and handwriting content.
                if !node.comments.isEmpty {
                    ForEach(Array(node.comments.enumerated()), id: \.element.id) { idx, block in
                        MN4CardStreamHairlineDivider(color: palette.divider.color)
                            .padding(.horizontal, MarginTokens.Spacing.lg)
                        commentStreamBlock(node: node, index: idx, block: block)
                            .id(block.id)
                    }
                }

                // Official references place plain blue hashtags before the empty comment prompt.
                if !node.tags.isEmpty || isTagEditorVisible {
                    inlineTagsPaperRow(node: node)
                        .id("card-tags")
                }

                MN4CardStreamHairlineDivider(color: palette.divider.color)
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                inlineNotePromptBlock(node: node)
                    .id("comment-composer")
            }
            .background(palette.cardBackground.color)
        }
        .background(palette.cardBackground.color)
    }

    // MARK: - 3B. Primary excerpt paper content and contextual editing

    private func primaryExcerptStreamBlock(node: MindMapNode, swatch: MarginHighlightSwatch, effectiveBody: String) -> some View {
        let parsedClozes = Self.extractClozeItems(title: node.title, body: effectiveBody)
        let hasBody = !effectiveBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImage = (node.imagePath ?? primaryExcerpt?.imagePath) != nil

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            if isEditingBodyRaw || isExcerptClozeSelectMode {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text(isExcerptClozeSelectMode ? "划词填空" : "编辑正文")
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.secondaryText.color)
                    Spacer(minLength: 4)
                    Button("完成") {
                        guard commitTitleAndBody() else { return }
                        isEditingBodyRaw = false
                        isExcerptClozeSelectMode = false
                        excerptSelectedRange = NSRange(location: 0, length: 0)
                    }
                    .buttonStyle(MN4InspectorPressStyle())
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.accent.color)
                }
            }

            // Keep source text and images flush with the editor's paper grid.
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    if hasImage,
                       let imgPath = node.imagePath ?? primaryExcerpt?.imagePath {
                        MindMapAsyncThumbnailView(path: imgPath, maximumPixelDimension: 1600, placeholderHeight: 160)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .onTapGesture {
                                store.jumpToPDFSource(ofNodeID: node.id)
                            }
                    }

                    // Interactive Selection Floating HUD (Zero Hardcoded .white / .black)
                    if (isExcerptClozeSelectMode || isEditingBodyRaw), let selectedPhrase = selectedExcerptSubstring {
                        excerptSelectionHUD(node: node, swatch: swatch, selectedPhrase: selectedPhrase)
                    }

                    if isEditingBodyRaw || isExcerptClozeSelectMode {
                        VStack(alignment: .leading, spacing: 4) {
                            MN4SelectableExcerptTextView(
                                text: Binding(
                                    get: { draftBodyText },
                                    set: { newVal in
                                        guard draftNodeID == node.id else { return }
                                        draftBodyText = newVal
                                        if newVal != node.bodyText {
                                            mutateNode(undoKey: "body_\(node.id)", actionName: "编辑卡片摘录", coalesce: true) {
                                                $0.bodyText = newVal
                                            }
                                        }
                                    }
                                ),
                                isEditable: isEditingBodyRaw,
                                fontSize: MarginTokens.FontSize.cardBody,
                                textColor: palette.primaryText.nsColor,
                                selectionHighlightColor: swatch.base.withOpacity(0.48).nsColor,
                                selectedRange: $excerptSelectedRange,
                                onTextCommit: { _ = commitTitleAndBody() }
                            )
                            .frame(minHeight: 72, maxHeight: 156)
                            .padding(5)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .strokeBorder(palette.accent.withOpacity(0.45).color, lineWidth: MarginTokens.Stroke.subtle)
                                    )
                            )

                            if isExcerptClozeSelectMode && selectedExcerptSubstring == nil {
                                Text("拖选上方关键词句即可设为填空或拆为子卡片")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.mutedText.color)
                            }
                        }
                    } else if hasBody {
                        MixedMathMarkdownView(
                            source: effectiveBody,
                            palette: palette,
                            fontSize: MarginTokens.FontSize.cardBody,
                            accentColorIndex: node.colorIndex,
                            recallMasked: store.recallMaskEnabled
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            if draftBodyText != effectiveBody {
                                draftBodyText = effectiveBody
                            }
                            isExcerptClozeSelectMode = false
                            isEditingBodyRaw = true
                        }
                    } else if !hasImage {
                        Button {
                            isEditingBodyRaw = true
                        } label: {
                            Text("点击输入摘录正文、Markdown 或 $公式$…")
                                .font(MarginTokens.Typography.cardBody)
                                .foregroundStyle(palette.mutedText.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }

                    // Quiet Inline Cloze Restoration Chips (Only When Editing Clozes or Raw Body)
                    if !parsedClozes.isEmpty && (isExcerptClozeSelectMode || isEditingBodyRaw) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(parsedClozes) { item in
                                    HStack(spacing: 3) {
                                        Text("c\(item.index)")
                                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle((palette.isDark ? swatch.base : swatch.cardHeader).color)
                                        Text(item.answer)
                                            .font(.system(size: 10.5, weight: .regular))
                                            .foregroundStyle(palette.secondaryText.color)
                                            .lineLimit(1)
                                        Button {
                                            removeClozeMarkup(item: item, in: node)
                                        } label: {
                                            MarginMN4Icon(.closeCross, size: 7.5, lineWidth: 1.35)
                                                .foregroundStyle(palette.mutedText.color)
                                                .frame(width: 12, height: 12)
                                        }
                                        .buttonStyle(.plain)
                                        .help("还原该处填空")
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(swatch.headerFill(isDark: palette.isDark).withOpacity(0.55).color)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                    .strokeBorder(swatch.borderStroke(isDark: palette.isDark).withOpacity(0.42).color, lineWidth: MarginTokens.Stroke.hairline)
                                            )
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .contentShape(Rectangle())
        .contextMenu {
            Button("编辑正文") {
                guard commitTitleAndBody(), let current = currentNode else { return }
                draftBodyText = resolvedBodyMarkup(for: current)
                isExcerptClozeSelectMode = false
                isEditingBodyRaw = true
            }
            Button("划词填空") {
                guard commitTitleAndBody(), let current = currentNode else { return }
                draftBodyText = resolvedBodyMarkup(for: current)
                isEditingBodyRaw = false
                isExcerptClozeSelectMode = true
            }
            .disabled(!hasBody)
            if node.documentID != nil || node.pageIndex != nil {
                Divider()
                Button("返回原文") {
                    store.jumpToPDFSource(ofNodeID: node.id)
                }
            }
        }
    }

    private func excerptSelectionHUD(node: MindMapNode, swatch: MarginHighlightSwatch, selectedPhrase: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Button {
                    wrapSelectedRangeInCloze(node: node, hint: quickClozeHint)
                } label: {
                    HStack(spacing: 3) {
                        MarginMN4Icon(.excerptClozeBracket, size: 10.5, lineWidth: 1.38)
                        Text("挖空")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(palette.onAccentForeground.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette.accent.color))
                }
                .buttonStyle(.plain)

                Button {
                    showClozeHintInput.toggle()
                } label: {
                    Text("提示")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.darkFloatingHUDText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.darkFloatingHUDDivider.color))
                }
                .buttonStyle(.plain)

                Button {
                    wrapSelectedRangeInMarkdownBold(node: node)
                } label: {
                    Text("加粗")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.darkFloatingHUDText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.darkFloatingHUDDivider.color))
                }
                .buttonStyle(.plain)

                Button {
                    let clipped = selectedPhrase.count > 48 ? String(selectedPhrase.prefix(46)) + "…" : selectedPhrase
                    draftTitle = clipped
                    mutateNode(actionName: "设为卡片标题") { $0.title = clipped }
                } label: {
                    Text("标题")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.darkFloatingHUDText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.darkFloatingHUDDivider.color))
                }
                .buttonStyle(.plain)

                Button {
                    splitPhraseIntoChildCard(phrase: selectedPhrase, parentNode: node)
                } label: {
                    Text("拆卡")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.darkFloatingHUDText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.darkFloatingHUDDivider.color))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }

            if showClozeHintInput {
                HStack(spacing: 5) {
                    TextField("输入填空提示词（可选）…", text: $quickClozeHint)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.darkFloatingHUDText.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.darkFloatingHUDDivider.color)
                        )
                        .onSubmit {
                            wrapSelectedRangeInCloze(node: node, hint: quickClozeHint)
                        }
                    Button("确定") {
                        wrapSelectedRangeInCloze(node: node, hint: quickClozeHint)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(swatch.base.color)
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, MarginTokens.Spacing.xs)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.capsule, style: .continuous)
                .fill(palette.darkFloatingHUD.color)
        )
        .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
    }

    // MARK: - 3C. Merged Excerpt Stream Row (Flush 12pt Grid + Zero SF Symbols)

    private func mergedExcerptStreamRow(node: MindMapNode, excerpt: Excerpt) -> some View {
        let exSwatch = MarginTokens.swatch(excerpt.colorIndex)
        let isDropTarget = (dropTargetMergedExcerptID == excerpt.id)
        let displayStr = (excerpt.ocrText?.isEmpty == false ? excerpt.ocrText! : excerpt.effectiveClozeMarkup)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
            RoundedRectangle(cornerRadius: 1.75, style: .continuous)
                .fill((palette.isDark ? exSwatch.base : exSwatch.cardHeader).color)
                .frame(width: 3.5)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                if !displayStr.isEmpty {
                    MixedMathMarkdownView(
                        source: displayStr,
                        palette: palette,
                        fontSize: MarginTokens.FontSize.cardBody,
                        accentColorIndex: excerpt.colorIndex,
                        recallMasked: store.recallMaskEnabled
                    )
                }
                if let path = excerpt.imagePath {
                    MindMapAsyncThumbnailView(path: path, placeholderHeight: 112)
                        .frame(maxHeight: 112)
                        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Button {
                    store.jumpToPDFSource(ofExcerpt: excerpt)
                } label: {
                    Text("p.\(excerpt.pageIndex + 1)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }
                .buttonStyle(.plain)
                .help("定位此条合并摘录原文")

                Button {
                    unmergeExcerptIntoStandaloneNode(excerpt: excerpt, from: node)
                } label: {
                    MarginMN4Icon(.excerptCreateCard, size: 11, lineWidth: 1.35)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("解除合并并拆分为独立同级卡片")
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .background(isDropTarget ? palette.selectionFill.color : Color.clear)
        .onDrag {
            draggedMergedExcerptID = excerpt.id
            return NSItemProvider(item: excerpt.id as NSString, typeIdentifier: mergedExcerptDragIdentifier)
        }
        .onDrop(
            of: [mergedExcerptDragIdentifier],
            delegate: MergedExcerptReorderDropDelegate(
                targetExcerptID: excerpt.id,
                nodeID: node.id,
                dragTypeIdentifier: mergedExcerptDragIdentifier,
                draggedID: $draggedMergedExcerptID,
                dropTargetID: $dropTargetMergedExcerptID,
                onReorder: { fromID, toID in
                    guard currentNode?.id == node.id else { return }
                    reorderMergedExcerpts(fromID: fromID, toID: toID)
                }
            )
        )
    }

    // MARK: - 3D. Comment Stream Block (Flush 12pt Left Grid + Custom Popover Replacing SwiftUIPopupButton)

    private func cardCommentActionsPopover(node: MindMapNode, index: Int, block: CommentBlock) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if index > 0 {
                MN4PopoverMenuRow(title: "上移批注", palette: palette) {
                    activeCommentPopoverID = nil
                    moveComment(blockID: block.id, offset: -1)
                }
            }
            if index + 1 < node.comments.count {
                MN4PopoverMenuRow(title: "下移批注", palette: palette) {
                    activeCommentPopoverID = nil
                    moveComment(blockID: block.id, offset: 1)
                }
            }
            if !block.content.isEmpty {
                MN4PopoverMenuRow(title: "拆分为独立子卡片", palette: palette) {
                    activeCommentPopoverID = nil
                    splitCommentIntoChildCard(block: block, parentNode: node)
                }
                MN4PopoverMenuRow(title: "合并入摘录正文", palette: palette) {
                    activeCommentPopoverID = nil
                    mergeCommentIntoBody(block: block)
                }
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, 2)
            MN4PopoverMenuRow(title: "删除此条批注", palette: palette, isDestructive: true) {
                activeCommentPopoverID = nil
                mutateNode(actionName: "删除批注") { n in
                    n.comments.removeAll { $0.id == block.id }
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 164)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func commentImageReplacementActions(blockID: String) -> some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            Button("选择本地图片…") {
                pickImageForExistingBlock(blockID: blockID)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.accent.color)

            Button("粘贴剪贴板图片") {
                pasteClipboardImageForExistingBlock(blockID: blockID)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.secondaryText.color)
        }
        .padding(.vertical, 3)
    }

    private func commentStreamBlock(node: MindMapNode, index: Int, block: CommentBlock) -> some View {
        let isEditing = editingCommentBlockIDs.contains(block.id)
        let isDropTarget = (dropTargetCommentID == block.id)
        let swatch = MarginTokens.swatch(node.colorIndex)

        return VStack(alignment: .leading, spacing: 5) {
            if isEditing {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text(block.kind == .plainText || block.kind == .markdown ? "批注" : block.kind.displayTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.mutedText.color)

                    Spacer(minLength: 4)

                    if block.kind == .plainText || block.kind == .markdown || block.kind == .latex {
                        Button(isEditing ? "完成" : "编辑") {
                            if isEditing {
                                guard commitCommentDraft(blockID: block.id) else { return }
                                editingCommentBlockIDs.remove(block.id)
                            } else {
                                editingCommentBlockIDs.insert(block.id)
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: isEditing ? .semibold : .medium))
                        .foregroundStyle(isEditing ? palette.accent.color : palette.secondaryText.color)
                    }

                    Button {
                        let shouldPresent = activeCommentPopoverID != block.id
                        dismissInspectorPopovers()
                        activeCommentPopoverID = shouldPresent ? block.id : nil
                    } label: {
                        MarginMN4Icon(.ellipsis, size: 11.5, lineWidth: 1.38)
                            .foregroundStyle(palette.mutedText.color)
                            .frame(width: 20, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("更多批注操作")
                    .popover(
                        isPresented: Binding(
                            get: { activeCommentPopoverID == block.id },
                            set: { if !$0 && activeCommentPopoverID == block.id { activeCommentPopoverID = nil } }
                        ),
                        arrowEdge: .bottom
                    ) {
                        cardCommentActionsPopover(node: node, index: index, block: block)
                    }

                    Button {
                        mutateNode(actionName: "删除批注") { n in
                            n.comments.removeAll { $0.id == block.id }
                        }
                    } label: {
                        MarginMN4Icon(.closeCross, size: 9.5, lineWidth: 1.35)
                            .foregroundStyle(palette.mutedText.color)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("删除此条批注")
                }

            }

            // Flush-Aligned Comment Body (12pt Grid — Zero Jagged 18pt Indent)
            switch block.kind {
            case .plainText, .markdown:
                if isEditing || block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: commentContentBinding(blockID: block.id))
                            .font(MarginTokens.Typography.cardBody)
                            .scrollContentBackground(.hidden)
                            .foregroundStyle(palette.primaryText.color)
                            .frame(minHeight: 52, maxHeight: 120)
                            .padding(5)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .strokeBorder(palette.accent.withOpacity(0.45).color, lineWidth: MarginTokens.Stroke.subtle)
                                    )
                            )

                        if block.content.contains("$") || block.content.contains("\\") || block.content.contains("{{c") {
                            MixedMathMarkdownView(
                                source: block.content,
                                palette: palette,
                                fontSize: MarginTokens.FontSize.cardBody,
                                accentColorIndex: node.colorIndex,
                                recallMasked: false
                            )
                            .padding(MarginTokens.Spacing.xs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                            )
                        }
                    }
                } else {
                    MixedMathMarkdownView(
                        source: block.content,
                        palette: palette,
                        fontSize: MarginTokens.FontSize.cardBody,
                        accentColorIndex: node.colorIndex,
                        recallMasked: store.recallMaskEnabled
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        editingCommentBlockIDs.insert(block.id)
                    }
                }

            case .latex:
                VStack(alignment: .leading, spacing: 5) {
                    if isEditing || block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Self.latexSnippets, id: \.label) { snip in
                                    Button(snip.label) {
                                        mutateComment(blockID: block.id) { b in
                                            b.content += (b.content.isEmpty ? "" : " ") + snip.insert
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText.color)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(palette.cardElevatedBackground.color)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                                            )
                                    )
                                }
                            }
                        }

                        TextField("输入 LaTeX 公式（如 \\frac{a}{b}, \\sum_{i=1}^n）…", text: commentContentBinding(blockID: block.id))
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .strokeBorder(palette.accent.withOpacity(0.45).color, lineWidth: MarginTokens.Stroke.subtle)
                                    )
                            )
                    }

                    if !block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NativeMathView(
                            latex: block.content,
                            fontSize: 14,
                            textRGBA: palette.primaryText,
                            displayMode: true,
                            recallMasked: store.recallMaskEnabled
                        )
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .onTapGesture(count: 2) {
                            editingCommentBlockIDs.insert(block.id)
                        }
                    }
                }

            case .image:
                VStack(alignment: .leading, spacing: 5) {
                    if let path = block.imagePath {
                        MindMapAsyncThumbnailView(path: path, maximumPixelDimension: 1600, placeholderHeight: 160) {
                            commentImageReplacementActions(blockID: block.id)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        commentImageReplacementActions(blockID: block.id)
                    }

                    if !block.content.isEmpty || isEditing {
                        TextField("图片备注（可选）…", text: commentContentBinding(blockID: block.id))
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                }

            case .drawing:
                let inkRGBA: MarginRGBA = (node.colorIndex == 0 && !palette.isDark)
                    ? palette.accent
                    : (palette.isDark ? swatch.base : swatch.cardHeader)
                CardHandwritingPadView(
                    strokes: Binding(
                        get: {
                            currentNode?.comments.first(where: { $0.id == block.id })?.drawingStrokes ?? []
                        },
                        set: { newStrokes in
                            do {
                                let path = try RichCardMediaStore.renderDrawing(
                                    strokes: newStrokes,
                                    strokeColor: inkRGBA,
                                    mediaDirectoryURL: store.database.mediaDirectoryURL
                                )
                                mutateComment(blockID: block.id, undoKey: "sketch_\(block.id)", actionName: "编辑手写批注", coalesce: false) {
                                    $0.drawingStrokes = newStrokes
                                    $0.imagePath = path
                                }
                            } catch {
                                store.showToast(error.localizedDescription)
                            }
                        }
                    ),
                    strokeColor: inkRGBA.color,
                    palette: palette
                )
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .background(isDropTarget ? palette.selectionFill.color : Color.clear)
        .contentShape(Rectangle())
        .contextMenu {
            if block.kind != .drawing {
                Button(isEditing ? "完成编辑" : "编辑评论") {
                    if isEditing {
                        guard commitCommentDraft(blockID: block.id) else { return }
                        editingCommentBlockIDs.remove(block.id)
                    } else {
                        editingCommentBlockIDs.insert(block.id)
                    }
                }
            }
            if index > 0 {
                Button("上移评论") {
                    moveComment(blockID: block.id, offset: -1)
                }
            }
            if index + 1 < node.comments.count {
                Button("下移评论") {
                    moveComment(blockID: block.id, offset: 1)
                }
            }
            if !block.content.isEmpty {
                Button("拆分为独立子卡片") {
                    splitCommentIntoChildCard(block: block, parentNode: node)
                }
                Button("合并入摘录正文") {
                    mergeCommentIntoBody(block: block)
                }
            }
            Divider()
            Button("删除此条评论", role: .destructive) {
                mutateNode(actionName: "删除批注") { n in
                    n.comments.removeAll { $0.id == block.id }
                }
            }
        }
        .onDrag {
            draggedCommentID = block.id
            return NSItemProvider(item: block.id as NSString, typeIdentifier: commentDragIdentifier)
        }
        .onDrop(
            of: [commentDragIdentifier],
            delegate: CommentBlockReorderDropDelegate(
                targetBlockID: block.id,
                dragTypeIdentifier: commentDragIdentifier,
                draggedID: $draggedCommentID,
                dropTargetID: $dropTargetCommentID,
                onReorder: { fromID, toID in
                    guard currentNode?.id == node.id else { return }
                    reorderCommentBlocks(fromID: fromID, toID: toID)
                }
            )
        )
    }

    // MARK: - 3E. Borderless Inline Comment Prompt (Pure Paper Stream — Zero Nested SaaS Box)

    private func inlineNotePromptBlock(node: MindMapNode) -> some View {
        let trimmedDraft = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let showLivePreview = !trimmedDraft.isEmpty && (
            composerAsLatexBlock ||
            trimmedDraft.contains("$") ||
            trimmedDraft.contains("\\") ||
            trimmedDraft.contains("**") ||
            trimmedDraft.contains("{{c")
        )
        let showActiveFormattingStrip = isComposerFocused || !trimmedDraft.isEmpty

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            if showLivePreview {
                VStack(alignment: .leading, spacing: 3) {
                    Text(composerAsLatexBlock ? "公式预览" : "排版预览")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.mutedText.color)
                    if composerAsLatexBlock {
                        NativeMathView(
                            latex: trimmedDraft,
                            fontSize: 14,
                            textRGBA: palette.primaryText,
                            displayMode: true,
                            recallMasked: false
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        MixedMathMarkdownView(
                            source: trimmedDraft,
                            palette: palette,
                            fontSize: MarginTokens.FontSize.cardBody,
                            accentColorIndex: node.colorIndex,
                            recallMasked: false
                        )
                    }
                }
                .padding(MarginTokens.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.cardElevatedBackground.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.divider.withOpacity(0.6).color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                )
            }

            HStack(alignment: .center, spacing: MarginTokens.Spacing.xs) {
                TextField("", text: $composerDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(composerAsLatexBlock ? .system(size: 12, design: .monospaced) : MarginTokens.Typography.cardBody)
                    .lineLimit(1...4)
                    .foregroundStyle(palette.primaryText.color)
                    .focused($isComposerFocused)
                    .onSubmit {
                        appendComposerComment(to: node)
                    }
                    // Keep prompt styling independent of the native text field's placeholder attributes.
                    .overlay(alignment: .leading) {
                        if composerDraft.isEmpty {
                            Text(composerAsLatexBlock ? "输入 LaTeX 公式（回车追加）…" : "添加评论")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .lineLimit(1)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(composerAsLatexBlock ? "添加公式评论" : "添加评论")

                if !trimmedDraft.isEmpty {
                    Button("追加") {
                        appendComposerComment(to: node)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.accent.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(palette.selectionFill.color)
                    )
                }
            }

            if showActiveFormattingStrip {
                HStack(spacing: 4) {
                    inlineFormatTextChip("B", bold: true, tooltip: "加粗 **文字**") {
                        composerDraft += "**重点**"
                        isComposerFocused = true
                    }
                    inlineFormatTextChip("I", italic: true, tooltip: "斜体 *文字*") {
                        composerDraft += "*强调*"
                        isComposerFocused = true
                    }
                    inlineFormatTextChip("U", tooltip: "下划线 <u>文字</u>") {
                        composerDraft += "<u>重点</u>"
                        isComposerFocused = true
                    }
                    inlineFormatTextChip("•", tooltip: "无序列表") {
                        composerDraft += (composerDraft.isEmpty || composerDraft.hasSuffix("\n") ? "- " : "\n- ")
                        isComposerFocused = true
                    }
                    Button {
                        let nextIdx = MarginWorkspaceStore.nextClozeIndex(in: node.title + "\n" + resolvedBodyMarkup(for: node) + "\n" + composerDraft)
                        composerDraft += "{{c\(nextIdx)::关键词}}"
                        isComposerFocused = true
                    } label: {
                        MarginMN4Icon(.excerptClozeBracket, size: 13.5, lineWidth: 1.48)
                            .foregroundStyle(palette.secondaryText.color)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(palette.subtleSurface.withOpacity(0.55).color)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("插入 {{c1::填空}}")

                    Button {
                        composerAsLatexBlock.toggle()
                        isComposerFocused = true
                    } label: {
                        MN4InspectorSigmaGlyph(size: 13.5, lineWidth: 1.48)
                            .foregroundStyle(composerAsLatexBlock ? palette.accent.color : palette.secondaryText.color)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(composerAsLatexBlock ? palette.selectionFill.color : palette.subtleSurface.withOpacity(0.55).color)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("切换纯 LaTeX 公式块模式")

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func inlineFormatTextChip(
        _ text: String,
        bold: Bool = false,
        italic: Bool = false,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 11.5, weight: bold ? .bold : .semibold, design: italic ? .serif : .default))
                .italic(italic)
                .foregroundStyle(palette.secondaryText.color)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.subtleSurface.withOpacity(0.55).color)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    @discardableResult
    private func appendComposerComment(to node: MindMapNode) -> Bool {
        guard currentNode?.id == node.id else { return false }
        let trimmed = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let kind: CommentBlockKind
        if composerAsLatexBlock {
            kind = .latex
        } else if trimmed.contains("$") || trimmed.contains("**") || trimmed.contains("# ") || trimmed.contains("- ") || trimmed.contains("> ") || trimmed.contains("{{c") {
            kind = .markdown
        } else {
            kind = .plainText
        }
        let didSave = mutateNode(actionName: "添加批注") { n in
            n.comments.append(CommentBlock(kind: kind, content: trimmed))
        }
        guard didSave else { return false }
        composerDraft = ""
        composerAsLatexBlock = false
        return true
    }

    // MARK: - 3F. Inline #Tag Stream Inside the Card Paper Sheet

    private func inlineTagsPaperRow(node: MindMapNode) -> some View {
        let queryClean = newTagInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .lowercased()
        let matchingTags = store.allUniqueTags
            .filter { !node.tags.contains($0) && !queryClean.isEmpty && $0.lowercased().contains(queryClean) }
            .prefix(6)

        return VStack(alignment: .leading, spacing: 5) {
            FlowInlineSegmentsView(spacing: 6, lineSpacing: 5) {
                ForEach(node.tags, id: \.self) { tag in
                    MN4InlineTagToken(tag: tag, palette: palette) {
                        mutateNode(actionName: "移除标签") { n in
                            n.tags.removeAll { $0 == tag }
                        }
                    }
                }

                if isTagEditorVisible || !newTagInput.isEmpty {
                    TextField("添加标签…", text: $newTagInput)
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.cardBody)
                        .foregroundStyle(palette.accent.color)
                        .frame(width: 112, height: 20)
                        .focused($isTagInputFocused)
                        .onSubmit {
                            commitNewTag(to: node)
                        }
                        .onExitCommand {
                            isTagInputFocused = false
                            if newTagInput.isEmpty { isTagEditorVisible = false }
                        }
                }
            }

            if !matchingTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(matchingTags), id: \.self) { sug in
                            Button {
                                let didSave = mutateNode(actionName: "添加标签") { n in
                                    if !n.tags.contains(sug) {
                                        n.tags.append(sug)
                                    }
                                }
                                guard didSave else { return }
                                newTagInput = ""
                            } label: {
                                Text(sug.hasPrefix("#") ? sug : "#\(sug)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.accent.color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(palette.selectionFill.color)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.lg)
        .padding(.vertical, 7)
    }

    // MARK: - 4. Quiet Bidirectional CrossLinks Strip (Zero SF Symbols, 0.5pt Hairlines)

    private func crossLinksCompactSection(node: MindMapNode) -> some View {
        let links = relatedCrossLinks
        let totalLinks = links.outgoing.count + links.incoming.count
        let nodeMap = Dictionary(uniqueKeysWithValues: store.nodes.map { ($0.id, $0) })
        let candidates = store.nodes.filter { cand in
            guard cand.id != node.id else { return false }
            let q = linkSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return cand.title.lowercased().contains(q) || cand.bodyText.lowercased().contains(q)
        }.prefix(6)

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: 5) {
                MarginMN4Icon(.mindMapCrossLinkArc, size: 12, lineWidth: 1.38)
                    .foregroundStyle(palette.mutedText.color)

                Text("关联卡片")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)

                if totalLinks > 0 {
                    Text("\(totalLinks)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isLinkPickerExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 2.5) {
                        if !isLinkPickerExpanded {
                            MarginMN4Icon(.plus, size: 9.5, lineWidth: 1.38)
                        }
                        Text(isLinkPickerExpanded ? "收起" : "关联")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(isLinkPickerExpanded ? palette.accent.color : palette.secondaryText.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            ForEach(links.outgoing) { link in
                if let target = nodeMap[link.targetNodeID] {
                    crossLinkRow(link: link, peerNode: target, isOutgoing: true)
                }
            }
            ForEach(links.incoming) { link in
                if let source = nodeMap[link.sourceNodeID] {
                    crossLinkRow(link: link, peerNode: source, isOutgoing: false)
                }
            }

            if isLinkPickerExpanded {
                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                    HStack(spacing: 4) {
                        ForEach([
                            (CrossLinkStyle.curvedArrow, "单向"),
                            (CrossLinkStyle.bidirectional, "双向"),
                            (CrossLinkStyle.dashed, "虚线")
                        ], id: \.0) { item in
                            let active = (newLinkStyle == item.0)
                            Button(item.1) {
                                newLinkStyle = item.0
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? palette.accent.color : palette.secondaryText.color)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(active ? palette.selectionFill.color : palette.cardElevatedBackground.color)
                            )
                        }

                        TextField("关系标签…", text: $newLinkLabel)
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.primaryText.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                            )
                    }

                    HStack(spacing: 5) {
                        MarginMN4Icon(.search, size: 11, lineWidth: 1.38)
                            .foregroundStyle(palette.mutedText.color)
                        TextField("搜索目标卡片…", text: $linkSearchQuery)
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.primaryText.color)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.cardElevatedBackground.color)
                            .overlay(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                            )
                    )

                    ForEach(Array(candidates)) { cand in
                        Button {
                            lastUndoCoalesceKey = ""
                            store.recordUndoSnapshot("添加卡片链接")
                            store.createCrossLink(
                                sourceNodeID: node.id,
                                targetNodeID: cand.id,
                                label: newLinkLabel.isEmpty ? "关联" : newLinkLabel,
                                style: newLinkStyle
                            )
                            isLinkPickerExpanded = false
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                Circle()
                                    .fill(
                                        (palette.isDark
                                            ? MarginTokens.swatch(cand.colorIndex).base
                                            : MarginTokens.swatch(cand.colorIndex).cardHeader).color
                                    )
                                    .frame(width: 6, height: 6)
                                Text(ClozeMarkupProjection.strip(cand.title.isEmpty ? cand.bodyText : cand.title))
                                    .font(MarginTokens.Typography.caption)
                                    .foregroundStyle(palette.primaryText.color)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                MarginMN4Icon(.plus, size: 10, lineWidth: 1.38)
                                    .foregroundStyle(palette.accent.color)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(palette.cardElevatedBackground.color)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(MarginTokens.Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                        .fill(palette.cardBackground.color)
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                                .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                )
            }
        }
    }

    private func crossLinkRow(link: CrossLink, peerNode: MindMapNode, isOutgoing: Bool) -> some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            MN4CrossLinkDirectionGlyph(style: link.style, isOutgoing: isOutgoing, size: 10.5, lineWidth: 1.35)
                .foregroundStyle(
                    (palette.isDark
                        ? MarginTokens.swatch(link.colorIndex).base
                        : MarginTokens.swatch(link.colorIndex).cardHeader).color
                )

            if !link.label.isEmpty {
                Text(link.label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.secondaryText.color)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(palette.cardElevatedBackground.color)
                    )
            }

            Button {
                guard store.nodes.contains(where: { $0.id == peerNode.id }) else { return }
                store.jumpToMindMapNode(peerNode.id)
            } label: {
                Text(ClozeMarkupProjection.strip(peerNode.title.isEmpty ? peerNode.bodyText : peerNode.title))
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help("点击跳转至关联卡片")

            Button {
                store.deleteCrossLink(id: link.id)
            } label: {
                MarginMN4Icon(.closeCross, size: 8.5, lineWidth: 1.35)
                    .foregroundStyle(palette.mutedText.color)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("删除关联连接")
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                .fill(palette.cardBackground.color)
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.card, style: .continuous)
                        .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                )
        )
    }

    // MARK: - 5. Compact monochrome action strip; labels remain available to accessibility

    private func cardImagePopover(node: MindMapNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MN4PopoverMenuRow(title: "粘贴剪贴板图片", palette: palette) {
                showImagePopover = false
                appendPastedClipboardImageBlock(into: node)
            }
            MN4PopoverMenuRow(title: "选择本地图片…", palette: palette) {
                showImagePopover = false
                importImageCommentBlock(into: node)
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 164)
        .background(palette.cardBackground.color)
        .presentationBackground(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func cardFormulaPopover(node: MindMapNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MN4PopoverMenuRow(title: "新建独立 LaTeX 公式块", palette: palette) {
                let block = CommentBlock(kind: .latex, content: "")
                let didSave = mutateNode(actionName: "添加公式批注") { n in
                    n.comments.append(block)
                }
                guard didSave else { return }
                showFormulaPopover = false
                editingCommentBlockIDs.insert(block.id)
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, 2)

            Text("常用数学结构")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, MarginTokens.Spacing.sm)

            ForEach(Self.latexSnippets, id: \.label) { snip in
                MN4PopoverMenuRow(title: "\(snip.label)   \(snip.insert)", palette: palette) {
                    showFormulaPopover = false
                    if composerAsLatexBlock {
                        composerDraft += (composerDraft.isEmpty ? "" : " ") + snip.insert
                    } else {
                        composerDraft += "$\(snip.insert)$"
                    }
                    isComposerFocused = true
                }
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 214)
        .background(palette.cardBackground.color)
        .presentationBackground(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func cardHierarchyPopover(node: MindMapNode) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MN4PopoverMenuRow(
                title: "新建子卡 (Tab)",
                palette: palette,
                iconKind: .mindMapAddChild
            ) {
                showHierarchyPopover = false
                if let created = store.createNodeInteractive(
                    title: "",
                    parentID: node.id,
                    colorIndex: node.colorIndex,
                    undoActionName: "新建子卡片"
                ) {
                    store.focusedNodeID = created.id
                    store.selectedNodeIDs = [created.id]
                    store.editingNodeID = created.id
                }
            }
            MN4PopoverMenuRow(
                title: "新建同级卡片 (Return)",
                palette: palette,
                iconKind: .mindMapAddSibling
            ) {
                showHierarchyPopover = false
                let isScopedRoot = (node.id == store.activeChildMindMapOwnerID) || (node.id == store.focusedBranchNodeID)
                let targetParent = isScopedRoot ? node.id : node.parentID
                if let created = store.createNodeInteractive(
                    title: "",
                    parentID: targetParent,
                    colorIndex: node.colorIndex,
                    undoActionName: isScopedRoot ? "新建子卡片" : "新建同级卡片"
                ) {
                    store.focusedNodeID = created.id
                    store.selectedNodeIDs = [created.id]
                    store.editingNodeID = created.id
                }
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, 2)
            MN4PopoverMenuRow(
                title: node.hasChildMindMap ? "进入独立子脑图" : "转化为独立子脑图",
                palette: palette,
                iconKind: .mindMapChildMapPortal
            ) {
                showHierarchyPopover = false
                store.enterChildMindMap(ownerNodeID: node.id)
            }
        }
        .padding(MarginTokens.Spacing.xs)
        .frame(width: 196)
        .background(palette.cardBackground.color)
        .presentationBackground(palette.cardBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func bottomMonochromeLightToolbar(node: MindMapNode) -> some View {
        HStack(spacing: 4) {
            MN4InspectorBottomToolButton(
                title: "手绘",
                palette: palette,
                helpText: "添加手写草图评论",
                action: {
                    dismissInspectorPopovers()
                    mutateNode(actionName: "添加手写批注") { n in
                        n.comments.append(CommentBlock(kind: .drawing, content: "", drawingStrokes: []))
                    }
                }
            ) {
                Image(systemName: "pencil.tip")
                    .font(.system(size: 15.5, weight: .regular))
            }

            MN4InspectorBottomToolButton(
                title: "图片",
                palette: palette,
                isActive: showImagePopover,
                helpText: "粘贴剪贴板图片或导入本地插图",
                action: {
                    let shouldPresent = !showImagePopover
                    dismissInspectorPopovers()
                    showImagePopover = shouldPresent
                }
            ) {
                Image(systemName: "photo")
                    .font(.system(size: 15.5, weight: .regular))
            }
            .popover(isPresented: $showImagePopover, arrowEdge: .top) {
                cardImagePopover(node: node)
            }

            MN4InspectorBottomToolButton(
                title: "标签",
                palette: palette,
                isActive: isTagEditorVisible,
                helpText: "添加或编辑卡片标签",
                action: {
                    dismissInspectorPopovers()
                    if isTagEditorVisible && isTagInputFocused {
                        guard commitNewTag(to: node) else { return }
                        isTagInputFocused = false
                        isTagEditorVisible = false
                    } else {
                        isTagEditorVisible = true
                        isTagInputFocused = true
                    }
                }
            ) {
                Image(systemName: "tag")
                    .font(.system(size: 15.5, weight: .regular))
            }

            MN4InspectorBottomToolButton(
                title: "批注",
                palette: palette,
                isActive: isComposerFocused && !composerAsLatexBlock,
                helpText: "添加文字或 Markdown 批注",
                action: {
                    if !composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        guard appendComposerComment(to: node) else { return }
                    }
                    dismissInspectorPopovers()
                    isTagInputFocused = false
                    composerAsLatexBlock = false
                    isComposerFocused = true
                }
            ) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 15.5, weight: .regular))
            }

            MN4InspectorBottomToolButton(
                title: "公式",
                palette: palette,
                isActive: showFormulaPopover || composerAsLatexBlock,
                helpText: "插入离线 LaTeX 公式批注或数学符号",
                action: {
                    let shouldPresent = !showFormulaPopover
                    dismissInspectorPopovers()
                    showFormulaPopover = shouldPresent
                }
            ) {
                MN4InspectorSigmaGlyph(size: 15.5, lineWidth: 1.45)
            }
            .popover(isPresented: $showFormulaPopover, arrowEdge: .top) {
                cardFormulaPopover(node: node)
            }

            MN4InspectorBottomToolButton(
                title: "子卡",
                palette: palette,
                isActive: showHierarchyPopover,
                helpText: "新建子卡片、同级卡片或转化为独立子脑图",
                action: {
                    let shouldPresent = !showHierarchyPopover
                    dismissInspectorPopovers()
                    showHierarchyPopover = shouldPresent
                }
            ) {
                Image(systemName: "plus.rectangle.on.rectangle")
                    .font(.system(size: 15.5, weight: .regular))
            }
            .popover(isPresented: $showHierarchyPopover, arrowEdge: .top) {
                cardHierarchyPopover(node: node)
            }

            MN4InspectorBottomToolButton(
                title: "更多",
                palette: palette,
                isActive: showCardMorePopover,
                helpText: "返回原文、划词填空、复制与更多卡片操作",
                action: {
                    let shouldPresent = !showCardMorePopover
                    dismissInspectorPopovers()
                    showCardMorePopover = shouldPresent
                }
            ) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15.5, weight: .regular))
            }
            .popover(isPresented: $showCardMorePopover, arrowEdge: .top) {
                cardMorePopover(node: node)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.trailing, MarginTokens.Spacing.lg)
        .frame(height: MarginTokens.mindMapSubToolbarHeight)
        .background(palette.cardBackground.color)
    }

    private var emptyInspectorPlaceholder: some View {
        VStack(spacing: 0) {
            if showsHeaderBar {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text("笔记卡片")
                        .font(MarginTokens.Typography.toolbarItem())
                        .foregroundStyle(palette.secondaryText.color)
                    Spacer(minLength: 4)
                    MN4InspectorIconButton(
                        palette: palette,
                        size: 28,
                        helpText: "收起卡片编辑器 (⌥⌘I)",
                        action: {
                            dismissInspectorPopovers()
                            store.isCardInspectorOpen = false
                            store.editingNodeID = nil
                        }
                    ) {
                        MarginMN4Icon(.chevronDown, size: 8.5, lineWidth: 1.50)
                            .foregroundStyle(palette.cardBackground.color)
                            .frame(width: 17, height: 17)
                            .background(Circle().fill(palette.secondaryText.color))
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.lg)
                .frame(height: MarginTokens.mindMapSubToolbarHeight)
            }

            VStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.renamePencil, size: 22, lineWidth: 1.50)
                    .foregroundStyle(palette.mutedText.color)
                Text("选择一张卡片编辑详情")
                    .font(MarginTokens.Typography.shelfItemTitle)
                    .foregroundStyle(palette.secondaryText.color)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.cardBackground.color)
    }

    // MARK: - Persistence, Select-to-Cloze, Split/Unmerge & Reordering Logic

    private func promoteFirstSentenceToTitle(from node: MindMapNode) {
        let first = CardClozeMarkup.plain(resolvedBodyMarkup(for: node))
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clipped = first.count > 36 ? String(first.prefix(34)) + "…" : first
        guard !clipped.isEmpty else { return }
        draftTitle = clipped
        mutateNode(actionName: "设为标题") { $0.title = clipped }
    }

    /// Preserve surrounding whitespace and never nest or split an existing cloze token.
    private func wrapSelectedRangeInCloze(node: MindMapNode, hint: String) {
        guard draftNodeID == node.id else { return }
        guard let exactRange = CardClozeMarkup.trimmedRange(excerptSelectedRange, in: draftBodyText) else { return }
        let source = draftBodyText as NSString
        let phrase = source.substring(with: exactRange)
        guard !CardClozeMarkup.intersectsToken(exactRange, in: draftBodyText) else {
            store.showToast("请选择已有填空标记以外的文字")
            return
        }
        let cleanHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkedExSpans = node.excerptID.flatMap { store.database.getExcerpt(id: $0)?.clozeSpans } ?? []
        let nextIdx = MarginWorkspaceStore.nextClozeIndex(in: node.title + "\n" + draftBodyText, existingSpans: linkedExSpans)
        let hintPart = cleanHint.isEmpty ? "" : "::\(cleanHint)"
        let token = "{{c\(nextIdx)::\(phrase)\(hintPart)}}"
        let replaced = source.replacingCharacters(in: exactRange, with: token)
        guard let parsed = CardClozeMarkup.tokens(in: replaced).first(where: { $0.range.location == exactRange.location }),
              parsed.markup == token, parsed.answer == phrase,
              parsed.hint == (cleanHint.isEmpty ? nil : cleanHint) else {
            store.showToast("所选文字或提示无法组成完整填空")
            return
        }
        let didSave = mutateNode(actionName: "划词设为填空") { $0.bodyText = replaced }
        guard didSave else { return }
        draftBodyText = replaced
        excerptSelectedRange = NSRange(location: 0, length: 0)
        quickClozeHint = ""
        showClozeHintInput = false
        store.showToast("已设为填空 c\(nextIdx)")
    }

    private func wrapSelectedRangeInMarkdownBold(node: MindMapNode) {
        guard draftNodeID == node.id else { return }
        guard let exactRange = CardClozeMarkup.trimmedRange(excerptSelectedRange, in: draftBodyText) else { return }
        let source = draftBodyText as NSString
        let phrase = source.substring(with: exactRange)
        let replaced = source.replacingCharacters(in: exactRange, with: "**\(phrase)**")
        let didSave = mutateNode(actionName: "加粗摘录重点") { $0.bodyText = replaced }
        guard didSave else { return }
        draftBodyText = replaced
        excerptSelectedRange = NSRange(location: 0, length: 0)
    }

    private func splitPhraseIntoChildCard(phrase: String, parentNode: MindMapNode) {
        guard !phrase.isEmpty, currentNode?.id == parentNode.id,
              commitPendingEditorDrafts() else { return }
        _ = store.createNodeInteractive(
            title: phrase.count <= 32 ? phrase : String(phrase.prefix(30)) + "…",
            bodyText: phrase,
            parentID: parentNode.id,
            colorIndex: parentNode.colorIndex,
            undoActionName: "拆分为子卡片"
        )
        excerptSelectedRange = NSRange(location: 0, length: 0)
        store.showToast("已拆分为子卡片")
    }

    private func splitCommentIntoChildCard(block sourceBlock: CommentBlock, parentNode: MindMapNode) {
        guard currentNode?.id == parentNode.id, commitPendingEditorDrafts(),
              let block = currentNode?.comments.first(where: { $0.id == sourceBlock.id }) else { return }
        let content = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let didSave = mutateNode(actionName: "批注拆分为子卡片") { n in
            n.comments.removeAll { $0.id == block.id }
        }
        guard didSave else { return }
        let firstLine = content.components(separatedBy: .newlines).first ?? content
        _ = store.createNode(
            title: firstLine.count <= 32 ? firstLine : String(firstLine.prefix(30)) + "…",
            bodyText: content,
            parentID: parentNode.id,
            colorIndex: parentNode.colorIndex
        )
        store.showToast("已将批注拆分为子卡片")
    }

    private func mergeCommentIntoBody(block sourceBlock: CommentBlock) {
        guard commitPendingEditorDrafts(),
              let block = currentNode?.comments.first(where: { $0.id == sourceBlock.id }) else { return }
        let content = block.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        let didSave = mutateNode(actionName: "合并批注至正文") { n in
            let currentMarkup = resolvedBodyMarkup(for: n)
            n.bodyText = [currentMarkup, content].filter { !$0.isEmpty }.joined(separator: "\n\n")
            n.comments.removeAll { $0.id == block.id }
        }
        guard didSave else { return }
        if let refreshed = currentNode {
            syncDrafts(from: refreshed)
        }
    }

    private func unmergeExcerptIntoStandaloneNode(excerpt sourceExcerpt: Excerpt, from sourceNode: MindMapNode) {
        guard currentNode?.id == sourceNode.id, commitPendingEditorDrafts(),
              let ss = store.activeStudySet,
              let node = currentNode, node.id == sourceNode.id,
              let excerpt = store.database.getExcerpt(id: sourceExcerpt.id),
              excerpt.studySetID == ss.id,
              node.mergedExcerptIDs.contains(excerpt.id) else { return }
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "解除合并摘录")
        var updatedParent = node
        updatedParent.mergedExcerptIDs.removeAll { $0 == excerpt.id }
        let exText = (excerpt.ocrText?.isEmpty == false ? excerpt.ocrText! : excerpt.text).trimmingCharacters(in: .whitespacesAndNewlines)
        if !exText.isEmpty, updatedParent.bodyText.contains(exText) {
            updatedParent.bodyText = updatedParent.bodyText
                .replacingOccurrences(of: "\n\n" + exText, with: "")
                .replacingOccurrences(of: exText + "\n\n", with: "")
        }
        let shortTitle = exText.isEmpty
            ? "截图摘录 · P.\(excerpt.pageIndex + 1)"
            : (exText.count <= 28 ? exText : String(exText.prefix(26)) + "…")
        let siblingNode = MindMapNode(
            studySetID: ss.id,
            parentID: node.parentID,
            childMindMapOwnerID: node.childMindMapOwnerID,
            title: shortTitle,
            bodyText: excerpt.effectiveClozeMarkup,
            excerptID: excerpt.id,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first,
            imagePath: excerpt.imagePath,
            colorIndex: excerpt.colorIndex,
            x: node.x,
            y: node.y + node.height + 28,
            sortOrder: node.sortOrder + 1
        )
        var reboundExcerpt = excerpt
        reboundExcerpt.linkedNodeID = siblingNode.id
        do {
            try store.database.inTransaction {
                try store.database.upsertNode(updatedParent)
                try store.database.upsertNode(siblingNode)
                try store.database.upsertExcerpt(reboundExcerpt)
            }
        } catch {
            store.showToast("解除合并失败：\(error.localizedDescription)")
            return
        }
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        store.reloadActiveStudySetContents(for: ss)
        store.layoutRefreshTrigger = UUID()
        if let refreshed = currentNode {
            syncDrafts(from: refreshed)
        }
        store.showToast("已解除合并并拆为独立卡片")
    }

    private func reorderMergedExcerpts(fromID: String, toID: String) {
        guard fromID != toID else { return }
        mutateNode(actionName: "调整合并摘录顺序") { n in
            guard let fromIdx = n.mergedExcerptIDs.firstIndex(of: fromID),
                  let toIdx = n.mergedExcerptIDs.firstIndex(of: toID) else { return }
            let item = n.mergedExcerptIDs.remove(at: fromIdx)
            n.mergedExcerptIDs.insert(item, at: toIdx)
        }
    }

    private func moveComment(blockID: String, offset: Int) {
        guard let comments = currentNode?.comments,
              let index = comments.firstIndex(where: { $0.id == blockID }),
              comments.indices.contains(index + offset) else { return }
        mutateNode(actionName: offset < 0 ? "上移批注" : "下移批注") { node in
            guard let currentIndex = node.comments.firstIndex(where: { $0.id == blockID }),
                  node.comments.indices.contains(currentIndex + offset) else { return }
            node.comments.swapAt(currentIndex, currentIndex + offset)
        }
    }

    private func reorderCommentBlocks(fromID: String, toID: String) {
        guard fromID != toID else { return }
        mutateNode(actionName: "调整批注顺序") { n in
            guard let fromIdx = n.comments.firstIndex(where: { $0.id == fromID }),
                  let toIdx = n.comments.firstIndex(where: { $0.id == toID }) else { return }
            let item = n.comments.remove(at: fromIdx)
            n.comments.insert(item, at: toIdx)
        }
    }

    private func toggleReviewDeckMembership(for node: MindMapNode) {
        if linkedFlashcards.isEmpty {
            upsertFlashcardFromNode(node)
        } else {
            removeFlashcardsForNode(node)
        }
    }

    private func removeFlashcardsForNode(_ node: MindMapNode) {
        guard currentNode?.id == node.id else { return }
        let cards = linkedFlashcards
        guard !cards.isEmpty else { return }
        do {
            try store.database.inTransaction {
                for card in cards {
                    try store.database.deleteFlashcard(id: card.id)
                }
            }
        } catch {
            store.showToast("移除复习卡片失败：\(error.localizedDescription)")
            return
        }
        store.allFlashcards = store.database.listFlashcards()
        if let ss = store.activeStudySet {
            store.reloadActiveStudySetContents(for: ss)
        }
        store.showToast("已从复习卡片组移除")
    }

    @discardableResult
    private func mutateNode(
        undoKey: String = "card_edit",
        actionName: String = "编辑卡片内容",
        coalesce: Bool = false,
        recordUndo: Bool = true,
        preserveSeededExcerptClozes: Bool = true,
        _ transform: (inout MindMapNode) -> Void
    ) -> Bool {
        guard let oldNode = currentNode else { return false }
        var node = oldNode
        if preserveSeededExcerptClozes,
           !CardClozeMarkup.contains(node.bodyText),
           let ex = primaryExcerpt,
           !ex.clozeSpans.isEmpty,
           ex.text == node.bodyText {
            node.bodyText = ex.effectiveClozeMarkup
        }
        transform(&node)
        guard node != oldNode else { return true }
        let now = Date()
        let shouldRecordUndo = recordUndo && (
            !coalesce || lastUndoCoalesceKey != undoKey
                || now.timeIntervalSince(lastUndoTimestamp) > 1.5
        )
        guard store.syncNodeAndLinkedExcerpt(
            node,
            previousNode: oldNode,
            recordUndoActionName: shouldRecordUndo ? actionName : nil
        ) else { return false }
        if let refreshed = currentNode { reconcilePersistedDrafts(from: refreshed) }
        // The shared helper pushes its pre-edit snapshot only after COMMIT.
        if recordUndo {
            lastUndoCoalesceKey = coalesce ? undoKey : ""
            lastUndoTimestamp = now
        }
        let validCommentIDs = Set(node.comments.map(\.id))
        if commentDrafts.keys.contains(where: { !validCommentIDs.contains($0) }) {
            commentDrafts = commentDrafts.filter { validCommentIDs.contains($0.key) }
        }
        return true
    }

    @discardableResult
    private func commitTitleAndBody() -> Bool {
        guard let node = currentNode, draftNodeID == node.id else { return false }
        let currentEffective = resolvedBodyMarkup(for: node)
        guard node.title != draftTitle || currentEffective != draftBodyText else { return true }
        return mutateNode(
            undoKey: "commit_\(node.id)",
            actionName: "编辑卡片文本",
            coalesce: true,
            preserveSeededExcerptClozes: false
        ) { n in
            n.title = draftTitle
            n.bodyText = draftBodyText
        }
    }

    private func commitPendingEditorDrafts() -> Bool {
        guard commitTitleAndBody() else { return false }
        for blockID in Array(commentDrafts.keys).sorted() {
            guard commitCommentDraft(blockID: blockID) else { return false }
        }
        return true
    }

    private func commentContentBinding(blockID: String) -> Binding<String> {
        Binding(
            get: {
                commentDrafts[blockID]
                    ?? currentNode?.comments.first(where: { $0.id == blockID })?.content ?? ""
            },
            set: { newText in
                commentDrafts[blockID] = newText
                _ = commitCommentDraft(blockID: blockID)
            }
        )
    }

    private func commitCommentDraft(blockID: String) -> Bool {
        guard let draft = commentDrafts[blockID] else { return true }
        let didSave = mutateComment(
            blockID: blockID, undoKey: "comment_\(blockID)",
            actionName: "编辑批注内容", coalesce: true
        ) { $0.content = draft }
        guard didSave else { return false }
        commentDrafts.removeValue(forKey: blockID)
        return true
    }

    @discardableResult
    private func mutateComment(
        blockID: String,
        undoKey: String = "comment_edit",
        actionName: String = "编辑批注块",
        coalesce: Bool = false,
        _ transform: (inout CommentBlock) -> Void
    ) -> Bool {
        guard currentNode?.comments.contains(where: { $0.id == blockID }) == true else { return false }
        return mutateNode(undoKey: undoKey, actionName: actionName, coalesce: coalesce) { node in
            if let idx = node.comments.firstIndex(where: { $0.id == blockID }) {
                transform(&node.comments[idx])
            }
        }
    }

    @discardableResult
    private func commitNewTag(to node: MindMapNode) -> Bool {
        guard currentNode?.id == node.id else { return false }
        let cleaned = newTagInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !cleaned.isEmpty else { return true }
        let didSave = mutateNode(actionName: "添加标签") { n in
            if !n.tags.contains(cleaned) {
                n.tags.append(cleaned)
            }
        }
        guard didSave else { return false }
        newTagInput = ""
        return true
    }

    private enum ClozeField: String {
        case title, body
    }

    private struct ParsedClozeToken: Identifiable {
        let field: ClozeField
        let token: CardClozeMarkup.Token

        var id: String { "\(field.rawValue)-\(token.range.location)-\(token.range.length)" }
        var index: Int { token.index }
        var answer: String { token.answer }
    }

    private static func extractClozeItems(title: String, body: String) -> [ParsedClozeToken] {
        CardClozeMarkup.tokens(in: title).map { ParsedClozeToken(field: .title, token: $0) }
            + CardClozeMarkup.tokens(in: body).map { ParsedClozeToken(field: .body, token: $0) }
    }

    private func removeClozeMarkup(item: ParsedClozeToken, in node: MindMapNode) {
        guard currentNode?.id == node.id, commitPendingEditorDrafts(),
              let current = currentNode else { return }
        let source = item.field == .title ? current.title : resolvedBodyMarkup(for: current)
        guard let restored = CardClozeMarkup.restoring(item.token, in: source) else { return }
        let didSave = mutateNode(actionName: "还原填空", preserveSeededExcerptClozes: false) { n in
            switch item.field {
            case .title: n.title = restored
            case .body: n.bodyText = restored
            }
        }
        guard didSave else { return }
        if let refreshed = currentNode { syncDrafts(from: refreshed) }
    }

    private func importImageCommentBlock(into node: MindMapNode) {
        guard NSApp.activationPolicy() == .regular else {
            appendPastedClipboardImageBlock(into: node)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url, currentNode?.id == node.id else { return }
        do {
            let path = try RichCardMediaStore.copyImage(from: url, mediaDirectoryURL: store.database.mediaDirectoryURL)
            mutateNode(actionName: "添加图片批注") {
                $0.comments.append(CommentBlock(kind: .image, content: "", imagePath: path))
            }
        } catch {
            store.showToast("未能保存图片：\(error.localizedDescription)")
        }
    }

    private func appendPastedClipboardImageBlock(into node: MindMapNode) {
        guard currentNode?.id == node.id else { return }
        do {
            let path = try RichCardMediaStore.pasteImage(mediaDirectoryURL: store.database.mediaDirectoryURL)
            mutateNode(actionName: "粘贴图片批注") {
                $0.comments.append(CommentBlock(kind: .image, content: "", imagePath: path))
            }
        } catch {
            store.showToast(error.localizedDescription)
        }
    }

    private func pickImageForExistingBlock(blockID: String) {
        guard NSApp.activationPolicy() == .regular else {
            pasteClipboardImageForExistingBlock(blockID: blockID)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url,
              currentNode?.comments.contains(where: { $0.id == blockID }) == true else { return }
        do {
            let path = try RichCardMediaStore.copyImage(from: url, mediaDirectoryURL: store.database.mediaDirectoryURL)
            mutateComment(blockID: blockID, actionName: "更换批注图片") { $0.imagePath = path }
        } catch {
            store.showToast("未能保存图片：\(error.localizedDescription)")
        }
    }

    private func pasteClipboardImageForExistingBlock(blockID: String) {
        guard currentNode?.comments.contains(where: { $0.id == blockID }) == true else { return }
        do {
            let path = try RichCardMediaStore.pasteImage(mediaDirectoryURL: store.database.mediaDirectoryURL)
            mutateComment(blockID: blockID, actionName: "粘贴批注图片") { $0.imagePath = path }
        } catch {
            store.showToast(error.localizedDescription)
        }
    }


    private func upsertFlashcardFromNode(_ sourceNode: MindMapNode) {
        guard currentNode?.id == sourceNode.id, commitPendingEditorDrafts(),
              let node = currentNode else { return }
        let effectiveBody = resolvedBodyMarkup(for: node)
        let hasCloze = CardClozeMarkup.contains(node.title) || CardClozeMarkup.contains(effectiveBody)
        let commentSummary = node.comments.map { $0.content }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let mode: FlashcardQuestionMode = hasCloze ? .cloze : (!commentSummary.isEmpty && !effectiveBody.isEmpty ? .excerptToComment : .titleToContent)
        let maskedTitle = CardClozeMarkup.masked(node.title)
        let maskedBody = CardClozeMarkup.masked(effectiveBody)
        let plainTitle = CardClozeMarkup.plain(node.title)
        let plainBody = CardClozeMarkup.plain(effectiveBody)
        let plainBack = [plainBody, CardClozeMarkup.plain(commentSummary)].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let clozeSource = [node.title, effectiveBody].filter { !$0.isEmpty }.joined(separator: "\n")
        let resolvedFrontTitle = maskedTitle.isEmpty ? "重点卡片" : maskedTitle
        let resolvedFrontPrompt: String = {
            if mode == .cloze {
                let joined = [maskedTitle, maskedBody].filter { !$0.isEmpty }.joined(separator: "\n")
                return joined.isEmpty ? "重点卡片" : joined
            }
            return mode == .excerptToComment ? plainBody : (plainTitle.isEmpty ? plainBody : plainTitle)
        }()
        let resolvedBackContent = plainBack.isEmpty ? plainTitle : plainBack

        var card: Flashcard
        if var existing = linkedFlashcards.first {
            if existing.isQuestionManuallyEdited != true {
                existing.questionMode = mode
                existing.frontTitle = resolvedFrontTitle
                existing.frontPrompt = resolvedFrontPrompt
                existing.clozeMarkup = hasCloze ? clozeSource : ""
            }
            existing.backContent = resolvedBackContent
            existing.imagePath = node.imagePath
            existing.tags = node.tags
            existing.colorIndex = node.colorIndex
            existing.documentID = node.documentID
            existing.pageIndex = node.pageIndex
            existing.highlightRect = node.highlightRect
            card = existing
        } else {
            card = Flashcard(
                studySetID: node.studySetID,
                deckName: store.activeStudySet?.title ?? "默认卡片组",
                sourceNodeID: node.id,
                sourceExcerptID: node.excerptID,
                documentID: node.documentID,
                pageIndex: node.pageIndex,
                highlightRect: node.highlightRect,
                questionMode: mode,
                frontTitle: resolvedFrontTitle,
                frontPrompt: resolvedFrontPrompt,
                backContent: resolvedBackContent,
                clozeMarkup: hasCloze ? clozeSource : "",
                imagePath: node.imagePath,
                tags: node.tags,
                colorIndex: node.colorIndex
            )
        }
        do {
            try store.database.upsertFlashcard(card)
        } catch {
            store.showToast("保存复习卡片失败：\(error.localizedDescription)")
            return
        }
        store.allFlashcards = store.database.listFlashcards()
        if let ss = store.activeStudySet {
            store.reloadActiveStudySetContents(for: ss)
        }
        store.showToast("已添加到复习卡片组")
    }

    private static let latexSnippets: [(label: String, insert: String)] = [
        ("分式", #"\frac{a}{b}"#),
        ("根号", #"\sqrt{x}"#),
        ("求和", #"\sum_{i=1}^{n}"#),
        ("定积分", #"\int_{a}^{b}"#),
        ("矩阵", #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#),
        ("分段", #"\begin{cases} x & x \ge 0 \\ -x & x < 0 \end{cases}"#),
        ("期望", #"\mathbb{E}_{x \sim p}[f(x)]"#),
        ("梯度", #"\nabla_{\theta}\mathcal{L}"#)
    ]
}
