import Foundation
import CoreGraphics
import Combine

@MainActor public final class MindStore: ObservableObject {
    /// Identifies this live document session even when another store has the same
    /// revision or workbook. History and loading content never replace its identity.
    public let sessionID = UUID()

    @Published public var workbook: Workbook
    @Published public var sheetIndex: Int = 0
    @Published public var selection: Set<UUID> = [] {
        didSet {
            if selection.isEmpty {
                if primarySelectedID != nil { primarySelectedID = nil }
            } else if selection.count == 1, let only = selection.first {
                if primarySelectedID != only { primarySelectedID = only }
            } else if let primary = primarySelectedID, !selection.contains(primary) {
                primarySelectedID = nil
            }
        }
    }
    public var primarySelectedID: UUID? = nil
    @Published public var selectedAnnotation: SelectedAnnotation? = nil
    @Published public var pendingRelationshipSourceID: UUID? = nil
    @Published public var copiedStyle: TopicStyle? = nil
    @Published public var editingID: UUID? = nil
    @Published public var zoom: Double = 1
    @Published public var query = ""
    @Published public private(set) var visibleTopicIDs: Set<UUID>?
    @Published public var workspaceMode = "map"
    @Published public var focusID: UUID? = nil
    /// Ephemeral (non-persisted) set of topics whose >8-line overflow card has
    /// been interactively expanded on the canvas. Cleared on sheet/workbook reload.
    @Published public var expandedOverflowTopicIDs: Set<UUID> = []
    @Published public var fitRequest = 0
    @Published public var showMinimap = false
    @Published public var fileURL: URL? = nil
    @Published public private(set) var revision = 0
    @Published public private(set) var savedRevision = 0
    public var isDirty: Bool { stateID != savedStateID }
    public func markSaved(url: URL? = nil) {
        if let url, fileURL != url { fileURL = url }
        savedStateID = stateID
        if savedRevision != revision { savedRevision = revision }
    }

    private struct HistoryState {
        let workbook: Workbook
        let sheetIndex: Int
        let selection: Set<UUID>
        let id: UUID
    }

    // Preserve every undo step. Workbooks share their unchanged value storage;
    // an arbitrary snapshot count must not silently truncate document history.
    private var stateID = UUID()
    private var savedStateID: UUID
    private var undoStack: [HistoryState] = []
    private var redoStack: [HistoryState] = []
    /// Tracks a freshly inserted topic awaiting its first inline title commit
    /// so creation + initial naming coalesce into a single undo step.
    private var pendingInitialEditTopicID: UUID? = nil
    private var pendingInitialEditStateID: UUID? = nil

    private func historyState() -> HistoryState {
        HistoryState(workbook: workbook, sheetIndex: sheetIndex, selection: selection, id: stateID)
    }

    private func restore(_ state: HistoryState) {
        pendingInitialEditTopicID = nil
        pendingInitialEditStateID = nil
        stateID = state.id
        workbook = state.workbook
        if sheetIndex != state.sheetIndex { sheetIndex = state.sheetIndex }
        if selection != state.selection { selection = state.selection }
        if selectedAnnotation != nil { selectedAnnotation = nil }
        if pendingRelationshipSourceID != nil { pendingRelationshipSourceID = nil }
        if editingID != nil { editingID = nil }
        if focusID != nil { focusID = nil }
        if !expandedOverflowTopicIDs.isEmpty { expandedOverflowTopicIDs.removeAll() }
        normalize()
        // Revision observers see the restored sheet and normalized selection.
        revision += 1
    }
    private let fallbackSheet = Sheet()

    public init(workbook: Workbook = Workbook()) {
        var normalized = workbook
        if normalized.sheets.isEmpty { normalized.sheets = [Sheet()] }
        normalized.rollUpTaskProgress()
        let activeIndex = normalized.storedActiveSheetIndex
        let rootID = normalized.sheets[activeIndex].root.id
        self.workbook = normalized
        self.savedStateID = stateID
        self.sheetIndex = activeIndex
        self.selection = [rootID]
        self.primarySelectedID = rootID
    }

    /// Capture the visible sheet for Save without making navigation a content edit
    /// or putting transient sheet choices into the undo history.
    public var workbookForSaving: Workbook {
        var result = workbook
        result.metadata["activeSheetId"] = .string(sheet.foreignID ?? sheet.id.uuidString)
        return result
    }

    public var sheet: Sheet {
        guard !workbook.sheets.isEmpty else { return fallbackSheet }
        return workbook.sheets[max(0, min(sheetIndex, workbook.sheets.count - 1))]
    }

    /// An optional host-supplied view of the current sheet. The underlying
    /// workbook, search, undo, and exported file keep the complete map.
    public func showTopics(_ ids: Set<UUID>?) {
        guard visibleTopicIDs != ids else { return }
        visibleTopicIDs = ids
        if let ids {
            let visible = selection.intersection(ids)
            if visible != selection { selection = visible.isEmpty ? [sheet.root.id] : visible }
        }
    }

    public var displayedSheet: Sheet {
        guard let ids = visibleTopicIDs else { return sheet }
        var result = sheet
        var retained: Set<UUID> = []
        func keep(_ topic: Topic, isRoot: Bool = false) -> Topic? {
            let children = topic.children.compactMap { keep($0) }
            guard isRoot || ids.contains(topic.id) || !children.isEmpty else { return nil }
            var copy = topic
            copy.children = children
            if !children.isEmpty { copy.collapsed = false }
            retained.insert(topic.id)
            return copy
        }
        result.floating = result.floating.compactMap { keep($0) }
        if let root = keep(result.root, isRoot: true) { result.root = root }
        result.relationships.removeAll { !retained.contains($0.source) || !retained.contains($0.target) }
        result.boundaries = result.boundaries.compactMap { boundary in
            var copy = boundary
            copy.topics = copy.topics.filter(retained.contains)
            return copy.topics.isEmpty ? nil : copy
        }
        result.summaries = result.summaries.compactMap { summary in
            var copy = summary
            copy.topics = copy.topics.filter(retained.contains)
            return copy.topics.isEmpty ? nil : copy
        }
        return result
    }

