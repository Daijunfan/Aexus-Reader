import SwiftUI
import Combine
import AppKit
import UniformTypeIdentifiers
import MarginCore
import XmindCore

// MARK: - Outline Studio

fileprivate enum OutlinePopoverContentSnapshot: Equatable {
    case expandLevel
    case more
    case batchColor
}

@MainActor
enum OutlineOwnedPopoverSnapshotFactory {
    static func makeView(id: String, store: MarginWorkspaceStore) -> AnyView? {
        guard store.activeStudySet != nil else { return nil }
        let rows = OutlineTreeFlattener.flatten(
            allNodes: store.nodes,
            excerpts: store.excerpts,
            activeChildMapOwnerID: store.activeChildMindMapOwnerID,
            focusedBranchNodeID: store.focusedBranchNodeID,
            filterCriteria: store.filterCriteria,
            sortMode: .manualOrder
        )
        guard !rows.isEmpty else { return nil }

        switch id {
        case "outline-expand-level-panel":
            return AnyView(OutlineStudioView(snapshotStore: store, surface: .expandLevel))
        case "outline-more-panel":
            return AnyView(OutlineStudioView(snapshotStore: store, surface: .more))
        case "outline-batch-color-panel":
            let selectedOrder = Array(rows.prefix(2).map(\.id))
            guard selectedOrder.count == 2 else { return nil }
            return AnyView(OutlineStudioView(
                snapshotStore: store,
                surface: .batchColor,
                selectedOrder: selectedOrder
            ))
        default:
            return nil
        }
    }
}

@MainActor
private enum OutlineFailedTitleDrafts {
    struct Draft {
        let nodeID: String
        let studySetID: String
        let title: String
    }

    private final class Owner {
        weak var store: MarginWorkspaceStore?
        var drafts: [String: Draft] = [:]

        init(store: MarginWorkspaceStore) {
            self.store = store
        }
    }

    private static var owners: [ObjectIdentifier: Owner] = [:]

    private static func existingOwner(in store: MarginWorkspaceStore) -> Owner? {
        owners = owners.filter { $0.value.store != nil }
        let owner = owners[ObjectIdentifier(store)]
        return owner?.store === store ? owner : nil
    }

    static func retain(title: String, for node: MindMapNode, in store: MarginWorkspaceStore) {
        let owner = existingOwner(in: store) ?? Owner(store: store)
        owner.drafts[node.id] = Draft(nodeID: node.id, studySetID: node.studySetID, title: title)
        owners[ObjectIdentifier(store)] = owner
    }

    static func remove(nodeID: String, in store: MarginWorkspaceStore) {
        guard let owner = existingOwner(in: store) else { return }
        owner.drafts.removeValue(forKey: nodeID)
        if owner.drafts.isEmpty { owners.removeValue(forKey: ObjectIdentifier(store)) }
    }

    static func restorable(visibleIDs: Set<String>, in store: MarginWorkspaceStore) -> Draft? {
        guard let owner = existingOwner(in: store),
              let studySetID = store.activeStudySet?.id else { return nil }
        let existingIDs = Set(store.nodes.filter { $0.studySetID == studySetID }.map(\.id))
        owner.drafts = owner.drafts.filter {
            $0.value.studySetID != studySetID || existingIDs.contains($0.key)
        }
        return owner.drafts.values
            .filter { $0.studySetID == studySetID && visibleIDs.contains($0.nodeID) }
            .sorted { $0.nodeID < $1.nodeID }
            .first
    }
}

