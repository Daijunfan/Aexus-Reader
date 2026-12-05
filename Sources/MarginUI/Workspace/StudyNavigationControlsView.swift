import SwiftUI
import AppKit
import MarginCore
import MindMapEngine

// MARK: - Study navigation and adaptive presentation

@MainActor
struct StudyNavigationStageView: View {
    @ObservedObject var store: MarginWorkspaceStore
    @Binding var isNavigatorPresented: Bool
    var topTrafficLightsInsetWhenCollapsed: CGFloat = 0

    init(store: MarginWorkspaceStore, isNavigatorPresented: Binding<Bool>, topTrafficLightsInsetWhenCollapsed: CGFloat = 0) {
        self.store = store
        self._isNavigatorPresented = isNavigatorPresented
        self.topTrafficLightsInsetWhenCollapsed = topTrafficLightsInsetWhenCollapsed
    }

    private let navigatorWidth = MarginTokens.sideDrawerWidth

    private var minimumStageWidth: CGFloat {
        let study = store.activeStudySet
        let mode = study?.viewMode ?? .splitDocAndMindMap
        let showsDocument = mode != .mindMapOnly && mode != .outlineOnly
        let showsBoth = mode == .splitDocAndMindMap || mode == .splitDocAndOutline || mode == .reviewMode
        let orientation = study?.splitOrientation ?? .leftMapRightDoc
        let sideBySide = orientation == .leftMapRightDoc || orientation == .leftDocRightMap
        let hasDocument = store.activeDocument.map { document in
            !document.isTrashed
                && study?.documentIDs.contains(document.id) == true
                && store.mountedDocuments.contains { $0.id == document.id }
        } ?? false
        let hasReference = store.secondaryReferenceDocumentID.map { referenceID in
            referenceID != store.activeDocument?.id
                && (store.mountedDocuments.contains { $0.id == referenceID && !$0.isTrashed }
                    || store.documents.contains { $0.id == referenceID && !$0.isTrashed })
        } ?? false
        let finderWidth: CGFloat = showsDocument && hasDocument && store.isLeftDrawerOpen
            && store.activeDocument?.format != .media
            ? MarginTokens.sideDrawerWidth + 1 : 0
        let documentMinimum: CGFloat = (hasReference ? 508 : 260) + finderWidth
        let paneWidth: CGFloat
        if showsBoth && sideBySide {
            let storedRatio = study?.splitRatio ?? 0.54
            let firstFraction = CGFloat(storedRatio.isFinite ? min(0.84, max(0.16, storedRatio)) : 0.54)
            let documentFraction = orientation == .leftDocRightMap ? firstFraction : 1 - firstFraction
            // Ratios describe the first pane. Adding widths alone can leave the
            // document's fraction too narrow for both its paper and page finder.
            paneWidth = max(documentMinimum / documentFraction, 220 / (1 - documentFraction)) + 1
        } else {
            paneWidth = showsDocument ? documentMinimum : 220
        }
        let researchWidth: CGFloat = store.isResearchDrawerOpen ? 317 : 0
        return paneWidth + researchWidth
    }

    var body: some View {
        GeometryReader { geometry in
            let visible = isNavigatorPresented && !store.isReaderImmersive
            let docked = visible && geometry.size.width >= navigatorWidth + 1 + minimumStageWidth
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if docked {
                        Color.clear.frame(width: navigatorWidth).allowsHitTesting(false)
                        WorkspaceHairline(.vertical, palette: store.palette)
                    }
                    StudySplitStageContainerView(
                        store: store,
                        topTrafficLightsInsetWhenCollapsed: topTrafficLightsInsetWhenCollapsed
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if visible {
                    if !docked {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { isNavigatorPresented = false }
                            .accessibilityHidden(true)
                    }
                    // Keep one sidebar identity while changing its presentation so
                    // a resize preserves the search, folder filter and text focus.
                    StudyNavigationSidebarView(store: store, isPresented: $isNavigatorPresented)
                        .frame(width: docked ? navigatorWidth : min(navigatorWidth, max(1, geometry.size.width - 16)))
                        .overlay {
                            Rectangle().strokeBorder(
                                store.palette.divider.color,
                                lineWidth: docked ? 0 : MarginTokens.Stroke.hairline
                            )
                        }
                        .shadow(
                            color: .black.opacity(docked ? 0 : (store.palette.isDark ? 0.32 : 0.14)),
                            radius: docked ? 0 : 8, x: docked ? 0 : 3, y: 0
                        )
                        .padding(docked ? 0 : 8)
                }
            }
        }
    }
}

@MainActor
struct StudyNavigationSidebarView: View {
    @ObservedObject var store: MarginWorkspaceStore
    @Binding var isPresented: Bool
    @State private var query = ""
    @State private var folderID: String?
    @State private var showsUnfiledOnly = false
    @State private var section: NavigationSection = .contents

