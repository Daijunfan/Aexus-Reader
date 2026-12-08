import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MindMapCore
import MindMapCanvas

private struct OutlineRow: Identifiable, Equatable {
    let id: UUID
    let parentID: UUID?
    let depth: Int
    let siblingIndex: Int
    let siblingCount: Int
    let title: String
    let childCount: Int
    let collapsed: Bool
    let isFloating: Bool
    let notes: String
    let labels: [String]
    let markers: [String]
    let sticker: String?
    let hasEquation: Bool
    let hasImage: Bool
    let hasTask: Bool
    let progress: Int?
    let dueDate: String?
    let link: String?
    let matchesSearch: Bool

    var canMoveUp: Bool { siblingIndex > 0 }
    var canMoveDown: Bool { siblingIndex + 1 < siblingCount }
    var canIndent: Bool { parentID != nil && siblingIndex > 0 }
    var isCentral: Bool { parentID == nil && !isFloating }
    var hasNotes: Bool { !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasLink: Bool { !(link?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    var isTaskCompleted: Bool { (progress ?? 0) >= 100 }
}

private struct OutlineProjectionKey: Equatable {
    let sheetID: UUID
    let revision: Int
    let query: String
    let visibleTopicIDs: Set<UUID>?
}

private enum OutlineDropPlacement: Equatable {
    case before(UUID)
    case into(UUID)
    case after(UUID)

    var targetID: UUID {
        switch self {
        case .before(let id), .into(let id), .after(let id): return id
        }
    }
}

/// One iterative pre-order projection, not a recursive SwiftUI tree.
private enum OutlineProjection {
    static func rows(for sheet: Sheet, query: String) -> [OutlineRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searching = !term.isEmpty
        var pending: [(node: Topic, parent: UUID?, depth: Int, siblingIndex: Int, siblingCount: Int)] =
            sheet.floating.enumerated().reversed().map { ($0.element, nil, 0, $0.offset, sheet.floating.count) }
        pending.append((sheet.root, nil, 0, 0, 1))
        var rows: [OutlineRow] = []
        var seen = Set<UUID>()
        while let item = pending.popLast() {
            let topic = item.node
            guard seen.insert(topic.id).inserted else { continue }
            let matches = searching && (
                topic.displayTitle.localizedStandardContains(term)
                || topic.notes.localizedStandardContains(term)
                || topic.labels.contains { $0.localizedStandardContains(term) }
                || topic.markers.contains { $0.localizedStandardContains(term) }
                || topic.link?.localizedStandardContains(term) == true
                || topic.equation?.localizedStandardContains(term) == true
                || topic.callout?.localizedStandardContains(term) == true
            )
            let derived = topic.derivedTaskProgress ?? topic.task?.progress
            rows.append(OutlineRow(
                id: topic.id,
                parentID: item.parent,
                depth: item.depth,
                siblingIndex: item.siblingIndex,
                siblingCount: item.siblingCount,
                title: topic.title,
                childCount: topic.children.count,
                collapsed: topic.collapsed,
                isFloating: item.depth == 0 && topic.id != sheet.root.id,
                notes: topic.notes,
                labels: topic.labels,
                markers: topic.markers,
                sticker: topic.sticker?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? topic.sticker : nil,
                hasEquation: !(topic.equation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true),
                hasImage: topic.image != nil,
                hasTask: topic.task != nil,
                progress: derived,
                dueDate: topic.task?.due,
                link: topic.link,
                matchesSearch: matches
            ))
            if searching || !topic.collapsed {
                for child in topic.children.enumerated().reversed() {
                    pending.append((child.element, topic.id, item.depth + 1, child.offset, topic.children.count))
                }
            }
        }
        guard searching else { return rows }
        // Reverse pre-order propagates matching descendants to their ancestors
        // in linear time, including when branches are normally collapsed.
        var included = Set<UUID>()
        for row in rows.reversed() where row.matchesSearch || included.contains(row.id) {
            included.insert(row.id)
            if let parent = row.parentID { included.insert(parent) }
        }
        return rows.filter { included.contains($0.id) }
    }
}

/// Native lifetime keeps commit delivery synchronous inside a Workspace action.
@MainActor
private struct OutlineInputCommitRelay: NSViewRepresentable {
    let store: MindStore
    let commit: @MainActor () -> Void
    let isPristine: @MainActor (NSTextView) -> Bool

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView(frame: .zero)
        view.configure(store: store, commit: commit, isPristine: isPristine)
        return view
    }

    func updateNSView(_ nsView: NativeView, context: Context) {
        nsView.configure(store: store, commit: commit, isPristine: isPristine)
    }

    static func dismantleNSView(_ nsView: NativeView, coordinator: Void) {
        nsView.invalidate()
    }

    @MainActor
    final class NativeView: NSView, WorkspaceTopicInputOwner {
        private weak var store: MindStore?
        private var commit: (@MainActor () -> Void)?
        private var isPristine: (@MainActor (NSTextView) -> Bool)?
        private var observing = false

        var topicInputStore: MindStore? { store }
        var topicInputView: NSView { self }
        func ownsPristineTopicEditor(_ editor: NSTextView) -> Bool {
            isPristine?(editor) ?? false
        }

        override var acceptsFirstResponder: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(store: MindStore, commit: @escaping @MainActor () -> Void,
                       isPristine: @escaping @MainActor (NSTextView) -> Bool) {
            self.store = store
            self.commit = commit
            self.isPristine = isPristine
            updateObservation()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateObservation()
        }

        func invalidate() {
            stopObserving()
            commit = nil
            isPristine = nil
            store = nil
        }

        private func updateObservation() {
            guard window != nil, store != nil, commit != nil, isPristine != nil else {
                stopObserving()
                return
            }
            WorkspaceInputCommit.registerTopicInputOwner(self)
            guard !observing else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(receiveCommit(_:)),
                name: .xmindCommitInput, object: nil
            )
            observing = true
        }

        private func stopObserving() {
            WorkspaceInputCommit.unregisterTopicInputOwner(self)
            guard observing else { return }
            observing = false
            NotificationCenter.default.removeObserver(self, name: .xmindCommitInput, object: nil)
        }

        @objc private func receiveCommit(_ notification: Notification) {
            guard let host = window, let store,
                  let source = notification.object as? MindStore,
                  source === store, store.editingID != nil else { return }
            if let target = WorkspaceInputCommit.explicitWindowContext {
                guard target.store === store, target.window === host else { return }
            }
            commit?()
        }
    }
}

@MainActor
public struct OutlineView: View {
    @ObservedObject private var store: MindStore
    private let onClose: (() -> Void)?
    @State private var rows: [OutlineRow] = []
    @State private var projectionKey: OutlineProjectionKey?
    @State private var rowIndices: [UUID: Int] = [:]
    @State private var matchingCount = 0
    @State private var selectionAnchor: UUID?
    @State private var selectionLead: UUID?
    @State private var editing: UUID?
    @State private var editingSheetID: UUID?
    @State private var originalTitle = ""
    @State private var draft = ""
    @State private var selectAllOnEdit = true
    @State private var pendingTypeEvent: NSEvent? = nil
    @State private var rapidEntryRowID: UUID?
    @State private var expandedNotesIDs: Set<UUID> = []
    @State private var editingNoteID: UUID?
    @State private var noteDraft = ""
    @State private var labelEditorRowID: UUID?
    @State private var newLabelDraft = ""
    @State private var draggingID: UUID?
    @State private var dropPlacement: OutlineDropPlacement?
    @State private var activeLevel: Int? = nil
    @FocusState private var focus: FocusTarget?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    private enum FocusTarget: Hashable {
        case outline, search, noteEditor(UUID)
    }

    /// The workspace owns the composition-aware mode transition. Keeping its
    /// callback optional preserves standalone outlines without an inactive exit.
    public init(store: MindStore, onClose: (() -> Void)? = nil) {
        self.store = store
        self.onClose = onClose
    }

    private var motionDisabled: Bool { reduceMotion || snapshotRecorder != nil }

    private var rowMotion: Animation? {
        MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: motionDisabled)
    }

