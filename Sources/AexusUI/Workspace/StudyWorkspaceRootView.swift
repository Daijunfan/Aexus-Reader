import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import AexusCore
import ReaderEngine
import MindMapEngine
import ReviewEngine

// MARK: - Public Study Workspace Bootstrapper & Typealias

public typealias StudyWorkspaceView = StudyWorkspaceRootView

public enum AexusWorkspaceBootstrap {
    @MainActor
    public static func register() {
        AexusUIBridgeRegistry.shared.makeStudyWorkspaceView = { store in
            AnyView(StudyWorkspaceRootView(store: store))
        }
    }
}

// MARK: - Aexus Reader Study Mode Workspace Shell (`StudyWorkspaceRootView`)

public struct StudyWorkspaceRootView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @Environment(\.readerWindowIsFullScreen) private var isWindowFullScreen

    @State private var isThemePopoverPresented: Bool = false
    @State private var isPageJumpPresented: Bool = false
    @State private var lastNonReviewViewMode: StudyViewMode = .splitDocAndMindMap
    @State private var synthesisWasOutlineByStudy: [String: Bool] = [:]
    @State private var keyEventMonitor: Any? = nil
    @StateObject private var keyboardWindowReference = WorkspaceKeyboardWindowReference()

    public init(store: AexusWorkspaceStore) {
        self.store = store
    }

    private var activeStudyRouteID: String? {
        guard case .studySet(let studySetID) = store.activeRoute,
              store.activeStudySet?.id == studySetID else { return nil }
        return studySetID
    }

    private var activeViewMode: StudyViewMode {
        let mode = store.activeStudySet?.viewMode ?? .splitDocAndMindMap
        return mode == .reviewMode ? .splitDocAndMindMap : mode
    }

    @ViewBuilder
    public var body: some View {
        if activeStudyRouteID != nil {
            studyContent
        }
    }

    @ViewBuilder
    private var studyContent: some View {
        let palette = store.palette

        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if !store.isReaderImmersive || isThemePopoverPresented {
                    // Native title rail and shared study tools.
                    StudyTopToolbarView(
                        store: store,
                        isThemePopoverPresented: $isThemePopoverPresented,
                        isPageJumpPresented: $isPageJumpPresented,
                        isCollapsedToPill: $store.isReaderImmersive,
                        lastNonReviewViewMode: $lastNonReviewViewMode,
                        onToggleDocumentPane: toggleStudyDocumentPane,
                        onToggleSynthesisPane: toggleStudySynthesisPane,
                        onExportFormat: { format in
                            runInteractiveExport(format: format)
                        },
                        onImportMarginPkg: {
                            runInteractivePackageImport()
                        }
                    )
                }

                // AppKit split stage with a shared 34pt content baseline.
                StudyNavigationStageView(
                    store: store,
                    isNavigatorPresented: $store.isStudyNavigatorOpen,
                    topTrafficLightsInsetWhenCollapsed: store.isReaderImmersive && !isThemePopoverPresented && !isWindowFullScreen ? AexusTokens.topToolbarHeight : 0
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.windowBackground.color)

            // 3. Immersive Collapsed Floating Top Capsule (ImmersiveNavCapsule, 5-Theme Pure, >=76pt Traffic-Light Safe)
            if store.isReaderImmersive && !isThemePopoverPresented {
                ReaderCollapsedFloatingStudyPillView(
                    store: store,
                    onExpandToolbar: {
                        withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                            store.isReaderImmersive = false
                        }
                    },
                    onCloseStudySet: {
                        isThemePopoverPresented = false
                        isPageJumpPresented = false
                        store.openLibrary(section: .studySets)
                    },
                    onExportFormat: { format in
                        runInteractiveExport(format: format)
                    }
                )
                .padding(.leading, isWindowFullScreen ? 12 : max(76, AexusTokens.trafficLightsClearanceWidth + 2))
                .padding(.trailing, 12)
                .padding(.top, isWindowFullScreen ? 3 : 0)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(
            WorkspaceKeyboardWindowAnchor(reference: keyboardWindowReference)
                .frame(width: 0, height: 0)
        )
        .environment(\.workspacePalette, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .preference(
            key: ReaderToolbarCollapsedPreferenceKey.self,
            value: store.isReaderImmersive && !isThemePopoverPresented
        )
        .onAppear {
            AexusWorkspaceBootstrap.register()
            lastNonReviewViewMode = activeViewMode
            rememberVisibleSynthesis(activeViewMode)
            installWorkspaceKeyboardMonitor()
        }
        .onDisappear {
            removeWorkspaceKeyboardMonitor()
            isThemePopoverPresented = false
            isPageJumpPresented = false
        }
        .onReceive(store.$uiPresentationRequest) { request in
            guard let request else { return }
            Task { @MainActor in
                guard store.uiPresentationRequest?.id == request.id,
                      handleWorkspacePresentationRequest(request) else { return }
                if store.uiPresentationRequest?.id == request.id {
                    store.uiPresentationRequest = nil
                }
            }
        }
        .onChange(of: activeViewMode) { _, mode in
            lastNonReviewViewMode = mode
            rememberVisibleSynthesis(mode)
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            lastNonReviewViewMode = activeViewMode
            rememberVisibleSynthesis(activeViewMode)
            isThemePopoverPresented = false
            isPageJumpPresented = false
        }
        .dropDestination(for: URL.self) { urls, _ in
            let validURLs = urls.filter(\.isFileURL)
            guard let studySetID = activeStudyRouteID, !validURLs.isEmpty else { return false }
            let pkgExts = LibraryImportExportCoordinator.supportedPackageExtensions
            let onlyPackages = validURLs.allSatisfy { pkgExts.contains($0.pathExtension.lowercased()) }
            if onlyPackages, validURLs.count == 1, let pkgURL = validURLs.first {
                if let imported = LibraryImportExportCoordinator.importNotebookPackage(
                    from: pkgURL,
                    intoFolderID: store.selectedFolderID,
                    store: store
                ) {
                    store.reloadAll()
                    imported.open(in: store)
                    store.showToast("已导入：\(imported.title)")
                    return true
                }
                return false
            }
            LibraryImportExportCoordinator.handleIncomingURLs(
                validURLs,
                store: store,
                targetFolderID: store.selectedFolderID,
                attachToStudySetID: studySetID
            )
            return true
        }
    }

    @MainActor
    private func handleWorkspacePresentationRequest(_ request: AexusUIPresentationRequest) -> Bool {
        guard let studySetID = activeStudyRouteID,
              request.studySetID == nil || request.studySetID == studySetID else { return false }

        switch request.surface {
        case .appearance:
            if request.isPresented {
                isPageJumpPresented = false
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = false
            }
            isThemePopoverPresented = request.isPresented
        case .studyNavigator:
            if request.isPresented {
                isThemePopoverPresented = false
                isPageJumpPresented = false
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = false
                store.isReaderImmersive = false
            }
            store.isStudyNavigatorOpen = request.isPresented
        case .omniSearch:
            if request.isPresented {
                isThemePopoverPresented = false
                isPageJumpPresented = false
                store.isShortcutHUDPresented = false
            }
            store.isOmniSearchPresented = request.isPresented
        default:
            return false
        }
        return true
    }

    private func rememberVisibleSynthesis(_ mode: StudyViewMode) {
        guard let studySetID = activeStudyRouteID else { return }
        let usesOutline: Bool
        switch mode {
        case .splitDocAndOutline, .outlineOnly: usesOutline = true
        case .splitDocAndMindMap, .mindMapOnly: usesOutline = false
        case .docOnly, .reviewMode: return
        }
        if synthesisWasOutlineByStudy[studySetID] != usesOutline {
            synthesisWasOutlineByStudy[studySetID] = usesOutline
        }
    }

    private var prefersOutlineWhenRevealed: Bool {
        guard let studySetID = activeStudyRouteID else { return false }
        return synthesisWasOutlineByStudy[studySetID] ?? false
    }

    private func toggleStudyDocumentPane() {
        rememberVisibleSynthesis(activeViewMode)
        readerToggleStudyDocumentPane(in: store, prefersOutline: prefersOutlineWhenRevealed)
    }

    private func toggleStudySynthesisPane() {
        rememberVisibleSynthesis(activeViewMode)
        readerToggleStudySynthesisPane(in: store, prefersOutline: prefersOutlineWhenRevealed)
    }

    // MARK: - Complete Keyboard Flow Router

    private func installWorkspaceKeyboardMonitor() {
        guard keyEventMonitor == nil else { return }
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard activeStudyRouteID != nil,
                  let ownerWindow = keyboardWindowReference.window,
                  event.window === ownerWindow,
                  ownerWindow.isKeyWindow,
                  ownerWindow.attachedSheet == nil,
                  NSApp.modalWindow == nil else {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            if let editor = event.window?.firstResponder as? NSTextView,
               editor.hasMarkedText() {
                return event
            }

            if store.isOmniSearchPresented || store.isShortcutHUDPresented {
                if flags == [.command, .shift] && chars == "f" {
                    store.isShortcutHUDPresented = false
                    store.isOmniSearchPresented = true
                    return nil
                }
                if flags == [.command] && chars == "k" {
                    store.isShortcutHUDPresented = false
                    store.isOmniSearchPresented.toggle()
                    return nil
                }
                if flags == [.command] && chars == "/" {
                    store.isOmniSearchPresented = false
                    store.isShortcutHUDPresented.toggle()
                    return nil
                }
                return event
            }

            if StudyMindMapWorkspace.ownsFocus(in: ownerWindow) {
                let workspaceJump = flags == [.control] && ["1", "2", "3", "4", "5", "6"].contains(chars)
                let workspaceSearch = (flags == [.command] && ["k", "/"].contains(chars))
                    || (flags == [.command, .shift] && chars == "f")
                if !workspaceJump && !workspaceSearch { return event }
            }

            if let responder = event.window?.firstResponder as? NSTextView, responder.isEditable {
                if flags == [.command, .shift] && chars == "f" {
                    store.isShortcutHUDPresented = false
                    store.isOmniSearchPresented = true
                    return nil
                }
                if flags == [.command] && chars == "k" {
                    store.isShortcutHUDPresented = false
                    store.isOmniSearchPresented = true
                    return nil
                }
                return event
            }

            // Unified Undo / Redo (⌘Z / ⇧⌘Z)
            if flags == [.command] && chars == "z" {
                if ReaderAnnotationSessionController.shared.canUnifiedUndo(in: store) {
                    ReaderAnnotationSessionController.shared.unifiedUndo(in: store)
                    return nil
                }
            }
            if flags == [.command, .shift] && chars == "z" {
                if ReaderAnnotationSessionController.shared.canUnifiedRedo(in: store) {
                    ReaderAnnotationSessionController.shared.unifiedRedo(in: store)
                    return nil
                }
            }

            // Cycle 5 Aexus Reader Eye-Care Themes (⇧⌘T)
            if flags == [.command, .shift] && chars == "t" {
                store.cycleTheme()
                return nil
            }

            // View Mode Shortcuts (⌃1 .. ⌃6)
            if flags == [.control] {
                switch chars {
                case "1":
                    store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                    return nil
                case "2":
                    store.updateActiveStudySet { $0.viewMode = .docOnly }
                    return nil
                case "3":
                    store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
                    return nil
                case "4":
                    store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                    return nil
                case "5":
                    store.updateActiveStudySet { $0.viewMode = .outlineOnly }
                    return nil
                case "6":
                    readerBeginReview(in: store)
                    return nil
                default:
                    break
                }
            }

            // Reading Jump Back / Forward (⌘[ / ⌘])
            if flags == [.command] && chars == "[" {
                if store.canNavigateReadingBack {
                    store.navigateReadingBack()
                    return nil
                }
            }
            if flags == [.command] && chars == "]" {
                if store.canNavigateReadingForward {
                    store.navigateReadingForward()
                    return nil
                }
            }

            // ⌘0: Pure MindMap mode -> fit canvas to all cards; Document modes -> toggle Left TOC / Bookmarks Drawer
            if flags == [.command] && chars == "0" {
                if activeViewMode == .mindMapOnly {
                    store.triggerMindMapFitAll()
                    store.showToast("已缩放适应全图")
                } else {
                    readerToggleStudyPageFinder(in: store)
                }
                return nil
            }

            // ⌘M: Merge selected MindMap / Outline cards (NEVER trigger macOS Window Minimize!)
            if flags == [.command] && chars == "m" {
                if store.selectedNodeIDs.count >= 2 {
                    let orderedSelected = store.nodes.filter { store.selectedNodeIDs.contains($0.id) }
                    if let plan = AdvancedMindMapLayoutEngine.resolveSafeMergePlan(
                        selectedIDs: orderedSelected.map(\.id),
                        preferredTargetID: store.focusedNodeID,
                        in: store.nodes
                    ), !plan.sourceIDs.isEmpty {
                        store.recordUndoSnapshot("合并卡片")
                        store.mergeNodes(sourceIDs: plan.sourceIDs, intoTargetID: plan.targetID)
                    } else {
                        store.showToast("请按住 ⌘/⇧ 选中至少 2 张独立卡片再合并")
                    }
                } else {
                    store.showToast("请按住 ⌘/⇧ 选中至少 2 张卡片再合并")
                }
                return nil
            }

            // ⌥⌘G: Create MindMap Summary Frame (keeping ⇧⌘G strictly for Find Previous!)
            if flags == [.command, .option] && chars == "g" {
                store.recordUndoSnapshot("新建脑图框")
                let memberIDs: [String]
                if !store.selectedNodeIDs.isEmpty {
                    memberIDs = Array(store.selectedNodeIDs)
                } else if let fid = store.focusedNodeID {
                    memberIDs = [fid]
                } else {
                    memberIDs = []
                }
                store.createFrame(title: "分组总结", nodeIDs: memberIDs, colorIndex: store.activeColorIndex)
                store.showToast("已创建脑图框")
                return nil
            }

            // Global Workspace Excerpt / Vision OCR / Cloze (`⌘E` / `⇧⌘O` / `⇧⌘C` — works across Split, `⌃3` MindMapOnly & `⌃5` OutlineOnly!)
            if flags == [.command] && chars == "e" {
                ReaderAnnotationShortcutHotkeysView.performQuickExcerpt(store: store, session: .shared)
                return nil
            }
            if flags == [.command, .shift] && chars == "o" {
                ReaderAnnotationShortcutHotkeysView.performVisionOCR(store: store, session: .shared)
                return nil
            }
            if flags == [.command, .shift] && chars == "c" {
                ReaderAnnotationShortcutHotkeysView.performQuickCloze(store: store, session: .shared)
                return nil
            }

            // Toggle Collapsed Immersive Top Bar (⌃⌘T)
            if flags == [.command, .control] && chars == "t" {
                withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.snappySpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                    store.isReaderImmersive.toggle()
                }
                return nil
            }

            // Toggle Card Inspector (⌥⌘I)
            if flags == [.command, .option] && chars == "i" {
                withAnimation(AexusTokens.Motion.resolve(WorkspaceMotion.panelSpring, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) {
                    if store.isCardInspectorOpen && !store.isReaderImmersive {
                        store.isCardInspectorOpen = false
                    } else {
                        // Match the visible canvas/outline selection before a stale editor target.
                        let visibleNodes = store.visibleMindMapNodes
                        if let node = visibleNodes.first(where: { $0.id == store.focusedNodeID })
                            ?? visibleNodes.first(where: { store.selectedNodeIDs.contains($0.id) })
                            ?? visibleNodes.first(where: { $0.id == store.editingNodeID })
                            ?? visibleNodes.first {
                            store.editingNodeID = node.id
                            store.focusedNodeID = node.id
                            store.isReaderImmersive = false
                            store.isCardInspectorOpen = true
                        }
                    }
                }
                return nil
            }

            // Toggle Research & Dictionary Drawer (⇧⌘D)
            if flags == [.command, .shift] && chars == "d" {
                readerToggleStudyResearchDrawer(in: store)
                return nil
            }

            // Toggle Recall Mask Mode (⇧⌘M)
            if flags == [.command, .shift] && chars == "m" {
                store.recallMaskEnabled.toggle()
                store.showToast(store.recallMaskEnabled ? "已开启遮挡荧光笔回忆模式" : "已关闭遮挡荧光笔回忆模式")
                return nil
            }

            // Toggle Bi-Document Comparison View (⌥⌘S — Native Shortcut)
            if flags == [.command, .option] && chars == "s" {
                if !readerToggleDocumentComparison(in: store) {
                    store.showToast("请先关联另一篇文档以开启双文对照")
                }
                return nil
            }

            // Aexus Reader Shift+Key Workspace Toggles (only when no text field is active)
            if flags == [.shift], !(event.window?.firstResponder is NSText) {
                switch chars {
                case "d":
                    toggleStudyDocumentPane()
                    return nil
                case "m":
                    toggleStudySynthesisPane()
                    return nil
                case "f":
                    readerBeginReview(in: store)
                    return nil
                case "s":
                    readerToggleStudyResearchDrawer(in: store)
                    return nil
                case "z":
                    store.recallMaskEnabled.toggle()
                    return nil
                default:
                    break
                }
            }

            // Quick Go-To-Page Popover (⌘G)
            if flags == [.command] && chars == "g" && !ReaderEngineBridgeRegistry.shared.isFindBarPresented {
                if store.activeDocument != nil {
                    if store.isReaderImmersive { store.isReaderImmersive = false }
                    isPageJumpPresented.toggle()
                    return nil
                }
            }

            // Global Search (⌘K / ⇧⌘F)
            if (flags == [.command] && chars == "k") || (flags == [.command, .shift] && chars == "f") {
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented.toggle()
                return nil
            }

            // Shortcut Guide (⌘/)
            if flags == [.command] && chars == "/" {
                store.isOmniSearchPresented = false
                store.isShortcutHUDPresented.toggle()
                return nil
            }

            // Jump Back to PDF Source of Focused Node (⌘L)
            if flags == [.command] && chars == "l" {
                if let nid = store.focusedNodeID ?? store.editingNodeID {
                    store.jumpToPDFSource(ofNodeID: nid)
                    return nil
                }
            }

            // Escape closes active popovers / drawers cleanly
            if event.keyCode == 53 && flags.isEmpty {
                if isPageJumpPresented {
                    isPageJumpPresented = false
                    return nil
                }
                if isThemePopoverPresented {
                    isThemePopoverPresented = false
                    return nil
                }
                if store.isReaderImmersive {
                    store.isReaderImmersive = false
                    return nil
                }
                if store.isStudyNavigatorOpen {
                    store.isStudyNavigatorOpen = false
                    return nil
                }
                if store.isCardInspectorOpen {
                    store.isCardInspectorOpen = false
                    return nil
                }
                if store.isResearchDrawerOpen {
                    store.isResearchDrawerOpen = false
                    return nil
                }
                if store.focusedBranchNodeID != nil {
                    store.focusedBranchNodeID = nil
                    return nil
                }
            }

            return event
        }
    }

    private func removeWorkspaceKeyboardMonitor() {
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
    }

    // MARK: - Interactive Export & Import Workflows

    private func runInteractiveExport(format: ExportFormatKind) {
        guard let studySetID = activeStudyRouteID,
              let ss = store.database.getStudySet(id: studySetID),
              !ss.isTrashed else { return }

        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        let safeTitle = ss.title
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let ext: String
        switch format {
        case .markdown: ext = "md"
        case .annotatedPDF: ext = "pdf"
        case .anki: ext = "apkg"
        case .opml: ext = "opml"
        case .openStudyPkg: ext = "opkg"
        case .png: ext = "png"
        case .svg: ext = "svg"
        }
        savePanel.nameFieldStringValue = "\(safeTitle).\(ext)"
        savePanel.title = "导出学习集 — \(format.displayTitle)"

        guard savePanel.runModal() == .OK, let destURL = savePanel.url else { return }

        do {
            // Generate only after the destination has been accepted. The export
            // owns the captured study ID even if navigation changes during the panel.
            if format == .anki && store.database.listFlashcards(studySetID: ss.id).isEmpty {
                _ = try ReviewEngineServices.generateFlashcards(studySetID: ss.id, database: store.database)
                if activeStudyRouteID == ss.id,
                   let currentStudySet = store.database.getStudySet(id: ss.id),
                   !currentStudySet.isTrashed {
                    store.reloadActiveStudySetContents(for: currentStudySet)
                }
            }
            let finalURL: URL
            if let handler = ReviewEngineBridgeRegistry.shared.customExportHandler {
                finalURL = try handler(format, ss.id, destURL, store.database)
            } else {
                finalURL = try ExportCoordinator.export(
                    format: format,
                    studySetID: ss.id,
                    destinationURL: destURL,
                    database: store.database
                )
            }
            store.showToast("已导出：\(finalURL.lastPathComponent)")
        } catch {
            store.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    private func runInteractivePackageImport() {
        guard let sourceStudySetID = activeStudyRouteID else { return }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.title = "导入学习集包 (.marginnotes / .marginpkg / .opml)"
        var allowed: [UTType] = [.json, .xml, .data, .zip]
        for ext in ["marginnotes", "marginpkg", "opml", "mm"] {
            if let t = UTType(filenameExtension: ext) {
                allowed.append(t)
            }
        }
        openPanel.allowedContentTypes = allowed

        guard openPanel.runModal() == .OK,
              activeStudyRouteID == sourceStudySetID,
              let srcURL = openPanel.url else { return }

        if let imported = LibraryImportExportCoordinator.importNotebookPackage(
            from: srcURL,
            intoFolderID: store.selectedFolderID,
            store: store
        ) {
            store.reloadAll()
            imported.open(in: store)
            store.showToast("已导入：\(imported.title)")
        }
    }

    public static func writeSummaryPDF(studySet: StudySet, nodes: [MindMapNode], to url: URL) throws {
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              var mediaBox = Optional(pageRect),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "AexusExport", code: 10, userInfo: [NSLocalizedDescriptionKey: "无法创建 PDF 上下文"])
        }
        ctx.beginPDFPage(nil)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: AexusTokens.FontSize.libraryHeaderTitle),
            .foregroundColor: AexusTokens.readerPaperInk(for: .lightWhite).nsColor
        ]
        (studySet.title as NSString).draw(at: NSPoint(x: 48, y: 780), withAttributes: titleAttrs)
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: AexusTokens.FontSize.caption),
            .foregroundColor: AexusTokens.palette(for: .lightWhite).secondaryText.nsColor
        ]
        var cursorY: CGFloat = 748
        for node in nodes.prefix(32) where cursorY > 56 {
            ("• \(node.title)" as NSString).draw(at: NSPoint(x: 52, y: cursorY), withAttributes: bodyAttrs)
            cursorY -= 20
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        try (pdfData as Data).write(to: url, options: .atomic)
    }

}