    public var selectedID: UUID? {
        if let primary = primarySelectedID, selection.contains(primary) { return primary }
        return orderedSelectionIDs.first
    }
    public var selectedTopic: Topic? { selectedID.flatMap { sheet.find($0) } }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public func transact(_ change: (inout Workbook) -> Void) {
        let before = workbook
        let activeID = sheet.id
        var after = before
        change(&after)
        guard !after.sheets.isEmpty, after != before else { return }
        // Editing one sheet must not walk every inactive sheet's topic tree.
        let previousSheets = Dictionary(before.sheets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in after.sheets.indices {
            if let previous = previousSheets[after.sheets[index].id],
               previous == after.sheets[index] { continue }
            after.sheets[index].rollUpTaskProgress()
        }
        guard after != before else { return }
        pendingInitialEditTopicID = nil
        pendingInitialEditStateID = nil
        let previous = historyState()
        redoStack.removeAll()
        undoStack.append(previous)
        stateID = UUID()
        workbook = after
        // Sheet positions can change without changing the user's active document.
        if let index = after.sheets.firstIndex(where: { $0.id == activeID }), sheetIndex != index {
            sheetIndex = index
        }
        normalize()
        revision += 1
    }

    private func transactInPlace(_ change: (inout Workbook) -> Void) {
        let before = workbook
        let activeID = sheet.id
        var after = before
        change(&after)
        guard !after.sheets.isEmpty, after != before else { return }
        let previousSheets = Dictionary(before.sheets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in after.sheets.indices {
            if let previous = previousSheets[after.sheets[index].id],
               previous == after.sheets[index] { continue }
            after.sheets[index].rollUpTaskProgress()
        }
        guard after != before else { return }
        pendingInitialEditTopicID = nil
        pendingInitialEditStateID = nil
        redoStack.removeAll()
        stateID = UUID()
        workbook = after
        if let index = after.sheets.firstIndex(where: { $0.id == activeID }), sheetIndex != index {
            sheetIndex = index
        }
        normalize()
        revision += 1
    }

    public func modifySheet(_ change: (inout Sheet) -> Void) {
        guard !workbook.sheets.isEmpty else { return }
        let index = max(0, min(sheetIndex, workbook.sheets.count - 1))
        transact { change(&$0.sheets[index]) }
    }

    public func modifyTopic(_ id: UUID, _ change: (inout Topic) -> Void) {
        if pendingInitialEditTopicID == id, pendingInitialEditStateID == stateID,
           let original = sheet.find(id) {
            var probe = original
            change(&probe)
            var titleOnly = original
            titleOnly.title = probe.title
            if probe == titleOnly {
                guard probe.title != original.title else {
                    pendingInitialEditTopicID = nil
                    pendingInitialEditStateID = nil
                    return
                }
                guard !workbook.sheets.isEmpty else { return }
                let index = max(0, min(sheetIndex, workbook.sheets.count - 1))
                transactInPlace { $0.sheets[index].update(id, change) }
                return
            }
        }
        modifySheet { $0.update(id, change) }
    }

    public func setTheme(_ palette: ThemePalette) {
        modifySheet { $0.applyTheme(palette) }
    }

    @discardableResult public func setTaskProgress(_ progress: Int, for id: UUID) -> Bool {
        var found = false
        modifySheet { found = $0.setTaskProgress(progress, for: id) }
        return found
    }

    public func normalize() {
        if workbook.sheets.isEmpty { workbook.sheets = [fallbackSheet] }
        let normalizedIndex = max(0, min(sheetIndex, workbook.sheets.count - 1))
        if sheetIndex != normalizedIndex { sheetIndex = normalizedIndex }
        let active = sheet
        let hadSelection = !selection.isEmpty
        let validIDs: Set<UUID>? = selection.count > 8 ? Set(active.allTopics.map(\.id)) : nil
        func exists(_ id: UUID) -> Bool {
            if let validIDs { return validIDs.contains(id) }
            return active.find(id) != nil
        }
        var validSelection = selection.filter { exists($0) }
        if hadSelection && validSelection.isEmpty { validSelection = [active.root.id] }
        if selection != validSelection { selection = validSelection }
        if let primary = primarySelectedID, !validSelection.contains(primary) {
            primarySelectedID = orderedSelectionIDs.first
        } else if primarySelectedID == nil, let first = orderedSelectionIDs.first {
            primarySelectedID = first
        }
        if let annotation = selectedAnnotation {
            let validAnnotation: Bool
            switch annotation {
            case .boundary(let id): validAnnotation = active.boundaries.contains { $0.id == id }
            case .summary(let id): validAnnotation = active.summaries.contains { $0.id == id }
            case .relationship(let id): validAnnotation = active.relationships.contains { $0.id == id }
            case .callout(let id): validAnnotation = !(active.find(id)?.callout?.isEmpty ?? true)
            }
            if !validAnnotation { selectedAnnotation = nil }
        }
        if let pending = pendingRelationshipSourceID, !exists(pending) {
            pendingRelationshipSourceID = nil
        }
        if let editingID, !exists(editingID) { self.editingID = nil }
        if let focusID, !exists(focusID) { self.focusID = nil }
    }
    public func load(_ book: Workbook, url: URL? = nil, preservingView: Bool = false) {
        guard !book.sheets.isEmpty else { return }
        var normalized = book
        normalized.rollUpTaskProgress()
        let retainedIndex = preservingView ? normalized.sheets.firstIndex { $0.id == sheet.id } : nil
        let activeIndex = retainedIndex ?? normalized.storedActiveSheetIndex
        let activeSheet = normalized.sheets[activeIndex]
        let retainedIDs = retainedIndex.map { _ in Set(activeSheet.allTopics.map(\.id)) }
        let surviving = retainedIDs.map { selection.intersection($0) } ?? []
        let nextSelection = retainedIDs != nil && (selection.isEmpty || !surviving.isEmpty) ? surviving : [activeSheet.root.id]
        let nextPrimary = primarySelectedID.flatMap { nextSelection.contains($0) ? $0 : nil }
        undoStack.removeAll()
        redoStack.removeAll()
        pendingInitialEditTopicID = nil
        pendingInitialEditStateID = nil
        stateID = UUID()
        savedStateID = stateID
        workbook = normalized
        if sheetIndex != activeIndex { sheetIndex = activeIndex }
        if selection != nextSelection { selection = nextSelection }
        primarySelectedID = nextPrimary ?? (nextSelection.count == 1 ? nextSelection.first : nil)
        if selectedAnnotation != nil { selectedAnnotation = nil }
        if pendingRelationshipSourceID != nil { pendingRelationshipSourceID = nil }
        if fileURL != url { fileURL = url }
        if editingID != nil { editingID = nil }
        if let focusID, retainedIDs?.contains(focusID) != true { self.focusID = nil }
        if !expandedOverflowTopicIDs.isEmpty { expandedOverflowTopicIDs.removeAll() }
        if retainedIndex == nil, !query.isEmpty { query = "" }
        revision += 1
        savedRevision = revision
        if retainedIndex == nil { fitRequest += 1 }
    }
    public func createTemplate(_ book:Workbook) {
        guard !book.sheets.isEmpty else { return }
        load(book)
        savedStateID=UUID()
        revision += 1
    }
    public func appendTemplate(_ book: Workbook) {
        guard !book.sheets.isEmpty else { return }
        let first = workbook.sheets.count
        // Clone graph identities together, then preserve both graphs' attachment
        // bytes and the destination manifest namespace while rebasing resources.
        let copy = book.reidentified().rebasingResources(against: workbook)
        transact { target in
            target.sheets.append(contentsOf: copy.sheets)
            for (key, value) in copy.resources where target.resources[key] == nil {
                target.resources[key] = value
            }
            Self.mergeResourceManifest(copy, into: &target)
        }
        switchSheet(first)
    }

    /// Import descriptors only for transferred resources. Workbook-level metadata
    /// and any existing destination descriptors continue to belong to the target.
    private static func mergeResourceManifest(_ imported: Workbook, into target: inout Workbook) {
        guard case .object(let incoming)? = imported.manifest["file-entries"] else { return }
        let existing: [String: JSONValue]
        if let value = target.manifest["file-entries"] {
            guard case .object(let entries) = value else { return }
            existing = entries
        } else {
            existing = [:]
        }
        var merged = existing
        for path in imported.resources.keys where merged[path] == nil {
            if let entry = incoming[path] { merged[path] = entry }
        }
        if merged != existing { target.manifest["file-entries"] = .object(merged) }
    }
    public func setMapSkeleton(_ skeleton:Skeleton) {
        modifySheet{$0.skeleton=skeleton;$0.root.skeleton=nil}
        fitRequest += 1
    }
    public func setBranchSkeleton(_ skeleton: Skeleton?) {
        let ids = selection.subtracting([sheet.root.id])
        guard !ids.isEmpty else { return }
        modifySheet { target in
            // A single branch uses Model's read-only lookup before mutation,
            // preserving shared history storage in every unrelated subtree.
            if ids.count == 1, let id = ids.first {
                target.update(id) { $0.skeleton = skeleton }
                return
            }
            func visit(_ topic: inout Topic) {
                if ids.contains(topic.id) { topic.skeleton = skeleton }
                for index in topic.children.indices { visit(&topic.children[index]) }
            }
            visit(&target.root)
            for index in target.floating.indices { visit(&target.floating[index]) }
        }
        fitRequest += 1
    }
    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(historyState())
        restore(previous)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(historyState())
        restore(next)
    }

    /// Cancels an untouched, freshly inserted topic when the user presses `Esc`
    /// during its initial inline edit, discarding it in one step with no ghost
    /// topic and no phantom redo entry. Returns `false` for existing topics.
    @discardableResult
    public func cancelInitialEditIfPending(for id: UUID) -> Bool {
        guard pendingInitialEditTopicID == id,
              pendingInitialEditStateID == stateID,
              canUndo else {
            return false
        }
        undo()
        redoStack.removeAll()
        return true
    }

    public func select(_ id: UUID, extend: Bool = false) {
        var next: Set<UUID> = extend ? selection : [id]
        if extend {
            if next.contains(id) {
                next.remove(id)
                if primarySelectedID == id {
                    primarySelectedID = nil
                }
            } else {
                next.insert(id)
                primarySelectedID = id
            }
        } else {
            primarySelectedID = id
        }
        if selectedAnnotation != nil { selectedAnnotation = nil }
        if selection != next { selection = next }
        if primarySelectedID == nil, !selection.isEmpty {
            primarySelectedID = orderedSelectionIDs.first
        }
        if let pending = pendingInitialEditTopicID, selection != [pending] {
            pendingInitialEditTopicID = nil
            pendingInitialEditStateID = nil
        }
    }

    public func selectAnnotation(_ annotation: SelectedAnnotation?) {
        if selectedAnnotation != annotation { selectedAnnotation = annotation }
        if annotation != nil, editingID != nil { editingID = nil }
    }

    public func beginInteractiveRelationship(from sourceID: UUID? = nil) {
        let candidate = sourceID ?? selectedID
        guard let candidate, sheet.find(candidate) != nil else { return }
        pendingRelationshipSourceID = candidate
    }

    @discardableResult
    public func completeInteractiveRelationship(to targetID: UUID) -> UUID? {
        guard let source = pendingRelationshipSourceID else { return nil }
        pendingRelationshipSourceID = nil
        guard source != targetID, sheet.find(source) != nil, sheet.find(targetID) != nil else { return nil }
        var createdID: UUID?
        modifySheet { active in
            if let existing = active.relationships.first(where: {
                ($0.source == source && $0.target == targetID) ||
                ($0.source == targetID && $0.target == source)
            }) {
                createdID = existing.id
                return
            }
            let relationship = Relationship(source: source, target: targetID)
            active.relationships.append(relationship)
            createdID = relationship.id
        }
        if let createdID {
            selection = []
            primarySelectedID = nil
            selectedAnnotation = .relationship(createdID)
            editingID = nil
        }
        return createdID
    }

    public func cancelInteractiveRelationship() {
        if pendingRelationshipSourceID != nil { pendingRelationshipSourceID = nil }
    }
    @discardableResult public func addChild(to parent: UUID? = nil, title: String = "Subtopic", edit: Bool = true) -> UUID {
        let topic = Topic(title: title)
        let candidate = parent ?? selectedID
        let destination = candidate.flatMap { sheet.find($0)?.id } ?? sheet.root.id
        var inserted = false
        modifySheet { target in
            inserted = target.update(destination) {
                $0.children.append(topic)
                $0.collapsed = false
            }
            if inserted { target.revealAncestors(of: topic.id) }
        }
        if inserted {
            selection = [topic.id]
            selectedAnnotation = nil
            editingID = edit ? topic.id : nil
            pendingInitialEditTopicID = edit ? topic.id : nil
            pendingInitialEditStateID = edit ? stateID : nil
        }
        return topic.id
    }

    @discardableResult public func addSibling(title: String = "Topic", edit: Bool = true, before: Bool = false) -> UUID {
        guard let id = selectedID else { return addChild(title: title, edit: edit) }
        let active = sheet
        let parent = active.parent(of: id)
        let floatingIndex = active.floating.firstIndex(where: { $0.id == id })
        guard parent != nil || floatingIndex != nil else {
            return addChild(title: title, edit: edit)
        }
        let topic = Topic(title: title)
        var inserted = false
        modifySheet { target in
            if let parent {
                target.update(parent) {
                    guard let index = $0.children.firstIndex(where: { $0.id == id }) else { return }
                    $0.children.insert(topic, at: index + (before ? 0 : 1))
                    $0.collapsed = false
                    inserted = true
                }
            } else if let index = floatingIndex {
                // Floating siblings stay independent and receive no copied offset.
                target.floating.insert(topic, at: index + (before ? 0 : 1))
                inserted = true
            }
            // Search can select a hidden topic. Visibility and insertion must
            // share one undo transaction, including every collapsed ancestor.
            if inserted { target.revealAncestors(of: topic.id) }
        }
        if inserted {
            selection = [topic.id]
            selectedAnnotation = nil
            editingID = edit ? topic.id : nil
            pendingInitialEditTopicID = edit ? topic.id : nil
            pendingInitialEditStateID = edit ? stateID : nil
        }
        return topic.id
    }

    public func addParent() {
        guard let id = selectedID, id != sheet.root.id, sheet.find(id) != nil else { return }
        let wrapperID = UUID()
        func wrap(_ original: Topic) -> Topic {
            var child = original
            child.position = nil
            var parent = Topic(id: wrapperID, title: "Parent Topic", children: [child])
            parent.position = original.position
            return parent
        }
        let parentID = sheet.parent(of: id)
        var inserted = false
        modifySheet { target in
            if let parentID {
                target.update(parentID) {
                    guard let index = $0.children.firstIndex(where: { $0.id == id }) else { return }
                    $0.children[index] = wrap($0.children[index])
                    $0.collapsed = false
                    inserted = true
                }
            } else if let index = target.floating.firstIndex(where: { $0.id == id }) {
                target.floating[index] = wrap(target.floating[index])
                inserted = true
            }
            if inserted { target.revealAncestors(of: wrapperID) }
        }
        if inserted {
            selection = [wrapperID]
            selectedAnnotation = nil
            editingID = wrapperID
            pendingInitialEditTopicID = wrapperID
            pendingInitialEditStateID = stateID
        }
    }
    public func addFloating(at p:CGPoint,title:String="Floating Topic") {
        var t=Topic(title:title);t.position=p
        modifySheet{$0.floating.append(t)}
        selection=[t.id];selectedAnnotation=nil;editingID=t.id
        pendingInitialEditTopicID = t.id
        pendingInitialEditStateID = stateID
    }
    public func deleteSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        modifySheet { $0.removeTopics(ids) }
    }
    public func rename(_ id:UUID,_ title:String) { modifyTopic(id){$0.title=title} }
    public func toggleCollapse() { if let id=selectedID {modifyTopic(id){$0.collapsed.toggle()}} }
    public func setSkeleton(_ skeleton:Skeleton) { if selection.contains(sheet.root.id) || selection.isEmpty {setMapSkeleton(skeleton)} else {setBranchSkeleton(skeleton)} }
    public func move(_ id: UUID, to parent: UUID?, index: Int? = nil, position: CGPoint? = nil) {
        var moved = false
        modifySheet { moved = $0.move(id, to: parent, index: index, position: position) }
        if moved { selection = [id] }
    }
    private var orderedSelectionIDs: [UUID] {
        guard !selection.isEmpty else { return [] }
        let active = sheet
        var remaining = selection
        var result: [UUID] = []
        result.reserveCapacity(selection.count)
        var pending = Array(([active.root] + active.floating).reversed())
        while let topic = pending.popLast() {
            if remaining.remove(topic.id) != nil {
                result.append(topic.id)
                if remaining.isEmpty { break }
            }
            pending.append(contentsOf: topic.children.reversed())
        }
        return result
    }

