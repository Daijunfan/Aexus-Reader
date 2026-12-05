import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarginCore

// MARK: - Drop Target Zone for MarginNote 4-State Drag & Drop in Outline

enum M4OutlineDropZone: Equatable {
    case insertBefore
    case insertAsChild
    case mergeIntoCard
    case insertAfter
}

@MainActor
func isOutlineStudyRouteActive(in store: MarginWorkspaceStore) -> Bool {
    guard case .studySet(let studySetID) = store.activeRoute else { return false }
    return store.activeStudySet?.id == studySetID
}

@MainActor
func isOutlineScopeRoot(_ nodeID: String, in store: MarginWorkspaceStore) -> Bool {
    store.activeChildMindMapOwnerID == nodeID || store.focusedBranchNodeID == nodeID
}

// MARK: - Shared scope and collapse actions

@MainActor
func activateOutlineNodeScope(_ node: MindMapNode, in store: MarginWorkspaceStore) {
    guard isOutlineStudyRouteActive(in: store),
          node.studySetID == store.activeStudySet?.id else { return }
    var changed = false
    if let focusID = store.focusedBranchNodeID {
        let focusIsInScope = store.nodes.first(where: { $0.id == focusID }).map {
            $0.id == node.childMindMapOwnerID || $0.childMindMapOwnerID == node.childMindMapOwnerID
        } ?? false
        let focusContainsNode = focusID == node.id
            || AdvancedMindMapLayoutEngine.isDescendant(node.id, of: focusID, in: store.nodes)
        if !focusIsInScope || !focusContainsNode {
            store.focusedBranchNodeID = nil
            changed = true
        }
    }
    if store.activeChildMindMapOwnerID != node.childMindMapOwnerID {
        store.activeChildMindMapOwnerID = node.childMindMapOwnerID
        changed = true
    }
    if changed { store.layoutRefreshTrigger = UUID() }
}

