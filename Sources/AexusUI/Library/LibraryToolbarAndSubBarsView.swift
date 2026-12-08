import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AexusCore
import ReaderEngine
import ReviewEngine

// MARK: - Aexus Reader Monochrome 30×30pt Library Toolbar Icon Button Style (18.5pt Optical Box)

private struct ReaderLibraryToolbarIconButtonStyle: ButtonStyle {
    var isSelected: Bool = false
    let palette: AexusThemePalette

    func makeBody(configuration: Configuration) -> some View {
        ReaderLibraryToolbarIconButtonBody(
            configuration: configuration,
            isSelected: isSelected,
            palette: palette
        )
    }

    private struct ReaderLibraryToolbarIconButtonBody: View {
        let configuration: Configuration
        let isSelected: Bool
        let palette: AexusThemePalette
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered: Bool = false

        var body: some View {
            configuration.label
                .frame(width: 28, height: 28)
                .foregroundStyle(foregroundColor)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .fill(backgroundFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(borderStroke, lineWidth: AexusTokens.Stroke.hairline)
                )
                .contentShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                .opacity(isEnabled ? 1.0 : 0.38)
                .scaleEffect((isEnabled && configuration.isPressed) ? 0.95 : 1.0)
                .animation(WorkspaceMotion.pressSpring, value: configuration.isPressed)
                .animation(WorkspaceMotion.microHover, value: isHovered)
                .onHover { hovering in
                    isHovered = isEnabled ? hovering : false
                }
                .workspacePointingHand(isEnabled)
        }

        private var foregroundColor: Color {
            if isSelected {
                return palette.accent.color
            }
            return (isEnabled && isHovered) ? palette.primaryText.color : palette.secondaryText.color
        }

        private var backgroundFill: Color {
            guard isEnabled else { return .clear }
            if isSelected {
                return palette.selectionFill.color
            }
            if configuration.isPressed {
                return palette.pressedFill.color
            }
            if isHovered {
                return palette.hoverFill.color
            }
            return .clear
        }

        private var borderStroke: Color {
            if isSelected && isEnabled {
                return palette.accent.withOpacity(0.28).color
            }
            return .clear
        }
    }
}

struct ReaderLibraryPrimaryActionButtonStyle: ButtonStyle {
    let palette: AexusThemePalette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(palette.onAccentForeground.color)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .fill(palette.accent.color.opacity(configuration.isPressed ? 0.86 : 1))
            )
            .contentShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(WorkspaceMotion.pressSpring, value: configuration.isPressed)
            .workspacePointingHand()
    }
}

// MARK: - Interactive Breadcrumb Segment with Drag-and-Drop Folder Reparenting

private struct ReaderBreadcrumbDropSegment: View {
    let title: String
    let isLeaf: Bool
    let targetFolderID: String?
    let palette: AexusThemePalette
    let store: AexusWorkspaceStore
    let helpText: String
    let onTap: () -> Void

    @State private var isHovered: Bool = false
    @State private var isDropTargeted: Bool = false

