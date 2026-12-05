import SwiftUI
import AppKit
import Combine
import XmindCore
import XmindCodec
import XmindUI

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
        NSApp.setActivationPolicy(.regular)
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
            Button("打开脑图工作区") { openWindow(id: XmindFileScene.windowID) }
            Divider()
            Group {
            Button("Home") { action("home") }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Button("New from Template…") { action("new") }.keyboardShortcut("n")
            Button("New Blank Map") { action("new-blank") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Sheet") { action("new-sheet") }
                .keyboardShortcut("t", modifiers: .command).disabled(!hasDocument)
            Button("Structure Showcase") { action("showcase") }
            Button("Add Sheets from Template…") { action("template-sheet") }.disabled(!hasDocument)
            Divider()
            Button("Open…") { action("open") }.keyboardShortcut("o")
            Menu("Open Recent") {
                if documents.recentDocuments.isEmpty {
                    Text("No Recent Maps")
                } else {
                    ForEach(documents.recentDocuments.prefix(10), id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            do { _ = try documents.open(url) }
                            catch { documents.presentError(error) }
                        }
                    }
                    Divider()
                    Button("Clear Menu") { documents.clearRecents() }
                }
            }
            Divider()
            Button("Close Tab") { documents.closeKeyWindowOrActiveDocument() }
                .keyboardShortcut("w", modifiers: .command)
            Button("Save") { action("save") }.keyboardShortcut("s").disabled(!hasDocument)
            Button("Save As…") { action("saveAs") }
                .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("Import…") { action("import") }
            Button("Export…") { action("export") }
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("Print…") { action("print") }
                .keyboardShortcut("p", modifiers: .command).disabled(!hasDocument)
            }
            .disabled(!documents.isKeyWorkspace)
        }
        CommandMenu("脑图文件编辑") {
            Button("Undo") { changeHistory(redo: false) }
                .keyboardShortcut("z").disabled(!canUndo)
            Button("Redo") { changeHistory(redo: true) }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!canRedo)
            Divider()
            Button("Duplicate Topic") { action("duplicate") }
                .keyboardShortcut("d", modifiers: .command).disabled(!hasTopicSelection)
            Button("Copy Style") { action("copy-style") }
                .keyboardShortcut("c", modifiers: [.command, .option]).disabled(!hasTopicSelection)
            Button("Paste Style") { action("paste-style") }
                .keyboardShortcut("v", modifiers: [.command, .option]).disabled(!hasTopicSelection || store.copiedStyle == nil)
            Divider()
            Menu("Copy As") {
                Button("Copy as Markdown") { action("copy-markdown") }
                Button("Copy as Mermaid") { action("copy-mermaid") }
                Divider()
                Button("Copy as PNG Image (2×)") { action("copy-png") }
                    .keyboardShortcut("c", modifiers: [.command, .shift, .option])
                Button("Copy as Transparent PNG (2×)") { action("copy-png-transparent") }
                Button("Copy as SVG") { action("copy-svg") }
            }
            .disabled(!hasDocument)
            Button("Paste from Markdown/Mermaid") { action("paste-code") }
                .disabled(!hasDocument)
        }
        CommandMenu("Topic") {
            Button("New Topic") { editMap { _ = $0.addSibling() } }.disabled(!canEditMap)
            Button("New Subtopic") { editMap { _ = $0.addChild() } }.disabled(!canEditMap)
            Button("New Parent") { editMap { $0.addParent() } }
                .keyboardShortcut(.return, modifiers: .command).disabled(!canAddParent)
            Divider()
            Button("Bold") { action("bold") }
                .keyboardShortcut("b", modifiers: .command).disabled(!hasTopicSelection)
            Button("Relationship") { action("relationship") }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("Boundary") { editMap { $0.addBoundary() } }
                .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("Summary") { editMap { $0.addSummary() } }
                .keyboardShortcut("]", modifiers: .command).disabled(!hasTopicSelection)
            Button("Callout") { editMap { $0.addCallout() } }.disabled(!hasTopicSelection)
            Divider()
            Button("Note") { action("popover-notes") }
                .keyboardShortcut("n", modifiers: [.command, .option]).disabled(!hasTopicSelection)
            Button("Label") { action("popover-labels") }
                .keyboardShortcut("l", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("Hyperlink") { action("popover-hyperlink") }
                .keyboardShortcut("k", modifiers: .command).disabled(!hasTopicSelection)
            Divider()
            Button(store.selectedTopic?.collapsed == true ? "Unfold Branch" : "Fold Branch") {
                action("collapse")
            }
            .keyboardShortcut("/", modifiers: .command).disabled(!canCollapse)
            Button("Expand / Collapse Subtree") { action("toggle-subtree") }
                .keyboardShortcut("/", modifiers: [.command, .shift]).disabled(!canEditMap)
            Button("Expand All") { action("expand-all") }.disabled(!canEditMap)
            Button("Collapse All") { action("collapse-all") }.disabled(!canEditMap)
            Button(store.focusID != nil ? "Exit Focus Branch" : "Show Branch Only") { action("focus") }
                .keyboardShortcut(";", modifiers: .command).disabled(!(store.focusID != nil || hasTopicSelection))
            Divider()
            Button("Copy Branch") { editMap { _ in action("copy") } }
                .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Button("Paste Branch") { editMap { _ in action("paste") } }
                .keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!canEditMap)
        }
        CommandMenu("Mind Map") {
            Button(documents.isHome ? "Search" : "Find / Replace") { action("find") }
                .keyboardShortcut("f").disabled(!documents.isKeyWorkspace)
            Button("Find Next") { action("find-next") }
                .keyboardShortcut("g", modifiers: .command).disabled(!hasDocument)
            Button("Find Previous") { action("find-previous") }
                .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!hasDocument)
            Divider()
            Button("Mind Map") { action("show-map") }.keyboardShortcut("1").disabled(!hasDocument)
            Button("Outliner") { action("show-outline") }.keyboardShortcut("2").disabled(!hasDocument)
            Button("Tasks / Gantt") { action("show-tasks") }.keyboardShortcut("3").disabled(!hasDocument)
            Button("Live Code") { action("show-code") }.keyboardShortcut("4").disabled(!hasDocument)
            Divider()
            Button("Pitch") { action("pitch") }
                .keyboardShortcut("p", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("Zen") { action("zen") }
                .keyboardShortcut("z", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("Format Inspector") { action("inspector") }
                .keyboardShortcut("f", modifiers: [.command, .option]).disabled(!hasDocument)
            Button("All Topic Details…") { action("details") }
                .keyboardShortcut("d", modifiers: [.command, .shift]).disabled(!hasTopicSelection)
            Divider()
            Button("Zoom In") { zoom("zoom-in") }.keyboardShortcut("=").disabled(!canZoomCanvas)
            Button("Zoom Out") { zoom("zoom-out") }.keyboardShortcut("-").disabled(!canZoomCanvas)
            Button("Fit Map") { zoom("fit") }.keyboardShortcut("0").disabled(!canZoomCanvas)
            Button("Actual Size (100%)") { zoom("zoom-reset") }.keyboardShortcut("0", modifiers: [.command, .shift]).disabled(!canZoomCanvas)
        }
        CommandGroup(after: .windowList) {
            Button("Next Document") { action("next-document") }
                .keyboardShortcut("]", modifiers: [.command, .shift]).disabled(!canSwitchDocuments)
            Button("Previous Document") { action("previous-document") }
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
    @AppStorage("aexus.autoSave") private var autoSave = true
    @AppStorage("aexus.defaultSkeleton") private var defaultSkeleton = Skeleton.mindmap.rawValue
    @AppStorage(AexusAppearancePreferences.modeKey) private var appearanceMode = "system"
    @AppStorage(AexusAppearancePreferences.adaptiveDarkCanvasKey) private var adaptiveDarkCanvas = true
    @AppStorage("aexus.defaultGlobalFont") private var defaultGlobalFont = "System"
    @AppStorage("aexus.defaultTapered") private var defaultTapered = true

    var body: some View {
        TabView {
            Form {
                Toggle("Automatically save changes", isOn: $autoSave)
                    .onChange(of: autoSave) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                    }
                Picker("Default Structure", selection: $defaultSkeleton) {
                    ForEach(Skeleton.allCases, id: \.rawValue) { skeleton in
                        Text(skeleton.title).tag(skeleton.rawValue)
                    }
                }
                .onChange(of: defaultSkeleton) { _, value in
                    NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                }
            }
            .padding(20)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Picker("Appearance", selection: $appearanceMode) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: appearanceMode) { _, value in
                    AexusAppearancePreferences.apply(value)
                }
                Toggle("Adaptive Dark Canvas in Dark Mode", isOn: $adaptiveDarkCanvas)
                    .onChange(of: adaptiveDarkCanvas) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusAdaptiveDarkCanvasChanged"), object: value)
                    }
                Text("When enabled, light-themed mind maps automatically adapt to a cohesive dark canvas while macOS Dark Mode is active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem { Label("Appearance", systemImage: "paintbrush") }

            Form {
                Picker("Default Font", selection: $defaultGlobalFont) {
                    Text("System").tag("System")
                    ForEach(["PingFang SC", "Helvetica Neue", "Avenir Next", "Georgia", "Menlo"], id: \.self) { font in
                        Text(font).tag(font)
                    }
                }
                .onChange(of: defaultGlobalFont) { _, value in
                    NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                }
                Toggle("Tapered central branches by default", isOn: $defaultTapered)
                    .onChange(of: defaultTapered) { _, value in
                        NotificationCenter.default.post(name: Notification.Name("AexusSettingsChanged"), object: value)
                    }
            }
            .padding(20)
            .tabItem { Label("Editor", systemImage: "textformat") }

            List {
                shortcutRow("Mind Map / Outliner / Tasks / Live Code", "⌘1 / ⌘2 / ⌘3 / ⌘4")
                shortcutRow("Copy as PNG Image (2×)", "⌥⇧⌘C")
                shortcutRow("Topic / Subtopic / Parent", "Return / Tab / ⌘Return")
                shortcutRow("Bold / Boundary", "⌘B / ⇧⌘B")
                shortcutRow("Relationship / Summary", "⇧⌘R / ⌘]")
                shortcutRow("Hyperlink / Note / Label", "⌘K / ⌥⌘N / ⇧⌘L")
                shortcutRow("Fold Branch / Expand or Collapse Subtree", "⌘/ / ⇧⌘/")
                shortcutRow("Show Branch Only", "⌘;")
                shortcutRow("Duplicate / Copy Style / Paste Style", "⌘D / ⌥⌘C / ⌥⌘V")
                shortcutRow("Find / Find Next / Previous", "⌘F / ⌘G / ⇧⌘G")
                shortcutRow("Fit Map / Actual Size", "⌘0 / ⇧⌘0")
                shortcutRow("New Sheet / Close Tab / Print", "⌘T / ⌘W / ⌘P")
            }
            .tabItem { Label("Shortcuts", systemImage: "keyboard") }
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
public struct XmindFileScene: Scene {
    public static let windowID = "aexus-xmind-files"
    public static let didRequestWindow = Notification.Name("com.aexus.marginreader.openXmindWindow")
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
        Window("脑图文件", id: Self.windowID) {
            DocumentWorkspace(documents: Self.documents)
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
        }
    }
}
