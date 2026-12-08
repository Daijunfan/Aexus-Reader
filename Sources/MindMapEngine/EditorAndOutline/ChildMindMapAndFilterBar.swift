import SwiftUI
import AppKit
import AexusCore

// MARK: - Bridge Auto-Registration for MindMapEngineBridgeRegistry

@MainActor
public enum MindMapEditorOutlineBootstrap {
    private static var didRegister = false

    public static func registerIfNeeded() {
        guard !didRegister else { return }
        didRegister = true
        let registry = MindMapEngineBridgeRegistry.shared
        registry.makeOutlineView = { store in
            AnyView(OutlineStudioView(store: store))
        }
        registry.makeCardInspectorView = { store, nodeID in
            AnyView(RichCardEditorView(store: store, nodeID: nodeID))
        }
        registry.makeFilterAndBreadcrumbBar = { store in
            AnyView(MindMapFilterAndBreadcrumbBar(store: store))
        }
    }
}

// MARK: - Unified AppKit Pointing Hand Cursor Modifier (`MindMapEngine` Local)

private struct ReaderMindMapPointingHandModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.isEnabled) private var envIsEnabled

    private var effectiveEnabled: Bool {
        isEnabled && envIsEnabled
    }

    func body(content: Content) -> some View {
        content.readerAppKitCursorShield(.pointingHand, enabled: effectiveEnabled, priority: 10)
    }
}

private extension View {
    func readerSubbarPointingHand(_ isEnabled: Bool = true) -> some View {
        modifier(ReaderMindMapPointingHandModifier(isEnabled: isEnabled))
    }
}

// MARK: - Child MindMap Breadcrumb, Branch Focus & Multi-Dimensional Filter Engine

public struct MindMapBreadcrumbItem: Identifiable, Hashable, Sendable {
    public enum ScopeKind: Hashable, Sendable {
        case mainMindMap
        case childMindMap(ownerNodeID: String)
        case focusedBranch(rootNodeID: String)
    }

    public let id: String
    public let title: String
    public let iconName: String
    public let colorIndex: Int?
    public let kind: ScopeKind

    public init(
        id: String,
        title: String,
        iconName: String = "",
        colorIndex: Int? = nil,
        kind: ScopeKind
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.colorIndex = colorIndex
        self.kind = kind
    }
}

public enum MindMapScopeNavigator {
    /// Builds the full hierarchical breadcrumb trail: Main Map -> Nested Child MindMaps -> Active Focus Branch
    public static func buildBreadcrumbs(
        allNodes: [MindMapNode],
        studySetTitle: String,
        activeChildMapOwnerID: String?,
        focusedBranchNodeID: String?
    ) -> [MindMapBreadcrumbItem] {
        let nodeByID = Dictionary(uniqueKeysWithValues: allNodes.map { ($0.id, $0) })
        var items: [MindMapBreadcrumbItem] = [
            MindMapBreadcrumbItem(
                id: "root-main-map",
                title: "主脑图",
                iconName: "mindMapTree",
                colorIndex: nil,
                kind: .mainMindMap
            )
        ]

        if let activeOwnerID = activeChildMapOwnerID {
            var ownerChain: [MindMapNode] = []
            var cursorID: String? = activeOwnerID
            var visited = Set<String>()
            while let cid = cursorID, !visited.contains(cid), let ownerNode = nodeByID[cid] {
                visited.insert(cid)
                ownerChain.append(ownerNode)
                cursorID = ownerNode.childMindMapOwnerID
            }
            for owner in ownerChain.reversed() {
                let cleanTitle = owner.title.isEmpty ? "子脑图" : owner.title
                items.append(
                    MindMapBreadcrumbItem(
                        id: "childmap-\(owner.id)",
                        title: cleanTitle,
                        iconName: "mindMapChildMapPortal",
                        colorIndex: owner.colorIndex,
                        kind: .childMindMap(ownerNodeID: owner.id)
                    )
                )
            }
        }

        if let focusID = focusedBranchNodeID,
           focusID != activeChildMapOwnerID,
           let focusNode = nodeByID[focusID] {
            let cleanTitle = focusNode.title.isEmpty ? "焦点分支" : focusNode.title
            items.append(
                MindMapBreadcrumbItem(
                    id: "focus-\(focusNode.id)",
                    title: cleanTitle,
                    iconName: "mindMapFocusTarget",
                    colorIndex: focusNode.colorIndex,
                    kind: .focusedBranch(rootNodeID: focusNode.id)
                )
            )
        }

        return items
    }

    /// Dissolves a Child MindMap back into its parent MindMap without losing any cards or hierarchy.
    @MainActor
    public static func dissolveChildMindMap(ownerNodeID: String, in store: AexusWorkspaceStore) {
        guard let ss = store.activeStudySet,
              var ownerNode = store.nodes.first(where: { $0.id == ownerNodeID }) else { return }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "合并子脑图回上级")
        let parentScopeOwner = ownerNode.childMindMapOwnerID
        ownerNode.hasChildMindMap = false
        ownerNode.updatedAt = Date()

        do {
            try store.database.inTransaction {
                try store.database.upsertNode(ownerNode)
                for var child in store.nodes where child.childMindMapOwnerID == ownerNodeID {
                    child.childMindMapOwnerID = parentScopeOwner
                    child.updatedAt = Date()
                    try store.database.upsertNode(child)
                }
                for var frame in store.frames where frame.childMindMapOwnerID == ownerNodeID {
                    if frame.nodeIDs.isEmpty {
                        try store.database.deleteFrame(id: frame.id)
                    } else {
                        frame.childMindMapOwnerID = parentScopeOwner
                        try store.database.upsertFrame(frame)
                    }
                }
            }
        } catch {
            store.showToast("合并子脑图失败：\(error.localizedDescription)")
            return
        }
        store.reloadActiveStudySetContents(for: ss)
        store.activeChildMindMapOwnerID = parentScopeOwner
        store.focusedBranchNodeID = nil
        store.focusedNodeID = ownerNodeID
        store.selectedNodeIDs = [ownerNodeID]
        store.layoutRefreshTrigger = UUID()
        store.showToast("已将子脑图合并回上级脑图")
    }
}

