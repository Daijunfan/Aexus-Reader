import SwiftUI
import AppKit
import Combine
import AexusCore
import ReaderEngine
import MindMapEngine
import ReviewEngine

// MARK: - Shared Workspace Actions

/// Review keeps a study context for its cards; only the study route owns these controls.
@MainActor
private func readerToolbarStudySet(in store: AexusWorkspaceStore) -> StudySet? {
    guard case .studySet(let studySetID) = store.activeRoute,
          let studySet = store.activeStudySet,
          studySet.id == studySetID,
          !studySet.isTrashed else { return nil }
    return studySet
}

/// Finish card generation before opening the independent review route.
/// Entering review must preserve the study set's document/map/outline layout.
@MainActor
@discardableResult
func readerBeginReview(in store: AexusWorkspaceStore) -> Bool {
    guard let studySetID = readerToolbarStudySet(in: store)?.id else {
        store.showToast("请先打开学习集")
        return false
    }
    guard let currentStudySet = store.database.getStudySet(id: studySetID),
          !currentStudySet.isTrashed else {
        store.reloadAll()
        store.showToast("当前学习集已不可用")
        return false
    }

    do {
        if store.database.listFlashcards(studySetID: studySetID).isEmpty {
            _ = try ReviewEngineServices.generateFlashcards(
                studySetID: studySetID,
                database: store.database
            )
        }
        guard readerToolbarStudySet(in: store)?.id == studySetID,
              let studySet = store.database.getStudySet(id: studySetID),
              !studySet.isTrashed else {
            store.reloadAll()
            store.showToast("学习集已更新，请重新进入复习")
            return false
        }
        store.openReviewDeck(deckID: studySetID)
        guard store.activeRoute == .reviewDeck(deckID: studySetID) else {
            store.showToast("学习集已更新，请重新进入复习")
            return false
        }
        return true
    } catch {
        // Generation can have persisted cards before a later operation fails.
        store.reloadAll()
        store.showToast("无法进入复习：\(error.localizedDescription)")
        return false
    }
}

@MainActor
func readerApplySplitOrientation(
    _ orientation: SplitOrientation,
    defaultRatio: Double? = nil,
    in store: AexusWorkspaceStore
) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    let resolvedRatio: Double
    switch orientation {
    case .leftMapRightDoc: resolvedRatio = defaultRatio ?? 0.54
    case .leftDocRightMap: resolvedRatio = defaultRatio ?? 0.46
    case .topDocBottomMap, .topMapBottomDoc: resolvedRatio = defaultRatio ?? 0.50
    }
    store.updateActiveStudySet { studySet in
        if studySet.splitOrientation != orientation {
            studySet.splitOrientation = orientation
            studySet.splitRatio = resolvedRatio
        }
        switch studySet.viewMode {
        case .outlineOnly:
            studySet.viewMode = .splitDocAndOutline
        case .docOnly, .mindMapOnly, .reviewMode:
            studySet.viewMode = .splitDocAndMindMap
        case .splitDocAndMindMap, .splitDocAndOutline:
            break
        }
    }
}

/// Visibility changes keep the previously chosen synthesis surface.
@MainActor
func readerToggleStudyDocumentPane(in store: AexusWorkspaceStore, prefersOutline: Bool) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
        store.updateActiveStudySet { studySet in
            switch studySet.viewMode {
            case .splitDocAndMindMap: studySet.viewMode = .mindMapOnly
            case .splitDocAndOutline: studySet.viewMode = .outlineOnly
            case .mindMapOnly: studySet.viewMode = .splitDocAndMindMap
            case .outlineOnly: studySet.viewMode = .splitDocAndOutline
            case .docOnly: studySet.viewMode = prefersOutline ? .outlineOnly : .mindMapOnly
            case .reviewMode: studySet.viewMode = .docOnly
            }
        }
    }
}

@MainActor
func readerToggleStudySynthesisPane(in store: AexusWorkspaceStore, prefersOutline: Bool) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
        store.updateActiveStudySet { studySet in
            switch studySet.viewMode {
            case .splitDocAndMindMap, .splitDocAndOutline, .mindMapOnly, .outlineOnly:
                studySet.viewMode = .docOnly
            case .docOnly:
                studySet.viewMode = prefersOutline ? .splitDocAndOutline : .splitDocAndMindMap
            case .reviewMode:
                studySet.viewMode = prefersOutline ? .outlineOnly : .mindMapOnly
            }
        }
    }
}

@MainActor
func readerToggleStudyNavigator(in store: AexusWorkspaceStore) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    let opening = store.isReaderImmersive || !store.isStudyNavigatorOpen
    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
        if opening { store.isReaderImmersive = false }
        store.isStudyNavigatorOpen = opening
    }
}

@MainActor
func readerToggleStudyPageFinder(in store: AexusWorkspaceStore) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    let opening = store.isReaderImmersive || !store.isLeftDrawerOpen
    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
        if opening {
            store.isReaderImmersive = false
            readerRevealDocumentPane(in: store)
        }
        store.isLeftDrawerOpen = opening
    }
}

@MainActor
func readerToggleStudyResearchDrawer(in store: AexusWorkspaceStore) {
    guard readerToolbarStudySet(in: store) != nil else { return }
    let opening = store.isReaderImmersive || !store.isResearchDrawerOpen
    withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
        if opening { store.isReaderImmersive = false }
        store.isResearchDrawerOpen = opening
    }
}

// MARK: - Native Text History Shared by Toolbar and Main Menu

@MainActor
public final class ReaderNativeTextUndoContext: ObservableObject {
    public static let shared = ReaderNativeTextUndoContext()

    public struct Snapshot: Equatable, Sendable {
        public let isEditingText: Bool
        public let canUndo: Bool
        public let canRedo: Bool
        public let undoTitle: String
        public let redoTitle: String
    }

    @Published public private(set) var snapshot = Snapshot(
        isEditingText: false, canUndo: false, canRedo: false,
        undoTitle: "撤销", redoTitle: "重做"
    )

    private struct FocusIdentity: Equatable {
        let window: ObjectIdentifier?
        let responder: ObjectIdentifier?
        let manager: ObjectIdentifier?
    }

    // One observer set lives with this process-wide shared context.
    private var observerTokens: [NSObjectProtocol] = []
    private var lastFocusIdentity: FocusIdentity?
    private var isRefreshQueued = false

    private init() {
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSText.didChangeNotification,
            NSControl.textDidBeginEditingNotification,
            NSControl.textDidEndEditingNotification,
            NSControl.textDidChangeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange
        ]
        for name in names { observe(name) }
        observe(NSApplication.didUpdateNotification, focusOnly: true)
        refresh()
    }

    /// True means text editing consumed the request, including empty history.
    @discardableResult
    public func performUndo() -> Bool { perform(isRedo: false) }

    /// True means text editing consumed the request, including empty history.
    @discardableResult
    public func performRedo() -> Bool { perform(isRedo: true) }

    private func observe(_ name: Notification.Name, focusOnly: Bool = false) {
        let token = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if focusOnly, self.currentFocusIdentity() == self.lastFocusIdentity {
                    return
                }
                self.requestRefresh()
            }
        }
        observerTokens.append(token)
    }

    private func requestRefresh() {
        guard !isRefreshQueued else { return }
        isRefreshQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isRefreshQueued = false
            self.refresh()
        }
    }

    private static func editableTextView() -> NSTextView? {
        guard let editor = NSApp?.keyWindow?.firstResponder as? NSTextView,
              editor.isEditable,
              editor.accessibilityIdentifier() != "livecode.editor" else { return nil }
        return editor
    }

    private func currentFocusIdentity() -> FocusIdentity {
        let window = NSApp?.keyWindow
        let responder = window?.firstResponder
        let manager = Self.editableTextView()?.undoManager
        return FocusIdentity(
            window: window.map { ObjectIdentifier($0) },
            responder: responder.map { ObjectIdentifier($0) },
            manager: manager.map { ObjectIdentifier($0) }
        )
    }

    private func refresh() {
        let identity = currentFocusIdentity()
        let focusChanged = identity != lastFocusIdentity
        lastFocusIdentity = identity
        let next: Snapshot
        if let editor = Self.editableTextView() {
            let manager = editor.undoManager
            let permitsHistory = editor.allowsUndo && !editor.hasMarkedText()
            next = Snapshot(
                isEditingText: true,
                canUndo: permitsHistory && manager?.canUndo == true,
                canRedo: permitsHistory && manager?.canRedo == true,
                undoTitle: manager?.undoMenuItemTitle ?? "撤销",
                redoTitle: manager?.redoMenuItemTitle ?? "重做"
            )
        } else {
            next = Snapshot(
                isEditingText: false, canUndo: false, canRedo: false,
                undoTitle: "撤销", redoTitle: "重做"
            )
        }
        if next != snapshot {
            snapshot = next
        } else if focusChanged {
            objectWillChange.send()
        }
    }

    private func perform(isRedo: Bool) -> Bool {
        defer { requestRefresh() }
        guard let editor = Self.editableTextView() else { return false }
        guard editor.allowsUndo, !editor.hasMarkedText(),
              let manager = editor.undoManager else { return true }
        let canPerform = isRedo ? manager.canRedo : manager.canUndo
        guard canPerform else { return true }
        guard Self.editableTextView() === editor else { return true }
        _ = NSApp?.sendAction(
            NSSelectorFromString(isRedo ? "redo:" : "undo:"),
            to: nil,
            from: nil
        )
        return true
    }
}

