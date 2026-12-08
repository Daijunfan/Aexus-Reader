import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import MindMapCore
import MindMapCodec

/// Document routes are injected into an editor without changing its standalone
/// snapshot and CLI behavior. The shell owns document lifetime; the editor owns sheets.
@MainActor
public struct WorkspaceDocumentActions {
    public let onHome: () -> Void
    public let onTemplates: () -> Void
    public let onNew: (Workbook?) -> Void
    public let onOpen: (URL) -> Void
    public let onOpenPanel: () -> Void
    public let onClose: () -> Void
    public let onSave: ((Bool) -> Bool)?

    public init(onHome: @escaping () -> Void, onTemplates: @escaping () -> Void,
                onNew: @escaping (Workbook?) -> Void, onOpen: @escaping (URL) -> Void,
                onOpenPanel: @escaping () -> Void, onClose: @escaping () -> Void,
                onSave: ((Bool) -> Bool)? = nil) {
        self.onHome = onHome
        self.onTemplates = onTemplates
        self.onNew = onNew
        self.onOpen = onOpen
        self.onOpenPanel = onOpenPanel
        self.onClose = onClose
        self.onSave = onSave
    }
}

/// A decision can be supplied by the hidden production-path driver. Omitting it
/// follows the native Save / Don't Save / Cancel flow in an interactive window.
public enum WorkspaceCloseDecision: Sendable {
    case save, discard, cancel
}

@MainActor
public final class WorkspaceDocument: Identifiable {
    public let id: UUID
    public let store: MindStore
    private let untitledName: String

    // Retaining the native host preserves Canvas's private camera and the editor's
    // local SwiftUI state. Detached documents have no native window or action receiver.
    var retainedHost: NSHostingView<AnyView>?
    var retainedRecorder: SnapshotGeometryRecorder?
    weak var retainedRecorderParent: SnapshotGeometryRecorder?

    init(store: MindStore, untitledName: String) {
        id = UUID()
        self.store = store
        self.untitledName = untitledName
    }

    public var title: String {
        guard let url = store.fileURL else { return untitledName }
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? untitledName : name
    }
}

/// The same document collection drives the real app, native menu actions and
/// hidden navigation QA. Switching documents never calls MindStore.load.
@MainActor
public final class WorkspaceDocuments: ObservableObject {
    @Published public private(set) var documents: [WorkspaceDocument] = []
    @Published public private(set) var activeID: UUID? = nil
    @Published public private(set) var homeSection = "recent"
    @Published public private(set) var homeSearchRequest = 0
    @Published public private(set) var homeNavigationRequest = 0
    @Published public private(set) var recentDocuments: [URL] = []
    @Published public private(set) var titlebarLeadingInset: CGFloat = 0
    // Conservative first-layout reserve, replaced by the real native titlebar
    // measurement as soon as the document shell attaches to its host window.
    @Published public private(set) var titlebarTopInset: CGFloat = 32
    @Published public var errorDescription: String? = nil

    private let homeStore: MindStore
    private var lastActiveID: UUID?
    private var nextUntitledNumber = 1
    private var storeObservations: [UUID: AnyCancellable] = [:]
    private var autoSaveObservations: [UUID: AnyCancellable] = [:]
    private var autoSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var settingsObservation: AnyCancellable?
    private var navigating = false
    weak var hostWindow: NSWindow?
    public var isKeyWorkspace: Bool { hostWindow?.isKeyWindow == true }
    var nativeContentOwner: ObjectIdentifier?
    var nativeContentUpdate: (@MainActor () -> Void)?

    func refreshNativeContent() { nativeContentUpdate?() }

    func updateTitlebarInsets(leading: CGFloat, top: CGFloat) {
        let leadingInset = leading.isFinite ? max(0, leading) : 0
        let topInset = top.isFinite ? max(0, top) : 0
        if abs(titlebarLeadingInset - leadingInset) > 0.25 { titlebarLeadingInset = leadingInset }
        if abs(titlebarTopInset - topInset) > 0.25 { titlebarTopInset = topInset }
    }