    var body: some View {
        Button(action: onTap) {
            Text(title)
                .font(.system(size: isLeaf ? 16 : 13, weight: isLeaf ? .medium : .regular))
                .foregroundStyle(
                    isDropTargeted
                        ? palette.accent.color
                        : (isLeaf ? palette.primaryText.color : (isHovered ? palette.primaryText.color : palette.secondaryText.color))
                )
                .lineLimit(1)
                .padding(.horizontal, isLeaf ? 2 : 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .fill(
                            isDropTargeted
                                ? palette.sidebarSelectionPill.color
                                : ((!isLeaf && isHovered) ? palette.hoverFill.color : Color.clear)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? palette.accent.withOpacity(0.65).color : Color.clear,
                            lineWidth: AexusTokens.Stroke.card
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .workspacePointingHand(!isLeaf)
        .help(helpText)
        .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isDropTargeted) { providers in
            guard !store.showingTrash else { return false }
            return LibraryImportExportCoordinator.handleDropProviders(
                providers,
                store: store,
                targetFolderID: targetFolderID
            )
        }
    }
}

extension MainLibraryShellView {
    // MARK: - Library title and action rows (72pt + 50pt)

    private var libraryHeaderRootTitle: String {
        if store.showingTrash {
            return ReaderStrings.Library.trash
        }
        if smartCollection == .recent && store.selectedFolderID == nil && store.selectedTag == nil {
            return "最近打开"
        }
        switch store.workspaceMode {
        case .documents:
            return ReaderStrings.Library.documents
        case .studySets:
            return ReaderStrings.Library.mindMapStudy
        case .review:
            return ReaderStrings.Library.sidebarReviewShort
        }
    }

    private var currentHeaderItemCount: Int {
        if store.showingTrash {
            return filteredDocuments.count + filteredStudySets.count
        }
        switch store.workspaceMode {
        case .documents:
            return filteredDocuments.count + visibleShelfSubfolders.count
        case .studySets:
            return filteredStudySets.count + visibleShelfSubfolders.count
        case .review:
            return filteredStudySets.count
        }
    }

    private var hasActiveFilterIndicator: Bool {
        activeFilterCount > 0 || (smartCollection != .all && smartCollection != .recent)
    }

    func rightModeHeaderBar() -> some View {
        let safeTopHeight: CGFloat = isWindowFullScreen ? 0 : MainLibraryShellView.v7SidebarTrafficLightSafeHeight
        return ZStack {
            ReaderRightHeaderWindowDragHandle(identifier: "library.topToolbar")

            VStack(spacing: 0) {
                if safeTopHeight > 0 {
                    Color.clear
                        .frame(height: safeTopHeight)
                }

                ZStack {
                    headerBreadcrumbTitleView
                        .padding(.horizontal, 88)
                        .frame(maxWidth: .infinity)

                    HStack(spacing: 8) {
                        if !isSidebarVisible {
                            Button {
                                withAnimation(AexusMotion.resolve(AexusMotion.panelSpring, reduceMotion: reduceMotion)) {
                                    isSidebarVisible = true
                                }
                            } label: {
                                ReaderIcon(.sidebarToggleWithMenu, size: 18.5)
                            }
                            .buttonStyle(ReaderLibraryToolbarIconButtonStyle(palette: palette))
                            .help("展开边栏")
                            .accessibilityLabel("展开边栏")
                            .accessibilityIdentifier("reader.library.expandSidebarButton")
                        }

                        Spacer(minLength: 0)

                        libraryDisplayMenu

                        Button {
                            store.isOmniSearchPresented = false
                            store.isShortcutHUDPresented = true
                        } label: {
                            ReaderIcon(.helpMark, size: 18.5)
                        }
                        .buttonStyle(ReaderLibraryToolbarIconButtonStyle(palette: palette))
                        .readerLiveTestableControl(id: "reader.library.help", label: "快捷键与操作帮助") {
                            store.isOmniSearchPresented = false
                            store.isShortcutHUDPresented = true
                        }
                        .help("快捷键与操作帮助 (⌘/)")
                        .accessibilityLabel("快捷键与操作帮助")
                        .accessibilityIdentifier("reader.library.help")
                    }
                    .padding(.leading, MainLibraryShellView.v7ShelfHorizontalPadding)
                    .padding(.trailing, MainLibraryShellView.v7ShelfHorizontalPadding)
                }
                .frame(height: MainLibraryShellView.v7TopBarHeight)
            }
        }
        .frame(height: safeTopHeight + MainLibraryShellView.v7TopBarHeight)
        .background(resolvedShelfBackground, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.hairlineWidth)
                .padding(.horizontal, MainLibraryShellView.v7ShelfHorizontalPadding)
        }
        .zIndex(10)
    }

    // Aexus Reader Mac library action bar:
    // leading `选择` + `🔍`, centered `全部 ⌄`, trailing `+ 导入` / `+ 新建` / `▷ 复习`.
    func libraryShelfActionBar(stageWidth: CGFloat) -> some View {
        let usesCompactFilter = isLibrarySearchActive && stageWidth < 760
        let isSelectionActive = isBatchMode || activeSelectionCount > 0

        return ZStack {
            HStack(spacing: LibraryChromeTokens.clusterSpacing) {
                Button {
                    withAnimation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion)) {
                        if isSelectionActive {
                            clearLibrarySelection()
                        } else {
                            isBatchMode = true
                        }
                    }
                } label: {
                    Text(isSelectionActive ? "完成" : "选择")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isSelectionActive ? palette.accent.color : palette.secondaryText.color)
                        .frame(minWidth: 30, minHeight: LibraryChromeTokens.controlHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .help(isSelectionActive ? "结束多选" : "选择多个项目")
                .accessibilityLabel(isSelectionActive ? "结束多选" : "选择多个项目")
                .accessibilityIdentifier("reader.library.batchSelectButton")

                librarySearchField
                    .padding(.leading, isLibrarySearchActive ? 0 : 28)

                Spacer(minLength: LibraryChromeTokens.clusterSpacing)

                if !store.showingTrash {
                    Button {
                        isSortPopoverPresented = false
                        isFilterPopoverPresented = false
                        isToolbarThemePopoverPresented = false
                        isCreationPopoverPresented.toggle()
                    } label: {
                        HStack(spacing: 7) {
                            ReaderIcon(store.workspaceMode == .review ? .play : .plus, size: 18.5)
                            Text(libraryPrimaryActionTitle)
                                .font(.system(size: 13.5, weight: .medium))
                        }
                        .frame(
                            minWidth: LibraryChromeTokens.primaryButtonMinWidth,
                            minHeight: LibraryChromeTokens.primaryButtonMinHeight
                        )
                        .padding(.horizontal, LibraryChromeTokens.primaryButtonHorizontalPadding)
                    }
                    .buttonStyle(ReaderLibraryPrimaryActionButtonStyle(palette: palette))
                    .readerLiveTestableControl(id: "reader.library.newButton", label: libraryPrimaryActionTitle) {
                        isSortPopoverPresented = false
                        isFilterPopoverPresented = false
                        isToolbarThemePopoverPresented = false
                        isCreationPopoverPresented.toggle()
                    }
                    .help(store.workspaceMode == .review ? "复习卡片组操作" : "导入或新建 (⌘O / ⌘N)")
                    .accessibilityLabel(libraryPrimaryActionTitle)
                    .accessibilityIdentifier("reader.library.newButton")
                    .popover(isPresented: $isCreationPopoverPresented, arrowEdge: .bottom) {
                        if store.workspaceMode == .review {
                            libraryReviewOptionsPopover
                        } else {
                            libraryCreationPopover
                        }
                    }
                }
            }

            // Centered `全部 ⌄` scope & filter trigger (falls back to trailing when search expands in narrow widths).
            libraryScopeControl(compact: usesCompactFilter)
                .frame(maxWidth: .infinity, alignment: usesCompactFilter ? .trailing : .center)
                .padding(.trailing, usesCompactFilter && !store.showingTrash ? 102 : 0)
        }
        .padding(.horizontal, MainLibraryShellView.v7ShelfHorizontalPadding)
        .frame(height: MainLibraryShellView.libraryActionBarHeight)
        .background(resolvedShelfBackground, ignoresSafeAreaEdges: [])
    }

    private var libraryPrimaryActionTitle: String {
        switch store.workspaceMode {
        case .documents: return "导入"
        case .studySets: return "新建"
        case .review: return "复习"
        }
    }

    private var isLibrarySearchActive: Bool {
        isLibrarySearchExpanded || isInlineSearchFocused || !store.librarySearchQuery.isEmpty
    }

