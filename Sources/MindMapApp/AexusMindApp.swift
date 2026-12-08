import SwiftUI
import AppKit
import Combine
import MindMapCore
import MindMapCodec
import MindMapUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var documents: WorkspaceDocuments?
    private var liveSession: WorkspaceDocumentLiveSession?
    private var pendingURLs: [URL] = []
    private var drainingPendingURLs = false
    private var pendingURLRetry: Task<Void, Never>?
    private var serverStarted = false
    private var shortcutMonitor: Any?
    fileprivate let commandState = AppCommandState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        let isHeadless = env["AEXUS_HEADLESS_TEST"] == "1"
            || args.contains("--headless")
            || args.contains("--ui-snapshot")
            || args.contains("ui-snapshot")
        NSApp.setActivationPolicy(isHeadless ? .prohibited : .regular)
        if isHeadless {
            for win in NSApp.windows {
                win.alphaValue = 0.0
                win.ignoresMouseEvents = true
                win.orderOut(nil)
            }
        }
        AexusAppearancePreferences.applySavedAppearance()
        // Finder/Dock owns normal activation. A background launch must not take
        // focus from the user's current application.
    }

    func bind(_ documents: WorkspaceDocuments) {
        if self.documents !== documents || liveSession == nil {
            self.documents = documents
            liveSession = WorkspaceDocumentLiveSession(
                documents: documents,
                gesture: { [weak documents] in
                    try NativeInteraction.perform($0, store: $1, documents: documents)
                },
                capture: { try NativeInteraction.capture($0) }
            )
        }
        installShortcutMonitor()
        drainPendingURLs()

        guard !serverStarted else { return }
        do {
            try LiveIPC.serve { [weak self] request in
                guard let self else { return .init(ok: false, message: "Application closed") }
                return await self.handle(request)
            }
            serverStarted = true
        } catch {
            NSLog("Aexus IPC: %@", error.localizedDescription)
        }
    }

    private func installShortcutMonitor() {
        guard shortcutMonitor == nil else { return }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let documents = self.documents, let app = NSApp,
                      let window = event.window ?? app.keyWindow,
                      app.keyWindow === window, documents.isKeyWorkspace else { return false }
                if window.attachedSheet == nil, window.sheetParent == nil, app.modalWindow == nil,
                   self.performFileShortcut(event, documents: documents) { return true }
                return WorkspaceDocumentKeyboardRouting.performShortcut(
                    event, in: window, documents: documents
                )
            }
            return handled ? nil : event
        }
    }

    private func performFileShortcut(_ event: NSEvent, documents: WorkspaceDocuments) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let action: String
        switch (flags, key) {
        case (.command, "n"): action = "new"
        case ([.command, .shift], "n"): action = "new-blank"
        case (.command, "o"): action = "open"
        case (.command, "s"): action = "save"
        case ([.command, .shift], "s"): action = "saveAs"
        case (.command, "f"): action = "find"
        case (.command, "1"): action = "show-map"
        case (.command, "2"): action = "show-outline"
        case (.command, "3"): action = "show-tasks"
        case (.command, "4"): action = "show-code"
        case (.command, "z"), ([.command, .shift], "z"):
            if let store = documents.activeStore {
                if let window = event.window,
                   WorkspaceKeyboardRouting.performShortcut(event, in: window, store: store) { return true }
                WorkspaceInputCommit.changeHistory(redo: flags.contains(.shift), store: store)
            }
            return true
        default: return false
        }
        if !event.isARepeat { documents.routeAction(action) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        commandState.stop()
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        pendingURLRetry?.cancel()
        pendingURLRetry = nil
        pendingURLs.removeAll()
        liveSession = nil
        documents = nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Every batch uses the same FIFO, including arrivals during input commit.
        // A nested Finder callback appends; it never enters another document load.
        pendingURLs.append(contentsOf: urls)
        drainPendingURLs()
    }

    private func mustDeferPendingOpen(_ documents: WorkspaceDocuments) -> Bool {
        if documents.isPerformingDocumentOperation { return true }
        let store = documents.activeStore ?? documents.commandStore
        let window = WorkspaceInputCommit.hostWindow(store: store)
        if window?.attachedSheet != nil || window?.sheetParent != nil || NSApp?.modalWindow != nil {
            return true
        }
        return WorkspaceInputCommit.activeTextEditor(in: window, store: store)?.hasMarkedText() == true
    }

    private func retryPendingURLsLater() {
        guard !pendingURLs.isEmpty, pendingURLRetry == nil else { return }
        // One cancellable deferred attempt is enough while a dialog or marked
        // text is active. It does not spin a run loop or activate any window.
        pendingURLRetry = Task { @MainActor [weak self] in
            do { try await Task<Never, Never>.sleep(nanoseconds: 250_000_000) }
            catch { return }
            guard let self else { return }
            self.pendingURLRetry = nil
            self.drainPendingURLs()
        }
    }

    private func drainPendingURLs() {
        guard !drainingPendingURLs, let documents, !pendingURLs.isEmpty else { return }
        guard !mustDeferPendingOpen(documents) else {
            retryPendingURLsLater()
            return
        }
        pendingURLRetry?.cancel()
        pendingURLRetry = nil
        drainingPendingURLs = true
        defer { drainingPendingURLs = false }

        while let url = pendingURLs.first {
            guard !mustDeferPendingOpen(documents) else {
                retryPendingURLsLater()
                return
            }
            do {
                // Keep the head queued until opening succeeds. Reentrant Finder
                // batches only append and are handled by this same drain.
                try documents.open(url)
                if pendingURLs.first == url { pendingURLs.removeFirst() }
            } catch {
                if mustDeferPendingOpen(documents) || WorkspaceInputCommit.isCompositionInProgress(error) {
                    retryPendingURLsLater()
                    return
                }
                // A missing or invalid file must not block later valid files.
                if pendingURLs.first == url { pendingURLs.removeFirst() }
                documents.presentError(error)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quit must resolve every retained document, including those on Home.
        // The controller preserves the collection if any document cancels.
        documents?.prepareToTerminate() == false ? .terminateCancel : .terminateNow
    }

    // Closing a document or its last window never terminates the application.
    // The permanent document shell returns to Home; Quit remains explicit.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func handle(_ request: LiveRequest) -> LiveResponse {
        guard let liveSession else { return .init(ok: false, message: "Workspace is not ready") }
        return liveSession.handle(request)
    }
}