    private var searching: Bool {
        !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasMarkedInput: Bool {
        WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() == true
    }

    // A range selection has a keyboard lead; UUID ordering is unrelated to
    // the row the user most recently reached with Shift-arrow or Shift-click.
    private var activeRowID: UUID? {
        if let lead = selectionLead, rowIndices[lead] != nil, store.selection.contains(lead) {
            return lead
        }
        return rows.first { store.selection.contains($0.id) }?.id
    }

    public var body: some View {
        VStack(spacing: 0) {
            utilityStrip.snapshotGeometry("outline.toolbar")
            DetailHairline()
            outlineScroll.snapshotGeometry("outline.list")
            DetailHairline()
            footer.snapshotGeometry("outline.footer")
        }
        .foregroundStyle(surface.primaryText)
        .tint(surface.selection)
        .accentColor(surface.selection)
        .onAppear {
            rebuild()
            if let id = store.editingID { beginEditing(id) }
            else { focus = .outline }
        }
        .onDisappear {
            if editing != nil { finishEditing() }
            commitInlineNote()
        }
        .background {
            OutlineInputCommitRelay(store: store, commit: {
                if editing != nil { finishEditing() }
                commitInlineNote()
            }, isPristine: { editor in
                guard let id = editing,
                      editingSheetID == store.sheet.id, store.editingID == id,
                      let field = editor.delegate as? NSTextField,
                      field.accessibilityIdentifier() == "AexusTopicTitleEditor",
                      let topic = store.sheet.find(id) else { return false }
                return originalTitle == topic.title && draft == topic.title &&
                    editor.string == draft
            })
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onChange(of: store.revision) { _, _ in rebuild() }
        .onChange(of: store.sheet.id) { _, _ in
            cancelEditing()
            commitInlineNote()
            expandedNotesIDs.removeAll()
            labelEditorRowID = nil
            draggingID = nil
            dropPlacement = nil
            selectionAnchor = nil
            selectionLead = nil
            activeLevel = nil
            rebuild()
        }
        .onChange(of: store.query) { _, _ in rebuild() }
        .onChange(of: store.visibleTopicIDs) { _, _ in rebuild() }
        .onChange(of: store.editingID) { _, id in
            if let id, id != editing {
                if editing != nil { finishEditing() }
                beginEditing(id)
            } else if id == nil, editing != nil {
                cancelEditing()
            }
        }
        .onChange(of: focus) { previous, next in
            if case .noteEditor(let id) = previous, next != .noteEditor(id), editingNoteID == id {
                commitInlineNote()
            }
        }
    }

    // MARK: - Minimal Inline Utility Strip (Replaces Redundant 4th Header Bar)

    private var utilityStrip: some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                Text(PitchScene.localizedSheetTitle(store.sheet.title, chinese: zh))
                    .font(MindMapTheme.Typography.control.weight(.semibold))
                    .foregroundStyle(surface.primaryText)
                    .lineLimit(1)
            }

            Rectangle()
                .fill(surface.separator)
                .frame(width: MindMapTheme.hairline(for: displayScale), height: 14)
                .accessibilityHidden(true)

            HStack(spacing: 2) {
                Text(zh ? "层级" : "Level")
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(surface.secondaryText)
                    .padding(.trailing, MindMapTheme.Spacing.xxs)
                levelButton("1", level: 1)
                levelButton("2", level: 2)
                levelButton("3", level: 3)
                levelButton(zh ? "全部" : "All", level: nil)
            }
            .padding(2)
            .background(surface.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))