    private func libraryScopeControl(compact: Bool) -> some View {
        Button {
            isSortPopoverPresented = false
            isCreationPopoverPresented = false
            isToolbarThemePopoverPresented = false
            isFilterPopoverPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                if compact {
                    ReaderIcon(.filterFunnel, size: 18.5)
                } else {
                    Text(hasActiveFilterIndicator ? "筛选" : currentScopeSummaryPrefix)
                        .font(.system(size: 13.5, weight: .regular))
                    ReaderIcon(.chevronDown, size: 10)
                }
            }
            .foregroundStyle(hasActiveFilterIndicator ? palette.accent.color : palette.secondaryText.color)
            .padding(.horizontal, 6)
            .frame(minHeight: LibraryChromeTokens.controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspacePointingHand()
        .readerLiveTestableControl(id: "reader.library.filterButton", label: "显示范围与筛选") {
            isSortPopoverPresented = false
            isCreationPopoverPresented = false
            isToolbarThemePopoverPresented = false
            isFilterPopoverPresented.toggle()
        }
        .help(hasActiveFilterIndicator ? "筛选条件（已启用筛选）" : "显示范围与筛选")
        .accessibilityLabel("显示范围与筛选")
        .accessibilityIdentifier("reader.library.filterButton")
        .popover(isPresented: $isFilterPopoverPresented, arrowEdge: .bottom) {
            LibraryFilterPopoverView(
                store: store,
                availableTags: allAvailableTags,
                selectedFormat: $selectedFormatFilter,
                readingStatus: $readingStatusFilter,
                smartCollection: $smartCollection
            )
        }
    }

    private var libraryDisplayMenu: some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 214,
            controlID: "reader.library.displayOptions",
            controlLabel: "书库显示选项",
            sections: {
                var sections: [ReaderPopoverMenuSection] = []
                if !store.showingTrash {
                    sections.append(ReaderPopoverMenuSection(id: "viewStyle", items: [
                        ReaderPopoverMenuItem(id: "style.grid", title: "封面网格", iconKind: .gridView, isSelected: store.libraryViewStyle == .grid) {
                            store.libraryViewStyle = .grid
                        },
                        ReaderPopoverMenuItem(id: "style.list", title: "详细列表", iconKind: .listView, isSelected: store.libraryViewStyle == .list) {
                            store.libraryViewStyle = .list
                        }
                    ]))
                }
                sections.append(ReaderPopoverMenuSection(id: "sortAndTheme", items: [
                    ReaderPopoverMenuItem(
                        id: "sort.submenu",
                        title: "排序",
                        iconKind: .sortArrows,
                        children: [
                            ReaderPopoverMenuSection(id: "sort.fields", items: LibrarySortField.allCases.map { field in
                                ReaderPopoverMenuItem(id: "sort.\(field.rawValue)", title: librarySortTitle(field), iconKind: .sortArrows, isSelected: sortField == field) {
                                    sortField = field
                                }
                            }),
                            ReaderPopoverMenuSection(id: "sort.dir", items: [
                                ReaderPopoverMenuItem(id: "sort.asc", title: "升序", iconKind: .chevronUp, isSelected: sortAscending) { sortAscending = true },
                                ReaderPopoverMenuItem(id: "sort.desc", title: "降序", iconKind: .chevronDown, isSelected: !sortAscending) { sortAscending = false }
                            ])
                        ],
                        accessibilityIdentifier: "reader.library.sortMenu"
                    ),
                    ReaderPopoverMenuItem(
                        id: "theme.submenu",
                        title: "界面主题",
                        iconKind: .colorPalette,
                        children: [
                            ReaderPopoverMenuSection(id: "theme.list", items: ThemePreset.allCases.map { preset in
                                ReaderPopoverMenuItem(id: "theme.\(preset.rawValue)", title: preset.readerShortTitle, isSelected: store.theme == preset) {
                                    store.theme = preset
                                }
                            })
                        ],
                        accessibilityIdentifier: "reader.library.themeButton"
                    )
                ]))
                if !store.showingTrash {
                    sections.append(ReaderPopoverMenuSection(id: "actions", items: [
                        ReaderPopoverMenuItem(id: "new.blank", title: "新建笔记本…", iconKind: .libraryDocuments, accessibilityIdentifier: "library.menu.createBlankNotebook") {
                            isCreationPopoverPresented = false
                            isBlankNotebookPresented = true
                        },
                        ReaderPopoverMenuItem(id: "new.folder", title: "新建文件夹…", shortcut: "⇧⌘N", iconKind: .libraryFolderPlus) {
                            newFolderParentTarget = NewFolderParentRequest(parentID: store.selectedFolderID)
                        },
                        ReaderPopoverMenuItem(id: "new.study", title: "新建学习集…", shortcut: "⌘N", iconKind: .libraryAddStudySet) {
                            preselectedDocIDsForStudySet = store.selectedDocumentIDs
                            isNewStudySetPresented = true
                        },
                        ReaderPopoverMenuItem(id: "import.pkg", title: "导入学习集备份…", iconKind: .importDocument) {
                            LibraryImportExportCoordinator.presentImportPackagePanel(store: store)
                        }
                    ]))
                }
                sections.append(ReaderPopoverMenuSection(id: "help", items: [
                    ReaderPopoverMenuItem(id: "shortcuts", title: "快捷键指南", shortcut: "⌘/", iconKind: .infoCircle) {
                        store.isOmniSearchPresented = false
                        store.isShortcutHUDPresented = true
                    }
                ]))
                return sections
            }
        ) {
            ReaderIcon(.ellipsis, size: 18.5)
                .foregroundStyle(palette.secondaryText.color)
                .frame(width: 28, height: 28)
        }
        .help("视图、排序与界面主题")
        .accessibilityLabel("书库显示选项")
        .accessibilityIdentifier("reader.library.displayOptions")
    }

    @ViewBuilder
    private var headerBreadcrumbTitleView: some View {
        if !store.showingTrash, let folderID = store.selectedFolderID {
            let chain = folderBreadcrumbChain(for: folderID)
            if chain.isEmpty {
                rootHeaderTitleWithCount
            } else {
                HStack(spacing: 6) {
                    Button {
                        let parentID = folderMap[folderID]?.parentID
                        withAnimation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion)) {
                            store.selectedFolderID = parentID
                        }
                    } label: {
                        ReaderIcon(.chevronLeft, size: 13.5, lineWidth: 1.60)
                    }
                    .buttonStyle(ReaderLibraryToolbarIconButtonStyle(palette: palette))
                    .help("返回上一级")
                    .accessibilityLabel("返回上一级")

                    ViewThatFits(in: .horizontal) {
                        breadcrumbButtonsRow(chain: chain, activeFolderID: folderID)
                        ScrollView(.horizontal, showsIndicators: false) {
                            breadcrumbButtonsRow(chain: chain, activeFolderID: folderID)
                        }
                    }

                    headerCountBadge
                }
            }
        } else {
            rootHeaderTitleWithCount
        }
    }

    private var rootHeaderTitleWithCount: some View {
        Text(libraryHeaderRootTitle)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(palette.primaryText.color)
            .lineLimit(1)
            .truncationMode(.tail)
            .help("\(libraryHeaderRootTitle)，\(currentHeaderItemCount) 项")
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var headerCountBadge: some View {
        if currentHeaderItemCount > 0 {
            Text("\(currentHeaderItemCount)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.mutedText.color)
                .lineLimit(1)
        }
    }

    private var libraryCreationPopover: some View {
        LibraryCreationActionsPopover(
            store: store,
            isPresented: $isCreationPopoverPresented,
            onNewStudySet: {
                preselectedDocIDsForStudySet = store.selectedDocumentIDs
                isNewStudySetPresented = true
            },
            onNewFolder: {
                newFolderParentTarget = NewFolderParentRequest(parentID: store.selectedFolderID)
            },
            onNewNotebook: {
                isBlankNotebookPresented = true
            }
        )
    }

    private func breadcrumbButtonsRow(chain: [CategoryFolder], activeFolderID: String) -> some View {
        HStack(spacing: 3) {
            ReaderBreadcrumbDropSegment(
                title: libraryHeaderRootTitle,
                isLeaf: false,
                targetFolderID: nil,
                palette: palette,
                store: store,
                helpText: "返回\(libraryHeaderRootTitle)根目录（可拖拽项目至此移回根目录）"
            ) {
                store.selectedFolderID = nil
            }

            ForEach(chain) { folder in
                let isLeaf = (folder.id == activeFolderID)
                ReaderIcon(.chevronRight, size: 12.5, lineWidth: 1.60)
                    .foregroundStyle(palette.mutedText.color)

                ReaderBreadcrumbDropSegment(
                    title: folder.name,
                    isLeaf: isLeaf,
                    targetFolderID: folder.id,
                    palette: palette,
                    store: store,
                    helpText: isLeaf ? folder.name : "进入「\(folder.name)」（可拖拽项目至此移动）"
                ) {
                    store.selectedFolderID = folder.id
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var libraryReviewOptionsPopover: some View {
        LibraryReviewOptionsPopover(
            store: store, candidates: filteredStudySets, isPresented: $isCreationPopoverPresented
        )
    }

    var librarySearchPlaceholder: String {
        if store.showingTrash { return "搜索回收站" }
        switch store.workspaceMode {
        case .documents: return "搜索文档"
        case .studySets: return "搜索学习集"
        case .review: return "搜索卡片组"
        }
    }

    func librarySortTitle(_ field: LibrarySortField) -> String {
        switch field {
        case .cards:
            if store.showingTrash { return "页数 / 节点数" }
            return store.workspaceMode == .documents ? "页数" : "节点数"
        case .progress:
            if store.showingTrash { return "阅读进度 / 待复习数量" }
            return store.workspaceMode == .documents ? "阅读进度" : "待复习数量"
        case .recent:
            return store.workspaceMode == .documents ? field.rawValue : "最近更新"
        case .size:
            return store.workspaceMode == .documents ? "文件大小" : "关联文件大小"
        default:
            return field.rawValue
        }
    }

    var librarySearchField: some View {
        let isExpanded = isLibrarySearchActive
        let textWidth: CGFloat = min(184, max(100, libraryStageWidth * 0.22))

        return HStack(spacing: isExpanded ? 6 : 0) {
            Button {
                isLibrarySearchExpanded = true
                isInlineSearchFocused = true
            } label: {
                ReaderIcon(.search, size: 18.5)
                    .foregroundStyle(isInlineSearchFocused ? palette.accent.color : palette.secondaryText.color)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .help("搜索当前书库 (⌘F)")
            .accessibilityLabel("搜索当前书库")

            // Keep the field mounted so the existing Command-F focus binding works
            // before the search expands, including the first library frame.
            TextField(librarySearchPlaceholder, text: $store.librarySearchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(palette.primaryText.color)
                .focused($isInlineSearchFocused)
                .frame(width: isExpanded ? textWidth : 0)
                .opacity(isExpanded ? 1 : 0)
                .clipped()
                .allowsHitTesting(isExpanded)
                .accessibilityHidden(!isExpanded)
                .onExitCommand {
                    isInlineSearchFocused = false
                    if store.librarySearchQuery.isEmpty {
                        isLibrarySearchExpanded = false
                    }
                }

            if isExpanded {
                Button {
                    if store.librarySearchQuery.isEmpty {
                        isLibrarySearchExpanded = false
                        isInlineSearchFocused = false
                    } else {
                        store.librarySearchQuery = ""
                        isInlineSearchFocused = true
                    }
                } label: {
                    ReaderIcon(.closeCross, size: 10.5)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 16, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .help(store.librarySearchQuery.isEmpty ? "收起搜索" : "清空搜索")
                .accessibilityLabel(store.librarySearchQuery.isEmpty ? "收起搜索" : "清空搜索")
            }
        }
        .padding(.leading, isExpanded ? 4 : 0)
        .padding(.trailing, isExpanded ? 6 : 0)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                .fill(isExpanded ? palette.subtleSurface.color : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    isInlineSearchFocused ? palette.accent.color : Color.clear,
                    lineWidth: AexusTokens.hairlineWidth
                )
        )
        .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isExpanded)
        .accessibilityIdentifier("reader.library.searchField")
    }

    // MARK: - Lightweight Filter Chip Strip Below the 72pt Library Header

    var hasActiveLibraryScope: Bool {
        store.selectedTag != nil
            || (smartCollection != .all && smartCollection != .recent)
            || selectedFormatFilter != nil
            || readingStatusFilter != .all
    }

    var readerCategoryAndActionSubBar: some View {
        HStack(spacing: AexusTokens.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AexusTokens.Spacing.xs) {
                    if smartCollection != .all {
                        activeFilterChip(label: currentScopeSummaryPrefix) {
                            smartCollection = .all
                        }
                    }

                    if let tag = store.selectedTag {
                        activeFilterChip(label: AexusWorkspaceStore.formatHashtag(tag)) {
                            store.selectedTag = nil
                        }
                    }

                    if let format = selectedFormatFilter {
                        activeFilterChip(label: format.rawValue.uppercased()) {
                            selectedFormatFilter = nil
                        }
                    }

                    if readingStatusFilter != .all {
                        activeFilterChip(label: readingStatusFilter.rawValue) {
                            readingStatusFilter = .all
                        }
                    }
                }
                .frame(height: AexusTokens.libraryFilterBarHeight)
            }

            Spacer(minLength: AexusTokens.Spacing.xs)

            Button {
                store.selectedTag = nil
                smartCollection = .all
                selectedFormatFilter = nil
                readingStatusFilter = .all
            } label: {
                HStack(spacing: 4) {
                    ReaderIcon(.closeCross, size: 10.5, lineWidth: 1.5)
                    Text("清除筛选")
                        .font(AexusTokens.Typography.caption)
                }
                .foregroundStyle(palette.secondaryText.color)
                .padding(.horizontal, AexusTokens.Spacing.xs)
                .frame(height: 22)
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
            .help("清除当前筛选条件")
            .accessibilityLabel("清除当前筛选条件")
        }
        .padding(.horizontal, AexusTokens.libraryShelfHorizontalPadding)
        .frame(height: AexusTokens.libraryFilterBarHeight)
        .background(palette.toolbarBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.hairlineWidth)
        }
    }

    private func activeFilterChip(label: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(AexusTokens.Typography.caption)
                .foregroundStyle(palette.accent.color)
                .lineLimit(1)

            Button(action: onRemove) {
                ReaderIcon(.closeCross, size: 9.5, lineWidth: 1.5)
                    .foregroundStyle(palette.accent.withOpacity(0.8).color)
                    .frame(width: 13, height: 13)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: 20)
        .background(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                .fill(palette.sidebarSelectionPill.color)
        )
    }

    // MARK: - Trash Actions

    var trashActionSubBar: some View {
        let documentIDs = Set(store.documents.filter(\.isTrashed).map(\.id))
        let studySetIDs = Set(store.studySets.filter(\.isTrashed).map(\.id))
        let selectedDocuments = selectedTrashDocumentIDs
        let selectedStudySets = selectedTrashStudySetIDs
        let hasSelection = !selectedDocuments.isEmpty || !selectedStudySets.isEmpty
        let isEmpty = documentIDs.isEmpty && studySetIDs.isEmpty

        return HStack(spacing: AexusTokens.Spacing.sm) {
            Text("\(documentIDs.count) 个文档，\(studySetIDs.count) 个学习集")
                .font(AexusTokens.Typography.cardBody)
                .foregroundStyle(palette.secondaryText.color)
                .lineLimit(1)

            Spacer(minLength: AexusTokens.Spacing.sm)

            Button {
                if !selectedDocuments.isEmpty {
                    store.libraryMoveDocumentsToTrash(ids: selectedDocuments, isTrashed: false)
                }
                if !selectedStudySets.isEmpty {
                    store.libraryMoveStudySetsToTrash(ids: selectedStudySets, isTrashed: false)
                }
            } label: {
                Text("恢复所选")
                    .font(AexusTokens.Typography.toolbarItem())
                    .foregroundStyle(palette.accent.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .disabled(!hasSelection)

            Button {
                store.libraryEmptyTrash()
            } label: {
                Text("清空回收站")
                    .font(AexusTokens.Typography.toolbarItem())
                    .foregroundStyle(palette.statusDanger.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .disabled(isEmpty)
            .contextMenu {
                Button("全部恢复") { store.libraryRestoreAllTrash() }
            }
            .help("清空回收站；右键可全部恢复")
        }
        .padding(.horizontal, AexusTokens.libraryShelfHorizontalPadding)
        .frame(height: AexusTokens.libraryFilterBarHeight)
        .background(palette.toolbarBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.hairlineWidth)
        }
    }

    func folderBreadcrumbChain(for folderID: String) -> [CategoryFolder] {
        let foldersByID = folderMap
        var chain: [CategoryFolder] = []
        var cur: String? = folderID
        var guardSet = Set<String>()
        while let id = cur, !guardSet.contains(id), let folder = foldersByID[id] {
            guardSet.insert(id)
            chain.append(folder)
            cur = folder.parentID
        }
        return chain.reversed()
    }

    var dropDestinationLabel: String {
        if let fid = store.selectedFolderID, let f = folderMap[fid] {
            return f.name
        }
        return "文档书库"
    }

    // MARK: - Bottom Floating Multi-Select Capsule Bar (`palette.darkFloatingHUD`)

    func responsiveBatchActionBar(stageWidth: CGFloat) -> some View {
        ViewThatFits(in: .horizontal) {
            bottomBatchActionBar.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) {
                bottomBatchActionBar.fixedSize(horizontal: true, vertical: false)
            }
            .frame(height: AexusTokens.floatingToolCapsuleHeight)
            .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.capsule, style: .continuous))
        }
        .frame(maxWidth: max(0, stageWidth - AexusTokens.Spacing.xl * 2))
    }

    private func flattenedHierarchicalFolders() -> [(folder: CategoryFolder, depth: Int)] {
        var result: [(CategoryFolder, Int)] = []
        var visited = Set<String>()
        func visit(parentID: String?, depth: Int) {
            let children = store.folders
                .filter { $0.parentID == parentID && !visited.contains($0.id) }
                .sorted { lhs, rhs in
                    if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            for folder in children {
                visited.insert(folder.id)
                result.append((folder, depth))
                visit(parentID: folder.id, depth: depth + 1)
            }
        }
        visit(parentID: nil, depth: 0)
        return result
    }

    var bottomBatchActionBar: some View {
        let docSel = store.showingTrash ? selectedTrashDocumentIDs : selectedVisibleDocumentIDs
        let setSel = store.showingTrash ? selectedTrashStudySetIDs : selectedVisibleStudySetIDs
        let totalSel = store.showingTrash ? (docSel.count + setSel.count) : activeSelectionCount
        let totalVisible: Int = {
            if store.showingTrash { return filteredDocuments.count + filteredStudySets.count }
            return store.workspaceMode == .documents ? filteredDocuments.count : filteredStudySets.count
        }()
        let allSelected = totalVisible > 0 && totalSel >= totalVisible
        let hudText = palette.primaryText.color
        let hudMuted = palette.secondaryText.withOpacity(palette.isDark ? 0.80 : 0.76).color
        let hudSurface = palette.isDark ? palette.cardElevatedBackground.color : palette.floatingBarBackground.color
        let hudBorder = palette.cardBorder.withOpacity(palette.isDark ? 0.95 : 0.90).color
        let orderedFolders = flattenedHierarchicalFolders()

        return HStack(spacing: AexusTokens.Spacing.md) {
            Text("已选择 \(totalSel) 项")
                .font(AexusTokens.Typography.shelfItemMeta)
                .foregroundStyle(palette.secondaryText.color)

            Button(allSelected ? "取消全选" : "全选") {
                if allSelected {
                    if !store.selectedDocumentIDs.isEmpty { store.selectedDocumentIDs.removeAll() }
                    if !store.selectedStudySetIDs.isEmpty { store.selectedStudySetIDs.removeAll() }
                    anchorDocumentID = nil
                    anchorStudySetID = nil
                    libraryShelfFocus = nil
                } else {
                    isBatchMode = true
                    if store.showingTrash {
                        store.selectedDocumentIDs = Set(filteredDocuments.map(\.id))
                        store.selectedStudySetIDs = Set(filteredStudySets.map(\.id))
                    } else if store.workspaceMode == .documents {
                        store.selectedDocumentIDs = Set(filteredDocuments.map(\.id))
                        if !store.selectedStudySetIDs.isEmpty { store.selectedStudySetIDs.removeAll() }
                        anchorStudySetID = nil
                    } else {
                        store.selectedStudySetIDs = Set(filteredStudySets.map(\.id))
                        if !store.selectedDocumentIDs.isEmpty { store.selectedDocumentIDs.removeAll() }
                        anchorDocumentID = nil
                    }
                }
            }
            .buttonStyle(.plain)
            .font(AexusTokens.Typography.toolbarItem(selected: true))
            .foregroundStyle(palette.accent.color)
            .workspacePointingHand()

            Rectangle()
                .fill(palette.divider.color)
                .frame(width: AexusTokens.hairlineWidth, height: 16)

            if store.showingTrash {
                batchCapsuleButton("恢复", icon: .refresh, accent: true, disabled: totalSel == 0) {
                    if !docSel.isEmpty { store.libraryMoveDocumentsToTrash(ids: docSel, isTrashed: false) }
                    if !setSel.isEmpty { store.libraryMoveStudySetsToTrash(ids: setSel, isTrashed: false) }
                }

                batchCapsuleButton("永久删除", icon: .libraryTrash, destructive: true, disabled: totalSel == 0) {
                    if !docSel.isEmpty { store.libraryDeleteDocumentsPermanently(ids: docSel) }
                    if !setSel.isEmpty { store.libraryDeleteStudySetsPermanently(ids: setSel) }
                }
            } else if store.workspaceMode == .documents {
                batchCapsuleButton("创建学习集", icon: .libraryStudySets, accent: true, disabled: docSel.isEmpty) {
                    preselectedDocIDsForStudySet = docSel
                    isNewStudySetPresented = true
                }

                ReaderCustomPopoverButton(
                    palette: palette,
                    arrowEdge: .top,
                    minWidth: 196,
                    isDisabled: docSel.isEmpty,
                    sections: {
                        var sections = [ReaderPopoverMenuSection(id: "root", items: [
                            ReaderPopoverMenuItem(id: "move.root", title: "根目录", iconKind: .libraryFolder) {
                                store.libraryMoveDocuments(ids: docSel, toFolderID: nil)
                            }
                        ])]
                        if !orderedFolders.isEmpty {
                            sections.append(ReaderPopoverMenuSection(id: "folders", items: orderedFolders.map { item in
                                let prefix = item.depth > 0 ? String(repeating: "    ", count: item.depth) + "↳ " : ""
                                return ReaderPopoverMenuItem(id: "move.\(item.folder.id)", title: "\(prefix)\(item.folder.name)", iconKind: .libraryFolder) {
                                    store.libraryMoveDocuments(ids: docSel, toFolderID: item.folder.id)
                                }
                            }))
                        }
                        return sections
                    }
                ) {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.libraryFolder, size: 15.5, lineWidth: 1.55)
                        Text("移动")
                            .font(AexusTokens.Typography.toolbarItem())
                    }
                    .foregroundStyle(docSel.isEmpty ? hudMuted : hudText)
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.withOpacity(docSel.isEmpty ? 0.65 : 0.95).color)
                    )
                }
                .accessibilityLabel("移动")
                .help("移动到文件夹")

                batchCapsuleButton("收藏", icon: .star, disabled: docSel.isEmpty) {
                    store.librarySetPinDocuments(ids: docSel, isPinned: true)
                }

                batchCapsuleButton("标签", icon: .libraryTag, disabled: docSel.isEmpty) {
                    tagTarget = .batchDocuments(docSel)
                }

                batchCapsuleButton("移入回收站", icon: .libraryTrash, destructive: true, disabled: docSel.isEmpty) {
                    store.libraryMoveDocumentsToTrash(ids: docSel, isTrashed: true)
                }

                batchCapsuleButton("直接删除…", icon: .closeCross, destructive: true, disabled: docSel.isEmpty) {
                    let titles = docSel.compactMap { documentMap[$0]?.title }
                    directDeleteTarget = .documents(ids: docSel, titles: titles)
                }
                .readerLiveTestableControl(id: "reader.library.batchDirectDelete", label: "直接删除") {
                    guard !docSel.isEmpty else { return }
                    let titles = docSel.compactMap { documentMap[$0]?.title }
                    directDeleteTarget = .documents(ids: docSel, titles: titles)
                }
                .accessibilityIdentifier("reader.library.batchDirectDelete")
                .help("直接彻底删除所选文档（仅删除应用内副本，不影响原本地文件）")
            } else {
                if store.workspaceMode == .review {
                    batchCapsuleButton("开始复习", icon: .play, accent: true, disabled: setSel.count != 1) {
                        guard setSel.count == 1, let deckID = setSel.first else { return }
                        clearLibrarySelection()
                        store.openReviewDeck(deckID: deckID)
                    }
                    .help(setSel.count == 1 ? "打开选中的复习卡片组" : "请选择一个复习卡片组")
                }

                ReaderCustomPopoverButton(
                    palette: palette,
                    arrowEdge: .top,
                    minWidth: 196,
                    isDisabled: setSel.isEmpty,
                    sections: {
                        var sections = [ReaderPopoverMenuSection(id: "root", items: [
                            ReaderPopoverMenuItem(id: "move.root", title: "根目录", iconKind: .libraryFolder) {
                                store.libraryMoveStudySets(ids: setSel, toFolderID: nil)
                            }
                        ])]
                        if !orderedFolders.isEmpty {
                            sections.append(ReaderPopoverMenuSection(id: "folders", items: orderedFolders.map { item in
                                let prefix = item.depth > 0 ? String(repeating: "    ", count: item.depth) + "↳ " : ""
                                return ReaderPopoverMenuItem(id: "move.\(item.folder.id)", title: "\(prefix)\(item.folder.name)", iconKind: .libraryFolder) {
                                    store.libraryMoveStudySets(ids: setSel, toFolderID: item.folder.id)
                                }
                            }))
                        }
                        return sections
                    }
                ) {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.libraryFolder, size: 15.5, lineWidth: 1.55)
                        Text("移动")
                            .font(AexusTokens.Typography.toolbarItem())
                    }
                    .foregroundStyle(setSel.isEmpty ? hudMuted : hudText)
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.subtleSurface.withOpacity(setSel.isEmpty ? 0.65 : 0.95).color)
                    )
                }
                .accessibilityLabel("移动")
                .help("移动到文件夹")

                batchCapsuleButton("收藏", icon: .star, disabled: setSel.isEmpty) {
                    store.librarySetPinStudySets(ids: setSel, isPinned: true)
                }

                batchCapsuleButton("标签", icon: .libraryTag, disabled: setSel.isEmpty) {
                    tagTarget = .batchStudySets(setSel)
                }

                batchCapsuleButton("移入回收站", icon: .libraryTrash, destructive: true, disabled: setSel.isEmpty) {
                    store.libraryMoveStudySetsToTrash(ids: setSel, isTrashed: true)
                }

                batchCapsuleButton("直接删除…", icon: .closeCross, destructive: true, disabled: setSel.isEmpty) {
                    let titles = store.studySets.filter { setSel.contains($0.id) }.map(\.title)
                    directDeleteTarget = .studySets(ids: setSel, titles: titles)
                }
                .readerLiveTestableControl(id: "reader.library.batchDirectDelete", label: "直接删除") {
                    guard !setSel.isEmpty else { return }
                    let titles = store.studySets.filter { setSel.contains($0.id) }.map(\.title)
                    directDeleteTarget = .studySets(ids: setSel, titles: titles)
                }
                .accessibilityIdentifier("reader.library.batchDirectDelete")
                .help("直接彻底删除所选学习集（不影响原本地文件）")
            }
        }
        .padding(.horizontal, AexusTokens.Spacing.xl)
        .frame(height: AexusTokens.floatingToolCapsuleHeight)
        .background(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.capsule, style: .continuous)
                .fill(hudSurface)
                .readerShadow(AexusTokens.Elevation.popover(isDark: palette.isDark))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AexusTokens.Radius.capsule, style: .continuous)
                .strokeBorder(hudBorder, lineWidth: AexusTokens.Stroke.hairline)
        )
    }

    func batchCapsuleButton(
        _ title: String,
        icon: ReaderIconKind,
        accent: Bool = false,
        destructive: Bool = false,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let disabledForeground = palette.secondaryText.withOpacity(palette.isDark ? 0.80 : 0.76).color
        let enabledForeground: Color = {
            if destructive { return palette.statusDanger.color }
            if accent { return palette.accent.color }
            return palette.primaryText.color
        }()
        let fill: Color = {
            if disabled {
                return palette.subtleSurface.withOpacity(palette.isDark ? 0.60 : 0.72).color
            }
            if destructive {
                return palette.statusDanger.withOpacity(palette.isDark ? 0.18 : 0.10).color
            }
            if accent {
                return palette.selectionFill.color
            }
            return palette.subtleSurface.color
        }()
        let stroke: Color = {
            if disabled {
                return palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.65).color
            }
            if destructive {
                return palette.statusDanger.withOpacity(0.32).color
            }
            if accent {
                return palette.accent.withOpacity(0.35).color
            }
            return palette.cardBorder.color
        }()

        return Button(action: action) {
            HStack(spacing: 5) {
                ReaderIcon(icon, size: 15, lineWidth: 1.5)
                Text(title)
                    .font(AexusTokens.Typography.toolbarItem(selected: accent && !disabled))
            }
            .foregroundStyle(disabled ? disabledForeground : enabledForeground)
            .padding(.horizontal, AexusTokens.Spacing.md)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .strokeBorder(stroke, lineWidth: AexusTokens.Stroke.hairline)
            )
        }
        .buttonStyle(.plain)
        .workspacePointingHand(!disabled)
        .disabled(disabled)
    }
}