    private enum NavigationSection: String {
        case contents
        case studySets
    }

    init(store: MarginWorkspaceStore, isPresented: Binding<Bool>) {
        self.store = store
        self._isPresented = isPresented
    }

    private var palette: MarginThemePalette { store.palette }
    private var studyID: String? {
        guard case .studySet(let id) = store.activeRoute,
              store.activeStudySet?.id == id,
              store.activeStudySet?.isTrashed == false else { return nil }
        return id
    }
    private var activeMode: StudyViewMode {
        let mode = store.activeStudySet?.viewMode ?? .splitDocAndMindMap
        return mode == .reviewMode ? .splitDocAndMindMap : mode
    }
    private var showsOutline: Bool { activeMode == .outlineOnly || activeMode == .splitDocAndOutline }
    private var showsSynthesis: Bool { activeMode != .docOnly }
    private var filteredStudies: [StudySet] {
        store.studySets.filter {
            !$0.isTrashed && matches($0.title)
                && (showsUnfiledOnly ? $0.folderID == nil : folderID == nil || $0.folderID == folderID)
        }
    }
    private var filteredDocuments: [MarginDocument] {
        store.mountedDocuments.filter { !$0.isTrashed && matches($0.title) }
    }
    private var filteredSubmaps: [MindMapNode] {
        store.nodes.filter { $0.studySetID == studyID && $0.hasChildMindMap && matches($0.title) }
    }
    private var folderTitle: String {
        if showsUnfiledOnly { return "未分类" }
        return store.folders.first(where: { $0.id == folderID })?.name ?? "全部文件夹"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 2) {
                ForEach([(NavigationSection.contents, "当前学习集"), (NavigationSection.studySets, "学习集")], id: \.0.rawValue) { item in
                    let isSelected = (section == item.0)
                    Button {
                        section = item.0
                    } label: {
                        Text(item.1)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? palette.primaryText.color : palette.secondaryText.color)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(isSelected ? palette.segmentedActiveThumb.color : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mn4AppKitCursorShield(.pointingHand, enabled: true, priority: 10)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(palette.segmentedTrack.color)
            )
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .accessibilityIdentifier("study.navigator.scope")
            searchField
            if section == .studySets { folderMenu }
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if section == .studySets {
                        sectionTitle("学习集", count: filteredStudies.count)
                        if filteredStudies.isEmpty { emptyLabel("没有匹配的学习集") }
                        ForEach(filteredStudies) { study in
                            navigationRow(
                                study.title, detail: "\(study.documentIDs.count) 篇文档",
                                icon: .libraryStudySets, selected: study.id == studyID,
                                identifier: "study.navigator.study.\(study.id)"
                            ) { openStudy(study.id) }
                        }
                    } else if studyID != nil {
                        WorkspaceHairline(.horizontal, palette: palette).padding(.vertical, 6)
                        synthesisLinks
                        if !filteredSubmaps.isEmpty {
                            sectionTitle("子脑图", count: filteredSubmaps.count)
                            ForEach(filteredSubmaps) { node in
                                navigationRow(
                                    node.title.isEmpty ? "未命名子脑图" : node.title,
                                    icon: .mindMapChildMapPortal,
                                    selected: showsSynthesis && store.activeChildMindMapOwnerID == node.id,
                                    identifier: "study.navigator.submap.\(node.id)"
                                ) { showSynthesis(outline: showsOutline, ownerID: node.id) }
                            }
                        }
                        sectionTitle("当前学习集文档", count: filteredDocuments.count)
                        if filteredDocuments.isEmpty { emptyLabel("没有匹配的关联文档") }
                        ForEach(filteredDocuments) { document in
                            navigationRow(
                                document.title, detail: document.readingExtentLabel,
                                icon: documentIcon(document.format),
                                selected: store.activeDocument?.id == document.id,
                                identifier: "study.navigator.document.\(document.id)"
                            ) { openDocument(document.id) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            WorkspaceHairline(.horizontal, palette: palette)
            footer
        }
        .background(palette.sidebarBackground.color)
        .background { StudyNavigatorBoundsMarker().allowsHitTesting(false) }
        .environment(\.workspacePalette, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.navigator.content")
        .onChange(of: store.folders.map(\.id)) { _, ids in
            if let folderID, !ids.contains(folderID) { self.folderID = nil }
        }
        .onChange(of: studyID) { _, _ in
            section = .contents
            query = ""
        }
        .onChange(of: section) { _, _ in query = "" }
        .onExitCommand { isPresented = false }
    }

    private var header: some View {
        HStack(spacing: 8) {
            MarginMN4Icon(.libraryStudySets, size: 16)
            Text("学习集导航").font(MarginTokens.Typography.cardTitle)
            Spacer(minLength: 0)
            Button { isPresented = false } label: {
                MarginMN4Icon(.closeCross, size: 12).frame(width: 26, height: 28)
            }
            .buttonStyle(.plain)
            .help("关闭学习集导航")
            .accessibilityLabel("关闭学习集导航")
            .accessibilityIdentifier("study.navigator.close")
        }
        .foregroundStyle(palette.primaryText.color)
        .padding(.horizontal, 10)
        .frame(height: MarginTokens.mindMapSubToolbarHeight)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            MarginMN4Icon(.search, size: 13).foregroundStyle(palette.mutedText.color)
            TextField(section == .contents ? "查找文档或子脑图" : "查找学习集名称", text: $query)
                .textFieldStyle(.plain)
                .font(MarginTokens.Typography.cardBody)
                .accessibilityIdentifier("study.navigator.nameSearch")
            if !query.isEmpty {
                Button { query = "" } label: { MarginMN4Icon(.closeCross, size: 10) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除名称筛选")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: MarginTokens.Radius.control).fill(palette.cardBackground.color))
        .padding(.horizontal, 8)
    }

    private var folderMenu: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 180,
            sections: {
                let topItems = [
                    MN4PopoverMenuItem(
                        id: "all",
                        title: "全部文件夹",
                        iconKind: .libraryFolder,
                        isSelected: !showsUnfiledOnly && folderID == nil
                    ) { folderID = nil; showsUnfiledOnly = false },
                    MN4PopoverMenuItem(
                        id: "unfiled",
                        title: "未分类",
                        iconKind: .libraryFolder,
                        isSelected: showsUnfiledOnly
                    ) { folderID = nil; showsUnfiledOnly = true }
                ]
                let folderItems = store.folders
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { folder in
                        MN4PopoverMenuItem(
                            id: folder.id,
                            title: folder.name,
                            iconKind: .libraryFolder,
                            isSelected: !showsUnfiledOnly && folderID == folder.id
                        ) { folderID = folder.id; showsUnfiledOnly = false }
                    }
                return [
                    MN4PopoverMenuSection(id: "scope", items: topItems),
                    MN4PopoverMenuSection(id: "folders", items: folderItems)
                ]
            }
        ) {
            HStack(spacing: 6) {
                MarginMN4Icon(.libraryFolder, size: 13)
                Text(folderTitle).lineLimit(1)
                Spacer(minLength: 0)
                MarginMN4Icon(.chevronDown, size: 9)
            }
            .font(MarginTokens.Typography.caption)
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .accessibilityLabel("按文件夹筛选学习集")
        .accessibilityValue(folderTitle)
    }

    private var synthesisLinks: some View {
        Group {
            sectionTitle("脑图与大纲", count: nil)
            navigationRow(
                "主脑图", icon: .studySegmentMindMap,
                selected: showsSynthesis && !showsOutline && store.activeChildMindMapOwnerID == nil && store.focusedBranchNodeID == nil,
                identifier: "study.navigator.rootMap"
            ) { showSynthesis(outline: false, ownerID: nil) }
            navigationRow(
                "大纲", icon: .outlineHierarchy,
                selected: showsOutline && store.activeChildMindMapOwnerID == nil && store.focusedBranchNodeID == nil,
                identifier: "study.navigator.outline"
            ) { showSynthesis(outline: true, ownerID: nil) }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                store.isShortcutHUDPresented = false
                store.omniSearchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                store.isOmniSearchPresented = true
            } label: {
                Label { Text("全文检索") } icon: { MarginMN4Icon(.search, size: 13) }
            }
            .help("检索学习集卡片内容")
            .accessibilityIdentifier("study.navigator.fullTextSearch")
            Spacer(minLength: 0)
            Button {
                guard let studyID,
                      let study = store.database.getStudySet(id: studyID), !study.isTrashed else { return }
                LibraryImportExportCoordinator.presentImportPanel(
                    store: store, intoFolderID: study.folderID, attachToStudySetID: study.id
                )
            } label: {
                Label { Text("导入") } icon: { MarginMN4Icon(.importDocument, size: 13) }
            }
            .help("导入并关联到当前学习集")
            .accessibilityIdentifier("study.navigator.import")
        }
        .buttonStyle(.plain)
        .font(MarginTokens.Typography.caption)
        .foregroundStyle(palette.accent.color)
        .padding(10)
        .disabled(studyID == nil)
    }

    private func sectionTitle(_ title: String, count: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let count { Text("\(count)").monospacedDigit() }
        }
        .font(MarginTokens.Typography.sectionHeader)
        .foregroundStyle(palette.mutedText.color)
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func emptyLabel(_ title: String) -> some View {
        Text(title).font(MarginTokens.Typography.caption)
            .foregroundStyle(palette.mutedText.color).padding(8)
    }

    private func navigationRow(
        _ title: String, detail: String? = nil, icon: MarginMN4IconKind,
        selected: Bool, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MarginMN4Icon(icon, size: 15)
                    .foregroundStyle(selected ? palette.accent.color : palette.secondaryText.color)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(MarginTokens.Typography.sidebarRow(selected: selected)).lineLimit(1)
                    if let detail {
                        Text(detail).font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if selected { MarginMN4Icon(.checkmark, size: 11).foregroundStyle(palette.accent.color) }
            }
            .foregroundStyle(palette.primaryText.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: MarginTokens.Radius.control).fill(selected ? palette.selectionFill.color : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityValue(selected ? "当前" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func matches(_ title: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || title.localizedStandardContains(term)
    }

    private func openStudy(_ id: String) {
        guard id != studyID, let study = store.database.getStudySet(id: id), !study.isTrashed else { return }
        store.openStudySet(study)
    }

    private func openDocument(_ id: String) {
        guard studyID != nil, store.activeStudySet?.documentIDs.contains(id) == true,
              let document = store.mountedDocuments.first(where: { $0.id == id && !$0.isTrashed }) else { return }
        mn4SelectPrimaryDocument(document, in: store)
        if store.activeDocument?.id == id { mn4RevealDocumentPane(in: store) }
    }

    private func showSynthesis(outline: Bool, ownerID: String?) {
        guard let studyID else { return }
        if let ownerID {
            guard let node = store.nodes.first(where: { $0.id == ownerID && $0.studySetID == studyID }),
                  node.hasChildMindMap else { return }
            store.enterChildMindMap(ownerNodeID: ownerID)
        } else {
            store.navigateToChildMindMapScope(nil)
        }
        store.updateActiveStudySet { study in
            switch study.viewMode {
            case .mindMapOnly, .outlineOnly:
                study.viewMode = outline ? .outlineOnly : .mindMapOnly
            case .docOnly, .splitDocAndMindMap, .splitDocAndOutline, .reviewMode:
                study.viewMode = outline ? .splitDocAndOutline : .splitDocAndMindMap
            }
        }
    }

    private func documentIcon(_ format: DocumentFormat) -> MarginMN4IconKind {
        switch format {
        case .epub: return .libraryGuide
        case .image: return .imagePhoto
        case .media: return .play
        case .pdf, .markdown: return .singleDocument
        }
    }
}

@MainActor
private struct StudyNavigatorBoundsMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("study.navigator")
        view.setAccessibilityIdentifier("study.navigator")
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Shared directional linkage control

@MainActor
struct StudyLinkModeMenu: View {
    @ObservedObject var store: MarginWorkspaceStore
    var displaysTitle = false

    private var hasActiveStudy: Bool {
        guard case .studySet(let id) = store.activeRoute else { return false }
        return store.activeStudySet?.id == id && store.activeStudySet?.isTrashed == false
    }

    var body: some View {
        MN4CustomPopoverButton(
            palette: store.palette,
            arrowEdge: .bottom,
            minWidth: 176,
            isDisabled: !hasActiveStudy,
            items: {
                StudyLinkMode.allCases.map { mode in
                    MN4PopoverMenuItem(
                        id: mode.rawValue,
                        title: title(for: mode),
                        iconKind: .mindMapCrossLinkArc,
                        isSelected: store.studyLinkMode == mode
                    ) {
                        guard hasActiveStudy else { return }
                        store.studyLinkMode = mode
                    }
                }
            }
        ) {
            HStack(spacing: 5) {
                MarginMN4Icon(.mindMapCrossLinkArc, size: 17)
                if displaysTitle { Text(title(for: store.studyLinkMode)).font(MarginTokens.Typography.caption) }
            }
            .foregroundStyle(store.studyLinkMode != .none ? store.palette.accent.color : store.palette.secondaryText.color)
            .padding(.horizontal, 4)
            .frame(minWidth: 28, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(store.studyLinkMode != .none ? store.palette.selectionFill.color : Color.clear)
            )
        }
        .accessibilityLabel("文档与脑图联动")
        .accessibilityValue(title(for: store.studyLinkMode))
        .accessibilityIdentifier("study.linkMode")
        .help("文档与脑图联动：\(title(for: store.studyLinkMode))")
    }

    private func title(for mode: StudyLinkMode) -> String {
        switch mode {
        case .both: return "双向联动"
        case .documentToMap: return "从文档定位到脑图"
        case .mapToDocument: return "从脑图定位到文档"
        case .none: return "联动关闭"
        }
    }
}