// MARK: - Child MindMap Hierarchy and Filter Toolbar

public typealias MindMapSubToolbarView = MindMapFilterAndBreadcrumbBar

@MainActor
public struct ChildMindMapTabBar: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @State private var localIsPresented = false
    private let externalIsPresented: Binding<Bool>?

    public init(store: AexusWorkspaceStore) {
        self.store = store
        self.externalIsPresented = nil
    }

    fileprivate init(store: AexusWorkspaceStore, isPresented: Binding<Bool>) {
        self.store = store
        self.externalIsPresented = isPresented
    }

    public var body: some View {
        ReaderMindMapHierarchyButton(
            store: store,
            isPresented: externalIsPresented ?? $localIsPresented
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.mindMapTabBar")
    }
}

@MainActor
public struct MindMapFilterBarView: View {
    @ObservedObject public var store: AexusWorkspaceStore

    public init(store: AexusWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        MindMapFilterAndBreadcrumbBar(store: store, showsBottomHairline: true)
    }
}

@MainActor
public struct MindMapFilterAndBreadcrumbBar: View {
    @ObservedObject public var store: AexusWorkspaceStore
    public var showsBottomHairline: Bool
    private let rendersPopoverContentOnly: Bool

    private enum SubbarPopover: Equatable {
        case hierarchy
        case filter
        case more
    }

    @AppStorage("com.aexus.reader.mindmap.showGrid") private var showCanvasDotGrid = false
    @State private var presentedPopover: SubbarPopover? = nil
    @State private var showsLayoutChoices = false
    @State private var isSearchExpanded = false
    @State private var isMoreHovered = false
    @FocusState private var isSearchFieldFocused: Bool

    public static let subbarHeight: CGFloat = AexusTokens.docTabBarHeight