@MainActor
private struct LibraryCreationActionsPopover: View {
    @ObservedObject var store: AexusWorkspaceStore
    @Binding var isPresented: Bool
    let onNewStudySet: () -> Void
    let onNewFolder: () -> Void
    var onNewNotebook: () -> Void = {}

    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
            Text("新建与导入")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, AexusTokens.Spacing.sm)

            Button {
                isPresented = false
                LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: store.selectedFolderID)
            } label: {
                LibraryPopoverActionLabel(title: "导入本地文档…", icon: .importDocument, shortcut: "⌘O", shortcutColor: palette.mutedText.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))

            Button {
                isPresented = false
                onNewNotebook()
            } label: {
                LibraryPopoverActionLabel(title: "新建笔记本…", icon: .libraryDocuments)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .accessibilityIdentifier("library.createBlankNotebook")

            Button {
                isPresented = false
                onNewStudySet()
            } label: {
                LibraryPopoverActionLabel(title: "新建学习集…", icon: .libraryStudySets, shortcut: "⌘N", shortcutColor: palette.mutedText.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))

            Button {
                isPresented = false
                onNewFolder()
            } label: {
                LibraryPopoverActionLabel(title: "新建文件夹…", icon: .libraryFolderPlus, shortcut: "⇧⌘N", shortcutColor: palette.mutedText.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: 0.5)
                .padding(.vertical, 3)

            Button {
                isPresented = false
                LibraryImportExportCoordinator.presentImportPackagePanel(store: store)
            } label: {
                LibraryPopoverActionLabel(title: "导入学习集备份…", icon: .importDocument)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))

            Button {
                isPresented = false
                store.libraryImportSampleTutorials()
            } label: {
                LibraryPopoverActionLabel(title: ReaderStrings.Library.openSampleGuide, icon: .libraryGuide)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
        }
        .font(AexusTokens.Typography.toolbarItem())
        .foregroundStyle(palette.primaryText.color)
        .padding(AexusTokens.Spacing.sm)
        .frame(width: 236)
        .readerPopoverChrome(palette: palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .presentationBackground(palette.cardElevatedBackground.color)
        .accessibilityIdentifier("reader.library.creationPopover")
    }
}