// MARK: - Native Window Drag Background for the Common Toolbar

private struct ReaderToolbarWindowDragBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = DraggableBarNSView()
        view.identifier = NSUserInterfaceItemIdentifier("study.topToolbar")
        view.setAccessibilityIdentifier("study.topToolbar")
        view.setAccessibilityElement(true)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DraggableBarNSView: NSView {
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

// MARK: - Compact Study Toolbar, Derived from the Aexus Reader macOS Common Tool Row

public struct StudyTopToolbarView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @ObservedObject private var undoManager: AexusUndoManager = .shared
    @ObservedObject private var annotationSession: ReaderAnnotationSessionController = .shared
    @ObservedObject private var nativeTextUndo = ReaderNativeTextUndoContext.shared
    @ObservedObject private var xmindHistory = StudyMindMapHistoryBridge.shared
    @Environment(\.readerWindowIsFullScreen) private var isWindowFullScreen

    @Binding public var isThemePopoverPresented: Bool
    @Binding public var isPageJumpPresented: Bool
    private var isCollapsedToPill: Binding<Bool>?
    public let onExportFormat: (ExportFormatKind) -> Void
    public let onImportMarginPkg: () -> Void
    private let onToggleDocumentPane: (() -> Void)?
    private let onToggleSynthesisPane: (() -> Void)?

    @State private var isStudySetPopoverPresented: Bool = false
    @State private var isSplitPopoverPresented: Bool = false
    @State private var isInlineRenaming: Bool = false
    @State private var draftTitle: String = ""
    @State private var renamingStudySetID: String? = nil
    @State private var isManageDocumentsPopoverPresented: Bool = false
    @Binding private var lastNonReviewViewMode: StudyViewMode
    @FocusState private var isRenameFieldFocused: Bool

    private static let toolbarButtonCornerRadius: CGFloat = 6.0
    private static let toolbarButtonWidth: CGFloat = 30.0
    private static let toolbarButtonHeight: CGFloat = 28.0
    private static let toolbarIconSize: CGFloat = 18.5
    private static let toolbarIconLineWidth: CGFloat = 1.50
    private static let primaryReaderTools: [ReaderToolMode] = [
        .hand, .selectText, .rectExcerpt, .lassoExcerpt, .extendNote, .pen, .highlighter, .eraser, .ocrBox
    ]

    public init(
        store: AexusWorkspaceStore,
        isThemePopoverPresented: Binding<Bool>,
        isPageJumpPresented: Binding<Bool>,
        isCollapsedToPill: Binding<Bool>? = nil,
        lastNonReviewViewMode: Binding<StudyViewMode>,
        onToggleDocumentPane: (() -> Void)? = nil,
        onToggleSynthesisPane: (() -> Void)? = nil,
        onExportFormat: @escaping (ExportFormatKind) -> Void,
        onImportMarginPkg: @escaping () -> Void
    ) {
        self.store = store
        self._isThemePopoverPresented = isThemePopoverPresented
        self._isPageJumpPresented = isPageJumpPresented
        self.isCollapsedToPill = isCollapsedToPill
        self._lastNonReviewViewMode = lastNonReviewViewMode
        self.onToggleDocumentPane = onToggleDocumentPane
        self.onToggleSynthesisPane = onToggleSynthesisPane
        self.onExportFormat = onExportFormat
        self.onImportMarginPkg = onImportMarginPkg
    }

    private var isStudyWorkspaceActive: Bool {
        readerToolbarStudySet(in: store) != nil
    }

    private var activeViewMode: StudyViewMode {
        readerToolbarStudySet(in: store)?.viewMode ?? .splitDocAndMindMap
    }

    private var isDocumentVisible: Bool {
        switch activeViewMode {
        case .docOnly, .splitDocAndMindMap, .splitDocAndOutline: return true
        case .mindMapOnly, .outlineOnly, .reviewMode: return false
        }
    }

    private var isMindMapVisible: Bool {
        switch activeViewMode {
        case .mindMapOnly, .outlineOnly, .splitDocAndMindMap, .splitDocAndOutline: return true
        case .docOnly, .reviewMode: return false
        }
    }

    private var dueCardCount: Int {
        let now = Date()
        return store.studySetFlashcards.filter { $0.dueAt <= now }.count
    }

    private var isOutlineActive: Bool {
        activeViewMode == .splitDocAndOutline || activeViewMode == .outlineOnly
    }

    private var isPenToolboxActive: Bool {
        store.readerToolMode != .selectText || annotationSession.isPenBoxPinnedVisible
    }

    /// Dedicated 32pt native traffic-light titlebar rail (matches macOS NSTitlebarContainerView) above the 32pt Study Row 1 toolbar.
    private static let titlebarRailHeight: CGFloat = 32.0
    private var toolbarContentHeight: CGFloat { AexusTokens.topToolbarHeight }
    private var totalTopHeaderHeight: CGFloat {
        (isWindowFullScreen ? 0 : Self.titlebarRailHeight) + toolbarContentHeight
    }

    public var body: some View {
        let palette = store.palette

        VStack(spacing: 0) {
            if !isWindowFullScreen {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.titlebarRailHeight)
                    .background { ReaderToolbarWindowDragBackground() }
            }

            HStack(spacing: AexusTokens.Spacing.sm) {
                leftStudySetCluster(palette: palette)
                    .layoutPriority(1)
                Spacer(minLength: AexusTokens.Spacing.sm)
                ViewThatFits(in: .horizontal) {
                    rightToolIconClusterFull(palette: palette).fixedSize()
                    rightToolIconClusterMedium(palette: palette).fixedSize()
                    rightToolIconClusterCompact(palette: palette).fixedSize()
                }
            }
            .padding(.leading, AexusTokens.Spacing.lg)
            .padding(.trailing, AexusTokens.Spacing.lg)
            .frame(maxWidth: .infinity)
            .frame(height: toolbarContentHeight)
        }
        .frame(maxWidth: .infinity)
        .frame(height: totalTopHeaderHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            palette.toolbarBackground.color
        }
        .overlay(alignment: .bottom) {
            WorkspaceHairline(.horizontal, palette: palette)
                .allowsHitTesting(false)
        }
        .popover(isPresented: $isThemePopoverPresented, arrowEdge: .bottom) {
            ThemeAppearancePopoverView(store: store)
        }
        .popover(isPresented: $isSplitPopoverPresented, arrowEdge: .bottom) {
            WorkspaceSplitLayoutPopoverView(store: store, isPresented: $isSplitPopoverPresented)
        }
        .popover(isPresented: $isPageJumpPresented, arrowEdge: .bottom) {
            WorkspacePageJumpPopover(store: store, isPresented: $isPageJumpPresented)
        }
        .popover(isPresented: $isManageDocumentsPopoverPresented, arrowEdge: .bottom) {
            AttachStudyDocumentPopover(store: store, isPresented: $isManageDocumentsPopoverPresented)
        }
        .onAppear {
            if activeViewMode != .reviewMode, lastNonReviewViewMode != activeViewMode {
                lastNonReviewViewMode = activeViewMode
            }
        }
        .onChange(of: activeViewMode) { _, mode in
            if mode != .reviewMode { lastNonReviewViewMode = mode }
        }
        .onReceive(
            store.$activeStudySet
                .removeDuplicates(by: { $0?.id == $1?.id })
                .dropFirst()
        ) { study in
            dismissStudyPresentations()
            let mode = study?.viewMode ?? .splitDocAndMindMap
            lastNonReviewViewMode = mode == .reviewMode ? .splitDocAndMindMap : mode
        }
        .onChange(of: store.activeRoute) { _, _ in
            dismissStudyPresentations()
        }
        .onDisappear { dismissStudyPresentations() }
        .disabled(!isStudyWorkspaceActive)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.topToolbar")
    }

    // MARK: - Leading Navigation, Visible Panes and Primary Tools

    private func leftStudySetCluster(palette: AexusThemePalette) -> some View {
        HStack(spacing: 2) {
            Button {
                readerToggleStudyNavigator(in: store)
            } label: {
                ReaderIcon(.sidebarToggleWithMenu, size: Self.toolbarIconSize)
                    .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                isSelected: store.isStudyNavigatorOpen, palette: palette,
                cornerRadius: Self.toolbarButtonCornerRadius, horizontalPadding: 0,
                height: Self.toolbarButtonHeight
            ))
            .fixedSize()
            .accessibilityLabel("学习集导航侧栏")
            .accessibilityIdentifier("study.topbar.sidebarToggle")
            .readerLiveTestableControl(id: "study.topbar.sidebarToggle", label: "学习集导航侧栏") {
                readerToggleStudyNavigator(in: store)
            }
            .help("学习集、文档与脑图导航")
            .contextMenu {
                Button("书页查找：目录 / 缩略图 / 书签 / 标注 / 卡片 (⌘0)") {
                    readerToggleStudyPageFinder(in: store)
                }
                .disabled(store.activeDocument == nil)
            }

            Button(action: returnToLibrary) {
                Image(systemName: "house")
                    .font(.system(size: 14.5, weight: .regular))
                    .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                palette: palette, cornerRadius: Self.toolbarButtonCornerRadius,
                horizontalPadding: 0, height: Self.toolbarButtonHeight
            ))
            .fixedSize()
            .accessibilityLabel("返回学习集")
            .accessibilityIdentifier("study.topbar.back")
            .readerLiveTestableControl(id: "study.topbar.back", label: "返回学习集") {
                returnToLibrary()
            }
            .help("返回学习集书库")

            historyButtons(palette: palette).fixedSize()
            toolbarClusterSeparator(palette: palette)

            paneVisibilityButton("文档", isSelected: isDocumentVisible, palette: palette,
                                 identifier: "study.topbar.document", action: toggleDocumentPane)
            paneVisibilityButton("脑图", isSelected: isMindMapVisible, palette: palette,
                                 identifier: "study.topbar.mindMap", action: toggleMindMapPane)
            StudyLinkModeMenu(store: store)

            toolbarClusterSeparator(palette: palette)
            if store.activeDocument?.format != .media {
                ViewThatFits(in: .horizontal) {
                    primaryReaderToolRun(palette: palette).fixedSize()
                    primaryReaderToolMenu(palette: palette).fixedSize()
                }
            }

            studySetTitleButton(palette: palette, maxTitleWidth: 184)
                .layoutPriority(-1)

            toolbarClusterSeparator(palette: palette)
            outlineToggleButton(palette: palette, width: Self.toolbarButtonWidth)
        }
    }

    @ViewBuilder
    private func studySetTitleButton(palette: AexusThemePalette, maxTitleWidth: CGFloat) -> some View {
        if isInlineRenaming {
            TextField("学习集名称", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.primaryText.color)
                .padding(.horizontal, AexusTokens.Spacing.xs)
                .frame(minWidth: 68, idealWidth: min(172, maxTitleWidth), maxWidth: min(172, maxTitleWidth))
                .frame(height: Self.toolbarButtonHeight)
                .layoutPriority(-1)
                .background(
                    RoundedRectangle(cornerRadius: Self.toolbarButtonCornerRadius, style: .continuous)
                        .fill(palette.cardBackground.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Self.toolbarButtonCornerRadius, style: .continuous)
                        .strokeBorder(palette.accent.color, lineWidth: AexusTokens.Stroke.subtle)
                )
                .focused($isRenameFieldFocused)
                .onAppear { isRenameFieldFocused = true }
                .onSubmit { commitStudySetRename() }
                .onExitCommand { cancelStudySetRename() }
        } else {
            Button {
                isStudySetPopoverPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    MaxWidthClampedLayout(maxWidth: maxTitleWidth) {
                        Text(store.activeStudySet?.title ?? "未命名学习集")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.primaryText.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    ReaderIcon(.chevronDown, size: 9.5, lineWidth: 1.45)
                        .foregroundStyle(palette.mutedText.color)
                }
                .padding(.horizontal, 6)
                .frame(height: Self.toolbarButtonHeight)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                isSelected: isStudySetPopoverPresented,
                palette: palette,
                cornerRadius: Self.toolbarButtonCornerRadius,
                horizontalPadding: 0,
                height: Self.toolbarButtonHeight
            ))
            .layoutPriority(-1)
            .contextMenu {
                Button(action: beginStudySetRename) {
                    Label { Text("重命名学习集…") } icon: { ReaderIcon(.renamePencil) }
                }
                Button {
                    isStudySetPopoverPresented = true
                } label: {
                    Label { Text("切换学习集 / 管理关联文档…") } icon: { ReaderIcon(.libraryDocuments) }
                }
            }
            .accessibilityIdentifier("study.topbar.title")
            .readerLiveTestableControl(id: "study.topbar.title", label: store.activeStudySet?.title ?? "切换学习集") {
                isStudySetPopoverPresented.toggle()
            }
            .help(store.activeStudySet?.title ?? "切换学习集、管理关联文档与自动摘录设置")
            .popover(isPresented: $isStudySetPopoverPresented, arrowEdge: .bottom) {
                StudySetQuickManagePopover(
                    store: store,
                    isPresented: $isStudySetPopoverPresented
                )
            }
        }
    }

    private func returnToLibrary() {
        guard isStudyWorkspaceActive else { return }
        dismissStudyPresentations()
        store.openLibrary(section: .studySets)
    }

    private func dismissStudyPresentations() {
        cancelStudySetRename()
        isStudySetPopoverPresented = false
        isSplitPopoverPresented = false
        isThemePopoverPresented = false
        isPageJumpPresented = false
        isManageDocumentsPopoverPresented = false
    }

    private func historyButtons(palette: AexusThemePalette) -> some View {
        let textHistory = nativeTextUndo.snapshot
        let studyID = store.activeStudySet?.id
        let _ = xmindHistory.version
        let xmindCanUndo = xmindHistory.canUndo(for: studyID)
        let xmindCanRedo = xmindHistory.canRedo(for: studyID)
        let docCanUndo = annotationSession.canUnifiedUndo(in: store)
        let docCanRedo = annotationSession.canUnifiedRedo(in: store)
        let preferXmindUndo = xmindCanUndo && (xmindHistory.isMindMapFocused(for: studyID) || !docCanUndo)
        let preferXmindRedo = xmindCanRedo && (xmindHistory.isMindMapFocused(for: studyID) || !docCanRedo)
        let canUndo = textHistory.isEditingText
            ? textHistory.canUndo
            : (xmindCanUndo || docCanUndo)
        let canRedo = textHistory.isEditingText
            ? textHistory.canRedo
            : (xmindCanRedo || docCanRedo)
        let undoTitle = textHistory.isEditingText
            ? textHistory.undoTitle
            : (preferXmindUndo ? "撤销脑图编辑" : (annotationSession.latestUnifiedUndoName(in: store).map { "撤销：\($0)" } ?? "撤销"))
        let redoTitle = textHistory.isEditingText
            ? textHistory.redoTitle
            : (preferXmindRedo ? "重做脑图编辑" : (annotationSession.latestUnifiedRedoName(in: store).map { "重做：\($0)" } ?? "重做"))
        let _ = undoManager.undoStacks.count
        let executeUndo: () -> Void = {
            guard isStudyWorkspaceActive else { return }
            if nativeTextUndo.performUndo() { return }
            guard !textHistory.isEditingText else { return }
            if preferXmindUndo, xmindHistory.performUndo(for: studyID) { return }
            if docCanUndo {
                annotationSession.unifiedUndo(in: store)
                return
            }
            _ = xmindHistory.performUndo(for: studyID)
        }
        let executeRedo: () -> Void = {
            guard isStudyWorkspaceActive else { return }
            if nativeTextUndo.performRedo() { return }
            guard !textHistory.isEditingText else { return }
            if preferXmindRedo, xmindHistory.performRedo(for: studyID) { return }
            if docCanRedo {
                annotationSession.unifiedRedo(in: store)
                return
            }
            _ = xmindHistory.performRedo(for: studyID)
        }
        return HStack(spacing: 2) {
            Button(action: executeUndo) {
                ReaderToolbarVectorIcon(.undoCurvedArrow, size: 18.0, lineWidth: Self.toolbarIconLineWidth)
                    .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                palette: palette,
                cornerRadius: Self.toolbarButtonCornerRadius,
                horizontalPadding: 0,
                height: Self.toolbarButtonHeight
            ))
            .disabled(!canUndo)
            .accessibilityIdentifier("study.topbar.undo")
            .readerLiveTestableControl(id: "study.topbar.undo", label: undoTitle) {
                guard canUndo else { return }
                executeUndo()
            }
            .help("\(undoTitle) (⌘Z)")

            Button(action: executeRedo) {
                ReaderToolbarVectorIcon(.redoCurvedArrow, size: 18.0, lineWidth: Self.toolbarIconLineWidth)
                    .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                palette: palette,
                cornerRadius: Self.toolbarButtonCornerRadius,
                horizontalPadding: 0,
                height: Self.toolbarButtonHeight
            ))
            .disabled(!canRedo)
            .accessibilityIdentifier("study.topbar.redo")
            .readerLiveTestableControl(id: "study.topbar.redo", label: redoTitle) {
                guard canRedo else { return }
                executeRedo()
            }
            .help("\(redoTitle) (⇧⌘Z)")
        }
    }

    // MARK: - Independent Document / Mind Map Visibility and Review

    private func paneVisibilityButton(
        _ title: String,
        isSelected: Bool,
        palette: AexusThemePalette,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .fixedSize()
                .frame(minWidth: 38, minHeight: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isSelected, palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius, horizontalPadding: 4,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "显示" : "隐藏")
        .accessibilityIdentifier(identifier)
        .readerLiveTestableControl(id: identifier, label: title) {
            action()
        }
        .help("显示或收起" + title + "区域")
    }

    private func toggleDocumentPane() {
        guard isStudyWorkspaceActive else { return }
        if let onToggleDocumentPane {
            onToggleDocumentPane()
        } else {
            readerToggleStudyDocumentPane(in: store, prefersOutline: isOutlineActive)
        }
    }

    private func toggleMindMapPane() {
        guard isStudyWorkspaceActive else { return }
        if let onToggleSynthesisPane {
            onToggleSynthesisPane()
        } else {
            readerToggleStudySynthesisPane(in: store, prefersOutline: isOutlineActive)
        }
    }

    private func beginReview() {
        guard isStudyWorkspaceActive else { return }
        if activeViewMode != .reviewMode { lastNonReviewViewMode = activeViewMode }
        dismissStudyPresentations()
        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            _ = readerBeginReview(in: store)
        }
    }

    private func reviewButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button(action: beginReview) {
            Text("复习")
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius, horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityLabel("开始闪卡复习")
        .accessibilityIdentifier("study.topbar.review")
        .accessibilityValue("待复习 \(dueCardCount) 张")
        .help("闪卡复习，待复习 \(dueCardCount) 张 (⌃6)")
    }

    // Auxiliary commands stay in a real overflow menu at every width.
    private func rightToolIconClusterFull(palette: AexusThemePalette) -> some View {
        HStack(spacing: 2) {
            cardInspectorButton(palette: palette, width: 44)
            reviewButton(palette: palette, width: 44)
            researchDrawerButton(palette: palette, width: Self.toolbarButtonWidth)
            splitLayoutButton(palette: palette, width: Self.toolbarButtonWidth)
            omniSearchButton(palette: palette, width: Self.toolbarButtonWidth)
            moreMenuButton(palette: palette, width: Self.toolbarButtonWidth, includesExportSection: true)
        }
    }

    private func rightToolIconClusterMedium(palette: AexusThemePalette) -> some View {
        HStack(spacing: 2) {
            cardInspectorButton(palette: palette, width: 40)
            reviewButton(palette: palette, width: 40)
            splitLayoutButton(palette: palette, width: Self.toolbarButtonWidth)
            moreMenuButton(palette: palette, width: Self.toolbarButtonWidth, includesExportSection: true)
        }
    }

    private func rightToolIconClusterCompact(palette: AexusThemePalette) -> some View {
        HStack(spacing: 2) {
            reviewButton(palette: palette, width: 36)
            moreMenuButton(palette: palette, width: Self.toolbarButtonWidth, includesExportSection: true)
        }
    }

    private func toolbarClusterSeparator(palette: AexusThemePalette) -> some View {
        Rectangle()
            .fill(palette.divider.withOpacity(0.75).color)
            .frame(width: AexusTokens.Stroke.hairline, height: 13)
            .padding(.horizontal, 2)
    }

    private func splitLayoutButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button {
            isSplitPopoverPresented.toggle()
        } label: {
            ReaderIcon(currentSplitIconKind, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isSplitPopoverPresented,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityIdentifier("study.topbar.split")
        .help(ReaderStrings.StudyBar.splitLayout)
    }

    private func outlineToggleButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button(action: toggleOutline) {
            ReaderIcon(.outlineHierarchy, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isOutlineActive,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityIdentifier("study.topbar.outline")
        .help(ReaderStrings.StudyBar.outlineToggle + " (⌃4 / ⌃5)")
    }

    private func primaryReaderToolRun(palette: AexusThemePalette) -> some View {
        HStack(spacing: 2) {
            automaticExcerptSettingsMenu(palette: palette)
            ForEach(Self.primaryReaderTools.filter { $0.supports(documentFormat: store.activeDocument?.format) }, id: \.self) { tool in
                primaryReaderToolButton(tool, palette: palette)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.topbar.primaryTools")
    }

    private func primaryReaderToolButton(_ tool: ReaderToolMode, palette: AexusThemePalette) -> some View {
        let isActive = store.readerToolMode == tool
        return Button {
            activateReaderTool(tool)
        } label: {
            ReaderReaderVectorIcon(
                ReaderReaderVectorGlyphKind.forTool(tool),
                size: Self.toolbarIconSize,
                lineWidth: Self.toolbarIconLineWidth
            )
            .foregroundStyle((isActive ? palette.accent : palette.secondaryText).color)
            .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
            .overlay(alignment: .bottom) {
                if isActive {
                    Rectangle()
                        .fill(palette.accent.color)
                        .frame(width: 24, height: 2)
                        .offset(y: (toolbarContentHeight - Self.toolbarButtonHeight) * 0.5 - 1)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityLabel(tool.displayTitle)
        .accessibilityValue(isActive ? "已选择" : "")
        .accessibilityIdentifier("study.topbar.tool.\(tool.rawValue)")
        .help(tool == .hand ? "抓手平移；Shift 拖选文字或区域，再拖到标签页重组" : tool.displayTitle)
    }

    private func primaryReaderToolMenu(palette: AexusThemePalette) -> some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 224,
            sections: {
                [
                    ReaderPopoverMenuSection(id: "tools", title: "阅读与摘录工具", items: readerToolPopoverItems()),
                    ReaderPopoverMenuSection(id: "auto", title: "自动摘录设置", items: automaticExcerptPopoverItems())
                ]
            }
        ) {
            HStack(spacing: 2) {
                ReaderReaderVectorIcon(
                    ReaderReaderVectorGlyphKind.forTool(store.readerToolMode),
                    size: Self.toolbarIconSize,
                    lineWidth: Self.toolbarIconLineWidth
                )
                ReaderIcon(.chevronDown, size: 7, lineWidth: 1.4)
            }
            .foregroundStyle(palette.accent.color)
            .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
        }
        .accessibilityLabel("阅读工具，当前：\(store.readerToolMode.displayTitle)")
        .accessibilityIdentifier("study.topbar.primaryToolsMenu")
        .help("选择阅读与摘录工具")
    }

    private func automaticExcerptSettingsMenu(palette: AexusThemePalette) -> some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 230,
            items: { automaticExcerptPopoverItems() }
        ) {
            ZStack {
                ReaderIcon(.refresh, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                ReaderIcon(.librarySettings, size: 9, lineWidth: 1.4)
            }
            .foregroundStyle(palette.secondaryText.color)
            .frame(width: Self.toolbarButtonWidth, height: Self.toolbarButtonHeight)
        }
        .accessibilityLabel("自动摘录设置")
        .accessibilityIdentifier("study.topbar.automaticExcerptSettings")
        .help("自动入脑图、离线 OCR 与连续框选")
    }

    private func automaticExcerptPopoverItems() -> [ReaderPopoverMenuItem] {
        [
            ReaderPopoverMenuItem(
                id: "auto-add",
                title: "摘录自动加入脑图",
                isSelected: store.activeStudySet?.autoAddToMindMap ?? true,
                isToggle: true
            ) {
                store.updateActiveStudySet { $0.autoAddToMindMap.toggle() }
            },
            ReaderPopoverMenuItem(
                id: "auto-ocr",
                title: "截图摘录自动识别文字",
                isSelected: store.activeStudySet?.autoOCR ?? false,
                isToggle: true
            ) {
                store.updateActiveStudySet { $0.autoOCR.toggle() }
            },
            ReaderPopoverMenuItem(
                id: "continuous-excerpt",
                title: "连续框选后直接保存摘录",
                isSelected: annotationSession.continuousExcerptMode,
                isToggle: true
            ) {
                annotationSession.continuousExcerptMode.toggle()
            },
            ReaderPopoverMenuItem(
                id: "expand-rect",
                title: "矩形选区横向扩至版心",
                isSelected: annotationSession.autoHorizontalExpandRect,
                isToggle: true
            ) {
                annotationSession.autoHorizontalExpandRect.toggle()
            }
        ]
    }

    private func readerToolPopoverItems() -> [ReaderPopoverMenuItem] {
        let items = ReaderToolMode.allCases.filter { $0.supports(documentFormat: store.activeDocument?.format) }.map { tool in
            ReaderPopoverMenuItem(
                id: "tool-\(tool.rawValue)",
                title: tool.displayTitle,
                isSelected: store.readerToolMode == tool
            ) {
                activateReaderTool(tool)
            }
        }
        guard store.activeDocument?.format == .pdf else { return items }
        return items + [ReaderPopoverMenuItem(id: "hand-double-click-note", title: "手形双击插入扩展笔记",
            isSelected: store.readerHandDoubleClickNote, isToggle: true) { store.readerHandDoubleClickNote.toggle() }]
    }

    @ViewBuilder
    private func automaticExcerptSettingsItems() -> some View {
        Toggle("摘录自动加入脑图", isOn: Binding(
            get: { store.activeStudySet?.autoAddToMindMap ?? true },
            set: { value in store.updateActiveStudySet { $0.autoAddToMindMap = value } }
        ))
        Toggle("截图摘录自动识别文字", isOn: Binding(
            get: { store.activeStudySet?.autoOCR ?? false },
            set: { value in store.updateActiveStudySet { $0.autoOCR = value } }
        ))
        Toggle("连续框选后直接保存摘录", isOn: $annotationSession.continuousExcerptMode)
        Toggle("矩形选区横向扩至版心", isOn: $annotationSession.autoHorizontalExpandRect)
    }

    @ViewBuilder
    private func readerToolMenuItems() -> some View {
        ForEach(ReaderToolMode.allCases.filter { $0.supports(documentFormat: store.activeDocument?.format) }, id: \.self) { tool in
            Toggle(isOn: Binding(
                get: { store.readerToolMode == tool },
                set: { selected in if selected { activateReaderTool(tool) } }
            )) {
                Label {
                    Text(tool.displayTitle)
                } icon: {
                    ReaderReaderVectorIcon(ReaderReaderVectorGlyphKind.forTool(tool))
                }
            }
        }
    }

    private func activateReaderTool(_ tool: ReaderToolMode) {
        guard isStudyWorkspaceActive else { return }
        readerRevealDocumentPane(in: store)
        if store.readerToolMode != tool { annotationSession.pendingSelection = nil }
        // Preserve the shared pin; hiding the pen box here would reset the selected tool.
        store.readerToolMode = tool
    }

    private func penToolboxToggleButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button(action: togglePenToolbox) {
            ReaderIcon(.toolboxPenAndExcerpt, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: isPenToolboxActive,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .contextMenu {
            readerToolMenuItems()
            Divider()
            automaticExcerptSettingsItems()
        }
        .accessibilityIdentifier("study.topbar.penToolbox")
        .help(ReaderStrings.StudyBar.excerptAndInkToolbox)
    }

    private func toggleOutline() {
        guard isStudyWorkspaceActive else { return }
        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            store.updateActiveStudySet { studySet in
                switch studySet.viewMode {
                case .splitDocAndOutline: studySet.viewMode = .splitDocAndMindMap
                case .outlineOnly: studySet.viewMode = .mindMapOnly
                case .mindMapOnly: studySet.viewMode = .outlineOnly
                case .docOnly, .splitDocAndMindMap, .reviewMode: studySet.viewMode = .splitDocAndOutline
                }
            }
        }
    }

    private func togglePenToolbox() {
        guard isStudyWorkspaceActive else { return }
        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            if isPenToolboxActive {
                annotationSession.setPenBoxVisible(false, in: store)
            } else {
                readerRevealDocumentPane(in: store)
                annotationSession.setPenBoxVisible(true, in: store)
                if store.readerToolMode == .selectText || store.readerToolMode == .hand {
                    store.readerToolMode = .pen
                }
            }
        }
    }

    private func researchDrawerButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button {
            readerToggleStudyResearchDrawer(in: store)
        } label: {
            ReaderIcon(.libraryGuide, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: store.isResearchDrawerOpen,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityIdentifier("study.topbar.research")
        .help("研究与智能词典侧栏 (⇧S / ⇧⌘D)")
    }

    private func cardInspectorButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button(action: toggleCardInspector) {
            Text("卡片")
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: store.isCardInspectorOpen,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .disabled(!store.isCardInspectorOpen && store.nodes.isEmpty)
        .accessibilityIdentifier("study.topbar.cardInspector")
        .help(ReaderStrings.StudyBar.cardInspector + " (⌥⌘I)")
    }

    private func omniSearchButton(palette: AexusThemePalette, width: CGFloat) -> some View {
        Button {
            store.isShortcutHUDPresented = false
            store.isOmniSearchPresented = true
        } label: {
            ReaderIcon(.search, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .frame(width: width, height: Self.toolbarButtonHeight)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: store.isOmniSearchPresented,
            palette: palette,
            cornerRadius: Self.toolbarButtonCornerRadius,
            horizontalPadding: 0,
            height: Self.toolbarButtonHeight
        ))
        .accessibilityIdentifier("study.topbar.search")
        .readerLiveTestableControl(id: "study.topbar.search", label: ReaderStrings.StudyBar.searchInWorkspace) {
            store.isShortcutHUDPresented = false
            store.isOmniSearchPresented = true
        }
        .help(ReaderStrings.StudyBar.searchInWorkspace)
    }

    private func moreMenuButton(
        palette: AexusThemePalette,
        width: CGFloat,
        includesExportSection: Bool = false
    ) -> some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 256,
            maxWidth: 310,
            maxHeight: 460,
            controlID: "study.topbar.more",
            controlLabel: "更多学习集功能",
            sections: {
                var sections: [ReaderPopoverMenuSection] = []
                sections.append(ReaderPopoverMenuSection(id: "view", title: "视图与外观", items: [
                    ReaderPopoverMenuItem(
                        id: "doc-tabs",
                        title: "显示文档标签页",
                        isSelected: store.readerShowsDocumentTabs,
                        isToggle: true,
                        accessibilityIdentifier: "study.topbar.documentTabs"
                    ) { store.readerShowsDocumentTabs.toggle() },
                    .extendedNoteMargin(for: store),
                    ReaderPopoverMenuItem(id: "study.history", title: "历史版本…", accessibilityIdentifier: "study.history") {
                        if let study = store.activeStudySet { store.openNotebookHistory(for: .init(kind: .study, id: study.id)) }
                    },
                    ReaderPopoverMenuItem(id: "split", title: "分屏布局与文档对照…", iconKind: currentSplitIconKind) {
                        isSplitPopoverPresented = true
                    },
                    ReaderPopoverMenuItem(
                        id: "outline",
                        title: isOutlineActive ? "切换到脑图" : "切换到大纲",
                        iconKind: .outlineHierarchy
                    ) { toggleOutline() },
                    ReaderPopoverMenuItem(
                        id: "theme",
                        title: "主题与阅读外观…",
                        iconKind: .librarySettings,
                        accessibilityIdentifier: "study.topbar.theme"
                    ) { isThemePopoverPresented = true },
                    ReaderPopoverMenuItem(id: "search", title: "搜索学习集…", shortcut: "⌘K", iconKind: .search) {
                        store.isShortcutHUDPresented = false
                        store.isOmniSearchPresented = true
                    }
                ]))

                sections.append(ReaderPopoverMenuSection(id: "study-docs", title: "学习集与文档", items: [
                    ReaderPopoverMenuItem(id: "rename", title: "重命名学习集…", iconKind: .renamePencil) {
                        beginStudySetRename()
                    },
                    ReaderPopoverMenuItem(id: "manage-docs", title: "管理学习集关联的文档…", iconKind: .libraryDocuments) {
                        isStudySetPopoverPresented = true
                    },
                    ReaderPopoverMenuItem(id: "add-doc", title: "添加文档到当前学习集…", iconKind: .importDocument) {
                        guard let studySet = readerToolbarStudySet(in: store) else { return }
                        LibraryImportExportCoordinator.presentImportPanel(
                            store: store,
                            intoFolderID: studySet.folderID,
                            attachToStudySetID: studySet.id
                        )
                    },
                    ReaderPopoverMenuItem(
                        id: "compare",
                        title: store.secondaryReferenceDocumentID != nil ? "关闭双文对照" : "开启双文对照",
                        shortcut: "⌥⌘S",
                        iconKind: .singleDocument
                    ) {
                        if !readerToggleDocumentComparison(in: store) {
                            isManageDocumentsPopoverPresented = true
                        }
                    },
                    ReaderPopoverMenuItem(id: "import-pkg", title: "导入学习集包…", iconKind: .importDocument) {
                        onImportMarginPkg()
                    }
                ]))

                let autoMap = store.activeStudySet?.autoAddToMindMap ?? true
                var toolSectionItems: [ReaderPopoverMenuItem] = [
                    ReaderPopoverMenuItem(
                        id: "pen-box",
                        title: isPenToolboxActive ? "收起笔盒" : "显示笔盒",
                        iconKind: .inkPen
                    ) { togglePenToolbox() },
                    ReaderPopoverMenuItem(
                        id: "tool-submenu",
                        title: ReaderStrings.StudyBar.excerptAndInkToolbox,
                        iconKind: .inkPen,
                        children: [
                            ReaderPopoverMenuSection(id: "sub-tools", title: "阅读工具", items: readerToolPopoverItems()),
                            ReaderPopoverMenuSection(id: "sub-auto", title: "自动摘录", items: automaticExcerptPopoverItems())
                        ]
                    ),
                    ReaderPopoverMenuItem(
                        id: "recall-mask",
                        title: store.recallMaskEnabled ? "关闭回忆遮罩" : "开启回忆遮罩",
                        shortcut: "⇧⌘M",
                        iconKind: .excerptRecallMask,
                        isSelected: store.recallMaskEnabled,
                        isToggle: true
                    ) { store.recallMaskEnabled.toggle() },
                    ReaderPopoverMenuItem(
                        id: "auto-map",
                        title: autoMap ? ReaderStrings.ExcerptBar.autoAddMindMapOn : ReaderStrings.ExcerptBar.autoAddMindMapOff,
                        iconKind: autoMap ? .selectionCircleOn : .selectionCircleOff,
                        isSelected: autoMap,
                        isToggle: true
                    ) { store.updateActiveStudySet { $0.autoAddToMindMap.toggle() } }
                ]
                if includesExportSection {
                    let exportItems = [ExportFormatKind.annotatedPDF, .markdown, .opml, .anki, .png, .svg, .openStudyPkg].map { format in
                        ReaderPopoverMenuItem(id: "export-\(format.rawValue)", title: format.displayTitle, iconKind: exportFormatIcon(format)) {
                            onExportFormat(format)
                        }
                    }
                    toolSectionItems.append(ReaderPopoverMenuItem(
                        id: "export-submenu",
                        title: ReaderStrings.StudyBar.exportNotebook,
                        iconKind: .exportShare,
                        children: [ReaderPopoverMenuSection(id: "export-formats", title: "导出格式", items: exportItems)]
                    ))
                }
                sections.append(ReaderPopoverMenuSection(id: "tools", title: "阅读与摘录工具", items: toolSectionItems))

                var navItems: [ReaderPopoverMenuItem] = [
                    ReaderPopoverMenuItem(
                        id: "nav-sidebar",
                        title: store.isStudyNavigatorOpen ? "收起学习集导航侧栏" : "显示学习集导航侧栏",
                        iconKind: .sidebarToggleWithMenu
                    ) { readerToggleStudyNavigator(in: store) },
                    ReaderPopoverMenuItem(
                        id: "page-finder",
                        title: "书页查找与目录",
                        shortcut: "⌘0",
                        iconKind: .listView,
                        isDisabled: store.activeDocument == nil
                    ) { readerToggleStudyPageFinder(in: store) },
                    ReaderPopoverMenuItem(
                        id: "inspector",
                        title: ReaderStrings.StudyBar.cardInspector,
                        shortcut: "⌥⌘I",
                        iconKind: .excerptCommentBubble,
                        isDisabled: !store.isCardInspectorOpen && store.nodes.isEmpty
                    ) { toggleCardInspector() },
                    ReaderPopoverMenuItem(
                        id: "research",
                        title: "研究与智能词典侧栏",
                        shortcut: "⇧⌘D",
                        iconKind: .libraryGuide
                    ) { readerToggleStudyResearchDrawer(in: store) }
                ]
                if let collapseBinding = isCollapsedToPill {
                    navItems.append(ReaderPopoverMenuItem(
                        id: "immersive",
                        title: "沉浸模式",
                        shortcut: "⌃⌘T",
                        iconKind: .collapseDiagonalArrows
                    ) {
                        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) { collapseBinding.wrappedValue = true }
                    })
                }
                if store.activeDocument != nil {
                    navItems.append(ReaderPopoverMenuItem(
                        id: "page-jump",
                        title: store.activeDocument?.format == .epub ? "跳转到指定章节…" : "跳转到指定页码…",
                        shortcut: "⌘G",
                        iconKind: .excerptJumpSource
                    ) { isPageJumpPresented = true })
                }
                navItems.append(ReaderPopoverMenuItem(
                    id: "shortcuts",
                    title: "快捷键指南",
                    shortcut: "⌘/",
                    iconKind: .librarySettings
                ) {
                    store.isOmniSearchPresented = false
                    store.isShortcutHUDPresented = true
                })
                sections.append(ReaderPopoverMenuSection(id: "nav", title: "检视与导航", items: navItems))
                return sections
            }
        ) {
            ReaderIcon(.ellipsis, size: Self.toolbarIconSize, lineWidth: Self.toolbarIconLineWidth)
                .foregroundStyle(palette.secondaryText.color)
                .frame(width: width, height: Self.toolbarButtonHeight)
                .contentShape(RoundedRectangle(cornerRadius: Self.toolbarButtonCornerRadius, style: .continuous))
        }
        .fixedSize()
        .accessibilityLabel("更多学习集功能与设置")
        .accessibilityIdentifier("study.topbar.more")
        .help("更多学习集功能与设置")
    }

    private var currentSplitIconKind: ReaderIconKind {
        switch store.activeStudySet?.splitOrientation ?? .leftMapRightDoc {
        case .leftMapRightDoc: return .splitLeftMapRightDoc
        case .leftDocRightMap: return .splitLeftDocRightMap
        case .topDocBottomMap: return .splitTopDocBottomMap
        case .topMapBottomDoc: return .splitTopMapBottomDoc
        }
    }

    private func toggleCardInspector() {
        guard isStudyWorkspaceActive else { return }
        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
            if store.isCardInspectorOpen && !store.isReaderImmersive {
                store.isCardInspectorOpen = false
            } else {
                let visibleNodes = store.visibleMindMapNodes
                let candidate = visibleNodes.first(where: { $0.id == store.focusedNodeID })
                    ?? visibleNodes.first(where: { store.selectedNodeIDs.contains($0.id) })
                    ?? visibleNodes.first(where: { $0.id == store.editingNodeID })
                    ?? visibleNodes.first
                if let node = candidate {
                    store.editingNodeID = node.id
                    store.focusedNodeID = node.id
                    store.isReaderImmersive = false
                    store.isCardInspectorOpen = true
                } else {
                    store.showToast("请先选中一张脑图卡片")
                }
            }
        }
    }

    private func exportFormatIcon(_ format: ExportFormatKind) -> ReaderIconKind {
        switch format {
        case .annotatedPDF, .markdown: return .libraryDocuments
        case .opml: return .outlineHierarchy
        case .anki: return .libraryReview
        case .openStudyPkg: return .libraryStudySets
        case .png, .svg: return .exportShare
        }
    }

    private func beginStudySetRename() {
        guard let studySet = readerToolbarStudySet(in: store) else { return }
        isStudySetPopoverPresented = false
        renamingStudySetID = studySet.id
        draftTitle = studySet.title
        isInlineRenaming = true
    }

    private func cancelStudySetRename() {
        isRenameFieldFocused = false
        isInlineRenaming = false
        renamingStudySetID = nil
    }

    private func commitStudySetRename() {
        guard let expectedID = renamingStudySetID,
              readerToolbarStudySet(in: store)?.id == expectedID else {
            cancelStudySetRename()
            return
        }
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            isRenameFieldFocused = true
            return
        }
        store.updateActiveStudySet { $0.title = title }
        cancelStudySetRename()
    }
}