// Each workspace monitor receives events only from the window that hosts it.
@MainActor
final class WorkspaceKeyboardWindowReference: ObservableObject {
    weak var window: NSWindow?
}

@MainActor
struct WorkspaceKeyboardWindowAnchor: NSViewRepresentable {
    let reference: WorkspaceKeyboardWindowReference

    func makeNSView(context: Context) -> WindowAnchorView {
        let view = WindowAnchorView(frame: .zero)
        view.reference = reference
        return view
    }

    func updateNSView(_ nsView: WindowAnchorView, context: Context) {
        nsView.reference = reference
        reference.window = nsView.window
    }

    final class WindowAnchorView: NSView {
        weak var reference: WorkspaceKeyboardWindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}

// MARK: - Aexus Reader Immersive Floating Top Capsule (`ImmersiveNavCapsuleController` 32pt, 5-Theme Pure)

private struct ReaderCollapsedFloatingStudyPillView: View {
    @ObservedObject var store: AexusWorkspaceStore
    let onExpandToolbar: () -> Void
    let onCloseStudySet: () -> Void
    let onExportFormat: (ExportFormatKind) -> Void

    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        HStack(spacing: 0) {
            pillIconButton(tooltip: "返回学习集") {
                onCloseStudySet()
            } icon: {
                ReaderIcon(.homeHouse, size: 16.5, lineWidth: 1.55)
            }

            pillDivider

            pillIconButton(tooltip: "展开完整学习集工具栏 (⌃⌘T)") {
                onExpandToolbar()
            } icon: {
                ReaderIcon(.collapseDiagonalArrows, size: 15.5, lineWidth: 1.52)
            }

            pillDivider

            pillIconButton(tooltip: "学习集、文档与脑图导航") {
                readerToggleStudyNavigator(in: store)
            } icon: {
                ReaderIcon(.sidebarToggleWithMenu, size: 16.5, lineWidth: 1.52)
            }

            pillDivider

            ReaderCustomPopoverButton(
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 220,
                sections: {
                    var docItems = store.mountedDocuments.map { doc in
                        ReaderPopoverMenuItem(
                            id: doc.id,
                            title: doc.title,
                            iconKind: .singleDocument,
                            isSelected: store.activeDocument?.id == doc.id
                        ) {
                            readerSelectPrimaryDocument(doc, in: store)
                            readerRevealDocumentPane(in: store)
                        }
                    }
                    docItems.append(ReaderPopoverMenuItem(
                        id: "import-doc",
                        title: "导入文档…",
                        iconKind: .importDocument
                    ) {
                        LibraryImportExportCoordinator.presentImportPanel(
                            store: store,
                            intoFolderID: store.selectedFolderID,
                            attachToStudySetID: store.activeStudySet?.id
                        )
                    })
                    let modeItems = [
                        ReaderPopoverMenuItem(id: "doc-only", title: "纯阅读视图", iconKind: .singleDocument) {
                            store.updateActiveStudySet { $0.viewMode = .docOnly }
                        },
                        ReaderPopoverMenuItem(id: "page-finder", title: "书页查找：目录、缩略图、书签、标注与卡片", iconKind: .listView) {
                            readerToggleStudyPageFinder(in: store)
                        }
                    ]
                    return [
                        ReaderPopoverMenuSection(id: "docs", title: "关联文档", items: docItems),
                        ReaderPopoverMenuSection(id: "mode", title: "阅读模式", items: modeItems)
                    ]
                }
            ) {
                HStack(spacing: 3) {
                    ReaderIcon(.singleDocument, size: 15.5, lineWidth: 1.52)
                    ReaderIcon(.chevronDown, size: 8.5, lineWidth: 1.42)
                        .opacity(0.75)
                }
                .foregroundStyle(palette.primaryText.color)
                .frame(width: 42, height: 28)
            }
            .fixedSize()
            .accessibilityLabel("切换文档与阅读视图")
            .help("切换文档与阅读视图")

            pillDivider

            ReaderCustomPopoverButton(
                palette: palette,
                arrowEdge: .bottom,
                minWidth: 210,
                sections: {
                    let viewItems = [
                        ReaderPopoverMenuItem(id: "split-mm", title: "脑图与文档分屏", iconKind: .studySegmentMindMap) {
                            store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                        },
                        ReaderPopoverMenuItem(id: "split-out", title: "大纲与文档分屏", iconKind: .outlineHierarchy) {
                            store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                        },
                        ReaderPopoverMenuItem(id: "mm-only", title: "纯脑图全屏", iconKind: .studySegmentMindMap) {
                            store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
                        },
                        ReaderPopoverMenuItem(id: "review", title: "复习卡片组", iconKind: .studySegmentReview) {
                            readerBeginReview(in: store)
                        }
                    ]
                    let oriItems = SplitOrientation.allCases.map { ori in
                        ReaderPopoverMenuItem(
                            id: ori.rawValue,
                            title: ori.readerShortTitle,
                            isSelected: store.activeStudySet?.splitOrientation == ori
                        ) {
                            readerApplySplitOrientation(ori, in: store)
                        }
                    }
                    let exportItems = [ExportFormatKind.annotatedPDF, .markdown, .opml, .anki, .png, .svg, .openStudyPkg].map { fmt in
                        ReaderPopoverMenuItem(id: fmt.rawValue, title: fmt.displayTitle) {
                            onExportFormat(fmt)
                        }
                    }
                    return [
                        ReaderPopoverMenuSection(id: "views", title: "学习集视图", items: viewItems),
                        ReaderPopoverMenuSection(id: "split", title: "四向切分排列", items: oriItems),
                        ReaderPopoverMenuSection(id: "export", title: "导出", items: exportItems)
                    ]
                }
            ) {
                HStack(spacing: 3) {
                    ReaderIcon(.studySegmentMindMap, size: 15.5, lineWidth: 1.52)
                    ReaderIcon(.chevronDown, size: 8.5, lineWidth: 1.42)
                        .opacity(0.75)
                }
                .foregroundStyle(palette.primaryText.color)
                .frame(width: 42, height: 28)
            }
            .fixedSize()
            .accessibilityLabel("脑图、大纲与切分模式")
            .help("脑图、大纲与切分模式")

            pillDivider

            StudyLinkModeMenu(store: store)

            pillDivider

            pillIconButton(tooltip: "搜索学习集 (⌘K)") {
                store.isShortcutHUDPresented = false
                store.isOmniSearchPresented = true
            } icon: {
                ReaderIcon(.search, size: 15.5, lineWidth: 1.52)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.floatingBarBackground.color)
                .readerShadow(AexusTokens.Elevation.floatingHUD(isDark: palette.isDark))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
        )
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(palette.divider.color)
            .frame(width: AexusTokens.Stroke.hairline, height: 14)
            .padding(.horizontal, 2)
    }

    private func pillIconButton<Icon: View>(
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 34, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, cornerRadius: 6, horizontalPadding: 0, height: 28))
        .accessibilityLabel(tooltip)
        .help(tooltip)
    }
}
