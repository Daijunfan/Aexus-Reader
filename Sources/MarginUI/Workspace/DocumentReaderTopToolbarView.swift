import SwiftUI
import AppKit
import MarginCore
import ReaderEngine

/// Document navigation and reader controls have their own owner. Opening this
/// toolbar does not mount a study set or expose study-layout commands.
@MainActor
public struct DocumentReaderTopToolbarView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var undoManager = MarginUndoManager.shared
    @ObservedObject private var annotationSession = ReaderAnnotationSessionController.shared
    @ObservedObject private var epubNavigation = EPUBReaderNavigationCenter.shared
    @Environment(\.mn4WindowIsFullScreen) private var isWindowFullScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var isThemePopoverPresented: Bool
    @State private var hoveredPrimaryTool: ReaderToolMode?
    private let onAttachToStudySet: () -> Void
    private let isDocumentControls: Bool

    /// Exact 1:1 MN4 3-row classic Document Reader chrome:
    /// Row 1 (32pt): traffic lights + Sidebar + Home + `文档` blue pill | centered document title | `加入学习集`.
    /// Row 2 (34pt): raised top-rounded cover tabs + tab list (`↕`) + add (`+`) (hosted in DocumentReaderWorkspaceView).
    /// Row 3 (38pt): MN4 reading/annotation tools + `竖向阅读 ⌄` + settings + immersive + search + Page Finder `⌄` + research + `···`.
    public static let titlebarRailHeight: CGFloat = 32
    public static let navigationRowHeight: CGFloat = 32
    public static let documentControlsHeight: CGFloat = 38
    public static func totalTopHeaderHeight(isFullScreen: Bool) -> CGFloat {
        navigationRowHeight
    }
    private static let buttonWidth: CGFloat = 30
    private static let buttonHeight: CGFloat = 28
    private static let iconSize: CGFloat = 18.0
    private static let zoomRange: ClosedRange<Double> = {
        let definition = try? MarginPreferenceCatalog.definition(for: "reader.zoom")
        return (definition?.minimum ?? 0.25)...(definition?.maximum ?? 5.0)
    }()
    private static let primaryTools: [ReaderToolMode] = [
        .hand, .selectText, .rectExcerpt, .lassoExcerpt
    ]

    public init(
        store: MarginWorkspaceStore,
        isThemePopoverPresented: Binding<Bool>,
        isDocumentControls: Bool = false,
        onAttachToStudySet: @escaping () -> Void
    ) {
        self.store = store
        self._isThemePopoverPresented = isThemePopoverPresented
        self.isDocumentControls = isDocumentControls
        self.onAttachToStudySet = onAttachToStudySet
    }

    private var palette: MarginThemePalette { store.palette }
    private var hasDocument: Bool { store.activeDocument?.isTrashed == false }
    private var isPenBoxVisible: Bool {
        store.readerToolMode != .selectText || annotationSession.isPenBoxPinnedVisible
    }

    public var body: some View {
        Group {
            if isDocumentControls {
                documentControls
            } else {
                navigationBar
                    .frame(height: Self.navigationRowHeight)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isDocumentControls ? Self.documentControlsHeight : Self.navigationRowHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            palette.toolbarBackground.color
                .overlay {
                    DocumentReaderToolbarDragBackground(
                        identifier: isDocumentControls ? "document.readerToolbar" : "document.topToolbar"
                    )
                    .allowsHitTesting(false)
                }
        }
        .overlay(alignment: .bottom) {
            WorkspaceHairline(.horizontal, palette: palette)
                .allowsHitTesting(false)
        }
        .workspaceArrowCursor()
        .onChange(of: store.activeDocument?.id) { _, _ in
            isThemePopoverPresented = false
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isDocumentControls ? "document.readerToolbar" : "document.topToolbar")
    }

    /// Row 1 (32pt unified titlebar): traffic lights clearance, Sidebar + Home + `文档` blue pill,
    /// centered document title, and `加入学习集` on the right.
    private var navigationBar: some View {
        ZStack {
            HStack(spacing: 8) {
                navigationControls
                    .fixedSize()
                Text("文档")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.accent.color)
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(height: 22)
                    .background(palette.selectionFill.color.opacity(0.75), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityIdentifier("document.navigation.selected")

                Spacer(minLength: 8)

                attachButton
                    .fixedSize()
            }
            .padding(.leading, isWindowFullScreen ? 12 : max(76, MarginTokens.trafficLightsClearanceWidth + 2))
            .padding(.trailing, MarginTokens.Spacing.md)

            documentTitle
                .padding(.horizontal, 196)
                .allowsHitTesting(false)
        }
    }

    /// Row 3 (38pt classic MN4 document controls):
    /// Left: Gear ⌄ | Hand | A (blue fill + underline) | Rect | Lasso | Pen-box
    /// Right: 竖向阅读 ⌄ | Reading Settings | Immersive | Search | Page Finder ⌄ | Research | ···
    private var documentControls: some View {
        GeometryReader { geometry in
            HStack(spacing: 6) {
                readerToolMenu
                    .disabled(!hasDocument)
                if geometry.size.width >= 520 {
                    primaryToolRun
                        .disabled(!hasDocument)
                }
                penBoxButton

                Spacer(minLength: 6)

                if geometry.size.width >= 680 {
                    readingModeMenu
                        .disabled(!hasDocument)
                }
                appearanceButton
                if geometry.size.width >= 600 {
                    immersiveButton
                }
                searchButton
                pageFinderControls
                if geometry.size.width >= 560 {
                    researchButton
                }
                moreMenu
            }
            .padding(.horizontal, 10)
            .frame(height: Self.documentControlsHeight)
        }
        .frame(height: Self.documentControlsHeight)
    }

    private var readingModeLabel: String {
        switch store.readerDisplayMode {
        case .continuous: return "竖向阅读"
        case .singlePage: return "翻页阅读"
        case .twoPage: return "双页阅读"
        }
    }

    private var readingModeMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 168,
            isDisabled: !hasDocument,
            items: {
                var items: [MN4PopoverMenuItem] = [
                    MN4PopoverMenuItem(
                        id: "readingMode.continuous",
                        title: "竖向阅读",
                        isSelected: store.readerDisplayMode == .continuous
                    ) {
                        store.readerDisplayMode = .continuous
                    },
                    MN4PopoverMenuItem(
                        id: "readingMode.singlePage",
                        title: "翻页阅读",
                        isSelected: store.readerDisplayMode == .singlePage
                    ) {
                        store.readerDisplayMode = .singlePage
                    }
                ]
                if store.activeDocument?.format == .pdf || store.activeDocument?.format == .epub {
                    items.append(MN4PopoverMenuItem(
                        id: "readingMode.twoPage",
                        title: "双页模式",
                        isSelected: store.readerDisplayMode == .twoPage || (store.readerDisplayMode == .continuous && store.readerTwoPageContinuous),
                        isToggle: true
                    ) {
                        if store.readerDisplayMode == .continuous && store.activeDocument?.format == .pdf {
                            store.readerTwoPageContinuous.toggle()
                        } else {
                            store.readerDisplayMode = store.readerDisplayMode == .twoPage ? .singlePage : .twoPage
                        }
                    })
                }
                return items
            }
        ) {
            HStack(spacing: 5) {
                Image(systemName: store.readerDisplayMode == .continuous ? "arrow.up.and.down.square" : "book.pages")
                    .font(.system(size: 13.5, weight: .regular))
                Text(readingModeLabel)
                    .font(MarginTokens.Typography.toolbarItem())
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.75)
            }
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, 6)
            .frame(height: Self.buttonHeight)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("阅读翻页模式：\(readingModeLabel)")
        .accessibilityIdentifier("document.topbar.readingMode")
        .help("切换竖向阅读、翻页阅读与双页模式")
    }

    private var researchButton: some View {
        Button {
            isThemePopoverPresented = false
            withAnimation(MarginTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                store.isResearchDrawerOpen.toggle()
            }
        } label: {
            MarginMN4Icon(.splitLeftDocRightMap, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: store.isResearchDrawerOpen))
        .disabled(!hasDocument)
        .accessibilityLabel(store.isResearchDrawerOpen ? "隐藏研究浏览器" : "显示研究浏览器")
        .accessibilityIdentifier("document.topbar.research")
        .help("研究浏览器侧栏")
    }

    private var ocrQuickButton: some View {
        Button {
            guard store.isDocumentReaderVisible, hasDocument else { return }
            activate(.ocrBox)
        } label: {
            MarginMN4Icon(.excerptVisionOCR, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: store.readerToolMode == .ocrBox))
        .disabled(!hasDocument)
        .accessibilityLabel("OCR 识别")
        .accessibilityIdentifier("document.topbar.ocr")
        .help("离线 Vision OCR 框选识别")
    }

    private var immersiveButton: some View {
        Button {
            isThemePopoverPresented = false
            store.isReaderImmersive = true
        } label: {
            MarginMN4Icon(.collapseDiagonalArrows, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle())
        .disabled(!hasDocument)
        .accessibilityLabel("沉浸模式")
        .accessibilityIdentifier("document.topbar.immersive")
        .help("沉浸模式：隐藏工具栏，扩大阅读空间")
    }

    private var navigationControls: some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(WorkspaceMotion.panelSpring) {
                    store.isDocumentLibrarySidebarOpen.toggle()
                }
            } label: {
                MarginMN4Icon(.sidebarToggleWithMenu, size: Self.iconSize)
                    .frame(width: Self.buttonWidth, height: Self.buttonHeight)
            }
            .buttonStyle(buttonStyle(isSelected: store.isDocumentLibrarySidebarOpen))
            .mn4LiveTestableControl(id: "document.topbar.sidebar", label: "文档库侧栏") {
                withAnimation(WorkspaceMotion.panelSpring) {
                    store.isDocumentLibrarySidebarOpen.toggle()
                }
            }
            .accessibilityLabel(store.isDocumentLibrarySidebarOpen ? "隐藏文档库侧栏" : "显示文档库侧栏")
            .accessibilityIdentifier("document.topbar.sidebar")
            .help("文档库侧栏：查找、打开与导入文档")

            Button {
                isThemePopoverPresented = false
                store.openLibrary(section: .documents)
            } label: {
                // Unified 17pt optical scale matching sidebar/home glyphs (MN4 ref).
                Image(systemName: "house")
                    .font(.system(size: 16.5, weight: .regular))
                    .frame(width: Self.buttonWidth, height: Self.buttonHeight)
            }
            .buttonStyle(buttonStyle())
            .mn4LiveTestableControl(id: "document.topbar.home", label: "返回文档资料库") {
                isThemePopoverPresented = false
                store.openLibrary(section: .documents)
            }
            .accessibilityLabel("返回文档资料库")
            .accessibilityIdentifier("document.topbar.home")
            .help("返回文档资料库")
        }
        .fixedSize()
    }

    private var documentTitle: some View {
        Text(store.activeDocument?.title ?? "文档阅读")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.primaryText.color)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(store.activeDocument?.title ?? "文档阅读")
            .accessibilityIdentifier("document.topbar.title")
    }

    private var primaryToolRun: some View {
        HStack(spacing: 4) {
            ForEach(Self.primaryTools.filter { $0.supports(documentFormat: store.activeDocument?.format) }, id: \.self) { tool in
                let isSelected = store.readerToolMode == tool
                let isHovered = hoveredPrimaryTool == tool
                Button {
                    activate(tool)
                } label: {
                    MN4ReaderVectorIcon(
                        MN4ReaderVectorGlyphKind.forTool(tool),
                        size: Self.iconSize,
                        lineWidth: 1.5,
                        isSelected: isSelected
                    )
                    .frame(width: 34, height: Self.documentControlsHeight)
                    .foregroundStyle(isSelected ? palette.accent.color : (isHovered ? palette.primaryText.color : palette.secondaryText.color))
                    .background {
                        if isHovered && !isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.hoverFill.color)
                                .padding(.vertical, 5)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if isSelected {
                            Rectangle()
                                .fill(palette.accent.color)
                                .frame(height: 2)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredPrimaryTool = hovering ? tool : (hoveredPrimaryTool == tool ? nil : hoveredPrimaryTool)
                }
                .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .workspacePointingHand(hasDocument)
                .accessibilityLabel(tool.displayTitle)
                .accessibilityValue(isSelected ? "已选择" : "")
                .accessibilityIdentifier("document.topbar.tool.\(tool.rawValue)")
                .help(tool == .hand ? "抓手平移；Shift 拖选文字或区域，再拖到标签页重组" : tool.displayTitle)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("document.topbar.tools")
    }

    private var readerToolMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 204,
            isDisabled: !hasDocument,
            items: { readerToolPopoverItems() }
        ) {
            HStack(spacing: 2) {
                MarginMN4Icon(.librarySettings, size: Self.iconSize, lineWidth: 1.5)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.0, weight: .semibold))
                    .opacity(0.72)
            }
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, 4)
            .frame(height: Self.buttonHeight)
        }
        .accessibilityLabel("阅读工具，当前：\(store.readerToolMode.displayTitle)")
        .accessibilityIdentifier("document.topbar.toolsMenu")
        .help("阅读工具与摘录设置")
    }

    private func readerToolPopoverItems() -> [MN4PopoverMenuItem] {
        let items = ReaderToolMode.allCases.filter { $0.supports(documentFormat: store.activeDocument?.format) }.map { tool in
            MN4PopoverMenuItem(
                id: "tool.\(tool.rawValue)",
                title: tool.displayTitle,
                iconKind: iconKind(for: tool),
                isSelected: store.readerToolMode == tool
            ) {
                activate(tool)
            }
        }
        guard store.activeDocument?.format == .pdf else { return items }
        return items + [MN4PopoverMenuItem(id: "hand-double-click-note", title: "手形双击插入扩展笔记",
            isSelected: store.readerHandDoubleClickNote, isToggle: true) { store.readerHandDoubleClickNote.toggle() }]
    }

    private func iconKind(for tool: ReaderToolMode) -> MarginMN4IconKind {
        switch tool {
        case .hand: return .handPan
        case .selectText: return .textCursor
        case .extendNote: return .extendMargin
        case .rectExcerpt: return .marqueeSelect
        case .lassoExcerpt: return .lassoSelect
        case .ocrBox: return .excerptVisionOCR
        case .pen: return .inkPen
        case .highlighter: return .highlighter
        case .eraser: return .eraser
        case .shapeRect: return .shapeRect
        case .shapeArrow: return .shapeArrow
        case .textbox: return .excerptCommentBubble
        }
    }

    private var readerToolMenuItems: some View {
        ForEach(ReaderToolMode.allCases.filter { $0.supports(documentFormat: store.activeDocument?.format) }, id: \.self) { tool in
            Toggle(isOn: Binding(
                get: { store.readerToolMode == tool },
                set: { selected in if selected { activate(tool) } }
            )) {
                Label {
                    Text(tool.displayTitle)
                } icon: {
                    MN4ReaderVectorIcon(MN4ReaderVectorGlyphKind.forTool(tool))
                }
            }
        }
    }

    private var penBoxButton: some View {
        Button {
            guard store.isDocumentReaderVisible, hasDocument else { return }
            withAnimation(WorkspaceMotion.snappySpring) {
                annotationSession.setPenBoxVisible(!isPenBoxVisible, in: store)
            }
        } label: {
            MarginMN4Icon(.inkPen, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: isPenBoxVisible))
        .disabled(!hasDocument)
        .contextMenu { readerToolMenuItems }
        .accessibilityLabel(isPenBoxVisible ? "收起批注工具箱" : "展开批注工具箱")
        .accessibilityIdentifier("document.topbar.penBox")
        .help("批注工具箱：笔、荧光笔、橡皮与标注")
    }

    private var textboxToolButton: some View {
        Button {
            guard store.isDocumentReaderVisible, hasDocument else { return }
            withAnimation(WorkspaceMotion.snappySpring) {
                annotationSession.setPenBoxVisible(true, in: store)
            }
            activate(.textbox)
        } label: {
            Image(systemName: "t.square")
                .font(.system(size: 16.5, weight: .regular))
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: store.readerToolMode == .textbox))
        .disabled(!hasDocument)
        .accessibilityLabel("文本框批注")
        .accessibilityIdentifier("document.topbar.textbox")
        .help("在页面添加文本框批注")
    }

    private var imageExcerptToolButton: some View {
        Button {
            guard store.isDocumentReaderVisible, hasDocument else { return }
            activate(.ocrBox)
        } label: {
            MarginMN4Icon(.imagePhoto, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: store.readerToolMode == .ocrBox))
        .disabled(!hasDocument)
        .accessibilityLabel("图片与 OCR 框选摘录")
        .accessibilityIdentifier("document.topbar.imageExcerpt")
        .help("图片与离线 OCR 框选摘录")
    }

    private var attachButton: some View {
        Button {
            isThemePopoverPresented = false
            onAttachToStudySet()
        } label: {
            HStack(spacing: 4) {
                MarginMN4Icon(.libraryAddStudySet, size: 16.5)
                Text("加入学习集")
                    .font(MarginTokens.Typography.toolbarItem())
            }
            .padding(.horizontal, 5)
            .frame(height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle())
        .disabled(!hasDocument)
        .fixedSize()
        .accessibilityIdentifier("document.topbar.attachStudySet")
        .help("选择已有学习集或新建学习集，关联当前文档")
    }

    private var searchButton: some View {
        Button {
            guard store.isDocumentReaderVisible, hasDocument else { return }
            isThemePopoverPresented = false
            store.isShortcutHUDPresented = false
            store.isOmniSearchPresented = false
            guard let showFind = ReaderEngineBridgeRegistry.shared.showFindHandler else {
                store.showToast("阅读器正在准备，请稍后重试文档内查找")
                return
            }
            showFind()
        } label: {
            MarginMN4Icon(.documentSearch, size: Self.iconSize)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle())
        .disabled(!hasDocument)
        .contextMenu {
            Button("搜索全部文档与摘录") {
                isThemePopoverPresented = false
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = true
            }
        }
        .accessibilityLabel("文档内查找")
        .accessibilityIdentifier("document.topbar.search")
        .help("文档内查找 (⌘F)；右键可搜索全部文档与摘录")
    }

    private var appearanceButton: some View {
        Button {
            store.isOmniSearchPresented = false
            isThemePopoverPresented.toggle()
        } label: {
            MN4ToolbarVectorIcon(.pageDisplaySliders, size: Self.iconSize, lineWidth: 1.5)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .buttonStyle(buttonStyle(isSelected: isThemePopoverPresented))
        .popover(isPresented: $isThemePopoverPresented, arrowEdge: .bottom) {
            ThemeAppearancePopoverView(store: store, initiallyExpanded: true)
                .onExitCommand { isThemePopoverPresented = false }
        }
        .accessibilityLabel("阅读显示与外观")
        .accessibilityIdentifier("document.topbar.appearance")
        .help("缩放、翻页模式、页面裁剪与五种阅读主题")
    }

    private var pageFinderControls: some View {
        HStack(spacing: 0) {
            Button {
                isThemePopoverPresented = false
                withAnimation(MarginTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: reduceMotion)) {
                    store.isLeftDrawerOpen.toggle()
                }
            } label: {
                MarginMN4Icon(.readerPageFinder, size: Self.iconSize)
                    .frame(width: Self.buttonWidth, height: Self.buttonHeight)
            }
            .buttonStyle(buttonStyle(isSelected: store.isLeftDrawerOpen))
            .disabled(!hasDocument)
            .accessibilityLabel(store.isLeftDrawerOpen ? "隐藏书页查找" : "显示书页查找")
            .accessibilityValue(store.activeDrawerTab.displayTitle)
            .accessibilityIdentifier("document.topbar.pageFinder")
            .help("右侧书页查找：目录、缩略图、书签、标注与卡片")

            MN4CustomPopoverButton(
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 154,
                isDisabled: !hasDocument,
                items: {
                    ReaderDrawerTab.allCases.map { tab in
                        MN4PopoverMenuItem(
                            id: "pfMenu.\(tab.rawValue)",
                            title: tab.displayTitle,
                            iconKind: drawerIcon(for: tab),
                            isSelected: store.isLeftDrawerOpen && store.activeDrawerTab == tab
                        ) {
                            showPageFinder(tab)
                        }
                    }
                }
            ) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 14, height: Self.buttonHeight)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("选择书页查找分栏")
            .accessibilityIdentifier("document.topbar.pageFinderMenu")
            .help("切换目录、缩略图、书签、手写与卡片")
        }
    }

    private var moreMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 224,
            controlID: "document.topbar.more",
            controlLabel: "文档更多设置",
            sections: { morePopoverSections() }
        ) {
            MarginMN4Icon(.ellipsis, size: Self.iconSize)
                .foregroundStyle(palette.secondaryText.color)
                .frame(width: Self.buttonWidth, height: Self.buttonHeight)
        }
        .accessibilityLabel("文档更多设置")
        .accessibilityIdentifier("document.topbar.more")
        .help("更多工具、撤销重做、书签、位置与缩放")
    }

    private func morePopoverSections() -> [MN4PopoverMenuSection] {
        var sections: [MN4PopoverMenuSection] = []
        if let doc = store.activeDocument {
            sections.append(MN4PopoverMenuSection(id: "versions", items: [
                MN4PopoverMenuItem(id: "document.history", title: "历史版本…", accessibilityIdentifier: "document.history") {
                    store.openNotebookHistory(for: .init(kind: .document, id: doc.id))
                }
            ]))
        }

        // 1. Undo/Redo & Appearance / Immersive / Research
        sections.append(MN4PopoverMenuSection(id: "editHistory", items: [
            MN4PopoverMenuItem(
                id: "more.undo",
                title: annotationSession.latestUnifiedUndoName(in: store).map { "撤销：\($0)" } ?? "撤销",
                shortcut: "⌘Z",
                isDisabled: !hasDocument || !annotationSession.canUnifiedUndo(in: store),
                accessibilityIdentifier: "document.topbar.undo"
            ) {
                annotationSession.unifiedUndo(in: store)
            },
            MN4PopoverMenuItem(
                id: "more.redo",
                title: annotationSession.latestUnifiedRedoName(in: store).map { "重做：\($0)" } ?? "重做",
                shortcut: "⇧⌘Z",
                isDisabled: !hasDocument || !annotationSession.canUnifiedRedo(in: store),
                accessibilityIdentifier: "document.topbar.redo"
            ) {
                annotationSession.unifiedRedo(in: store)
            }
        ]))

        sections.append(MN4PopoverMenuSection(id: "appearance", title: "阅读设置", items: [
            MN4PopoverMenuItem(
                id: "more.appearance",
                title: "阅读显示与主题设置…",
                iconKind: .colorPalette,
                accessibilityIdentifier: "document.topbar.appearance"
            ) {
                store.isOmniSearchPresented = false
                DispatchQueue.main.async {
                    isThemePopoverPresented = true
                }
            },
            .extendedNoteMargin(for: store),
            MN4PopoverMenuItem(
                id: "more.immersive",
                title: "沉浸阅读模式",
                iconKind: .collapseDiagonalArrows,
                isSelected: store.isReaderImmersive,
                isToggle: true,
                isDisabled: !hasDocument,
                accessibilityIdentifier: "document.topbar.immersive"
            ) {
                store.isReaderImmersive.toggle()
            },
            MN4PopoverMenuItem(
                id: "more.research",
                title: "研究浏览器",
                iconKind: .search,
                isSelected: store.isResearchDrawerOpen,
                isToggle: true,
                isDisabled: !hasDocument,
                accessibilityIdentifier: "document.topbar.research"
            ) {
                withAnimation(WorkspaceMotion.panelSpring) {
                    store.isResearchDrawerOpen.toggle()
                }
            }
        ]))

        // 2. Reading Position & Page Jump
        var navItems: [MN4PopoverMenuItem] = [
            MN4PopoverMenuItem(
                id: "nav.back",
                title: "后退阅读位置",
                shortcut: "⌘[",
                iconKind: .chevronLeft,
                isDisabled: !store.canNavigateReadingBack
            ) { store.navigateReadingBack() },
            MN4PopoverMenuItem(
                id: "nav.forward",
                title: "前进阅读位置",
                shortcut: "⌘]",
                iconKind: .chevronRight,
                isDisabled: !store.canNavigateReadingForward
            ) { store.navigateReadingForward() }
        ]
        if let document = store.activeDocument, !document.isTrashed {
            if document.format == .pdf {
                navItems.append(MN4PopoverMenuItem(id: "nav.reorganize", title: "重组书页…", systemImage: "doc.on.doc") {
                    store.virtualPDFEditorRequest = document.virtualPDF == nil
                        ? .init(mode: .create, selection: .init(documentID: document.id, firstPage: store.activePageIndex))
                        : .init(mode: .edit(document.id))
                })
                if document.virtualPDF != nil {
                    navItems.append(MN4PopoverMenuItem(id: "nav.sourcePage", title: "打开来源页", systemImage: "arrow.up.right.square") {
                        store.jumpToVirtualPDFSource(document: document, pageIndex: store.activePageIndex)
                    })
                }
            }
            navItems.append(MN4PopoverMenuItem(
                id: "nav.jump",
                title: document.format == .epub ? "转到章节或阅读进度…" : "转到指定页码…",
                shortcut: "⌘G",
                iconKind: .readerPageFinder
            ) {
                isThemePopoverPresented = false
                if let showJump = ReaderEngineBridgeRegistry.shared.showPageJumpHandler {
                    showJump(document.id)
                } else {
                    store.showToast("阅读器正在准备，请稍后重试跳转")
                }
            })
            navItems.append(MN4PopoverMenuItem(
                id: "nav.prev",
                title: "上一页",
                isDisabled: !canTurnPage(-1, document: document)
            ) { turnPage(-1, document: document) })
            navItems.append(MN4PopoverMenuItem(
                id: "nav.next",
                title: "下一页",
                isDisabled: !canTurnPage(1, document: document)
            ) { turnPage(1, document: document) })
        }
        sections.append(MN4PopoverMenuSection(id: "position", title: "阅读位置", items: navItems))

        // 3. Bookmarks & Page Finder Submenu
        var finderItems: [MN4PopoverMenuItem] = []
        if let document = store.activeDocument, !document.isTrashed {
            finderItems.append(bookmarkSubmenuItem(for: document))
        }
        finderItems.append(MN4PopoverMenuItem(
            id: "more.pageFinderTabs",
            title: "书页查找分栏",
            iconKind: .readerContents,
            isDisabled: !hasDocument,
            children: [
                MN4PopoverMenuSection(id: "pf.tabs", items: ReaderDrawerTab.allCases.map { tab in
                    MN4PopoverMenuItem(
                        id: "pf.\(tab.rawValue)",
                        title: tab.displayTitle,
                        iconKind: drawerIcon(for: tab),
                        isSelected: store.isLeftDrawerOpen && store.activeDrawerTab == tab
                    ) { showPageFinder(tab) }
                })
            ]
        ))
        finderItems.append(MN4PopoverMenuItem(
            id: "more.tools",
            title: "阅读工具",
            iconKind: .librarySettings,
            isDisabled: !hasDocument,
            children: [MN4PopoverMenuSection(id: "tools.list", items: readerToolPopoverItems())]
        ))
        finderItems.append(MN4PopoverMenuItem(
            id: "more.zoom",
            title: "页面缩放（\(Int(round(store.readerZoomScale * 100)))%）",
            iconKind: .search,
            isDisabled: !hasDocument,
            children: [MN4PopoverMenuSection(id: "zoom.list", items: [
                MN4PopoverMenuItem(id: "zoom.in", title: "放大", shortcut: "⌘+", isDisabled: store.readerZoomScale >= Self.zoomRange.upperBound) {
                    store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale + 0.15) * 100) / 100))
                },
                MN4PopoverMenuItem(id: "zoom.reset", title: "原始大小（100%）", shortcut: "⌘0") {
                    store.readerZoomScale = 1
                },
                MN4PopoverMenuItem(id: "zoom.out", title: "缩小", shortcut: "⌘-", isDisabled: store.readerZoomScale <= Self.zoomRange.lowerBound) {
                    store.readerZoomScale = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, round((store.readerZoomScale - 0.15) * 100) / 100))
                }
            ])]
        ))
        sections.append(MN4PopoverMenuSection(id: "toolsAndBookmarks", items: finderItems))

        // 4. View Toggles
        sections.append(MN4PopoverMenuSection(id: "view", title: "视图显示", items: [
            MN4PopoverMenuItem(id: "view.lib", title: "文档库侧栏", isSelected: store.isDocumentLibrarySidebarOpen, isToggle: true) {
                store.isDocumentLibrarySidebarOpen.toggle()
            },
            MN4PopoverMenuItem(id: "view.tabs", title: "显示文档标签页", isSelected: store.readerShowsDocumentTabs, isToggle: true) {
                store.readerShowsDocumentTabs.toggle()
            },
            MN4PopoverMenuItem(id: "view.progress", title: "显示滚动条", isSelected: store.readerShowsProgress, isToggle: true) {
                store.readerShowsProgress.toggle()
            },
            MN4PopoverMenuItem(id: "view.annotations", title: "显示标注", isSelected: store.readerShowsAnnotations, isToggle: true) {
                store.readerShowsAnnotations.toggle()
            }
        ]))

        return sections
    }

    private func bookmarkSubmenuItem(for document: MarginDocument) -> MN4PopoverMenuItem {
        let pageCount = max(1, document.pageCount)
        let currentPage = min(pageCount - 1, max(0, store.activePageIndex))
        let bookmarks = Set(document.bookmarks.filter { (0..<pageCount).contains($0) }).sorted()
        let isBookmarked = store.activeDocument?.id == document.id
            && store.activeDocument?.bookmarks.contains(currentPage) == true

        var items: [MN4PopoverMenuItem] = [
            MN4PopoverMenuItem(
                id: "bm.toggle",
                title: document.format == .epub ? "当前章节书签" : "当前页书签",
                iconKind: .bookmark,
                isSelected: isBookmarked,
                isToggle: true
            ) {
                guard let active = store.activeDocument,
                      active.id == document.id, !active.isTrashed,
                      (0..<max(1, active.pageCount)).contains(currentPage) else { return }
                store.toggleBookmark(documentID: active.id, pageIndex: currentPage)
            }
        ]
        for page in bookmarks {
            items.append(MN4PopoverMenuItem(
                id: "bm.go.\(page)",
                title: "第 \(page + 1) \(document.format == .epub ? "章" : "页")",
                isSelected: page == currentPage
            ) {
                jumpToPage(page, documentID: document.id)
            })
        }
        items.append(MN4PopoverMenuItem(id: "bm.manage", title: "管理书签…") {
            showPageFinder(.bookmarks)
        })

        return MN4PopoverMenuItem(
            id: "more.bookmarks",
            title: "书签",
            iconKind: .bookmark,
            children: [MN4PopoverMenuSection(id: "bm.list", items: items)]
        )
    }

    private func showPageFinder(_ tab: ReaderDrawerTab) {
        guard store.isDocumentReaderVisible, hasDocument else { return }
        isThemePopoverPresented = false
        store.activeDrawerTab = tab
        withAnimation(WorkspaceMotion.panelSpring) {
            store.isLeftDrawerOpen = true
        }
    }

    private func canTurnPage(_ direction: Int, document: MarginDocument) -> Bool {
        guard store.activeDocument?.id == document.id, !document.isTrashed else { return false }
        if document.format == .epub {
            guard let location = epubNavigation.location(for: document.id) else { return false }
            return direction < 0
                ? location.sectionIndex > 0 || location.viewportPageIndex > 0
                : location.sectionIndex < location.sectionCount - 1 || location.viewportPageIndex < location.viewportPageCount - 1
        }
        return direction < 0 ? store.activePageIndex > 0 : store.activePageIndex < max(0, document.pageCount - 1)
    }

    private func turnPage(_ direction: Int, document: MarginDocument) {
        guard canTurnPage(direction, document: document) else { return }
        isThemePopoverPresented = false
        if document.format == .epub {
            epubNavigation.step(documentID: document.id, direction: direction)
        } else {
            jumpToPage(store.activePageIndex + direction, documentID: document.id)
        }
    }

    private func jumpToBoundary(last: Bool, document: MarginDocument) {
        guard store.activeDocument?.id == document.id, !document.isTrashed else { return }
        if document.format == .epub {
            guard let location = epubNavigation.location(for: document.id) else { return }
            isThemePopoverPresented = false
            store.recordReadingJump(fromDocID: document.id, fromPage: store.activePageIndex)
            epubNavigation.seek(documentID: document.id, sectionIndex: last ? location.sectionCount - 1 : 0, fraction: last ? 1 : 0)
        } else {
            jumpToPage(last ? max(0, document.pageCount - 1) : 0, documentID: document.id)
        }
    }

    /// Explicit menu navigation shares the reader's history and source-location path.
    private func jumpToPage(_ pageIndex: Int, documentID: String) {
        guard store.isDocumentReaderVisible,
              let document = store.activeDocument,
              document.id == documentID, !document.isTrashed else { return }
        let target = min(max(0, document.pageCount - 1), max(0, pageIndex))
        if document.format == .epub {
            guard target != store.activePageIndex || (epubNavigation.location(for: document.id)?.characterOffset ?? 0) > 0 else { return }
            isThemePopoverPresented = false
            store.recordReadingJump(fromDocID: document.id, fromPage: store.activePageIndex)
            epubNavigation.seek(documentID: document.id, sectionIndex: target, fraction: 0)
            return
        }
        guard target != store.activePageIndex else { return }
        isThemePopoverPresented = false
        store.recordReadingJump(fromDocID: document.id, fromPage: store.activePageIndex)
        store.updateDocumentProgress(documentID: document.id, pageIndex: target)
        guard store.activeDocument?.id == document.id, store.activePageIndex == target else { return }
        store.latestPulseJump = PulseJumpRequest(
            studySetID: nil,
            documentID: document.id,
            pageIndex: target
        )
    }

    private var separator: some View {
        Rectangle()
            .fill(palette.divider.withOpacity(0.75).color)
            .frame(width: MarginTokens.Stroke.hairline, height: 15)
            .allowsHitTesting(false)
    }

    private func buttonStyle(isSelected: Bool = false) -> WorkspaceToolbarButtonStyle {
        WorkspaceToolbarButtonStyle(
            isSelected: isSelected,
            palette: palette,
            cornerRadius: 6,
            horizontalPadding: 0,
            height: Self.buttonHeight
        )
    }

    private func activate(_ tool: ReaderToolMode) {
        guard store.isDocumentReaderVisible, hasDocument else { return }
        if store.readerToolMode != tool {
            annotationSession.pendingSelection = nil
            store.readerToolMode = tool
        }
    }

    private func drawerIcon(for tab: ReaderDrawerTab) -> MarginMN4IconKind {
        // Use the document-controls asset, distinct from the Page Finder's open book.
        switch tab {
        case .toc: return .readerContents
        case .thumbnails: return .gridView
        case .bookmarks: return .bookmark
        case .excerpts: return .excerptCommentBubble
        default: return .inkPen
        }
    }
}

private struct DocumentReaderToolbarDragBackground: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> NSView {
        let view = DragView()
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(true)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