    public func addRelationship() {
        let ids = orderedSelectionIDs
        guard let first = ids.first else { return }
        let source: UUID
        let target: UUID
        if ids.count > 1 {
            source = first
            target = ids[1]
        } else {
            source = sheet.root.id
            target = first
        }
        guard source != target else { return }
        modifySheet { active in
            guard !active.relationships.contains(where: {
                ($0.source == source && $0.target == target) ||
                ($0.source == target && $0.target == source)
            }) else { return }
            active.relationships.append(Relationship(source: source, target: target))
        }
    }

    public func addBoundary() {
        let ids = orderedSelectionIDs
        guard !ids.isEmpty else { return }
        modifySheet { $0.boundaries.append(Boundary(topics: ids)) }
    }

    public func addSummary() {
        let ids = orderedSelectionIDs
        guard !ids.isEmpty else { return }
        modifySheet { $0.summaries.append(Summary(topics: ids)) }
    }
    public func addCallout() {
        guard let id = selectedID else { return }
        modifyTopic(id) { topic in
            guard topic.callout?.isEmpty ?? true else { return }
            topic.callout = "Callout"
        }
    }
    public func addSheet() { addSheet(skeleton: nil, title: "Sheet \(workbook.sheets.count + 1)") }
    public func addSheet(skeleton: Skeleton?, title: String) {
        let new = Sheet.blankMindMap(title: title, skeleton: skeleton)
        transact { $0.sheets.append(new) }
        switchSheet(workbook.sheets.count - 1)
    }
    public func switchSheet(_ index: Int) {
        guard workbook.sheets.indices.contains(index) else { return }
        pendingInitialEditTopicID = nil
        pendingInitialEditStateID = nil
        if sheetIndex != index { sheetIndex = index }
        let rootID = sheet.root.id
        let rootSelection: Set<UUID> = [rootID]
        if selection != rootSelection { selection = rootSelection }
        primarySelectedID = rootID
        if selectedAnnotation != nil { selectedAnnotation = nil }
        if pendingRelationshipSourceID != nil { pendingRelationshipSourceID = nil }
        if editingID != nil { editingID = nil }
        if focusID != nil { focusID = nil }
        if !expandedOverflowTopicIDs.isEmpty { expandedOverflowTopicIDs.removeAll() }
        fitRequest += 1
    }
    /// Toggles ephemeral in-canvas full-text expansion for an overflowing topic.
    public func toggleOverflowExpansion(_ id: UUID) {
        if expandedOverflowTopicIDs.contains(id) {
            expandedOverflowTopicIDs.remove(id)
        } else {
            expandedOverflowTopicIDs.insert(id)
        }
    }
    public func renameSheet(_ index:Int,_ name:String) {transact{if $0.sheets.indices.contains(index){$0.sheets[index].title=name}}}
    public func deleteSheet(_ index: Int) {
        guard workbook.sheets.count > 1, workbook.sheets.indices.contains(index) else { return }
        let activeID = sheet.id
        transact { $0.sheets.remove(at: index) }
        if sheet.id != activeID { switchSheet(sheetIndex) }
    }
    public func duplicateSheet(_ index:Int) {guard workbook.sheets.indices.contains(index) else{return};let s=workbook.sheets[index].duplicated();transact{$0.sheets.insert(s,at:index+1)};switchSheet(index+1)}
    public func reorderSheet(_ from: Int, _ to: Int) {
        guard from != to, workbook.sheets.indices.contains(from),
              workbook.sheets.indices.contains(to) else { return }
        transact {
            let moved = $0.sheets.remove(at: from)
            $0.sheets.insert(moved, at: to)
        }
    }
    public var selectedBranches:[Topic] {
        var result:[Topic]=[],stack=Array(([sheet.root]+sheet.floating).reversed())
        while let t=stack.popLast() {
            if selection.contains(t.id){result.append(t)}
            else{stack.append(contentsOf:t.children.reversed())}
        }
        return result
    }
    public func paste(_ topic:Topic) {paste([topic])}
    public func paste(_ topics:[Topic]) {
        guard !topics.isEmpty else{return}
        func attachedCopy(_ topic: Topic) -> Topic {
            var copy = topic
            // Positions are canvas coordinates, not offsets relative to a new
            // parent. Retaining them would paste directly over the originals.
            copy.position = nil
            copy.children = topic.children.map(attachedCopy)
            return copy
        }
        let copies = Topic.reidentified(topics).map(attachedCopy)
        guard !copies.isEmpty else { return }
        let parent = selectedID.flatMap { sheet.find($0)?.id } ?? sheet.root.id
        modifySheet { sheet in
            guard sheet.update(parent, {
                $0.children.append(contentsOf: copies)
                $0.collapsed = false
            }) else { return }
            sheet.revealAncestors(of: copies[0].id)
        }
        selection = Set(copies.map(\.id))
        selectedAnnotation = nil
        editingID = nil
    }
    public func replaceAll(_ search:String,with replacement:String) {guard !search.isEmpty else{return};func visit(_ t:inout Topic){t.title=t.title.replacingOccurrences(of:search,with:replacement,options:.caseInsensitive);for i in t.children.indices{visit(&t.children[i])}};modifySheet{s in visit(&s.root);for i in s.floating.indices{visit(&s.floating[i])}}}