@MainActor
enum OutlineCollapseActions {
    @discardableResult
    static func apply(
        in store: MarginWorkspaceStore,
        rows: [FlattenedOutlineRow],
        actionName: String,
        shouldCollapse: (FlattenedOutlineRow) -> Bool
    ) -> Bool {
        guard isOutlineStudyRouteActive(in: store),
              let studySet = store.activeStudySet else { return false }
        let now = Date()
        let updates = rows.compactMap { row -> MindMapNode? in
            guard row.hasChildren, row.node.studySetID == studySet.id else { return nil }
            let collapsed = shouldCollapse(row)
            guard row.node.isCollapsed != collapsed else { return nil }
            var node = row.node
            node.isCollapsed = collapsed
            node.updatedAt = now
            return node
        }
        guard !updates.isEmpty else { return true }
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: actionName)
        do {
            try store.database.inTransaction {
                for node in updates { try store.database.upsertNode(node) }
            }
            if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
            store.reloadActiveStudySetContents(for: studySet)
            store.layoutRefreshTrigger = UUID()
            return true
        } catch {
            store.showToast("无法更新大纲折叠状态：\(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - Ordered Sibling 0-Based Index Helper

@MainActor
func orderedOutlineSiblings(
    parentID: String?,
    explicitOwnerID: String? = nil,
    in store: MarginWorkspaceStore
) -> [MindMapNode] {
    let targetOwnerID: String?
    if let explicitOwnerID {
        targetOwnerID = explicitOwnerID
    } else if let p = parentID.flatMap({ pid in store.nodes.first(where: { $0.id == pid }) }) {
        targetOwnerID = p.hasChildMindMap ? p.id : p.childMindMapOwnerID
    } else {
        targetOwnerID = store.activeChildMindMapOwnerID
    }
    return store.nodes
        .filter { $0.parentID == parentID && $0.childMindMapOwnerID == targetOwnerID }
        .sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
}

@MainActor
func orderedOutlineSiblings(of node: MindMapNode, in store: MarginWorkspaceStore) -> [MindMapNode] {
    store.nodes
        .filter {
            $0.studySetID == node.studySetID
                && $0.parentID == node.parentID
                && $0.childMindMapOwnerID == node.childMindMapOwnerID
        }
        .sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
}

@MainActor
func outlineSiblingIndex(
    of nodeID: String,
    parentID: String?,
    in store: MarginWorkspaceStore
) -> Int? {
    guard let node = store.nodes.first(where: { $0.id == nodeID && $0.parentID == parentID }) else { return nil }
    return orderedOutlineSiblings(of: node, in: store).firstIndex(where: { $0.id == nodeID })
}

// MARK: - Drag & Drop Delegate (Proportional Row Height: 22% Top / 56% Mid [40% Merge | 60% Child] / 22% Bottom)

@MainActor
struct OutlineRowDropDelegate: DropDelegate {
    let targetNodeID: String
    let rowSize: CGSize
    let contentTypeIdentifier: String
    @Binding var draggedNodeID: String?
    @Binding var activeDropTarget: (nodeID: String, zone: M4OutlineDropZone)?
    @Binding var sortMode: OutlineSortMode
    let store: MarginWorkspaceStore
    var searchesTitlesOnly: Bool = false
    var searchesEntireStudySet: Bool = false

    private var isScopedSubtreeRootRow: Bool {
        !searchesEntireStudySet && isOutlineScopeRoot(targetNodeID, in: store)
    }

    private func computeZone(location: CGPoint) -> M4OutlineDropZone {
        let h = max(28.0, rowSize.height)
        let w = max(140.0, rowSize.width)
        if !isScopedSubtreeRootRow && location.y < h * 0.22 {
            return .insertBefore
        } else if !isScopedSubtreeRootRow && location.y > h * 0.78 {
            return .insertAfter
        } else if location.x < w * 0.40 {
            return .mergeIntoCard
        } else {
            return .insertAsChild
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isOutlineStudyRouteActive(in: store),
              info.hasItemsConforming(to: [contentTypeIdentifier]),
              let dragged = draggedNodeID, dragged != targetNodeID,
              store.nodes.contains(where: { $0.id == dragged && $0.studySetID == store.activeStudySet?.id }),
              store.nodes.contains(where: { $0.id == targetNodeID && $0.studySetID == store.activeStudySet?.id }),
              (searchesEntireStudySet || !isOutlineScopeRoot(dragged, in: store)) else {
            activeDropTarget = nil
            return DropProposal(operation: .cancel)
        }
        if AdvancedMindMapLayoutEngine.isDescendant(targetNodeID, of: dragged, in: store.nodes) {
            activeDropTarget = nil
            return DropProposal(operation: .cancel)
        }
        let zone = computeZone(location: info.location)
        if activeDropTarget?.nodeID != targetNodeID || activeDropTarget?.zone != zone {
            activeDropTarget = (targetNodeID, zone)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if activeDropTarget?.nodeID == targetNodeID {
            activeDropTarget = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            activeDropTarget = nil
            draggedNodeID = nil
        }
        guard isOutlineStudyRouteActive(in: store),
              info.hasItemsConforming(to: [contentTypeIdentifier]),
              let sourceID = draggedNodeID,
              store.nodes.contains(where: { $0.id == sourceID && $0.studySetID == store.activeStudySet?.id }),
              sourceID != targetNodeID,
              (searchesEntireStudySet || !isOutlineScopeRoot(sourceID, in: store)),
              !AdvancedMindMapLayoutEngine.isDescendant(targetNodeID, of: sourceID, in: store.nodes),
              let target = store.nodes.first(where: { $0.id == targetNodeID && $0.studySetID == store.activeStudySet?.id }) else {
            return false
        }

        let orderedMoving: [String] = {
            if store.selectedNodeIDs.contains(sourceID) && store.selectedNodeIDs.count > 1 {
                let flattenedOrder = OutlineTreeFlattener.flatten(
                    allNodes: store.nodes,
                    excerpts: store.excerpts,
                    activeChildMapOwnerID: store.activeChildMindMapOwnerID,
                    focusedBranchNodeID: store.focusedBranchNodeID,
                    filterCriteria: store.filterCriteria,
                    sortMode: .manualOrder,
                    searchesTitlesOnly: searchesTitlesOnly,
                    searchesEntireStudySet: searchesEntireStudySet
                ).map(\.id)
                var result = flattenedOrder.filter {
                    store.selectedNodeIDs.contains($0) &&
                    (searchesEntireStudySet || !isOutlineScopeRoot($0, in: store)) &&
                    $0 != target.id &&
                    !AdvancedMindMapLayoutEngine.isDescendant(target.id, of: $0, in: store.nodes)
                }
                if !result.contains(sourceID) {
                    result.insert(sourceID, at: 0)
                }
                return result
            }
            return [sourceID]
        }()

        let zone = computeZone(location: info.location)
        // Move selected subtrees as units; a selected child must remain in its
        // selected parent. Merging intentionally keeps its separate semantics.
        let movingRoots = orderedMoving.filter { nodeID in
            !orderedMoving.contains { ancestorID in
                ancestorID != nodeID && AdvancedMindMapLayoutEngine.isDescendant(nodeID, of: ancestorID, in: store.nodes)
            }
        }
        // A whole-study result may belong to another child mind map. Root-level
        // mutations in the store derive their destination owner from this scope.
        if searchesEntireStudySet { activateOutlineNodeScope(target, in: store) }
        switch zone {
        case .insertBefore:
            let validMoving = movingRoots.filter { $0 != target.id && $0 != target.parentID }
            guard !validMoving.isEmpty else { return false }
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "移动卡片层级")
            for nid in validMoving {
                let realTargetIndex = outlineSiblingIndex(of: target.id, parentID: target.parentID, in: store) ?? 0
                store.reparentNode(nodeID: nid, newParentID: target.parentID, insertIndex: realTargetIndex)
            }
        case .insertAfter:
            let validMoving = movingRoots.filter { $0 != target.id && $0 != target.parentID }
            guard !validMoving.isEmpty else { return false }
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "移动卡片层级")
            var anchorID = target.id
            for nid in validMoving {
                let realInsertIndex = outlineSiblingIndex(of: anchorID, parentID: target.parentID, in: store).map { $0 + 1 } ?? 0
                store.reparentNode(nodeID: nid, newParentID: target.parentID, insertIndex: realInsertIndex)
                if outlineSiblingIndex(of: nid, parentID: target.parentID, in: store) != nil {
                    anchorID = nid
                }
            }
        case .insertAsChild:
            let validMoving = movingRoots.filter { $0 != target.id }
            guard !validMoving.isEmpty else { return false }
            MarginUndoManager.shared.recordSnapshot(in: store, actionName: "移动卡片层级")
            if target.isCollapsed {
                var expanded = target
                expanded.isCollapsed = false
                store.updateNode(expanded)
            }
            for nid in validMoving {
                store.reparentNode(nodeID: nid, newParentID: target.id)
            }
        case .mergeIntoCard:
            let safeSources = orderedMoving.filter {
                $0 != target.id && !AdvancedMindMapLayoutEngine.isDescendant(target.id, of: $0, in: store.nodes)
            }
            guard !safeSources.isEmpty else { return false }
            store.mergeNodesWithUndo(sourceIDs: safeSources, intoTargetID: target.id)
        }
        if zone != .mergeIntoCard { sortMode = .manualOrder }
        return true
    }
}

// MARK: - Native AppKit Keyboard Monitor for Tab / ⇧Tab / Return / Arrow / ⌥Arrow / ⌘F / Delete / Esc

struct OutlineKeyboardMonitorRepresentable: NSViewRepresentable {
    weak var store: MarginWorkspaceStore?
    let isInlineEditing: Bool
    let isModalOverlayOpen: Bool
    let onTabIndent: () -> Void
    let onShiftTabOutdent: () -> Void
    let onReturnNewSibling: () -> Void
    let onCmdReturnNewChild: () -> Void
    let onArrowUp: () -> Void
    let onArrowDown: () -> Void
    let onExtendSelectionUp: () -> Void
    let onExtendSelectionDown: () -> Void
    let onSelectAll: () -> Void
    let onArrowLeft: () -> Void
    let onArrowRight: () -> Void
    let onMoveSiblingUp: () -> Void
    let onMoveSiblingDown: () -> Void
    let onFocusSearch: () -> Void
    let onToggleFold: () -> Void
    let onJumpSource: () -> Void
    let onDeleteSelected: () -> Void
    let onCommitInlineEdit: () -> Void
    let onSplitInlineTitle: (String, NSRange) -> Void
    let onMergeInlineTitleBackward: (String) -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> OutlineKeyMonitorNSView {
        let v = OutlineKeyMonitorNSView()
        context.coordinator.attach(to: v)
        return v
    }

    func updateNSView(_ nsView: OutlineKeyMonitorNSView, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class OutlineKeyMonitorNSView: NSView {
        var monitor: Any?
        var mouseMonitor: Any?
        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
            }
        }
    }

    @MainActor
    final class Coordinator {
        var parent: OutlineKeyboardMonitorRepresentable

        init(parent: OutlineKeyboardMonitorRepresentable) {
            self.parent = parent
        }

        private static func outlinePaneRoot(for view: NSView, in win: NSWindow) -> NSView {
            var cur: NSView = view
            while let sup = cur.superview {
                if sup is NSSplitView {
                    return cur
                }
                if sup === win.contentView {
                    return sup
                }
                cur = sup
            }
            return win.contentView ?? cur
        }

        private static func isEffectivelyVisible(_ view: NSView) -> Bool {
            guard !view.isHiddenOrHasHiddenAncestor,
                  view.visibleRect.width > 1,
                  view.visibleRect.height > 1 else {
                return false
            }
            var anc: NSView? = view
            while let cur = anc {
                if cur.alphaValue <= 0.01 { return false }
                if let layer = cur.layer, layer.opacity <= 0.01 { return false }
                anc = cur.superview
            }
            return true
        }

        func attach(to view: OutlineKeyMonitorNSView) {
            view.mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak view] event in
                guard let self, let view, let win = view.window,
                      event.window === win, win.isKeyWindow,
                      win.attachedSheet == nil, NSApp.modalWindow == nil,
                      !self.parent.isInlineEditing, !self.parent.isModalOverlayOpen,
                      let store = self.parent.store,
                      isOutlineStudyRouteActive(in: store),
                      let activeSS = store.activeStudySet,
                      activeSS.viewMode == .splitDocAndOutline || activeSS.viewMode == .outlineOnly else {
                    return event
                }
                guard Self.isEffectivelyVisible(view) else {
                    return event
                }
                let localPt = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(localPt) else {
                    return event
                }
                let hitView = win.contentView?.hitTest(event.locationInWindow)
                if !(hitView is NSTextField) && !(hitView is NSTextView) {
                    let paneRoot = Self.outlinePaneRoot(for: view, in: win)
                    if (win.firstResponder is NSTextView) || (win.firstResponder is NSTextField) {
                        win.makeFirstResponder(nil)
                    } else if let respView = win.firstResponder as? NSView,
                              respView !== win,
                              respView !== win.contentView,
                              !respView.isDescendant(of: paneRoot) {
                        win.makeFirstResponder(nil)
                    }
                }
                return event
            }
            view.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak view] event in
                guard let self,
                      let view,
                      let win = view.window,
                      (event.window == nil || event.window === win),
                      win.isKeyWindow,
                      win.attachedSheet == nil,
                      NSApp.modalWindow == nil,
                      Self.isEffectivelyVisible(view) else {
                    return event
                }
                guard let store = self.parent.store,
                      isOutlineStudyRouteActive(in: store),
                      let activeSS = store.activeStudySet,
                      (activeSS.viewMode == .splitDocAndOutline || activeSS.viewMode == .outlineOnly) else {
                    return event
                }
                guard !store.isOmniSearchPresented,
                      !store.isShortcutHUDPresented,
                      !self.parent.isModalOverlayOpen else {
                    return event
                }
                var firstResp = win.firstResponder
                if firstResp is MindMapInfiniteCanvasNSView {
                    win.makeFirstResponder(nil)
                    firstResp = win.firstResponder
                }

                let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let keyCode = event.keyCode
                let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

                // Cmd + F inside Outline -> focus Outline inline search field
                if flags == [.command] && chars == "f" && activeSS.viewMode == .outlineOnly {
                    self.parent.onFocusSearch()
                    return nil
                }

                // Never hijack IME composition candidate keys (Chinese/Japanese marked text)
                if let markedTextView = firstResp as? NSTextView, markedTextView.hasMarkedText() {
                    return event
                }

                // Never hijack Esc / Tab / Return / Arrows when typing in external TextField/NSTextView (e.g. topbar rename, Card Inspector, Search)
                let isExternalTextResponder = ((firstResp is NSTextView) || (firstResp is NSTextField)) && !self.parent.isInlineEditing
                if isExternalTextResponder {
                    return event
                }

                if !self.parent.isInlineEditing {
                    let paneRoot = Self.outlinePaneRoot(for: view, in: win)
                    if let respView = firstResp as? NSView,
                       !(respView is MindMapInfiniteCanvasNSView),
                       respView !== win,
                       respView !== win.contentView,
                       !respView.isHiddenOrHasHiddenAncestor,
                       !respView.isDescendant(of: paneRoot) {
                        return event
                    }
                }

                // Escape (53)
                if keyCode == 53 && flags.isEmpty {
                    self.parent.onEscape()
                    return nil
                }

                // Tab (48) / Shift+Tab (48 + .shift): indent/outdent in Outline
                if keyCode == 48 && flags.subtracting([.shift]).isEmpty {
                    if flags.contains(.shift) {
                        self.parent.onShiftTabOutdent()
                    } else {
                        self.parent.onTabIndent()
                    }
                    return nil
                }

                // Cmd + Return / Keypad Enter (36 / 76) -> New Child
                if (keyCode == 36 || keyCode == 76) && flags == [.command] {
                    self.parent.onCmdReturnNewChild()
                    return nil
                }

                // Option + Up / Down Arrow -> Reorder sibling in Outline
                if keyCode == 126 && flags == [.option] {
                    self.parent.onMoveSiblingUp()
                    return nil
                }
                if keyCode == 125 && flags == [.option] {
                    self.parent.onMoveSiblingDown()
                    return nil
                }

                // Cmd + L (37) -> Jump to PDF Source
                if keyCode == 37 && flags == [.command] {
                    self.parent.onJumpSource()
                    return nil
                }

                // Cmd + . (47) or Option + Space (49) -> Toggle Fold
                if (keyCode == 47 && flags == [.command]) || (keyCode == 49 && flags == [.option]) {
                    self.parent.onToggleFold()
                    return nil
                }

                if self.parent.isInlineEditing {
                    // Read the native field editor directly: its UTF-16 selection and
                    // latest text may precede SwiftUI's binding update by one event.
                    if let editor = firstResp as? NSTextView, editor.isFieldEditor, flags.isEmpty {
                        if keyCode == 36 || keyCode == 76 {
                            self.parent.onSplitInlineTitle(editor.string, editor.selectedRange())
                            return nil
                        }
                        let selection = editor.selectedRange()
                        if keyCode == 51 && selection.location == 0 && selection.length == 0 {
                            self.parent.onMergeInlineTitleBackward(editor.string)
                            return nil
                        }
                    }
                    if (keyCode == 36 || keyCode == 76) && flags.isEmpty && !(firstResp is NSTextView) {
                        self.parent.onCommitInlineEdit()
                        return nil
                    }
                    return event
                }

                // Native text selection is handled above; these commands select rows.
                if flags == [.command] && chars == "a" {
                    self.parent.onSelectAll()
                    return nil
                }
                if keyCode == 126 && flags == [.shift] {
                    self.parent.onExtendSelectionUp()
                    return nil
                }
                if keyCode == 125 && flags == [.shift] {
                    self.parent.onExtendSelectionDown()
                    return nil
                }

                // Cmd + Delete / Forward Delete (51 / 117) -> Delete selected card(s) with Undo
                if (keyCode == 51 || keyCode == 117) && flags == [.command] {
                    self.parent.onDeleteSelected()
                    return nil
                }

                // Plain Return / Keypad Enter (36 / 76) -> New Sibling
                if (keyCode == 36 || keyCode == 76) && flags.isEmpty {
                    self.parent.onReturnNewSibling()
                    return nil
                }
                // Up Arrow (126)
                if keyCode == 126 && flags.isEmpty {
                    self.parent.onArrowUp()
                    return nil
                }
                // Down Arrow (125)
                if keyCode == 125 && flags.isEmpty {
                    self.parent.onArrowDown()
                    return nil
                }
                // Left Arrow (123) -> Collapse branch or jump to parent (1:1 NSOutlineView / MN4)
                if keyCode == 123 && flags.isEmpty {
                    self.parent.onArrowLeft()
                    return nil
                }
                // Right Arrow (124) -> Expand branch or jump to first child (1:1 NSOutlineView / MN4)
                if keyCode == 124 && flags.isEmpty {
                    self.parent.onArrowRight()
                    return nil
                }

                return event
            }
        }
    }
}