// MARK: - Production Workspace Popover Content

/// Returns GUI popover content without presenting a native window.
/// A nil result means an unknown surface or a missing required workspace context.
@MainActor
public enum WorkspacePopoverSnapshotFactory {
    public static func makeView(id: String, store: AexusWorkspaceStore) -> AnyView? {
        switch id {
        case "appearance-panel":
            return AnyView(ThemeAppearancePopoverView(store: store))
        case "appearance-expanded-panel":
            return AnyView(ThemeAppearancePopoverView(store: store, initiallyExpanded: true))
        case "workspace-split-layout-panel":
            guard readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(WorkspaceSplitLayoutPopoverView(store: store, isPresented: .constant(true)))
        case "study-quick-manage-panel":
            guard readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(StudySetQuickManagePopover(store: store, isPresented: .constant(true)))
        case "study-navigator-panel":
            guard readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(
                StudyNavigationSidebarView(store: store, isPresented: .constant(true))
                    .frame(width: AexusTokens.sideDrawerWidth, height: 560)
            )
        case "study-attach-documents-panel":
            guard readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(AttachStudyDocumentPopover(store: store, isPresented: .constant(true)))
        case "document-list-panel":
            guard readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(DocumentTabStripView.documentListSnapshot(store: store))
        case "page-jump-panel":
            guard store.activeDocument != nil,
                  store.isDocumentReaderVisible || readerToolbarStudySet(in: store) != nil else { return nil }
            return AnyView(WorkspacePageJumpPopover(store: store, isPresented: .constant(true)))
        default:
            // Native menus and unexposed surfaces have no substitute snapshot.
            return nil
        }
    }
}