@MainActor
private struct LibraryReviewOptionsPopover: View {
    @ObservedObject var store: AexusWorkspaceStore
    let candidates: [StudySet]
    @Binding var isPresented: Bool

    private var palette: AexusThemePalette { store.palette }

    private func preferredReviewDeck(in liveCandidates: [StudySet]) -> (studySet: StudySet, hasDueCards: Bool)? {
        guard !liveCandidates.isEmpty else { return nil }
        let validIDs = Set(liveCandidates.map(\.id))
        let now = Date()
        var reviewableIDs = Set<String>()
        var dueIDs = Set<String>()
        for card in store.allFlashcards where validIDs.contains(card.studySetID) {
            reviewableIDs.insert(card.studySetID)
            if card.dueAt <= now { dueIDs.insert(card.studySetID) }
        }
        if let dueDeck = liveCandidates.first(where: { dueIDs.contains($0.id) }) {
            return (dueDeck, true)
        }
        guard let deck = liveCandidates.first(where: { reviewableIDs.contains($0.id) }) else { return nil }
        return (deck, false)
    }

    var body: some View {
        let liveCandidates = candidates.filter { !$0.isTrashed }
        let reviewDeck = preferredReviewDeck(in: liveCandidates)

        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
            Text("复习快捷操作")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, AexusTokens.Spacing.sm)

