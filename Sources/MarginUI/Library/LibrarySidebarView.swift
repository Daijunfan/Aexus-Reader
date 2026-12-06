import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarginCore

// MARK: - Library Sidebar Filter State

enum LibrarySmartCollection: String, Equatable, Sendable {
    case all
    case pinned
    case recent
    case uncategorized
}

// MARK: - Window Drag Region for the 72pt Library Sidebar Header

private struct MN4SidebarHeaderWindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        SidebarHeaderDraggableNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class SidebarHeaderDraggableNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
                return
            }
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Semantic Sidebar Colors for the Five Themes

private struct MN4SidebarSurfacePalette {
    let preset: ThemePreset
    let palette: MarginThemePalette

    var background: Color { palette.sidebarBackground.color }
    var selectedPill: Color { palette.sidebarSelectionPill.color }
    var activeTint: Color {
        // Aligns cleanly with the unified 5-theme palette accent (including softGray #72B2FF).
        palette.accent.color
    }
    var hoverPill: Color { palette.hoverFill.color }
    var rowText: Color { palette.primaryText.color }
    var iconIdle: Color { palette.secondaryText.color }
    var sectionHeader: Color { palette.mutedText.color }
    var countPillBg: Color { palette.subtleSurface.color }
    var countPillText: Color { palette.secondaryText.color }
    var activeCountPillBg: Color { palette.selectionFill.color }
    var urgentBadgeBg: Color { palette.statusDanger.color }
    var urgentBadgeText: Color { palette.statusWarning.color }
    var sectionDivider: Color { palette.divider.color }
    var composerSurface: Color { palette.cardBackground.color }
    var popoverSurface: Color { palette.floatingBarBackground.color }
    var popoverCardFill: Color { palette.subtleSurface.color }
}

// MARK: - 1:1 MarginNote 4 Full-Height Left Navigation Sidebar

struct LibrarySidebarView: View {
    @ObservedObject var store: MarginWorkspaceStore
    @Binding var isSidebarVisible: Bool
    @Binding var smartCollection: LibrarySmartCollection
    @Binding var expandedFolderIDs: Set<String>
    @Binding var isThemePopoverShown: Bool
    var isWindowFullScreen: Bool = false
    var onRequestNewStudySet: () -> Void
    var onRequestRenameFolder: (CategoryFolder) -> Void
    var onNavigate: () -> Void = {}
    var selectedUtility: LibraryUtilitySection?
    var onShowUtility: (LibraryUtilitySection) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCreatingFolder = false
    @State private var newFolderParentID: String? = nil
    @State private var newFolderName: String = ""
    @State private var renamingTagTarget: String? = nil
    @State private var renamingTagDraft: String = ""
    @State private var isCategoriesExpanded: Bool = true
    @State private var isTagsExpanded: Bool = true
    @State private var showsTagsSection: Bool = true
    @State private var isCreatingCategory = false
    @State private var newCategoryParentName: String?
    @State private var isRecentExpanded: Bool = true
    @State private var dropTargetedFolderID: String? = nil
    @State private var isStudySetsRootDropTargeted: Bool = false
    @State private var isRootDropTargeted: Bool = false
    @State private var isTrashDropTargeted: Bool = false
    @State private var hoveredRowKey: String? = nil
    @FocusState private var isFolderComposerFocused: Bool
    @FocusState private var isTagRenameFocused: Bool

    /// Strict mathematical single-selection state — guarantees ZERO double highlight across the sidebar.
    private enum SidebarActiveTarget: Equatable {
        case utility(LibraryUtilitySection)
        case trash
        case recent
        case tag(String)
        case folder(String)
        case mode(WorkspaceMode)
    }

    private var activeSelection: SidebarActiveTarget {
        if let selectedUtility { return .utility(selectedUtility) }
        if store.showingTrash {
            return .trash
        }
        if let tag = store.selectedTag {
            return .tag(tag)
        }
        if let folderID = store.selectedFolderID {
            return .folder(folderID)
        }
        if smartCollection == .recent {
            return .recent
        }
        return .mode(store.workspaceMode)
    }

    private var palette: MarginThemePalette { store.palette }
    private var sb: MN4SidebarSurfacePalette { MN4SidebarSurfacePalette(preset: store.theme, palette: palette) }

    /// Exact MarginNote 4 Mac sidebar scale backed by `LibraryChromeTokens`.
    private let primaryRowHeight: CGFloat = LibraryChromeTokens.sidebarPrimaryRowHeight
    private let rowHeight: CGFloat = LibraryChromeTokens.sidebarRowHeight
    private let tagRowHeight: CGFloat = LibraryChromeTokens.sidebarTagRowHeight
    private let rowHorizontalPadding: CGFloat = LibraryChromeTokens.sidebarSectionLeadingPadding
    private let rowPillInset: CGFloat = LibraryChromeTokens.sidebarPillOuterInset
    private let rowInnerHorizontalPadding: CGFloat = LibraryChromeTokens.sidebarPillInnerPadding
    private let rowCornerRadius: CGFloat = LibraryChromeTokens.sidebarRowCornerRadius
    private let compactRowCornerRadius: CGFloat = LibraryChromeTokens.sidebarRowCornerRadius
    private let iconSize: CGFloat = LibraryChromeTokens.sidebarIconSize
    private let compactIconSize: CGFloat = LibraryChromeTokens.sidebarCompactIconSize
    private let iconSlotSize: CGFloat = LibraryChromeTokens.sidebarIconSlotSize
    private let iconLineWidthIdle: CGFloat = 1.50
    private let iconLineWidthSelected: CGFloat = 1.58

    private var activeDocsCount: Int {
        store.documents.filter { !$0.isTrashed }.count
    }

    private var activeStudySetsCount: Int {
        store.studySets.filter { !$0.isTrashed }.count
    }

    private var validStudySetIDSet: Set<String> {
        Set(store.studySets.filter { !$0.isTrashed }.map(\.id))
    }

    private var totalActiveCardsCount: Int {
        let valid = validStudySetIDSet
        return store.allFlashcards.filter { valid.contains($0.studySetID) }.count
    }

    private var dueCardsCount: Int {
        let now = Date()
        let valid = validStudySetIDSet
        return store.allFlashcards.filter { valid.contains($0.studySetID) && $0.dueAt <= now }.count
    }

    private var trashTotalCount: Int {
        store.documents.filter(\.isTrashed).count + store.studySets.filter(\.isTrashed).count
    }