// MARK: - Optional native-style outline indentation drag

@MainActor
struct OutlineRowMovementModifier: ViewModifier {
    let indentationGesturesEnabled: Bool
    let canIndent: Bool
    let canOutdent: Bool
    let palette: MarginThemePalette
    let makeProvider: () -> NSItemProvider
    let onMove: (CGSize) -> Void
    @GestureState private var translation: CGSize = .zero

    init(
        indentationGesturesEnabled: Bool,
        canIndent: Bool,
        canOutdent: Bool,
        palette: MarginThemePalette,
        makeProvider: @escaping () -> NSItemProvider,
        onMove: @escaping (CGSize) -> Void
    ) {
        self.indentationGesturesEnabled = indentationGesturesEnabled
        self.canIndent = canIndent
        self.canOutdent = canOutdent
        self.palette = palette
        self.makeProvider = makeProvider
        self.onMove = onMove
    }

    private var horizontalDirection: Int {
        guard abs(translation.width) >= max(22, abs(translation.height) * 1.3) else { return 0 }
        if translation.width > 0 && canIndent { return 1 }
        if translation.width < 0 && canOutdent { return -1 }
        return 0
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if indentationGesturesEnabled {
            content
                .offset(x: horizontalDirection == 0 ? 0 : max(-28, min(28, translation.width)))
                .overlay(alignment: .trailing) {
                    if horizontalDirection != 0 {
                        Text(horizontalDirection > 0 ? "增加缩进" : "减少缩进")
                            .font(MarginTokens.Typography.sectionHeader)
                            .foregroundStyle(palette.onAccentForeground.color)
                            .padding(.horizontal, MarginTokens.Spacing.sm)
                            .padding(.vertical, MarginTokens.Spacing.xxs)
                            .background(Capsule().fill(palette.accent.color))
                            .padding(.trailing, MarginTokens.Spacing.sm)
                            .allowsHitTesting(false)
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12)
                        .updating($translation) { value, state, _ in
                            state = value.translation
                        }
                        .onEnded { value in
                            onMove(value.translation)
                        }
                )
        } else {
            content.onDrag { makeProvider() }
        }
    }
}