    public init(store: AexusWorkspaceStore, showsBottomHairline: Bool = true) {
        self.store = store
        self.showsBottomHairline = showsBottomHairline
        self.rendersPopoverContentOnly = false
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    fileprivate init(
        popoverSnapshotStore store: AexusWorkspaceStore,
        showsLayoutChoices: Bool
    ) {
        self.store = store
        self.showsBottomHairline = false
        self.rendersPopoverContentOnly = true
        self._presentedPopover = State(initialValue: .some(.more))
        self._showsLayoutChoices = State(initialValue: showsLayoutChoices)
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    private var palette: AexusThemePalette { store.palette }
    private var isFilterPopoverPresented: Bool { presentedPopover == .filter }

    private func setPopover(_ target: SubbarPopover, presented: Bool) {
        if presented {
            isSearchExpanded = false
            isSearchFieldFocused = false
            showsLayoutChoices = false
            presentedPopover = target
        } else if presentedPopover == target {
            // A previous popover may finish dismissing after another one opens.
            presentedPopover = nil
            showsLayoutChoices = false
        }
    }

    private func togglePopover(_ target: SubbarPopover) {
        setPopover(target, presented: presentedPopover != target)
    }

    private func popoverBinding(_ target: SubbarPopover) -> Binding<Bool> {
        Binding(
            get: { presentedPopover == target },
            set: { setPopover(target, presented: $0) }
        )
    }

    private func closeSubbarPopovers() {
        presentedPopover = nil
        showsLayoutChoices = false
    }

    private func performMoreAction(_ action: () -> Void) {
        closeSubbarPopovers()
        action()
    }

    private var currentLayoutStyle: MindMapLayoutStyle {
        store.activeStudySet?.layoutStyle ?? .treeRight
    }
    private var isOutlineActive: Bool {
        guard let mode = store.activeStudySet?.viewMode else { return false }
        return mode == .splitDocAndOutline || mode == .outlineOnly
    }
    private var hasParentScope: Bool {
        store.activeChildMindMapOwnerID != nil || store.focusedBranchNodeID != nil
    }
    private var scopedBranchNodes: [MindMapNode] {
        let scopedNodes = store.nodes.filter {
            $0.childMindMapOwnerID == store.activeChildMindMapOwnerID
        }
        let parentIDs = Set(scopedNodes.compactMap(\.parentID))
        return scopedNodes.filter { parentIDs.contains($0.id) }
    }
    private var hasCollapsedBranches: Bool {
        scopedBranchNodes.contains { $0.isCollapsed }
    }
    private var hasBranchHierarchy: Bool {
        !scopedBranchNodes.isEmpty
    }
    private var inspectorTargetID: String? {
        let visibleNodes = store.visibleMindMapNodes
        if let focusedID = store.focusedNodeID,
           visibleNodes.contains(where: { $0.id == focusedID }) {
            return focusedID
        }
        if let selected = visibleNodes.first(where: { store.selectedNodeIDs.contains($0.id) }) {
            return selected.id
        }
        return visibleNodes.first?.id
    }
    private var canToggleInspector: Bool {
        store.isCardInspectorOpen || inspectorTargetID != nil
    }
    private var convertibleNodeID: String? {
        let visibleNodes = store.visibleMindMapNodes.filter {
            !$0.hasChildMindMap && $0.id != store.activeChildMindMapOwnerID
        }
        if let focusedID = store.focusedNodeID,
           visibleNodes.contains(where: { $0.id == focusedID }) {
            return focusedID
        }
        return visibleNodes.first(where: { store.selectedNodeIDs.contains($0.id) })?.id
    }
    public var body: some View {
        if rendersPopoverContentOnly {
            if presentedPopover == .more {
                morePopoverContent
            }
        } else {
            subbarContent
        }
    }

    private var subbarContent: some View {
        HStack(spacing: AexusTokens.Spacing.xs) {
            if isSearchExpanded {
                searchField
                    .frame(minWidth: 160, maxWidth: 240)
            } else {
                if hasParentScope {
                    ReaderSubbarHoverIconButton(
                        isActive: false,
                        palette: palette,
                        tooltip: ReaderStrings.MindMap.returnParentMindMap,
                        action: navigateOneLevelUp
                    ) {
                        ReaderIcon(.chevronLeft, size: 12.5)
                    }
                    .accessibilityIdentifier("study.mindMapSubToolbar.parent")
                }
                ChildMindMapTabBar(
                    store: store,
                    isPresented: popoverBinding(.hierarchy)
                )
                .fixedSize()

                Rectangle()
                    .fill(palette.divider.withOpacity(0.75).color)
                    .frame(width: AexusTokens.Stroke.hairline, height: 14)

                ReaderSubbarHoverIconButton(
                    isActive: !store.filterCriteria.searchText.isEmpty,
                    palette: palette,
                    tooltip: "搜索脑图卡片"
                ) {
                    closeSubbarPopovers()
                    isSearchExpanded = true
                } icon: {
                    ReaderIcon(.search, size: 14.5)
                }
                .accessibilityIdentifier("study.mindMapSubToolbar.search")
            }

            filterTrigger
            additionalTools
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            Capsule(style: .continuous)
                .fill(palette.floatingBarBackground.color)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(palette.cardBorder.withOpacity(0.75).color, lineWidth: AexusTokens.Stroke.hairline)
        )
        .readerShadow(AexusTokens.Elevation.floatingHUD(isDark: palette.isDark))
        .readerAppKitCursorShield(.arrow, priority: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.mindMapSubToolbar")
        .onAppear {
            MindMapEditorOutlineBootstrap.registerIfNeeded()
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            isSearchExpanded = false
            isSearchFieldFocused = false
            closeSubbarPopovers()
        }
    }

    private var searchField: some View {
        HStack(spacing: AexusTokens.Spacing.xs) {
            ReaderIcon(.search, size: 13)
                .foregroundStyle(palette.mutedText.color)
            TextField("搜索卡片", text: $store.filterCriteria.searchText)
                .textFieldStyle(.plain)
                .font(AexusTokens.Typography.toolbarItem())
                .foregroundStyle(palette.primaryText.color)
                .focused($isSearchFieldFocused)
                .frame(minWidth: 40, maxWidth: .infinity)
                .onAppear { isSearchFieldFocused = true }
                .onExitCommand {
                    isSearchFieldFocused = false
                    isSearchExpanded = false
                }
                .onSubmit { isSearchFieldFocused = false }
            Button {
                store.filterCriteria.searchText = ""
                isSearchFieldFocused = false
                isSearchExpanded = false
            } label: {
                ReaderIcon(.closeCross, size: 11)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .readerSubbarPointingHand()
            .help("清除搜索并收起")
            .accessibilityLabel("清除搜索")
        }
        .padding(.horizontal, AexusTokens.Spacing.xs)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.micro)
                .fill(palette.subtleSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.micro)
                .strokeBorder(
                    isSearchFieldFocused ? palette.accent.color.opacity(0.6) : palette.divider.color,
                    lineWidth: AexusTokens.Stroke.hairline
                )
        )
        .accessibilityIdentifier("study.mindMapSubToolbar.searchField")
    }

    private var filterTrigger: some View {
        ReaderSubbarHoverIconButton(
            isActive: store.filterCriteria.isActive || isFilterPopoverPresented,
            palette: palette,
            tooltip: store.filterCriteria.isActive ? "查看或清除筛选条件" : "筛选标签、文档和颜色"
        ) {
            togglePopover(.filter)
        } icon: {
            ReaderIcon(.filterFunnel, size: 17)
                .overlay(alignment: .topTrailing) {
                    if store.filterCriteria.isActive {
                        Circle()
                            .fill(palette.accent.color)
                            .frame(width: 4, height: 4)
                            .offset(x: 2, y: -1)
                    }
                }
        }
        .popover(isPresented: popoverBinding(.filter), arrowEdge: .bottom) {
            filterPopoverContent
        }
        .accessibilityIdentifier("study.mindMapSubToolbar.filter")
    }

    private var filterPopoverContent: some View {
        MindMapFilterPopoverContent(
            store: store,
            onReset: {
                isSearchFieldFocused = false
                isSearchExpanded = false
            },
            onDismiss: { setPopover(.filter, presented: false) }
        )
    }

    private var additionalTools: some View {
        Button {
            togglePopover(.more)
        } label: {
            ReaderIcon(.ellipsis, size: 18)
                .foregroundStyle(isMoreHovered ? palette.primaryText.color : palette.secondaryText.color)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.micro)
                        .fill(isMoreHovered ? palette.hoverFill.color : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 28, height: 28)
        .onHover { isMoreHovered = $0 }
        .readerSubbarPointingHand()
        .help("脑图选项")
        .accessibilityLabel("脑图选项")
        .accessibilityIdentifier("study.mindMapSubToolbar.more")
        .accessibilityValue(presentedPopover == .more ? "已展开" : "已收起")
        .popover(isPresented: popoverBinding(.more), arrowEdge: .bottom) {
            morePopoverContent
        }
    }

    private var morePopoverContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                if showsLayoutChoices {
                    ReaderSubbarHoverIconButton(
                        isActive: false,
                        palette: palette,
                        tooltip: "返回脑图选项"
                    ) {
                        showsLayoutChoices = false
                    } icon: {
                        ReaderIcon(.chevronLeft, size: 13)
                    }
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }

                Spacer(minLength: 0)
                Text(showsLayoutChoices ? "脑图排布" : "脑图选项")
                    .font(AexusTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)

                ReaderSubbarHoverIconButton(
                    isActive: false,
                    palette: palette,
                    tooltip: "关闭脑图选项",
                    action: closeSubbarPopovers
                ) {
                    ReaderIcon(.closeCross, size: 11)
                }
            }
            .padding(.horizontal, AexusTokens.Spacing.xs)
            .frame(height: 34)

            popoverDivider

            if showsLayoutChoices {
                layoutChoiceRows
            } else {
                moreCommandRows
            }
        }
        .padding(.bottom, AexusTokens.Spacing.xs)
        .frame(width: 260)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onExitCommand { closeSubbarPopovers() }
    }

    private var popoverDivider: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(height: AexusTokens.Stroke.hairline)
    }

    private func moreCommand(
        _ title: String,
        icon: ReaderIconKind,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        ReaderCompactPopoverAction(
            title: title,
            icon: icon,
            palette: palette,
            isEnabled: isEnabled
        ) {
            performMoreAction(action)
        }
    }

    private var moreCommandRows: some View {
        VStack(spacing: 0) {
            moreCommand(
                "新建卡片",
                icon: .excerptCreateCard,
                isEnabled: store.activeStudySet != nil,
                action: createCard
            )

            if let nodeID = convertibleNodeID {
                moreCommand("转为子脑图", icon: .mindMapChildMapPortal) {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "转为子脑图")
                    store.convertBranchToChildMindMap(nodeID: nodeID)
                }
            }

            moreCommand(
                store.isCardInspectorOpen ? "关闭卡片详情" : "编辑卡片",
                icon: .renamePencil,
                isEnabled: canToggleInspector,
                action: toggleCardInspector
            )

            moreCommand(
                isOutlineActive ? "显示脑图" : "显示大纲",
                icon: isOutlineActive ? .mindMapTree : .outlineHierarchy,
                action: toggleOutlineMode
            )

            popoverDivider

            ReaderCompactPopoverAction(
                title: "脑图排布",
                icon: currentLayoutStyle.readerIconKind,
                palette: palette,
                showsDisclosure: true
            ) {
                showsLayoutChoices = true
            }

            moreCommand(
                "自动整理当前脑图",
                icon: .autoLayout,
                isEnabled: !store.visibleMindMapNodes.isEmpty
            ) {
                store.applyCanvasLayoutStyle(currentLayoutStyle)
                store.layoutRefreshTrigger = UUID()
                store.mindMapCenterTrigger = UUID()
            }

            moreCommand(
                hasCollapsedBranches ? "展开全部分支" : "收起全部分支",
                icon: hasCollapsedBranches ? .chevronDown : .chevronUp,
                isEnabled: hasBranchHierarchy
            ) {
                toggleAllBranchesCollapse(expandAll: hasCollapsedBranches)
            }

            moreCommand(
                store.recallMaskEnabled ? "关闭回忆遮挡" : "开启回忆遮挡",
                icon: .excerptRecallMask,
                isEnabled: !store.visibleMindMapNodes.isEmpty
            ) {
                store.recallMaskEnabled.toggle()
            }

            moreCommand(
                showCanvasDotGrid ? "隐藏画布网格" : "显示画布网格",
                icon: .gridView
            ) {
                showCanvasDotGrid.toggle()
                store.layoutRefreshTrigger = UUID()
            }

            if hasParentScope {
                popoverDivider
                moreCommand(
                    "返回上级脑图",
                    icon: .chevronLeft,
                    action: navigateOneLevelUp
                )
            }

            if let ownerID = store.activeChildMindMapOwnerID {
                moreCommand("恢复为分支", icon: .mindMapTree) {
                    MindMapScopeNavigator.dissolveChildMindMap(ownerNodeID: ownerID, in: store)
                }
            }
        }
    }

    private var layoutChoiceRows: some View {
        VStack(spacing: 0) {
            ForEach(MindMapLayoutStyle.allCases, id: \.self) { style in
                ReaderCompactPopoverAction(
                    title: style.readerMenuLabel,
                    icon: style.readerIconKind,
                    palette: palette,
                    isSelected: style == currentLayoutStyle
                ) {
                    performMoreAction {
                        store.applyCanvasLayoutStyle(style)
                    }
                }
            }
        }
    }

    private func toggleOutlineMode() {
        store.updateActiveStudySet { studySet in
            switch studySet.viewMode {
            case .splitDocAndMindMap: studySet.viewMode = .splitDocAndOutline
            case .splitDocAndOutline: studySet.viewMode = .splitDocAndMindMap
            case .mindMapOnly: studySet.viewMode = .outlineOnly
            case .outlineOnly: studySet.viewMode = .mindMapOnly
            default: studySet.viewMode = .splitDocAndOutline
            }
        }
    }

    private func toggleCardInspector() {
        if store.isCardInspectorOpen {
            store.isCardInspectorOpen = false
            store.editingNodeID = nil
            return
        }
        guard let targetID = inspectorTargetID else { return }
        store.focusedNodeID = targetID
        store.selectedNodeIDs = [targetID]
        store.editingNodeID = targetID
        store.isCardInspectorOpen = true
    }

    private func createCard() {
        store.filterCriteria = MindMapFilterCriteria()
        isSearchExpanded = false
        isSearchFieldFocused = false
        let visibleIDs = Set(store.visibleMindMapNodes.map(\.id))
        let parentID = store.focusedNodeID.flatMap { visibleIDs.contains($0) ? $0 : nil }
        guard let node = store.createNodeInteractive(
            title: parentID == nil ? "新主题卡片" : "新建子卡片",
            parentID: parentID,
            undoActionName: "新建卡片"
        ) else { return }
        store.focusedNodeID = node.id
        store.selectedNodeIDs = [node.id]
        store.editingNodeID = node.id
        store.isCardInspectorOpen = true
    }

    private func navigateOneLevelUp() {
        if store.focusedBranchNodeID != nil {
            store.focusedBranchNodeID = nil
            store.layoutRefreshTrigger = UUID()
            return
        }
        store.exitCurrentChildMindMap()
    }

    private func toggleAllBranchesCollapse(expandAll: Bool) {
        guard let ss = store.activeStudySet else { return }
        let targets = scopedBranchNodes.filter { $0.isCollapsed == expandAll }
        guard !targets.isEmpty else { return }

        AexusUndoManager.shared.recordSnapshot(
            in: store,
            actionName: expandAll ? "展开全部分支" : "折叠所有分支"
        )
        let now = Date()
        do {
            try store.database.inTransaction {
                for var node in targets {
                    node.isCollapsed = !expandAll
                    node.updatedAt = now
                    try store.database.upsertNode(node)
                }
            }
        } catch {
            store.showToast("更新分支状态失败：\(error.localizedDescription)")
            return
        }
        store.reloadActiveStudySetContents(for: ss)
        store.layoutRefreshTrigger = UUID()
        store.showToast(expandAll ? "已展开全部分支" : "已折叠所有分支")
    }
}

