import SwiftUI
import AppKit
import AexusCore
import MindMapCore
import MindMapCanvas
import MindMapUI
import UniformTypeIdentifiers

@MainActor
struct StudyMindMapWorkspace: View {
    @ObservedObject var store: AexusWorkspaceStore
    @StateObject private var session: StudyMindMapSession
    @State private var keyboardMonitor: Any?

    init(store: AexusWorkspaceStore, study: StudySet) {
        self.store = store
        _session = StateObject(wrappedValue: StudyMindMapSession(study: study, database: store.database))
    }

    var body: some View {
        GeometryReader { viewport in
            Group {
                if let editor = session.editor {
                    StudyMindMapEditor(store: store, session: session, editor: editor)
                } else if let error = session.errorMessage {
                    ContentUnavailableView {
                        Label("无法读取脑图", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重试") { session.open() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(store.palette.mindMapBackground.color)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(store.palette.mindMapBackground.color)
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.mindmap.workspace")
        .onAppear {
            session.open()
            if keyboardMonitor == nil {
                keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard let editor = session.editor, let window = event.window,
                          window.isKeyWindow, StudyMindMapWorkspace.ownsFocus(in: window),
                          WorkspaceInputCommit.hostWindow(store: editor) === window else { return event }
                    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
                    let key = event.charactersIgnoringModifiers?.lowercased()
                    if flags == [.command, .option], key == "i" {
                        WorkspaceInputCommit.withWindowContext(in: window, store: editor) {
                            NotificationCenter.default.post(name: .mindMapAction, object: "inspector")
                        }
                        return nil
                    }
                    let activeTextView = window.firstResponder as? NSTextView
                    let isLiveCodeEditor = activeTextView?.accessibilityIdentifier() == "livecode.editor"
                    let routesToMindStoreHistory = activeTextView == nil
                        || (isLiveCodeEditor && activeTextView?.hasMarkedText() != true)
                    if flags == [.command], key == "z", routesToMindStoreHistory {
                        _ = WorkspaceInputCommit.changeHistory(redo: false, in: window, store: editor)
                        return nil
                    }
                    if flags == [.command, .shift], key == "z", routesToMindStoreHistory {
                        _ = WorkspaceInputCommit.changeHistory(redo: true, in: window, store: editor)
                        return nil
                    }
                    return WorkspaceKeyboardRouting.performShortcut(event, in: window, store: editor) ? nil : event
                }
            }
        }
        .onDisappear {
            session.flushSave()
            if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
            keyboardMonitor = nil
        }
        .onChange(of: store.excerpts) { _, excerpts in
            session.refreshExternalChanges()
            session.receiveCaptures(excerpts, asChildren: store.activeStudySet?.autoInsertAsChild ?? false)
        }
        .onReceive(store.libraryMetadataUpdates) { _ in session.refreshExternalChanges() }
        .onChange(of: store.mindMapFitAllTrigger) { _, _ in
            if let editor = session.editor { editor.fitRequest += 1 }
        }
    }

    static func ownsFocus(in window: NSWindow) -> Bool {
        let editorDelegate = (window.firstResponder as? NSTextView)?.delegate as? NSView
        var current = editorDelegate ?? window.firstResponder as? NSView
        while let view = current {
            if view.identifier?.rawValue == "study.synthesisPane" { return true }
            current = view.superview
        }
        return false
    }

    static func surfacePalette(for palette: AexusThemePalette) -> MindMapSurfacePalette {
        func rgba(_ color: AexusRGBA) -> CanvasColorRGBA {
            CanvasColorRGBA(r: color.r, g: color.g, b: color.b, a: color.a)
        }
        return MindMapSurfacePalette(
            isDark: palette.isDark,
            canvas: rgba(palette.mindMapBackground),
            chrome: rgba(palette.mindMapSubbarBackground),
            toolbarBackground: rgba(palette.docTabStripBackground),
            panel: rgba(palette.cardElevatedBackground),
            activeTab: rgba(palette.cardBackground),
            activeTabBorder: rgba(palette.cardBorder),
            primaryText: rgba(palette.primaryText),
            secondaryText: rgba(palette.secondaryText),
            selection: rgba(palette.accent),
            selectionSurface: rgba(palette.selectionFill),
            controlFill: rgba(palette.subtleSurface),
            hoverFill: rgba(palette.hoverFill),
            pressedFill: rgba(palette.pressedFill),
            separator: rgba(palette.divider),
            border: rgba(palette.cardBorder),
            hudBackground: rgba(palette.darkFloatingHUD),
            hudForeground: rgba(palette.darkFloatingHUDText)
        )
    }
}

@MainActor
private struct StudyMindMapEditor: View {
    @ObservedObject var store: AexusWorkspaceStore
    @ObservedObject var session: StudyMindMapSession
    @ObservedObject var editor: MindStore
    @State private var pickerOpen = false
    @State private var filterActive = false
    @State private var query = ""
    @State private var documentID: String?
    @State private var colorIndex: Int?
    @State private var cachedLinkedExcerptIDs: Set<String> = []
    @State private var cachedLinkedRevision: Int = -1
    @State private var lastCountedVisibility: Visibility?
    @State private var excerptHovered = false
    @State private var sourceHovered = false
    @FocusState private var queryFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Navigation: Equatable {
        let focus: StudyMindMapFocusRequest?
        let owner: String?
        let node: String?
        let center: UUID
    }

    private var navigation: Navigation {
        Navigation(focus: store.pendingStudyMindMapFocus, owner: store.activeChildMindMapOwnerID,
                   node: store.focusedNodeID, center: store.mindMapCenterTrigger)
    }

    private struct Visibility: Equatable {
        let revision: Int
        let sheet: Int
        let focus: UUID?
        let filteredIDs: Set<UUID>?
    }

    private var currentVisibility: Visibility {
        Visibility(revision: editor.revision, sheet: editor.sheetIndex,
                   focus: editor.focusID, filteredIDs: editor.visibleTopicIDs)
    }

    private var palette: AexusThemePalette { store.palette }

    private var surfacePalette: MindMapSurfacePalette {
        StudyMindMapWorkspace.surfacePalette(for: palette)
    }

    private var outlineMode: Binding<Bool> {
        Binding {
            let mode = store.activeStudySet?.viewMode
            return mode == .outlineOnly || mode == .splitDocAndOutline
        } set: { outline in
            store.updateActiveStudySet { study in
                switch study.viewMode {
                case .outlineOnly, .mindMapOnly:
                    study.viewMode = outline ? .outlineOnly : .mindMapOnly
                case .splitDocAndOutline, .splitDocAndMindMap:
                    study.viewMode = outline ? .splitDocAndOutline : .splitDocAndMindMap
                default:
                    break
                }
            }
        }
    }

    private var matchingExcerpts: [Excerpt] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.excerpts.filter { excerpt in
            (documentID == nil || documentID == excerpt.documentID)
                && (colorIndex == nil || colorIndex == excerpt.colorIndex)
                && (term.isEmpty || excerpt.text.localizedStandardContains(term)
                    || excerpt.ocrText?.localizedStandardContains(term) == true
                    || excerpt.commentText?.localizedStandardContains(term) == true
                    || excerpt.tags.contains { $0.localizedStandardContains(term) })
        }
    }

    private var selectedSources: [Excerpt] {
        guard let topic = editor.selectedTopic else { return [] }
        let rawIDs = StudyMindMapMigration.excerptIDs(for: topic)
        guard !rawIDs.isEmpty else { return [] }
        let groups = store.virtualExcerptGroups
        let ids = Set(rawIDs.map { groups[$0] ?? $0 })
        return store.excerpts.filter { ids.contains(groups[$0.id] ?? $0.id) }
    }

    @ViewBuilder
    private var trailingHostControls: some View {
        HStack(spacing: 4) {
            sourceToolbarControls
            splitSwapControl
        }
    }

    @ViewBuilder
    private var splitSwapControl: some View {
        let mode = store.activeStudySet?.viewMode ?? .splitDocAndMindMap
        let orientation = store.activeStudySet?.splitOrientation ?? .leftMapRightDoc
        let bothHorizontal = (mode == .splitDocAndMindMap || mode == .splitDocAndOutline) && orientation.isHorizontalSplit
        if bothHorizontal {
            Button {
                let nextOrientation: SplitOrientation = (orientation == .leftMapRightDoc)
                    ? .leftDocRightMap
                    : .leftMapRightDoc
                readerApplySplitOrientation(nextOrientation, in: store)
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondaryText.color)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(AexusTactileButtonStyle(palette: palette, cornerRadius: AexusTokens.Radius.control))
            .help("交换文档与脑图左右位置")
            .accessibilityIdentifier("study.split.swapSides")
        }
    }

    private var embeddedHostControls: WorkspaceEmbeddedHostControls {
        WorkspaceEmbeddedHostControls(
            toolbarHeight: AexusTokens.mindMapSubToolbarHeight,
            localizedChinese: true,
            onSidePanelRequiredWidthChanged: { requiredWidth in
                if abs(store.activeStudySidePanelMinSynthWidth - requiredWidth) > 0.5 {
                    store.activeStudySidePanelMinSynthWidth = requiredWidth
                }
            },
            leading: { excerptToolbarControls },
            trailing: { trailingHostControls }
        )
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { store.isStudyMindMapInspectorOpen },
            set: { store.isStudyMindMapInspectorOpen = $0 }
        )
    }

    @ViewBuilder
    private var excerptToolbarControls: some View {
        HStack(spacing: 3) {
            Button {
                refreshLinkedExcerptIDs(force: true)
                pickerOpen = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 11, weight: .medium))
                    Text(filterActive ? "摘录筛选中" : "摘录")
                        .font(.system(size: 11.5, weight: filterActive ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(filterActive ? palette.accent.color : palette.primaryText.color)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    filterActive
                        ? palette.selectionFill.color
                        : (excerptHovered ? palette.hoverFill.color : palette.subtleSurface.color),
                    in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(
                            filterActive ? palette.accent.opacity(0.45) : palette.divider.color,
                            lineWidth: AexusTokens.Stroke.hairline
                        )
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { excerptHovered = $0 }
            .workspacePointingHand()
            .animation(reduceMotion ? nil : AexusTokens.Motion.microHover, value: excerptHovered)
            .animation(reduceMotion ? nil : AexusTokens.Motion.microHover, value: filterActive)
            .accessibilityIdentifier("study.mindmap.excerptPicker")
            .popover(isPresented: $pickerOpen, arrowEdge: .bottom) {
                excerptPicker
                    .readerPopoverChrome(palette: palette)
            }

            if filterActive {
                Button {
                    filterActive = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText.color)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
                .help("清除摘录筛选")
                .accessibilityLabel("清除摘录筛选")
            }
        }
    }

    @ViewBuilder
    private var sourceToolbarControls: some View {
        let sources = selectedSources
        if sources.count == 1, let excerpt = sources.first {
            Button {
                store.jumpToPDFSource(ofExcerpt: excerpt)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 11, weight: .medium))
                    Text("跳到来源")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(palette.accent.color)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    sourceHovered ? palette.selectionFill.color : palette.subtleSurface.color,
                    in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(palette.accent.opacity(0.35), lineWidth: AexusTokens.Stroke.hairline)
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { sourceHovered = $0 }
            .workspacePointingHand()
            .animation(reduceMotion ? nil : AexusTokens.Motion.microHover, value: sourceHovered)
            .accessibilityIdentifier("study.mindmap.source")
        } else if !sources.isEmpty {
            Menu {
                ForEach(sources) { excerpt in
                    Button(sourceChoice(excerpt)) { store.jumpToPDFSource(ofExcerpt: excerpt) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                    Text("来源 (\(sources.count))")
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(palette.accent.color)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    sourceHovered ? palette.selectionFill.color : palette.subtleSurface.color,
                    in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(palette.accent.opacity(0.35), lineWidth: AexusTokens.Stroke.hairline)
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { sourceHovered = $0 }
            .workspacePointingHand()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = session.errorMessage {
                HStack(spacing: AexusTokens.Spacing.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.statusWarning.color)
                    Text(error)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                    Spacer()
                    Button("另存草稿并重载…") { recoverDraft() }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(palette.selectionFill.color,
                                    in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                        .buttonStyle(.plain)
                        .workspacePointingHand()
                        .accessibilityIdentifier("study.mindmap.recoverDraft")
                }
                .padding(.horizontal, AexusTokens.Spacing.md)
                .padding(.vertical, 5)
                .background(palette.cardElevatedBackground.color)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.divider.color).frame(height: AexusTokens.Stroke.hairline)
                }
            }
            WorkspaceView(
                store: editor,
                homeNavigationProvidedByShell: true,
                embeddedOutline: outlineMode,
                embeddedInspector: inspectorBinding,
                embeddedHostControls: embeddedHostControls
            )
            .environment(\.mindMapSurfacePalette, surfacePalette)
        }
        .onAppear {
            StudyMindMapHistoryBridge.shared.register(studyID: session.studyID, editor: editor)
            navigate(from: nil, to: navigation)
            publishExportSelection(updateCount: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginFlushNotebookVersion, object: store)) { message in
            guard let request = message.userInfo?["request"] as? NotebookVersionEditFlush,
                  request.owner == NotebookVersionOwner(kind: .study, id: session.studyID) else { return }
            guard session.errorMessage == nil else { request.decline("请先处理脑图编辑冲突，以便保存完整版本。"); return }
            let window = WorkspaceInputCommit.hostWindow(store: editor)
            let ownsText = window.map { StudyMindMapWorkspace.ownsFocus(in: $0) && WorkspaceInputCommit.activeTextEditor(in: $0, store: editor) != nil } ?? false
            do {
                if editor.editingID != nil || ownsText { try WorkspaceInputCommit.commit(in: window, store: editor) }
                _ = session.flushSave()
                if editor.editingID != nil || session.errorMessage != nil { request.decline("脑图编辑尚未提交。") }
            } catch { request.decline(error.localizedDescription) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { notification in
            guard store.autoNotebookVersions, let text = notification.object as? NSTextView, let window = text.window,
                  window === WorkspaceInputCommit.hostWindow(store: editor), StudyMindMapWorkspace.ownsFocus(in: window) else { return }
            store.notebookVersionDraftChanged(for: .init(kind: .study, id: session.studyID))
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginNotebookVersionRestored, object: store)) { _ in session.refreshExternalChanges() }
        .onDisappear {
            session.flushSave()
            StudyMindMapHistoryBridge.shared.unregister(studyID: session.studyID, editor: editor)
            if store.activeStudySidePanelMinSynthWidth > 0 {
                store.activeStudySidePanelMinSynthWidth = 0
            }
            if store.studyMindMapExportSelection?.studyID == session.studyID {
                store.studyMindMapExportSelection?.visibleTopicCount = nil
            }
        }
        .onChange(of: navigation) { previous, current in navigate(from: previous, to: current) }
        .onChange(of: editor.selection) { _, _ in publishExportSelection() }
        .onChange(of: currentVisibility) { _, _ in publishExportSelection(updateCount: true) }
        .onChange(of: filterActive) { _, _ in applyFilter() }
        .onChange(of: query) { _, _ in applyFilter() }
        .onChange(of: documentID) { _, _ in applyFilter() }
        .onChange(of: store.virtualExcerptGroups) { _, _ in if filterActive { applyFilter() } }
        .onChange(of: colorIndex) { _, _ in applyFilter() }
        .onChange(of: store.excerpts) { _, _ in
            if filterActive { applyFilter() }
        }
        .onChange(of: editor.revision) { _, _ in
            StudyMindMapHistoryBridge.shared.recordRevisionChange(studyID: session.studyID, editor: editor)
            if pickerOpen { refreshLinkedExcerptIDs() }
            if filterActive { applyFilter() }
            if navigation.focus != nil { navigate(from: nil, to: navigation) }
        }
        .onChange(of: editor.editingID) { _, id in
            if id == nil {
                session.refreshExternalChanges()
                if navigation.focus != nil { navigate(from: nil, to: navigation) }
            }
            if filterActive, let id, editor.displayedSheet.find(id) == nil {
                filterActive = false
            }
        }
        .onChange(of: editor.sheetIndex) { _, _ in
            if filterActive { applyFilter(fit: true) }
            session.saveSheetIfChanged()
        }
    }

    private func refreshLinkedExcerptIDs(force: Bool = false) {
        guard force || cachedLinkedRevision != editor.revision else { return }
        var ids = Set<String>()
        for sheet in editor.workbook.sheets {
            for topic in sheet.allTopics {
                ids.formUnion(StudyMindMapMigration.excerptIDs(for: topic))
            }
        }
        cachedLinkedExcerptIDs = ids
        cachedLinkedRevision = editor.revision
    }

    private func navigate(from previous: Navigation?, to current: Navigation) {
        guard store.activeRoute == .studySet(studySetID: session.studyID) else { return }
        if let request = current.focus {
            guard request.studyID == session.studyID, editor.editingID == nil else { return }
            session.refreshExternalChanges()
            guard session.errorMessage == nil else { return }
            if let visible = editor.visibleTopicIDs, !visible.contains(request.topicID) {
                filterActive = false
                editor.showTopics(nil)
            }
            if session.reveal(request.topicID) { store.consumeStudyMindMapFocus(request) }
            return
        }
        if previous?.owner != current.owner { session.showLegacyCanvas(ownerID: current.owner) }
        if let previous, let node = current.node, previous.node != node || previous.center != current.center {
            session.focusLegacyTopic(node)
        }
    }

    private func publishExportSelection(updateCount: Bool = false) {
        guard store.activeRoute == .studySet(studySetID: session.studyID) else { return }
        let previous = store.studyMindMapExportSelection
        var count = previous?.studyID == session.studyID ? previous?.visibleTopicCount : nil
        let vis = currentVisibility
        let shouldRecount = (updateCount && lastCountedVisibility != vis && editor.editingID == nil) || count == nil
        if shouldRecount {
            let sheet = editor.displayedSheet
            var pending: [Topic]
            if let id = editor.focusID, id != sheet.root.id, let branch = sheet.find(id) {
                pending = [branch]
            } else {
                pending = []
                pending.reserveCapacity(sheet.floating.count + 1)
                pending.append(contentsOf: sheet.floating)
                pending.append(sheet.root)
            }
            var visible = 0
            while let topic = pending.popLast() {
                visible += 1
                if !topic.collapsed { pending.append(contentsOf: topic.children) }
            }
            count = visible
            lastCountedVisibility = vis
        }
        let value = StudyMindMapExportSelection(studyID: session.studyID, focusedID: editor.focusID,
                                             selectedIDs: editor.selection, visibleTopicCount: count)
        if store.studyMindMapExportSelection != value { store.studyMindMapExportSelection = value }
    }

    private func recoverDraft() {
        guard NSApp?.activationPolicy() != .prohibited else { return }
        let panel = NSSavePanel()
        if let xmind = UTType(filenameExtension: "xmind") { panel.allowedContentTypes = [xmind] }
        let title = editor.sheet.title.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = title + " · 草稿.xmind"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do { try await session.saveDraftAndReload(to: url) }
                catch { store.showToast(error.localizedDescription) }
            }
        }
    }

    private var activeDocumentTitle: String {
        guard let documentID else { return "全部文档" }
        return store.mountedDocuments.first(where: { $0.id == documentID })?.title ?? "全部文档"
    }

    private var activeColorTitle: String {
        guard let colorIndex else { return "全部颜色" }
        return AexusTokens.swatch(colorIndex).name
    }

    private var excerptPicker: some View {
        let matches = matchingExcerpts
        let linked = cachedLinkedExcerptIDs
        let availableColors = Array(Set(store.excerpts.map(\.colorIndex))).sorted()
        return VStack(alignment: .leading, spacing: AexusTokens.Spacing.sm) {
            HStack(spacing: AexusTokens.Spacing.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText.color)
                TextField("搜索摘录正文、批注或标签", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.primaryText.color)
                    .focused($queryFocused)
                    .accessibilityIdentifier("study.mindmap.excerptQuery")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand()
                }
            }
            .padding(.horizontal, AexusTokens.Spacing.sm)
            .frame(height: 30)
            .background(
                palette.subtleSurface.color,
                in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    .strokeBorder(
                        queryFocused ? palette.accent.color : palette.cardBorder.color,
                        lineWidth: queryFocused ? 1 : AexusTokens.Stroke.hairline
                    )
                    .allowsHitTesting(false)
            }

            HStack(spacing: AexusTokens.Spacing.xs) {
                Menu {
                    Button("全部文档") { documentID = nil }
                    Divider()
                    ForEach(store.mountedDocuments) { document in
                        Button(document.title) { documentID = document.id }
                    }
                } label: {
                    excerptFilterChip(title: activeDocumentTitle, icon: "doc.text")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .workspacePointingHand()

                Menu {
                    Button("全部颜色") { colorIndex = nil }
                    Divider()
                    ForEach(availableColors, id: \.self) { index in
                        Button(AexusTokens.swatch(index).name) { colorIndex = index }
                    }
                } label: {
                    excerptFilterChip(
                        title: activeColorTitle,
                        icon: colorIndex == nil ? "paintpalette" : nil,
                        swatchColor: colorIndex.map { AexusTokens.swatch($0).base.color }
                    )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .workspacePointingHand()
            }

            HStack {
                Toggle("仅显示匹配摘录的主题", isOn: $filterActive)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.primaryText.color)
                    .accessibilityIdentifier("study.mindmap.filterTopics")
                Spacer()
                Text("\(matches.count) 条")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText.color)
                    .monospacedDigit()
            }

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)

            if matches.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: store.excerpts.isEmpty ? "text.quote" : "magnifyingglass")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.mutedText.color)
                    Text(store.excerpts.isEmpty ? "此学习集还没有摘录" : "没有匹配的摘录")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText.color)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(matches) { excerpt in
                            StudyExcerptPickerRow(
                                excerpt: excerpt,
                                sourceLabel: sourceLabel(excerpt),
                                isLinked: linked.contains(excerpt.id),
                                palette: palette
                            ) {
                                pickerOpen = false
                                session.addOrReveal(excerpt)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(AexusTokens.Spacing.md)
        .frame(width: 376)
        .onAppear {
            refreshLinkedExcerptIDs(force: true)
            queryFocused = true
        }
    }

    private func excerptFilterChip(title: String, icon: String?, swatchColor: Color? = nil) -> some View {
        HStack(spacing: 5) {
            if let swatchColor {
                Circle()
                    .fill(swatchColor)
                    .frame(width: 8, height: 8)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.secondaryText.color)
            }
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.primaryText.color)
                .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(palette.secondaryText.color)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(
            palette.subtleSurface.color,
            in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                .strokeBorder(palette.cardBorder.color, lineWidth: AexusTokens.Stroke.hairline)
                .allowsHitTesting(false)
        }
    }

    private func sourceLabel(_ excerpt: Excerpt) -> String {
        let name = store.mountedDocuments.first(where: { $0.id == excerpt.documentID })?.title ?? "来源文档"
        return "\(name) · \(excerpt.mediaRange?.label ?? String(excerpt.pageIndex + 1))"
    }

    private func sourceChoice(_ excerpt: Excerpt) -> String {
        let text = excerpt.text.isEmpty ? (excerpt.ocrText ?? "图像摘录") : excerpt.text
        let preview = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "\(sourceLabel(excerpt)) · \(preview.prefix(42))"
    }

    private func applyFilter(fit: Bool = false) {
        let visible = filterActive ? StudyMindMapMigration.topicIDs(in: editor.sheet, matching: Set(matchingExcerpts.map(\.id)),
                                                                   virtualGroups: store.virtualExcerptGroups) : nil
        let changed = editor.visibleTopicIDs != visible
        editor.showTopics(visible)
        if changed || fit { editor.fitRequest += 1 }
    }
}