// MARK: - 4-Way Split Orientation, Ratio & Bi-Article Comparison Popover (`W-01` + `W-02`)

private struct WorkspaceSplitLayoutPopoverView: View {
    @ObservedObject var store: AexusWorkspaceStore
    @Binding var isPresented: Bool

    private var palette: AexusThemePalette { store.palette }
    private var activeOrientation: SplitOrientation { store.activeStudySet?.splitOrientation ?? .leftMapRightDoc }
    private var activeViewMode: StudyViewMode { store.activeStudySet?.viewMode ?? .splitDocAndMindMap }
    private var currentRatio: Double { store.activeStudySet?.splitRatio ?? 0.54 }

    var body: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.lg) {
            HStack {
                Text("四向分屏排列")
                    .font(AexusTokens.Typography.cardBody.weight(.semibold))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text("双击分割线快速归中 50:50")
                    .font(AexusTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: AexusTokens.Spacing.xs), GridItem(.flexible(), spacing: AexusTokens.Spacing.xs)], spacing: AexusTokens.Spacing.xs) {
                splitCardButton(
                    orientation: .leftMapRightDoc,
                    title: "左脑图 · 右文档",
                    subtitle: "脑图在左，文档在右",
                    icon: .splitLeftMapRightDoc,
                    defaultRatio: 0.54
                )
                splitCardButton(
                    orientation: .leftDocRightMap,
                    title: "左文档 · 右脑图",
                    subtitle: "文档在左，脑图在右",
                    icon: .splitLeftDocRightMap,
                    defaultRatio: 0.46
                )
                splitCardButton(
                    orientation: .topDocBottomMap,
                    title: "上文档 · 下脑图",
                    subtitle: "文档在上，脑图在下",
                    icon: .splitTopDocBottomMap,
                    defaultRatio: 0.50
                )
                splitCardButton(
                    orientation: .topMapBottomDoc,
                    title: "上脑图 · 下文档",
                    subtitle: "脑图在上，文档在下",
                    icon: .splitTopMapBottomDoc,
                    defaultRatio: 0.50
                )
            }

            WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

            HStack(spacing: AexusTokens.Spacing.xs) {
                Text("分屏比例")
                    .font(AexusTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText.color)
                Spacer()
                ForEach([(0.382, "38%"), (0.50, "50%"), (0.54, "54%"), (0.618, "62%")], id: \.1) { ratioVal, label in
                    let isRatioActive = abs(currentRatio - ratioVal) < 0.015
                    Button(label) {
                        guard readerToolbarStudySet(in: store) != nil else { return }
                        store.updateActiveStudySet { ss in
                            ss.splitRatio = ratioVal
                            switch ss.viewMode {
                            case .outlineOnly: ss.viewMode = .splitDocAndOutline
                            case .docOnly, .mindMapOnly, .reviewMode: ss.viewMode = .splitDocAndMindMap
                            case .splitDocAndMindMap, .splitDocAndOutline: break
                            }
                        }
                    }
                    .font(AexusTokens.Typography.microNumeric.weight(isRatioActive ? .semibold : .medium).monospacedDigit())
                    .buttonStyle(WorkspaceToolbarButtonStyle(
                        isSelected: isRatioActive,
                        palette: palette,
                        cornerRadius: AexusTokens.Radius.micro,
                        horizontalPadding: AexusTokens.Spacing.sm,
                        height: 22
                    ))
                }
            }

            WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

            HStack(spacing: AexusTokens.Spacing.sm) {
                Text("视图联动")
                    .font(AexusTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText.color)
                Spacer(minLength: 0)
                StudyLinkModeMenu(store: store, displaysTitle: true)
            }

            WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

            VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
                Text("单栏专注视图")
                    .font(AexusTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText.color)

                HStack(spacing: AexusTokens.Spacing.xs) {
                    focusModePill(.splitDocAndMindMap, title: "双栏视图")
                    focusModePill(.mindMapOnly, title: "纯脑图")
                    focusModePill(.outlineOnly, title: "纯大纲")
                    focusModePill(.docOnly, title: "纯阅读")
                }
            }

            if store.mountedDocuments.count >= 2 {
                WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

                VStack(alignment: .leading, spacing: AexusTokens.Spacing.xs) {
                    HStack {
                        Text("双文对照视图")
                            .font(AexusTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText.color)
                        Spacer()
                        WorkspaceKeycapBadge("⌥⌘S", palette: palette, compact: true)
                    }

                    ForEach(store.mountedDocuments.filter { $0.id != store.activeDocument?.id }) { doc in
                        let isRef = store.secondaryReferenceDocumentID == doc.id
                        Button {
                            guard readerToolbarStudySet(in: store) != nil else { return }
                            if store.secondaryReferenceDocumentID == doc.id {
                                store.secondaryReferenceDocumentID = nil
                            } else {
                                readerSelectReferenceDocument(id: doc.id, in: store)
                            }
                        } label: {
                            HStack(spacing: AexusTokens.Spacing.xs) {
                                ReaderToolbarVectorIcon(.biDocComparison, size: 14, lineWidth: 1.48)
                                    .foregroundStyle(isRef ? palette.accent.color : palette.secondaryText.color)
                                Text(doc.title)
                                    .font(AexusTokens.Typography.subbarTitle.weight(isRef ? .semibold : .regular))
                                    .foregroundStyle(palette.primaryText.color)
                                    .lineLimit(1)
                                Spacer()
                                if isRef {
                                    Text("对照中")
                                        .font(AexusTokens.Typography.microNumeric.weight(.semibold))
                                        .foregroundStyle(palette.accent.color)
                                }
                            }
                            .padding(.horizontal, AexusTokens.Spacing.sm)
                            .padding(.vertical, AexusTokens.Spacing.xs)
                            .background(
                                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                    .fill(isRef ? palette.selectionFill.color : palette.cardElevatedBackground.color)
                            )
                        }
                        .buttonStyle(.plain)
                        .workspacePointingHand()
                    }
                }
            }
        }
        .padding(AexusTokens.Spacing.lg)
        .frame(width: AexusTokens.cardInspectorWidth)
        .readerPopoverChrome(palette: palette)
        .disabled(readerToolbarStudySet(in: store) == nil)
        .onChange(of: store.activeRoute) { _, _ in isPresented = false }
        .onExitCommand { isPresented = false }
    }

    private func splitCardButton(
        orientation: SplitOrientation,
        title: String,
        subtitle: String,
        icon: ReaderIconKind,
        defaultRatio: Double
    ) -> some View {
        let isSplitMode = (activeViewMode == .splitDocAndMindMap || activeViewMode == .splitDocAndOutline)
        let isSelected = isSplitMode && (activeOrientation == orientation)

        return Button {
            withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                readerApplySplitOrientation(orientation, defaultRatio: defaultRatio, in: store)
            }
            isPresented = false
        } label: {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(icon, size: 16, lineWidth: 1.52)
                    .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(AexusTokens.Typography.subbarTitle.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(AexusTokens.Typography.microNumeric)
                        .foregroundStyle(palette.mutedText.color)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AexusTokens.Spacing.sm)
            .padding(.vertical, AexusTokens.Spacing.xs)
            .background(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .fill(isSelected ? palette.selectionFill.color : palette.cardElevatedBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .strokeBorder(
                        isSelected ? palette.accent.withOpacity(0.55).color : palette.cardBorder.color,
                        lineWidth: isSelected ? AexusTokens.Stroke.card : AexusTokens.Stroke.hairline
                    )
            )
        }
        .buttonStyle(.plain)
        .workspacePointingHand()
    }

    private func focusModePill(_ mode: StudyViewMode, title: String) -> some View {
        let selected = activeViewMode == mode
        return Button {
            guard readerToolbarStudySet(in: store) != nil else { return }
            store.updateActiveStudySet { $0.viewMode = mode }
            isPresented = false
        } label: {
            Text(title)
                .font(AexusTokens.Typography.caption.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(
            isSelected: selected,
            palette: palette,
            cornerRadius: AexusTokens.Radius.control,
            horizontalPadding: AexusTokens.Spacing.xxs,
            height: 24
        ))
    }
}