/// Mounts the production popover with its layout page selected.
@MainActor
struct MindMapStylePopoverSnapshotContent: View {
    private let store: AexusWorkspaceStore

    init(store: AexusWorkspaceStore) {
        self.store = store
    }

    var body: some View {
        MindMapFilterAndBreadcrumbBar(popoverSnapshotStore: store, showsLayoutChoices: true)
    }
}

/// Selects real production popover content without changing workspace selection or preferences.
@MainActor
enum MindMapOwnedPopoverSnapshotFactory {
    static func makeView(id: String, store: AexusWorkspaceStore) -> AnyView? {
        guard let studySet = store.activeStudySet, !studySet.isTrashed else { return nil }

        switch id {
        case "mindmap-style-panel":
            return AnyView(MindMapStylePopoverSnapshotContent(store: store))
        case "mindmap-options-panel":
            return AnyView(
                MindMapFilterAndBreadcrumbBar(popoverSnapshotStore: store, showsLayoutChoices: false)
            )
        case "mindmap-hierarchy-panel":
            return AnyView(MindMapHierarchyPopoverSnapshotContent(store: store))
        case "mindmap-hierarchy-row-options-panel":
            let owners = store.nodes.filter {
                $0.studySetID == studySet.id && $0.hasChildMindMap
            }.sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                return $0.createdAt < $1.createdAt
            }
            guard let owner = owners.first(where: { $0.id == store.activeChildMindMapOwnerID })
                ?? owners.first(where: { $0.id == store.focusedNodeID })
                ?? owners.first else { return nil }
            return AnyView(MindMapHierarchyRowOptionsSnapshotContent(store: store, owner: owner))
        default:
            return nil
        }
    }
}