@MainActor
private struct StudyExcerptPickerRow: View {
    let excerpt: Excerpt
    let sourceLabel: String
    let isLinked: Bool
    let palette: AexusThemePalette
    let onAction: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let swatch = AexusTokens.swatch(excerpt.colorIndex)
        HStack(spacing: AexusTokens.Spacing.sm) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(swatch.base.color)
                .frame(width: 3)
                .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(ClozeMarkupProjection.strip(excerpt.text.isEmpty ? (excerpt.ocrText ?? "图像摘录") : excerpt.text))
                    .font(.system(size: 12))
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(2)
                Text(sourceLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(action: onAction) {
                Text(isLinked ? "定位" : "添加")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isLinked ? palette.accent.color : palette.primaryText.color)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        isLinked ? palette.selectionFill.color : palette.subtleSurface.color,
                        in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                            .strokeBorder(
                                isLinked ? palette.accent.opacity(0.35) : palette.cardBorder.color,
                                lineWidth: AexusTokens.Stroke.hairline
                            )
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .workspacePointingHand()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            hovered ? palette.hoverFill.color : palette.cardBackground.color,
            in: RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                .strokeBorder(palette.divider.color, lineWidth: AexusTokens.Stroke.hairline)
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : AexusTokens.Motion.microHover, value: hovered)
    }
}