// MARK: - StudySet Title Popover (Inline Rename + StudySet Quick Switcher + Associated Documents + Switches)

private struct StudySetQuickManagePopover: View {
    @ObservedObject var store: AexusWorkspaceStore
    @Binding var isPresented: Bool

    @State private var titleDraft: String = ""
    @State private var loadedStudySetID: String? = nil

    private var palette: AexusThemePalette { store.palette }

    private var otherStudySets: [StudySet] {
        let activeID = store.activeStudySet?.id
        return store.studySets.filter { !$0.isTrashed && $0.id != activeID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AexusTokens.Spacing.md) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                TextField("学习集名称", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .font(AexusTokens.Typography.shelfItemTitle.weight(.semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, AexusTokens.Spacing.sm)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .fill(palette.cardElevatedBackground.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.subtle)
                    )
                    .onSubmit { saveTitle() }

                Button {
                    saveTitle()
                } label: {
                    Text("保存")
                        .font(AexusTokens.Typography.subbarTitle.weight(.semibold))
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, AexusTokens.Spacing.md)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.accent.withOpacity(0.32).color, lineWidth: AexusTokens.Stroke.hairline)
                        )
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
            }

            if !otherStudySets.isEmpty {
                WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

                VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
                    Text("快速切换学习集")
                        .font(AexusTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText.color)

                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(otherStudySets) { ss in
                                Button {
                                    isPresented = false
                                    store.openStudySet(ss)
                                } label: {
                                    HStack(spacing: AexusTokens.Spacing.sm) {
                                        ReaderIcon(.libraryStudySets, size: 15, lineWidth: 1.50)
                                            .foregroundStyle(palette.secondaryText.color)
                                            .frame(width: 16)
                                        Text(ss.title)
                                            .font(AexusTokens.Typography.cardBody)
                                            .foregroundStyle(palette.primaryText.color)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text("\(ss.documentIDs.count) 篇")
                                            .font(AexusTokens.Typography.microNumeric.monospacedDigit())
                                            .foregroundStyle(palette.mutedText.color)
                                    }
                                    .padding(.horizontal, AexusTokens.Spacing.sm)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(WorkspaceToolbarButtonStyle(
                                    palette: palette,
                                    cornerRadius: AexusTokens.Radius.micro,
                                    horizontalPadding: 0,
                                    height: 26
                                ))
                            }
                        }
                    }
                    .frame(maxHeight: 112)
                }
            }

            WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

            HStack {
                Text("管理学习集关联的文档 (\(store.mountedDocuments.count))")
                    .font(AexusTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText.color)
                Spacer()
                Button {
                    guard let studySet = readerToolbarStudySet(in: store) else { return }
                    isPresented = false
                    LibraryImportExportCoordinator.presentImportPanel(
                        store: store,
                        intoFolderID: studySet.folderID,
                        attachToStudySetID: studySet.id
                    )
                } label: {
                    HStack(spacing: AexusTokens.Spacing.xxs) {
                        ReaderIcon(.plus, size: 13, lineWidth: 1.50)
                        Text("添加文档")
                            .font(AexusTokens.Typography.caption.weight(.medium))
                    }
                    .foregroundStyle(palette.accent.color)
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
            }

            if store.mountedDocuments.isEmpty {
                Text("尚未关联任何文档")
                    .font(AexusTokens.Typography.subbarTitle)
                    .foregroundStyle(palette.mutedText.color)
                    .padding(.vertical, AexusTokens.Spacing.xxs)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxs) {
                        ForEach(store.mountedDocuments) { doc in
                            let isCurrent = store.activeDocument?.id == doc.id
                            Button {
                                readerSelectPrimaryDocument(doc, in: store)
                                guard store.activeDocument?.id == doc.id else { return }
                                readerRevealDocumentPane(in: store)
                                isPresented = false
                            } label: {
                                HStack(spacing: AexusTokens.Spacing.sm) {
                                    ReaderIcon(studyDocIcon(doc.format), size: 15, lineWidth: 1.50)
                                        .foregroundStyle(isCurrent ? palette.accent.color : palette.secondaryText.color)
                                        .frame(width: 16)

                                    Text(doc.title)
                                        .font(AexusTokens.Typography.cardBody.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryText.color)
                                        .lineLimit(1)

                                    Spacer(minLength: 4)

                                    Text("\(max(1, doc.pageCount)) \(doc.format == .epub ? "章" : "页")")
                                        .font(AexusTokens.Typography.microNumeric.monospacedDigit())
                                        .foregroundStyle(palette.mutedText.color)
                                }
                                .padding(.horizontal, AexusTokens.Spacing.sm)
                                .padding(.vertical, AexusTokens.Spacing.xs)
                                .background(
                                    RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                                        .fill(isCurrent ? palette.selectionFill.color : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(isCurrent ? "当前文档" : "")
                            .workspacePointingHand()
                        }
                    }
                }
                .frame(maxHeight: 148)
            }

            WorkspaceHairline(.horizontal, palette: palette, thickness: AexusTokens.Stroke.hairline)

            ReaderCleanSwitchRow(
                "摘录自动加入脑图",
                isOn: Binding(
                    get: { store.activeStudySet?.autoAddToMindMap ?? true },
                    set: { val in store.updateActiveStudySet { $0.autoAddToMindMap = val } }
                ),
                palette: palette
            )

            ReaderCleanSwitchRow(
                "框选截图自动离线 OCR",
                isOn: Binding(
                    get: { store.activeStudySet?.autoOCR ?? false },
                    set: { val in store.updateActiveStudySet { $0.autoOCR = val } }
                ),
                palette: palette
            )
        }
        .padding(AexusTokens.Spacing.lg)
        .frame(width: 304)
        .readerPopoverChrome(palette: palette)
        .onAppear {
            loadedStudySetID = store.activeStudySet?.id
            titleDraft = store.activeStudySet?.title ?? ""
        }
        .onChange(of: store.activeStudySet?.id) { _, studySetID in
            loadedStudySetID = studySetID
            titleDraft = store.activeStudySet?.title ?? ""
        }
        .disabled(readerToolbarStudySet(in: store) == nil)
        .onChange(of: store.activeRoute) { _, _ in isPresented = false }
        .onExitCommand { isPresented = false }
    }

    private func studyDocIcon(_ format: DocumentFormat) -> ReaderIconKind {
        switch format {
        case .epub: return .libraryGuide
        case .pdf, .markdown: return .singleDocument
        case .image: return .imagePhoto
        case .media: return .play
        }
    }

    private func saveTitle() {
        guard let loadedStudySetID,
              readerToolbarStudySet(in: store)?.id == loadedStudySetID else {
            isPresented = false
            return
        }
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.updateActiveStudySet { $0.title = trimmed }
        isPresented = false
    }
}

/// Clamps a single child's maximum width without expanding shorter children to `maxWidth`.
/// Prevents SwiftUI's `.frame(maxWidth:)` from stretching short titles and pushing adjacent icons away.
struct MaxWidthClampedLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let limit = min(proposal.width ?? maxWidth, maxWidth)
        let size = child.sizeThatFits(ProposedViewSize(width: max(0, limit), height: proposal.height))
        return CGSize(width: min(size.width, max(0, limit)), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}