@MainActor
private struct MindMapHierarchyPopoverSnapshotContent: View {
    @ObservedObject var store: AexusWorkspaceStore
    @State private var isPresented = true

    init(store: AexusWorkspaceStore) {
        self.store = store
    }

    var body: some View {
        ReaderMindMapHierarchyButton(
            store: store,
            isPresented: $isPresented,
            rendersHierarchyContentOnly: true
        )
    }
}

@MainActor
private struct MindMapHierarchyRowOptionsSnapshotContent: View {
    @ObservedObject var store: AexusWorkspaceStore
    private let studySetID: String
    private let ownerNodeID: String
    @State private var presentedRowOptions: ReaderHierarchyOptionsTarget?

    init(store: AexusWorkspaceStore, owner: MindMapNode) {
        self.store = store
        self.studySetID = owner.studySetID
        self.ownerNodeID = owner.id
        self._presentedRowOptions = State(initialValue: .some(.child(owner.id)))
    }

    var body: some View {
        if store.activeStudySet?.id == studySetID,
           store.activeStudySet?.isTrashed == false,
           let owner = store.nodes.first(where: {
               $0.id == ownerNodeID && $0.studySetID == studySetID && $0.hasChildMindMap
           }) {
            ReaderHierarchyMenuRow(
                store: store,
                owner: owner,
                palette: store.palette,
                presentedRowOptions: $presentedRowOptions,
                rendersRowOptionsContentOnly: true
            ) {
                presentedRowOptions = nil
            }
        }
    }
}

// MARK: - Shared Production MindMap Filter Content

@MainActor
struct MindMapFilterPopoverContent: View {
    @ObservedObject var store: AexusWorkspaceStore
    private let onReset: () -> Void
    private let onDismiss: () -> Void

    init(
        store: AexusWorkspaceStore,
        onReset: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.store = store
        self.onReset = onReset
        self.onDismiss = onDismiss
    }

    private var palette: AexusThemePalette { store.palette }

