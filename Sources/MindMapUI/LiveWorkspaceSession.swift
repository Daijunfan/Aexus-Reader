import Foundation
import MindMapCore
import MindMapCodec

/// Shared command processor for the running editor and isolated headless IPC QA.
@MainActor public final class LiveWorkspaceSession {
    public let store: MindStore
    private let action: (String) -> Void
    private let noteRecent: ((URL) -> Void)?
    private let gesture: (([String], MindStore) throws -> Void)?
    private let capture: ((URL) throws -> Void)?
    /// The mounted document shell supplies an exact-host input barrier. A nil
    /// barrier keeps staged and headless model sessions independent of UI focus.
    private let mutationPreflight: (() throws -> Void)?

    public init(store: MindStore, action: @escaping (String) -> Void,
                noteRecent: ((URL) -> Void)? = nil,
                gesture: (([String], MindStore) throws -> Void)? = nil,
                capture: ((URL) throws -> Void)? = nil,
                mutationPreflight: (() throws -> Void)? = nil) {
        self.store = store
        self.action = action
        self.noteRecent = noteRecent
        self.gesture = gesture
        self.capture = capture
        self.mutationPreflight = mutationPreflight
    }

    public func handle(_ request: LiveRequest) -> LiveResponse {
        let store = self.store
        let args = request.args
        guard let command = args.first else { return .init(ok: false, message: "Missing command") }
        func arg(_ index: Int) -> String? { args.indices.contains(index) ? args[index] : nil }
        func failure(_ message: String) -> NSError {
            NSError(domain: "AexusMind.LiveCommand", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        func required(_ index: Int, _ name: String) throws -> String {
            guard let value = arg(index), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw failure(name + " required")
            }
            return value
        }
        func topicID(_ value: String?) throws -> UUID {
            guard let value else {
                guard let id = store.selectedID, store.sheet.find(id) != nil else {
                    throw failure("Select a topic first")
                }
                return id
            }
            if value == "root" { return store.sheet.root.id }
            if let id = UUID(uuidString: value) {
                guard store.sheet.find(id) != nil else { throw failure("Topic not found: " + value) }
                return id
            }
            let matches = store.sheet.allTopics.filter { $0.title == value }
            guard matches.count == 1 else {
                throw failure(matches.isEmpty ? "Topic not found: " + value : "Ambiguous topic title: " + value + "; use its UUID")
            }
            return matches[0].id
        }
        func requireSelection() throws {
            guard !store.selection.isEmpty,
                  store.selection.allSatisfy({ store.sheet.find($0) != nil }) else {
                throw failure("Select one or more existing topics first")
            }
        }
        func validateArity() throws {
            func arity(_ counts: Set<Int>, _ usage: String) throws {
                guard counts.contains(args.count) else {
                    throw failure("Invalid arguments. Usage: live " + usage)
                }
            }
            switch command {
            case "ping", "status", "snapshot", "apply", "showcase", "parent", "delete",
                 "undo", "redo", "collapse", "boundary", "summary", "fit", "outline",
                 "pitch", "zen", "inspector", "find", "close-mode", "templates",
                 "close-templates", "tasks", "details", "marker", "insert", "close-insert", "minimap":
                try arity([1], command + " (no positional arguments)")
            case "open", "capture":
                try arity([2], command + " PATH")
            case "save":
                try arity([1, 2], "save [PATH]")
            case "template", "template-sheet":
                try arity([2], command + " TEMPLATE")
            case "rename":
                try arity([2], "rename TITLE")
            case "theme":
                try arity([2], "theme THEME")
            case "sheet":
                try arity([2], "sheet INDEX")
            case "zoom":
                try arity([2], "zoom FACTOR")
            case "view", "set-view":
                try arity([2], command + " MODE")
            case "skeleton", "map-skeleton", "branch-skeleton":
                try arity([2], command + " STRUCTURE")
            case "new", "child", "sibling", "sheet-add":
                try arity([1, 2], command + " [TITLE]")
            case "select", "focus", "focus-branch":
                try arity([1, 2], command + " [TOPIC]")
            case "callout", "query":
                try arity([1, 2], command + " [TEXT]")
            case "relationship":
                try arity([1, 3, 4], "relationship [SOURCE TARGET [TITLE]]; source and target are required together")
            case "gesture":
                switch arg(1) {
                case "key":
                    try arity([3, 4], "gesture key KEY [MODIFIERS]")
                case "type":
                    try arity([3], "gesture type TEXT")
                case "click":
                    try arity([3, 4, 5], "gesture click TOPIC [MODIFIERS] [double]")
                    if args.count == 5, arg(4) != "double" {
                        throw failure("The final click argument must be double")
                    }
                case "drag":
                    try arity([4], "gesture drag SOURCE TARGET")
                case "click-point", "click-relative":
                    try arity([4, 5], "gesture " + (arg(1) ?? "") + " X Y [double]")
                    if args.count == 5, arg(4) != "double" {
                        throw failure("The optional pointer argument must be double")
                    }
                case "drag-point":
                    try arity([6], "gesture drag-point X1 Y1 X2 Y2")
                default:
                    throw failure("Expected gesture key|type|click|drag|click-point|click-relative|drag-point")
                }
            default:
                throw failure("Unknown live command: " + command)
            }
        }
        func documentURL(_ path: String) -> URL {
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        }
        func success(_ message: String = "OK", book: Bool = false) -> LiveResponse {
            .init(message: message, workbook: book ? store.workbook : nil, sheetIndex: store.sheetIndex,
                  selection: store.selection.sorted { $0.uuidString < $1.uuidString }, revision: store.revision,
                  sessionID: store.sessionID, mode: store.workspaceMode, editingID: store.editingID,
                  isDirty: store.isDirty, filePath: store.fileURL?.path,
                  zoom: store.zoom, focusID: store.focusID, fitRequest: store.fitRequest,
                  showMinimap: store.showMinimap, canUndo: store.canUndo, canRedo: store.canRedo)
        }

        func prepareMutation(nativeFallback: Bool = false) throws {
            let sheetID = store.sheet.id
            let selection = store.selection
            if let mutationPreflight {
                try mutationPreflight()
            } else if nativeFallback {
                // Preserve the standalone Save/Open contract; ordinary staged
                // model commands never borrow an unrelated application's focus.
                try WorkspaceInputCommit.commit(store: store)
            }
            // Native blur may drain the run loop. A previously validated command
            // must not silently retarget another sheet or selected topic.
            guard store.sheet.id == sheetID, store.selection == selection else {
                throw failure("The active sheet or selection changed while committing input. Retry the command.")
            }
        }

        do {
            // Validate the complete positional contract before any mutation,
            // focus/commit, file I/O or injected action can run, including IPC.
            try validateArity()
            switch command {
            case "ping", "status":
                return success("Aexus Reader is running")
            case "gesture":
                guard let gesture else { throw failure("Native pointer events require a visible workspace") }
                try gesture(Array(args.dropFirst()), store)
            case "capture":
                let path = try required(1, "Capture path")
                guard let capture else { throw failure("Native window capture unavailable; use ui-snapshot for offscreen capture") }
                try capture(URL(fileURLWithPath: path))
            case "snapshot":
                return success("Snapshot", book: true)
            case "apply":
                guard let book = request.workbook, !book.sheets.isEmpty else { throw failure("Workbook required") }
                guard let sessionID = request.sessionID, let revision = request.revision else {
                    throw failure("Apply requires the snapshot sessionID and revision; take a fresh snapshot")
                }
                // Two independent tabs can have the same revision (and even
                // identical topic IDs). Only the owning Store may accept a patch.
                guard sessionID == store.sessionID else {
                    throw failure("The document changed since snapshot; retry the operation from a fresh snapshot")
                }
                guard revision == store.revision else {
                    throw failure("Map changed since snapshot; retry the operation")
                }
                try prepareMutation()
                // A draft committed by the barrier is newer than the caller's
                // snapshot. Recheck both parts of the transaction identity after
                // native input has had an opportunity to drain the run loop.
                guard sessionID == store.sessionID, revision == store.revision else {
                    throw failure("Map or document changed while committing input; retry the operation from a fresh snapshot")
                }
                store.transact { $0 = book }
                store.fitRequest += 1
            case "open":
                let url = documentURL(try required(1, "Path"))
                // Decode first: a failed open must leave the active document untouched.
                let book: Workbook
                if url.pathExtension.lowercased() == "json" {
                    book = try JSONDecoder().decode(Workbook.self, from: Data(contentsOf: url))
                } else {
                    book = try MindMapArchive.load(url)
                }
                guard !book.sheets.isEmpty else { throw failure("Workbook contains no sheets") }
                try prepareMutation(nativeFallback: true)
                store.load(book, url: url)
                noteRecent?(url)
                action("close-templates")
            case "save":
                let url: URL
                if let path = arg(1) {
                    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw failure("Path required") }
                    url = documentURL(path)
                } else if let current = store.fileURL { url = current }
                else { throw failure("Path required") }
                try prepareMutation(nativeFallback: true)
                if url.pathExtension.lowercased() == "json" {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                    try encoder.encode(store.workbookForSaving).write(to: url, options: .atomic)
                } else {
                    try MindMapArchive.save(store.workbookForSaving, to: url)
                }
                store.markSaved(url: url)
                noteRecent?(url)
            case "template", "template-sheet":
                let name = try required(1, "Template")
                guard let descriptor = TemplateLibrary.lookup(name) else {
                    throw failure("Unknown template; use aexus-mind templates")
                }
                try prepareMutation()
                if command == "template-sheet" { store.appendTemplate(descriptor.makeWorkbook()) }
                else { store.createTemplate(descriptor.makeWorkbook()); action("close-templates") }
            case "showcase":
                try prepareMutation()
                store.createTemplate(.structureShowcase())
                action("close-templates")
            case "new":
                try prepareMutation()
                store.load(.blankMindMap(title: arg(1) ?? "Central Topic"))
                action("close-templates")
            case "select", "focus", "focus-branch":
                let id = try topicID(arg(1))
                try prepareMutation()
                if command != "select" {
                    // Match the workspace's focus route: a collapsed ancestor
                    // must be expanded before the target can have a layout frame.
                    // One ancestry index also covers independent floating trees.
                    let sheet = store.sheet
                    var parents: [UUID: UUID] = [:]
                    var collapsed = Set<UUID>()
                    var pending = [sheet.root] + sheet.floating
                    while let topic = pending.popLast() {
                        if topic.collapsed { collapsed.insert(topic.id) }
                        for child in topic.children { parents[child.id] = topic.id }
                        pending.append(contentsOf: topic.children)
                    }
                    var ancestors = Set<UUID>(), cursor = id
                    while let parent = parents[cursor], ancestors.insert(parent).inserted { cursor = parent }
                    let toExpand = ancestors.intersection(collapsed)
                    if !toExpand.isEmpty {
                        store.modifySheet { current in
                            for ancestor in toExpand { current.update(ancestor) { $0.collapsed = false } }
                        }
                    }
                }
                store.select(id)
                if command != "select" { store.focusID = id; store.fitRequest += 1 }
            case "sheet":
                guard let value = arg(1), let index = Int(value), store.workbook.sheets.indices.contains(index) else {
                    throw failure("Valid zero-based sheet index required")
                }
                try prepareMutation()
                store.switchSheet(index)
            case "sheet-add":
                let title = arg(1) ?? "Sheet \(store.workbook.sheets.count + 1)"
                guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw failure("Sheet name required") }
                try prepareMutation()
                // Naming the new sheet belongs to the same undo transaction.
                store.addSheet(skeleton: .mindmap, title: title)
            case "child":
                try prepareMutation()
                store.addChild(title: arg(1) ?? "Subtopic", edit: false)
            case "sibling":
                try prepareMutation()
                store.addSibling(title: arg(1) ?? "Topic", edit: false)
            case "parent":
                let id = try topicID(nil)
                guard id != store.sheet.root.id else { throw failure("The central topic cannot be wrapped in a parent") }
                try prepareMutation()
                store.addParent()
                store.editingID = nil
            case "rename":
                let title = try required(1, "Title")
                let id = try topicID(nil)
                try prepareMutation()
                store.rename(id, title)
            case "delete":
                try requireSelection()
                guard store.selection.contains(where: { $0 != store.sheet.root.id }) else {
                    throw failure("The central topic cannot be deleted")
                }
                try prepareMutation()
                store.deleteSelection()
            case "undo":
                guard store.canUndo else { throw failure("Nothing to undo") }
                try prepareMutation()
                guard store.canUndo else { throw failure("Nothing to undo after committing the active edit") }
                store.undo()
            case "redo":
                guard store.canRedo else { throw failure("Nothing to redo") }
                try prepareMutation()
                guard store.canRedo else { throw failure("Nothing to redo after committing the active edit") }
                store.redo()
            case "collapse":
                let id = try topicID(nil)
                guard let topic = store.sheet.find(id), !topic.children.isEmpty else {
                    throw failure("The selected topic has no branches to collapse")
                }
                try prepareMutation()
                store.toggleCollapse()
            case "relationship":
                if args.count == 1 {
                    try requireSelection()
                    guard store.selection.count >= 2 || !store.selection.contains(store.sheet.root.id) else {
                        throw failure("Select two topics or one noncentral topic for a relationship")
                    }
                    try prepareMutation()
                    store.addRelationship()
                } else {
                    guard args.count == 3 || args.count == 4 else {
                        throw failure("relationship requires a source and target, followed by an optional title")
                    }
                    let source = try topicID(arg(1)), target = try topicID(arg(2))
                    guard source != target else { throw failure("Relationship endpoints must be different topics") }
                    try prepareMutation()
                    store.modifySheet {
                        $0.relationships.append(Relationship(source: source, target: target, title: arg(3) ?? ""))
                    }
                }
            case "boundary":
                try requireSelection()
                try prepareMutation()
                store.addBoundary()
            case "summary":
                try requireSelection()
                try prepareMutation()
                store.addSummary()
            case "callout":
                let id = try topicID(nil)
                try prepareMutation()
                store.modifyTopic(id) { $0.callout = arg(1) ?? "Callout" }
            case "skeleton", "map-skeleton", "branch-skeleton":
                if command == "branch-skeleton", arg(1) == "inherit" {
                    try requireSelection()
                    guard store.selection.contains(where: { $0 != store.sheet.root.id }) else {
                        throw failure("Select a noncentral branch to inherit its parent structure")
                    }
                    try prepareMutation()
                    store.setBranchSkeleton(nil)
                    return success()
                }
                guard let value = arg(1), let skeleton = Skeleton(rawValue: value) else {
                    throw failure("Unknown skeleton")
                }
                if command == "map-skeleton" { try prepareMutation(); store.setMapSkeleton(skeleton) }
                else if command == "branch-skeleton" {
                    try requireSelection()
                    guard store.selection.contains(where: { $0 != store.sheet.root.id }) else {
                        throw failure("Select a noncentral branch to change its structure")
                    }
                    try prepareMutation()
                    store.setBranchSkeleton(skeleton)
                } else { try prepareMutation(); store.setSkeleton(skeleton) }
            case "theme":
                let name = try required(1, "Theme")
                guard let palette = ThemePalette.named(name) else { throw failure("Unknown theme: " + name) }
                try prepareMutation()
                store.setTheme(palette)
            case "query":
                try prepareMutation()
                store.query = arg(1) ?? ""
            case "fit":
                store.focusID = nil
                store.fitRequest += 1
            case "zoom":
                guard let value = arg(1).flatMap(Double.init), value.isFinite, value > 0 else {
                    throw failure("Zoom must be a positive finite number")
                }
                store.zoom = max(0.002, min(4, value))
            case "view", "set-view":
                guard let value = arg(1), ["map", "outline", "pitch", "zen", "tasks"].contains(value) else {
                    throw failure("Expected map, outline, pitch, zen or tasks")
                }
                try prepareMutation()
                action("show-" + value)
                store.workspaceMode = value
            case "outline", "pitch", "zen", "inspector", "find", "close-mode", "templates",
                 "close-templates", "tasks", "details", "marker", "insert", "close-insert", "minimap":
                action(command)
            default:
                throw failure("Unknown live command: \(command)")
            }
            return success()
        } catch {
            return .init(ok: false, message: error.localizedDescription)
        }
    }
}