    private var weightedTags: [(tag: String, count: Int, depth: Int)] {
        let categories = store.libraryCategories
        var taggedItems: [String: Set<String>] = [:]
        func collect(_ rawTags: [String], itemID: String) {
            for tag in Set(MarginWorkspaceStore.normalizeTagList(rawTags)) {
                taggedItems[tag, default: []].insert(itemID)
            }
        }
        for document in store.documents where !document.isTrashed {
            collect(document.tags, itemID: "document:\(document.id)")
        }
        for studySet in store.studySets where !studySet.isTrashed {
            collect(studySet.tags, itemID: "study:\(studySet.id)")
        }
        let valid = validStudySetIDSet
        for card in store.allFlashcards where valid.contains(card.studySetID) {
            collect(card.tags, itemID: "card:\(card.id)")
        }
        return MarginLibraryCategoryCatalog.outline(categories).map { entry in
            let scope = MarginLibraryCategoryCatalog.descendantNames(of: entry.category.name, in: categories)
            let itemIDs = scope.reduce(into: Set<String>()) { $0.formUnion(taggedItems[$1, default: []]) }
            return (entry.category.name, itemIDs.count, entry.depth)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sidebarTrafficLightTopBar
                .zIndex(10)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    primaryModesGroup
                    Rectangle()
                        .fill(sb.sectionDivider)
                        .frame(height: MarginTokens.Stroke.hairline)
                        .padding(.horizontal, rowHorizontalPadding)
                        .padding(.vertical, MarginTokens.Spacing.sm)
                    VStack(alignment: .leading, spacing: LibraryChromeTokens.sidebarRowSpacing) {
                        utilityRow(.versions, title: "版本库", symbol: "clock.arrow.circlepath", shortcutHint: "⌘4")
                            .keyboardShortcut("4", modifiers: .command)
                        utilityRow(.backups, title: "备份与恢复", symbol: "externaldrive", shortcutHint: "⌘5")
                            .keyboardShortcut("5", modifiers: .command)
                    }

                    if showsTagsSection {
                        tagsCollapsibleSection
                            .padding(.top, LibraryChromeTokens.sidebarSectionTopGap)
                    }
                }
                .padding(.top, 18)
                .padding(.bottom, 16)
            }
            .clipped()
            .zIndex(0)