    private var tagCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for node in store.nodes {
            let tags = Set(node.tags.map {
                $0.hasPrefix("#") ? String($0.dropFirst()) : $0
            }.filter { !$0.isEmpty })
            for tag in tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts.map { (tag: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return $0.tag.localizedStandardCompare($1.tag) == .orderedAscending
            }
    }

    var body: some View {
        let availableTags = tagCounts
        VStack(spacing: 0) {
            HStack {
                Text("筛选")
                    .font(AexusTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Button("重置") {
                    store.filterCriteria = MindMapFilterCriteria()
                    onReset()
                }
                .buttonStyle(.plain)
                .font(AexusTokens.Typography.toolbarItem())
                .foregroundStyle(palette.accent.color)
                .disabled(!store.filterCriteria.isActive)
                .readerSubbarPointingHand(store.filterCriteria.isActive)
            }
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(height: 34)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    filterSectionHeader("标签")
                    if availableTags.isEmpty {
                        filterEmptyRow("暂无标签")
                    } else {
                        ForEach(availableTags, id: \.tag) { entry in
                            ReaderFilterListRow(
                                title: "#\(entry.tag)",
                                isSelected: isTagSelected(entry.tag),
                                palette: palette,
                                count: entry.count
                            ) {
                                toggleTag(entry.tag)
                            }
                        }
                    }

                    filterSectionHeader("文档")
                    if store.mountedDocuments.isEmpty {
                        filterEmptyRow("暂无来源文档")
                    } else {
                        ForEach(store.mountedDocuments) { document in
                            ReaderFilterListRow(
                                title: document.title,
                                isSelected: store.filterCriteria.documentIDs.contains(document.id),
                                palette: palette
                            ) {
                                if store.filterCriteria.documentIDs.contains(document.id) {
                                    store.filterCriteria.documentIDs.remove(document.id)
                                } else {
                                    store.filterCriteria.documentIDs.insert(document.id)
                                }
                            }
                        }
                    }

                    filterSectionHeader("颜色")
                    ForEach(AexusTokens.highlightPalette) { swatch in
                        ReaderFilterListRow(
                            title: swatch.name,
                            isSelected: store.filterCriteria.colorIndices.contains(swatch.index),
                            palette: palette,
                            swatchIndex: swatch.index
                        ) {
                            if store.filterCriteria.colorIndices.contains(swatch.index) {
                                store.filterCriteria.colorIndices.remove(swatch.index)
                            } else {
                                store.filterCriteria.colorIndices.insert(swatch.index)
                            }
                        }
                    }

                    filterSectionHeader("内容")
                    ReaderFilterListRow(
                        title: "含批注评论",
                        isSelected: store.filterCriteria.onlyWithComments,
                        palette: palette
                    ) {
                        store.filterCriteria.onlyWithComments.toggle()
                    }
                    ReaderFilterListRow(
                        title: "含重点填空",
                        isSelected: store.filterCriteria.onlyWithCloze,
                        palette: palette
                    ) {
                        store.filterCriteria.onlyWithCloze.toggle()
                    }
                }
            }
            .frame(height: 360)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)
            HStack {
                Text("\(store.visibleMindMapNodes.count) 张卡片")
                    .font(AexusTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                Spacer()
                Button("完成", action: onDismiss)
                    .buttonStyle(.plain)
                    .font(AexusTokens.Typography.toolbarItem())
                    .foregroundStyle(palette.accent.color)
                    .readerSubbarPointingHand()
            }
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(height: 32)
        }
        .frame(width: 278)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func filterSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(AexusTokens.Typography.toolbarItem(selected: true))
            .foregroundStyle(palette.primaryText.color)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .background(palette.subtleSurface.color.opacity(0.65))
    }

    private func filterEmptyRow(_ title: String) -> some View {
        Text(title)
            .font(AexusTokens.Typography.caption)
            .foregroundStyle(palette.mutedText.color)
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(height: 30)
    }

    private func isTagSelected(_ tag: String) -> Bool {
        store.filterCriteria.tags.contains(tag) || store.filterCriteria.tags.contains("#\(tag)")
    }

    private func toggleTag(_ tag: String) {
        if isTagSelected(tag) {
            store.filterCriteria.tags.remove(tag)
            store.filterCriteria.tags.remove("#\(tag)")
        } else {
            store.filterCriteria.tags.insert(tag)
            if store.nodes.contains(where: { $0.tags.contains("#\(tag)") }) {
                store.filterCriteria.tags.insert("#\(tag)")
            }
        }
    }

}

// MARK: - Hierarchy Popover

private enum ReaderHierarchyOptionsTarget: Equatable {
    case main
    case child(String)
}

@MainActor
private struct ReaderMindMapHierarchyButton: View {
    @ObservedObject var store: AexusWorkspaceStore
    @Binding var isPresented: Bool
    private let rendersHierarchyContentOnly: Bool
    @State private var isHovered = false
    @State private var presentedRowOptions: ReaderHierarchyOptionsTarget? = nil

    init(
        store: AexusWorkspaceStore,
        isPresented: Binding<Bool>,
        rendersHierarchyContentOnly: Bool = false
    ) {
        self.store = store
        self._isPresented = isPresented
        self.rendersHierarchyContentOnly = rendersHierarchyContentOnly
    }