    // MARK: - Selection & Structure Actions

    public func duplicateSelection() {
        let branches = selectedBranches.filter { $0.id != sheet.root.id }
        guard !branches.isEmpty else { return }
        var createdIDs: [UUID] = []
        modifySheet { active in
            for original in branches {
                var clone = original.reidentified()
                if let parentID = active.parent(of: original.id) {
                    clone.position = nil
                    active.update(parentID) { parent in
                        guard let idx = parent.children.firstIndex(where: { $0.id == original.id }) else { return }
                        parent.children.insert(clone, at: idx + 1)
                        parent.collapsed = false
                        createdIDs.append(clone.id)
                    }
                } else if let floatIdx = active.floating.firstIndex(where: { $0.id == original.id }) {
                    if let pos = original.position {
                        clone.position = CGPoint(x: pos.x + 28, y: pos.y + 28)
                    }
                    active.floating.insert(clone, at: floatIdx + 1)
                    createdIDs.append(clone.id)
                }
            }
        }
        if !createdIDs.isEmpty {
            selection = Set(createdIDs)
            primarySelectedID = createdIDs.first
            selectedAnnotation = nil
            editingID = nil
        }
    }

    @discardableResult
    public func reorderSibling(direction: Int) -> Bool {
        guard direction != 0, let id = selectedID, id != sheet.root.id else { return false }
        let step = direction < 0 ? -1 : 1
        var moved = false
        modifySheet { active in
            if let parentID = active.parent(of: id) {
                active.update(parentID) { parent in
                    guard let index = parent.children.firstIndex(where: { $0.id == id }) else { return }
                    let target = index + step
                    guard parent.children.indices.contains(target) else { return }
                    let item = parent.children.remove(at: index)
                    parent.children.insert(item, at: target)
                    moved = true
                }
            } else if let index = active.floating.firstIndex(where: { $0.id == id }) {
                let target = index + step
                guard active.floating.indices.contains(target) else { return }
                let item = active.floating.remove(at: index)
                active.floating.insert(item, at: target)
                moved = true
            }
        }
        return moved
    }