/// Native focus, document selection and text undo change independently.
/// Keep menu validation current without polling or an UndoManager checkpoint loop.
@MainActor fileprivate final class AppCommandState: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    private weak var documents: WorkspaceDocuments?
    private weak var observedWindow: NSWindow?
    private var documentObservation: AnyCancellable?
    private weak var observedStore: MindStore?
    private var storeObservation: AnyCancellable?
    private var refreshScheduled = false
    private var responderObservation: NSKeyValueObservation?
    private var notifications: AnyCancellable?
    private var started = false

    func start(documents: WorkspaceDocuments) {
        if self.documents !== documents || documentObservation == nil {
            self.documents = documents
            documentObservation = documents.objectWillChange.sink { [weak self] _ in
                // objectWillChange precedes the new active ID and Home state.
                self?.scheduleRefresh()
            }
        }
        guard !started else { refresh(); return }
        started = true
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
            NSWindow.willCloseNotification,
            NSText.didBeginEditingNotification, NSText.didChangeNotification, NSText.didEndEditingNotification,
            NSControl.textDidBeginEditingNotification, NSControl.textDidChangeNotification,
            NSControl.textDidEndEditingNotification,
            .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange
        ]
        notifications = Publishers.MergeMany(names.map {
            NotificationCenter.default.publisher(for: $0)
        }).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleRefresh() }
        }
        refresh()
    }

    func stop() {
        started = false
        notifications = nil
        documentObservation = nil
        storeObservation = nil
        observedStore = nil
        refreshScheduled = false
        responderObservation?.invalidate()
        responderObservation = nil
        observedWindow = nil
        documents = nil
    }

    /// A native edit or one model transaction can publish several changes in
    /// one turn. Validate menus once, after all associated values have settled.
    private func scheduleRefresh() {
        guard started, !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func observeActiveStore() {
        let store = documents?.activeStore
        guard observedStore !== store else { return }
        observedStore = store
        storeObservation = nil
        guard let store else { return }
        // Only dependencies of command predicates are observed. Camera, find
        // text, branch focus and minimap changes never invalidate menu state.
        let changes: [AnyPublisher<Void, Never>] = [
            store.$revision.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            store.$selection.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            store.$editingID.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            store.$sheetIndex.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            store.$workspaceMode.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        ]
        storeObservation = Publishers.MergeMany(changes).sink { [weak self] in
            self?.scheduleRefresh()
        }
    }

    private func refresh() {
        guard started else { return }
        observeActiveStore()
        let window = NSApp?.keyWindow ?? NSApp?.mainWindow
        if observedWindow !== window {
            responderObservation?.invalidate()
            observedWindow = window
            responderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.scheduleRefresh() }
            }
        }
        revision &+= 1
    }
}