    public init(initialStore: MindStore? = nil, startsAtHome: Bool = true) {
        homeStore = MindStore()
        homeStore.workspaceMode = "templates"
        if NSApp?.activationPolicy() != .prohibited {
            recentDocuments = NSDocumentController.shared.recentDocumentURLs
        }
        settingsObservation = NotificationCenter.default.publisher(
            for: Notification.Name("AexusSettingsChanged")
        ).sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleAutoSaveForDirtyDocuments()
            }
        }
        if let initialStore {
            _ = insert(initialStore, activate: !startsAtHome)
        }
    }

    private var isAutoSaveEnabled: Bool {
        guard NSApp?.activationPolicy() != .prohibited else { return false }
        if UserDefaults.standard.object(forKey: "aexus.autoSave") == nil { return true }
        return UserDefaults.standard.bool(forKey: "aexus.autoSave")
    }

    private func scheduleAutoSaveForDirtyDocuments() {
        guard isAutoSaveEnabled else {
            for task in autoSaveTasks.values { task.cancel() }
            autoSaveTasks.removeAll()
            return
        }
        for document in documents where document.store.isDirty && document.store.fileURL != nil {
            scheduleAutoSave(for: document.id)
        }
    }

    private func scheduleAutoSave(for documentID: UUID) {
        autoSaveTasks[documentID]?.cancel()
        autoSaveTasks[documentID] = nil
        guard isAutoSaveEnabled else { return }
        autoSaveTasks[documentID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            self.autoSaveTasks[documentID] = nil
            guard self.isAutoSaveEnabled,
                  !self.navigating,
                  let document = self.documents.first(where: { $0.id == documentID }),
                  document.store.isDirty,
                  document.store.fileURL != nil,
                  document.store.editingID == nil else { return }
            if let editor = WorkspaceInputCommit.activeTextEditor(in: self.hostWindow, store: document.store),
               editor.hasMarkedText() {
                return
            }
            _ = try? self.saveDocument(document, to: nil)
        }
    }

    public var activeDocument: WorkspaceDocument? {
        guard let activeID else { return nil }
        return documents.first { $0.id == activeID }
    }

    public var activeStore: MindStore? { activeDocument?.store }
    public var isHome: Bool { activeID == nil }
    public var isPresentationMode: Bool {
        guard let mode = activeStore?.workspaceMode else { return false }
        return mode == "zen" || mode == "pitch"
    }
    public var isPerformingDocumentOperation: Bool { navigating }

    public func commitActiveInput() throws { try preflight() }

    public var lastActiveDocument: WorkspaceDocument? {
        if let lastActiveID, let document = documents.first(where: { $0.id == lastActiveID }) {
            return document
        }
        return documents.last
    }

    public var lastActiveStore: MindStore? { lastActiveDocument?.store }

    /// Menu validation must not accidentally target a hidden document on Home.
    public var commandStore: MindStore { activeStore ?? homeStore }

    private func failure(_ description: String) -> NSError {
        NSError(domain: "AexusMind.Documents", code: 1,
                userInfo: [NSLocalizedDescriptionKey: description])
    }

    private func preflight(committingActiveInput: Bool = true) throws {
        if let window = hostWindow {
            guard window.attachedSheet == nil, window.sheetParent == nil,
                  NSApp?.modalWindow == nil else {
                throw failure("Finish or cancel the current dialog before changing documents.")
            }
        }
        if committingActiveInput {
            try WorkspaceInputCommit.commit(in: hostWindow, store: activeStore)
        }
    }

    private func navigate<Result>(committingActiveInput: Bool = true,
                                  _ operation: () throws -> Result) throws -> Result {
        guard !navigating else { throw failure("A document change is already in progress.") }
        navigating = true
        defer { navigating = false }
        try preflight(committingActiveInput: committingActiveInput)
        return try operation()
    }

    @discardableResult
    private func insert(_ store: MindStore, activate: Bool) -> UUID {
        let number = nextUntitledNumber
        nextUntitledNumber += 1
        let rootTitle = store.workbook.sheets.first?.root.title
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rootTitle.isEmpty || rootTitle == "Central Topic"
            ? (number == 1 ? "Untitled" : "Untitled \(number)") : rootTitle
        let document = WorkspaceDocument(store: store, untitledName: name)
        documents.append(document)
        // Tabs and the native titlebar observe only document metadata. Camera,
        // selection, search and editor state belong to the retained workspace.
        // Merge Save and history notifications before deduplicating the dirty
        // bit, including Undo back to the saved state. Revisions publish after
        // the history identity changes, so isDirty is already the new value.
        let dirtyChanges = Publishers.Merge(store.$revision, store.$savedRevision)
            .map { [weak store] _ in store?.isDirty ?? false }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        let pathChanges = store.$fileURL.removeDuplicates().dropFirst().map { _ in () }
        let modeChanges = store.$workspaceMode
            .map { $0 == "zen" || $0 == "pitch" }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        storeObservations[document.id] = Publishers.Merge3(pathChanges, dirtyChanges, modeChanges)
            .sink { [weak self] in self?.objectWillChange.send() }
        autoSaveObservations[document.id] = store.$revision
            .dropFirst()
            .sink { [weak self, weak store] _ in
                guard let self, let store, store.isDirty, store.fileURL != nil else { return }
                self.scheduleAutoSave(for: document.id)
            }
        if activate {
            activeID = document.id
        }
        lastActiveID = document.id
        refreshNativeContent()
        return document.id
    }

    @discardableResult
    public func adopt(_ store: MindStore, activate: Bool = true) throws -> UUID {
        guard !store.workbook.sheets.isEmpty else { throw failure("The document contains no sheets.") }
        if let existing = documents.first(where: { $0.store === store }) {
            if activate { try self.activate(existing.id) }
            return existing.id
        }
        if !activate { return insert(store, activate: false) }
        return try navigate { insert(store, activate: true) }
    }

    @discardableResult
    public func newDocument(_ book: Workbook? = nil) throws -> UUID {
        let workbook = book ?? .blankMindMap()
        guard !workbook.sheets.isEmpty else { throw failure("The document contains no sheets.") }
        // A fresh template is the initial document state. Only an actual edit
        // makes it dirty; opening a template and closing it must return to Home
        // without an unnecessary save dialog (including the offscreen driver).
        let store = MindStore(workbook: workbook)
        return try adopt(store)
    }

    @discardableResult
    public func open(_ url: URL) throws -> UUID {
        let target = url.standardizedFileURL
        if let existing = documents.first(where: {
            $0.store.fileURL?.standardizedFileURL == target
        }) {
            try activate(existing.id)
            rememberRecent(target)
            return existing.id
        }
        // A failed decode leaves the current document, draft and camera untouched.
        let ext = target.pathExtension.lowercased()
        let workbook: Workbook
        let isNativeFormat: Bool
        if ext == "json" || ext == "xmind" {
            workbook = try MindMapArchive.importFile(url: target)
            isNativeFormat = true
        } else if ["md", "markdown", "mmd", "mermaid", "opml", "txt", "text", "mm"].contains(ext) {
            workbook = try MindMapArchive.importFile(url: target)
            isNativeFormat = false
        } else {
            workbook = try MindMapArchive.load(target)
            isNativeFormat = true
        }
        guard !workbook.sheets.isEmpty else { throw failure("The document contains no sheets.") }
        let store = MindStore(workbook: workbook)
        if isNativeFormat {
            store.markSaved(url: target)
        }
        let id = try adopt(store)
        if isNativeFormat {
            rememberRecent(target)
        }
        return id
    }

    @discardableResult
    public func duplicateDocument(_ id: UUID) throws -> UUID {
        guard let source = documents.first(where: { $0.id == id }) else {
            throw failure("This document is no longer open.")
        }
        let copy = source.store.workbook.reidentified()
        return try newDocument(copy)
    }

    public func reorderDocument(_ id: UUID, to targetIndex: Int) {
        guard let fromIndex = documents.firstIndex(where: { $0.id == id }),
              documents.indices.contains(targetIndex),
              fromIndex != targetIndex else { return }
        let moved = documents.remove(at: fromIndex)
        documents.insert(moved, at: targetIndex)
        refreshNativeContent()
    }

    public func clearRecents() {
        replaceRecents([])
    }

    public func showHome(section: String = "recent") throws {
        try navigate {
            if let activeID { lastActiveID = activeID }
            homeSection = ["recent", "templates", "structures", "favorites"].contains(section)
                ? section : "recent"
            homeNavigationRequest &+= 1
            activeID = nil
            refreshRecents()
            refreshNativeContent()
        }
    }

    public func activate(_ id: UUID) throws {
        guard documents.contains(where: { $0.id == id }) else {
            throw failure("This document is no longer open.")
        }
        guard activeID != id else { return }
        try navigate {
            activeID = id
            lastActiveID = id
            refreshNativeContent()
        }
    }

    public func resumeDocument() throws {
        if let lastActiveID, documents.contains(where: { $0.id == lastActiveID }) {
            try activate(lastActiveID)
        } else if let id = documents.last?.id {
            try activate(id)
        }
    }

    private var canShowNativePanel: Bool {
        NSApp?.activationPolicy() != .prohibited
            && hostWindow != nil
            && hostWindow?.attachedSheet == nil
            && NSApp?.modalWindow == nil
    }

    private func closeDecision(for document: WorkspaceDocument) -> WorkspaceCloseDecision {
        guard canShowNativePanel else { return .cancel }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(document.title)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    private func saveDocument(_ document: WorkspaceDocument, to requestedURL: URL?,
                              forcePanel: Bool = false) throws -> Bool {
        guard document.store.editingID == nil else {
            throw failure("Finish editing the topic before saving this document.")
        }
        let destination: URL
        if let requestedURL {
            destination = requestedURL.standardizedFileURL
        } else if !forcePanel, let current = document.store.fileURL {
            destination = current
        } else {
            guard canShowNativePanel else { return false }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "xmind") ?? .data]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = document.title + ".xmind"
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            destination = url
        }
        guard !documents.contains(where: {
            $0.id != document.id && $0.store.fileURL?.standardizedFileURL == destination.standardizedFileURL
        }) else {
            throw failure("This file is already open in another document tab. Choose a different name.")
        }
        // Sheet navigation is not a content edit, but Save must reopen the
        // currently visible sheet in both native JSON and standard mind-map files.
        let workbook = document.store.workbookForSaving
        if destination.pathExtension.lowercased() == "json" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(workbook).write(to: destination, options: .atomic)
        } else {
            try MindMapArchive.save(workbook, to: destination)
        }
        document.store.markSaved(url: destination)
        rememberRecent(destination)
        return true
    }

    @discardableResult
    public func save(_ id: UUID, to url: URL? = nil) throws -> Bool {
        guard let document = documents.first(where: { $0.id == id }) else {
            throw failure("This document is no longer open.")
        }
        return try navigate {
            guard document.store.editingID == nil else {
                throw failure("Finish editing the topic before saving this document.")
            }
            return try saveDocument(document, to: url)
        }
    }

    @discardableResult
    public func saveAs(_ id: UUID, to url: URL? = nil) throws -> Bool {
        guard let document = documents.first(where: { $0.id == id }) else {
            throw failure("This document is no longer open.")
        }
        return try navigate { try saveDocument(document, to: url, forcePanel: true) }
    }

    @discardableResult
    public func close(_ id: UUID, decision: WorkspaceCloseDecision? = nil,
                      saveURL: URL? = nil) throws -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return false }
        let document = documents[index]
        // Removing a clean background tab must not blur the current editor or
        // cancel its marked text. Active closes and save decisions still commit.
        let commitsInput = activeID == id || document.store.isDirty
        return try navigate(committingActiveInput: commitsInput) {
            if document.store.isDirty {
                switch decision ?? closeDecision(for: document) {
                case .cancel: return false
                case .save:
                    guard try saveDocument(document, to: saveURL) else { return false }
                case .discard: break
                }
            }
            let wasActive = activeID == id
            storeObservations.removeValue(forKey: id)?.cancel()
            autoSaveObservations.removeValue(forKey: id)?.cancel()
            autoSaveTasks.removeValue(forKey: id)?.cancel()
            documents.remove(at: index)
            document.retainedHost = nil
            if wasActive {
                activeID = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].id
            }
            if lastActiveID == id {
                lastActiveID = activeID ?? documents.last?.id
            }
            if documents.isEmpty {
                activeID = nil
                homeSection = "recent"
                // The retained gallery may have a different local page/filter
                // even when homeSection was already "recent".
                homeNavigationRequest &+= 1
                refreshRecents()
            }
            refreshNativeContent()
            return true
        }
    }

    @discardableResult
    public func closeActive(decision: WorkspaceCloseDecision? = nil,
                            saveURL: URL? = nil) throws -> Bool {
        guard let activeID else { return false }
        return try close(activeID, decision: decision, saveURL: saveURL)
    }

    /// Resolve every dirty document before allowing a whole-window close or quit.
    /// Cancelling never removes earlier documents whose decisions were already made.
    public func prepareToTerminate() -> Bool {
        do {
            return try navigate {
                for document in documents where document.store.isDirty {
                    switch closeDecision(for: document) {
                    case .cancel: return false
                    case .save:
                        guard try saveDocument(document, to: nil) else { return false }
                    case .discard: break
                    }
                }
                return true
            }
        } catch {
            presentError(error)
            return false
        }
    }

    func prepareToCloseWindow() -> Bool {
        guard prepareToTerminate() else { return false }
        for document in documents { document.retainedHost = nil }
        storeObservations.removeAll()
        autoSaveObservations.removeAll()
        for task in autoSaveTasks.values { task.cancel() }
        autoSaveTasks.removeAll()
        documents.removeAll()
        activeID = nil
        lastActiveID = nil
        homeSection = "recent"
        homeNavigationRequest &+= 1
        refreshNativeContent()
        return true
    }

    public func refreshRecents() {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        let values = NSDocumentController.shared.recentDocumentURLs
        if recentDocuments != values { recentDocuments = values }
    }

    private func rememberRecent(_ url: URL) {
        let target = url.standardizedFileURL
        if NSApp?.activationPolicy() == .prohibited {
            recentDocuments = [target] + recentDocuments.filter { $0.standardizedFileURL != target }
        } else {
            NSDocumentController.shared.noteNewRecentDocumentURL(target)
            refreshRecents()
        }
        refreshNativeContent()
    }

    private func replaceRecents(_ urls: [URL]) {
        var seen = Set<URL>()
        let values = urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        if NSApp?.activationPolicy() != .prohibited {
            let controller = NSDocumentController.shared
            controller.clearRecentDocuments(nil)
            for url in values.reversed() { controller.noteNewRecentDocumentURL(url) }
        }
        recentDocuments = values
        refreshNativeContent()
    }

    public func performRecentAction(_ action: GalleryRecentDocumentAction) {
        do {
            switch action {
            case .remove(let url):
                replaceRecents(recentDocuments.filter { $0.standardizedFileURL != url.standardizedFileURL })
            case .reveal(let url):
                // This branch runs only from a user's explicit context-menu action.
                guard NSApp?.activationPolicy() != .prohibited else { return }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            case .duplicate(let url):
                let source = url.standardizedFileURL
                let directory = source.deletingLastPathComponent()
                let stem = source.deletingPathExtension().lastPathComponent
                let suffix = source.pathExtension.isEmpty ? "" : "." + source.pathExtension
                var number = 1
                var destination = directory.appendingPathComponent(stem + " copy" + suffix)
                while FileManager.default.fileExists(atPath: destination.path) {
                    number += 1
                    destination = directory.appendingPathComponent(stem + " copy \(number)" + suffix)
                }
                try preflight()
                try FileManager.default.copyItem(at: source, to: destination)
                rememberRecent(destination)
                _ = try open(destination)
            case .rename(let url, let requestedName):
                let source = url.standardizedFileURL
                let raw = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty, raw != ".", raw != "..",
                      !raw.contains("/"), !raw.contains(":") else {
                    throw failure("Enter a file name without slashes or colons.")
                }
                let ext = source.pathExtension
                let stem = !ext.isEmpty && (raw as NSString).pathExtension.lowercased() == ext.lowercased()
                    ? (raw as NSString).deletingPathExtension : raw
                let destination = source.deletingLastPathComponent()
                    .appendingPathComponent(stem + (ext.isEmpty ? "" : "." + ext))
                guard destination != source else { return }
                guard !FileManager.default.fileExists(atPath: destination.path),
                      !documents.contains(where: {
                          $0.store.fileURL?.standardizedFileURL == destination.standardizedFileURL
                      }) else {
                    throw failure("A file with that name already exists. Choose another name.")
                }
                try FileManager.default.moveItem(at: source, to: destination)
                GalleryHomeContext.documentDidRename(from: source, to: destination)
                for document in documents where document.store.fileURL?.standardizedFileURL == source {
                    // Renaming a file is not saving its pending in-memory edits.
                    document.store.fileURL = destination
                }
                replaceRecents(recentDocuments.map {
                    $0.standardizedFileURL == source ? destination : $0
                })
            }
        } catch {
            presentError(error)
        }
    }

    public func presentError(_ error: Error) {
        // IME refusal is already visible in the active editor. Do not steal focus.
        guard !WorkspaceInputCommit.isCompositionInProgress(error) else { return }
        errorDescription = error.localizedDescription
    }

    private func openPanel(importMode: Bool = false) throws {
        // Input commit and the native panel both pump the run loop. Hold the
        // document-operation guard until the user's URL selection is complete.
        let urls: [URL] = try navigate {
            guard canShowNativePanel else { return [] }
            let panel = NSOpenPanel()
            let xmind = UTType(filenameExtension: "xmind") ?? .data
            let md = UTType(filenameExtension: "md") ?? .plainText
            let mmd = UTType(filenameExtension: "mmd") ?? .plainText
            let mermaid = UTType(filenameExtension: "mermaid") ?? .plainText
            let opml = UTType(filenameExtension: "opml") ?? .xml
            let mm = UTType(filenameExtension: "mm") ?? .xml
            if importMode {
                panel.title = "Import Mind Map"
                panel.allowedContentTypes = [md, mmd, mermaid, opml, .plainText, mm, xmind, .json]
            } else {
                panel.allowedContentTypes = [xmind, .json, md, mmd, mermaid, opml, .plainText, mm]
            }
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK else { return [] }
            return panel.urls
        }
        // Each open uses its own normal navigation transaction after the panel
        // guard ends; a canceled panel leaves the existing collection intact.
        var firstError: Error?
        for url in urls {
            do { _ = try open(url) }
            catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    public func stepDocument(_ direction: Int) throws {
        guard !documents.isEmpty, direction != 0 else { return }
        let index = activeID.flatMap { id in documents.firstIndex(where: { $0.id == id }) }
        let destination: Int
        if let index {
            destination = (index + direction % documents.count + documents.count) % documents.count
        } else {
            destination = direction > 0 ? 0 : documents.count - 1
        }
        try activate(documents[destination].id)
    }

    /// Returns true when this is a document-shell action, even when a user
    /// cancels it; an editor must never retry it as a destructive replacement.
    @discardableResult
    public func perform(_ action: String) -> Bool {
        if action == "find", isHome {
            homeSearchRequest &+= 1
            refreshNativeContent()
            return true
        }
        switch action {
        case "home", "show-home", "new", "templates", "new-blank", "showcase",
             "open", "import", "close-document", "next-document", "previous-document", "resume-document", "save", "saveAs":
            break
        default: return false
        }
        do {
            switch action {
            case "home", "show-home": try showHome()
            case "new", "templates": try showHome(section: "templates")
            case "new-blank": _ = try newDocument()
            case "showcase": _ = try newDocument(.structureShowcase())
            case "open": try openPanel(importMode: false)
            case "import": try openPanel(importMode: true)
            case "save": if let activeID { _ = try save(activeID) }
            case "saveAs": if let activeID { _ = try saveAs(activeID) }
            case "close-document":
                if activeID != nil { _ = try closeActive() }
                else { hostWindow?.performClose(nil) }
            case "next-document": try stepDocument(1)
            case "previous-document": try stepDocument(-1)
            case "resume-document": try resumeDocument()
            default: break
            }
        } catch {
            presentError(error)
        }
        return true
    }

    /// Gates `Close Tab (⌘W)` so auxiliary windows (such as Settings `⌘,`) or
    /// attached sheets close themselves instead of closing the mind map tab behind them.
    public func closeKeyWindowOrActiveDocument() {
        if let key = NSApp?.keyWindow {
            if let host = hostWindow {
                if key !== host {
                    key.performClose(nil)
                    return
                }
            } else {
                key.performClose(nil)
                return
            }
        }
        if let host = hostWindow, let sheet = host.attachedSheet {
            sheet.performClose(nil)
            return
        }
        routeAction("close-document")
    }

    public func routeAction(_ action: String) {
        if perform(action) { return }
        if isHome, ["close-templates", "show-map", "show-outline", "show-tasks", "show-code", "show-pitch", "show-zen",
                    "outline", "tasks", "code", "pitch", "zen", "inspector", "details", "marker", "insert"].contains(action) {
            do { try resumeDocument() }
            catch { presentError(error); return }
        }
        guard let store = activeStore else { return }
        refreshNativeContent()
        if let hostWindow {
            WorkspaceInputCommit.withWindowContext(in: hostWindow, store: store) {
                NotificationCenter.default.post(name: .mindMapAction, object: action)
            }
        } else {
            NotificationCenter.default.post(name: .mindMapAction, object: action)
        }
    }
}