    private var palette: AexusThemePalette { store.palette }
    private var owners: [MindMapNode] {
        store.nodes.filter(\.hasChildMindMap).sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.createdAt < $1.createdAt
        }
    }
    private var scopeTitle: String {
        if let focusID = store.focusedBranchNodeID,
           let node = store.nodes.first(where: { $0.id == focusID }) {
            return node.title.isEmpty ? "焦点分支" : node.title
        }
        guard let ownerID = store.activeChildMindMapOwnerID,
              let owner = store.nodes.first(where: { $0.id == ownerID }) else {
            return "主脑图"
        }
        return owner.title.isEmpty ? "子脑图" : owner.title
    }

    var body: some View {
        Group {
            if rendersHierarchyContentOnly {
                if isPresented {
                    hierarchyPopover
                }
            } else {
                hierarchyTrigger
            }
        }
        .onChange(of: isPresented) { _, presented in
            if !presented {
                presentedRowOptions = nil
            }
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            presentedRowOptions = nil
            isPresented = false
        }
    }

    private var hierarchyTrigger: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: AexusTokens.Spacing.xxs) {
                ReaderIcon(.chevronDown, size: 11)
                    .foregroundStyle(palette.secondaryText.color)
                Text(scopeTitle)
                    .font(AexusTokens.Typography.toolbarItem())
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, AexusTokens.Spacing.xs)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.micro)
                    .fill(isPresented ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .readerSubbarPointingHand()
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            hierarchyPopover
        }
        .contextMenu {
            Button("返回主脑图") {
                store.navigateToChildMindMapScope(nil)
            }
            if store.activeChildMindMapOwnerID != nil {
                Button("返回上级脑图") { store.exitCurrentChildMindMap() }
            }
        }
        .help("脑图层级：\(scopeTitle)")
        .accessibilityLabel("脑图层级：\(scopeTitle)")
        .accessibilityIdentifier("study.mindMapSubToolbar.mainTab")
    }

    private var hierarchyPopover: some View {
        VStack(spacing: 0) {
            HStack {
                ReaderSubbarHoverIconButton(
                    isActive: false,
                    isEnabled: store.activeStudySet != nil,
                    palette: palette,
                    tooltip: "新建子脑图"
                ) {
                    createChildMindMap()
                    isPresented = false
                } icon: {
                    ReaderIcon(.plus, size: 19)
                }
                .accessibilityIdentifier("study.mindMapSubToolbar.newChildTab")
                Spacer()
                Text("脑图层级")
                    .font(AexusTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Color.clear.frame(width: 28, height: 28)
            }
            .padding(.horizontal, AexusTokens.Spacing.sm)
            .frame(height: 38)
            .background(palette.subtleSurface.withOpacity(palette.isDark ? 0.55 : 0.65).color)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ReaderHierarchyMenuRow(
                        store: store,
                        owner: nil,
                        palette: palette,
                        presentedRowOptions: $presentedRowOptions
                    ) {
                        presentedRowOptions = nil
                        isPresented = false
                    }
                    ForEach(owners) { owner in
                        ReaderHierarchyMenuRow(
                            store: store,
                            owner: owner,
                            palette: palette,
                            presentedRowOptions: $presentedRowOptions
                        ) {
                            presentedRowOptions = nil
                            isPresented = false
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: min(320, CGFloat(owners.count + 1) * 36 + 8))
        }
        .frame(width: 280)
        .background(palette.floatingBarBackground.color)
        .presentationBackground(palette.floatingBarBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func createChildMindMap() {
        store.filterCriteria = MindMapFilterCriteria()
        guard let created = store.createNodeInteractive(
            title: "新建子脑图",
            parentID: nil,
            undoActionName: "新建子脑图"
        ) else { return }
        store.convertBranchToChildMindMap(nodeID: created.id)
    }
}

@MainActor
private struct ReaderHierarchyMenuRow: View {
    @ObservedObject var store: AexusWorkspaceStore
    let owner: MindMapNode?
    let palette: AexusThemePalette
    @Binding var presentedRowOptions: ReaderHierarchyOptionsTarget?
    let onNavigate: () -> Void
    private let rendersRowOptionsContentOnly: Bool
    @State private var isHovered = false

    init(
        store: AexusWorkspaceStore,
        owner: MindMapNode?,
        palette: AexusThemePalette,
        presentedRowOptions: Binding<ReaderHierarchyOptionsTarget?>,
        rendersRowOptionsContentOnly: Bool = false,
        onNavigate: @escaping () -> Void
    ) {
        self.store = store
        self.owner = owner
        self.palette = palette
        self._presentedRowOptions = presentedRowOptions
        self.rendersRowOptionsContentOnly = rendersRowOptionsContentOnly
        self.onNavigate = onNavigate
    }

    private var title: String {
        guard let owner else { return "主脑图" }
        return owner.title.isEmpty ? "子脑图" : owner.title
    }
    private var isSelected: Bool {
        store.activeChildMindMapOwnerID == owner?.id
    }
    private var optionsTarget: ReaderHierarchyOptionsTarget {
        if let owner {
            return .child(owner.id)
        }
        return .main
    }
    private var optionsPresentation: Binding<Bool> {
        Binding(
            get: { presentedRowOptions == optionsTarget },
            set: { presented in
                if presented {
                    presentedRowOptions = optionsTarget
                } else if presentedRowOptions == optionsTarget {
                    presentedRowOptions = nil
                }
            }
        )
    }

    var body: some View {
        if rendersRowOptionsContentOnly {
            if presentedRowOptions == optionsTarget {
                rowOptionsPopover
            }
        } else {
            menuRow
        }
    }

    private var menuRow: some View {
        HStack(spacing: 0) {
            Button(action: navigate) {
                HStack(spacing: AexusTokens.Spacing.sm) {
                    if owner != nil {
                        ReaderIcon(.mindMapTree, size: 18)
                            .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                    }
                    Text(title)
                        .font(AexusTokens.Typography.toolbarItem())
                        .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: AexusTokens.Spacing.xs)
                }
                .padding(.leading, AexusTokens.Spacing.lg)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .readerSubbarPointingHand()

            Button {
                optionsPresentation.wrappedValue.toggle()
            } label: {
                ReaderIcon(.ellipsis, size: 18)
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: 30, height: 30)
            .readerSubbarPointingHand()
            .padding(.trailing, AexusTokens.Spacing.xs)
            .help("\(title)的选项")
            .accessibilityLabel("\(title)的选项")
            .popover(isPresented: optionsPresentation, arrowEdge: .trailing) {
                rowOptionsPopover
            }
        }
        .background(isSelected ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
        .overlay(alignment: .bottom) {
            if !isSelected {
                Rectangle()
                    .fill(palette.divider.color.opacity(0.6))
                    .frame(height: AexusTokens.Stroke.hairline)
                    .padding(.leading, owner == nil ? AexusTokens.Spacing.lg : 38)
            }
        }
        .onHover { isHovered = $0 }
        .contextMenu { rowActions }
        .accessibilityElement(children: .contain)
    }

    private var rowOptionsPopover: some View {
        VStack(spacing: 0) {
            ReaderCompactPopoverAction(
                title: owner == nil ? "返回主脑图" : "进入子脑图",
                icon: .mindMapTree,
                palette: palette,
                action: navigate
            )
            if let owner {
                ReaderCompactPopoverAction(
                    title: "编辑卡片",
                    icon: .renamePencil,
                    palette: palette
                ) {
                    editCard(owner)
                }
                ReaderCompactPopoverAction(
                    title: "返回上级脑图",
                    icon: .chevronLeft,
                    palette: palette
                ) {
                    navigateToParent(of: owner)
                }
                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: AexusTokens.Stroke.hairline)
                ReaderCompactPopoverAction(
                    title: "恢复为分支",
                    icon: .mindMapTree,
                    palette: palette
                ) {
                    restoreBranch(owner)
                }
            }
        }
        .padding(.vertical, AexusTokens.Spacing.xs)
        .frame(width: 220)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onExitCommand { presentedRowOptions = nil }
    }

    @ViewBuilder
    private var rowActions: some View {
        Button(owner == nil ? "返回主脑图" : "进入子脑图", action: navigate)
        if let owner {
            Button("编辑卡片") { editCard(owner) }
            Button("返回上级脑图") { navigateToParent(of: owner) }
            Divider()
            Button("恢复为分支") { restoreBranch(owner) }
        }
    }

    private func editCard(_ owner: MindMapNode) {
        presentedRowOptions = nil
        store.enterChildMindMap(ownerNodeID: owner.id)
        store.focusedNodeID = owner.id
        store.selectedNodeIDs = [owner.id]
        store.editingNodeID = owner.id
        store.isCardInspectorOpen = true
        onNavigate()
    }

    private func navigateToParent(of owner: MindMapNode) {
        presentedRowOptions = nil
        store.navigateToChildMindMapScope(owner.childMindMapOwnerID)
        onNavigate()
    }

    private func restoreBranch(_ owner: MindMapNode) {
        presentedRowOptions = nil
        MindMapScopeNavigator.dissolveChildMindMap(ownerNodeID: owner.id, in: store)
        onNavigate()
    }

    private func navigate() {
        presentedRowOptions = nil
        if let owner {
            store.enterChildMindMap(ownerNodeID: owner.id)
        } else {
            store.navigateToChildMindMapScope(nil)
        }
        onNavigate()
    }
}

@MainActor
private struct ReaderCompactPopoverAction: View {
    let title: String
    let icon: ReaderIconKind
    let palette: AexusThemePalette
    var isEnabled = true
    var isSelected = false
    var showsDisclosure = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(icon, size: 16)
                    .frame(width: 18, height: 18)
                Text(title)
                    .font(AexusTokens.Typography.toolbarItem())
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: AexusTokens.Spacing.xs)
                if isSelected {
                    ReaderIcon(.checkmark, size: 12)
                        .foregroundStyle(palette.accent.color)
                } else if showsDisclosure {
                    ReaderIcon(.chevronRight, size: 11)
                        .foregroundStyle(palette.secondaryText.color)
                }
            }
            .foregroundStyle(isEnabled ? palette.primaryText.color : palette.mutedText.color)
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(isEnabled && isHovered ? palette.hoverFill.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = isEnabled && $0 }
        .readerSubbarPointingHand(isEnabled)
        .accessibilityLabel(title)
    }
}