            if store.showingTrash || trashTotalCount > 0 {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(sb.sectionDivider)
                        .frame(height: MarginTokens.Stroke.hairline)
                        .padding(.horizontal, rowHorizontalPadding)
                    trashRow
                        .padding(.vertical, MarginTokens.Spacing.xs)
                }
                .background(sb.background)
                .zIndex(5)
            }
        }
        .frame(width: MainLibraryShellView.v7SidebarWidth)
        .background(sb.background)
        .onAppear { revealSelectedSidebarScope() }
        .onChange(of: store.selectedFolderID) { _, _ in revealSelectedSidebarScope() }
        .onChange(of: store.selectedTag) { _, _ in revealSelectedSidebarScope() }
        .sheet(isPresented: $isCreatingCategory) {
            LibraryCreateCategorySheet(store: store, parentName: newCategoryParentName) { _ in
                showsTagsSection = true
                isTagsExpanded = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mn4.library.sidebar")
    }

    // MARK: - Native title area and local navigation menu

    private var sidebarTrafficLightTopBar: some View {
        let safeTopHeight: CGFloat = isWindowFullScreen ? 0 : MainLibraryShellView.v7SidebarTrafficLightSafeHeight
        return VStack(spacing: 0) {
            if safeTopHeight > 0 {
                MN4SidebarHeaderWindowDragHandle()
                    .frame(height: safeTopHeight)
            }

            ZStack {
                MN4SidebarHeaderWindowDragHandle()

                HStack(spacing: 8) {
                    Button {
                        withAnimation(MarginMotion.resolve(MarginMotion.panelSpring, reduceMotion: reduceMotion)) {
                            isSidebarVisible = false
                        }
                    } label: {
                        MarginMN4Icon(.sidebarToggleWithMenu, size: 19, lineWidth: 1.50)
                            .foregroundStyle(sb.iconIdle)
                            .frame(width: 30, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MarginTactileButtonStyle(palette: palette))
                    .mn4LiveTestableControl(id: "mn4.sidebar.toggle", label: "收起边栏") {
                        withAnimation(MarginMotion.resolve(MarginMotion.panelSpring, reduceMotion: reduceMotion)) {
                            isSidebarVisible = false
                        }
                    }
                    .help("收起边栏")
                    .accessibilityLabel("收起边栏")
                    .accessibilityIdentifier("mn4.sidebar.toggle")

                    Spacer(minLength: 8)

                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 210,
                        controlID: "mn4.sidebar.libraryMenu",
                        controlLabel: "书库菜单",
                        sections: {
                            [
                                MN4PopoverMenuSection(id: "create", items: [
                                    MN4PopoverMenuItem(id: "newStudySet", title: "新建学习集…", iconKind: .libraryAddStudySet) {
                                        onRequestNewStudySet()
                                    },
                                    MN4PopoverMenuItem(id: "importDocs", title: "导入本地文档…", iconKind: .importDocument) {
                                        LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: store.selectedFolderID)
                                    },
                                    MN4PopoverMenuItem(id: "newFolder", title: "新建文件夹…", iconKind: .libraryFolderPlus) {
                                        isCategoriesExpanded = true
                                        beginCreateFolder(parentID: store.selectedFolderID)
                                    }
                                ]),
                                MN4PopoverMenuSection(id: "nav", items: [
                                    MN4PopoverMenuItem(id: "recent", title: "最近打开的文档", iconKind: .libraryDocuments) {
                                        onNavigate()
                                        store.openLibrary(section: .documents)
                                        store.showingTrash = false
                                        store.selectedFolderID = nil
                                        store.selectedTag = nil
                                        smartCollection = .recent
                                    },
                                    MN4PopoverMenuItem(id: "newTag", title: "新建标签…", iconKind: .libraryTag) {
                                        newCategoryParentName = nil
                                        isCreatingCategory = true
                                    },
                                    MN4PopoverMenuItem(id: "showTags", title: "显示标签栏", iconKind: .libraryTag, isSelected: showsTagsSection, isToggle: true) {
                                        showsTagsSection.toggle()
                                    },
                                    MN4PopoverMenuItem(id: "trash", title: "回收站", iconKind: .libraryTrash) {
                                        onNavigate()
                                        store.openLibrary(section: store.workspaceMode)
                                        store.showingTrash = true
                                        store.selectedFolderID = nil
                                        store.selectedTag = nil
                                        smartCollection = .all
                                    }
                                ]),
                                MN4PopoverMenuSection(id: "settings", items: [
                                    MN4PopoverMenuItem(
                                        id: "themes",
                                        title: "界面主题",
                                        iconKind: .colorPalette,
                                        children: [
                                            MN4PopoverMenuSection(id: "themeList", items: ThemePreset.canonicalPickerOrder.map { preset in
                                                MN4PopoverMenuItem(
                                                    id: "theme.\(preset.rawValue)",
                                                    title: preset.canonicalShortTitle,
                                                    isSelected: store.theme == preset
                                                ) { store.theme = preset }
                                            })
                                        ]
                                    ),
                                    MN4PopoverMenuItem(id: "themeSettings", title: "界面设置…", iconKind: .librarySettings) {
                                        isThemePopoverShown = true
                                    },
                                    MN4PopoverMenuItem(id: "shortcuts", title: "快捷键指南", shortcut: "⌘/", iconKind: .commandKey) {
                                        store.isOmniSearchPresented = false
                                        store.isShortcutHUDPresented = true
                                    }
                                ])
                            ]
                        }
                    ) {
                        MarginMN4Icon(.menuBars, size: 18, lineWidth: 1.50)
                            .foregroundStyle(sb.iconIdle)
                            .frame(width: 28, height: 28)
                    }
                    .help("书库菜单")
                    .accessibilityLabel("书库菜单")
                    .accessibilityIdentifier("mn4.sidebar.libraryMenu")
                    .popover(isPresented: $isThemePopoverShown, arrowEdge: .bottom) {
                        LibrarySettingsPopoverView(store: store, isPresented: $isThemePopoverShown)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 12)
                .frame(height: MainLibraryShellView.v7TopBarHeight)
            }
            .frame(height: MainLibraryShellView.v7TopBarHeight)
        }
        .frame(height: safeTopHeight + MainLibraryShellView.v7TopBarHeight)
        .background(sb.background, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(sb.sectionDivider)
                .frame(height: MarginTokens.Stroke.hairline)
        }
    }

    // MARK: - Official manual hierarchy: study sets, documents, review

    private func sidebarSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: LibraryChromeTokens.sidebarSectionHeaderFontSize, weight: .regular))
            .foregroundStyle(sb.sectionHeader.opacity(store.theme == .lightWhite ? 0.55 : 1.0))
            .padding(.horizontal, rowHorizontalPadding)
            .frame(height: LibraryChromeTokens.sidebarSectionHeaderHeight, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func utilityRow(_ section: LibraryUtilitySection, title: String, symbol: String, shortcutHint: String) -> some View {
        let isHighlighted = (activeSelection == .utility(section))
        let rowKey = "utility-\(section.rawValue)"
        let isHovered = (hoveredRowKey == rowKey)

        return Button {
            withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                onShowUtility(section)
            }
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Image(systemName: symbol)
                    .font(.system(size: compactIconSize, weight: isHighlighted ? .semibold : .regular))
                    .foregroundStyle(isHighlighted ? sb.activeTint : sb.iconIdle)
                    .frame(width: iconSlotSize, height: iconSlotSize)

                Text(title)
                    .font(.system(size: LibraryChromeTokens.sidebarRowFontSize, weight: isHighlighted ? .medium : .regular))
                    .foregroundStyle(isHighlighted ? sb.activeTint : sb.rowText)
                    .lineLimit(1)

                Spacer(minLength: MarginTokens.Spacing.xxs)
            }
            .padding(.horizontal, rowInnerHorizontalPadding)
            .frame(height: rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isHighlighted ? sb.selectedPill : (isHovered ? sb.hoverPill : Color.clear))
            )
            .padding(.horizontal, rowPillInset)
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredRowKey = h ? rowKey : (hoveredRowKey == rowKey ? nil : hoveredRowKey) }
        .marginPointingHand()
        .help("\(title) (\(shortcutHint))")
        .accessibilityLabel(title)
        .accessibilityIdentifier("library.sidebar." + section.rawValue)
    }

    private var primaryModesGroup: some View {
        VStack(alignment: .leading, spacing: LibraryChromeTokens.sidebarRowSpacing) {
            sidebarSectionTitle("学习集")
                .padding(.bottom, 12)

            sidebarPrimaryModeRow(
                mode: .studySets,
                title: "学习集库",
                iconKind: .libraryStudySets,
                count: activeStudySetsCount,
                urgentBadge: false,
                tooltip: "学习集 (⌘2)",
                rowKey: "mode-studysets",
                accessibilityID: "mn4.sidebar.row.studysets"
            )
            .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isStudySetsRootDropTargeted) { providers in
                LibraryImportExportCoordinator.handleDropProviders(providers, store: store, targetFolderID: nil)
            }
            .overlay {
                Rectangle()
                    .strokeBorder(isStudySetsRootDropTargeted ? sb.activeTint : Color.clear, lineWidth: MarginTokens.Stroke.card)
                    .allowsHitTesting(false)
            }

            if !recentStudySets.isEmpty {
                recentStudySetsSection
                    .padding(.top, 8)
            }

            sidebarSectionTitle("文档")
                .padding(.top, 36)

            sidebarPrimaryModeRow(
                mode: .documents,
                title: "分类",
                iconKind: .libraryDocuments,
                count: activeDocsCount,
                urgentBadge: false,
                tooltip: "全部文档 (⌘1)",
                rowKey: "mode-docs",
                accessibilityID: "mn4.sidebar.row.documents"
            )
            .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isRootDropTargeted) { providers in
                LibraryImportExportCoordinator.handleDropProviders(providers, store: store, targetFolderID: nil)
            }
            .overlay {
                Rectangle()
                    .strokeBorder(isRootDropTargeted ? sb.activeTint : Color.clear, lineWidth: MarginTokens.Stroke.card)
                    .allowsHitTesting(false)
            }

            foldersTreeSection

            sidebarSectionTitle("复习")
                .padding(.top, 20)

            sidebarPrimaryModeRow(
                mode: .review,
                title: "复习卡片组",
                iconKind: .libraryReview,
                count: dueCardsCount > 0 ? dueCardsCount : totalActiveCardsCount,
                urgentBadge: dueCardsCount > 0,
                tooltip: dueCardsCount > 0 ? "复习 (⌘3)，\(dueCardsCount) 张到期" : "复习 (⌘3)",
                rowKey: "mode-review",
                accessibilityID: "mn4.sidebar.row.review"
            )
        }
    }

    private func sidebarPrimaryModeRow(
        mode: WorkspaceMode,
        title: String,
        iconKind: MarginMN4IconKind,
        count: Int,
        urgentBadge: Bool,
        tooltip: String,
        rowKey: String,
        accessibilityID: String
    ) -> some View {
        let isHighlighted = (activeSelection == .mode(mode))
        let isHovered = (hoveredRowKey == rowKey)

        return Button {
            onNavigate()
            withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                store.openLibrary(section: mode)
                store.showingTrash = false
                store.selectedFolderID = nil
                store.selectedTag = nil
                smartCollection = .all
            }
        } label: {
            HStack(spacing: 8) {
                MarginMN4Icon(iconKind, size: iconSize, lineWidth: isHighlighted ? iconLineWidthSelected : iconLineWidthIdle)
                    .foregroundStyle(isHighlighted ? sb.activeTint : sb.iconIdle)
                    .frame(width: iconSlotSize, height: iconSlotSize)

                Text(title)
                    .font(.system(size: LibraryChromeTokens.sidebarRowFontSize, weight: isHighlighted ? .medium : .regular))
                    .foregroundStyle(isHighlighted ? sb.activeTint : sb.rowText)
                    .lineLimit(1)

                Spacer(minLength: MarginTokens.Spacing.xxs)
            }
            .padding(.horizontal, rowInnerHorizontalPadding)
            .frame(height: primaryRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isHighlighted ? sb.selectedPill : (isHovered ? sb.hoverPill : Color.clear))
            )
            .padding(.horizontal, rowPillInset)
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredRowKey = h ? rowKey : (hoveredRowKey == rowKey ? nil : hoveredRowKey) }
        .marginPointingHand()
        .help(tooltip)
        .accessibilityValue(urgentBadge ? "\(count) 张待复习" : "\(count) 项")
        .accessibilityIdentifier(accessibilityID)
    }

    private var recentStudySets: [StudySet] {
        Array(store.studySets.filter { !$0.isTrashed }.sorted { $0.updatedAt > $1.updatedAt }.prefix(2))
    }

    private var recentStudySetsSection: some View {
        let isSelected = activeSelection == .recent && store.workspaceMode == .studySets
        let isHeaderHovered = (hoveredRowKey == "recent-header")

        return VStack(spacing: LibraryChromeTokens.sidebarRowSpacing) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Button {
                    withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                        isRecentExpanded.toggle()
                    }
                } label: {
                    sidebarDisclosure(isExpanded: isRecentExpanded)
                        .frame(width: 14, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(recentStudySets.isEmpty)
                .help(isRecentExpanded ? "收起最近学习集" : "展开最近学习集")

                Button {
                    onNavigate()
                    store.openLibrary(section: .studySets)
                    store.showingTrash = false
                    store.selectedFolderID = nil
                    store.selectedTag = nil
                    smartCollection = .recent
                } label: {
                    HStack {
                        Text("最近")
                            .font(.system(size: LibraryChromeTokens.sidebarRowFontSize, weight: isSelected ? .medium : .regular))
                        Spacer(minLength: 0)
                    }
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mn4.sidebar.row.recent")
            }
            .foregroundStyle(isSelected ? sb.activeTint : sb.rowText)
            .padding(.horizontal, rowInnerHorizontalPadding)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isSelected ? sb.selectedPill : (isHeaderHovered ? sb.hoverPill : Color.clear))
            )
            .padding(.horizontal, rowPillInset)
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHeaderHovered)
            .onHover { h in hoveredRowKey = h ? "recent-header" : (hoveredRowKey == "recent-header" ? nil : hoveredRowKey) }
            .marginPointingHand()

            if isRecentExpanded {
                ForEach(recentStudySets) { studySet in
                    let key = "recent-study-\(studySet.id)"
                    Button {
                        onNavigate()
                        store.openStudySet(studySet)
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            MarginMN4Icon(.libraryStudySets, size: compactIconSize, lineWidth: iconLineWidthIdle)
                                .foregroundStyle(sb.iconIdle)
                                .frame(width: iconSlotSize, height: iconSlotSize)
                            Text(studySet.title)
                                .font(.system(size: LibraryChromeTokens.sidebarSubRowFontSize, weight: .regular))
                                .foregroundStyle(sb.rowText)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, LibraryChromeTokens.sidebarNestedBaseIndent)
                        .padding(.trailing, rowInnerHorizontalPadding)
                        .frame(height: rowHeight)
                        .background(
                            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                                .fill(hoveredRowKey == key ? sb.hoverPill : Color.clear)
                        )
                        .padding(.horizontal, rowPillInset)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { h in hoveredRowKey = h ? key : (hoveredRowKey == key ? nil : hoveredRowKey) }
                    .marginPointingHand()
                    .help("打开学习集「\(studySet.title)」")
                }
            }
        }
    }

    private func sidebarDisclosure(isExpanded: Bool) -> some View {
        MarginMN4Icon(.chevronDown, size: 11, lineWidth: 1.55)
            .foregroundStyle(sb.iconIdle)
            .frame(width: 12, height: 12)
            .rotationEffect(.degrees(isExpanded ? 0 : -90))
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isExpanded)
            .accessibilityHidden(true)
    }

    // MARK: - 3. Collapsible Multi-Level Folder Tree (`文件夹`)

    private var foldersTreeSection: some View {
        let isFoldersHeaderHovered = (hoveredRowKey == "folders-header")
        return VStack(alignment: .leading, spacing: LibraryChromeTokens.sidebarRowSpacing) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                Button {
                    withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                        isCategoriesExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        sidebarDisclosure(isExpanded: isCategoriesExpanded)
                            .frame(width: 14, height: 14)
                        Text("文件夹")
                            .font(.system(size: LibraryChromeTokens.sidebarRowFontSize, weight: .regular))
                            .foregroundStyle(sb.rowText)
                        Spacer(minLength: 0)
                    }
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .marginPointingHand()
                .help(isCategoriesExpanded ? "收起文件夹" : "展开文件夹")

                Button {
                    isCategoriesExpanded = true
                    beginCreateFolder(parentID: nil)
                } label: {
                    MarginMN4Icon(.plus, size: 12)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(MarginTactileButtonStyle(palette: palette))
                .foregroundStyle(sb.sectionHeader)
                .help("新建文件夹")
                .accessibilityLabel("新建文件夹")
                .accessibilityIdentifier("mn4.sidebar.folder.createButton")

                MN4CustomPopoverButton(
                    palette: palette,
                    arrowEdge: .bottom,
                    minWidth: 184,
                    items: {
                        var items: [MN4PopoverMenuItem] = [
                            MN4PopoverMenuItem(id: "folder.new", title: "新建文件夹…", iconKind: .libraryFolderPlus) {
                                isCategoriesExpanded = true
                                beginCreateFolder(parentID: nil)
                            }
                        ]
                        if let parentID = store.selectedFolderID {
                            items.append(MN4PopoverMenuItem(id: "folder.newSub", title: "新建子文件夹…", iconKind: .libraryFolderPlus) {
                                isCategoriesExpanded = true
                                beginCreateFolder(parentID: parentID)
                            })
                        }
                        items.append(MN4PopoverMenuItem(id: "folder.import", title: "导入到当前文件夹…", iconKind: .importDocument) {
                            LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: store.selectedFolderID)
                        })
                        return items
                    }
                ) {
                    MarginMN4Icon(.ellipsis, size: 14, lineWidth: 1.50)
                        .foregroundStyle(sb.iconIdle)
                        .frame(width: 24, height: 26)
                }
                .fixedSize()
                .help("文件夹操作")
                .accessibilityLabel("文件夹操作")
            }
            .padding(.horizontal, rowInnerHorizontalPadding)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(isFoldersHeaderHovered ? sb.hoverPill : Color.clear)
            )
            .padding(.horizontal, rowPillInset)
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isFoldersHeaderHovered)
            .onHover { h in hoveredRowKey = h ? "folders-header" : (hoveredRowKey == "folders-header" ? nil : hoveredRowKey) }
            .accessibilityIdentifier("mn4.sidebar.section.folders")

            if isCategoriesExpanded {
                if isCreatingFolder {
                    inlineNewFolderComposer
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                }

                let rootFolders = childFolders(of: nil)
                if rootFolders.isEmpty && !isCreatingFolder {
                    let isEmptyHovered = (hoveredRowKey == "empty-new-folder")
                    Button {
                        beginCreateFolder(parentID: nil)
                    } label: {
                        HStack(spacing: 8) {
                            MarginMN4Icon(.libraryFolderPlus, size: compactIconSize, lineWidth: iconLineWidthIdle)
                                .foregroundStyle(isEmptyHovered ? sb.activeTint : sb.iconIdle)
                                .frame(width: iconSlotSize, height: iconSlotSize)
                            Text("新建文件夹")
                                .font(.system(size: LibraryChromeTokens.sidebarSubRowFontSize, weight: .regular))
                                .foregroundStyle(isEmptyHovered ? sb.activeTint : sb.sectionHeader)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, LibraryChromeTokens.sidebarNestedBaseIndent)
                        .padding(.trailing, rowInnerHorizontalPadding)
                        .frame(height: rowHeight)
                        .background(
                            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                                .fill(isEmptyHovered ? sb.hoverPill : Color.clear)
                        )
                        .padding(.horizontal, rowPillInset)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { h in hoveredRowKey = h ? "empty-new-folder" : (hoveredRowKey == "empty-new-folder" ? nil : hoveredRowKey) }
                    .marginPointingHand()
                    .accessibilityIdentifier("mn4.sidebar.folder.emptyCreateButton")
                } else {
                    ForEach(rootFolders) { folder in
                        AnyView(renderFolderBranch(folder: folder, depth: 0))
                    }
                }
            }
        }
    }

    private var inlineNewFolderComposer: some View {
        HStack(spacing: MarginTokens.Spacing.xs) {
            MarginMN4Icon(.libraryFolder, size: iconSize, lineWidth: iconLineWidthSelected)
                .foregroundStyle(sb.activeTint)
                .frame(width: iconSlotSize, height: iconSlotSize)

            TextField(newFolderParentID == nil ? "新建文件夹" : "新建子文件夹", text: $newFolderName)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(sb.rowText)
                .focused($isFolderComposerFocused)
                .onSubmit {
                    commitCreateFolder()
                }
                .onExitCommand {
                    isCreatingFolder = false
                    newFolderName = ""
                    isFolderComposerFocused = false
                }

            Button("确定") { commitCreateFolder() }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(sb.activeTint)

            Button {
                isCreatingFolder = false
                newFolderName = ""
            } label: {
                MarginMN4Icon(.closeCross, size: 12, lineWidth: 1.5)
                    .foregroundStyle(sb.sectionHeader)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, rowHorizontalPadding)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                .fill(sb.composerSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                        .strokeBorder(sb.activeTint, lineWidth: MarginTokens.Stroke.hairline)
                )
        )
    }

    private func revealSelectedSidebarScope() {
        if store.selectedTag != nil {
            showsTagsSection = true
            isTagsExpanded = true
        }
        guard store.selectedFolderID != nil else { return }
        isCategoriesExpanded = true
        var cursor = store.selectedFolderID
        var visited: Set<String> = []
        while let folderID = cursor, visited.insert(folderID).inserted {
            guard let folder = store.folders.first(where: { $0.id == folderID }) else { break }
            cursor = folder.parentID
            if let parentID = cursor {
                expandedFolderIDs.insert(parentID)
            }
        }
    }

    private func selectSidebarFolder(_ folder: CategoryFolder) {
        let section: WorkspaceMode = store.workspaceMode == .review ? .documents : store.workspaceMode
        onNavigate()
        withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
            store.openLibrary(section: section)
            store.showingTrash = false
            store.selectedTag = nil
            smartCollection = .all
            store.selectedFolderID = folder.id
            if !childFolders(of: folder.id).isEmpty {
                expandedFolderIDs.insert(folder.id)
            }
        }
    }

    private func renderFolderBranch(folder: CategoryFolder, depth: Int) -> some View {
        let kids = childFolders(of: folder.id)
        let isExpanded = expandedFolderIDs.contains(folder.id)
        let isSelected = (activeSelection == .folder(folder.id))
        let isDropTarget = (dropTargetedFolderID == folder.id)
        let rowKey = "folder-\(folder.id)"
        let isHovered = (hoveredRowKey == rowKey)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                if kids.isEmpty {
                    Color.clear
                        .frame(width: 14, height: rowHeight)
                } else {
                    Button {
                        withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                            if isExpanded {
                                expandedFolderIDs.remove(folder.id)
                            } else {
                                expandedFolderIDs.insert(folder.id)
                            }
                        }
                    } label: {
                        sidebarDisclosure(isExpanded: isExpanded)
                            .frame(width: 14, height: rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "收起「\(folder.name)」" : "展开「\(folder.name)」")
                    .accessibilityLabel(isExpanded ? "收起「\(folder.name)」" : "展开「\(folder.name)」")
                }

                Button {
                    selectSidebarFolder(folder)
                } label: {
                    HStack(spacing: 8) {
                        MarginMN4Icon(.libraryFolder, size: compactIconSize, lineWidth: isSelected ? iconLineWidthSelected : iconLineWidthIdle)
                            .foregroundStyle(isSelected ? sb.activeTint : sb.iconIdle)
                            .frame(width: iconSlotSize, height: iconSlotSize)
                        Text(folder.name)
                            .font(.system(size: LibraryChromeTokens.sidebarSubRowFontSize, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? sb.activeTint : sb.rowText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(folder.name)
            }
            .padding(.leading, CGFloat(depth) * LibraryChromeTokens.sidebarNestedStepIndent + max(12, LibraryChromeTokens.sidebarNestedBaseIndent - 18))
            .padding(.trailing, rowInnerHorizontalPadding)
            .background(
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .fill(
                        isDropTarget
                            ? palette.selectionFill.color
                            : (isSelected ? sb.selectedPill : (isHovered ? sb.hoverPill : Color.clear))
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                    .strokeBorder(isDropTarget ? sb.activeTint : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, rowPillInset)
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(Rectangle())
            .onHover { h in hoveredRowKey = h ? rowKey : (hoveredRowKey == rowKey ? nil : hoveredRowKey) }
            .marginPointingHand()
            .onDrag {
                NSItemProvider(object: LibraryDragPayload.encodeFolder(folder.id) as NSString)
            }
            .onDrop(
                of: [UTType.fileURL, UTType.plainText],
                isTargeted: Binding(
                    get: { dropTargetedFolderID == folder.id },
                    set: { targeted in
                        if targeted {
                            dropTargetedFolderID = folder.id
                        } else if dropTargetedFolderID == folder.id {
                            dropTargetedFolderID = nil
                        }
                    }
                )
            ) { providers in
                LibraryImportExportCoordinator.handleDropProviders(providers, store: store, targetFolderID: folder.id)
            }
            .contextMenu {
                Button {
                    expandedFolderIDs.insert(folder.id)
                    beginCreateFolder(parentID: folder.id)
                } label: {
                    Label { Text("新建子文件夹…") } icon: { MarginMN4Icon(.libraryFolderPlus) }
                }

                Button {
                    LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: folder.id)
                } label: {
                    Label { Text("导入文档到此文件夹…") } icon: { MarginMN4Icon(.importDocument) }
                }

                Button {
                    onNavigate()
                    store.openLibrary(section: store.workspaceMode)
                    store.showingTrash = false
                    store.selectedTag = nil
                    smartCollection = .all
                    store.selectedFolderID = folder.id
                    onRequestNewStudySet()
                } label: {
                    Label { Text("在此文件夹新建学习集…") } icon: { MarginMN4Icon(.libraryStudySets) }
                }

                Button {
                    onRequestRenameFolder(folder)
                } label: {
                    Label { Text("重命名…") } icon: { MarginMN4Icon(.renamePencil) }
                }

                let excludedFolderIDs = descendantFolderIDs(including: folder.id)
                let candidateParents = store.folders.filter { !excludedFolderIDs.contains($0.id) && $0.id != folder.parentID }
                if folder.parentID != nil || !candidateParents.isEmpty {
                    Divider()
                    if folder.parentID != nil {
                        Button {
                            store.libraryMoveFolder(id: folder.id, newParentID: nil)
                        } label: {
                            Label { Text("移至顶层文件夹") } icon: { MarginMN4Icon(.chevronUp) }
                        }
                    }
                    ForEach(candidateParents.prefix(8)) { targetParent in
                        Button {
                            expandedFolderIDs.insert(targetParent.id)
                            store.libraryMoveFolder(id: folder.id, newParentID: targetParent.id)
                        } label: {
                            Label { Text("移至「\(targetParent.name)」") } icon: { MarginMN4Icon(.libraryFolder) }
                        }
                    }
                }

                Divider()

                Button(role: .destructive) {
                    store.libraryDeleteFolderSafely(id: folder.id)
                } label: {
                    Label { Text("删除文件夹（保留内部项目）") } icon: { MarginMN4Icon(.libraryTrash) }
                }
            }

            if isExpanded {
                ForEach(kids) { child in
                    AnyView(renderFolderBranch(folder: child, depth: depth + 1))
                }
            }
        }
    }

    // MARK: - 4. Collapsible `#标签` Section

    private var visibleSidebarTags: [(tag: String, count: Int, depth: Int)] {
        // An empty or less-used category remains reachable; never truncate the tree.
        weightedTags
    }

    private var tagsCollapsibleSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                Button {
                    withAnimation(MarginMotion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        isTagsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        MarginMN4Icon(isTagsExpanded ? .chevronDown : .chevronRight, size: 10.5, lineWidth: 1.5)
                            .foregroundStyle(sb.sectionHeader)
                            .frame(width: 12)
                        Text(MarginMN4Strings.Library.tagsSection)
                            .font(.system(size: LibraryChromeTokens.sidebarSectionHeaderFontSize, weight: .semibold))
                            .foregroundStyle(palette.secondaryText.opacity(palette.isDark ? 0.82 : 0.78))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .marginPointingHand()

                Spacer()

                Button {
                    newCategoryParentName = nil
                    isCreatingCategory = true
                } label: {
                    MarginMN4Icon(.plus, size: 12)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(MarginTactileButtonStyle(palette: palette))
                .foregroundStyle(sb.sectionHeader)
                .help("新建标签")
                .accessibilityLabel("新建标签")
                .accessibilityIdentifier("library.category.createButton")

                if store.selectedTag != nil {
                    Button("清除") {
                        onNavigate()
                        store.selectedTag = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(sb.activeTint)
                    .marginPointingHand()
                }
            }
            .padding(.horizontal, rowHorizontalPadding)
            .frame(height: 24)
            .accessibilityIdentifier("mn4.sidebar.section.tags")

            if isTagsExpanded {
                let tags = visibleSidebarTags
                if tags.isEmpty {
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.libraryTag, size: iconSize, lineWidth: iconLineWidthIdle)
                            .foregroundStyle(sb.sectionHeader.opacity(0.75))
                            .frame(width: iconSlotSize, height: iconSlotSize)
                        Text("暂无标签")
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(sb.sectionHeader.opacity(0.82))
                        Spacer()
                    }
                    .padding(.horizontal, rowHorizontalPadding)
                    .frame(height: rowHeight)
                } else {
                    ForEach(tags, id: \.tag) { entry in
                        let cleanEntryTag = MarginWorkspaceStore.normalizeSingleTag(entry.tag)
                        let isTagSelected: Bool = {
                            if case .tag(let sel) = activeSelection {
                                return MarginWorkspaceStore.normalizeSingleTag(sel) == cleanEntryTag
                            }
                            return false
                        }()
                        let rowKey = "tag-\(cleanEntryTag)"
                        let isHovered = (hoveredRowKey == rowKey)

                        if renamingTagTarget == entry.tag {
                            HStack(spacing: MarginTokens.Spacing.xs) {
                                MarginMN4Icon(.libraryTag, size: iconSize, lineWidth: iconLineWidthSelected)
                                    .foregroundStyle(sb.activeTint)
                                    .frame(width: iconSlotSize, height: iconSlotSize)

                                TextField("标签名", text: $renamingTagDraft)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundStyle(sb.rowText)
                                    .focused($isTagRenameFocused)
                                    .onSubmit {
                                        commitRenameTag()
                                    }
                                    .onExitCommand {
                                        renamingTagTarget = nil
                                        renamingTagDraft = ""
                                        isTagRenameFocused = false
                                    }

                                Button("确定") { commitRenameTag() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(sb.activeTint)

                                Button {
                                    renamingTagTarget = nil
                                    renamingTagDraft = ""
                                } label: {
                                    MarginMN4Icon(.closeCross, size: 12, lineWidth: 1.55)
                                        .foregroundStyle(sb.sectionHeader)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, rowHorizontalPadding)
                            .frame(height: rowHeight)
                            .background(
                                RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                                    .fill(sb.composerSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: rowCornerRadius, style: .continuous)
                                            .strokeBorder(sb.activeTint, lineWidth: MarginTokens.Stroke.hairline)
                                    )
                            )
                        } else {
                            Button {
                                let section: WorkspaceMode
                                if !isTagSelected && store.workspaceMode == .review {
                                    let scope = store.libraryCategoryScope(for: cleanEntryTag)
                                    let hasDoc = store.documents.contains {
                                        !$0.isTrashed && $0.tags.contains(where: { scope.contains(MarginWorkspaceStore.normalizeSingleTag($0)) })
                                    }
                                    section = hasDoc ? .documents : .studySets
                                } else {
                                    section = store.workspaceMode
                                }
                                onNavigate()
                                withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                                    store.openLibrary(section: section)
                                    store.showingTrash = false
                                    store.selectedFolderID = nil
                                    smartCollection = .all
                                    store.selectedTag = isTagSelected ? nil : cleanEntryTag
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    MarginMN4Icon(
                                        .libraryTag,
                                        size: 14.5,
                                        lineWidth: isTagSelected ? iconLineWidthSelected : iconLineWidthIdle
                                    )
                                    .foregroundStyle(isTagSelected ? sb.activeTint : sb.iconIdle)
                                    .frame(width: iconSlotSize, height: iconSlotSize)

                                    Text(cleanEntryTag)
                                        .font(.system(size: 12.5, weight: isTagSelected ? .semibold : .regular))
                                        .foregroundStyle(isTagSelected ? sb.activeTint : sb.rowText)
                                        .lineLimit(1)

                                    Spacer(minLength: MarginTokens.Spacing.xxs)

                                    Text("\(entry.count)")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(isTagSelected ? sb.activeTint : sb.sectionHeader)
                                }
                                .padding(.leading, rowInnerHorizontalPadding + CGFloat(min(entry.depth, 12)) * 12)
                                .padding(.trailing, rowInnerHorizontalPadding)
                                .frame(height: tagRowHeight)
                                .background(
                                    RoundedRectangle(cornerRadius: compactRowCornerRadius, style: .continuous)
                                        .fill(isTagSelected ? sb.selectedPill : (isHovered ? sb.hoverPill : Color.clear))
                                )
                                .padding(.horizontal, rowPillInset)
                                .contentShape(RoundedRectangle(cornerRadius: compactRowCornerRadius, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .onHover { h in hoveredRowKey = h ? rowKey : (hoveredRowKey == rowKey ? nil : hoveredRowKey) }
                            .marginPointingHand()
                            .contextMenu {
                                Button("新建子分类…") {
                                    newCategoryParentName = cleanEntryTag
                                    isCreatingCategory = true
                                }
                                Button("移至根目录分类") {
                                    store.libraryMoveCategory(cleanEntryTag, toParent: nil)
                                }
                                let categories = store.libraryCategories
                                let excluded = MarginLibraryCategoryCatalog.descendantNames(of: cleanEntryTag, in: categories)
                                ForEach(MarginLibraryCategoryCatalog.outline(categories).filter { !excluded.contains($0.category.name) }.prefix(8)) { destination in
                                    Button("移至「\(destination.category.name)」") {
                                        store.libraryMoveCategory(cleanEntryTag, toParent: destination.category.name)
                                    }
                                }
                                Button {
                                    beginRenameTag(cleanEntryTag)
                                } label: {
                                    Label { Text("重命名分类…") } icon: { MarginMN4Icon(.renamePencil) }
                                }

                                Divider()

                                Button(role: .destructive) {
                                    store.libraryRemoveTagFromAllItems(cleanEntryTag)
                                } label: {
                                    Label { Text("删除分类「\(cleanEntryTag)」") } icon: { MarginMN4Icon(.libraryTrash) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Optional local trash navigation

    private var trashRow: some View {
        let isSelected = (activeSelection == .trash)
        let isHovered = (hoveredRowKey == "trash-row")

        return Button {
            onNavigate()
            withAnimation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion)) {
                store.openLibrary(section: store.workspaceMode)
                store.showingTrash = true
                store.selectedFolderID = nil
                store.selectedTag = nil
                smartCollection = .all
            }
        } label: {
            HStack(spacing: 8) {
                MarginMN4Icon(
                    .libraryTrash,
                    size: compactIconSize,
                    lineWidth: isSelected ? iconLineWidthSelected : iconLineWidthIdle
                )
                .foregroundStyle(isSelected ? sb.activeTint : sb.iconIdle)
                .frame(width: iconSlotSize, height: iconSlotSize, alignment: .center)

                Text(MarginMN4Strings.Library.trash)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? sb.activeTint : sb.rowText)
                    .lineLimit(1)

                Spacer(minLength: MarginTokens.Spacing.xxs)

                if trashTotalCount > 0 {
                    Text("\(trashTotalCount)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(isSelected ? sb.activeTint : sb.sectionHeader)
                }
            }
            .padding(.horizontal, rowInnerHorizontalPadding)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: compactRowCornerRadius, style: .continuous)
                    .fill(
                        isTrashDropTargeted
                            ? sb.urgentBadgeBg.opacity(0.14)
                            : (isSelected ? sb.selectedPill : (isHovered ? sb.hoverPill : Color.clear))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: compactRowCornerRadius, style: .continuous)
                    .strokeBorder(isTrashDropTargeted ? sb.urgentBadgeBg : Color.clear, lineWidth: MarginTokens.Stroke.hairline)
            )
            .padding(.horizontal, rowPillInset)
            .contentShape(RoundedRectangle(cornerRadius: compactRowCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { h in hoveredRowKey = h ? "trash-row" : (hoveredRowKey == "trash-row" ? nil : hoveredRowKey) }
        .marginPointingHand()
        .help(trashTotalCount > 0 ? "回收站（\(trashTotalCount) 项已移除）" : "回收站（查看已移除的文档与学习集）")
        .accessibilityLabel("回收站")
        .accessibilityIdentifier("mn4.sidebar.row.trash")
        .onDrop(of: [UTType.plainText], isTargeted: $isTrashDropTargeted) { providers in
            handleDropToTrash(providers)
        }
        .contextMenu {
            if trashTotalCount > 0 {
                Button {
                    store.libraryRestoreAllTrash()
                } label: {
                    Label { Text("全部恢复原位") } icon: { MarginMN4Icon(.refresh) }
                }
                Divider()
                Button(role: .destructive) {
                    store.libraryEmptyTrash()
                } label: {
                    Label { Text("清空回收站 (\(trashTotalCount) 项)") } icon: { MarginMN4Icon(.libraryTrash) }
                }
            } else {
                Text("回收站为空")
            }
        }
    }

    // MARK: - Helpers

    private func beginCreateFolder(parentID: String?) {
        newFolderParentID = parentID
        newFolderName = ""
        isCreatingFolder = true
        DispatchQueue.main.async {
            isFolderComposerFocused = true
        }
    }

    private func beginRenameTag(_ tag: String) {
        renamingTagTarget = tag
        renamingTagDraft = tag
        DispatchQueue.main.async {
            isTagRenameFocused = true
        }
    }

    private func commitRenameTag() {
        guard let oldTag = renamingTagTarget else { return }
        let trimmed = renamingTagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingTagTarget = nil
        renamingTagDraft = ""
        guard !trimmed.isEmpty, trimmed != oldTag else { return }
        store.libraryRenameTag(from: oldTag, to: trimmed)
    }

    private func commitCreateFolder() {
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isCreatingFolder = false
            isFolderComposerFocused = false
            return
        }
        let created = store.createFolder(name: trimmed, parentID: newFolderParentID)
        guard let savedFolder = store.folders.first(where: { $0.id == created.id }) else {
            if store.toastMessage == nil { store.showToast("创建文件夹失败，请稍后重试") }
            return
        }
        if let pid = savedFolder.parentID {
            expandedFolderIDs.insert(pid)
        }
        selectSidebarFolder(savedFolder)
        newFolderName = ""
        newFolderParentID = nil
        isCreatingFolder = false
        isFolderComposerFocused = false
    }

    private func childFolders(of parentID: String?) -> [CategoryFolder] {
        store.folders
            .filter { $0.parentID == parentID }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private func descendantFolderIDs(including rootID: String) -> Set<String> {
        var result: Set<String> = [rootID]
        var stack: [String] = [rootID]
        while let cur = stack.popLast() {
            for f in store.folders where f.parentID == cur && !result.contains(f.id) {
                result.insert(f.id)
                stack.append(f.id)
            }
        }
        return result
    }

    private func handleDropToTrash(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            handled = true
            provider.loadObject(ofClass: NSString.self) { reading, _ in
                guard let raw = reading as? String else { return }
                Task { @MainActor in
                    switch LibraryDragPayload.decode(raw) {
                    case .document(let docID):
                        store.libraryMoveDocumentsToTrash(ids: [docID], isTrashed: true)
                    case .studySet(let ssID):
                        store.libraryMoveStudySetsToTrash(ids: [ssID], isTrashed: true)
                    case .folder, .none:
                        break
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - MN4 Local Settings Popover (5 Authentic Eye-Care Themes + Review Scheduler — Zero Cloud!)

struct LibrarySettingsPopoverView: View {
    @ObservedObject var store: MarginWorkspaceStore
    @Binding var isPresented: Bool
    @State private var hoveredPreset: ThemePreset? = nil

    var body: some View {
        let palette = store.palette
        let sb = MN4SidebarSurfacePalette(preset: store.theme, palette: palette)

        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            Text(MarginMN4Strings.Theme.sectionTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(sb.sectionHeader)

            VStack(spacing: 2) {
                ForEach(ThemePreset.canonicalPickerOrder, id: \.self) { preset in
                    let swatch = MarginTokens.themePickerSwatch(for: preset)
                    let active = (store.theme == preset)
                    let hovered = (hoveredPreset == preset)

                    Button {
                        store.theme = preset
                    } label: {
                        HStack(spacing: MarginTokens.Spacing.sm) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(swatch.fill.color)
                                .frame(width: 20, height: 14)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(active ? sb.activeTint : swatch.border.color, lineWidth: active ? 1.25 : MarginTokens.Stroke.hairline)
                                )

                            Text(preset.canonicalShortTitle)
                                .font(.system(size: 13, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? sb.activeTint : sb.rowText)

                            Spacer()

                            if active {
                                MarginMN4Icon(.checkmark, size: 14, lineWidth: 1.6)
                                    .foregroundStyle(sb.activeTint)
                            }
                        }
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(active ? sb.selectedPill : (hovered ? sb.hoverPill : Color.clear))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { h in hoveredPreset = h ? preset : (hoveredPreset == preset ? nil : hoveredPreset) }
                    .marginPointingHand()
                }
            }

            Rectangle()
                .fill(sb.sectionDivider)
                .frame(height: MarginTokens.Stroke.hairline)

            Button {
                store.darkModePreserveImageColors.toggle()
            } label: {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    Text(MarginMN4Strings.Theme.darkImageColorCorrection)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(sb.rowText)
                        .lineLimit(1)
                    Spacer()
                    MarginMN4Icon(
                        store.darkModePreserveImageColors ? .selectionCircleOn : .selectionCircleOff,
                        size: 16.5,
                        lineWidth: 1.55
                    )
                    .foregroundStyle(store.darkModePreserveImageColors ? palette.selectionCheckBlue.color : sb.sectionHeader)
                }
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .marginPointingHand()

            Rectangle()
                .fill(sb.sectionDivider)
                .frame(height: MarginTokens.Stroke.hairline)

            Text("间隔复习调度算法")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(sb.sectionHeader)

            HStack(spacing: MarginTokens.Spacing.xxs) {
                ForEach(ReviewAlgorithm.allCases, id: \.self) { alg in
                    let selected = (store.reviewAlgorithm == alg)
                    Button {
                        store.reviewAlgorithm = alg
                    } label: {
                        Text(alg.displayTitle)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? sb.activeTint : sb.iconIdle)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? sb.selectedPill : sb.popoverCardFill)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .marginPointingHand()
                }
            }

            Rectangle()
                .fill(sb.sectionDivider)
                .frame(height: MarginTokens.Stroke.hairline)

            Button {
                isPresented = false
                store.isOmniSearchPresented = false
                store.isShortcutHUDPresented = true
            } label: {
                HStack(spacing: MarginTokens.Spacing.sm) {
                    MarginMN4Icon(.libraryGuide, size: 15.5, lineWidth: 1.55)
                        .foregroundStyle(sb.iconIdle)
                    Text("快捷键列表")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(sb.rowText)
                    Spacer()
                    Text("⌘/")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(sb.sectionHeader)
                }
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .marginPointingHand()
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 256)
        .mn4PopoverChrome(palette: store.palette)
        .accessibilityIdentifier("mn4.library.settingsPopover")
    }
}

/// Exposes the live sidebar popover body without attaching a window or presentation host.
@MainActor
public enum LibrarySidebarSnapshotFactory {
    public static func settingsPopover(store: MarginWorkspaceStore) -> AnyView {
        AnyView(LibrarySettingsPopoverView(store: store, isPresented: .constant(false)))
    }
}
