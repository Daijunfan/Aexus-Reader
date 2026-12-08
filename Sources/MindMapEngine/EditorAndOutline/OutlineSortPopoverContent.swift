import SwiftUI
import AexusCore

/// The live outline sort popover, shared with offscreen snapshot hosting.
@MainActor
struct OutlineSortPopoverContent: View {
    @ObservedObject private var store: AexusWorkspaceStore
    @Binding private var sortMode: OutlineSortMode
    private let onSetCollapsed: ((Bool) -> Void)?
    private let onSelect: () -> Void

    init(
        store: AexusWorkspaceStore,
        sortMode: Binding<OutlineSortMode>,
        onSetCollapsed: ((Bool) -> Void)? = nil,
        onSelect: @escaping () -> Void = {}
    ) {
        self.store = store
        self._sortMode = sortMode
        self.onSetCollapsed = onSetCollapsed
        self.onSelect = onSelect
    }

    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("大纲排列方式")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, AexusTokens.Spacing.sm)
                .padding(.bottom, AexusTokens.Spacing.xxs)

            OutlinePopoverRowButton(title: "全部展开", isSelected: false, palette: palette) {
                setCollapsed(false)
            } leadingIcon: {
                ReaderOutlineExpandCollapseGlyph(expandAll: true, size: 13)
            }
            OutlinePopoverRowButton(title: "全部折叠", isSelected: false, palette: palette) {
                setCollapsed(true)
            } leadingIcon: {
                ReaderOutlineExpandCollapseGlyph(expandAll: false, size: 13)
            }
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)
                .padding(.vertical, AexusTokens.Spacing.xxs)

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
                    ReaderIcon(mode.readerIconKind, size: 13, lineWidth: 1.35)
                }
            }
        }
        .padding(AexusTokens.Spacing.sm)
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
    @ObservedObject private var store: AexusWorkspaceStore
    @State private var sortMode: OutlineSortMode = .manualOrder

    init(store: AexusWorkspaceStore) {
        self.store = store
    }

    var body: some View {
        OutlineSortPopoverContent(store: store, sortMode: $sortMode)
    }
}