/// Observe menu predicates independently of the window view hierarchy.
/// Selection and text-undo changes do not rebuild Home or the document strip.
@MainActor private struct AexusMenuCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var documents: WorkspaceDocuments
    @ObservedObject var commandState: AppCommandState

    private var store: MindStore { documents.commandStore }
    private var hasDocument: Bool { documents.isKeyWorkspace && !documents.isHome && documents.activeStore != nil }
    private func action(_ name: String) {
        guard documents.isKeyWorkspace else { return }
        documents.routeAction(name)
    }
    private var textEditor: NSTextView? {
        WorkspaceInputCommit.activeTextEditor(store: store)
    }
    private var canEditMap: Bool {
        hasDocument && WorkspaceInputCommit.allowsStructuralCommands(store: store)
    }
    private var canZoomCanvas: Bool {
        hasDocument && WorkspaceKeyboardRouting.canZoom(store: store)
    }
    private func zoom(_ name: String) {
        guard canZoomCanvas else { return }
        action(name)
    }
    private var hasTopicSelection: Bool { canEditMap && store.selectedTopic != nil }
    private var canAddParent: Bool {
        guard hasTopicSelection, let id = store.selectedID else { return false }
        return id != store.sheet.root.id
    }
    private var canRelate: Bool {
        hasTopicSelection && (store.selection.count >= 2 || !store.selection.contains(store.sheet.root.id))
    }
    private var canCollapse: Bool { hasTopicSelection && !(store.selectedTopic?.children.isEmpty ?? true) }
    private var canUndo: Bool {
        (textEditor != nil || canEditMap) && WorkspaceInputCommit.canChangeHistory(redo: false, store: store)
    }
    private var canRedo: Bool {
        (textEditor != nil || canEditMap) && WorkspaceInputCommit.canChangeHistory(redo: true, store: store)
    }
    private var canSwitchDocuments: Bool {
        documents.isKeyWorkspace && !documents.documents.isEmpty && (documents.isHome || documents.documents.count > 1)
    }

    private func changeHistory(redo: Bool) {
        guard textEditor != nil || canEditMap else { return }
        WorkspaceInputCommit.changeHistory(redo: redo, store: store)
    }

    private func editMap(_ mutation: (MindStore) -> Void) {
        guard canEditMap, let active = documents.activeStore else { return }
        do { try WorkspaceInputCommit.commit(store: active) }
        catch { documents.presentError(error); return }
        // Committing a native field may drain the run loop. Never apply a stale
        // menu operation to a newly selected document after that boundary.
        guard !documents.isHome, documents.activeStore === active else { return }
        mutation(active)
    }

    var body: some Commands {
        let _ = commandState.revision
        CommandMenu("脑图文件") {
            Button("打开脑图工作区") { openWindow(id: MindMapFileScene.windowID) }
            Divider()
            Group {
            Button("首页") { action("home") }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Button("从模板新建…") { action("new") }.keyboardShortcut("n")
            Button("新建空白脑图") { action("new-blank") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("新建画布") { action("new-sheet") }
                .keyboardShortcut("t", modifiers: .command).disabled(!hasDocument)
            Button("结构示例") { action("showcase") }
            Button("从模板添加画布…") { action("template-sheet") }.disabled(!hasDocument)
            Divider()
            Button("打开…") { action("open") }.keyboardShortcut("o")
            Menu("打开最近使用") {
                if documents.recentDocuments.isEmpty {
                    Text("无最近脑图")
                } else {
                    ForEach(documents.recentDocuments.prefix(10), id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            do { _ = try documents.open(url) }
                            catch { documents.presentError(error) }
                        }
                    }
                    Divider()
                    Button("清除菜单") { documents.clearRecents() }
                }
            }
            Divider()
            Button("关闭标签页") { documents.closeKeyWindowOrActiveDocument() }
                .keyboardShortcut("w", modifiers: .command)
            Button("保存") { action("save") }.keyboardShortcut("s").disabled(!hasDocument)
            Button("存储为…") { action("saveAs") }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("导入…") { action("import") }
            Button("导出…") { action("export") }
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("打印…") { action("print") }
                .keyboardShortcut("p", modifiers: .command).disabled(!hasDocument)
            }
            .disabled(!documents.isKeyWorkspace)
        }
        CommandMenu("脑图文件编辑") {
            Button("撤销") { changeHistory(redo: false) }
                .keyboardShortcut("z").disabled(!canUndo)
            Button("重做") { changeHistory(redo: true) }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!canRedo)
            Divider()
            Button("复制主题") { action("duplicate") }
                .keyboardShortcut("d", modifiers: .command).disabled(!hasTopicSelection)
            Button("拷贝样式") { action("copy-style") }
                .keyboardShortcut("c", modifiers: [.command, .option]).disabled(!hasTopicSelection)
            Button("粘贴样式") { action("paste-style") }
                .keyboardShortcut("v", modifiers: [.command, .option]).disabled(!hasTopicSelection || store.copiedStyle == nil)
            Divider()
            Menu("拷贝为") {
                Button("拷贝为 Markdown") { action("copy-markdown") }
                Button("拷贝为 Mermaid") { action("copy-mermaid") }
                Divider()
                Button("拷贝为 PNG 图片 (2×)") { action("copy-png") }
                    .keyboardShortcut("c", modifiers: [.command, .shift, .option])
                Button("拷贝为透明 PNG (2×)") { action("copy-png-transparent") }
                Button("拷贝为 SVG") { action("copy-svg") }
            }
            .disabled(!hasDocument)
            Button("从 Markdown/Mermaid 粘贴") { action("paste-code") }
                .disabled(!hasDocument)
        }
        CommandMenu("主题") {
            Button("新建同级主题") { editMap { _ = $0.addSibling() } }.disabled(!canEditMap)
            Button("新建子主题") { editMap { _ = $0.addChild() } }.disabled(!canEditMap)
            Button("新建父主题") { editMap { $0.addParent() } }
                .keyboardShortcut(.return, modifiers: .command).disabled(!canAddParent)
            Divider()
            Button("加粗") { action("bold") }
                .keyboardShortcut("b", modifiers: .command).disabled(!hasTopicSelection)
            Button("联系") { action("relationship") }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("外框") { editMap { $0.addBoundary() } }
                .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("概要") { editMap { $0.addSummary() } }
                .keyboardShortcut("]", modifiers: .command).disabled(!hasTopicSelection)
            Button("标注") { editMap { $0.addCallout() } }.disabled(!hasTopicSelection)
            Divider()
            Button("笔记") { action("popover-notes") }
                .keyboardShortcut("n", modifiers: [.command, .option]).disabled(!hasTopicSelection)
            Button("标签") { action("popover-labels") }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("超链接") { action("popover-hyperlink") }
                .keyboardShortcut("k", modifiers: .command).disabled(!hasTopicSelection)
            Divider()
            Button(store.selectedTopic?.collapsed == true ? "展开分支" : "折叠分支") {
                action("collapse")
            }
            .keyboardShortcut("/", modifiers: .command).disabled(!canCollapse)
            Button("展开 / 折叠子树") { action("toggle-subtree") }
                .keyboardShortcut("/", modifiers: [.command, .shift]).disabled(!canEditMap)
            Button("全部展开") { action("expand-all") }.disabled(!canEditMap)
            Button("全部折叠") { action("collapse-all") }.disabled(!canEditMap)
            Button(store.focusID != nil ? "退出聚焦分支" : "仅显示当前分支") { action("focus") }
                .keyboardShortcut(";", modifiers: .command).disabled(!(store.focusID != nil || hasTopicSelection))
            Divider()
            Button("拷贝分支") { editMap { _ in action("copy") } }
                .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("粘贴分支") { editMap { _ in action("paste") } }
                .keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!canEditMap)
        }
        CommandMenu("思维导图") {
            Button(documents.isHome ? "搜索" : "查找 / 替换") { action("find") }
                .keyboardShortcut("f").disabled(!documents.isKeyWorkspace)
            Button("查找下一个") { action("find-next") }
                .keyboardShortcut("g", modifiers: .command).disabled(!hasDocument)
            Button("查找上一个") { action("find-previous") }
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("思维导图") { action("show-map") }.keyboardShortcut("1").disabled(!hasDocument)
            Button("大纲") { action("show-outline") }.keyboardShortcut("2").disabled(!hasDocument)
            Button("任务 / 甘特图") { action("show-tasks") }.keyboardShortcut("3").disabled(!hasDocument)
            Button("实时代码") { action("show-code") }.keyboardShortcut("4").disabled(!hasDocument)
            Divider()
            Button("演说模式") { action("pitch") }
                .keyboardShortcut("p", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("禅模式") { action("zen") }
                .keyboardShortcut("z", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("格式检查器") { action("inspector") }
                .keyboardShortcut("f", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("全部主题详情…") { action("details") }
                .keyboardShortcut("d", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Divider()
            Button("放大") { zoom("zoom-in") }.keyboardShortcut("=").disabled(!canZoomCanvas)
            Button("缩小") { zoom("zoom-out") }.keyboardShortcut("-").disabled(!canZoomCanvas)
            Button("适应画布") { zoom("fit") }.keyboardShortcut("0").disabled(!canZoomCanvas)
            Button("实际大小 (100%)") { zoom("zoom-reset") }.keyboardShortcut("0", modifiers: [.command, .shift]).disabled(!canZoomCanvas)
        }
        CommandGroup(after: .windowList) {
            Button("下一个文档") { action("next-document") }
                .keyboardShortcut("]", modifiers: [.command, .shift]).disabled(!canSwitchDocuments)
            Button("上一个文档") { action("previous-document") }
                .keyboardShortcut("[", modifiers: [.command, .shift]).disabled(!canSwitchDocuments)
        }
    }
}

@MainActor
private enum AexusAppearancePreferences {
    static let modeKey = "aexus.appearanceMode"
    static let adaptiveDarkCanvasKey = "aexus.adaptiveDarkCanvas"

    static func apply(_ mode: String) {
        switch mode {
        case "light": NSApp?.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp?.appearance = NSAppearance(named: .darkAqua)
        default: NSApp?.appearance = nil
        }
    }

    static func applySavedAppearance() {
        let saved = UserDefaults.standard.string(forKey: modeKey) ?? "system"
        apply(saved)
    }
}

@MainActor
private struct AexusSettingsView: View {
    @Environment(\.mindMapLocalizedChinese) private var zh
    @AppStorage("aexus.autoSave") private var autoSave = true
    @AppStorage("aexus.defaultSkeleton") private var defaultSkeleton = Skeleton.mindmap.rawValue
    @AppStorage(AexusAppearancePreferences.modeKey) private var appearanceMode = "system"
    @AppStorage(AexusAppearancePreferences.adaptiveDarkCanvasKey) private var adaptiveDarkCanvas = true
    @AppStorage("aexus.defaultGlobalFont") private var defaultGlobalFont = "System"
    @AppStorage("aexus.defaultTapered") private var defaultTapered = true

    var body: some View {
        TabView {
            Form {
                Toggle(zh ? "自动保存更改" : "Automatically save changes", isOn: $autoSave)
                    .onChange(of: autoSave) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                    }
                Picker(zh ? "默认结构" : "Default Structure", selection: $defaultSkeleton) {
                    ForEach(Skeleton.allCases, id: \.rawValue) { skeleton in
                        Text(skeleton.title).tag(skeleton.rawValue)
                    }
                }
                .onChange(of: defaultSkeleton) { _, value in
                    NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                }
            }
            .padding(20)
            .tabItem { Label(zh ? "通用" : "General", systemImage: "gearshape") }

            Form {
                Picker(zh ? "外观" : "Appearance", selection: $appearanceMode) {
                    Text(zh ? "跟随系统" : "System").tag("system")
                    Text(zh ? "浅色" : "Light").tag("light")
                    Text(zh ? "深色" : "Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: appearanceMode) { _, value in
                    AexusAppearancePreferences.apply(value)
                }
                Toggle(zh ? "深色模式下自适应深色画布" : "Adaptive Dark Canvas in Dark Mode", isOn: $adaptiveDarkCanvas)
                    .onChange(of: adaptiveDarkCanvas) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusAdaptiveDarkCanvasChanged"), object: value)
                    }
                Text(zh ? "开启后，浅色主题脑图会在 macOS 深色模式下自动适配深色画布。" : "When enabled, light-themed mind maps automatically adapt to a cohesive dark canvas while macOS Dark Mode is active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem { Label(zh ? "外观" : "Appearance", systemImage: "paintbrush") }

            Form {
                Picker(zh ? "默认字体" : "Default Font", selection: $defaultGlobalFont) {
                    Text(zh ? "系统默认" : "System").tag("System")
                    ForEach(["PingFang SC", "Helvetica Neue", "Avenir Next", "Georgia", "Menlo"], id: \.self) { font in
                        Text(font).tag(font)
                    }
                }
                .onChange(of: defaultGlobalFont) { _, value in
                    NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                }
                Toggle(zh ? "默认启用中心分支渐变粗细" : "Tapered central branches by default", isOn: $defaultTapered)
                    .onChange(of: defaultTapered) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                    }
            }
            .padding(20)
            .tabItem { Label(zh ? "编辑器" : "Editor", systemImage: "textformat") }

            List {
                shortcutRow(zh ? "思维导图 / 大纲 / 任务 / 实时代码" : "Mind Map / Outliner / Tasks / Live Code", "⌘1 / ⌘2 / ⌘3 / ⌘4")
                shortcutRow(zh ? "拷贝为 PNG 图片 (2×)" : "Copy as PNG Image (2×)", "⌥⇧⌘C")
                shortcutRow(zh ? "同级主题 / 子主题 / 父主题" : "Topic / Subtopic / Parent", "Return / Tab / ⌘Return")
                shortcutRow(zh ? "加粗 / 外框" : "Bold / Boundary", "⌘B / ⇧⌘B")
                shortcutRow(zh ? "联系 / 概要" : "Relationship / Summary", "⇧⌘R / ⌘]")
                shortcutRow(zh ? "超链接 / 笔记 / 标签" : "Hyperlink / Note / Label", "⌘K / ⌥⌘N / ⇧⌘L")
                shortcutRow(zh ? "折叠分支 / 展开或折叠子树" : "Fold Branch / Expand or Collapse Subtree", "⌘/ / ⇧⌘/")
                shortcutRow(zh ? "仅显示当前分支" : "Show Branch Only", "⌘;")
                shortcutRow(zh ? "复制 / 拷贝样式 / 粘贴样式" : "Duplicate / Copy Style / Paste Style", "⌘D / ⌥⌘C / ⌥⌘V")
                shortcutRow(zh ? "查找 / 下一个 / 上一个" : "Find / Find Next / Previous", "⌘F / ⌘G / ⇧⌘G")
                shortcutRow(zh ? "适应画布 / 实际大小" : "Fit Map / Actual Size", "⌘0 / ⇧⌘0")
                shortcutRow(zh ? "新建画布 / 关闭标签页 / 打印" : "New Sheet / Close Tab / Print", "⌘T / ⌘W / ⌘P")
            }
            .tabItem { Label(zh ? "快捷键" : "Shortcuts", systemImage: "keyboard") }
        }
        .frame(width: 480, height: 300)
    }

    private func shortcutRow(_ action: String, _ keys: String) -> some View {
        HStack {
            Text(action)
            Spacer()
            Text(keys)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
public struct MindMapFileScene: Scene {
    public static let windowID = "aexus-mind-files"
    public static let didRequestWindow = Notification.Name("com.aexus.reader.openMindMapWindow")
    private static let delegate = AppDelegate()
    private static let documents = WorkspaceDocuments()

    public init() {}

    public static func openFiles(_ urls: [URL]) {
        delegate.application(NSApplication.shared, open: urls)
        NotificationCenter.default.post(name: didRequestWindow, object: nil)
    }

    public static func canTerminate() -> Bool {
        delegate.applicationShouldTerminate(NSApplication.shared) != .terminateCancel
    }

    public static func stop(_ notification: Notification) {
        delegate.applicationWillTerminate(notification)
    }

    public var body: some Scene {
        let preferChinese = MindMapTheme.systemPrefersChinese
            || ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1"
        Window("脑图文件", id: Self.windowID) {
            DocumentWorkspace(documents: Self.documents)
                .environment(\.mindMapLocalizedChinese, preferChinese)
                .onAppear {
                    Self.delegate.commandState.start(documents: Self.documents)
                    Self.delegate.bind(Self.documents)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            AexusMenuCommands(documents: Self.documents, commandState: Self.delegate.commandState)
        }

        Settings {
            AexusSettingsView()
                .environment(\.mindMapLocalizedChinese, preferChinese)
        }
    }
}