// MARK: - Plain Native Filter Rows and Shared Icon Buttons

@MainActor
private struct ReaderFilterListRow: View {
    let title: String
    let isSelected: Bool
    let palette: AexusThemePalette
    var swatchIndex: Int? = nil
    var count: Int? = nil
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 16)
                    .foregroundStyle(isSelected ? palette.accent.color : palette.mutedText.color)
                if let swatchIndex {
                    ReaderSwatchDot(
                        colorIndex: swatchIndex,
                        size: 14,
                        isSelected: false,
                        onDarkSurface: palette.isDark
                    )
                }
                Text(title)
                    .font(AexusTokens.Typography.toolbarItem())
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: AexusTokens.Spacing.xs)
                if let count {
                    Text("\(count)")
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                }
            }
            .padding(.horizontal, AexusTokens.Spacing.lg)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(isHovered ? palette.hoverFill.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .readerSubbarPointingHand()
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }
}

@MainActor
private struct ReaderSubbarHoverIconButton<Icon: View>: View {
    let isActive: Bool
    let isEnabled: Bool
    let palette: AexusThemePalette
    let tooltip: String
    let action: () -> Void
    let icon: Icon
    @State private var isHovered = false

    init(
        isActive: Bool,
        isEnabled: Bool = true,
        palette: AexusThemePalette,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.isActive = isActive
        self.isEnabled = isEnabled
        self.palette = palette
        self.tooltip = tooltip
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            icon
                .foregroundStyle(
                    isActive ? palette.accent.color
                        : (isHovered ? palette.primaryText.color : palette.secondaryText.color)
                )
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.micro)
                        .fill(isActive ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
                )
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.38)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = isEnabled && $0 }
        .animation(.easeOut(duration: 0.10), value: isHovered)
        .readerSubbarPointingHand(isEnabled)
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

private extension MindMapLayoutStyle {
    var readerMenuLabel: String {
        switch self {
        case .treeRight: return ReaderStrings.MindMap.layoutClassicTree
        case .framework: return ReaderStrings.MindMap.layoutFramework
        case .treeDown: return ReaderStrings.MindMap.layoutBalancedDown
        case .radial: return ReaderStrings.MindMap.layoutRadial
        case .freeform: return ReaderStrings.MindMap.layoutFreeform
        }
    }
}
