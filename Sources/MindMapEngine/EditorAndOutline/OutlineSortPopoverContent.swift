import SwiftUI
import MarginCore

/// The live outline sort popover, shared with offscreen snapshot hosting.
@MainActor
struct OutlineSortPopoverContent: View {
    @ObservedObject private var store: MarginWorkspaceStore
    @Binding private var sortMode: OutlineSortMode
    private let onSetCollapsed: ((Bool) -> Void)?
    private let onSelect: () -> Void

    init(
        store: MarginWorkspaceStore,
        sortMode: Binding<OutlineSortMode>,
        onSetCollapsed: ((Bool) -> Void)? = nil,
        onSelect: @escaping () -> Void = {}
    ) {
        self.store = store
        self._sortMode = sortMode
        self.onSetCollapsed = onSetCollapsed
        self.onSelect = onSelect
    }

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("大纲排列方式")
                .font(MarginTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.bottom, MarginTokens.Spacing.xxs)

            OutlinePopoverRowButton(title: "全部展开", isSelected: false, palette: palette) {
                setCollapsed(false)
            } leadingIcon: {
                MN4OutlineExpandCollapseGlyph(expandAll: true, size: 13)
            }
            OutlinePopoverRowButton(title: "全部折叠", isSelected: false, palette: palette) {
                setCollapsed(true)
            } leadingIcon: {
                MN4OutlineExpandCollapseGlyph(expandAll: false, size: 13)
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .padding(.vertical, MarginTokens.Spacing.xxs)

            ForEach(OutlineSortMode.allCases, id: \.self) { mode in
                let selected = (sortMode == mode)
                OutlinePopoverRowButton(
                    title: mode.displayTitle,
                    isSelected: selected,
                    palette: palette
                ) {
                    sortMode = mode
                    onSelect()
                } leadingIcon: {
                    MarginMN4Icon(mode.mn4IconKind, size: 13, lineWidth: 1.35)
                }
            }
        }
        .padding(MarginTokens.Spacing.sm)
        .frame(width: 184)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func setCollapsed(_ collapsed: Bool) {
        if let onSetCollapsed {
            onSetCollapsed(collapsed)
        } else {
            // Standalone hosts use the same mutation path as the live outline.
            OutlineCollapseActions.apply(
                in: store,
                rows: OutlineTreeFlattener.expandedRows(
                    allNodes: store.nodes,
                    activeChildMapOwnerID: store.activeChildMindMapOwnerID,
                    focusedBranchNodeID: store.focusedBranchNodeID
                ),
                actionName: collapsed ? "全部折叠大纲" : "全部展开大纲"
            ) { _ in collapsed }
        }
        onSelect()
    }
}

/// A mounted owner provides the same initial selection as a fresh OutlineStudioView.
@MainActor
struct OutlineSortPopoverSnapshotContent: View {
    @ObservedObject private var store: MarginWorkspaceStore
    @State private var sortMode: OutlineSortMode = .manualOrder

    init(store: MarginWorkspaceStore) {
        self.store = store
    }

    var body: some View {
        OutlineSortPopoverContent(store: store, sortMode: $sortMode)
    }
}