@MainActor
public struct OutlineStudioView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public var embedsFilterHeader: Bool
    public var embedsInspectorSidebar: Bool
    private var snapshotSurface: OutlinePopoverContentSnapshot? = nil
    private var snapshotSelectedOrder: [String] = []

    @State private var sortMode: OutlineSortMode = .manualOrder
    @State private var inlineEditingNodeID: String? = nil
    @State private var inlineTitleBuffer: String = ""
    @State private var showDetailsAndComments: Bool = false
    @State private var searchesTitlesOnly: Bool = false
    @State private var searchesEntireStudySet: Bool = false
    @State private var indentationGesturesEnabled: Bool = false
    @State private var selectionAnchorID: String? = nil
    @State private var isSelectingRows: Bool = false
    @State private var draggedNodeID: String? = nil
    // A process-local provider marker avoids accepting an unrelated text drag.
    // Use the string overload: per-view identifiers are not exported system UTIs.
    @State private var outlineDragIdentifier = "com.aexus.marginreader.outline-node." + UUID().uuidString.lowercased()
    @State private var activeDropTarget: (nodeID: String, zone: M4OutlineDropZone)? = nil
    @State private var measuredRowSizes: [String: CGSize] = [:]
    @State private var hoveredRowID: String? = nil
    @State private var showExpandLevelPopover: Bool = false
    @State private var showSortPopover: Bool = false
    @State private var showBatchColorPopover: Bool = false
    @State private var showOutlineFilterPopover: Bool = false
    @State private var showOutlineMorePopover: Bool = false
    @FocusState private var focusedInlineNodeID: String?
    @FocusState private var isOutlineSearchFocused: Bool

    private static let rowIndentStep: CGFloat = 18.0
    private static let disclosureSlotWidth: CGFloat = 15.0
    private static let firstLineSlotHeight: CGFloat = 23.0

    public init(
        store: MarginWorkspaceStore,
        embedsFilterHeader: Bool = false,
        embedsInspectorSidebar: Bool = false
    ) {
        self.store = store
        self.embedsFilterHeader = embedsFilterHeader
        self.embedsInspectorSidebar = embedsInspectorSidebar
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    public init(
        store: MarginWorkspaceStore,
        embedsFilterHeader: Bool = false,
        embedsInspector: Bool
    ) {
        self.init(
            store: store,
            embedsFilterHeader: embedsFilterHeader,
            embedsInspectorSidebar: embedsInspector
        )
    }

    fileprivate init(
        snapshotStore store: MarginWorkspaceStore,
        surface: OutlinePopoverContentSnapshot,
        selectedOrder: [String] = []
    ) {
        self.init(store: store)
        self.snapshotSurface = surface
        self.snapshotSelectedOrder = selectedOrder
        self._showExpandLevelPopover = State(initialValue: surface == .expandLevel)
        self._showOutlineMorePopover = State(initialValue: surface == .more)
        self._showBatchColorPopover = State(initialValue: surface == .batchColor)
    }

    private var palette: MarginThemePalette { store.palette }

    private var excerptMap: [String: Excerpt] {
        Dictionary(store.excerpts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private var flattenedRows: [FlattenedOutlineRow] {
        OutlineTreeFlattener.flatten(
            allNodes: store.nodes,
            excerpts: store.excerpts,
            activeChildMapOwnerID: store.activeChildMindMapOwnerID,
            focusedBranchNodeID: store.focusedBranchNodeID,
            filterCriteria: store.filterCriteria,
            sortMode: sortMode,
            searchesTitlesOnly: searchesTitlesOnly,
            searchesEntireStudySet: searchesEntireStudySet
        )
    }

    private var activeSearchHighlight: String {
        store.filterCriteria.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canIndentFocused: Bool {
        guard let id = store.focusedNodeID,
              let node = store.nodes.first(where: { $0.id == id }) else { return false }
        return canIndentNode(node)
    }

    private var canOutdentFocused: Bool {
        guard let id = store.focusedNodeID,
              let node = store.nodes.first(where: { $0.id == id }) else { return false }
        return canOutdentNode(node)
    }

    private func isProtectedOutlineRoot(_ nodeID: String) -> Bool {
        !searchesEntireStudySet && isOutlineScopeRoot(nodeID, in: store)
    }

    private func canIndentNode(_ node: MindMapNode) -> Bool {
        guard !isProtectedOutlineRoot(node.id) else { return false }
        let siblings = orderedOutlineSiblings(of: node, in: store)
        return siblings.firstIndex(where: { $0.id == node.id }).map { $0 > 0 } ?? false
    }

    private func canOutdentNode(_ node: MindMapNode) -> Bool {
        guard !isProtectedOutlineRoot(node.id),
              let parentID = node.parentID,
              !isProtectedOutlineRoot(parentID) else { return false }
        return store.nodes.contains(where: { $0.id == parentID })
    }

    public var body: some View {
        if let snapshotSurface {
            snapshotPopoverContent(for: snapshotSurface)
        } else {
            outlineWorkspaceContent
        }
    }

    @ViewBuilder
    private func snapshotPopoverContent(for surface: OutlinePopoverContentSnapshot) -> some View {
        switch surface {
        case .expandLevel:
            if showExpandLevelPopover {
                outlineExpandLevelPopoverContent
            }
        case .more:
            if showOutlineMorePopover {
                outlineMorePopoverContent(rows: flattenedRows)
            }
        case .batchColor:
            if showBatchColorPopover {
                outlineBatchColorPopoverContent(selectedOrder: snapshotSelectedOrder)
            }
        }
    }

    @ViewBuilder
    private var outlineWorkspaceContent: some View {
        let rows = flattenedRows
        let exByID = excerptMap

        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if embedsFilterHeader {
                    MindMapFilterAndBreadcrumbBar(store: store)
                }

                // Shared-height search and filtering row, aligned with document tabs.
                outlineSubToolbar(rows: rows)

                // Child MindMap / Focused Branch Scope Breadcrumb Strip when hosted directly in WorkspaceSplitStageView
                if !embedsFilterHeader && (store.activeChildMindMapOwnerID != nil || store.focusedBranchNodeID != nil) {
                    outlineScopeBreadcrumbBar
                }

                if store.selectedNodeIDs.count >= 2 {
                    multiSelectCapsuleBar(rows: rows)
                }

                if rows.isEmpty {
                    emptyOutlineState
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { row in
                                    outlineRowView(row: row, allRows: rows, excerptMap: exByID)
                                        .id(row.id)
                                }
                            }
                            .padding(.vertical, 2)
                            .padding(.horizontal, MarginTokens.Spacing.xs)
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            MagnificationGesture().onEnded { scale in
                                guard isOutlineStudyRouteActive(in: store),
                                      commitActiveInlineEditIfNeeded() else { return }
                                if scale < 0.92 { showDetailsAndComments = false }
                                if scale > 1.08 { showDetailsAndComments = true }
                            }
                        )
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                if !isOutlineSearchFocused {
                                    resignExternalTextResponderIfNeeded()
                                }
                            }
                        )
                        .onChange(of: store.focusedNodeID) { _, newID in
                            if let newID {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: store.mindMapCenterTrigger) { _, _ in
                            if let focusID = store.focusedNodeID {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    proxy.scrollTo(focusID, anchor: .center)
                                }
                            }
                        }
                    }
                }
                if !activeSearchHighlight.isEmpty {
                    horizontalHairline
                    outlineSearchOptionsBar
                }
                horizontalHairline
                outlineBottomToolbar(rows: rows)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.cardBackground.color)
            .onChange(of: rows.map(\.id)) { _, visibleIDs in
                guard isOutlineStudyRouteActive(in: store) else { return }
                if let editID = inlineEditingNodeID, !visibleIDs.contains(editID) {
                    guard commitActiveInlineEditIfNeeded() else { return }
                }
                let visibleSet = Set(visibleIDs)
                if let anchor = selectionAnchorID, !visibleSet.contains(anchor) {
                    selectionAnchorID = nil
                }
                measuredRowSizes = measuredRowSizes.filter { visibleSet.contains($0.key) }
                let selection = store.selectedNodeIDs.intersection(visibleSet)
                if selection != store.selectedNodeIDs { store.selectedNodeIDs = selection }
                if let focusID = store.focusedNodeID, !visibleSet.contains(focusID) {
                    let next = visibleIDs.first(where: { selection.contains($0) }) ?? visibleIDs.first
                    store.focusedNodeID = next
                    if selection.isEmpty { store.selectedNodeIDs = next.map { [$0] } ?? [] }
                    if store.isCardInspectorOpen { store.editingNodeID = next }
                }
                restoreFailedInlineTitleIfNeeded()
            }
            .background(
                OutlineKeyboardMonitorRepresentable(
                    store: store,
                    isInlineEditing: inlineEditingNodeID != nil && focusedInlineNodeID == inlineEditingNodeID
                        && rows.contains(where: { $0.id == inlineEditingNodeID }),
                    isModalOverlayOpen: store.isOmniSearchPresented || store.isShortcutHUDPresented
                        || showExpandLevelPopover || showSortPopover || showBatchColorPopover
                        || showOutlineFilterPopover || showOutlineMorePopover,
                    onTabIndent: { indentSelectedNode() },
                    onShiftTabOutdent: { outdentSelectedNode() },
                    onReturnNewSibling: { createSiblingBelowSelected() },
                    onCmdReturnNewChild: { createChildUnderSelected() },
                    onArrowUp: { moveSelection(delta: -1, in: rows) },
                    onArrowDown: { moveSelection(delta: 1, in: rows) },
                    onExtendSelectionUp: { extendSelection(delta: -1, in: rows) },
                    onExtendSelectionDown: { extendSelection(delta: 1, in: rows) },
                    onSelectAll: { selectAllVisibleRows(rows) },
                    onArrowLeft: { handleArrowLeft(in: rows) },
                    onArrowRight: { handleArrowRight(in: rows) },
                    onMoveSiblingUp: { reorderFocusedSibling(delta: -1) },
                    onMoveSiblingDown: { reorderFocusedSibling(delta: 1) },
                    onFocusSearch: {
                        guard commitActiveInlineEditIfNeeded() else { return }
                        isOutlineSearchFocused = true
                    },
                    onToggleFold: {
                        guard commitActiveInlineEditIfNeeded() else { return }
                        let targetIDs: [String]
                        if !store.selectedNodeIDs.isEmpty {
                            targetIDs = rows.filter { store.selectedNodeIDs.contains($0.id) && $0.hasChildren }.map(\.id)
                        } else if let id = store.focusedNodeID, rows.contains(where: { $0.id == id && $0.hasChildren }) {
                            targetIDs = [id]
                        } else {
                            targetIDs = []
                        }
                        if !targetIDs.isEmpty {
                            store.recordUndoSnapshot("折叠/展开分支")
                            for id in targetIDs {
                                store.toggleNodeCollapse(id)
                            }
                        }
                    },
                    onJumpSource: {
                        guard commitActiveInlineEditIfNeeded() else { return }
                        if let id = store.focusedNodeID {
                            store.jumpToPDFSource(ofNodeID: id)
                        }
                    },
                    onDeleteSelected: {
                        deleteSelectedOutlineNodes(in: rows)
                    },
                    onCommitInlineEdit: {
                        commitActiveInlineEditIfNeeded()
                    },
                    onSplitInlineTitle: { text, selection in
                        splitInlineTitle(text: text, selection: selection)
                    },
                    onMergeInlineTitleBackward: { text in
                        mergeInlineTitleBackward(text: text)
                    },
                    onEscape: {
                        handleEscapeKey()
                    }
                )
            )

            // Optional standalone Rich Card Inspector when not hosted inside WorkspaceSplitStageView
            if embedsInspectorSidebar, store.isCardInspectorOpen, let activeID = store.focusedNodeID {
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline)
                RichCardEditorView(store: store, nodeID: activeID, showsHeaderBar: true)
                    .frame(width: MarginTokens.cardInspectorWidth)
                    .background(palette.cardBackground.color)
                    .shadow(
                        color: MarginTokens.Elevation.popover(isDark: palette.isDark).color.color.opacity(0.45),
                        radius: 6,
                        x: -2,
                        y: 0
                    )
            }
        }
        .disabled(!isOutlineStudyRouteActive(in: store))
        .allowsHitTesting(isOutlineStudyRouteActive(in: store))
        .onAppear {
            MindMapEditorOutlineBootstrap.registerIfNeeded()
            restoreFailedInlineTitleIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginWorkspaceWillChangeStudySet)) { notification in
            guard let source = notification.object as? MarginWorkspaceStore, source === store else { return }
            // Delivery is synchronous while the outgoing nodes and undo scope are current.
            commitActiveInlineEditIfNeeded()
        }
        .onChange(of: store.activeRoute) { _, _ in
            resetOutlineInteractionContext()
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            searchesEntireStudySet = false
            searchesTitlesOnly = false
            resetOutlineInteractionContext()
        }
        .onChange(of: store.activeStudySet?.viewMode) { _, _ in
            let didSave = commitActiveInlineEditIfNeeded()
            resetOutlineInteractionContext(preservingVisibleInlineEdit: !didSave)
        }
        .onChange(of: store.activeChildMindMapOwnerID) { _, _ in
            if !searchesEntireStudySet {
                resetOutlineInteractionContext(preservingVisibleInlineEdit: true)
            }
        }
        .onChange(of: store.focusedBranchNodeID) { _, _ in
            if !searchesEntireStudySet {
                resetOutlineInteractionContext(preservingVisibleInlineEdit: true)
            }
        }
        .onChange(of: focusedInlineNodeID) { oldID, newID in
            if let oldID, oldID != newID, inlineEditingNodeID == oldID {
                commitActiveInlineEditIfNeeded()
            }
        }
        .onDisappear {
            commitActiveInlineEditIfNeeded()
            resetOutlineInteractionContext()
        }
    }

    private func resetOutlineInteractionContext(preservingVisibleInlineEdit: Bool = false) {
        var keepsInlineEdit = preservingVisibleInlineEdit && inlineEditingNodeID.map { editingID in
            flattenedRows.contains { $0.id == editingID }
        } == true
        if preservingVisibleInlineEdit && !keepsInlineEdit {
            keepsInlineEdit = !commitActiveInlineEditIfNeeded()
        }
        showExpandLevelPopover = false
        showSortPopover = false
        showBatchColorPopover = false
        showOutlineFilterPopover = false
        showOutlineMorePopover = false
        isOutlineSearchFocused = false
        isSelectingRows = false
        selectionAnchorID = nil
        if !keepsInlineEdit {
            inlineEditingNodeID = nil
            inlineTitleBuffer = ""
            focusedInlineNodeID = nil
        }
        draggedNodeID = nil
        activeDropTarget = nil
        hoveredRowID = nil
        measuredRowSizes.removeAll()
        if preservingVisibleInlineEdit && !keepsInlineEdit {
            restoreFailedInlineTitleIfNeeded()
        }
    }

    private var outlineSearchOptionsBar: some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            Toggle("仅搜索标题", isOn: Binding(
                get: { searchesTitlesOnly },
                set: { value in
                    guard commitActiveInlineEditIfNeeded() else { return }
                    searchesTitlesOnly = value
                    selectionAnchorID = nil
                }
            ))
            .toggleStyle(.checkbox)
            .font(MarginTokens.Typography.cardBody)
            .accessibilityIdentifier("study.outline.search.titlesOnly")
            Spacer(minLength: 0)
            Text(searchesEntireStudySet ? "整个学习集" : "焦点分支")
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.secondaryText.color)
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: 28)
        .background(palette.cardBackground.color)
    }

    private var horizontalHairline: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: MarginTokens.Stroke.hairline)
    }

    private var toolbarVerticalHairline: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(width: MarginTokens.Stroke.hairline, height: 14)
            .padding(.horizontal, 1)
    }

    // MARK: - Search, filter and editing controls

    private var activeFilterCriteriaCount: Int {
        var c = 0
        c += store.filterCriteria.colorIndices.count
        c += Set(store.filterCriteria.tags.map { $0.hasPrefix("#") ? String($0.dropFirst()) : $0 }).count
        c += store.filterCriteria.documentIDs.count
        if store.filterCriteria.onlyWithComments { c += 1 }
        if store.filterCriteria.onlyWithCloze { c += 1 }
        return c
    }

    private func switchBackToMindMapMode() {
        guard commitActiveInlineEditIfNeeded() else { return }
        store.updateActiveStudySet { ss in
            if ss.viewMode == .outlineOnly {
                ss.viewMode = .mindMapOnly
            } else {
                ss.viewMode = .splitDocAndMindMap
            }
        }
    }

    // The official Mac outline keeps search/filter above the paper and editing
    // controls below it. This leaves the same usable title width in a narrow split.
    private func outlineSubToolbar(rows: [FlattenedOutlineRow]) -> some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            if !embedsFilterHeader {
                MN4OutlineCustomButton(
                    palette: palette,
                    tooltip: "返回脑图"
                ) {
                    switchBackToMindMapMode()
                } iconContent: {
                    MarginMN4Icon(.mindMapTree, size: 17)
                }
            }

            MarginMN4Icon(.search, size: 15)
                .foregroundStyle(palette.mutedText.color)
                .accessibilityHidden(true)

            TextField("搜索大纲", text: Binding(
                get: { store.filterCriteria.searchText },
                set: { value in
                    guard commitActiveInlineEditIfNeeded() else { return }
                    store.filterCriteria.searchText = value
                }
            ))
                .textFieldStyle(.plain)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.primaryText.color)
                .focused($isOutlineSearchFocused)
                .frame(minWidth: 48, maxWidth: .infinity)
                .layoutPriority(1)
                .onSubmit { isOutlineSearchFocused = false }
                .onExitCommand { isOutlineSearchFocused = false }
                .accessibilityLabel("搜索大纲")

            if !activeSearchHighlight.isEmpty {
                Text("\(rows.filter { !$0.isAncestorContextOnly }.count)")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.secondaryText.color)
                Button {
                    store.filterCriteria.searchText = ""
                } label: {
                    MarginMN4Icon(.closeCross, size: 11)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空搜索")
                .accessibilityLabel("清空大纲搜索")
            }

            MN4OutlineCustomButton(
                label: activeFilterCriteriaCount > 0 ? "\(activeFilterCriteriaCount)" : nil,
                isActive: activeFilterCriteriaCount > 0 || searchesEntireStudySet || showOutlineFilterPopover,
                palette: palette,
                tooltip: "按标签、文档或颜色筛选大纲"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                showOutlineMorePopover = false
                showOutlineFilterPopover.toggle()
            } iconContent: {
                MarginMN4Icon(.filterFunnel, size: 17)
            }
            .popover(isPresented: $showOutlineFilterPopover, arrowEdge: .bottom) {
                outlineFilterPopoverContent
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.cardBackground.color)
        .overlay(alignment: .bottom) { horizontalHairline }
    }

    private func outlineBottomToolbar(rows: [FlattenedOutlineRow]) -> some View {
        HStack(spacing: 2) {
            MN4OutlineCustomButton(
                isActive: !showDetailsAndComments,
                palette: palette,
                tooltip: showDetailsAndComments ? "只显示标题（大纲）" : "展开摘录与批注"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                withAnimation(.easeOut(duration: 0.14)) {
                    showDetailsAndComments.toggle()
                }
            } iconContent: {
                MN4OutlineDensityGlyph(titleOnly: !showDetailsAndComments, size: 16)
            }
            .accessibilityIdentifier("study.outline.singleLine")
            .accessibilityValue(showDetailsAndComments ? "完整内容" : "单行显示")

            Button {
                guard commitActiveInlineEditIfNeeded() else { return }
                isSelectingRows.toggle()
                selectionAnchorID = store.focusedNodeID
                if !isSelectingRows {
                    let focus = rows.first(where: { $0.id == store.focusedNodeID })?.id
                    store.selectedNodeIDs = focus.map { [$0] } ?? []
                }
            } label: {
                Text(isSelectingRows ? "完成" : "选择")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(isSelectingRows ? palette.accent.color : palette.secondaryText.color)
                    .frame(minWidth: 32, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(rows.isEmpty)
            .help("选择多张卡片；⌘A 全选，⇧ 点击或 ⇧↑↓ 连续选择")

            MN4OutlineCustomButton(
                isActive: indentationGesturesEnabled,
                palette: palette,
                tooltip: indentationGesturesEnabled ? "关闭大纲缩进手势" : "打开大纲缩进手势"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                draggedNodeID = nil
                activeDropTarget = nil
                indentationGesturesEnabled.toggle()
            } iconContent: {
                MN4OutlineIndentVectorGlyph(isOutdent: false, size: 16)
            }
            .accessibilityLabel("大纲缩进手势")
            .accessibilityIdentifier("study.outline.indentationGestures")
            .accessibilityValue(indentationGesturesEnabled ? "打开" : "关闭")

            MN4OutlineCustomButton(
                isActive: sortMode != .manualOrder || showSortPopover,
                palette: palette,
                tooltip: "排列方式：\(sortMode.displayTitle)"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                showOutlineMorePopover = false
                showSortPopover.toggle()
            } iconContent: {
                MarginMN4Icon(.sortArrows, size: 16)
            }
            .popover(isPresented: $showSortPopover, arrowEdge: .top) {
                outlineSortPopoverContent
            }

            Spacer(minLength: 0)

            MN4OutlineCustomButton(
                isActive: showOutlineMorePopover,
                palette: palette,
                tooltip: "更多大纲操作"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                let shouldPresent = !showOutlineMorePopover
                showExpandLevelPopover = false
                showSortPopover = false
                showBatchColorPopover = false
                showOutlineFilterPopover = false
                isOutlineSearchFocused = false
                showOutlineMorePopover = shouldPresent
            } iconContent: {
                MarginMN4Icon(.ellipsis, size: 17)
            }
            .frame(width: 28, height: 28)
            .accessibilityLabel("更多大纲操作")
            .accessibilityIdentifier("study.outline.more")
            .accessibilityValue(showOutlineMorePopover ? "已展开" : "已收起")
            .popover(isPresented: $showOutlineMorePopover, arrowEdge: .top) {
                outlineMorePopoverContent(rows: rows)
            }

            Button {
                if inlineEditingNodeID != nil {
                    commitActiveInlineEditIfNeeded()
                } else if let row = rows.first(where: { $0.id == store.focusedNodeID }) ?? rows.first {
                    beginInlineEdit(node: row.node)
                }
            } label: {
                Text(inlineEditingNodeID == nil ? "编辑" : "完成")
                    .font(MarginTokens.Typography.cardBody)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(minWidth: 30, minHeight: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(rows.isEmpty)
            .help("编辑卡片标题；双击行打开卡片详情")
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.cardBackground.color)
        .popover(isPresented: $showExpandLevelPopover, arrowEdge: .top) {
            outlineExpandLevelPopoverContent
        }
    }

    private func outlineMorePopoverContent(rows: [FlattenedOutlineRow]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            outlineMoreActionRow(title: "新建同级卡片") {
                createSiblingBelowSelected()
            }
            outlineMoreActionRow(title: "新建子卡片") {
                createChildUnderSelected()
            }
            horizontalHairline.padding(.vertical, 2)
            outlineMoreActionRow(title: "增加缩进 (Tab)", isEnabled: canIndentFocused) {
                indentSelectedNode()
            }
            outlineMoreActionRow(title: "减少缩进 (⇧Tab)", isEnabled: canOutdentFocused) {
                outdentSelectedNode()
            }
            outlineMoreActionRow(title: "按层级展开…", isEnabled: !rows.isEmpty) {
                showExpandLevelPopover = true
            }
            horizontalHairline.padding(.vertical, 2)
            outlineMoreActionRow(title: "全部展开") {
                setAllCollapsed(false)
            }
            outlineMoreActionRow(title: "全部折叠") {
                setAllCollapsed(true)
            }
            outlineMoreActionRow(title: "选择全部 (⌘A)", isEnabled: !rows.isEmpty) {
                selectAllVisibleRows(rows)
            }
            horizontalHairline.padding(.vertical, 2)
            outlineMoreActionRow(
                title: store.recallMaskEnabled ? "关闭回忆遮挡" : "开启回忆遮挡",
                isSelected: store.recallMaskEnabled
            ) {
                store.recallMaskEnabled.toggle()
            }
            outlineMoreActionRow(
                title: store.isCardInspectorOpen ? "收起卡片详情" : "打开卡片详情",
                isSelected: store.isCardInspectorOpen,
                isEnabled: !rows.isEmpty
            ) {
                if store.isCardInspectorOpen {
                    store.isCardInspectorOpen = false
                } else if let row = rows.first(where: { $0.id == store.focusedNodeID }) ?? rows.first {
                    openCardEditor(for: row.id)
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(width: 228)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onExitCommand { showOutlineMorePopover = false }
    }

    private func outlineMoreActionRow(
        title: String,
        isSelected: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        popoverMenuRow(title: title, isSelected: isSelected) {
            showOutlineMorePopover = false
            action()
        } leadingIcon: {
            EmptyView()
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }

    // MARK: - Themed Expand-Level & Sort Popovers (`MarginTokens.Radius.panel`, Zero System Chrome)

    private var outlineExpandLevelPopoverContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("大纲展开层级")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.bottom, MarginTokens.Spacing.xxs)

            popoverMenuRow(title: "全部展开") {
                setAllCollapsed(false)
                showExpandLevelPopover = false
            } leadingIcon: {
                MN4OutlineExpandCollapseGlyph(expandAll: true, size: 13, lineWidth: 1.35)
            }

            popoverMenuRow(title: "全部折叠") {
                setAllCollapsed(true)
                showExpandLevelPopover = false
            } leadingIcon: {
                MN4OutlineExpandCollapseGlyph(expandAll: false, size: 13, lineWidth: 1.35)
            }

            horizontalHairline
                .padding(.vertical, MarginTokens.Spacing.xxs)

            ForEach(1...4, id: \.self) { level in
                popoverMenuRow(title: "展开到层级 \(level)") {
                    expandToDepth(level - 1)
                    showExpandLevelPopover = false
                } leadingIcon: {
                    MarginMN4Icon(.outlineHierarchy, size: 13, lineWidth: 1.35)
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(width: 176)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var outlineSortPopoverContent: some View {
        OutlineSortPopoverContent(
            store: store,
            sortMode: $sortMode,
            onSetCollapsed: { setAllCollapsed($0) },
            onSelect: { showSortPopover = false }
        )
    }

    private func popoverMenuRow<Icon: View>(
        title: String,
        isSelected: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder leadingIcon: @escaping () -> Icon
    ) -> some View {
        OutlinePopoverRowButton(
            title: title,
            isSelected: isSelected,
            palette: palette,
            action: action,
            leadingIcon: leadingIcon
        )
    }

    // MARK: - Child MindMap & Focused Branch Scope Breadcrumb Strip (`28pt`)

    private var outlineScopeBreadcrumbBar: some View {
        let crumbs = MindMapScopeNavigator.buildBreadcrumbs(
            allNodes: store.nodes,
            studySetTitle: store.activeStudySet?.title ?? "",
            activeChildMapOwnerID: store.activeChildMindMapOwnerID,
            focusedBranchNodeID: store.focusedBranchNodeID
        )

        return HStack(spacing: MarginTokens.Spacing.xs) {
            Button {
                guard commitActiveInlineEditIfNeeded() else { return }
                    searchesEntireStudySet = false
                if store.focusedBranchNodeID != nil {
                    store.focusedBranchNodeID = nil
                    store.layoutRefreshTrigger = UUID()
                } else if store.activeChildMindMapOwnerID != nil {
                    store.exitCurrentChildMindMap()
                }
            } label: {
                HStack(spacing: 3) {
                    MarginMN4Icon(.chevronLeft, size: 11, lineWidth: 1.38)
                    Text("上级")
                        .font(MarginTokens.Typography.caption)
                }
                .foregroundStyle(palette.accent.color)
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(palette.selectionFill.color)
                )
            }
            .buttonStyle(.plain)
            .help("返回上一层脑图/大纲范围 (Esc)")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    ForEach(Array(crumbs.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            MarginMN4Icon(.chevronRight, size: 10, lineWidth: 1.35)
                                .foregroundStyle(palette.mutedText.color)
                        }
                        let isLast = (idx == crumbs.count - 1)
                        Button {
                            guard commitActiveInlineEditIfNeeded() else { return }
                    searchesEntireStudySet = false
                            switch item.kind {
                            case .mainMindMap:
                                store.activeChildMindMapOwnerID = nil
                                store.focusedBranchNodeID = nil
                                store.layoutRefreshTrigger = UUID()
                            case .childMindMap(let ownerID):
                                store.activeChildMindMapOwnerID = ownerID
                                store.focusedBranchNodeID = nil
                                store.layoutRefreshTrigger = UUID()
                            case .focusedBranch(let rootID):
                                store.focusedBranchNodeID = rootID
                                store.layoutRefreshTrigger = UUID()
                            }
                        } label: {
                            HStack(spacing: MarginTokens.Spacing.xxs) {
                                if let cIdx = item.colorIndex {
                                    let sw = MarginTokens.swatch(cIdx)
                                    Circle()
                                        .fill((palette.isDark ? sw.base : sw.cardHeader).color)
                                        .frame(width: 6, height: 6)
                                }
                                Text(ClozeMarkupProjection.strip(item.title))
                                    .font(isLast ? MarginTokens.Typography.sectionHeader : MarginTokens.Typography.caption)
                                    .foregroundStyle(isLast ? palette.primaryText.color : palette.secondaryText.color)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, MarginTokens.Spacing.xxs)
                            .padding(.vertical, 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: MarginTokens.Spacing.xxs)

            if let ownerID = store.activeChildMindMapOwnerID {
                Button("合并回上级") {
                    guard commitActiveInlineEditIfNeeded() else { return }
                    searchesEntireStudySet = false
                    MindMapScopeNavigator.dissolveChildMindMap(ownerNodeID: ownerID, in: store)
                }
                .buttonStyle(.plain)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.secondaryText.color)
            } else if store.focusedBranchNodeID != nil {
                Button(MarginMN4Strings.MindMap.exitFocusBranch) {
                    guard commitActiveInlineEditIfNeeded() else { return }
                    searchesEntireStudySet = false
                    store.focusedBranchNodeID = nil
                    store.layoutRefreshTrigger = UUID()
                }
                .buttonStyle(.plain)
                .font(MarginTokens.Typography.caption)
                .foregroundStyle(palette.accent.color)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 28)
        .background(palette.mindMapSubbarBackground.color)
        .overlay(alignment: .bottom) {
            horizontalHairline
        }
    }

    // MARK: - Grouped outline filters

    private var outlineFilterPopoverContent: some View {
        OutlineFilterPopoverContent(
            store: store,
            searchesEntireStudySet: Binding(
                get: { searchesEntireStudySet },
                set: { value in
                    guard commitActiveInlineEditIfNeeded() else { return }
                    searchesEntireStudySet = value
                    selectionAnchorID = nil
                }
            )
        )
    }

    // MARK: - Compact multi-selection actions

    private func outlineBatchColorPopoverContent(selectedOrder: [String]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: MarginTokens.Spacing.xs), count: 8), spacing: MarginTokens.Spacing.xs) {
            ForEach(MarginTokens.highlightPalette) { swatch in
                Button {
                    guard commitActiveInlineEditIfNeeded() else { return }
                    store.batchColorNodes(Set(selectedOrder), colorIndex: swatch.index)
                    showBatchColorPopover = false
                } label: {
                    MarginMN4SwatchDot(colorIndex: swatch.index, size: 18, isSelected: false, onDarkSurface: palette.isDark)
                        .frame(width: 24, height: 26)
                }
                .buttonStyle(.plain)
                .help(swatch.name)
            }
        }
        .padding(MarginTokens.Spacing.md)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func multiSelectCapsuleBar(rows: [FlattenedOutlineRow]) -> some View {
        let selectedOrder = rows.map(\.id).filter { store.selectedNodeIDs.contains($0) }
        let mergePlan = AdvancedMindMapLayoutEngine.resolveSafeMergePlan(
            selectedIDs: selectedOrder,
            preferredTargetID: selectedOrder.first,
            in: store.nodes
        )

        return HStack(spacing: 2) {
            Text("已选 \(selectedOrder.count) 项")
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(1)

            Spacer(minLength: MarginTokens.Spacing.xxs)

            MN4OutlineCustomButton(
                isActive: showBatchColorPopover,
                palette: palette,
                tooltip: "更改选中卡片颜色"
            ) {
                showOutlineMorePopover = false
                showBatchColorPopover.toggle()
            } iconContent: {
                MN4OutlineMoreSwatchesGlyph(size: 16)
            }
            .popover(isPresented: $showBatchColorPopover, arrowEdge: .bottom) {
                outlineBatchColorPopoverContent(selectedOrder: selectedOrder)
            }

            MN4OutlineCustomButton(
                isDisabled: mergePlan == nil,
                palette: palette,
                tooltip: "合并选中卡片"
            ) {
                guard commitActiveInlineEditIfNeeded() else { return }
                if let plan = mergePlan {
                    store.mergeNodesWithUndo(sourceIDs: plan.sourceIDs, intoTargetID: plan.targetID)
                }
            } iconContent: {
                MarginMN4Icon(.excerptMergeIntoCard, size: 16)
            }

            MN4OutlineCustomButton(palette: palette, tooltip: "创建脑图分组框") {
                guard commitActiveInlineEditIfNeeded() else { return }
                MarginUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图分组框")
                store.createFrame(nodeIDs: selectedOrder, colorIndex: store.activeColorIndex)
                store.layoutRefreshTrigger = UUID()
            } iconContent: {
                MarginMN4Icon(.mindMapSummaryFrame, size: 16)
            }

            MN4OutlineCustomButton(palette: palette, tooltip: "将选中卡片加入复习") {
                batchAddSelectedToReview()
            } iconContent: {
                MarginMN4Icon(.libraryReview, size: 16)
            }

            MN4OutlineCustomButton(palette: palette, tooltip: "删除选中卡片") {
                deleteSelectedOutlineNodes(in: rows)
            } iconContent: {
                MarginMN4Icon(.libraryTrash, size: 16)
                    .foregroundStyle(palette.statusDanger.color)
            }

            MN4OutlineCustomButton(palette: palette, tooltip: "完成选择 (Esc)") {
                isSelectingRows = false
                store.selectedNodeIDs = store.focusedNodeID.map { [$0] } ?? []
            } iconContent: {
                MarginMN4Icon(.closeCross, size: 13)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.cardBackground.color)
        .overlay(alignment: .bottom) { horizontalHairline }
    }

    // MARK: - Virtualized paper rows
    // Official Mac references show one disclosure/dot slot, fine indentation
    // guides, flat neutral selection, blue tag links and quiet source metadata.

    private func outlineRowView(
        row: FlattenedOutlineRow,
        allRows: [FlattenedOutlineRow],
        excerptMap: [String: Excerpt]
    ) -> some View {
        let node = row.node
        let isFocused = (store.focusedNodeID == node.id)
        let isSelected = isFocused || store.selectedNodeIDs.contains(node.id)
        let isHovered = (hoveredRowID == node.id)
        let clampedDepth = min(row.depth, OutlineTreeFlattener.maximumVisibleGuideDepth)
        let indentWidth = CGFloat(clampedDepth) * Self.rowIndentStep
        let dropZoneForRow = (activeDropTarget?.nodeID == node.id) ? activeDropTarget?.zone : nil
        let mergedExcerpts: [Excerpt] = node.mergedExcerptIDs.compactMap { excerptMap[$0] }

        // Resolve clean title vs body deduplication (including legacy MN4 HTML `<span ...>` sanitization)
        let rawTitle = MixedMathMarkdownView.cleanMN4RichHTMLIfNeeded(node.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBody = MixedMathMarkdownView.cleanMN4RichHTMLIfNeeded(node.bodyText).trimmingCharacters(in: .whitespacesAndNewlines)
        let headlineText = Self.resolvedOutlineHeadline(
            rawTitle: rawTitle,
            rawBody: rawBody,
            hasImage: node.imagePath != nil,
            recallMasked: store.recallMaskEnabled
        )
        let displayPrimaryBody = Self.deduplicatedOutlineBody(
            title: rawTitle.isEmpty ? headlineText : rawTitle,
            body: rawBody
        )
        let shouldShowPrimaryBody = (displayPrimaryBody != nil)

        return VStack(alignment: .leading, spacing: 0) {
            if dropZoneForRow == .insertBefore {
                dropIndicatorLine(color: palette.accent.color, indent: indentWidth + Self.disclosureSlotWidth)
            }

            HStack(alignment: .top, spacing: 0) {
                // Thin continuous guides stop after the last visible sibling.
                if clampedDepth > 0 {
                    Canvas { ctx, sz in
                        var guides = Path()
                        for lvl in 0..<clampedDepth {
                            let isCurrentLevel = (lvl == clampedDepth - 1)
                            let hasAncestorLine = lvl < row.ancestorGuidesMask.count ? row.ancestorGuidesMask[lvl] : true
                            guard isCurrentLevel || hasAncestorLine else { continue }
                            let x = CGFloat(lvl) * Self.rowIndentStep + MarginTokens.Spacing.xs + Self.disclosureSlotWidth * 0.5
                            let endY: CGFloat = (isCurrentLevel && row.isLastSibling)
                                ? min(sz.height, Self.firstLineSlotHeight * 0.5 + (showDetailsAndComments ? 4 : 1))
                                : sz.height
                            guides.move(to: CGPoint(x: x, y: 0))
                            guides.addLine(to: CGPoint(x: x, y: endY))
                        }
                        ctx.stroke(
                            guides,
                            with: .color(palette.divider.color),
                            style: StrokeStyle(lineWidth: MarginTokens.Stroke.hairline, lineCap: .butt)
                        )
                    }
                    .frame(width: indentWidth)
                }

                // Row marker and content share a stable first-line centerline.
                HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                    // A single marker column matches the official compact tree:
                    // filled disclosure for branches, a small neutral dot for leaves.
                    Group {
                        if isSelectingRows {
                            MarginMN4Icon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 14)
                                .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                                .frame(width: Self.disclosureSlotWidth, height: Self.firstLineSlotHeight)
                        } else if row.hasChildren {
                            Button {
                                guard commitActiveInlineEditIfNeeded() else { return }
                                store.recordUndoSnapshot("折叠/展开分支")
                                store.toggleNodeCollapse(node.id)
                            } label: {
                                MN4OutlineDisclosureChevron(
                                    isExpanded: !node.isCollapsed,
                                    color: palette.secondaryText.color
                                )
                                .frame(width: Self.disclosureSlotWidth, height: Self.firstLineSlotHeight)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(node.isCollapsed ? "展开分支" : "折叠分支")
                        } else {
                            Circle()
                                .fill(palette.secondaryText.color)
                                .frame(width: 4, height: 4)
                                .frame(width: Self.disclosureSlotWidth, height: Self.firstLineSlotHeight)
                                .accessibilityHidden(true)
                        }
                    }

                    // 2b. Clean Paper-Flow Content Column (Zero shift between resting, hovered, selected, and inline-editing states)
                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                        // First Line: `13pt .medium` Title + Subtle Fold Count + Hover Tools + Borderless `p.1`
                        HStack(alignment: .center, spacing: MarginTokens.Spacing.xs) {
                            if inlineEditingNodeID == node.id {
                                TextField("输入卡片标题…", text: $inlineTitleBuffer)
                                    .textFieldStyle(.plain)
                                    .font(MarginTokens.Typography.outlineTitle)
                                    .foregroundStyle(palette.primaryText.color)
                                    .frame(minHeight: 20)
                                    .padding(.horizontal, MarginTokens.Spacing.xs)
                                    .background(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                            .fill(palette.cardBackground.color)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                    .strokeBorder(palette.accent.color, lineWidth: MarginTokens.Stroke.subtle)
                                            )
                                    )
                                    .focused($focusedInlineNodeID, equals: node.id)
                                    .onAppear {
                                        let targetID = node.id
                                        DispatchQueue.main.async {
                                            if inlineEditingNodeID == targetID {
                                                focusedInlineNodeID = targetID
                                            }
                                        }
                                    }
                                    .onSubmit {
                                        commitInlineTitle(for: node)
                                    }
                            } else {
                                renderOutlineHeadline(headlineText, colorIndex: node.colorIndex)
                                    .frame(maxWidth: .infinity, maxHeight: showDetailsAndComments ? nil : Self.firstLineSlotHeight, alignment: .leading)
                                    .clipped()
                                    .opacity(row.isAncestorContextOnly ? 0.52 : (rawTitle.isEmpty && rawBody.isEmpty ? 0.62 : 1.0))
                            }

                            // Collapsed Descendant Count (Understated neutral count, zero neon sticker)
                            if node.isCollapsed && row.totalDescendantCount > 0 {
                                Button {
                                    guard commitActiveInlineEditIfNeeded() else { return }
                                    store.recordUndoSnapshot("展开分支")
                                    store.toggleNodeCollapse(node.id)
                                } label: {
                                    Text("\(row.totalDescendantCount)")
                                        .font(MarginTokens.Typography.microNumeric)
                                        .foregroundStyle(palette.secondaryText.color)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule()
                                                .fill(palette.subtleSurface.color)
                                                .overlay(
                                                    Capsule()
                                                        .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("展开 \(row.totalDescendantCount) 张子卡片")
                            }

                            // Child MindMap Portal Link (Clean inline icon + label)
                            if node.hasChildMindMap {
                                Button {
                                    guard commitActiveInlineEditIfNeeded() else { return }
                                    searchesEntireStudySet = false
                                    store.enterChildMindMap(ownerNodeID: node.id)
                                } label: {
                                    HStack(spacing: 3) {
                                        MarginMN4Icon(.mindMapChildMapPortal, size: 13, lineWidth: 1.45)
                                        Text(MarginMN4Strings.MindMap.childMindMap)
                                            .font(MarginTokens.Typography.caption)
                                    }
                                    .foregroundStyle(palette.accent.color)
                                }
                                .buttonStyle(.plain)
                                .help("进入子脑图")
                            }

                            Spacer(minLength: MarginTokens.Spacing.xxs)

                            // Selected rows retain their contextual actions after the pointer leaves.
                            HStack(spacing: 6) {
                                    Button {
                                        guard commitActiveInlineEditIfNeeded() else { return }
                                        if searchesEntireStudySet { activateOutlineNodeScope(node, in: store) }
                                        searchesEntireStudySet = false
                                        store.focusedBranchNodeID = (store.focusedBranchNodeID == node.id) ? nil : node.id
                                        store.layoutRefreshTrigger = UUID()
                                    } label: {
                                        MarginMN4Icon(.mindMapFocusTarget, size: 13.5, lineWidth: 1.45)
                                            .foregroundStyle(store.focusedBranchNodeID == node.id ? palette.accent.color : palette.mutedText.color)
                                            .frame(width: 24, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(store.focusedBranchNodeID == node.id ? "退出焦点" : "设为焦点")

                                    Button {
                                        store.focusedNodeID = node.id
                                        createChildUnderSelected()
                                    } label: {
                                        MarginMN4Icon(.mindMapAddChild, size: 13.5, lineWidth: 1.45)
                                            .foregroundStyle(palette.mutedText.color)
                                            .frame(width: 24, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("添加子卡片")

                                    Button {
                                        openCardEditor(for: node.id)
                                    } label: {
                                        MarginMN4Icon(.renamePencil, size: 13.5, lineWidth: 1.45)
                                            .foregroundStyle(store.isCardInspectorOpen && isFocused ? palette.accent.color : palette.mutedText.color)
                                            .frame(width: 24, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("编辑卡片详情")
                            }
                            .padding(.trailing, 4)
                            .opacity(isHovered || isSelected ? 1 : 0)
                            .allowsHitTesting(isHovered || isSelected)
                            .accessibilityHidden(!isHovered && !isSelected)

                            // Understated Borderless Page Number (`p.1` in `10.5pt` monospaced muted gray)
                            if let page = node.pageIndex {
                                OutlinePageLinkButton(
                                    pageNumber: page + 1,
                                    palette: palette
                                ) {
                                    if commitActiveInlineEditIfNeeded() { store.jumpToPDFSource(ofNodeID: node.id) }
                                }
                            }
                        }
                        .frame(minHeight: Self.firstLineSlotHeight)

                        // Expanded rows retain their original excerpt, image, comments and tags.
                        if showDetailsAndComments {
                            if shouldShowPrimaryBody, let primaryBody = displayPrimaryBody {
                                if store.recallMaskEnabled && !ClozeMarkupProjection.contains(primaryBody) {
                                    Text("••• 回忆遮挡中（按 ⇧⌘M 揭示）")
                                        .font(MarginTokens.Typography.caption)
                                        .foregroundStyle(palette.secondaryText.color)
                                        .padding(.horizontal, MarginTokens.Spacing.sm)
                                        .padding(.vertical, 2)
                                        .background(
                                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                .fill(palette.subtleSurface.color)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                                        .strokeBorder(palette.dashedSeparator.color, lineWidth: MarginTokens.Stroke.hairline)
                                                )
                                        )
                                } else {
                                    renderOutlineDigestBody(primaryBody, colorIndex: node.colorIndex)
                                }
                            }

                            if let imgPath = node.imagePath {
                                MindMapAsyncThumbnailView(path: imgPath, placeholderHeight: 108)
                                    .frame(maxHeight: 108)
                                    .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                                    )
                            }

                            // Merged excerpts are separated by a fine solid paper rule.
                            if !mergedExcerpts.isEmpty {
                                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                                    ForEach(mergedExcerpts) { mex in
                                        MN4OutlineContentDivider(color: palette.dashedSeparator.color)
                                        HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                                            let mexSwatch = MarginTokens.swatch(mex.colorIndex)
                                            Circle()
                                                .fill((palette.isDark ? mexSwatch.base : mexSwatch.cardHeader).color)
                                                .frame(width: 5.5, height: 5.5)
                                                .padding(.top, 5.5)

                                            VStack(alignment: .leading, spacing: 3) {
                                                let mText = (mex.ocrText?.isEmpty == false ? mex.ocrText! : mex.effectiveClozeMarkup)
                                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                                if !mText.isEmpty {
                                                    renderOutlineDigestBody(mText, colorIndex: mex.colorIndex)
                                                }
                                                if let mImgPath = mex.imagePath {
                                                    MindMapAsyncThumbnailView(path: mImgPath, placeholderHeight: 84)
                                                        .frame(maxHeight: 84)
                                                        .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
                                                }
                                            }

                                            Spacer(minLength: MarginTokens.Spacing.xxs)

                                            OutlinePageLinkButton(
                                                pageNumber: mex.pageIndex + 1,
                                                palette: palette
                                            ) {
                                                if commitActiveInlineEditIfNeeded() { store.jumpToPDFSource(ofExcerpt: mex) }
                                            }
                                        }
                                    }
                                }
                                .padding(.top, 2)
                            }

                            // Comments and formulas continue in the same paper stream.
                            if !node.comments.isEmpty {
                                MN4OutlineContentDivider(color: palette.dashedSeparator.color)
                                VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                                    ForEach(node.comments) { comment in
                                        outlineCommentPreview(comment: comment, colorIndex: node.colorIndex)
                                    }
                                }
                                .padding(.leading, MarginTokens.Spacing.sm)
                            }

                            // Tags are blue text links on paper, as in the official outline.
                            if !node.tags.isEmpty {
                                OutlineWrapFlowLayout(spacing: MarginTokens.Spacing.sm, lineSpacing: 3) {
                                    ForEach(node.tags, id: \.self) { tag in
                                        let normalized = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
                                        let isFiltered = store.filterCriteria.tags.contains(tag)
                                            || store.filterCriteria.tags.contains(normalized)
                                            || store.filterCriteria.tags.contains("#\(normalized)")
                                        Button {
                                            if isFiltered {
                                                store.filterCriteria.tags.remove(tag)
                                                store.filterCriteria.tags.remove(normalized)
                                                store.filterCriteria.tags.remove("#\(normalized)")
                                            } else {
                                                store.filterCriteria.tags.insert(normalized)
                                                store.filterCriteria.tags.insert("#\(normalized)")
                                            }
                                        } label: {
                                            Text("#\(normalized)")
                                                .font(MarginTokens.Typography.caption)
                                                .foregroundStyle(palette.accent.color)
                                                .underline(isFiltered)
                                        }
                                        .buttonStyle(.plain)
                                        .help(isFiltered ? "取消标签筛选" : "筛选此标签")
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                    }
                }
                .padding(.vertical, showDetailsAndComments ? 4 : 1)
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .background(
                    Rectangle()
                        .fill(
                            rowBackgroundFill(
                                isSelected: isSelected,
                                isHovered: isHovered,
                                dropZone: dropZoneForRow
                            )
                        )
                        .overlay(
                            Rectangle()
                                .strokeBorder(
                                    rowBorderStroke(dropZone: dropZoneForRow),
                                    lineWidth: dropZoneForRow != nil ? MarginTokens.Stroke.card : 0
                                )
                        )
                )
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            updateRowSizeIfNeeded(id: node.id, size: geo.size)
                        }
                        .onChange(of: geo.size) { _, newSize in
                            updateRowSizeIfNeeded(id: node.id, size: newSize)
                        }
                }
            )
            .overlay(alignment: .topTrailing) {
                if dropZoneForRow == .mergeIntoCard {
                    Text(MarginMN4Strings.ExcerptBar.mergeIntoCard)
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.onAccentForeground.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.statusWarning.color)
                        )
                        .padding(MarginTokens.Spacing.xxs)
                        .allowsHitTesting(false)
                } else if dropZoneForRow == .insertAsChild {
                    Text(MarginMN4Strings.MindMap.addChildCard)
                        .font(MarginTokens.Typography.sectionHeader)
                        .foregroundStyle(palette.onAccentForeground.color)
                        .padding(.horizontal, MarginTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.accent.color)
                        )
                        .padding(MarginTokens.Spacing.xxs)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    hoveredRowID = node.id
                } else if hoveredRowID == node.id {
                    hoveredRowID = nil
                }
            }
            .gesture(
                TapGesture(count: 2)
                    .exclusively(before: TapGesture())
                    .onEnded { gesture in
                        guard isOutlineStudyRouteActive(in: store) else { return }
                        switch gesture {
                        case .first(_):
                            let modifiers = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
                            if !isSelectingRows && modifiers.isEmpty {
                                openCardEditor(for: node.id)
                            } else {
                                handleRowSelectionTap(nodeID: node.id, allRows: allRows)
                            }
                        case .second(_):
                            handleRowSelectionTap(nodeID: node.id, allRows: allRows)
                        }
                    },
                including: inlineEditingNodeID == node.id ? .subviews : .all
            )
            .contextMenu {
                outlineContextMenu(for: node)
            }
            .modifier(OutlineRowMovementModifier(
                indentationGesturesEnabled: indentationGesturesEnabled && inlineEditingNodeID == nil,
                canIndent: indentationGesturesEnabled && canIndentNode(node),
                canOutdent: indentationGesturesEnabled && canOutdentNode(node),
                palette: palette,
                makeProvider: {
                    guard isOutlineStudyRouteActive(in: store),
                          node.studySetID == store.activeStudySet?.id,
                          !isProtectedOutlineRoot(node.id),
                          commitActiveInlineEditIfNeeded() else {
                        draggedNodeID = nil
                        return NSItemProvider()
                    }
                    draggedNodeID = node.id
                    let payload = Data(node.id.utf8)
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(
                        forTypeIdentifier: outlineDragIdentifier,
                        visibility: .ownProcess
                    ) { completion in
                        completion(payload, nil)
                        return nil
                    }
                    return provider
                },
                onMove: { translation in
                    handleOutlineIndentationDrag(nodeID: node.id, translation: translation)
                }
            ))
            .onDrop(
                of: [outlineDragIdentifier],
                delegate: OutlineRowDropDelegate(
                    targetNodeID: node.id,
                    rowSize: measuredRowSizes[node.id] ?? CGSize(width: 520, height: 26),
                    contentTypeIdentifier: outlineDragIdentifier,
                    draggedNodeID: $draggedNodeID,
                    activeDropTarget: $activeDropTarget,
                    sortMode: $sortMode,
                    store: store,
                    searchesTitlesOnly: searchesTitlesOnly,
                    searchesEntireStudySet: searchesEntireStudySet
                )
            )

            if dropZoneForRow == .insertAfter {
                dropIndicatorLine(color: palette.accent.color, indent: indentWidth + Self.disclosureSlotWidth)
            } else {
                Rectangle()
                    .fill(palette.divider.opacity(palette.isDark ? 0.75 : 0.65))
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.leading, indentWidth + Self.disclosureSlotWidth + MarginTokens.Spacing.xs * 2)
                    .padding(.trailing, MarginTokens.Spacing.xs)
            }
        }
    }

    // MARK: - Rich vs Plain Typography & Title/Body Deduplication Helpers

    /// Derives a safe outline headline when a card has no explicit title, ensuring truncation
    /// never slices across `{{cN::...}}` cloze delimiters.
    public static func resolvedOutlineHeadline(
        rawTitle: String,
        rawBody: String,
        hasImage: Bool,
        recallMasked: Bool = false
    ) -> String {
        let trimmedTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedBody = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            let firstLine = trimmedBody.components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespaces) ?? trimmedBody
            let displayPlain = recallMasked
                ? ClozeMarkupProjection.masked(firstLine)
                : ClozeMarkupProjection.strip(firstLine)
            if displayPlain.count <= 52 {
                return firstLine
            }
            return String(displayPlain.prefix(50)) + "…"
        }
        return hasImage ? "图片摘录" : "未命名卡片"
    }

    /// Normalizes text for title/body deduplication by stripping cloze delimiters, collapsing
    /// whitespace/newlines, and trimming outer whitespace and punctuation.
    private static func normalizedForDeduplication(_ text: String) -> String {
        let stripped = ClozeMarkupProjection.strip(text)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: trimSet)
    }

    /// Strips punctuation and whitespace for resilient duplicate comparison across full/half-width punctuation.
    private static func comparisonFingerprint(_ text: String) -> String {
        let ignoreSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return String(
            ClozeMarkupProjection.strip(text)
                .unicodeScalars
                .filter { !ignoreSet.contains($0) }
        )
    }

    /// Deduplicates outline body against its title after cloze stripping and normalization.
    /// Returns `nil` when body repeats title with no distinct remainder, or returns only the
    /// non-empty remainder when body starts with title (preserving cloze markup in the remainder).
    public static func deduplicatedOutlineBody(title: String, body: String) -> String? {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return nil }

        let normTitle = normalizedForDeduplication(title)
        let normBody = normalizedForDeduplication(trimmedBody)
        guard !normBody.isEmpty else { return nil }
        guard !normTitle.isEmpty else { return trimmedBody }

        if normBody == normTitle || comparisonFingerprint(title) == comparisonFingerprint(trimmedBody) {
            return nil
        }

        if normBody.hasPrefix(normTitle) {
            if let remainder = stripMatchingTitlePrefix(normTitle: normTitle, from: trimmedBody) {
                return remainder
            }
            // Fallback to stripped remainder if a cloze token straddled the title boundary
            let strippedBody = ClozeMarkupProjection.strip(trimmedBody)
            if let remainder = stripMatchingTitlePrefix(normTitle: normTitle, from: strippedBody) {
                return remainder
            }
            return nil
        }

        return trimmedBody
    }

    private static func stripMatchingTitlePrefix(normTitle: String, from rawBody: String) -> String? {
        let nsBody = rawBody as NSString
        let tokens = ClozeMarkupProjection.tokens(in: rawBody)

        // Build a mapping from each UTF-16 unit of the cloze-stripped string back to its
        // end UTF-16 offset in `rawBody` (stepping past closing `}}` when a token finishes).
        struct MappedChar {
            let char: Character
            let rawStartUTF16: Int
            let rawEndUTF16: Int
            let tokenRange: NSRange?
        }

        var mapped: [MappedChar] = []
        var cursor = 0
        func appendPlainSegment(_ segment: String, rawOrigin: Int, tokenRange: NSRange?) {
            var localUTF16 = 0
            for ch in segment {
                let len = ch.utf16.count
                mapped.append(MappedChar(
                    char: ch,
                    rawStartUTF16: rawOrigin + localUTF16,
                    rawEndUTF16: rawOrigin + localUTF16 + len,
                    tokenRange: tokenRange
                ))
                localUTF16 += len
            }
        }

        for token in tokens {
            if token.range.location > cursor {
                let prefix = nsBody.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
                appendPlainSegment(prefix, rawOrigin: cursor, tokenRange: nil)
            }
            let answerStart = token.range.location
            appendPlainSegment(token.answer, rawOrigin: answerStart, tokenRange: token.range)
            cursor = NSMaxRange(token.range)
        }
        if cursor < nsBody.length {
            let tail = nsBody.substring(from: cursor)
            appendPlainSegment(tail, rawOrigin: cursor, tokenRange: nil)
        }

        let trimScalars = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        func isTrimChar(_ ch: Character) -> Bool {
            ch.unicodeScalars.allSatisfy { trimScalars.contains($0) }
        }
        func isWhitespace(_ ch: Character) -> Bool {
            ch.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
        }

        var idx = 0
        while idx < mapped.count && isTrimChar(mapped[idx].char) {
            idx += 1
        }

        let targetChars = Array(normTitle)
        var tIdx = 0
        var lastMatchedIndex: Int? = nil

        while tIdx < targetChars.count && idx < mapped.count {
            let target = targetChars[tIdx]
            if target == " " {
                guard isWhitespace(mapped[idx].char) else { return nil }
                while idx < mapped.count && isWhitespace(mapped[idx].char) {
                    lastMatchedIndex = idx
                    idx += 1
                }
                tIdx += 1
            } else {
                guard mapped[idx].char == target else { return nil }
                lastMatchedIndex = idx
                idx += 1
                tIdx += 1
            }
        }

        guard tIdx == targetChars.count, let matchedEnd = lastMatchedIndex else {
            return nil
        }

        // If the match ended strictly inside a cloze token (before the token's last char),
        // avoid slicing mid-token by signaling fallback to the stripped body.
        if let tokRange = mapped[matchedEnd].tokenRange {
            if idx < mapped.count, mapped[idx].tokenRange == tokRange {
                return nil
            }
        }

        let cutUTF16: Int = {
            if let tokRange = mapped[matchedEnd].tokenRange {
                return NSMaxRange(tokRange)
            }
            return mapped[matchedEnd].rawEndUTF16
        }()

        guard cutUTF16 < nsBody.length else { return nil }
        let rawRemainder = nsBody.substring(from: cutUTF16)

        // Trim leading whitespace/newlines and separator punctuation (`:`, `：`, `—`, `-`, `.`, `。`, etc.)
        let leadingSeparatorSet = CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: ":：-—–·|.,。，;；!！?？")
        )
        var startIdx = rawRemainder.startIndex
        while startIdx < rawRemainder.endIndex {
            let ch = rawRemainder[startIdx]
            if ch.unicodeScalars.allSatisfy({ leadingSeparatorSet.contains($0) }) {
                startIdx = rawRemainder.index(after: startIdx)
            } else {
                break
            }
        }
        let cleaned = String(rawRemainder[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedForDeduplication(cleaned).isEmpty else { return nil }
        return cleaned
    }

    private func requiresRichMathOrClozeParser(_ text: String) -> Bool {
        !activeSearchHighlight.isEmpty
            || text.contains("$")
            || ClozeMarkupProjection.contains(text)
            || text.contains("`")
            || text.contains("**")
    }

    @ViewBuilder
    private func renderOutlineHeadline(_ text: String, colorIndex: Int) -> some View {
        if requiresRichMathOrClozeParser(text) {
            MixedMathMarkdownView(
                source: text,
                palette: palette,
                fontSize: 13.5,
                accentColorIndex: colorIndex,
                recallMasked: store.recallMaskEnabled,
                highlightQuery: activeSearchHighlight
            )
        } else {
            Text(text)
                .font(MarginTokens.Typography.outlineTitle)
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(showDetailsAndComments ? 2 : 1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func renderOutlineDigestBody(_ text: String, colorIndex: Int) -> some View {
        if requiresRichMathOrClozeParser(text) {
            MixedMathMarkdownView(
                source: text,
                palette: palette,
                fontSize: 12.5,
                accentColorIndex: colorIndex,
                recallMasked: store.recallMaskEnabled,
                highlightQuery: activeSearchHighlight
            )
            .opacity(0.86)
        } else {
            Text(text)
                .font(MarginTokens.Typography.outlineBody)
                .foregroundStyle(palette.secondaryText.color)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func outlineCommentPreview(comment: CommentBlock, colorIndex: Int) -> some View {
        switch comment.kind {
        case .latex:
            NativeMathView(
                latex: comment.content,
                fontSize: MarginTokens.FontSize.shelfItemTitle,
                textRGBA: palette.secondaryText,
                displayMode: false,
                recallMasked: store.recallMaskEnabled
            )
            .padding(.vertical, 1)

        case .markdown, .plainText:
            let cleaned = MixedMathMarkdownView.cleanMN4RichHTMLIfNeeded(comment.content)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                if requiresRichMathOrClozeParser(cleaned) {
                    MixedMathMarkdownView(
                        source: cleaned,
                        palette: palette,
                        fontSize: MarginTokens.FontSize.subbarTitle,
                        accentColorIndex: colorIndex,
                        recallMasked: store.recallMaskEnabled,
                        highlightQuery: activeSearchHighlight
                    )
                    .opacity(0.76)
                } else {
                    Text(cleaned)
                        .font(.system(size: MarginTokens.FontSize.subbarTitle, weight: .regular))
                        .foregroundStyle(palette.mutedText.color)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

        case .image, .drawing:
            if let path = comment.imagePath {
                MindMapAsyncThumbnailView(path: path, placeholderHeight: 80)
                    .frame(maxHeight: 80)
                    .clipShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
            }
        }
    }

    private func rowBackgroundFill(
        isSelected: Bool,
        isHovered: Bool,
        dropZone: M4OutlineDropZone?
    ) -> Color {
        if dropZone == .mergeIntoCard {
            return palette.statusWarning.withOpacity(palette.isDark ? 0.18 : 0.12).color
        }
        if dropZone == .insertAsChild {
            return palette.selectionFill.color
        }
        if isSelected {
            return palette.primaryText.opacity(palette.isDark ? 0.12 : 0.075)
        }
        if isHovered {
            return palette.hoverFill.opacity(0.62)
        }
        return Color.clear
    }

    private func rowBorderStroke(dropZone: M4OutlineDropZone?) -> Color {
        if dropZone == .mergeIntoCard {
            return palette.statusWarning.color
        }
        if dropZone == .insertAsChild {
            return palette.accent.color
        }
        return Color.clear
    }

    private func dropIndicatorLine(color: Color, indent: CGFloat) -> some View {
        HStack(spacing: 0) {
            Spacer().frame(width: indent)
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Rectangle().fill(color).frame(height: 1.5)
        }
        .frame(height: 6)
    }

    private func openCardEditor(for nodeID: String) {
        guard isOutlineStudyRouteActive(in: store),
              let node = store.nodes.first(where: { $0.id == nodeID && $0.studySetID == store.activeStudySet?.id }) else { return }
        guard commitActiveInlineEditIfNeeded() else { return }
        activateOutlineNodeScope(node, in: store)
        isOutlineSearchFocused = false
        store.focusedNodeID = nodeID
        store.selectedNodeIDs = [nodeID]
        store.editingNodeID = nodeID
        store.isCardInspectorOpen = true
    }

    private func resignExternalTextResponderIfNeeded() {
        guard inlineEditingNodeID == nil else { return }
        guard let window = NSApp.keyWindow else { return }
        if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
            window.makeFirstResponder(nil)
        }
    }

    /// Real-time 3-way synchronization: Selecting an Outline row highlights the MindMap node AND scrolls/pulses
    /// the Document Reader when a document pane is visible (without kicking `.outlineOnly` out of Outline mode).
    private func syncReaderAndCanvasSelection(for nodeID: String) {
        guard isOutlineStudyRouteActive(in: store) else { return }
        if searchesEntireStudySet, let node = store.nodes.first(where: { $0.id == nodeID }) {
            activateOutlineNodeScope(node, in: store)
        }
        store.mindMapCenterTrigger = UUID()
        store.syncReaderToNodeSourceGently(nodeID)
    }

    private func handleRowSelectionTap(nodeID: String, allRows: [FlattenedOutlineRow]) {
        guard isOutlineStudyRouteActive(in: store),
              let node = store.nodes.first(where: {
                  $0.id == nodeID && $0.studySetID == store.activeStudySet?.id
              }),
              commitActiveInlineEditIfNeeded() else { return }
        if searchesEntireStudySet { activateOutlineNodeScope(node, in: store) }
        isOutlineSearchFocused = false
        resignExternalTextResponderIfNeeded()
        let flags = NSEvent.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.shift),
           let anchorID = selectionAnchorID ?? store.focusedNodeID,
           let anchorIndex = allRows.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = allRows.firstIndex(where: { $0.id == nodeID }) {
            selectionAnchorID = anchorID
            let range = Set(allRows[min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)].map(\.id))
            store.selectedNodeIDs = flags.contains(.command) ? store.selectedNodeIDs.union(range) : range
            store.focusedNodeID = nodeID
        } else if isSelectingRows || flags.contains(.command) {
            var next = store.selectedNodeIDs.intersection(Set(allRows.map(\.id)))
            if next.isEmpty, let currentFocus = store.focusedNodeID,
               allRows.contains(where: { $0.id == currentFocus }) {
                next.insert(currentFocus)
            }
            if next.contains(nodeID) {
                next.remove(nodeID)
                store.selectedNodeIDs = next
                if store.focusedNodeID == nodeID {
                    store.focusedNodeID = allRows.first(where: { next.contains($0.id) })?.id
                }
            } else {
                next.insert(nodeID)
                store.selectedNodeIDs = next
                store.focusedNodeID = nodeID
            }
            selectionAnchorID = store.focusedNodeID
        } else {
            store.focusedNodeID = nodeID
            store.selectedNodeIDs = [nodeID]
            selectionAnchorID = nodeID
            syncReaderAndCanvasSelection(for: nodeID)
        }
        if store.isCardInspectorOpen { store.editingNodeID = store.focusedNodeID }
    }

    @ViewBuilder
    private func outlineContextMenu(for node: MindMapNode) -> some View {
        Button("编辑卡片详情…") {
            openCardEditor(for: node.id)
        }
        Button("编辑标题") {
            beginInlineEdit(node: node)
        }
        if node.documentID != nil || node.pageIndex != nil {
            Button("定位原文位置 (⌘L)") {
                if commitActiveInlineEditIfNeeded() { store.jumpToPDFSource(ofNodeID: node.id) }
            }
        }
        Button("在脑图中定位") {
            guard commitActiveInlineEditIfNeeded() else { return }
            store.jumpToMindMapNode(node.id)
        }
        Divider()
        Button("新建同级卡片 (Return)") {
            store.focusedNodeID = node.id
            createSiblingBelowSelected()
        }
        Button("成为子卡片 / 新建子卡片 (⌘Return)") {
            store.focusedNodeID = node.id
            createChildUnderSelected()
        }
        Button("增加缩进 (Tab)") {
            indentNode(node.id)
        }
        .disabled(!canIndentNode(node))
        Button("减少缩进 (⇧Tab)") {
            outdentNode(node.id)
        }
        .disabled(!canOutdentNode(node))
        Divider()
        Button(store.focusedBranchNodeID == node.id ? "退出焦点" : "设为焦点") {
            guard commitActiveInlineEditIfNeeded() else { return }
            if searchesEntireStudySet { activateOutlineNodeScope(node, in: store) }
            searchesEntireStudySet = false
            store.focusedBranchNodeID = (store.focusedBranchNodeID == node.id) ? nil : node.id
            store.layoutRefreshTrigger = UUID()
        }
        Button(node.hasChildMindMap ? "进入子脑图" : "转化为子脑图") {
            guard commitActiveInlineEditIfNeeded() else { return }
            searchesEntireStudySet = false
            store.enterChildMindMap(ownerNodeID: node.id)
        }
        Button("添加到复习卡片组") {
            store.selectedNodeIDs = [node.id]
            batchAddSelectedToReview()
        }
        Divider()
        Button("修改卡片颜色…") {
            guard commitActiveInlineEditIfNeeded() else { return }
            store.focusedNodeID = node.id
            store.selectedNodeIDs = [node.id]
            showBatchColorPopover = true
        }
        Divider()
        Button("删除卡片", role: .destructive) {
            store.focusedNodeID = node.id
            store.selectedNodeIDs = [node.id]
            deleteSelectedOutlineNodes(in: flattenedRows)
        }
    }

    private var emptyOutlineState: some View {
        VStack(spacing: MarginTokens.Spacing.md) {
            MarginMN4Icon(
                store.filterCriteria.isActive ? .search : .outlineHierarchy,
                size: 32,
                lineWidth: 1.38
            )
            .foregroundStyle(palette.mutedText.withOpacity(0.55).color)

            Text(store.filterCriteria.isActive ? "没有符合筛选条件的卡片" : "暂无大纲卡片")
                .font(MarginTokens.Typography.emptyStateTitle)
                .foregroundStyle(palette.secondaryText.color)

            Text(store.filterCriteria.isActive ? "可调整搜索关键词或重置筛选条件" : "在阅读区划词摘录，或直接在大纲中创建结构化卡片")
                .font(MarginTokens.Typography.outlineBody)
                .foregroundStyle(palette.mutedText.color)

            if store.filterCriteria.isActive {
                Button {
                    store.filterCriteria = MindMapFilterCriteria()
                } label: {
                    Text("清除筛选条件")
                        .font(MarginTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    guard commitActiveInlineEditIfNeeded() else { return }
                    store.recordUndoSnapshot("新建卡片")
                    if let created = store.createNode(title: store.activeStudySet?.title ?? "新建卡片") {
                        beginInlineEdit(node: created)
                    }
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        MarginMN4Icon(.plus, size: 12, lineWidth: 1.45)
                        Text("新建卡片")
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                    }
                    .foregroundStyle(palette.accent.color)
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.selectionFill.color)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Keyboard & Structural Editing Actions

    private func beginInlineEdit(node: MindMapNode) {
        guard isOutlineStudyRouteActive(in: store),
              commitActiveInlineEditIfNeeded() else { return }
        guard let current = store.nodes.first(where: { $0.id == node.id && $0.studySetID == store.activeStudySet?.id }) else { return }
        let targetID = current.id
        if searchesEntireStudySet { activateOutlineNodeScope(current, in: store) }
        selectionAnchorID = targetID
        store.focusedNodeID = targetID
        store.selectedNodeIDs = [targetID]
        let isCurrentlyVisible = flattenedRows.contains(where: { $0.id == targetID })
        guard isCurrentlyVisible else {
            inlineEditingNodeID = nil
            focusedInlineNodeID = nil
            return
        }
        inlineEditingNodeID = targetID
        inlineTitleBuffer = current.title
        DispatchQueue.main.async {
            if inlineEditingNodeID == targetID {
                focusedInlineNodeID = targetID
            }
        }
    }

    @discardableResult
    private func commitInlineTitle(for node: MindMapNode) -> Bool {
        guard inlineEditingNodeID == node.id else { return true }
        // The outgoing-study notification runs before the store changes route.
        // Later callbacks must not save into a different or retained review owner.
        guard isOutlineStudyRouteActive(in: store) else { return false }
        guard let current = store.nodes.first(where: {
            $0.id == node.id && $0.studySetID == store.activeStudySet?.id
        }) else {
            OutlineFailedTitleDrafts.remove(nodeID: node.id, in: store)
            inlineEditingNodeID = nil
            inlineTitleBuffer = ""
            focusedInlineNodeID = nil
            return true
        }
        if inlineTitleBuffer != current.title {
            guard let studySet = store.activeStudySet,
                  let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "编辑卡片标题") else {
                return false
            }
            do {
                // An outline title is card metadata. Editing or splitting it must
                // never rewrite the source excerpt, its cloze ranges, or the body.
                try store.database.inTransaction {
                    guard let owner = store.database.getStudySet(id: studySet.id), !owner.isTrashed,
                          var updated = store.database.getNode(id: current.id),
                          updated.studySetID == studySet.id else {
                        throw outlineStructureError("卡片或学习集已更改，标题未保存")
                    }
                    updated.title = inlineTitleBuffer
                    updated.updatedAt = Date()
                    try store.database.upsertNode(updated)
                }
                MarginUndoManager.shared.pushSnapshot(undoSnapshot)
                store.reloadActiveStudySetContents(for: studySet)
            } catch {
                OutlineFailedTitleDrafts.retain(title: inlineTitleBuffer, for: current, in: store)
                store.focusedNodeID = current.id
                store.selectedNodeIDs = [current.id]
                refocusInlineTitle(nodeID: current.id)
                store.showToast("保存卡片标题失败：\(error.localizedDescription)")
                return false
            }
        }
        OutlineFailedTitleDrafts.remove(nodeID: current.id, in: store)
        inlineEditingNodeID = nil
        inlineTitleBuffer = ""
        focusedInlineNodeID = nil
        return true
    }

    @discardableResult
    private func commitActiveInlineEditIfNeeded() -> Bool {
        guard let editingID = inlineEditingNodeID else { return true }
        guard isOutlineStudyRouteActive(in: store) else { return false }
        guard let node = store.nodes.first(where: { $0.id == editingID }) else {
            OutlineFailedTitleDrafts.remove(nodeID: editingID, in: store)
            inlineEditingNodeID = nil
            inlineTitleBuffer = ""
            focusedInlineNodeID = nil
            return true
        }
        return commitInlineTitle(for: node)
    }

    private func refocusInlineTitle(nodeID: String) {
        isOutlineSearchFocused = false
        focusedInlineNodeID = nodeID
        DispatchQueue.main.async {
            guard isOutlineStudyRouteActive(in: store),
                  inlineEditingNodeID == nodeID else { return }
            focusedInlineNodeID = nodeID
        }
    }

    private func restoreFailedInlineTitleIfNeeded() {
        guard isOutlineStudyRouteActive(in: store), inlineEditingNodeID == nil,
              let draft = OutlineFailedTitleDrafts.restorable(
                visibleIDs: Set(flattenedRows.map(\.id)), in: store
              ) else { return }
        inlineEditingNodeID = draft.nodeID
        inlineTitleBuffer = draft.title
        store.focusedNodeID = draft.nodeID
        store.selectedNodeIDs = [draft.nodeID]
        refocusInlineTitle(nodeID: draft.nodeID)
    }

    private func indentSelectedNode() {
        guard let id = store.focusedNodeID else { return }
        indentNode(id)
    }

    private func indentNode(_ id: String) {
        let wasEditing = inlineEditingNodeID == id
        guard !isProtectedOutlineRoot(id),
              let cur = store.nodes.first(where: { $0.id == id }) else { return }
        let siblings = orderedOutlineSiblings(of: cur, in: store)
        guard let idx = siblings.firstIndex(where: { $0.id == id }), idx > 0,
              commitActiveInlineEditIfNeeded() else { return }
        if searchesEntireStudySet { activateOutlineNodeScope(cur, in: store) }
        store.recordUndoSnapshot("大纲缩进降级")
        sortMode = .manualOrder
        var prev = siblings[idx - 1]
        if prev.isCollapsed {
            prev.isCollapsed = false
            store.updateNode(prev)
        }
        store.reparentNode(nodeID: id, newParentID: prev.id)
        if !searchesEntireStudySet && prev.hasChildMindMap && store.activeChildMindMapOwnerID != prev.id {
            store.focusedNodeID = prev.id
            store.selectedNodeIDs = [prev.id]
        } else if wasEditing, let current = store.nodes.first(where: { $0.id == id }) {
            beginInlineEdit(node: current)
        }
    }

    private func outdentSelectedNode() {
        guard let id = store.focusedNodeID else { return }
        outdentNode(id)
    }

    private func outdentNode(_ id: String) {
        let wasEditing = inlineEditingNodeID == id
        guard !isProtectedOutlineRoot(id),
              let cur = store.nodes.first(where: { $0.id == id }),
              let parentID = cur.parentID,
              !isProtectedOutlineRoot(parentID),
              let parent = store.nodes.first(where: { $0.id == parentID }),
              commitActiveInlineEditIfNeeded() else { return }
        if searchesEntireStudySet { activateOutlineNodeScope(parent, in: store) }
        store.recordUndoSnapshot("大纲提升层级")
        sortMode = .manualOrder
        let insertIdx = outlineSiblingIndex(of: parent.id, parentID: parent.parentID, in: store).map { $0 + 1 }
        store.reparentNode(nodeID: id, newParentID: parent.parentID, insertIndex: insertIdx)
        if wasEditing, let current = store.nodes.first(where: { $0.id == id }) {
            beginInlineEdit(node: current)
        }
    }

    private func reorderFocusedSibling(delta: Int) {
        let editingID = inlineEditingNodeID
        guard sortMode == .manualOrder,
              let id = store.focusedNodeID,
              !isProtectedOutlineRoot(id),
              let cur = store.nodes.first(where: { $0.id == id }) else { return }
        let siblings = orderedOutlineSiblings(of: cur, in: store)
        guard let idx = siblings.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = idx + delta
        guard targetIdx >= 0 && targetIdx < siblings.count,
              commitActiveInlineEditIfNeeded() else { return }
        if searchesEntireStudySet { activateOutlineNodeScope(cur, in: store) }
        store.recordUndoSnapshot("调整大纲顺序")
        let insertSlot = delta < 0 ? targetIdx : (targetIdx + 1)
        store.reparentNode(nodeID: id, newParentID: cur.parentID, insertIndex: insertSlot)
        if editingID == id, let current = store.nodes.first(where: { $0.id == id }) {
            beginInlineEdit(node: current)
        }
    }

    private func handleOutlineIndentationDrag(nodeID: String, translation: CGSize) {
        guard indentationGesturesEnabled,
              isOutlineStudyRouteActive(in: store),
              let node = store.nodes.first(where: {
                  $0.id == nodeID && $0.studySetID == store.activeStudySet?.id
              }),
              !isProtectedOutlineRoot(nodeID),
              commitActiveInlineEditIfNeeded() else { return }
        if abs(translation.width) >= max(22, abs(translation.height) * 1.3) {
            if translation.width > 0 && canIndentNode(node) {
                indentNode(nodeID)
            } else if translation.width < 0 && canOutdentNode(node) {
                outdentNode(nodeID)
            } else {
                return
            }
            store.focusedNodeID = nodeID
            store.selectedNodeIDs = [nodeID]
            selectionAnchorID = nodeID
            if store.isCardInspectorOpen { store.editingNodeID = nodeID }
            return
        }
        guard abs(translation.height) >= max(14, abs(translation.width) * 1.2) else { return }

        // Resolve the release against measured visible row centers. Descendant
        // rows occupy space but cannot become a sibling reorder destination.
        let rows = flattenedRows
        var centers: [(nodeID: String, y: CGFloat)] = []
        var cursor: CGFloat = 0
        for row in rows {
            let height = max(24, measuredRowSizes[row.id]?.height ?? 26) + MarginTokens.Stroke.hairline
            if row.node.parentID == node.parentID,
               row.node.childMindMapOwnerID == node.childMindMapOwnerID {
                centers.append((row.id, cursor + height * 0.5))
            }
            cursor += height
        }
        guard let sourceCenter = centers.first(where: { $0.nodeID == nodeID })?.y else { return }
        let releaseY = sourceCenter + translation.height
        guard let destination = centers.min(by: { abs($0.y - releaseY) < abs($1.y - releaseY) }),
              destination.nodeID != nodeID else { return }
        let siblings = orderedOutlineSiblings(of: node, in: store)
        guard let targetIndex = siblings.firstIndex(where: { $0.id == destination.nodeID }) else { return }

        if searchesEntireStudySet { activateOutlineNodeScope(node, in: store) }
        store.recordUndoSnapshot("调整大纲顺序")
        let insertionSlot = translation.height > 0 ? targetIndex + 1 : targetIndex
        store.reparentNode(nodeID: nodeID, newParentID: node.parentID, insertIndex: insertionSlot)
        sortMode = .manualOrder
        store.focusedNodeID = nodeID
        store.selectedNodeIDs = [nodeID]
        selectionAnchorID = nodeID
        if store.isCardInspectorOpen { store.editingNodeID = nodeID }
    }

    // MARK: - Native outline text splitting and backward joining

    private func splitInlineTitle(text: String, selection: NSRange) {
        guard isOutlineStudyRouteActive(in: store),
              let editingID = inlineEditingNodeID,
              focusedInlineNodeID == editingID,
              let selectedRange = Range(selection, in: text),
              let studySet = store.activeStudySet else { return }
        let prefix = String(text[..<selectedRange.lowerBound])
        let suffix = String(text[selectedRange.upperBound...])
        inlineTitleBuffer = text
        // Save the complete draft first, so undoing the structural edit restores
        // the user's latest text rather than the title from before typing began.
        guard commitActiveInlineEditIfNeeded(),
              let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "拆分大纲卡片") else { return }
        let isScopeRoot = isProtectedOutlineRoot(editingID)

        do {
            let created = try store.database.inTransaction { () throws -> MindMapNode in
                guard let current = store.database.getNode(id: editingID),
                      current.studySetID == studySet.id,
                      current.title == text else {
                    throw outlineStructureError("卡片内容已更改，请重新编辑")
                }
                let parentID = isScopeRoot ? current.id : current.parentID
                let ownerID = isScopeRoot && current.hasChildMindMap ? current.id : current.childMindMapOwnerID
                let siblings = store.database.listNodes(studySetID: studySet.id)
                    .filter { $0.parentID == parentID && $0.childMindMapOwnerID == ownerID }
                    .sorted {
                        if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                        if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                        return $0.id < $1.id
                    }
                let insertionIndex: Int
                if isScopeRoot {
                    insertionIndex = 0
                } else {
                    guard let index = siblings.firstIndex(where: { $0.id == current.id }) else {
                        throw outlineStructureError("无法确定当前卡片的大纲位置")
                    }
                    insertionIndex = index + 1
                }

                var updated = current
                updated.title = prefix
                updated.updatedAt = Date()
                if isScopeRoot { updated.isCollapsed = false }
                // Keep the original body and complete source excerpt on this card.
                try store.database.upsertNode(updated)
                let newNode = MindMapNode(
                    studySetID: studySet.id,
                    parentID: parentID,
                    childMindMapOwnerID: ownerID,
                    title: suffix,
                    documentID: current.documentID,
                    pageIndex: current.pageIndex,
                    highlightRect: current.highlightRect,
                    tags: current.tags,
                    colorIndex: current.colorIndex,
                    x: current.x,
                    y: current.y + current.height + 20,
                    width: current.width,
                    sortOrder: insertionIndex
                )
                var ordered = siblings
                ordered.insert(newNode, at: insertionIndex)
                for (index, candidate) in ordered.enumerated() {
                    // Re-read after the title update; the sibling array still
                    // contains the unsplit version of the original card.
                    var row = candidate.id == newNode.id
                        ? newNode : (store.database.getNode(id: candidate.id) ?? candidate)
                    row.sortOrder = index
                    row.updatedAt = Date()
                    try store.database.upsertNode(row)
                }
                return store.database.getNode(id: newNode.id) ?? newNode
            }
            MarginUndoManager.shared.pushSnapshot(undoSnapshot)
            store.reloadActiveStudySetContents(for: studySet)
            store.filterCriteria = MindMapFilterCriteria()
            sortMode = .manualOrder
            if isScopeRoot, created.childMindMapOwnerID == editingID,
               store.activeChildMindMapOwnerID != editingID {
                store.activeChildMindMapOwnerID = editingID
                store.focusedBranchNodeID = nil
            }
            store.layoutRefreshTrigger = UUID()
            resumeInlineTitle(created, insertionLocation: 0)
        } catch {
            store.reloadActiveStudySetContents(for: studySet)
            if let current = store.nodes.first(where: { $0.id == editingID }) {
                resumeInlineTitle(current, insertionLocation: selection.location)
            }
            store.showToast("拆分卡片失败，原文已保留：\(error.localizedDescription)")
        }
    }

    private func mergeInlineTitleBackward(text: String) {
        guard isOutlineStudyRouteActive(in: store),
              let editingID = inlineEditingNodeID,
              focusedInlineNodeID == editingID,
              !isProtectedOutlineRoot(editingID),
              let studySet = store.activeStudySet else { return }
        let rows = flattenedRows
        guard let index = rows.firstIndex(where: { $0.id == editingID }), index > 0 else { return }
        let targetID = rows[index - 1].id
        guard !AdvancedMindMapLayoutEngine.isDescendant(targetID, of: editingID, in: store.nodes) else { return }
        inlineTitleBuffer = text
        guard commitActiveInlineEditIfNeeded(),
              let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "合并大纲文本") else { return }
        let previousOwnerID = store.activeChildMindMapOwnerID
        let previousBranchID = store.focusedBranchNodeID
        var insertionLocation = 0

        do {
            let mergedNode = try store.database.inTransaction { () throws -> MindMapNode in
                guard let source = store.database.getNode(id: editingID),
                      let target = store.database.getNode(id: targetID),
                      source.studySetID == studySet.id, target.studySetID == studySet.id,
                      source.title == text,
                      source.childMindMapOwnerID == target.childMindMapOwnerID
                        || target.id == source.childMindMapOwnerID else {
                    throw outlineStructureError("相邻卡片已改变，无法在当前脑图范围内合并")
                }
                let nodesBefore = store.database.listNodes(studySetID: studySet.id)
                let linksBefore = store.database.listCrossLinks(studySetID: studySet.id)
                let framesBefore = store.database.listFrames(studySetID: studySet.id)
                let cardsBefore = store.database.listFlashcards(studySetID: studySet.id)
                let excerptsBefore = store.database.listExcerpts(studySetID: studySet.id)
                insertionLocation = (target.title as NSString).length
                store.nodes = nodesBefore
                // Reuse the existing subtree and nested child-map transfer rules.
                // The outer transaction also covers the joined text and references.
                store.mergeNodes(sourceIDs: [source.id], intoTargetID: target.id)
                guard store.database.getNode(id: source.id) == nil,
                      var merged = store.database.getNode(id: target.id) else {
                    throw outlineStructureError("未能完整合并卡片")
                }

                // Generic card merging preserves a title-only source as a comment;
                // outline joining incorporates that same text into the title.
                if source.bodyText.isEmpty, !source.title.isEmpty, source.title != target.title,
                   merged.comments.indices.contains(target.comments.count) {
                    let comment = merged.comments[target.comments.count]
                    if comment.kind == .plainText && comment.content == source.title {
                        merged.comments.remove(at: target.comments.count)
                    }
                }
                if let imagePath = source.imagePath, let targetImagePath = target.imagePath,
                   imagePath != targetImagePath {
                    merged.comments.append(CommentBlock(kind: .plainText, imagePath: imagePath))
                }
                if merged.documentID == nil {
                    merged.documentID = source.documentID
                    merged.pageIndex = source.pageIndex
                    merged.highlightRect = source.highlightRect
                }
                for var excerpt in excerptsBefore where excerpt.linkedNodeID == source.id {
                    excerpt.linkedNodeID = target.id
                    try store.database.upsertExcerpt(excerpt)
                    if excerpt.id != merged.excerptID && !merged.mergedExcerptIDs.contains(excerpt.id) {
                        merged.mergedExcerptIDs.append(excerpt.id)
                    }
                }
                for id in source.linkedNodeIDs where id != source.id && id != target.id {
                    if !merged.linkedNodeIDs.contains(id) { merged.linkedNodeIDs.append(id) }
                }
                try store.database.upsertNode(merged)

                for original in nodesBefore
                where original.id != source.id && original.id != target.id && original.linkedNodeIDs.contains(source.id) {
                    if var peer = store.database.getNode(id: original.id), !peer.linkedNodeIDs.contains(target.id) {
                        peer.linkedNodeIDs.append(target.id)
                        try store.database.upsertNode(peer)
                    }
                }
                for var link in linksBefore where link.sourceNodeID == source.id || link.targetNodeID == source.id {
                    if link.sourceNodeID == source.id { link.sourceNodeID = target.id }
                    if link.targetNodeID == source.id { link.targetNodeID = target.id }
                    if link.sourceNodeID != link.targetNodeID {
                        try store.database.upsertCrossLink(link)
                    } else if !link.label.isEmpty {
                        merged.comments.append(CommentBlock(kind: .plainText, content: link.label))
                    }
                }
                for var frame in framesBefore
                where frame.nodeIDs.contains(source.id) || frame.childMindMapOwnerID == source.id {
                    var seen = Set<String>()
                    frame.nodeIDs = frame.nodeIDs.compactMap { id in
                        let replacement = id == source.id ? target.id : id
                        return seen.insert(replacement).inserted ? replacement : nil
                    }
                    if frame.childMindMapOwnerID == source.id {
                        frame.childMindMapOwnerID = merged.hasChildMindMap ? merged.id : merged.childMindMapOwnerID
                    }
                    try store.database.upsertFrame(frame)
                }
                for var card in cardsBefore where card.sourceNodeID == source.id {
                    card.sourceNodeID = target.id
                    try store.database.upsertFlashcard(card)
                }
                // Cross-link restoration may have added reciprocal node links.
                if let refreshed = store.database.getNode(id: target.id) {
                    merged.linkedNodeIDs = refreshed.linkedNodeIDs
                }
                merged.title = target.title + text
                merged.updatedAt = Date()
                // Joining titles changes card metadata, never source text or cloze geometry.
                try store.database.upsertNode(merged)
                let finalNodes = store.database.listNodes(studySetID: studySet.id)
                let finalNodeIDs = Set(finalNodes.map(\.id))
                let survivingIDs = Set(nodesBefore.filter { $0.id != source.id }.map(\.id))
                let finalLinks = store.database.listCrossLinks(studySetID: studySet.id)
                let finalFrames = store.database.listFrames(studySetID: studySet.id)
                let finalCards = store.database.listFlashcards(studySetID: studySet.id)
                let finalExcerpts = store.database.listExcerpts(studySetID: studySet.id)
                let finalExcerptByID = Dictionary(finalExcerpts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                guard let saved = store.database.getNode(id: target.id),
                      saved.title == target.title + text,
                      !finalNodeIDs.contains(source.id), survivingIDs.isSubset(of: finalNodeIDs),
                      !finalNodes.contains(where: {
                          $0.parentID == source.id || $0.childMindMapOwnerID == source.id || $0.linkedNodeIDs.contains(source.id)
                      }),
                      !finalLinks.contains(where: { $0.sourceNodeID == source.id || $0.targetNodeID == source.id }),
                      !finalFrames.contains(where: { $0.nodeIDs.contains(source.id) || $0.childMindMapOwnerID == source.id }),
                      !finalCards.contains(where: { $0.sourceNodeID == source.id }),
                      !finalExcerpts.contains(where: { $0.linkedNodeID == source.id }),
                      cardsBefore.filter({ $0.sourceNodeID == source.id }).allSatisfy({ original in
                          finalCards.contains { $0.id == original.id && $0.sourceNodeID == target.id }
                      }),
                      excerptsBefore.allSatisfy({ original in
                          var expected = original
                          if expected.linkedNodeID == source.id { expected.linkedNodeID = target.id }
                          return finalExcerptByID[original.id] == expected
                      }) else {
                    throw outlineStructureError("合并后的卡片关联不完整，已撤回本次合并")
                }
                return saved
            }
            MarginUndoManager.shared.pushSnapshot(undoSnapshot)
            store.reloadActiveStudySetContents(for: studySet)
            store.filterCriteria = MindMapFilterCriteria()
            sortMode = .manualOrder
            store.layoutRefreshTrigger = UUID()
            resumeInlineTitle(mergedNode, insertionLocation: insertionLocation)
        } catch {
            store.reloadActiveStudySetContents(for: studySet)
            store.activeChildMindMapOwnerID = previousOwnerID
            store.focusedBranchNodeID = previousBranchID
            if let current = store.nodes.first(where: { $0.id == editingID }) {
                resumeInlineTitle(current, insertionLocation: 0)
            }
            store.showToast("合并卡片失败，原文已保留：\(error.localizedDescription)")
        }
    }

    private func resumeInlineTitle(_ node: MindMapNode, insertionLocation: Int) {
        let editingWindow = NSApp.keyWindow
        beginInlineEdit(node: node)
        guard let editingWindow else { return }
        let targetID = node.id
        // Keep the originating window; another window may become key before
        // SwiftUI has installed this title's native field editor.
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                guard isOutlineStudyRouteActive(in: store), editingWindow.isKeyWindow,
                      inlineEditingNodeID == targetID, focusedInlineNodeID == targetID,
                      let editor = editingWindow.firstResponder as? NSTextView,
                      editor.window === editingWindow, editor.isFieldEditor,
                      !editor.hasMarkedText(), editor.string == inlineTitleBuffer else { return }
                let location = min(max(0, insertionLocation), (editor.string as NSString).length)
                editor.setSelectedRange(NSRange(location: location, length: 0))
            }
        }
    }

    private func outlineStructureError(_ message: String) -> NSError {
        NSError(domain: "Aexus.OutlineEditing", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func createSiblingBelowSelected() {
        guard commitActiveInlineEditIfNeeded() else { return }
        if store.filterCriteria.isActive { store.filterCriteria = MindMapFilterCriteria() }
        sortMode = .manualOrder
        let visibleRowIDs = Set(flattenedRows.map(\.id))
        let validSelectedID = store.focusedNodeID.flatMap { visibleRowIDs.contains($0) ? $0 : nil }
        if let selectedID = validSelectedID,
           isProtectedOutlineRoot(selectedID) {
            createChildUnderSelected()
            return
        }
        guard let selectedID = validSelectedID,
              let cur = store.nodes.first(where: { $0.id == selectedID }) else {
            if let created = store.createNodeInteractive(
                title: "新建卡片",
                parentID: nil,
                undoActionName: "新建同级卡片"
            ) {
                beginInlineEdit(node: created)
            }
            return
        }
        if searchesEntireStudySet { activateOutlineNodeScope(cur, in: store) }
        if let created = store.createNodeInteractive(
            title: "",
            parentID: cur.parentID,
            colorIndex: cur.colorIndex,
            undoActionName: "新建同级卡片"
        ) {
            let insertIdx = outlineSiblingIndex(of: cur.id, parentID: cur.parentID, in: store).map { $0 + 1 }
            store.reparentNode(nodeID: created.id, newParentID: cur.parentID, insertIndex: insertIdx)
            if let refreshed = store.nodes.first(where: { $0.id == created.id }) {
                beginInlineEdit(node: refreshed)
            }
        }
    }

    private func createChildUnderSelected() {
        guard commitActiveInlineEditIfNeeded() else { return }
        if store.filterCriteria.isActive { store.filterCriteria = MindMapFilterCriteria() }
        sortMode = .manualOrder
        let visibleRowIDs = Set(flattenedRows.map(\.id))
        let validSelectedID = store.focusedNodeID.flatMap { visibleRowIDs.contains($0) ? $0 : nil }
        guard let selectedID = validSelectedID,
              var cur = store.nodes.first(where: { $0.id == selectedID }) else {
            createSiblingBelowSelected()
            return
        }
        if searchesEntireStudySet { activateOutlineNodeScope(cur, in: store) }
        if cur.isCollapsed {
            cur.isCollapsed = false
            store.updateNode(cur)
        }
        if let created = store.createNodeInteractive(
            title: "",
            parentID: cur.id,
            colorIndex: cur.colorIndex,
            undoActionName: "新建子卡片"
        ) {
            beginInlineEdit(node: created)
        }
    }

    private func moveSelection(delta: Int, in rows: [FlattenedOutlineRow]) {
        guard isOutlineStudyRouteActive(in: store),
              commitActiveInlineEditIfNeeded(), !rows.isEmpty else { return }
        let currentIndex = store.focusedNodeID.flatMap { id in rows.firstIndex(where: { $0.id == id }) }
        let nextIndex = currentIndex.map { max(0, min(rows.count - 1, $0 + delta)) } ?? 0
        let row = rows[nextIndex]
        if searchesEntireStudySet { activateOutlineNodeScope(row.node, in: store) }
        store.focusedNodeID = row.id
        store.selectedNodeIDs = [row.id]
        selectionAnchorID = row.id
        if store.isCardInspectorOpen { store.editingNodeID = row.id }
        syncReaderAndCanvasSelection(for: row.id)
    }

    private func extendSelection(delta: Int, in rows: [FlattenedOutlineRow]) {
        guard isOutlineStudyRouteActive(in: store),
              commitActiveInlineEditIfNeeded(), !rows.isEmpty else { return }
        guard let currentID = store.focusedNodeID,
              let currentIndex = rows.firstIndex(where: { $0.id == currentID }) else {
            moveSelection(delta: delta, in: rows)
            return
        }
        let anchorIndex = selectionAnchorID.flatMap { id in rows.firstIndex(where: { $0.id == id }) } ?? currentIndex
        selectionAnchorID = rows[anchorIndex].id
        let nextIndex = max(0, min(rows.count - 1, currentIndex + delta))
        let row = rows[nextIndex]
        if searchesEntireStudySet { activateOutlineNodeScope(row.node, in: store) }
        store.selectedNodeIDs = Set(rows[min(anchorIndex, nextIndex)...max(anchorIndex, nextIndex)].map(\.id))
        store.focusedNodeID = row.id
        if store.isCardInspectorOpen { store.editingNodeID = row.id }
    }

    private func selectAllVisibleRows(_ rows: [FlattenedOutlineRow]) {
        guard isOutlineStudyRouteActive(in: store),
              commitActiveInlineEditIfNeeded(), !rows.isEmpty else { return }
        let visibleIDs = Set(rows.map(\.id))
        isSelectingRows = true
        store.selectedNodeIDs = visibleIDs
        if store.focusedNodeID.map({ !visibleIDs.contains($0) }) ?? true {
            store.focusedNodeID = rows.first?.id
        }
        selectionAnchorID = rows.first?.id
        if store.isCardInspectorOpen { store.editingNodeID = store.focusedNodeID }
    }

    private func deleteSelectedOutlineNodes(in rows: [FlattenedOutlineRow]) {
        guard commitActiveInlineEditIfNeeded() else { return }
        let visibleRowIDs = Set(rows.map(\.id))
        let validSelected = store.selectedNodeIDs.intersection(visibleRowIDs)
        let targetIDs: Set<String>
        if !validSelected.isEmpty {
            targetIDs = validSelected
        } else if let focused = store.focusedNodeID, visibleRowIDs.contains(focused) {
            targetIDs = [focused]
        } else {
            store.sanitizeSelectionToVisibleScope()
            return
        }
        let previousFocusID = store.focusedNodeID
        let previousIndex = previousFocusID.flatMap { id in rows.firstIndex(where: { $0.id == id }) }
        store.deleteNodesWithUndo(ids: targetIDs)

        // Deleting a parent also removes its descendants. Choose from the actual
        // surviving projection instead of selecting a soon-to-be-deleted child.
        let survivingRows = flattenedRows
        let survivingIDs = Set(survivingRows.map(\.id))
        let nextFocusID: String? = {
            if let previousFocusID, survivingIDs.contains(previousFocusID) {
                return previousFocusID
            }
            if let previousIndex {
                if let next = rows.dropFirst(previousIndex + 1).first(where: { survivingIDs.contains($0.id) }) {
                    return next.id
                }
                if let previous = rows.prefix(previousIndex).reversed().first(where: { survivingIDs.contains($0.id) }) {
                    return previous.id
                }
            }
            return survivingRows.first?.id
        }()
        store.focusedNodeID = nextFocusID
        store.selectedNodeIDs = nextFocusID.map { [$0] } ?? []
        if store.isCardInspectorOpen { store.editingNodeID = nextFocusID }
        if let nextFocusID { syncReaderAndCanvasSelection(for: nextFocusID) }
    }

    private func handleArrowLeft(in rows: [FlattenedOutlineRow]) {
        guard commitActiveInlineEditIfNeeded() else { return }
        guard let curID = store.focusedNodeID,
              let row = rows.first(where: { $0.id == curID }) else { return }
        if row.hasChildren && !row.node.isCollapsed {
            store.recordUndoSnapshot("折叠分支")
            store.toggleNodeCollapse(curID)
        } else if let pid = row.node.parentID, rows.contains(where: { $0.id == pid }) {
            store.focusedNodeID = pid
            store.selectedNodeIDs = [pid]
            if store.isCardInspectorOpen {
                store.editingNodeID = pid
            }
            syncReaderAndCanvasSelection(for: pid)
        }
    }

    private func handleArrowRight(in rows: [FlattenedOutlineRow]) {
        guard commitActiveInlineEditIfNeeded() else { return }
        guard let curID = store.focusedNodeID,
              let idx = rows.firstIndex(where: { $0.id == curID }) else { return }
        let row = rows[idx]
        if row.hasChildren && row.node.isCollapsed {
            store.recordUndoSnapshot("展开分支")
            store.toggleNodeCollapse(curID)
        } else if row.hasChildren, idx + 1 < rows.count, rows[idx + 1].node.parentID == curID {
            let childID = rows[idx + 1].id
            store.focusedNodeID = childID
            store.selectedNodeIDs = [childID]
            if store.isCardInspectorOpen {
                store.editingNodeID = childID
            }
            syncReaderAndCanvasSelection(for: childID)
        }
    }

    private func handleEscapeKey() {
        if showOutlineMorePopover {
            showOutlineMorePopover = false
            return
        }
        if isSelectingRows {
            isSelectingRows = false
            store.selectedNodeIDs = store.focusedNodeID.map { [$0] } ?? []
            return
        }
        if isOutlineSearchFocused {
            isOutlineSearchFocused = false
            return
        }
        if let editingID = inlineEditingNodeID {
            // Escape explicitly cancels this draft, including a previously failed save.
            OutlineFailedTitleDrafts.remove(nodeID: editingID, in: store)
            inlineEditingNodeID = nil
            inlineTitleBuffer = ""
            focusedInlineNodeID = nil
            return
        }
        if store.selectedNodeIDs.count > 1 {
            if let f = store.focusedNodeID {
                store.selectedNodeIDs = [f]
            } else {
                store.selectedNodeIDs.removeAll()
            }
            return
        }
        if searchesEntireStudySet {
            searchesEntireStudySet = false
            selectionAnchorID = nil
            return
        }
        if store.focusedBranchNodeID != nil {
            store.focusedBranchNodeID = nil
            store.layoutRefreshTrigger = UUID()
            return
        }
        if store.activeChildMindMapOwnerID != nil {
            store.exitCurrentChildMindMap()
        }
    }

    private func setAllCollapsed(_ collapsed: Bool) {
        updateOutlineCollapse(actionName: collapsed ? "全部折叠大纲" : "全部展开大纲") { _ in collapsed }
    }

    private func expandToDepth(_ maxExpandedDepth: Int) {
        updateOutlineCollapse(actionName: "按层级展开大纲") { $0.depth >= maxExpandedDepth }
    }

    private func updateOutlineCollapse(
        actionName: String,
        shouldCollapse: (FlattenedOutlineRow) -> Bool
    ) {
        guard commitActiveInlineEditIfNeeded() else { return }
        OutlineCollapseActions.apply(
            in: store,
            rows: OutlineTreeFlattener.expandedRows(
                allNodes: store.nodes,
                activeChildMapOwnerID: store.activeChildMindMapOwnerID,
                focusedBranchNodeID: store.focusedBranchNodeID,
                searchesEntireStudySet: searchesEntireStudySet
            ),
            actionName: actionName,
            shouldCollapse: shouldCollapse
        )
    }

    private func batchAddSelectedToReview() {
        guard commitActiveInlineEditIfNeeded() else { return }
        guard let studySet = store.activeStudySet else { return }
        let targetIDs = store.selectedNodeIDs.isEmpty
            ? (store.focusedNodeID.map { Set([$0]) } ?? [])
            : store.selectedNodeIDs
        guard !targetIDs.isEmpty else { return }
        let existingNodeIDs = Set(store.studySetFlashcards.compactMap(\.sourceNodeID))
        let candidates = flattenedRows.map(\.node).filter {
            targetIDs.contains($0.id) && !existingNodeIDs.contains($0.id)
        }
        guard !candidates.isEmpty else {
            store.showToast("所选卡片已在复习卡组中")
            return
        }
        do {
            try store.database.inTransaction {
                for node in candidates {
                    let hasCloze = CardClozeMarkup.contains(node.title) || CardClozeMarkup.contains(node.bodyText)
                    let commentSummary = node.comments.map(\.content).filter { !$0.isEmpty }.joined(separator: "\n\n")
                    let mode: FlashcardQuestionMode = hasCloze ? .cloze
                        : (!commentSummary.isEmpty && !node.bodyText.isEmpty ? .excerptToComment : .titleToContent)
                    let maskedTitle = CardClozeMarkup.masked(node.title)
                    let maskedBody = CardClozeMarkup.masked(node.bodyText)
                    let plainTitle = CardClozeMarkup.plain(node.title)
                    let plainBody = CardClozeMarkup.plain(node.bodyText)
                    let plainBack = [plainBody, CardClozeMarkup.plain(commentSummary)]
                        .filter { !$0.isEmpty }.joined(separator: "\n\n")
                    let clozeSource = [node.title, node.bodyText].filter { !$0.isEmpty }.joined(separator: "\n")
                    let frontTitle = maskedTitle.isEmpty ? "重点卡片" : maskedTitle
                    let frontPrompt: String
                    if mode == .cloze {
                        let joined = [maskedTitle, maskedBody].filter { !$0.isEmpty }.joined(separator: "\n")
                        frontPrompt = joined.isEmpty ? frontTitle : joined
                    } else {
                        frontPrompt = mode == .excerptToComment ? plainBody : (plainTitle.isEmpty ? plainBody : plainTitle)
                    }
                    let back = plainBack.isEmpty ? plainTitle : plainBack
                    let card = Flashcard(
                        studySetID: studySet.id,
                        deckName: studySet.title,
                        sourceNodeID: node.id,
                        sourceExcerptID: node.excerptID,
                        documentID: node.documentID,
                        pageIndex: node.pageIndex,
                        highlightRect: node.highlightRect,
                        questionMode: mode,
                        frontTitle: frontTitle,
                        frontPrompt: frontPrompt.isEmpty ? frontTitle : frontPrompt,
                        backContent: back.isEmpty ? frontTitle : back,
                        clozeMarkup: hasCloze ? clozeSource : "",
                        imagePath: node.imagePath,
                        tags: node.tags,
                        colorIndex: node.colorIndex
                    )
                    try store.database.upsertFlashcard(card)
                }
            }
            store.allFlashcards = store.database.listFlashcards()
            store.reloadActiveStudySetContents(for: studySet)
            store.showToast("已添加 \(candidates.count) 张卡片到复习卡组")
        } catch {
            store.showToast("无法添加复习卡片：\(error.localizedDescription)")
        }
    }

    private func updateRowSizeIfNeeded(id: String, size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        if let prev = measuredRowSizes[id],
           abs(prev.width - size.width) < 1.0,
           abs(prev.height - size.height) < 1.0 {
            return
        }
        measuredRowSizes[id] = size
    }
}

// MARK: - Understated Borderless `p.1` Source Page Link & Popover Menu Row

private struct OutlinePageLinkButton: View {
    let pageNumber: Int
    let palette: MarginThemePalette
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text("P.\(pageNumber)")
                .font(MarginTokens.Typography.microNumeric)
                .foregroundStyle(isHovered ? palette.accent.color : palette.secondaryText.color)
                .padding(.horizontal, 5.5)
                .frame(minWidth: 28, minHeight: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("定位原文第 \(pageNumber) 页 (⌘L)")
        .accessibilityLabel("定位原文第 \(pageNumber) 页")
    }
}

struct OutlinePopoverRowButton<Icon: View>: View {
    let title: String
    let isSelected: Bool
    let palette: MarginThemePalette
    let action: () -> Void
    @ViewBuilder let leadingIcon: () -> Icon

    @State private var isHovered: Bool = false

    init(
        title: String,
        isSelected: Bool,
        palette: MarginThemePalette,
        action: @escaping () -> Void,
        @ViewBuilder leadingIcon: @escaping () -> Icon
    ) {
        self.title = title
        self.isSelected = isSelected
        self.palette = palette
        self.action = action
        self.leadingIcon = leadingIcon
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                leadingIcon()
                    .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                    .frame(width: 15, height: 15)

                Text(title)
                    .font(isSelected ? MarginTokens.Typography.sectionHeader : MarginTokens.Typography.subbarTitle)
                    .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                    .lineLimit(1)

                Spacer(minLength: MarginTokens.Spacing.xs)

                if isSelected {
                    MarginMN4Icon(.checkmark, size: 11.5, lineWidth: 1.45)
                        .foregroundStyle(palette.accent.color)
                }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isSelected ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