            Spacer(minLength: MindMapTheme.Spacing.md)

            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.search, size: 14)
                    .foregroundStyle(focus == .search ? surface.selection : surface.secondaryText)
                TextField(zh ? "搜索大纲…" : "Search outline", text: $store.query)
                    .textFieldStyle(.plain)
                    .font(MindMapTheme.Typography.control)
                    .focused($focus, equals: .search)
                    .onSubmit {
                        guard !hasMarkedInput else { return }
                        if let match = rows.first(where: \.matchesSearch) {
                            store.select(match.id)
                        }
                        focus = .outline
                    }
                    .onExitCommand {
                        guard !hasMarkedInput else { return }
                        store.query = ""
                        focus = .outline
                    }
                    .accessibilityLabel(zh ? "搜索大纲" : "Search outline")
                if !store.query.isEmpty {
                    Button {
                        guard !hasMarkedInput else { return }
                        store.query = ""
                    } label: {
                        MindMapIcon(.close, size: 12)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(OutlineControlStyle())
                    .accessibilityLabel(zh ? "清除搜索" : "Clear search")
                }
            }
            .padding(.leading, MindMapTheme.Spacing.sm)
            .padding(.trailing, store.query.isEmpty ? MindMapTheme.Spacing.sm : 2)
            .frame(minWidth: 150, idealWidth: 210, maxWidth: 250)
            .frame(height: 28)
            .background(surface.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(focus == .search ? surface.selection : surface.border,
                                  lineWidth: focus == .search ? MindMapTheme.Stroke.border : MindMapTheme.hairline(for: displayScale))
                    .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled),
                               value: focus == .search)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.lg)
        .padding(.vertical, MindMapTheme.Spacing.xs)
        .frame(maxWidth: 780 + MindMapTheme.Spacing.lg * 2)
        .frame(maxWidth: .infinity)
        .background(surface.canvas)
    }

    private func levelButton(_ label: String, level: Int?) -> some View {
        let selected = activeLevel == level && (level != nil || activeLevel == nil)
        return Button {
            applyExpandLevel(level)
        } label: {
            Text(label)
                .font(MindMapTheme.Typography.caption.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? surface.selection : surface.secondaryText)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    selected ? surface.selectionSurface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .mindMapPointingHand()
        .help(level.map { zh ? "展开至第 \($0) 级" : "Expand to Level \($0)" } ?? (zh ? "展开全部" : "Expand All Levels"))
        .accessibilityLabel(level.map { zh ? "展开至第 \($0) 级" : "Expand to Level \($0)" } ?? (zh ? "展开全部" : "Expand All Levels"))
    }

    private func applyExpandLevel(_ level: Int?) {
        guard commitPendingInput() else { return }
        if searching { store.query = "" }
        activeLevel = level
        if let level {
            store.expandToLevel(level)
        } else {
            store.expandAll()
        }
        withAnimation(rowMotion) { rebuild() }
        focus = .outline
    }

    // MARK: - Outline Scroll & List

    private var outlineScroll: some View {
        ScrollViewReader { proxy in
            outlineList(proxy: proxy)
                .onChange(of: store.selection) { _, _ in
                    if let lead = selectionLead, !store.selection.contains(lead) {
                        selectionLead = activeRowID
                    }
                    if let anchor = selectionAnchor, !store.selection.contains(anchor) {
                        selectionAnchor = activeRowID
                    }
                    guard let id = activeRowID else { return }
                    withAnimation(MindMapMotion.animation(MindMapMotion.camera,
                                                        reduceMotion: motionDisabled || editing != nil)) {
                        proxy.scrollTo(id)
                    }
                }
                .onChange(of: editing) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
        }
    }

    private func outlineList(proxy: ScrollViewProxy) -> some View {
        let firstFloatingID = rows.first(where: \.isFloating)?.id
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty && searching { emptySearch }
                ForEach(rows) { row in
                    if row.id == firstFloatingID {
                        floatingSectionHeader
                    }
                    outlineRowContainer(row, proxy: proxy)
                        .id(row.id)
                        .transition(motionDisabled ? .identity :
                            .opacity.combined(with: .offset(y: -MindMapTheme.Spacing.xxs)))
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.xxl)
            .padding(.top, MindMapTheme.Spacing.xxl)
            .padding(.bottom, MindMapTheme.Spacing.xxxl * 2)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(surface.canvas)
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .outline)
        .onKeyPress(phases: [.down, .repeat], action: handleKey)
    }

    private var floatingSectionHeader: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
            Rectangle()
                .fill(surface.separator)
                .frame(height: MindMapTheme.hairline(for: displayScale))
                .padding(.top, MindMapTheme.Spacing.lg)
                .padding(.bottom, MindMapTheme.Spacing.xs)
            Text(zh ? "自由主题" : "Floating Topics")
                .font(MindMapTheme.Typography.section)
                .foregroundStyle(surface.secondaryText)
                .padding(.horizontal, MindMapTheme.Spacing.sm)
                .padding(.bottom, MindMapTheme.Spacing.xxs)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var emptySearch: some View {
        VStack(spacing: MindMapTheme.Spacing.md) {
            MindMapIcon(.search, size: MindMapTheme.Metrics.opticalIcon)
                .foregroundStyle(surface.secondaryText)
                .frame(width: MindMapTheme.Metrics.minimumHitTarget, height: MindMapTheme.Metrics.minimumHitTarget)
                .background(surface.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.card))
            Text(zh ? "未找到匹配的主题" : "No matching topics")
                .font(MindMapTheme.Typography.heading)
                .foregroundStyle(surface.primaryText)
            Text(zh ? "可搜索标题、备注、标签或链接。" : "Search titles, notes, labels, or links.")
                .font(MindMapTheme.Typography.control)
                .foregroundStyle(surface.secondaryText)
            Button(zh ? "清除搜索" : "Clear Search") {
                guard !hasMarkedInput else { return }
                store.query = ""
            }
            .buttonStyle(DetailActionStyle())
            .padding(.top, MindMapTheme.Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, MindMapTheme.Spacing.xxxl * 2)
    }

    // MARK: - Keyboard Ergonomics

    private func handleKey(_ key: KeyPress) -> KeyPress.Result {
        guard focus == .outline, editing == nil,
              WorkspaceInputCommit.activeTextEditor(store: store) == nil else { return .ignored }
        let modifiers = key.modifiers.intersection([.command, .shift, .option, .control])
        if modifiers.contains(.command) {
            guard modifiers == .command else { return .ignored }
            switch key.characters.lowercased() {
            case "c": copySelection(); return .handled
            case "x": copySelection(cutting: true); return .handled
            case "v": pasteSelection(); return .handled
            case "a": selectAllVisible(); return .handled
            case "/":
                if let id = activeRowID, let idx = rowIndices[id], rows[idx].childCount > 0 {
                    toggleRow(rows[idx])
                }
                return .handled
            default:
                guard key.key == .return else { return .ignored }
            }
        }
        if modifiers.contains(.control) { return .ignored }
        if modifiers.contains(.option) {
            guard modifiers == .option,
                  key.key == .upArrow || key.key == .downArrow || key.key == .return else { return .ignored }
        }
        switch key.key {
        case .upArrow:
            if key.modifiers.contains(.option) { moveSibling(-1); return .handled }
            return navigate(-1, extend: key.modifiers.contains(.shift))
        case .downArrow:
            if key.modifiers.contains(.option) { moveSibling(1); return .handled }
            return navigate(1, extend: key.modifiers.contains(.shift))
        case .home: return jump(to: 0, extend: key.modifiers.contains(.shift))
        case .end: return jump(to: rows.count - 1, extend: key.modifiers.contains(.shift))
        case .pageUp: return navigate(-12, extend: key.modifiers.contains(.shift))
        case .pageDown: return navigate(12, extend: key.modifiers.contains(.shift))
        case .space:
            if let id = activeRowID { beginEditing(id) }
            return .handled
        case .leftArrow: return navigateHorizontal(expand: false)
        case .rightArrow: return navigateHorizontal(expand: true)
        case .return: return pressReturn(key.modifiers)
        case .tab: return pressTab(key.modifiers)
        case .delete, .deleteForward:
            deleteSelected()
            return .handled
        case .escape:
            guard key.modifiers.isEmpty else { return .ignored }
            if searching {
                store.query = ""
                return .handled
            }
            guard let onClose else { return .ignored }
            onClose()
            return .handled
        default:
            // Type-to-Edit: typing any printable character on a selected row immediately edits with that character.
            if modifiers.isDisjoint(with: [.command, .control, .option]),
               key.phase == .down,
               let id = activeRowID,
               let scalar = key.characters.unicodeScalars.first,
               key.characters.count == 1,
               scalar.value >= 0x20,
               !(0xF700...0xF8FF).contains(scalar.value),
               !CharacterSet.controlCharacters.contains(scalar),
               !CharacterSet.newlines.contains(scalar) {
                let currentEvent = NSApp?.currentEvent
                let keyDownEvent = currentEvent?.type == .keyDown ? currentEvent : nil
                beginEditing(id, initialText: key.characters, initialEvent: keyDownEvent)
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            if searching {
                Text(zh
                     ? "匹配 \(matchingCount) 项 · 可见 \(rows.count) 项"
                     : "\(matchingCount) match\(matchingCount == 1 ? "" : "es") · \(rows.count) visible")
                    .monospacedDigit()
            }
            if store.selection.count > 1 {
                Text(zh
                     ? (searching ? "·  已选 \(store.selection.count) 项" : "已选 \(store.selection.count) 项")
                     : (searching ? "·  \(store.selection.count) selected" : "\(store.selection.count) selected"))
                    .monospacedDigit()
            }
            Spacer()
            Text(zh
                 ? "↩ 同级  ⇥ 缩进  ⇧⇥ 取消缩进  ⌥↑↓ 排序  ⌘/ 折叠  拖拽移动"
                 : "↩ Sibling  ⇥ Indent  ⇧⇥ Outdent  ⌥↑↓ Reorder  ⌘/ Fold  Drag to Move")
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(MindMapTheme.Typography.caption)
        .foregroundStyle(surface.secondaryText)
        .padding(.horizontal, MindMapTheme.Spacing.lg)
        .padding(.vertical, MindMapTheme.Spacing.xs)
        .background(surface.chrome)
    }

    // MARK: - Row & Inline Metadata Rendering

    @ViewBuilder
    private func outlineRowContainer(_ row: OutlineRow, proxy: ScrollViewProxy) -> some View {
        let isDropBefore = dropPlacement == .before(row.id)
        let isDropInto = dropPlacement == .into(row.id)
        let isDropAfter = dropPlacement == .after(row.id)

        VStack(alignment: .leading, spacing: 0) {
            outlineRow(row, proxy: proxy, isDropInto: isDropInto)
                .opacity(draggingID == row.id ? 0.42 : 1)
                .overlay(alignment: .top) {
                    if isDropBefore {
                        OutlineDropLine(depth: row.depth)
                    }
                }
                .overlay(alignment: .bottom) {
                    if isDropAfter {
                        OutlineDropLine(depth: row.depth)
                    }
                }
                .onDrag {
                    guard !row.isCentral else { return NSItemProvider() }
                    draggingID = row.id
                    return NSItemProvider(object: row.id.uuidString as NSString)
                }
                .onDrop(of: [UTType.text, UTType.plainText], delegate: OutlineRowDropDelegate(
                    row: row,
                    store: store,
                    draggingID: $draggingID,
                    dropPlacement: $dropPlacement,
                    canDrop: { sourceID, placement in canPerformDrop(sourceID: sourceID, placement: placement) },
                    performDrop: { sourceID, placement in executeDrop(sourceID: sourceID, placement: placement) }
                ))

            // Inline Notes preview / expandable editor directly underneath the topic row
            if row.hasNotes || expandedNotesIDs.contains(row.id) || editingNoteID == row.id {
                inlineNotesArea(for: row)
            }
        }
        .padding(.bottom, row.isCentral ? MindMapTheme.Spacing.sm : 0)
    }

    private func outlineRow(_ row: OutlineRow, proxy: ScrollViewProxy, isDropInto: Bool) -> some View {
        let selected = store.selection.contains(row.id)
        let guideHairline = MindMapTheme.hairline(for: displayScale)
        let titleFont: Font = row.isCentral
            ? .system(size: 24, weight: .bold)
            : row.isFloating
                ? .system(size: 14, weight: row.matchesSearch ? .semibold : .medium)
                : row.depth == 1
                    ? .system(size: 15, weight: .semibold)
                    : .system(size: 13.5, weight: row.matchesSearch ? .semibold : .regular)

        return OutlineHoverRow(
            selected: selected,
            focused: focus == .outline,
            isDropInto: isDropInto,
            showFocusInMap: onClose != nil,
            onFocusInMap: {
                guard selectSingle(row.id) else { return }
                onClose?()
            }
        ) {
            HStack(alignment: .center, spacing: MindMapTheme.Spacing.xs) {
                let visibleDepth = min(row.depth, 16)
                if visibleDepth > 0 {
                    Canvas { context, size in
                        var guides = Path()
                        for level in 0..<visibleDepth {
                            let x = CGFloat(level) * MindMapTheme.Spacing.xl + MindMapTheme.Spacing.xl / 2 + guideHairline / 2
                            guides.move(to: CGPoint(x: x, y: 0))
                            guides.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        context.stroke(guides, with: .color(MindMapTheme.separator), lineWidth: guideHairline)
                    }
                    .frame(width: CGFloat(visibleDepth) * MindMapTheme.Spacing.xl)
                    .accessibilityHidden(true)
                }

                // Disclosure triangle or bullet dot (omit bullet on Central H1)
                if !row.isCentral {
                    if row.childCount > 0 {
                        Button {
                            toggleRow(row)
                        } label: {
                            MindMapIcon(.chevronRight, size: 13)
                                .rotationEffect(.degrees(row.collapsed && !searching ? 0 : 90))
                                .animation(rowMotion, value: row.collapsed && !searching)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(OutlineControlStyle())
                        .disabled(searching)
                        .help(row.collapsed ? (zh ? "展开主题 (⌘/)" : "Expand topic (⌘/)") : (zh ? "折叠主题 (⌘/)" : "Collapse topic (⌘/)"))
                        .accessibilityLabel(row.collapsed ? (zh ? "展开主题" : "Expand topic") : (zh ? "折叠主题" : "Collapse topic"))
                        .accessibilityValue(row.collapsed && !searching ? (zh ? "已折叠" : "Collapsed") : (zh ? "已展开" : "Expanded"))
                    } else {
                        Group {
                            if row.isFloating {
                                Circle()
                                    .strokeBorder(surface.secondaryText.opacity(0.6), lineWidth: 1.25)
                                    .frame(width: 6, height: 6)
                            } else {
                                Circle().frame(width: 5, height: 5)
                            }
                        }
                        .foregroundStyle(surface.secondaryText.opacity(0.65))
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    }
                }

                // Interactive clickable Task Checkbox
                if row.hasTask {
                    Button {
                        guard commitPendingInput() else { return }
                        _ = store.toggleTaskCompletion(id: row.id)
                        rebuild()
                    } label: {
                        OutlineTaskCheckbox(completed: row.isTaskCompleted, progress: row.progress ?? 0)
                    }
                    .buttonStyle(.plain)
                    .help(row.isTaskCompleted ? (zh ? "标记为未完成" : "Mark task incomplete") : (zh ? "标记为已完成" : "Mark task complete"))
                    .accessibilityLabel(row.isTaskCompleted ? (zh ? "任务已完成" : "Task complete") : (zh ? "任务未完成" : "Task incomplete"))
                }

                // Inline Sticker
                if let stickerID = row.sticker, let descriptor = StickerCatalog.descriptor(for: stickerID) {
                    StickerGlyph(descriptor, size: 18)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            guard selectRow(row.id) else { return }
                            beginEditing(row.id)
                        }
                        .onTapGesture { _ = selectRow(row.id) }
                }

                // Inline Markers
                ForEach(Array(row.markers.prefix(4).enumerated()), id: \.offset) { _, marker in
                    MarkerGlyph(marker, size: MindMapTheme.Metrics.marker)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            guard selectRow(row.id) else { return }
                            beginEditing(row.id)
                        }
                        .onTapGesture { _ = selectRow(row.id) }
                }

                // Title Editor or Display + Inline Metadata Chips
                if editing == row.id {
                    let editorNSFont: NSFont = row.isCentral
                        ? .systemFont(ofSize: 24, weight: .bold)
                        : row.isFloating
                            ? .systemFont(ofSize: 14, weight: row.matchesSearch ? .semibold : .medium)
                            : row.depth == 1
                                ? .systemFont(ofSize: 15, weight: .semibold)
                                : .systemFont(ofSize: 13.5, weight: row.matchesSearch ? .semibold : .regular)
                    OutlineInlineTextField(
                        text: $draft,
                        placeholder: zh ? "主题" : "Topic",
                        font: editorNSFont,
                        selectAllOnFocus: selectAllOnEdit,
                        initialEvent: pendingTypeEvent,
                        onConsumeInitialEvent: { pendingTypeEvent = nil },
                        onSubmit: {
                            guard !hasMarkedInput else { return }
                            handleEditorReturn(for: row)
                        },
                        onCancel: {
                            guard !hasMarkedInput else { return }
                            cancelEditing()
                            focus = .outline
                        },
                        onTab: { isShift in
                            guard !hasMarkedInput else { return }
                            handleEditorTab(for: row, shift: isShift)
                        },
                        onEndEditing: {
                            if editing == row.id {
                                finishEditing()
                            }
                        }
                    )
                    .padding(.horizontal, MindMapTheme.Spacing.sm)
                    .padding(.vertical, 3)
                    .frame(minHeight: row.isCentral ? 36 : 28)
                    .background(MindMapTheme.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                            .strokeBorder(MindMapTheme.selection, lineWidth: MindMapTheme.Stroke.selection)
                            .allowsHitTesting(false)
                    }
                } else {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        ClozeStyledText.text(
                            row.title,
                            fallback: zh ? "未命名" : "Untitled",
                            accent: MindMapTheme.selection
                        )
                            .font(titleFont)
                            .strikethrough(row.hasTask && row.isTaskCompleted, color: MindMapTheme.secondaryText)
                            .foregroundStyle(
                                row.title.isEmpty || (row.hasTask && row.isTaskCompleted)
                                    ? MindMapTheme.secondaryText
                                    : MindMapTheme.primaryText
                            )
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)

                        if row.matchesSearch {
                            MindMapIcon(.search, size: 13)
                                .foregroundStyle(MindMapTheme.selection)
                        }

                        // Compact Equation badge
                        if row.hasEquation {
                            Text("fx")
                                .font(.system(size: 10.5, weight: .semibold, design: .serif))
                                .italic()
                                .foregroundStyle(MindMapTheme.secondaryText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(MindMapTheme.controlFill, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(MindMapTheme.border.opacity(0.6), lineWidth: 0.5)
                                }
                                .help(zh ? "包含 LaTeX 公式" : "Contains LaTeX equation")
                                .accessibilityLabel(zh ? "公式" : "Equation")
                        }

                        // Compact Image badge
                        if row.hasImage {
                            Image(systemName: "photo")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(MindMapTheme.secondaryText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(MindMapTheme.controlFill, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(MindMapTheme.border.opacity(0.6), lineWidth: 0.5)
                                }
                                .help(zh ? "包含图片" : "Contains image")
                                .accessibilityLabel(zh ? "图片" : "Image")
                        }

                        // Clickable Notes toggle icon
                        if row.hasNotes {
                            Button {
                                toggleInlineNotes(for: row)
                            } label: {
                                MindMapIcon(.notes, size: 13)
                                    .foregroundStyle(expandedNotesIDs.contains(row.id) ? MindMapTheme.selection : MindMapTheme.secondaryText)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        expandedNotesIDs.contains(row.id) ? MindMapTheme.selectionSurface : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(zh ? "展开或收起内联笔记" : "Toggle inline notes")
                            .accessibilityLabel(zh ? "展开或收起内联笔记" : "Toggle inline notes")
                        }

                        // Clickable Hyperlink badge
                        if let link = row.link, row.hasLink {
                            Button {
                                openHyperlink(link, proxy: proxy)
                            } label: {
                                HStack(spacing: 3) {
                                    MindMapIcon(.hyperlink, size: 11)
                                    Text(hyperlinkDisplayLabel(link))
                                        .font(MindMapTheme.Typography.caption)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(MindMapTheme.selection)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MindMapTheme.selectionSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(link)
                            .accessibilityLabel(zh ? "打开链接 \(hyperlinkDisplayLabel(link))" : "Open link \(hyperlinkDisplayLabel(link))")
                        }

                        // Interactive Label chips
                        ForEach(Array(row.labels.prefix(3).enumerated()), id: \.offset) { _, label in
                            Button {
                                labelEditorRowID = row.id
                                newLabelDraft = ""
                            } label: {
                                Text(label)
                                    .font(MindMapTheme.Typography.caption)
                                    .foregroundStyle(MindMapTheme.secondaryText)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(MindMapTheme.controlFill, in: Capsule())
                                    .overlay {
                                        Capsule().strokeBorder(MindMapTheme.border.opacity(0.6), lineWidth: 0.5)
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(zh ? "编辑标签" : "Edit labels")
                        }
                        .popover(isPresented: Binding(
                            get: { labelEditorRowID == row.id },
                            set: { if !$0 && labelEditorRowID == row.id { labelEditorRowID = nil } }
                        )) {
                            labelPopover(for: row)
                        }

                        Spacer(minLength: 0)

                        if let progress = row.progress, (!row.hasTask || (progress > 0 && progress < 100)) {
                            OutlineTaskBadge(progress: progress)
                        }

                        if row.childCount > 0, row.collapsed && !searching {
                            Text("\(row.childCount)")
                                .font(MindMapTheme.Typography.caption.monospacedDigit())
                                .foregroundStyle(MindMapTheme.secondaryText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(MindMapTheme.controlFill, in: Capsule())
                                .contentTransition(.numericText())
                                .animation(rowMotion, value: row.childCount)
                                .transition(motionDisabled ? .identity :
                                    .opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard selectRow(row.id) else { return }
                        beginEditing(row.id)
                    }
                    .onTapGesture { _ = selectRow(row.id) }
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .padding(.vertical, row.isCentral ? MindMapTheme.Spacing.sm : 4)
            .frame(minHeight: row.isCentral ? 44 : 34)
        }
        .contextMenu {
            Button(zh ? "重命名" : "Rename") {
                guard selectSingle(row.id) else { return }
                beginEditing(row.id)
            }
            if let onClose {
                Button(zh ? "在思维导图中定位" : "Focus in Mind Map") {
                    guard selectSingle(row.id) else { return }
                    onClose()
                }
            }
            Divider()
            Button(zh ? "添加同级主题" : "Add Topic") {
                guard selectSingle(row.id) else { return }
                addTopic(child: false)
            }
            Button(zh ? "添加子主题" : "Add Subtopic") {
                guard selectSingle(row.id) else { return }
                addTopic(child: true)
            }
            if row.childCount > 0 {
                Button(row.collapsed ? (zh ? "展开" : "Expand") : (zh ? "折叠" : "Collapse")) {
                    toggleRow(row)
                }
                .disabled(searching)
            }
            Divider()
            Button(row.hasNotes ? (zh ? "编辑备注" : "Edit Note") : (zh ? "添加备注" : "Add Note")) {
                openInlineNoteEditor(for: row)
            }
            Button(zh ? "编辑标签…" : "Edit Labels...") {
                labelEditorRowID = row.id
                newLabelDraft = ""
            }
            Button(row.hasTask ? (zh ? "切换任务完成状态" : "Toggle Task Complete") : (zh ? "添加任务复选框" : "Add Task Checkbox")) {
                guard commitPendingInput() else { return }
                if row.hasTask {
                    _ = store.toggleTaskCompletion(id: row.id)
                } else {
                    store.modifyTopic(row.id) { $0.task = TaskInfo() }
                }
                rebuild()
            }
            Divider()
            Button(zh ? "拷贝" : "Copy") {
                guard selectContextRow(row.id) else { return }
                copySelection()
            }
            Button(zh ? "剪切" : "Cut") {
                guard selectContextRow(row.id) else { return }
                copySelection(cutting: true)
            }
            .disabled(!canRemoveContextRow(row.id))
            Button(zh ? "粘贴" : "Paste") { pasteSelection(into: row.id) }
            Divider()
            Button(zh ? "上移" : "Move Up") {
                guard selectSingle(row.id) else { return }
                moveSibling(-1)
            }
            .disabled(!row.canMoveUp || searching)
            Button(zh ? "下移" : "Move Down") {
                guard selectSingle(row.id) else { return }
                moveSibling(1)
            }
            .disabled(!row.canMoveDown || searching)
            Button(zh ? "缩进" : "Indent") {
                guard selectSingle(row.id) else { return }
                indent()
            }
            .disabled(!row.canIndent || searching)
            Button(zh ? "取消缩进" : "Outdent") {
                guard selectSingle(row.id) else { return }
                outdent()
            }
            .disabled(row.depth < 2 || searching)
            Divider()
            Button(zh ? "删除" : "Delete", role: .destructive) {
                guard selectContextRow(row.id) else { return }
                deleteSelected()
            }
            .disabled(!canRemoveContextRow(row.id))
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: - Inline Notes Area (Snippet + Expandable Live Editor)

    @ViewBuilder
    private func inlineNotesArea(for row: OutlineRow) -> some View {
        let indent = CGFloat(min(row.depth, 16)) * MindMapTheme.Spacing.xl + (row.isCentral ? 8 : 36)
        let isEditingThisNote = editingNoteID == row.id
        let isExpanded = expandedNotesIDs.contains(row.id) || isEditingThisNote

        VStack(alignment: .leading, spacing: 4) {
            if isEditingThisNote {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: $noteDraft)
                        .font(MindMapTheme.Typography.control)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 58, maxHeight: 140)
                        .focused($focus, equals: .noteEditor(row.id))
                        .onExitCommand {
                            guard !hasMarkedInput else { return }
                            commitInlineNote()
                            focus = .outline
                        }
                    HStack {
                        Text(zh ? "按 Esc 或点击完成保存" : "Esc or Done to save")
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText)
                        Spacer()
                        Button(zh ? "完成" : "Done") {
                            commitInlineNote()
                            focus = .outline
                        }
                        .buttonStyle(.plain)
                        .font(MindMapTheme.Typography.caption.weight(.semibold))
                        .foregroundStyle(MindMapTheme.selection)
                    }
                }
                .padding(MindMapTheme.Spacing.sm)
                .background(MindMapTheme.panel, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                        .strokeBorder(MindMapTheme.selection.opacity(0.6), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            } else if isExpanded {
                HStack(alignment: .top, spacing: MindMapTheme.Spacing.xs) {
                    PresentationNotesContent(row.notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(zh ? "编辑" : "Edit") {
                        openInlineNoteEditor(for: row)
                    }
                    .buttonStyle(.plain)
                    .font(MindMapTheme.Typography.caption.weight(.medium))
                    .foregroundStyle(MindMapTheme.selection)
                }
                .padding(.horizontal, MindMapTheme.Spacing.sm)
                .padding(.vertical, 6)
                .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                .onTapGesture {
                    openInlineNoteEditor(for: row)
                }
            } else {
                // Compact 1-line clickable Markdown-cleaned snippet
                HStack(spacing: 5) {
                    MindMapIcon(.notes, size: 11)
                        .foregroundStyle(MindMapTheme.secondaryText.opacity(0.7))
                    Text(Self.cleanMarkdownSnippet(ClozeMarkupProjection.strip(row.notes)))
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    openInlineNoteEditor(for: row)
                }
            }
        }
        .padding(.leading, indent)
        .padding(.trailing, MindMapTheme.Spacing.md)
        .padding(.bottom, 4)
    }

    private func toggleInlineNotes(for row: OutlineRow) {
        if editingNoteID == row.id {
            commitInlineNote()
            expandedNotesIDs.remove(row.id)
        } else if expandedNotesIDs.contains(row.id) {
            expandedNotesIDs.remove(row.id)
        } else {
            expandedNotesIDs.insert(row.id)
        }
    }

    private func openInlineNoteEditor(for row: OutlineRow) {
        guard commitPendingInput() else { return }
        commitInlineNote()
        expandedNotesIDs.insert(row.id)
        noteDraft = row.notes
        editingNoteID = row.id
        focus = .noteEditor(row.id)
    }

    private func commitInlineNote() {
        guard !hasMarkedInput else { return }
        guard let id = editingNoteID else { return }
        let trimmed = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let topic = store.sheet.find(id), topic.notes != noteDraft {
            store.modifyTopic(id) { $0.notes = noteDraft }
        }
        editingNoteID = nil
        if trimmed.isEmpty {
            expandedNotesIDs.remove(id)
        }
    }

    // MARK: - Inline Label Popover

    private func labelPopover(for row: OutlineRow) -> some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
            Text(zh ? "标签" : "Labels")
                .font(MindMapTheme.Typography.section)
                .foregroundStyle(MindMapTheme.secondaryText)

            if !row.labels.isEmpty {
                HStack(spacing: 6) {
                    ForEach(row.labels, id: \.self) { label in
                        HStack(spacing: 4) {
                            Text(label)
                                .font(MindMapTheme.Typography.caption)
                            Button {
                                store.modifyTopic(row.id) { topic in
                                    topic.labels.removeAll { $0 == label }
                                }
                                rebuild()
                            } label: {
                                MindMapIcon(.close, size: 10)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MindMapTheme.controlFill, in: Capsule())
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("Add label...", text: $newLabelDraft)
                    .textFieldStyle(.plain)
                    .font(MindMapTheme.Typography.control)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .onSubmit { addLabel(to: row.id) }
                Button(zh ? "添加" : "Add") { addLabel(to: row.id) }
                    .buttonStyle(DetailActionStyle())
                    .disabled(newLabelDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(MindMapTheme.Spacing.md)
        .frame(width: 240)
        .background(MindMapTheme.panel)
    }

    private func addLabel(to id: UUID) {
        let value = newLabelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        store.modifyTopic(id) { topic in
            if !topic.labels.contains(value) { topic.labels.append(value) }
        }
        newLabelDraft = ""
        rebuild()
    }

    // MARK: - Hyperlink Handling

    private func resolveInternalTopicLink(_ rawRef: String) -> (sheetIndex: Int, topic: Topic)? {
        let ref = rawRef.removingPercentEncoding ?? rawRef
        let parsedUUID = UUID(uuidString: ref)
        // Prefer active sheet first, then search all sheets in the workbook.
        if let uuid = parsedUUID, let target = store.sheet.find(uuid) {
            return (store.sheetIndex, target)
        }
        if let target = store.sheet.allTopics.first(where: { $0.foreignID == ref }) {
            return (store.sheetIndex, target)
        }
        for (index, sheet) in store.workbook.sheets.enumerated() where index != store.sheetIndex {
            if let uuid = parsedUUID, let target = sheet.find(uuid) {
                return (index, target)
            }
            if let target = sheet.allTopics.first(where: { $0.foreignID == ref }) {
                return (index, target)
            }
        }
        return nil
    }

    private func hyperlinkDisplayLabel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("xmind:#") {
            let ref = String(trimmed.dropFirst(7))
            if let match = resolveInternalTopicLink(ref) {
                return match.topic.displayTitle.isEmpty ? "Topic Link" : match.topic.displayTitle
            }
            return "Topic Link"
        }
        if let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        }
        return trimmed.count > 24 ? String(trimmed.prefix(24)) + "…" : trimmed
    }

    private func openHyperlink(_ raw: String, proxy: ScrollViewProxy) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if trimmed.lowercased().hasPrefix("xmind:#") {
            let ref = String(trimmed.dropFirst(7))
            if let match = resolveInternalTopicLink(ref) {
                guard commitPendingInput() else { return }
                if match.sheetIndex != store.sheetIndex {
                    store.switchSheet(match.sheetIndex)
                }
                let targetID = match.topic.id
                reveal(targetID)
                if searching { store.query = "" }
                rebuild()
                selectSingle(targetID)
                withAnimation(rowMotion) { proxy.scrollTo(targetID, anchor: .center) }
            }
            return
        }
        if let url = URL(string: trimmed), url.scheme != nil {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "https://" + trimmed) {
            NSWorkspace.shared.open(url)
        }
    }

    private static func cleanMarkdownSnippet(_ raw: String) -> AttributedString {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                // Strip leading Markdown block syntax (# headings, - / * / + bullets, > quotes, 1. lists, checkboxes)
                if let range = s.range(of: #"^(?:#{1,6}\s+|>\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+\.\s+)"#, options: .regularExpression) {
                    s.removeSubrange(range)
                }
                return s.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: " · ")
        guard !joined.isEmpty else { return AttributedString("") }
        if let attributed = try? AttributedString(
            markdown: joined,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                           failurePolicy: .returnPartiallyParsedIfPossible)
        ) {
            return attributed
        }
        let plain = joined
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        return AttributedString(plain)
    }

    // MARK: - Drag and Drop Reorder & Reparent

    private func isDescendant(_ candidateID: UUID, of ancestorID: UUID) -> Bool {
        guard let ancestor = store.sheet.find(ancestorID) else { return false }
        return ancestor.find(candidateID) != nil
    }

    private func canPerformDrop(sourceID: UUID, placement: OutlineDropPlacement) -> Bool {
        guard !searching, sourceID != store.sheet.root.id else { return false }
        let targetID = placement.targetID
        guard sourceID != targetID, !isDescendant(targetID, of: sourceID) else { return false }
        switch placement {
        case .before(let id), .after(let id):
            return id != store.sheet.root.id
        case .into:
            return true
        }
    }

    private func executeDrop(sourceID: UUID, placement: OutlineDropPlacement) -> Bool {
        guard canPerformDrop(sourceID: sourceID, placement: placement), commitPendingInput() else {
            return false
        }
        let sheet = store.sheet
        switch placement {
        case .into(let targetID):
            store.modifySheet { active in
                _ = active.move(sourceID, to: targetID)
                active.update(targetID) { $0.collapsed = false }
            }
            store.select(sourceID)
        case .before(let targetID), .after(let targetID):
            let isAfter: Bool
            if case .after = placement { isAfter = true } else { isAfter = false }
            let targetParent = sheet.parent(of: targetID)
            let siblings = targetParent.flatMap { sheet.find($0)?.children } ?? sheet.floating
            guard let targetIdx = siblings.firstIndex(where: { $0.id == targetID }) else { return false }
            var insertionIndex = targetIdx + (isAfter ? 1 : 0)
            // Adjust index if moving within the same parent downward.
            if sheet.parent(of: sourceID) == targetParent,
               let sourceIdx = siblings.firstIndex(where: { $0.id == sourceID }),
               sourceIdx < insertionIndex {
                insertionIndex -= 1
            }
            store.move(sourceID, to: targetParent, index: max(0, insertionIndex))
        }
        withAnimation(rowMotion) { rebuild() }
        selectionAnchor = sourceID
        selectionLead = sourceID
        focus = .outline
        return true
    }

    // MARK: - Projection & Selection

    private func rebuild() {
        let sheet = store.sheet
        let key = OutlineProjectionKey(sheetID: sheet.id, revision: store.revision, query: store.query,
                                       visibleTopicIDs: store.visibleTopicIDs)
        if projectionKey != key {
            let next = OutlineProjection.rows(for: store.displayedSheet, query: store.query)
            projectionKey = key
            rows = next
            rowIndices = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($0.element.id, $0.offset) })
            matchingCount = next.reduce(0) { $0 + ($1.matchesSearch ? 1 : 0) }
        }
        if let id = editing {
            let topic = sheet.find(id)
            if editingSheetID != sheet.id || rowIndices[id] == nil || topic?.title != originalTitle {
                cancelEditing()
            }
        }
        reconcileVisibleSelection(in: sheet)
    }

    private func reconcileVisibleSelection(in sheet: Sheet) {
        guard !searching, !store.selection.isEmpty else { return }
        let visible = store.selection.filter { rowIndices[$0] != nil }
        if !visible.isEmpty {
            if visible != store.selection { store.selection = visible }
            return
        }
        let preferred = selectionLead.flatMap { store.selection.contains($0) ? $0 : nil } ?? store.selectedID
        guard let preferred else { return }

        var pending: [(topic: Topic, visibleAncestor: UUID?)] =
            sheet.floating.reversed().map { ($0, nil) }
        pending.append((sheet.root, nil))
        var seen = Set<UUID>()
        while let item = pending.popLast() {
            guard seen.insert(item.topic.id).inserted else { continue }
            let nearest = rowIndices[item.topic.id] != nil ? item.topic.id : item.visibleAncestor
            if item.topic.id == preferred {
                if let nearest {
                    selectionAnchor = nearest
                    selectionLead = nearest
                    store.select(nearest)
                }
                return
            }
            for child in item.topic.children.reversed() { pending.append((child, nearest)) }
        }
        if rowIndices[sheet.root.id] != nil {
            selectionAnchor = sheet.root.id
            selectionLead = sheet.root.id
            store.select(sheet.root.id)
        }
    }

    private func commitPendingInput() -> Bool {
        if editing != nil || editingNoteID != nil || WorkspaceInputCommit.activeTextEditor(store: store) != nil {
            do {
                try WorkspaceInputCommit.commit(store: store)
            } catch {
                return false
            }
        }
        guard !hasMarkedInput else { return false }
        commitInlineNote()
        return true
    }

    private func toggleRow(_ row: OutlineRow) {
        guard commitPendingInput(), !searching else { return }
        activeLevel = nil
        store.modifyTopic(row.id) { $0.collapsed.toggle() }
        withAnimation(rowMotion) { rebuild() }
        focus = .outline
    }

    @discardableResult
    private func selectSingle(_ id: UUID) -> Bool {
        guard commitPendingInput() else { return false }
        selectionAnchor = id
        selectionLead = id
        store.select(id)
        focus = .outline
        return true
    }

    @discardableResult
    private func selectRow(_ id: UUID) -> Bool {
        let flags = NSEvent.modifierFlags
        guard commitPendingInput() else { return false }
        if flags.contains(.shift), let index = rowIndices[id] {
            _ = jump(to: index, extend: true, additive: flags.contains(.command))
        } else if flags.contains(.command) {
            store.select(id, extend: true)
            selectionAnchor = store.selection.contains(id) ? id : activeRowID
            selectionLead = selectionAnchor
        } else {
            guard selectSingle(id) else { return false }
        }
        focus = .outline
        return true
    }

    private func canRemoveContextRow(_ id: UUID) -> Bool {
        let selection: Set<UUID> = store.selection.contains(id) ? store.selection : [id]
        return !selection.subtracting([store.sheet.root.id]).isEmpty
    }

    @discardableResult
    private func selectContextRow(_ id: UUID) -> Bool {
        guard commitPendingInput(), store.sheet.find(id) != nil else { return false }
        if !store.selection.contains(id) {
            selectionAnchor = id
            selectionLead = id
            store.select(id)
        }
        focus = .outline
        return true
    }

    private func selectAllVisible() {
        guard commitPendingInput() else { return }
        let lead = activeRowID ?? rows.first?.id
        selectionAnchor = rows.first?.id
        selectionLead = lead
        store.selection = Set(rows.map(\.id))
        focus = .outline
    }

    private func copySelection(cutting: Bool = false) {
        guard commitPendingInput() else { return }
        guard !store.selection.isEmpty else { return }
        let copied = TopicClipboard.copy(from: store, excludingCentralTopic: cutting)
        guard copied else { return }
        if cutting { deleteSelected() }
        focus = .outline
    }

    private func pasteSelection(into destination: UUID? = nil) {
        guard commitPendingInput() else { return }
        let target = destination ?? activeRowID ?? store.selectedID ?? store.sheet.root.id
        guard store.sheet.find(target) != nil else { return }
        let originalSelection = store.selection
        let revision = store.revision
        store.select(target)
        TopicClipboard.paste(into: store)
        guard store.revision != revision else {
            store.selection = originalSelection
            return
        }
        let lead = store.selectedBranches.first?.id ?? store.selectedID
        if let lead { reveal(lead) }
        if searching { store.query = "" }
        withAnimation(rowMotion) { rebuild() }
        selectionAnchor = lead
        selectionLead = lead
        focus = .outline
    }

    private func reveal(_ id: UUID) {
        let sheet = store.sheet
        var pending: [(Topic, [UUID])] = [(sheet.root, [])]
        pending.append(contentsOf: sheet.floating.map { ($0, []) })
        while let (topic, collapsedPath) = pending.popLast() {
            if topic.id == id {
                guard !collapsedPath.isEmpty else { return }
                store.modifySheet { target in
                    for ancestor in collapsedPath {
                        target.update(ancestor) { $0.collapsed = false }
                    }
                }
                return
            }
            var path = collapsedPath
            if topic.collapsed { path.append(topic.id) }
            for child in topic.children { pending.append((child, path)) }
        }
    }

    private func beginEditing(_ id: UUID, initialText: String? = nil, initialEvent: NSEvent? = nil, rapidEntry: Bool = false) {
        if editing == id, editingSheetID == store.sheet.id {
            if let initialText {
                draft = initialEvent != nil ? "" : initialText
                selectAllOnEdit = false
                pendingTypeEvent = initialEvent
            }
            return
        }
        guard commitPendingInput(), let topic = store.sheet.find(id) else { return }
        reveal(id)
        if searching { store.query = "" }
        rebuild()
        selectionAnchor = id
        selectionLead = id
        store.select(id)
        originalTitle = topic.title
        if let initialEvent {
            // Forward the raw NSEvent into the native field editor so CJK IME composition
            // starts on the very first keystroke without overwriting or dropping it.
            draft = ""
            selectAllOnEdit = false
            pendingTypeEvent = initialEvent
        } else if let initialText {
            draft = initialText
            selectAllOnEdit = false
            pendingTypeEvent = nil
        } else {
            draft = topic.title
            selectAllOnEdit = true
            pendingTypeEvent = nil
        }
        rapidEntryRowID = rapidEntry ? id : nil
        editingSheetID = store.sheet.id
        editing = id
        if store.editingID != id { store.editingID = id }
        focus = nil
    }

    private func handleEditorTab(for row: OutlineRow, shift: Bool) {
        finishEditing()
        store.select(row.id)
        selectionAnchor = row.id
        selectionLead = row.id
        if shift {
            outdent()
        } else if row.isCentral {
            addTopic(child: true, rapidEntry: true)
            return
        } else {
            indent()
        }
        focus = .outline
    }

    private func handleEditorReturn(for row: OutlineRow) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRapidBlank = rapidEntryRowID == row.id && (trimmed.isEmpty || draft == originalTitle)
        if isRapidBlank {
            // Second Return on an untouched rapid-entry row finishes outlining cleanly
            // instead of endlessly creating blank placeholder siblings.
            if trimmed.isEmpty && !row.isCentral {
                cancelEditing()
                store.select(row.id)
                deleteSelected()
            } else {
                finishEditing()
                focus = .outline
            }
            return
        }
        finishEditing()
        // Rapid outlining: commit and immediately create the next sibling (or child of root) in edit mode.
        addTopic(child: row.isCentral, rapidEntry: true)
    }

    private func finishEditing() {
        guard let id = editing else { return }
        let value = draft
        let expectedTitle = originalTitle
        let canCommit = store.editingID != nil && editingSheetID == store.sheet.id
        cancelEditing()
        guard canCommit, let topic = store.sheet.find(id), topic.title == expectedTitle,
              topic.title != value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.rename(id, value)
    }

    private func cancelEditing() {
        guard let id = editing else { return }
        editing = nil
        editingSheetID = nil
        originalTitle = ""
        rapidEntryRowID = nil
        if store.editingID == id { store.editingID = nil }
    }

    private func addTopic(child: Bool, before: Bool = false, rapidEntry: Bool = false) {
        guard commitPendingInput() else { return }
        let target = activeRowID ?? store.selectedID ?? store.sheet.root.id
        if searching { store.query = "" }
        store.select(target)
        let id = child ? store.addChild(to: target) : store.addSibling(before: before)
        rebuild()
        beginEditing(id, rapidEntry: rapidEntry)
    }

    private func navigate(_ delta: Int, extend: Bool = false) -> KeyPress.Result {
        guard focus == .outline else { return .ignored }
        guard commitPendingInput() else { return .handled }
        let current = activeRowID.flatMap { rowIndices[$0] }
        return jump(to: current.map { $0 + delta } ?? 0, extend: extend)
    }

    private func jump(to proposed: Int, extend: Bool = false, additive: Bool = false) -> KeyPress.Result {
        guard commitPendingInput(), !rows.isEmpty else { return .handled }
        let index = min(max(proposed, 0), rows.count - 1)
        let id = rows[index].id
        if extend {
            let anchor = selectionAnchor ?? activeRowID ?? id
            let start = rowIndices[anchor] ?? index
            selectionAnchor = rows[start].id
            selectionLead = id
            let range = min(start, index)...max(start, index)
            let ids = Set(rows[range].map(\.id))
            store.selection = additive ? store.selection.union(ids) : ids
        } else {
            selectSingle(id)
        }
        return .handled
    }

    private func moveSibling(_ delta: Int) {
        guard commitPendingInput(), !searching, store.selection.count == 1,
              let id = store.selectedID, id != store.sheet.root.id else { return }
        guard store.reorderSibling(direction: delta) else { return }
        withAnimation(rowMotion) { rebuild() }
        selectionAnchor = id
        selectionLead = id
        focus = .outline
    }

    private func navigateHorizontal(expand: Bool) -> KeyPress.Result {
        guard focus == .outline else { return .ignored }
        guard commitPendingInput(), let id = activeRowID, let index = rowIndices[id] else { return .handled }
        let row = rows[index]
        if expand {
            if row.collapsed && !searching && row.childCount > 0 {
                toggleRow(row)
            } else if index + 1 < rows.count, rows[index + 1].parentID == id {
                selectSingle(rows[index + 1].id)
            }
        } else if row.childCount > 0 && !row.collapsed && !searching {
            toggleRow(row)
        } else if let parent = row.parentID {
            selectSingle(parent)
        }
        return .handled
    }

    private func pressReturn(_ modifiers: EventModifiers) -> KeyPress.Result {
        guard focus == .outline else { return .ignored }
        guard commitPendingInput() else { return .handled }
        if modifiers.contains(.command) {
            guard let id = activeRowID, id != store.sheet.root.id else { return .handled }
            store.select(id)
            if searching { store.query = "" }
            store.addParent()
            rebuild()
            if let id = store.editingID { beginEditing(id) }
            else { focus = .outline }
        } else {
            let before = modifiers.contains(.shift) || modifiers.contains(.option)
            addTopic(child: activeRowID == store.sheet.root.id, before: before, rapidEntry: true)
        }
        return .handled
    }

    private func pressTab(_ modifiers: EventModifiers) -> KeyPress.Result {
        guard focus == .outline else { return .ignored }
        if modifiers.contains(.shift) {
            outdent()
        } else if activeRowID == store.sheet.root.id {
            addTopic(child: true, rapidEntry: true)
        } else {
            indent()
        }
        return .handled
    }

    private func deleteSelected() {
        guard commitPendingInput() else { return }
        let ids = store.selection
        guard let selected = activeRowID ?? store.selectedID,
              selected != store.sheet.root.id || ids.count > 1 else { return }
        let index = rowIndices[selected]
        let fallback = index.flatMap { rows[$0].parentID } ?? store.sheet.root.id
        store.deleteSelection()
        if store.sheet.find(fallback) != nil { store.select(fallback) }
        withAnimation(rowMotion) { rebuild() }
        focus = .outline
    }

    private func indent() {
        guard !searching, commitPendingInput(), let id = activeRowID, let parent = store.sheet.parent(of: id),
              let siblings = store.sheet.find(parent)?.children,
              let index = siblings.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let previous = siblings[index - 1].id
        store.modifySheet {
            _ = $0.move(id, to: previous)
            $0.update(previous) { $0.collapsed = false }
        }
        store.select(id)
        withAnimation(rowMotion) { rebuild() }
        focus = .outline
    }

    private func outdent() {
        guard !searching, commitPendingInput() else { return }
        let sheet = store.sheet
        guard let id = activeRowID, let parent = sheet.parent(of: id),
              let grandparent = sheet.parent(of: parent),
              let siblings = sheet.find(grandparent)?.children,
              let index = siblings.firstIndex(where: { $0.id == parent }) else { return }
        store.move(id, to: grandparent, index: index + 1)
        withAnimation(rowMotion) { rebuild() }
        focus = .outline
    }
}

// MARK: - Supporting Views & Drop Delegate

private struct OutlineRowDropDelegate: DropDelegate {
    let row: OutlineRow
    let store: MindStore
    @Binding var draggingID: UUID?
    @Binding var dropPlacement: OutlineDropPlacement?
    let canDrop: (UUID, OutlineDropPlacement) -> Bool
    let performDrop: (UUID, OutlineDropPlacement) -> Bool

    private func resolvedPlacement(for info: DropInfo) -> OutlineDropPlacement {
        if row.isCentral { return .into(row.id) }
        let y = info.location.y
        if y < 10 { return .before(row.id) }
        if y > 24 { return .after(row.id) }
        return .into(row.id)
    }

    func dropEntered(info: DropInfo) {
        updatePlacement(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        updatePlacement(info: info)
        guard let sourceID = draggingID, let placement = dropPlacement,
              canDrop(sourceID, placement) else {
            return DropProposal(operation: .forbidden)
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropPlacement?.targetID == row.id {
            dropPlacement = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggingID = nil
            dropPlacement = nil
        }
        let placement = resolvedPlacement(for: info)
        if let sourceID = draggingID {
            return performDrop(sourceID, placement)
        }
        return false
    }

    private func updatePlacement(info: DropInfo) {
        guard let sourceID = draggingID else { dropPlacement = nil; return }
        let candidate = resolvedPlacement(for: info)
        dropPlacement = canDrop(sourceID, candidate) ? candidate : nil
    }
}

private struct OutlineDropLine: View {
    let depth: Int

    var body: some View {
        let indent = CGFloat(min(depth, 16)) * MindMapTheme.Spacing.xl + 8
        HStack(spacing: 0) {
            Circle()
                .fill(MindMapTheme.selection)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(MindMapTheme.selection)
                .frame(height: 2)
        }
        .padding(.leading, indent)
        .padding(.trailing, MindMapTheme.Spacing.sm)
        .allowsHitTesting(false)
    }
}

private struct OutlineHoverRow<Content: View>: View {
    let selected: Bool
    let focused: Bool
    let isDropInto: Bool
    let showFocusInMap: Bool
    let onFocusInMap: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var hovered = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var motionDisabled: Bool { reduceMotion || snapshotRecorder != nil }

    var body: some View {
        HStack(spacing: 0) {
            content()
            if showFocusInMap && (hovered || selected) {
                Button(action: onFocusInMap) {
                    MindMapIcon(.focus, size: 14)
                        .foregroundStyle(surface.secondaryText)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(OutlineControlStyle())
                .help(zh ? "在思维导图中定位" : "Focus in Mind Map")
                .accessibilityLabel(zh ? "在思维导图中定位" : "Focus in Mind Map")
                .padding(.trailing, MindMapTheme.Spacing.xs)
                .transition(.opacity)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .fill(
                    isDropInto ? surface.selection.opacity(0.18)
                    : selected ? (focused ? surface.selection.opacity(colorScheme == .dark ? 0.18 : 0.14) : surface.controlFill)
                    : hovered ? surface.hoverFill
                    : Color.clear
                )
                .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: selected)
        }
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .strokeBorder(
                    isDropInto ? surface.selection : Color.clear,
                    lineWidth: 1.5
                )
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: isDropInto)
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
    }
}

private struct OutlineTaskCheckbox: View {
    let completed: Bool
    let progress: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(completed ? MindMapTheme.selection : MindMapTheme.checkboxUncheckedFill)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(completed ? MindMapTheme.selection : MindMapTheme.checkboxUncheckedBorder, lineWidth: 1.5)
            if completed {
                Path { path in
                    path.move(to: CGPoint(x: 3.5, y: 7.7))
                    path.addLine(to: CGPoint(x: 6.3, y: 10.6))
                    path.addLine(to: CGPoint(x: 11.6, y: 4.7))
                }
                .stroke(Color.white, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            } else if progress > 0 {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(MindMapTheme.selection.opacity(0.65))
                    .frame(width: 7, height: 2.5)
            }
        }
        .frame(width: 15, height: 15)
        .contentShape(Rectangle().inset(by: -4))
    }
}

private struct OutlineControlStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @State private var hovered = false

    private var motionDisabled: Bool { reduceMotion || snapshotRecorder != nil }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(MindMapTheme.secondaryText)
            .background {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(configuration.isPressed ? MindMapTheme.pressedFill :
                          hovered && enabled ? MindMapTheme.hoverFill : Color.clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && enabled && !motionDisabled ? 0.98 : 1)
            .onHover { hovered = $0 && enabled }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
            .animation(MindMapMotion.animation(MindMapMotion.press, reduceMotion: motionDisabled), value: configuration.isPressed)
    }
}

private struct OutlineTaskBadge: View {
    let progress: Int
    private var value: Int { min(max(progress, 0), 100) }

    var body: some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            if value == 100 {
                MarkerGlyph("task-done", size: MindMapTheme.Metrics.marker)
            } else {
                ZStack {
                    Circle().strokeBorder(MindMapTheme.separator, lineWidth: MindMapTheme.Stroke.icon)
                    Circle()
                        .trim(from: 0, to: CGFloat(value) / 100)
                        .stroke(MindMapTheme.selection,
                                style: StrokeStyle(lineWidth: MindMapTheme.Stroke.icon, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(MindMapTheme.Stroke.icon / 2)
                }
                .frame(width: MindMapTheme.Metrics.marker, height: MindMapTheme.Metrics.marker)
                .accessibilityHidden(true)
            }
            Text("\(value)%").monospacedDigit()
        }
        .font(MindMapTheme.Typography.caption)
        .foregroundStyle(MindMapTheme.secondaryText)
        .padding(.horizontal, MindMapTheme.Spacing.sm)
        .padding(.vertical, MindMapTheme.Spacing.xxs)
        .background(MindMapTheme.controlFill, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Task progress \(value) percent")
    }
}

private final class OutlineFocusableTextField: NSTextField {
    var onMoveToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onMoveToWindow?()
        }
    }
}

/// Native AppKit inline row editor for Outliner that intercepts Tab / Shift+Tab
/// for indent / outdent, preserves CJK IME composition, and places the caret
/// at the end on type-to-edit instead of selecting over the first character.
@MainActor
private struct OutlineInlineTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: NSFont
    let selectAllOnFocus: Bool
    let initialEvent: NSEvent?
    let onConsumeInitialEvent: () -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onTab: (Bool) -> Void
    let onEndEditing: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = OutlineFocusableTextField(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = NSColor.labelColor
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("AexusTopicTitleEditor")
        field.setAccessibilityLabel("Edit topic title")
        context.coordinator.field = field
        field.onMoveToWindow = { [weak coordinator = context.coordinator] in
            coordinator?.scheduleInitialFocus()
        }
        context.coordinator.scheduleInitialFocus()
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.font != font { field.font = font }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        let isEditingMarked = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if !isEditingMarked && field.stringValue != text {
            field.stringValue = text
        }
        if !context.coordinator.didFocus {
            context.coordinator.scheduleInitialFocus()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OutlineInlineTextField
        weak var field: NSTextField?
        var didFocus = false
        private var suppressedEndEditing = false

        init(_ parent: OutlineInlineTextField) {
            self.parent = parent
        }

        func scheduleInitialFocus() {
            Task { @MainActor [weak self] in
                guard let self, let field = self.field, let window = field.window, !self.didFocus else { return }
                self.didFocus = true
                window.makeFirstResponder(field)
                guard let editor = field.currentEditor() as? NSTextView else { return }
                if let event = self.parent.initialEvent {
                    self.parent.onConsumeInitialEvent()
                    editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
                    editor.interpretKeyEvents([event])
                    self.parent.text = field.stringValue
                } else if self.parent.selectAllOnFocus {
                    editor.selectAll(nil)
                } else {
                    editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
                }
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let value = field.stringValue
            if parent.text != value {
                parent.text = value
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if suppressedEndEditing {
                suppressedEndEditing = false
                return
            }
            if let field = obj.object as? NSTextField {
                let value = field.stringValue
                if parent.text != value {
                    parent.text = value
                }
            }
            parent.onEndEditing()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)):
                suppressedEndEditing = true
                parent.text = textView.string
                parent.onTab(false)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                suppressedEndEditing = true
                parent.text = textView.string
                parent.onTab(true)
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                suppressedEndEditing = true
                parent.text = textView.string
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                suppressedEndEditing = true
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}