            Button {
                isPresented = false
                if let deck = reviewDeck?.studySet {
                    store.openReviewDeck(deckID: deck.id)
                }
            } label: {
                LibraryPopoverActionLabel(title: reviewDeck?.hasDueCards == true ? "开始到期复习" : "打开复习卡片组", icon: .play)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .disabled(reviewDeck == nil)

            Button {
                isPresented = false
                for ss in liveCandidates {
                    store.libraryGenerateFlashcardsForDeck(studySetID: ss.id)
                }
            } label: {
                LibraryPopoverActionLabel(title: "从学习集同步全部卡片到复习", icon: .refresh)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .disabled(liveCandidates.isEmpty)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: 0.5)
                .padding(.vertical, 2)

            Text("间隔复习调度算法")
                .font(AexusTokens.Typography.sectionHeader)
                .foregroundStyle(palette.mutedText.color)
                .padding(.horizontal, AexusTokens.Spacing.sm)

            ForEach(ReviewAlgorithm.allCases, id: \.self) { algorithm in
                libraryChoiceButton(algorithm.displayTitle, selected: store.reviewAlgorithm == algorithm) {
                    store.reviewAlgorithm = algorithm
                    isPresented = false
                }
            }
        }
        .font(AexusTokens.Typography.toolbarItem())
        .foregroundStyle(palette.primaryText.color)
        .padding(AexusTokens.Spacing.sm)
        .frame(width: 236)
        .readerPopoverChrome(palette: palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .presentationBackground(palette.cardElevatedBackground.color)
    }