    public func sortSubtopics(of topicID: UUID? = nil, by order: TopicSortOrder) {
        let targetID = topicID ?? selectedID ?? sheet.root.id
        func priorityRank(_ topic: Topic) -> Int {
            for marker in topic.markers {
                let lower = marker.lowercased()
                if lower.hasPrefix("priority-"), let n = Int(lower.dropFirst(9)) { return n }
                if lower.hasPrefix("priority"), let n = Int(lower.dropFirst(8)) { return n }
            }
            return Int.max
        }
        func dueString(_ topic: Topic) -> String? {
            let trimmed = topic.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }
        func progressValue(_ topic: Topic) -> Int {
            topic.derivedTaskProgress ?? topic.task?.progress ?? -1
        }
        func titleLess(_ a: Topic, _ b: Topic) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        modifySheet { active in
            active.update(targetID) { parent in
                guard parent.children.count > 1 else { return }
                parent.children.sort { a, b in
                    switch order {
                    case .titleAsc:
                        return titleLess(a, b)
                    case .titleDesc:
                        return a.title.localizedStandardCompare(b.title) == .orderedDescending
                    case .priority:
                        let pa = priorityRank(a), pb = priorityRank(b)
                        return pa != pb ? pa < pb : titleLess(a, b)
                    case .dueDate:
                        switch (dueString(a), dueString(b)) {
                        case let (da?, db?):
                            return da != db ? da < db : titleLess(a, b)
                        case (_?, nil): return true
                        case (nil, _?): return false
                        case (nil, nil): return titleLess(a, b)
                        }
                    case .progress:
                        let pa = progressValue(a), pb = progressValue(b)
                        return pa != pb ? pa > pb : titleLess(a, b)
                    }
                }
            }
        }
    }

    // MARK: - Style Actions

    public func copyStyle() {
        guard let topic = selectedTopic else { return }
        copiedStyle = topic.style
    }

    public func pasteStyle() {
        guard let style = copiedStyle, !selection.isEmpty else { return }
        let ids = selection
        modifySheet { active in
            for id in ids {
                active.update(id) { $0.style = style }
            }
        }
    }

    public func resetStyle() {
        guard !selection.isEmpty else { return }
        let ids = selection
        modifySheet { active in
            for id in ids {
                active.update(id) { $0.style = TopicStyle() }
            }
        }
    }

    public func applyQuickStyle(_ preset: QuickStylePreset) {
        guard !selection.isEmpty else { return }
        let ids = selection
        modifySheet { active in
            for id in ids {
                active.update(id) { topic in
                    switch preset {
                    case .veryImportant:
                        topic.style.fill = "#E64833"
                        topic.style.textColor = "#FFFFFF"
                        topic.style.border = "#C93825"
                        topic.style.bold = true
                        topic.style.strikethrough = false
                        topic.style.fillOpacity = nil
                        topic.style.quickStyle = QuickStylePreset.veryImportant.rawValue
                    case .important:
                        topic.style.fill = "#F59E0B"
                        topic.style.textColor = "#17171B"
                        topic.style.border = "#D97706"
                        topic.style.bold = true
                        topic.style.strikethrough = false
                        topic.style.fillOpacity = nil
                        topic.style.quickStyle = QuickStylePreset.important.rawValue
                    case .crossOut:
                        topic.style.strikethrough = true
                        topic.style.textColor = "#8C939E"
                        topic.style.fillOpacity = 0.6
                        topic.style.quickStyle = QuickStylePreset.crossOut.rawValue
                    case .default:
                        topic.style.fill = nil
                        topic.style.textColor = nil
                        topic.style.border = nil
                        topic.style.bold = nil
                        topic.style.strikethrough = nil
                        topic.style.fillOpacity = nil
                        topic.style.quickStyle = nil
                    }
                }
            }
        }
    }

    public func updateSameLevelStyle() {
        guard let sourceID = selectedID, let sourceTopic = sheet.find(sourceID) else { return }
        let sourceStyle = sourceTopic.style
        func depth(of target: UUID, in topic: Topic, current: Int) -> Int? {
            if topic.id == target { return current }
            for child in topic.children {
                if let found = depth(of: target, in: child, current: current + 1) { return found }
            }
            return nil
        }
        let targetDepth: Int
        if let d = depth(of: sourceID, in: sheet.root, current: 0) {
            targetDepth = d
        } else if let d = sheet.floating.lazy.compactMap({ depth(of: sourceID, in: $0, current: 1) }).first {
            targetDepth = d
        } else {
            return
        }
        modifySheet { active in
            func apply(_ topic: inout Topic, current: Int) {
                if current == targetDepth { topic.style = sourceStyle }
                for index in topic.children.indices { apply(&topic.children[index], current: current + 1) }
            }
            apply(&active.root, current: 0)
            for index in active.floating.indices { apply(&active.floating[index], current: 1) }
        }
    }

