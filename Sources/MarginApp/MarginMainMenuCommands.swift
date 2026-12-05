import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import MarginCore
import ReaderEngine
import MindMapEngine
import ReviewEngine
import MarginUI
import XmindApp
import XmindUI

// MARK: - 1:1 MarginNote 4 Native macOS Menu Bar & Keyboard Shortcuts (Zero Cloud / Zero Paywall)

@MainActor
public struct MarginMainMenuCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var store: MarginWorkspaceStore
    @ObservedObject private var undoManager: MarginUndoManager = .shared
    @ObservedObject private var annotationSession: ReaderAnnotationSessionController = .shared
    @ObservedObject private var nativeTextUndo = MN4NativeTextUndoContext.shared
    @ObservedObject private var reviewUndo = ReviewSessionUndoBridge.shared

    public init(store: MarginWorkspaceStore) {
        self._store = ObservedObject(wrappedValue: store)
    }

    public init() {
        self._store = ObservedObject(wrappedValue: MarginWorkspaceStore.shared)
    }

    public var body: some Commands {
        fileMenuCommands
        undoRedoMenuCommands
        windowSizeMenuCommands
        viewAndThemeMenuCommands
        mindMapAndExcerptMenuCommands
        reviewAndSearchMenuCommands
    }

    // MARK: - 0. 窗口尺寸菜单 (`Window` — Remap Minimize to `⌃⌘M` so `⌘M` Never Minimizes Study Window!)

    @CommandsBuilder
    private var windowSizeMenuCommands: some Commands {
        CommandGroup(replacing: .windowSize) {
            Button("最小化窗口") {
                NSApp.keyWindow?.miniaturize(nil)
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(NSApp.keyWindow == nil)

            Button("缩放窗口") {
                NSApp.keyWindow?.zoom(nil)
            }
            .disabled(NSApp.keyWindow == nil)
        }
    }

    // MARK: - 1. 文件菜单 (`File`)

    @CommandsBuilder
    private var fileMenuCommands: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(MarginMN4Strings.Library.newMindMapNotebook) {
                createNewStudySetAction()
            }
            .keyboardShortcut("n", modifiers: [.command])

            Button(MarginMN4Strings.Library.newFolder) {
                createNewCategoryFolderAction()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(!store.isLibraryVisible)

            Button("脑图文件…") { openWindow(id: XmindFileScene.windowID) }

            Divider()

            Button("导入文档 (PDF / EPUB / 文本 / Office / 图片)…") {
                presentImportDocumentsPanel()
            }
            .keyboardShortcut("o", modifiers: [.command])

            Button(MarginMN4Strings.Library.importMarginNotes) {
                presentImportPackagePanel()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])

            Button(MarginMN4Strings.Library.openSampleGuide) {
                store.libraryImportSampleTutorials()
            }
        }

        CommandGroup(replacing: .importExport) {
            Menu("导出学习集") {
                Button("导出到 Markdown / Obsidian (.md)…") {
                    presentExportStudySetPanel(format: .markdown)
                }

                Button("导出特定的卡片到 Anki (.apkg)…") {
                    presentExportStudySetPanel(format: .anki)
                }

                Button("导出到 OmniOutliner / OPML (.opml)…") {
                    presentExportStudySetPanel(format: .opml)
                }

                Divider()

                Button("导出带批注 PDF (.pdf)…") {
                    presentExportStudySetPanel(format: .annotatedPDF)
                }

                Button("导出高清脑图长图 (.png)…") {
                    presentExportStudySetPanel(format: .png)
                }

                Button("导出矢量脑图 (.svg)…") {
                    presentExportStudySetPanel(format: .svg)
                }

                Divider()

                Button("导出学习集备份 (.marginpkg)…") {
                    presentExportStudySetPanel(format: .marginPkg)
                }
            }
            .disabled(resolvedTargetStudySet == nil)
        }
    }

    // MARK: - 2. 编辑菜单撤销/重做 (`Edit -> Undo / Redo`)

    @CommandsBuilder
    private var undoRedoMenuCommands: some Commands {
        CommandGroup(replacing: .undoRedo) {
            let textHistory = nativeTextUndo.snapshot
            let targetWindow = NSApp?.keyWindow
            let hasReviewSession = targetWindow.map {
                reviewUndo.hasActiveReviewSession(for: store, window: $0)
            } ?? false
            let isReviewContext = isReviewWorkspace
            let canUndoReview = targetWindow.map {
                reviewUndo.canUndoReview(for: store, window: $0)
            } ?? false
            let canUndo = textHistory.isEditingText
                ? textHistory.canUndo
                : (isReviewContext
                    ? hasReviewSession && canUndoReview
                    : canEditWorkspace && annotationSession.canUnifiedUndo(in: store))
            let canRedo = textHistory.isEditingText
                ? textHistory.canRedo
                : !isReviewContext && canEditWorkspace && annotationSession.canUnifiedRedo(in: store)
            let undoLabel = textHistory.isEditingText
                ? textHistory.undoTitle
                : (isReviewContext
                    ? "撤销上次评分"
                    : annotationSession.latestUnifiedUndoName(in: store).map { "撤销：\($0)" } ?? undoMenuTitle)
            let redoLabel = textHistory.isEditingText
                ? textHistory.redoTitle
                : (isReviewContext
                    ? "重做"
                    : annotationSession.latestUnifiedRedoName(in: store).map { "重做：\($0)" } ?? redoMenuTitle)

            Button(undoLabel) {
                if nativeTextUndo.performUndo() { return }
                guard !textHistory.isEditingText else { return }
                let window = NSApp?.keyWindow
                let ownsReview = window.map {
                    reviewUndo.hasActiveReviewSession(for: store, window: $0)
                } ?? false
                if isReviewWorkspace {
                    if ownsReview, let window {
                        _ = reviewUndo.performUndoReview(for: store, window: window)
                    }
                    return
                }
                guard !isReviewContext, canEditWorkspace else { return }
                annotationSession.unifiedUndo(in: store)
            }
            .keyboardShortcut("z", modifiers: [.command])
            .disabled(!canUndo)

            Button(redoLabel) {
                if nativeTextUndo.performRedo() { return }
                guard !textHistory.isEditingText, !isReviewContext,
                      !isReviewWorkspace, canEditWorkspace else { return }
                if let window = NSApp?.keyWindow,
                   reviewUndo.hasActiveReviewSession(for: store, window: window) {
                    return
                }
                annotationSession.unifiedRedo(in: store)
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!canRedo)
        }
    }

    // MARK: - 3. 视图菜单 (`View` — Merged into System `View` Menu via `CommandGroup(after: .toolbar)`, Zero Duplicate `视图` Menu!)

    @CommandsBuilder
    private var viewAndThemeMenuCommands: some Commands {
        CommandGroup(after: .toolbar) {
            Divider()

            Section("阅读和学习") {
                Toggle(MarginMN4Strings.Library.sidebarMindMap, isOn: mainLibraryBinding(for: .studySets))
                    .keyboardShortcut("2", modifiers: [.command])

                Toggle(MarginMN4Strings.Library.sidebarDocuments, isOn: mainLibraryBinding(for: .documents))
                    .keyboardShortcut("1", modifiers: [.command])

                Toggle("复习卡片组", isOn: mainLibraryBinding(for: .review))
                    .keyboardShortcut("3", modifiers: [.command])
            }

            Divider()

            Section("学习集工作区") {
                Toggle("脑图（文档+脑图分屏）", isOn: studyViewModeBinding(for: .splitDocAndMindMap))
                    .keyboardShortcut("1", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)

                Toggle("阅读（纯文档视图）", isOn: studyViewModeBinding(for: .docOnly))
                    .keyboardShortcut("2", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)

                Toggle("纯脑图视图", isOn: studyViewModeBinding(for: .mindMapOnly))
                    .keyboardShortcut("3", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)

                Toggle("文档 + 大纲", isOn: studyViewModeBinding(for: .splitDocAndOutline))
                    .keyboardShortcut("4", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)

                Toggle("大纲视图", isOn: studyViewModeBinding(for: .outlineOnly))
                    .keyboardShortcut("5", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)

                Toggle("复习（当前学习集卡片）", isOn: studyViewModeBinding(for: .reviewMode))
                    .keyboardShortcut("6", modifiers: [.control])
                    .disabled(!canActivateStudyWorkspace)
            }

            Button(store.secondaryReferenceDocumentID == nil ? "开启双文对照" : "关闭双文对照") {
                guard isStudyWorkspace else { return }
                if !mn4ToggleDocumentComparison(in: store) {
                    store.showToast("请先关联另一篇文档以开启双文对照")
                }
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(
                !isStudyWorkspace
                    || (store.activeDocument == nil && store.secondaryReferenceDocumentID == nil)
                    || store.isOmniSearchPresented
                    || store.isShortcutHUDPresented
                    || Self.isTextInputFirstResponder()
            )

            Menu("对照与分屏方向") {
                ForEach([SplitOrientation.leftMapRightDoc, .leftDocRightMap, .topDocBottomMap, .topMapBottomDoc], id: \.self) { orientation in
                    Toggle(
                        orientation.mn4ShortTitle,
                        isOn: splitOrientationBinding(for: orientation)
                    )
                }
            }
            .disabled(!isStudyWorkspace)

            Divider()

            if isStudyWorkspace && store.activeStudySet?.viewMode == .mindMapOnly {
                Button(MarginMN4Strings.MindMap.fitToScreen) {
                    store.triggerMindMapFitAll()
                    store.showToast("已缩放适应全图")
                }
                .keyboardShortcut("0", modifiers: [.command])
            } else {
                Toggle(
                    "目录 & 书签侧栏",
                    isOn: Binding(
                        get: { canUseReader && store.isLeftDrawerOpen },
                        set: { setReaderDrawer(opening: $0) }
                    )
                )
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(!canUseReader)
            }

            Menu("文档侧栏分栏") {
                ForEach(ReaderDrawerTab.allCases, id: \.self) { tab in
                    Toggle(
                        tab.displayTitle,
                        isOn: Binding(
                            get: { canUseReader && store.isLeftDrawerOpen && store.activeDrawerTab == tab },
                            set: { setReaderDrawer(opening: $0, tab: tab) }
                        )
                    )
                }
            }
            .disabled(!canUseReader)

            Toggle(
                MarginMN4Strings.StudyBar.cardInspector,
                isOn: Binding(
                    get: { isStudyWorkspace && store.isCardInspectorOpen },
                    set: { isPresented in
                        guard isStudyWorkspace else { return }
                        guard isPresented else {
                            store.isCardInspectorOpen = false
                            return
                        }
                        guard let target = store.nodes.first(where: { $0.id == store.editingNodeID })
                            ?? activeAnchorNode else { return }
                        store.editingNodeID = target.id
                        store.focusedNodeID = target.id
                        store.isCardInspectorOpen = true
                    }
                )
            )
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(
                !isStudyWorkspace || (
                    !store.isCardInspectorOpen
                        && store.nodes.first(where: { $0.id == store.editingNodeID }) == nil
                        && activeAnchorNode == nil
                )
            )

            Toggle(
                MarginMN4Strings.ExcerptBar.recallMaskOnDoc,
                isOn: Binding(
                    get: { store.recallMaskEnabled },
                    set: { enabled in
                        store.recallMaskEnabled = enabled
                        store.showToast(enabled ? "已开启荧光笔遮挡回忆模式" : "已关闭荧光笔遮挡回忆模式")
                    }
                )
            )
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(!canUseReader)

            Divider()

            Menu(MarginMN4Strings.Theme.sectionTitle) {
                ForEach(ThemePreset.canonicalPickerOrder, id: \.self) { preset in
                    let label = preset.canonicalShortTitle
                    Toggle(
                        label,
                        isOn: Binding(
                            get: { store.theme == preset },
                            set: { selected in
                                guard selected else { return }
                                store.theme = preset
                                store.showToast("界面模板：\(label)")
                            }
                        )
                    )
                }

                Divider()

                Toggle(
                    MarginMN4Strings.Theme.darkImageColorCorrection,
                    isOn: Binding(
                        get: { store.darkModePreserveImageColors },
                        set: { store.darkModePreserveImageColors = $0 }
                    )
                )
            }

            Button("切换界面模板（当前：\(store.theme.canonicalShortTitle)）") {
                store.cycleTheme()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])

            Divider()

            Button("放大") {
                adjustZoom(by: 0.15)
            }
            .keyboardShortcut("+", modifiers: [.command])
            .disabled(!canAdjustWorkspaceZoom)

            Button("缩小") {
                adjustZoom(by: -0.15)
            }
            .keyboardShortcut("-", modifiers: [.command])
            .disabled(!canAdjustWorkspaceZoom)

            Button("实际大小 (100%)") {
                resetZoom()
            }
            .keyboardShortcut("9", modifiers: [.command])
            .disabled(!canAdjustWorkspaceZoom)

            Menu("文档与脑图联动") {
                ForEach(StudyLinkMode.allCases, id: \.self) { mode in
                    Toggle(mode.displayTitle, isOn: Binding(
                        get: { store.studyLinkMode == mode },
                        set: { if $0 { store.studyLinkMode = mode } }
                    ))
                }
            }
            .disabled(!isStudyWorkspace)

            Menu("文档滚动与翻页") {
                ForEach(ReaderDisplayMode.allCases, id: \.self) { mode in
                    Toggle(
                        mode.displayTitle,
                        isOn: Binding(
                            get: { store.readerDisplayMode == mode },
                            set: { selected in
                                guard selected else { return }
                                store.readerDisplayMode = mode
                            }
                        )
                    )
                }
            }
            .disabled(!canUseReader)

            Divider()

            Toggle("显示阅读进度条", isOn: $store.readerShowsProgress)
                .disabled(!canUseReader)

            Toggle("沉浸阅读", isOn: $store.isReaderImmersive)
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!canUseReader)

            Toggle("显示摘录与手写标注", isOn: $store.readerShowsAnnotations)
                .disabled(!canUseReader)

            Toggle("研究侧栏", isOn: $store.isResearchDrawerOpen)
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!canUseReader && !isStudyWorkspace)

            Divider()

            Button("后退到上一阅读位置") {
                store.navigateReadingBack()
            }
            .keyboardShortcut("[", modifiers: [.command])
            .disabled(!canUseReader || !store.canNavigateReadingBack)

            Button("前进到下一阅读位置") {
                store.navigateReadingForward()
            }
            .keyboardShortcut("]", modifiers: [.command])
            .disabled(!canUseReader || !store.canNavigateReadingForward)
        }
    }

    // MARK: - 4. 脑图与摘录菜单 (`MindMap & Excerpt`)

    @CommandsBuilder
    private var mindMapAndExcerptMenuCommands: some Commands {
        CommandMenu("脑图与摘录") {
            Section("学习集脑图") {
                Button("新建同级主题") { performStudyMindMapAction("sibling") }
                Button("新建子主题") { performStudyMindMapAction("child") }
                Button("将分支复制到新工作表") { performStudyMindMapAction("new-sheet-branch") }
                Button("创建边界") { performStudyMindMapAction("boundary") }
                Button("聚焦 / 恢复分支") { performStudyMindMapAction("focus") }
                Button("展开 / 折叠主题") { performStudyMindMapAction("collapse") }
                Button("导出 Xmind 脑图…") { performStudyMindMapAction("export") }
            }
            .disabled(!canUseStudyMindMap)

            Divider()

            Button(store.isDocumentReaderVisible ? "高亮选中文本" : "一键摘录并加入脑图") {
                guard canUseReader else { return }
                ReaderAnnotationShortcutHotkeysView.performQuickExcerpt(store: store, session: annotationSession)
            }
            .keyboardShortcut("e", modifiers: [.command])
            .disabled(!canUseReader || Self.isTextInputFirstResponder())

            Button("框选离线 Vision OCR") {
                guard canUseReader else { return }
                ReaderAnnotationShortcutHotkeysView.performVisionOCR(store: store, session: annotationSession)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!canUseReader || Self.isTextInputFirstResponder())

            Button(store.isDocumentReaderVisible ? "划重点" : "划重点 / 设为填空遮罩") {
                guard canUseReader else { return }
                if store.isDocumentReaderVisible {
                    ReaderAnnotationShortcutHotkeysView.performQuickExcerpt(store: store, session: annotationSession)
                } else {
                    ReaderAnnotationShortcutHotkeysView.performQuickCloze(store: store, session: annotationSession)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!canUseReader || Self.isTextInputFirstResponder())

            Divider()

            Menu("摘录与手写工具") {
                ForEach(ReaderToolMode.allCases, id: \.self) { tool in
                    Toggle(
                        tool.displayTitle,
                        isOn: Binding(
                            get: { canUseReader && store.readerToolMode == tool },
                            set: { selected in
                                guard selected, canUseReader else { return }
                                store.readerToolMode = tool
                                if tool != .selectText {
                                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                                }
                            }
                        )
                    )
                }
            }
            .disabled(!canUseReader)

            Menu("高亮颜色（16 色）") {
                ForEach(MarginTokens.highlightPalette) { swatch in
                    Toggle(
                        "颜色 \(swatch.index + 1) · \(swatch.name)",
                        isOn: Binding(
                            get: { store.activeColorIndex == swatch.index },
                            set: { selected in
                                guard selected else { return }
                                store.activeColorIndex = swatch.index
                            }
                        )
                    )
                }
            }
            .disabled(!canEditWorkspace)

            if isStudyWorkspace, let activeSS = store.activeStudySet {
                Divider()

                Toggle(
                    "自动添加到脑图",
                    isOn: Binding(
                        get: { activeSS.autoAddToMindMap },
                        set: { enabled in
                            store.updateActiveStudySet { $0.autoAddToMindMap = enabled }
                        }
                    )
                )

                Toggle(
                    "框选自动离线 Vision OCR",
                    isOn: Binding(
                        get: { activeSS.autoOCR },
                        set: { enabled in
                            store.updateActiveStudySet { $0.autoOCR = enabled }
                        }
                    )
                )
            }
        }
    }

    // MARK: - 5. 复习与搜索菜单 (`Review & Search`)

    @CommandsBuilder
    private var reviewAndSearchMenuCommands: some Commands {
        CommandMenu("复习与搜索") {
            Button(MarginMN4Strings.MindMap.addToReview + "（同步当前学习集卡片）") {
                generateFlashcardsFromCurrentStudySetAction()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(resolvedTargetStudySet == nil)

            Divider()

            Section("记忆间隔算法") {
                ForEach(ReviewAlgorithm.allCases, id: \.self) { algorithm in
                    Toggle(
                        algorithm.displayTitle,
                        isOn: Binding(
                            get: { store.reviewAlgorithm == algorithm },
                            set: { selected in
                                guard selected else { return }
                                applyReviewAlgorithm(algorithm)
                            }
                        )
                    )
                }
            }

            Divider()

            Button("搜索全文、OCR 与卡片批注…") {
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = true
            }
            .keyboardShortcut("k", modifiers: [.command])

            Button("高级联合搜索…") {
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = true
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])

            Divider()

            Toggle(
                "快捷键指南",
                isOn: Binding(
                    get: { store.isShortcutHUDPresented },
                    set: { presented in
                        if presented {
                            store.isOmniSearchPresented = false
                        }
                        store.isShortcutHUDPresented = presented
                    }
                )
            )
            .keyboardShortcut("/", modifiers: [.command])
        }
    }

    // MARK: - Computed Helpers & State Bindings

    private static func isTextInputFirstResponder() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        // EPUB and Markdown readers use selectable, non-editable text views.
        // Their selections must keep highlight/OCR commands available.
        if let textView = responder as? NSTextView { return textView.isEditable }
        if let textField = responder as? NSTextField { return textField.isEditable }
        return NSStringFromClass(type(of: responder)).contains("FieldEditor")
    }

    private var undoMenuTitle: String {
        if let action = undoManager.latestUndoActionName(in: store) {
            return "撤销：\(action)"
        }
        return "撤销"
    }

    private var redoMenuTitle: String {
        if let action = undoManager.latestRedoActionName(in: store) {
            return "重做：\(action)"
        }
        return "重做"
    }

    /// A loaded study context is data, not evidence of the currently mounted UI.
    /// Review uses that data too; all menu ownership follows the explicit route.
    private var isStudyWorkspace: Bool {
        if case .studySet = store.activeRoute { return true }
        return false
    }

    private var isReviewWorkspace: Bool {
        if case .reviewDeck = store.activeRoute { return true }
        return false
    }

    private var canUseReader: Bool {
        guard store.activeDocument != nil else { return false }
        return store.isDocumentReaderVisible || isStudyWorkspace
    }

    private var canEditWorkspace: Bool {
        canUseReader || isStudyWorkspace
    }

    private var zoomTargetsMindMap: Bool {
        guard isStudyWorkspace, let mode = store.activeStudySet?.viewMode else { return false }
        return mode == .mindMapOnly || (mode == .splitDocAndMindMap && store.activeDocument == nil)
    }

    private var canAdjustWorkspaceZoom: Bool {
        zoomTargetsMindMap || (canUseReader && (!isStudyWorkspace || store.activeStudySet?.viewMode != .outlineOnly))
    }

    private var resolvedTargetStudySet: StudySet? {
        switch store.activeRoute {
        case .studySet(let studySetID), .reviewDeck(let studySetID):
            if let active = store.activeStudySet,
               active.id == studySetID, !active.isTrashed {
                return active
            }
            return store.studySets.first { $0.id == studySetID && !$0.isTrashed }
        case .library(let section):
            guard !store.showingTrash, section == .studySets || section == .review else { return nil }
            return store.studySets.first {
                !$0.isTrashed && store.selectedStudySetIDs.contains($0.id)
            }
        case .documentReader:
            return nil
        }
    }

    private var canActivateStudyWorkspace: Bool {
        resolvedTargetStudySet != nil
    }

    private func setReaderDrawer(opening: Bool, tab: ReaderDrawerTab? = nil) {
        guard canUseReader else { return }
        if let tab { store.activeDrawerTab = tab }
        store.isLeftDrawerOpen = opening
        guard opening, isStudyWorkspace, let mode = store.activeStudySet?.viewMode else { return }
        switch mode {
        case .outlineOnly:
            store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
        case .mindMapOnly, .reviewMode:
            store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        case .splitDocAndMindMap, .docOnly, .splitDocAndOutline:
            break
        }
    }

    private var activeAnchorNode: MindMapNode? {
        guard isStudyWorkspace else { return nil }
        if let focusedID = store.focusedNodeID,
           let node = store.nodes.first(where: { $0.id == focusedID }) {
            return node
        }
        if let firstSelectedID = store.selectedNodeIDs.first,
           let node = store.nodes.first(where: { $0.id == firstSelectedID }) {
            return node
        }
        return store.visibleMindMapNodes.first(where: { $0.parentID == nil }) ?? store.visibleMindMapNodes.first
    }

    private func mainLibraryBinding(for mode: WorkspaceMode) -> Binding<Bool> {
        Binding(
            get: { store.activeRoute == .library(section: mode) && !store.showingTrash },
            set: { _ in
                store.showingTrash = false
                store.openLibrary(section: mode)
            }
        )
    }

    private func studyViewModeBinding(for mode: StudyViewMode) -> Binding<Bool> {
        Binding(
            get: {
                mode == .reviewMode
                    ? isReviewWorkspace
                    : isStudyWorkspace && store.activeStudySet?.viewMode == mode
            },
            set: { selected in
                guard selected, let target = resolvedTargetStudySet else { return }
                if mode == .reviewMode {
                    if !store.allFlashcards.contains(where: { $0.studySetID == target.id }) {
                        do {
                            _ = try ReviewEngineServices.generateFlashcards(
                                studySetID: target.id,
                                deckName: target.title,
                                database: store.database
                            )
                            store.reloadAll()
                        } catch {
                            store.showToast("生成复习卡片失败：\(error.localizedDescription)")
                            return
                        }
                    }
                    store.openReviewDeck(deckID: target.id)
                    return
                }
                if !isStudyWorkspace || store.activeStudySet?.id != target.id {
                    store.openStudySet(target)
                }
                guard isStudyWorkspace, store.activeStudySet?.id == target.id else { return }
                store.updateActiveStudySet { $0.viewMode = mode }
                store.showToast("视图：\(mode.displayTitle)")
            }
        )
    }

    private func splitOrientationBinding(for orientation: SplitOrientation) -> Binding<Bool> {
        Binding(
            get: { isStudyWorkspace && store.activeStudySet?.splitOrientation == orientation },
            set: { selected in
                guard selected, isStudyWorkspace else { return }
                store.updateActiveStudySet { studySet in
                    studySet.splitOrientation = orientation
                    switch studySet.viewMode {
                    case .outlineOnly:
                        studySet.viewMode = .splitDocAndOutline
                    case .docOnly, .mindMapOnly, .reviewMode:
                        studySet.viewMode = .splitDocAndMindMap
                    case .splitDocAndMindMap, .splitDocAndOutline:
                        break
                    }
                }
                store.showToast("分屏：\(orientation.mn4ShortTitle)")
            }
        )
    }

    // MARK: - File Actions

    private func createNewStudySetAction() {
        let nonTrashedCount = store.studySets.filter { !$0.isTrashed }.count
        let seedDocIDs: [String]
        if let activeDoc = store.activeDocument {
            seedDocIDs = [activeDoc.id]
        } else if !store.selectedDocumentIDs.isEmpty {
            seedDocIDs = Array(store.selectedDocumentIDs)
        } else {
            seedDocIDs = []
        }

        let defaultTitle: String
        if seedDocIDs.count == 1,
           let firstDoc = store.documents.first(where: { $0.id == seedDocIDs[0] }) {
            defaultTitle = "\(firstDoc.title)"
        } else {
            defaultTitle = "未命名学习集 \(nonTrashedCount + 1)"
        }

        let created = store.createStudySet(
            title: defaultTitle,
            documentIDs: seedDocIDs,
            folderID: store.selectedFolderID,
            openImmediately: true
        )
        store.showToast("已新建学习集：\(created.title)")
    }

    private func createNewCategoryFolderAction() {
        guard store.isLibraryVisible else { return }
        let nextIndex = store.folders.count + 1
        let folder = store.createFolder(
            name: "新建文件夹 \(nextIndex)",
            parentID: store.selectedFolderID
        )
        store.selectedFolderID = folder.id
        store.showingTrash = false
        store.showToast("已新建文件夹：\(folder.name)")
    }

    private func presentImportDocumentsPanel() {
        LibraryImportExportCoordinator.presentImportPanel(
            store: store,
            intoFolderID: store.selectedFolderID,
            attachToStudySetID: isStudyWorkspace ? store.activeStudySet?.id : nil
        )
    }

    private func presentImportPackagePanel() {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        let panel = NSOpenPanel()
        panel.title = "导入学习集 (.marginnotes / .marginpkg)"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = LibraryImportExportCoordinator.allowedPackageContentTypes

        guard panel.runModal() == .OK, let url = panel.url else { return }
        importStudySetPackage(from: url)
    }

    private func importStudySetPackage(from url: URL) {
        if let imported = LibraryImportExportCoordinator.importNotebookPackage(from: url, intoFolderID: store.selectedFolderID, store: store) {
            store.reloadAll()
            imported.open(in: store)
            store.showToast("已导入：\(imported.title)")
        }
    }

    private func presentExportStudySetPanel(format: ExportFormatKind) {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        guard let studySet = resolvedTargetStudySet else {
            store.showToast("请先打开或选择一个学习集")
            return
        }

        let ext = Self.fileExtension(for: format)
        let sanitizedTitle = studySet.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")

        let savePanel = NSSavePanel()
        savePanel.title = "导出学习集 — \(Self.formatDisplayName(for: format))"
        savePanel.prompt = "导出"
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = "\(sanitizedTitle).\(ext)"

        guard savePanel.runModal() == .OK, let destinationURL = savePanel.url else { return }

        let reqOptions = ExportRequestOptions(
            documentID: store.activeDocument?.id,
            themePreset: store.theme,
            pdfOptions: AnnotatedPDFExportOptions(
                includeMarginColumn: true,
                themePreset: store.theme
            ),
            imageOptions: MindMapImageExportOptions(
                themePreset: store.theme,
                scaleFactor: 2.0
            )
        )

        do {
            do {
                let report = try ExportCoordinator.exportWithReport(
                    format: format,
                    studySetID: studySet.id,
                    destinationURL: destinationURL,
                    database: store.database,
                    options: reqOptions
                )
                store.showToast(report.detailMessage.isEmpty ? "已导出：\(URL(fileURLWithPath: report.outputPath).lastPathComponent)" : report.detailMessage)
            } catch ExportCoordinatorError.noPDFDocumentForAnnotatedExport {
                let nodes = store.database.listNodes(studySetID: studySet.id)
                try StudyWorkspaceRootView.writeSummaryPDF(studySet: studySet, nodes: nodes, to: destinationURL)
                store.showToast("已导出摘要 PDF：\(destinationURL.lastPathComponent)")
            } catch {
                if let customExporter = ReviewEngineBridgeRegistry.shared.customExportHandler {
                    let outputURL = try customExporter(format, studySet.id, destinationURL, store.database)
                    store.showToast("已导出：\(outputURL.lastPathComponent)")
                } else {
                    throw error
                }
            }
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    private static func fileExtension(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "md"
        case .anki: return "apkg"
        case .opml: return "opml"
        case .annotatedPDF: return "pdf"
        case .png: return "png"
        case .svg: return "svg"
        case .marginPkg: return "marginpkg"
        }
    }

    private static func formatDisplayName(for format: ExportFormatKind) -> String {
        switch format {
        case .markdown: return "Markdown 结构化笔记 (.md)"
        case .anki: return "Anki 记忆卡包 (.apkg)"
        case .opml: return "OPML 大纲 (.opml)"
        case .annotatedPDF: return "带批注 PDF (.pdf)"
        case .png: return "高清脑图长图 (.png)"
        case .svg: return "矢量脑图 (.svg)"
        case .marginPkg: return "无损学习集备份 (.marginpkg)"
        }
    }

    // MARK: - Zoom Actions

    private func adjustZoom(by delta: Double) {
        guard canAdjustWorkspaceZoom else { return }
        if zoomTargetsMindMap {
            store.mindMapZoomScale = min(4.0, max(0.15, (store.mindMapZoomScale + delta).rounded(toPlaces: 2)))
            store.showToast("脑图比例：\(Int(round(store.mindMapZoomScale * 100)))%")
        } else if canUseReader {
            store.readerZoomScale = min(4.0, max(0.40, (store.readerZoomScale + delta).rounded(toPlaces: 2)))
            store.showToast("文档比例：\(Int(round(store.readerZoomScale * 100)))%")
        }
    }

    private func resetZoom() {
        guard canAdjustWorkspaceZoom else { return }
        if store.isDocumentReaderVisible {
            store.readerZoomScale = 1.0
        } else if zoomTargetsMindMap {
            store.mindMapZoomScale = 1.0
        } else if store.activeStudySet?.viewMode == .docOnly {
            store.readerZoomScale = 1.0
        } else {
            store.readerZoomScale = 1.0
            store.mindMapZoomScale = 1.0
        }
        store.showToast("已恢复 100% 比例")
    }

    private var canUseStudyMindMap: Bool {
        guard isStudyWorkspace, let mode = store.activeStudySet?.viewMode else { return false }
        return mode != .docOnly && mode != .reviewMode
    }

    private func performStudyMindMapAction(_ action: String) {
        guard canUseStudyMindMap else { return }
        NotificationCenter.default.post(name: .xmindAction, object: action)
    }

    // MARK: - Review & Search Actions

    private func generateFlashcardsFromCurrentStudySetAction() {
        guard let studySet = resolvedTargetStudySet else {
            store.showToast("请先打开或选择一个学习集")
            return
        }
        do {
            let generated = try ReviewEngineServices.generateFlashcards(
                studySetID: studySet.id,
                deckName: studySet.title,
                database: store.database
            )
            store.reloadAll()
            if generated.isEmpty {
                let existingCount = store.database.listFlashcards(studySetID: studySet.id).count
                store.showToast("当前卡片组已包含全部 \(existingCount) 张复习卡")
            } else {
                store.showToast("已添加 \(generated.count) 张卡片到复习")
            }
        } catch {
            store.showToast("添加复习卡片失败：\(error.localizedDescription)")
        }
    }

    private func applyReviewAlgorithm(_ algorithm: ReviewAlgorithm) {
        store.reviewAlgorithm = algorithm
        store.database.setSetting(algorithm.rawValue, forKey: "review_algorithm")
        store.showToast("记忆算法：\(algorithm.displayTitle)")
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let divisor = pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
}