    private func libraryChoiceButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AexusTokens.Spacing.sm) {
                Text(title)
                Spacer(minLength: 0)
                if selected {
                    ReaderIcon(.checkmark, size: 13.5, lineWidth: 1.60)
                        .foregroundStyle(palette.accent.color)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
    }
}

private struct LibraryPopoverActionLabel: View {
    let title: String
    let icon: ReaderIconKind
    var shortcut: String? = nil
    var shortcutColor: Color = .secondary

    var body: some View {
        HStack(spacing: AexusTokens.Spacing.sm) {
            ReaderIcon(icon, size: 16, lineWidth: 1.5)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: AexusTokens.Spacing.md)
            if let shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(AexusTokens.Typography.caption.monospacedDigit())
                    .foregroundStyle(shortcutColor)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// Provides the live library popover content for offscreen capture.
@MainActor
public enum LibraryToolbarPopoverSnapshotFactory {
    public static func makeCreationView(store: AexusWorkspaceStore) -> AnyView {
        AnyView(LibraryCreationActionsPopover(
            store: store, isPresented: .constant(false),
            onNewStudySet: {}, onNewFolder: {}
        ))
    }

    /// Supply the scene's real, ordered study-set candidates; an empty list preserves the live disabled state.
    public static func makeReviewOptionsView(store: AexusWorkspaceStore, candidates: [StudySet]) -> AnyView {
        AnyView(LibraryReviewOptionsPopover(
            store: store, candidates: candidates, isPresented: .constant(false)
        ))
    }
}