    // MARK: - Fold & Task & Branch Actions

    public func expandAll() {
        modifySheet { active in
            func visit(_ topic: inout Topic) {
                if topic.collapsed { topic.collapsed = false }
                for index in topic.children.indices { visit(&topic.children[index]) }
            }
            visit(&active.root)
            for index in active.floating.indices { visit(&active.floating[index]) }
        }
    }

    public func collapseAll() {
        modifySheet { active in
            func visit(_ topic: inout Topic, depth: Int) {
                if depth >= 1 && !topic.children.isEmpty { topic.collapsed = true }
                for index in topic.children.indices { visit(&topic.children[index], depth: depth + 1) }
            }
            active.root.collapsed = false
            visit(&active.root, depth: 0)
            for index in active.floating.indices { visit(&active.floating[index], depth: 1) }
        }
    }

    public func expandToLevel(_ level: Int) {
        let clamped = max(0, level)
        modifySheet { active in
            func visit(_ topic: inout Topic, depth: Int) {
                if topic.children.isEmpty {
                    topic.collapsed = false
                } else {
                    topic.collapsed = depth >= clamped
                }
                for index in topic.children.indices { visit(&topic.children[index], depth: depth + 1) }
            }
            visit(&active.root, depth: 0)
            for index in active.floating.indices { visit(&active.floating[index], depth: 1) }
        }
    }

    public func expandSubtree(of id: UUID? = nil) {
        guard let targetID = id ?? selectedID else { return }
        modifySheet { active in
            active.update(targetID) { root in
                func visit(_ topic: inout Topic) {
                    if topic.collapsed { topic.collapsed = false }
                    for index in topic.children.indices { visit(&topic.children[index]) }
                }
                visit(&root)
            }
        }
    }

    public func collapseSubtree(of id: UUID? = nil) {
        guard let targetID = id ?? selectedID else { return }
        modifySheet { active in
            let isSheetRoot = targetID == active.root.id
            active.update(targetID) { root in
                func visit(_ topic: inout Topic, isRootNode: Bool) {
                    if !topic.children.isEmpty {
                        topic.collapsed = isRootNode ? false : true
                    }
                    for index in topic.children.indices { visit(&topic.children[index], isRootNode: false) }
                }
                visit(&root, isRootNode: isSheetRoot)
            }
        }
    }

    /// Initializes a new incomplete task (`progress: 0`) on each target topic
    /// that does not already have one, preserving existing tasks untouched.
    @discardableResult
    public func addTask(on ids: Set<UUID>? = nil) -> Bool {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return false }
        var added = false
        modifySheet { active in
            for id in targets {
                active.update(id) { topic in
                    if topic.task == nil {
                        topic.task = TaskInfo()
                        added = true
                    }
                }
            }
        }
        return added
    }

    @discardableResult
    public func toggleTaskCompletion(id: UUID) -> Bool {
        guard let topic = sheet.find(id) else { return false }
        let current = topic.derivedTaskProgress ?? topic.task?.progress ?? 0
        let next = current >= 100 ? 0 : 100
        return setTaskProgress(next, for: id)
    }

    /// Cross-sheet navigation to a topic by UUID: searches all sheets, switches
    /// `sheetIndex` if needed, expands all collapsed ancestors, clears conflicting
    /// focus/annotation state, and selects `[id]`.
    @discardableResult
    public func navigateToTopic(id: UUID) -> Bool {
        guard let targetSheetIndex = workbook.sheets.firstIndex(where: { $0.find(id) != nil }) else {
            return false
        }
        if sheetIndex != targetSheetIndex {
            sheetIndex = targetSheetIndex
            if pendingRelationshipSourceID != nil { pendingRelationshipSourceID = nil }
            if editingID != nil { editingID = nil }
            if focusID != nil { focusID = nil }
        } else if let currentFocus = focusID,
                  currentFocus != id,
                  sheet.find(currentFocus)?.find(id) == nil {
            focusID = nil
        }
        modifySheet { active in
            _ = active.revealAncestors(of: id)
        }
        if selectedAnnotation != nil { selectedAnnotation = nil }
        if editingID != nil { editingID = nil }
        selection = [id]
        primarySelectedID = id
        return true
    }

    /// Cross-sheet navigation resolving either a UUID string or a native `foreignID`.
    @discardableResult
    public func navigateToTopic(reference: String) -> Bool {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let uuid = UUID(uuidString: trimmed), navigateToTopic(id: uuid) {
            return true
        }
        for s in workbook.sheets {
            if let match = s.allTopics.first(where: { $0.foreignID == trimmed }) {
                return navigateToTopic(id: match.id)
            }
        }
        return false
    }

    public func newSheetFromSelectedBranch() {
        guard let branch = selectedTopic else { return }
        var clonedRoot = branch.reidentified()
        clonedRoot.position = nil
        clonedRoot.collapsed = false
        let source = sheet
        let trimmedTitle = clonedRoot.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var newSheet = Sheet(title: trimmedTitle.isEmpty ? "Branch" : trimmedTitle, root: clonedRoot)
        newSheet.skeleton = clonedRoot.skeleton ?? source.skeleton
        clonedRoot.skeleton = nil
        newSheet.root = clonedRoot
        newSheet.theme = source.theme
        newSheet.options = source.options
        newSheet.numberingStyle = source.numberingStyle
        newSheet.globalFont = source.globalFont
        newSheet.allowOverlap = source.allowOverlap
        newSheet.showLegend = source.showLegend
        newSheet.taperedDefault = source.taperedDefault
        let insertIndex = min(sheetIndex + 1, workbook.sheets.count)
        transact { target in
            target.sheets.insert(newSheet, at: insertIndex)
        }
        switchSheet(insertIndex)
    }

    public func setSticker(_ sticker: String?, on ids: Set<UUID>? = nil) {
        let targets = ids ?? selection
        guard !targets.isEmpty else { return }
        let normalized = sticker?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (normalized?.isEmpty == false) ? normalized : nil
        modifySheet { active in
            for id in targets {
                active.update(id) { $0.sticker = value }
            }
        }
    }

    public func setTopicFixedWidth(_ width: Double?, on id: UUID) {
        let normalized = width.map { max(48, min(1200, $0)) }
        modifyTopic(id) { $0.style.fixedWidth = normalized }
    }

    // MARK: - Annotation Mutations

    public func updateBoundaryStyle(
        _ id: UUID,
        shape: String?? = nil,
        fillColor: String?? = nil,
        borderColor: String?? = nil,
        borderWidth: Double?? = nil,
        lineStyle: String?? = nil
    ) {
        modifySheet { active in
            guard let index = active.boundaries.firstIndex(where: { $0.id == id }) else { return }
            if let shape { active.boundaries[index].shape = Boundary.canonicalShape(shape) }
            if let fillColor { active.boundaries[index].fillColor = fillColor }
            if let borderColor { active.boundaries[index].borderColor = borderColor }
            if let borderWidth { active.boundaries[index].borderWidth = borderWidth }
            if let lineStyle { active.boundaries[index].lineStyle = lineStyle }
        }
    }

    public func updateBoundaryTitle(_ id: UUID, title: String) {
        modifySheet { active in
            guard let index = active.boundaries.firstIndex(where: { $0.id == id }) else { return }
            active.boundaries[index].title = title
        }
    }

    public func deleteBoundary(_ id: UUID) {
        modifySheet { active in
            active.boundaries.removeAll { $0.id == id }
        }
        if selectedAnnotation == .boundary(id) { selectedAnnotation = nil }
    }

    public func updateSummary(
        _ id: UUID,
        title: String? = nil,
        braceShape: String?? = nil,
        lineColor: String?? = nil,
        topicStyle: TopicStyle?? = nil
    ) {
        modifySheet { active in
            guard let index = active.summaries.firstIndex(where: { $0.id == id }) else { return }
            if let title { active.summaries[index].title = title }
            if let braceShape { active.summaries[index].braceShape = Summary.canonicalBraceShape(braceShape) }
            if let lineColor { active.summaries[index].lineColor = lineColor }
            if let topicStyle { active.summaries[index].topicStyle = topicStyle }
        }
    }

    public func deleteSummary(_ id: UUID) {
        modifySheet { active in
            active.summaries.removeAll { $0.id == id }
        }
        if selectedAnnotation == .summary(id) { selectedAnnotation = nil }
    }

    public func updateRelationshipStyle(
        _ id: UUID,
        lineStyle: String?? = nil,
        lineShape: String?? = nil,
        lineWidth: Double?? = nil,
        lineColor: String?? = nil,
        startArrow: String?? = nil,
        endArrow: String?? = nil
    ) {
        modifySheet { active in
            guard let index = active.relationships.firstIndex(where: { $0.id == id }) else { return }
            if let lineStyle { active.relationships[index].lineStyle = lineStyle }
            if let lineShape { active.relationships[index].lineShape = lineShape }
            if let lineWidth { active.relationships[index].lineWidth = lineWidth }
            if let lineColor { active.relationships[index].lineColor = lineColor }
            if let startArrow { active.relationships[index].startArrow = startArrow }
            if let endArrow { active.relationships[index].endArrow = endArrow }
        }
    }

    public func updateRelationshipTitle(_ id: UUID, title: String) {
        modifySheet { active in
            guard let index = active.relationships.firstIndex(where: { $0.id == id }) else { return }
            active.relationships[index].title = title
        }
    }

    public func retargetRelationship(_ id: UUID, from: UUID? = nil, to: UUID? = nil) {
        modifySheet { active in
            guard let index = active.relationships.firstIndex(where: { $0.id == id }) else { return }
            let newSource = from ?? active.relationships[index].source
            let newTarget = to ?? active.relationships[index].target
            guard newSource != newTarget,
                  active.find(newSource) != nil,
                  active.find(newTarget) != nil else { return }
            active.relationships[index].source = newSource
            active.relationships[index].target = newTarget
            active.relationships[index].control1 = nil
            active.relationships[index].control2 = nil
        }
    }

    public func resetRelationshipControlPoints(_ id: UUID) {
        modifySheet { active in
            guard let index = active.relationships.firstIndex(where: { $0.id == id }) else { return }
            active.relationships[index].control1 = nil
            active.relationships[index].control2 = nil
        }
    }

    public func deleteRelationship(_ id: UUID) {
        modifySheet { active in
            active.relationships.removeAll { $0.id == id }
        }
        if selectedAnnotation == .relationship(id) { selectedAnnotation = nil }
    }

    public func updateCallout(_ text: String?, on topicID: UUID) {
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        modifyTopic(topicID) { topic in
            if let cleaned, !cleaned.isEmpty {
                topic.callout = cleaned
            } else {
                topic.callout = nil
                topic.calloutOffset = nil
                topic.calloutStyle = nil
            }
        }
        if (cleaned?.isEmpty ?? true), selectedAnnotation == .callout(topicID) {
            selectedAnnotation = nil
        }
    }

    public func updateCalloutOffset(_ offset: CGPoint?, on topicID: UUID) {
        modifyTopic(topicID) { topic in
            topic.calloutOffset = offset
        }
    }

    public func updateCalloutStyle(_ style: TopicStyle?, on topicID: UUID) {
        modifyTopic(topicID) { topic in
            topic.calloutStyle = style
        }
    }

    public func deleteSelectedAnnotation() {
        guard let annotation = selectedAnnotation else { return }
        switch annotation {
        case .boundary(let id): deleteBoundary(id)
        case .summary(let id): deleteSummary(id)
        case .relationship(let id): deleteRelationship(id)
        case .callout(let topicID): updateCallout(nil, on: topicID)
        }
        selectedAnnotation = nil
    }

    // MARK: - Live Code Sync & Smart Paste

    /// Applies a parsed live-code sheet onto the active sheet while preserving
    /// stable topic UUIDs (so selection, camera, and animations stay steady),
    /// non-overridden sheet settings, and annotations referencing surviving topics.
    public func applyLiveCodeSheet(
        _ parsed: Sheet,
        preserveTheme: Bool,
        preserveSkeleton: Bool,
        preserveRainbow: Bool,
        preserveTapered: Bool,
        preserveCompact: Bool,
        preserveNumbering: Bool,
        recordUndo: Bool = true
    ) {
        guard !workbook.sheets.isEmpty else { return }
        let idx = max(0, min(sheetIndex, workbook.sheets.count - 1))
        let existing = workbook.sheets[idx]

        var merged = existing
        merged.title = parsed.title.isEmpty ? existing.title : parsed.title
        merged.root = Self.reconcileTopicTree(existing: existing.root, parsed: parsed.root)
        if parsed.floating.isEmpty {
            merged.floating = existing.floating
        } else {
            merged.floating = Self.reconcileTopicList(existing: existing.floating, parsed: parsed.floating)
        }

        if !preserveTheme {
            merged.theme = parsed.theme
            merged.options.background = nil
        }
        if !preserveSkeleton {
            merged.skeleton = parsed.skeleton
            merged.root.skeleton = nil
        }
        if !preserveRainbow {
            merged.options.rainbow = parsed.options.rainbow
        }
        if !preserveTapered {
            merged.taperedDefault = parsed.taperedDefault
        }
        if !preserveCompact {
            merged.options.compact = parsed.options.compact
        }
        if !preserveNumbering {
            merged.options.numbering = parsed.options.numbering
            merged.numberingStyle = parsed.numberingStyle
        }

        // Prune annotations whose referenced topics no longer exist
        let survivingIDs = Set(merged.allTopics.map(\.id))
        merged.relationships = existing.relationships.filter {
            survivingIDs.contains($0.source) && survivingIDs.contains($0.target)
        }
        merged.boundaries = existing.boundaries.compactMap { boundary in
            var copy = boundary
            copy.topics = boundary.topics.filter { survivingIDs.contains($0) }
            return copy.topics.isEmpty ? nil : copy
        }
        merged.summaries = existing.summaries.compactMap { summary in
            var copy = summary
            copy.topics = summary.topics.filter { survivingIDs.contains($0) }
            return copy.topics.isEmpty ? nil : copy
        }
        merged.rollUpTaskProgress()

        guard merged != existing else { return }

        if recordUndo {
            transact { target in
                target.sheets[idx] = merged
            }
        } else {
            var after = workbook
            after.sheets[idx] = merged
            stateID = UUID()
            workbook = after
            normalize()
            revision += 1
        }
    }

    /// Inserts one or more parsed topic subtrees under `parentID` (defaulting to
    /// the current selection or sheet root) as a single Undo step.
    @discardableResult
    public func pasteTopics(_ topics: [Topic], under parentID: UUID? = nil) -> [UUID] {
        guard !topics.isEmpty, !workbook.sheets.isEmpty else { return [] }
        let clones = Topic.reidentified(topics)
        guard !clones.isEmpty else { return [] }
        let targetID: UUID
        if let requested = parentID, sheet.find(requested) != nil {
            targetID = requested
        } else if let selected = selectedID, sheet.find(selected) != nil {
            targetID = selected
        } else {
            targetID = sheet.root.id
        }

        var insertedIDs: [UUID] = []
        modifySheet { active in
            let updated = active.update(targetID) { parent in
                parent.children.append(contentsOf: clones)
                parent.collapsed = false
            }
            if updated {
                active.revealAncestors(of: targetID)
                insertedIDs = clones.map(\.id)
            }
        }
        if !insertedIDs.isEmpty {
            selection = Set(insertedIDs)
            primarySelectedID = insertedIDs.first
            selectedAnnotation = nil
        }
        return insertedIDs
    }

    private static func reconcileTopicTree(existing: Topic, parsed: Topic) -> Topic {
        var result = parsed
        result.id = existing.id
        result.collapsed = existing.collapsed
        result.position = existing.position
        result.foreignID = existing.foreignID
        result.sticker = parsed.sticker ?? existing.sticker
        result.skeleton = parsed.skeleton ?? existing.skeleton
        result.image = parsed.image ?? existing.image
        result.imagePlacement = parsed.imagePlacement ?? existing.imagePlacement
        result.attachmentName = parsed.attachmentName ?? existing.attachmentName
        result.attachmentResource = parsed.attachmentResource ?? existing.attachmentResource
        result.calloutOffset = existing.calloutOffset
        result.calloutStyle = existing.calloutStyle
        result.extras = existing.extras

        // Preserve task start date when parsed task omits it
        if var parsedTask = result.task, parsedTask.start == nil, let existingStart = existing.task?.start {
            parsedTask.start = existingStart
            result.task = parsedTask
        }

        // Preserve non-priority markers (flag, star, people, arrow, symbol, task, etc.)
        let existingNonPriority = existing.markers.filter { !$0.hasPrefix("priority-") }
        var mergedMarkers = parsed.markers
        for marker in existingNonPriority where !mergedMarkers.contains(marker) {
            mergedMarkers.append(marker)
        }
        result.markers = mergedMarkers

        // Merge style: preserve non-overridden existing style properties while applying parsed shape
        var mergedStyle = existing.style
        mergedStyle.shape = parsed.style.shape
        if let fill = parsed.style.fill { mergedStyle.fill = fill }
        if let border = parsed.style.border { mergedStyle.border = border }
        if let textColor = parsed.style.textColor { mergedStyle.textColor = textColor }
        if let fontSize = parsed.style.fontSize { mergedStyle.fontSize = fontSize }
        if let fontName = parsed.style.fontName { mergedStyle.fontName = fontName }
        if parsed.style.lineWidth != 2 { mergedStyle.lineWidth = parsed.style.lineWidth }
        if parsed.style.lineStyle != "curve" { mergedStyle.lineStyle = parsed.style.lineStyle }
        if parsed.style.tapered { mergedStyle.tapered = true }
        if parsed.style.handDrawn { mergedStyle.handDrawn = true }
        if let fillOpacity = parsed.style.fillOpacity { mergedStyle.fillOpacity = fillOpacity }
        if let borderWidth = parsed.style.borderWidth { mergedStyle.borderWidth = borderWidth }
        if let borderDash = parsed.style.borderDash { mergedStyle.borderDash = borderDash }
        if let branchDash = parsed.style.branchDash { mergedStyle.branchDash = branchDash }
        if let bold = parsed.style.bold { mergedStyle.bold = bold }
        if let italic = parsed.style.italic { mergedStyle.italic = italic }
        if let underline = parsed.style.underline { mergedStyle.underline = underline }
        if let strikethrough = parsed.style.strikethrough { mergedStyle.strikethrough = strikethrough }
        if let textAlignment = parsed.style.textAlignment { mergedStyle.textAlignment = textAlignment }
        if let fixedWidth = parsed.style.fixedWidth { mergedStyle.fixedWidth = fixedWidth }
        if let branchColor = parsed.style.branchColor { mergedStyle.branchColor = branchColor }
        if let fontWeight = parsed.style.fontWeight { mergedStyle.fontWeight = fontWeight }
        if let textCase = parsed.style.textCase { mergedStyle.textCase = textCase }
        if let shadow = parsed.style.shadow { mergedStyle.shadow = shadow }
        if let quickStyle = parsed.style.quickStyle { mergedStyle.quickStyle = quickStyle }
        result.style = mergedStyle

        result.children = reconcileTopicList(existing: existing.children, parsed: parsed.children)
        return result
    }

    private static func reconcileTopicList(existing: [Topic], parsed: [Topic]) -> [Topic] {
        guard !existing.isEmpty else { return parsed }
        var usedIndices: Set<Int> = []
        var matchedExisting: [Int?] = Array(repeating: nil, count: parsed.count)

        // Pass 1: exact title match (in order, supporting duplicate titles cleanly)
        for (pIdx, pTopic) in parsed.enumerated() {
            if let eIdx = existing.indices.first(where: { !usedIndices.contains($0) && existing[$0].title == pTopic.title }) {
                usedIndices.insert(eIdx)
                matchedExisting[pIdx] = eIdx
            }
        }

        // Pass 2: positional fallback for in-place renames during live typing
        for pIdx in parsed.indices where matchedExisting[pIdx] == nil {
            if pIdx < existing.count && !usedIndices.contains(pIdx) {
                usedIndices.insert(pIdx)
                matchedExisting[pIdx] = pIdx
            }
        }

        return parsed.enumerated().map { pIdx, pTopic in
            if let eIdx = matchedExisting[pIdx] {
                return reconcileTopicTree(existing: existing[eIdx], parsed: pTopic)
            }
            return pTopic
        }
    }
}
