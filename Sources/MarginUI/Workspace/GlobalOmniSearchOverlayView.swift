import SwiftUI
import AppKit
import Foundation
import MarginCore
import ReviewEngine
import XmindCore

// MARK: - Search categories and scope

public enum OmniSearchPrimarySegment: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case documents = "搜文档全文"
    case mindMapCards = "搜脑图卡片"
    case outlineAndTags = "搜大纲与标签"

    public var id: String { rawValue }

    fileprivate var displayTitle: String {
        switch self {
        case .all: return "全部"
        case .documents: return "文档"
        case .mindMapCards: return "卡片"
        case .outlineAndTags: return "大纲与标签"
        }
    }

    fileprivate var mn4IconKind: MarginMN4IconKind {
        switch self {
        case .all: return .search
        case .documents: return .libraryDocuments
        case .mindMapCards: return .mindMapTree
        case .outlineAndTags: return .outlineHierarchy
        }
    }
}

/// Name lookup remains available before a document has a searchable text index.
public enum OmniSearchMatchMode: String, CaseIterable, Identifiable, Sendable {
    case fullText = "全文"
    case documentNames = "名称"

    public var id: String { rawValue }
}

public enum OmniSearchScope: String, CaseIterable, Identifiable, Sendable {
    case allLibrary = "全库检索"
    case activeStudySet = "当前学习集"
    case activeDocument = "当前文档"

    public var id: String { rawValue }
}

public enum OmniSearchFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case documentName = "文档名称"
    case documentPage = "文档原文"
    case ocrText = "离线 OCR"
    case excerpt = "摘录"
    case mindMapNode = "脑图卡片"
    case comment = "卡片评论"
    case flashcard = "复习闪卡"
    case outlineAndTag = "大纲与标签"
    case quickCommand = "快捷指令"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .all: return "sparkles"
        case .documentName: return "doc"
        case .documentPage: return "doc.text.magnifyingglass"
        case .ocrText: return "text.viewfinder"
        case .excerpt: return "highlighter"
        case .mindMapNode: return "point.3.connected.trianglepath.dotted"
        case .comment: return "text.bubble"
        case .flashcard: return "rectangle.stack"
        case .outlineAndTag: return "list.bullet.indent"
        case .quickCommand: return "terminal"
        }
    }

    public var mappedHitKind: SearchHitKind? {
        switch self {
        case .all, .documentName, .outlineAndTag, .quickCommand: return nil
        case .documentPage: return .documentPage
        case .ocrText: return .ocrText
        case .excerpt: return .excerpt
        case .mindMapNode: return .mindMapNode
        case .comment: return .comment
        case .flashcard: return .flashcard
        }
    }

    public var primarySegment: OmniSearchPrimarySegment {
        switch self {
        case .all, .quickCommand: return .all
        case .documentName, .documentPage, .ocrText, .excerpt: return .documents
        case .mindMapNode, .comment, .flashcard: return .mindMapCards
        case .outlineAndTag: return .outlineAndTags
        }
    }
}

private extension OmniSearchFilterTab {
    var mn4IconKind: MarginMN4IconKind {
        switch self {
        case .all: return .search
        case .documentName, .documentPage: return .singleDocument
        case .ocrText: return .excerptVisionOCR
        case .excerpt: return .highlighter
        case .mindMapNode: return .mindMapTree
        case .comment: return .excerptCommentBubble
        case .flashcard: return .libraryReview
        case .outlineAndTag: return .outlineHierarchy
        case .quickCommand: return .commandKey
        }
    }
}

public struct OmniSearchItem: Identifiable, Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case document(documentID: String)
        case databaseHit(SearchHit, colorIndex: Int?)
        case outlineNode(nodeID: String, studySetID: String, documentID: String?, pageIndex: Int?, colorIndex: Int)
        case tagFilter(tag: String, studySetID: String?, nodeID: String?, documentID: String?)
        case quickCommand(String)
    }

    public let id: String
    public let tab: OmniSearchFilterTab
    public let title: String
    public let snippet: String
    public let breadcrumb: String
    public let pageBadge: String?
    public let tags: [String]
    public let colorIndex: Int?
    public let payload: Payload
}

// Each source keeps its own allowance so a common outline word cannot crowd out
// tag hits, or a large study set hide document tags. These are presentation
// results only; the database and full source text remain unchanged.
private struct OmniSearchResultBuffer: Sendable {
    enum Bucket: Hashable, Sendable {
        case category(OmniSearchFilterTab)
        case outline
        case nodeTag
        case documentTag
    }

    let isIdle: Bool
    private(set) var values: [OmniSearchItem] = []
    private var bucketCounts: [Bucket: Int] = [:]

    init(isIdle: Bool) {
        self.isIdle = isIdle
    }

    var count: Int { values.count }

    func isFull(_ bucket: Bucket) -> Bool {
        let limit: Int
        switch bucket {
        case .category(.documentName):
            limit = 120
        case .category(.quickCommand):
            limit = 16
        case .category(.mindMapNode) where isIdle:
            limit = 10
        case .category where isIdle:
            limit = 0
        case .outline:
            limit = isIdle ? 10 : 120
        case .nodeTag:
            limit = isIdle ? 8 : 60
        case .documentTag:
            limit = isIdle ? 0 : 60
        case .category:
            limit = 120
        }
        return bucketCounts[bucket, default: 0] >= limit
    }

    mutating func append(_ item: OmniSearchItem) {
        let bucket: Bucket
        switch item.payload {
        case .outlineNode:
            bucket = .outline
        case .tagFilter(_, _, let nodeID, _):
            bucket = nodeID == nil ? .documentTag : .nodeTag
        case .document, .databaseHit, .quickCommand:
            bucket = .category(item.tab)
        }
        guard !isFull(bucket) else { return }
        bucketCounts[bucket, default: 0] += 1
        values.append(OmniSearchItem(
            id: item.id,
            tab: item.tab,
            title: ClozeMarkupProjection.strip(item.title),
            snippet: Self.clippedSnippet(item.snippet),
            breadcrumb: ClozeMarkupProjection.strip(item.breadcrumb),
            pageBadge: item.pageBadge,
            tags: item.tags,
            colorIndex: item.colorIndex,
            payload: item.payload
        ))
    }

    mutating func append(contentsOf items: [OmniSearchItem]) {
        for item in items {
            append(item)
        }
    }

    static func clippedSnippet(_ text: String) -> String {
        let stripped = ClozeMarkupProjection.strip(text)
        let prefix = stripped.prefix(320)
        return prefix.endIndex == stripped.endIndex ? String(prefix) : String(prefix) + "…"
    }
}

// MARK: - Global search panel

@MainActor
public struct GlobalOmniSearchOverlayView: View {
    @ObservedObject public var store: MarginWorkspaceStore

    @FocusState private var isQueryFocused: Bool
    @State private var query: String = ""
    @State private var scope: OmniSearchScope = .allLibrary
    @State private var matchMode: OmniSearchMatchMode = .fullText
    @State private var selectedDocumentFilterID: String?
    @State private var hasMoreNameResults = false
    @State private var primarySegment: OmniSearchPrimarySegment = .all
    @State private var selectedTab: OmniSearchFilterTab = .all
    @State private var selectedIndex: Int = 0
    @State private var evaluatedItems: [OmniSearchItem] = []
    @State private var tabCounts: [OmniSearchFilterTab: Int] = [:]
    @State private var searchLatencyMs: Double = 0.0
    @State private var keyMonitor: Any? = nil
    @State private var evaluationTask: Task<Void, Never>? = nil
    @State private var isEvaluating: Bool = false
    @State private var searchErrorMessage: String?
    @State private var isPreviewPresented: Bool = false
    @State private var isOverlayVisible: Bool = false
    @State private var deferredAppearTask: Task<Void, Never>? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var keyboardWindowReference = WorkspaceKeyboardWindowReference()

    public init(
        store: MarginWorkspaceStore,
        initialMatchMode: OmniSearchMatchMode = .fullText
    ) {
        self.store = store
        self._matchMode = State(initialValue: initialMatchMode)
    }

    private var searchStudySetID: String? {
        switch store.activeRoute {
        case .studySet(let studySetID), .reviewDeck(let studySetID):
            return store.activeStudySet?.id == studySetID ? studySetID : nil
        case .library, .documentReader:
            return nil
        }
    }

    private var searchDocumentID: String? {
        switch store.activeRoute {
        case .documentReader(let documentID):
            return store.activeDocument?.id == documentID ? documentID : nil
        case .studySet:
            return store.activeDocument?.id
        case .library, .reviewDeck:
            return nil
        }
    }

    private var isStudyWorkspaceActive: Bool {
        guard case .studySet(let studySetID) = store.activeRoute else { return false }
        return store.activeStudySet?.id == studySetID
    }

    private var filterableDocuments: [MarginDocument] {
        let allowedIDs: Set<String>?
        switch scope {
        case .allLibrary:
            allowedIDs = nil
        case .activeStudySet:
            allowedIDs = Set(store.activeStudySet?.documentIDs ?? [])
        case .activeDocument:
            allowedIDs = Set(searchDocumentID.map { [$0] } ?? [])
        }
        return store.documents
            .filter { !$0.isTrashed && (allowedIDs?.contains($0.id) ?? true) }
            .sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    private var documentFilterTitle: String {
        guard let selectedDocumentFilterID else { return "所有文档" }
        return store.documents.first(where: {
            $0.id == selectedDocumentFilterID && !$0.isTrashed
        })?.title ?? "文档已移除"
    }

    private func normalizeDocumentFilter() {
        guard let documentID = selectedDocumentFilterID else { return }
        let isLive = store.documents.contains { $0.id == documentID && !$0.isTrashed }
        let isInScope: Bool
        switch scope {
        case .allLibrary:
            isInScope = true
        case .activeStudySet:
            isInScope = searchStudySetID != nil
                && (store.activeStudySet?.documentIDs.contains(documentID) ?? false)
        case .activeDocument:
            isInScope = searchDocumentID == documentID
        }
        if !isLive || !isInScope {
            selectedDocumentFilterID = nil
        }
    }

    private var resultSummary: String {
        if isEvaluating { return "正在搜索…" }
        if searchErrorMessage != nil { return "搜索未完成" }
        return hasMoreNameResults ? "前 \(visibleItems.count) 项" : "\(visibleItems.count) 项"
    }

    private var emptyResultMessage: String {
        if isEvaluating { return "正在搜索…" }
        if let searchErrorMessage { return searchErrorMessage }
        if matchMode == .documentNames {
            return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "此范围内暂无文档" : "没有找到匹配的文档"
        }
        return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "输入关键词搜索" : "没有找到相关内容"
    }

    private var visibleItems: [OmniSearchItem] {
        if matchMode == .documentNames {
            return evaluatedItems.filter { $0.tab == .documentName }
        }
        var pool = evaluatedItems
        switch primarySegment {
        case .all:
            break
        case .documents:
            pool = pool.filter { $0.tab == .documentName || $0.tab == .documentPage || $0.tab == .ocrText || $0.tab == .excerpt }
        case .mindMapCards:
            pool = pool.filter { $0.tab == .mindMapNode || $0.tab == .comment || $0.tab == .flashcard }
        case .outlineAndTags:
            pool = pool.filter { $0.tab == .outlineAndTag }
        }
        if selectedTab != .all {
            pool = pool.filter { $0.tab == selectedTab }
        }
        return pool
    }

    private func primarySegmentCount(_ seg: OmniSearchPrimarySegment) -> Int {
        switch seg {
        case .all:
            return evaluatedItems.count
        case .documents:
            return (tabCounts[.documentName] ?? 0) + (tabCounts[.documentPage] ?? 0)
                + (tabCounts[.ocrText] ?? 0) + (tabCounts[.excerpt] ?? 0)
        case .mindMapCards:
            return (tabCounts[.mindMapNode] ?? 0) + (tabCounts[.comment] ?? 0) + (tabCounts[.flashcard] ?? 0)
        case .outlineAndTags:
            return tabCounts[.outlineAndTag] ?? 0
        }
    }

    private var clampedSelectedIndex: Int {
        let count = visibleItems.count
        return count == 0 ? 0 : min(max(0, selectedIndex), count - 1)
    }

    private var selectedItem: OmniSearchItem? {
        let items = visibleItems
        guard !items.isEmpty else { return nil }
        return items[min(max(0, selectedIndex), items.count - 1)]
    }

    public var body: some View {
        let palette = store.palette

        GeometryReader { geo in
            let outerInset = MarginTokens.Spacing.xl
            let modalWidth = min(580, max(0, geo.size.width - outerInset * 2))
            let topInset = min(max(outerInset, geo.size.height * 0.10), max(0, geo.size.height - outerInset))
            let modalHeight = min(520, max(0, geo.size.height - topInset - outerInset))
            let spotlightRadius = MarginTokens.Radius.modal

            ZStack(alignment: .top) {
                // Dimmed Backdrop
                MarginTokens.Elevation.popover(isDark: palette.isDark).color.color
                    .ignoresSafeArea()
                    .opacity(isOverlayVisible ? 1.0 : 0.0)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismiss()
                    }

                // Compact panel chrome follows the shared theme palette.
                VStack(spacing: 0) {
                    searchInputBar(palette: palette)
                    WorkspaceHairline(.horizontal, palette: palette)
                    scopeAndCategoryFilterBar(palette: palette)
                    WorkspaceHairline(.horizontal, palette: palette)

                    if isPreviewPresented, let current = selectedItem {
                        VStack(spacing: 0) {
                            previewNavigationBar(palette: palette)
                            WorkspaceHairline(.horizontal, palette: palette)
                            livePreviewPane(for: current, palette: palette)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        resultsListView(palette: palette)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    WorkspaceHairline(.horizontal, palette: palette)
                    footerHintBar(palette: palette)
                }
                .frame(width: modalWidth, height: modalHeight)
                .clipShape(RoundedRectangle(cornerRadius: spotlightRadius, style: .continuous))
                .mn4PopoverChrome(palette: palette, cornerRadius: spotlightRadius)
                .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
                .scaleEffect(isOverlayVisible ? 1.0 : 0.985)
                .opacity(isOverlayVisible ? 1.0 : 0.0)
                .padding(.top, topInset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .background(
            WorkspaceKeyboardWindowAnchor(reference: keyboardWindowReference)
                .frame(width: 0, height: 0)
        )
        .zIndex(120)
        .onAppear {
            if scope == .activeStudySet, searchStudySetID == nil {
                scope = searchDocumentID == nil ? .allLibrary : .activeDocument
            } else if scope == .activeDocument, searchDocumentID == nil {
                scope = searchStudySetID == nil ? .allLibrary : .activeStudySet
            }
            if !store.omniSearchQuery.isEmpty {
                query = store.omniSearchQuery
            }
            if reduceMotion || NSApp?.activationPolicy() == .prohibited {
                isOverlayVisible = true
            } else {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                    isOverlayVisible = true
                }
            }
            deferredAppearTask?.cancel()
            deferredAppearTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled, store.isOmniSearchPresented else { return }
                runEvaluation()
                if store.isOmniSearchPresented, keyboardWindowReference.window?.isKeyWindow == true {
                    isQueryFocused = true
                }
            }
            installKeyMonitor()
        }
        .onDisappear {
            deferredAppearTask?.cancel()
            deferredAppearTask = nil
            isOverlayVisible = false
            cancelEvaluation()
            isQueryFocused = false
            removeKeyMonitor()
            if !store.isOmniSearchPresented {
                store.omniSearchQuery = ""
            }
        }
        .onChange(of: store.omniSearchQuery) { _, newExternalQuery in
            if !newExternalQuery.isEmpty && query != newExternalQuery {
                query = newExternalQuery
            }
        }
        .onChange(of: store.activeRoute) { _, _ in
            refreshForContextChange()
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            refreshForContextChange()
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            refreshForContextChange()
        }
        .onChange(of: store.secondaryReferenceDocumentID) { _, _ in
            runEvaluation()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            runEvaluation()
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
            isPreviewPresented = false
            runEvaluation()
        }
        .onChange(of: scope) { _, _ in
            selectedDocumentFilterID = nil
            selectedIndex = 0
            isPreviewPresented = false
            runEvaluation()
        }
        .onChange(of: matchMode) { _, _ in
            primarySegment = .all
            selectedTab = .all
            selectedIndex = 0
            isPreviewPresented = false
            runEvaluation()
        }
        .onChange(of: selectedDocumentFilterID) { _, _ in
            selectedIndex = 0
            isPreviewPresented = false
            runEvaluation()
        }
        .onChange(of: primarySegment) { _, newSeg in
            selectedIndex = 0
            isPreviewPresented = false
            if selectedTab != .all && selectedTab.primarySegment != newSeg {
                selectedTab = .all
            }
        }
        .onChange(of: selectedTab) { _, _ in
            selectedIndex = 0
            isPreviewPresented = false
        }
    }

    // MARK: - Search Input Header

    private func searchInputBar(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            MarginMN4Icon(.search, size: 18, lineWidth: 1.60)
                .foregroundStyle(isQueryFocused ? palette.accent.color : palette.secondaryText.color)

            TextField(
                "",
                text: $query,
                prompt: Text(matchMode == .documentNames ? "按名称搜索文档" : "搜索文档、卡片或标签")
                    .foregroundStyle(palette.mutedText.color)
            )
            .textFieldStyle(.plain)
            .font(MarginTokens.Typography.toolbarItem())
            .foregroundStyle(palette.primaryText.color)
            .tint(palette.accent.color)
            .focused($isQueryFocused)
            .onSubmit {
                if let item = selectedItem {
                    activate(item)
                }
            }
            .accessibilityLabel(matchMode == .documentNames ? "按名称搜索文档" : "搜索文档、卡片或标签")
            .help(matchMode == .documentNames
                  ? "按文档标题和原始文件名查找"
                  : "支持 AND / OR / NOT、双引号短语、NEAR/2 和 file:文档名；使用 # 筛选标签")

            HStack(spacing: 2) {
                ForEach(OmniSearchMatchMode.allCases) { mode in
                    let isSelected = matchMode == mode
                    Button {
                        matchMode = mode
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? palette.accent.color : palette.primaryText.color)
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(isSelected ? palette.segmentedActiveThumb.color : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspacePointingHand()
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                    .fill(palette.segmentedTrack.color)
            )
            .frame(width: 108)
            .accessibilityLabel("按全文或文档名称搜索")
            .accessibilityIdentifier("omni.search.matchMode")

            if !query.isEmpty {
                Button {
                    query = ""
                    isQueryFocused = true
                } label: {
                    MarginMN4Icon(.closeCross, size: 11, lineWidth: 1.50)
                        .frame(width: 24, height: 26)
                }
                .buttonStyle(WorkspaceToolbarButtonStyle(
                    palette: palette,
                    horizontalPadding: 0,
                    height: 26
                ))
                .help("清空搜索词")
                .accessibilityLabel("清空搜索词")
            }

            Button(action: dismiss) {
                Text("取消")
                    .font(MarginTokens.Typography.toolbarItem())
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                palette: palette,
                horizontalPadding: MarginTokens.Spacing.sm,
                height: 28
            ))
            .help("关闭搜索 (Esc)")
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 44)
        .background(palette.toolbarBackground.color)
        .accessibilityIdentifier("omni.search.input")
    }

    // MARK: - Compact category control and native filter menus

    private func scopeAndCategoryFilterBar(palette: MarginThemePalette) -> some View {
        let relevantSubTabs: [OmniSearchFilterTab] = {
            switch primarySegment {
            case .all: return OmniSearchFilterTab.allCases.filter { $0 != .documentName }
            case .documents: return [.all, .documentPage, .ocrText, .excerpt]
            case .mindMapCards: return [.all, .mindMapNode, .comment, .flashcard]
            case .outlineAndTags: return [.all, .outlineAndTag]
            }
        }()

        return VStack(spacing: 0) {
            if matchMode == .fullText {
                HStack(spacing: 2) {
                    ForEach(OmniSearchPrimarySegment.allCases) { segment in
                        OmniSearchCategoryButton(
                            segment: segment,
                            isSelected: primarySegment == segment,
                            palette: palette
                        ) {
                            primarySegment = segment
                            selectedTab = .all
                            selectedIndex = 0
                        }
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                        .fill(palette.segmentedTrack.color)
                )
                .padding(.horizontal, MarginTokens.Spacing.md)
                .padding(.top, MarginTokens.Spacing.sm)
            }

            HStack(spacing: MarginTokens.Spacing.md) {
                OmniSearchFilterMenu(
                    title: scope.rawValue,
                    accessibilityTitle: "搜索范围",
                    palette: palette,
                    items: {
                        OmniSearchScope.allCases.compactMap { candidate in
                            guard (candidate != .activeStudySet || searchStudySetID != nil)
                                && (candidate != .activeDocument || searchDocumentID != nil) else { return nil }
                            return MN4PopoverMenuItem(
                                id: "scope.\(candidate.rawValue)",
                                title: candidate.rawValue,
                                isSelected: scope == candidate
                            ) {
                                scope = candidate
                            }
                        }
                    }
                )

                if scope != .activeDocument {
                    OmniSearchFilterMenu(
                        title: documentFilterTitle,
                        accessibilityTitle: "限定文档",
                        palette: palette,
                        maximumLabelWidth: 168,
                        items: {
                            [MN4PopoverMenuItem(
                                id: "doc.all",
                                title: "所有文档",
                                isSelected: selectedDocumentFilterID == nil
                            ) {
                                selectedDocumentFilterID = nil
                            }] + filterableDocuments.map { document in
                                MN4PopoverMenuItem(
                                    id: "doc.\(document.id)",
                                    title: document.title,
                                    isSelected: selectedDocumentFilterID == document.id
                                ) {
                                    selectedDocumentFilterID = document.id
                                }
                            }
                        }
                    )
                    .accessibilityIdentifier("omni.search.documentFilter")
                }

                if matchMode == .fullText {
                    WorkspaceHairline(.vertical, palette: palette)
                        .frame(height: 13)

                    OmniSearchFilterMenu(
                        title: selectedTab == .all ? "所有类型" : selectedTab.rawValue,
                        accessibilityTitle: "按内容类型筛选",
                        palette: palette,
                        items: {
                            relevantSubTabs.map { tab in
                                let title = tab == .all ? "所有类型" : tab.rawValue
                                let count = tab == .all ? primarySegmentCount(primarySegment) : (tabCounts[tab] ?? 0)
                                return MN4PopoverMenuItem(
                                    id: "tab.\(tab.rawValue)",
                                    title: "\(title)（\(count)）",
                                    isSelected: selectedTab == tab
                                ) {
                                    selectedTab = tab
                                }
                            }
                        }
                    )
                }

                Spacer(minLength: MarginTokens.Spacing.xs)

                Text(resultSummary)
                    .font(MarginTokens.Typography.microNumeric.monospacedDigit())
                    .foregroundStyle(palette.mutedText.color)
                    .lineLimit(1)
                    .help(hasMoreNameResults ? "仅显示前 120 个匹配文档，请缩小搜索范围。" : "当前筛选下的搜索结果")
                    .accessibilityIdentifier("omni.search.resultCount")
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 30)
        }
        .background(palette.sidebarBackground.color)
    }

    // MARK: - Results List (Zero SQLite Work During Hover / Arrow Selection)

    private func resultsListView(palette: MarginThemePalette) -> some View {
        let items = visibleItems
        let resolvedIndex = items.isEmpty ? 0 : min(max(0, selectedIndex), items.count - 1)
        let selectedResultID = items.indices.contains(resolvedIndex) ? items[resolvedIndex].id : nil
        return Group {
            if items.isEmpty {
                VStack(spacing: MarginTokens.Spacing.sm) {
                    MarginMN4Icon(.search, size: 20, lineWidth: 1.50)
                        .foregroundStyle(palette.mutedText.color)
                    Text(emptyResultMessage)
                        .font(MarginTokens.Typography.toolbarItem())
                        .foregroundStyle(palette.secondaryText.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                Button {
                                    selectedIndex = index
                                    activate(item)
                                } label: {
                                    OmniSearchRowView(
                                        item: item,
                                        query: query,
                                        isSelected: index == resolvedIndex,
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .accessibilityElement(children: .combine)
                                .accessibilityValue(index == resolvedIndex ? "已选择" : "")
                                .contextMenu {
                                    Button("打开") {
                                        selectedIndex = index
                                        activate(item)
                                    }
                                    Button("预览") {
                                        selectedIndex = index
                                        isPreviewPresented = true
                                    }
                                }
                            }
                        }
                        .padding(.top, MarginTokens.Spacing.xxs)
                        .padding(.bottom, 24)
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(
                            stops: [
                                .init(color: palette.cardBackground.color.opacity(0.0), location: 0.0),
                                .init(color: palette.cardBackground.color.opacity(0.72), location: 0.55),
                                .init(color: palette.cardBackground.color, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        .allowsHitTesting(false)
                    }
                    .onAppear {
                        if let selectedResultID {
                            proxy.scrollTo(selectedResultID, anchor: .center)
                        }
                    }
                    .onChange(of: selectedResultID) { _, newID in
                        if let newID {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .background(palette.cardBackground.color)
    }

    private func previewNavigationBar(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            Button {
                isPreviewPresented = false
                isQueryFocused = true
            } label: {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MarginMN4Icon(.chevronLeft, size: 11, lineWidth: 1.50)
                    Text("返回结果")
                        .font(MarginTokens.Typography.caption)
                }
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                palette: palette,
                horizontalPadding: MarginTokens.Spacing.xs,
                height: 24
            ))

            Spacer()
            Text("\(clampedSelectedIndex + 1) / \(visibleItems.count)")
                .font(MarginTokens.Typography.microNumeric.monospacedDigit())
                .foregroundStyle(palette.mutedText.color)

            Button {
                selectedIndex = max(0, clampedSelectedIndex - 1)
            } label: {
                MarginMN4Icon(.chevronUp, size: 12, lineWidth: 1.5)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 0, height: 24))
            .disabled(isEvaluating || clampedSelectedIndex == 0)
            .help("预览上一项")
            .accessibilityLabel("预览上一项")
            .accessibilityIdentifier("omni.search.preview.previous")

            Button {
                selectedIndex = min(visibleItems.count - 1, clampedSelectedIndex + 1)
            } label: {
                MarginMN4Icon(.chevronDown, size: 12, lineWidth: 1.5)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, horizontalPadding: 0, height: 24))
            .disabled(isEvaluating || clampedSelectedIndex >= max(0, visibleItems.count - 1))
            .help("预览下一项")
            .accessibilityLabel("预览下一项")
            .accessibilityIdentifier("omni.search.preview.next")
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 30)
        .background(palette.toolbarBackground.color)
    }

    // MARK: - Selected result preview

    private func livePreviewPane(for item: OmniSearchItem, palette: MarginThemePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MarginTokens.Spacing.lg) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    if let cIdx = item.colorIndex {
                        MarginMN4SwatchDot(
                            colorIndex: cIdx,
                            size: 13,
                            isSelected: false,
                            onDarkSurface: palette.isDark
                        )
                    } else {
                        MarginMN4Icon(item.tab.mn4IconKind, size: 15.5, lineWidth: 1.55)
                            .foregroundStyle(palette.secondaryText.color)
                    }
                    Text(item.tab.rawValue)
                        .font(MarginTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText.color)
                    Spacer()
                    if let badge = item.pageBadge {
                        Text(badge)
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }

                Text(item.title)
                    .font(MarginTokens.Typography.cardTitle.weight(.bold))
                    .foregroundStyle(palette.primaryText.color)
                    .fixedSize(horizontal: false, vertical: true)

                if !item.breadcrumb.isEmpty {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.libraryFolder, size: 14, lineWidth: 1.50)
                            .foregroundStyle(palette.mutedText.color)
                        Text(item.breadcrumb)
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.mutedText.color)
                            .lineLimit(2)
                    }
                }

                WorkspaceHairline(.horizontal, palette: palette)

                HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
                    if let cIdx = item.colorIndex {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(MarginTokens.swatch(cIdx).borderStroke(isDark: palette.isDark).color)
                            .frame(width: 3)
                    }

                    Self.highlightedText(
                        from: Self.deduplicatedSnippet(item.snippet, title: item.title, query: query),
                        query: query,
                        palette: palette
                    )
                        .font(MarginTokens.Typography.shelfItemTitle)
                        .lineSpacing(MarginTokens.Spacing.xxs)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !item.tags.isEmpty {
                    FlowTagsRow(tags: item.tags, palette: palette)
                }

                Spacer(minLength: 8)

                MN4OmniPreviewActionButton(
                    title: item.tab == .quickCommand ? "执行操作" : "打开所在位置",
                    palette: palette
                ) {
                    activate(item)
                }
            }
            .padding(MarginTokens.Spacing.xl)
        }
        .background(palette.cardElevatedBackground.color)
    }

    private func footerHintBar(palette: MarginThemePalette) -> some View {
        HStack(spacing: MarginTokens.Spacing.md) {
            Text("↑↓ 选择")
            Text("↵ 打开")
            if matchMode == .fullText {
                Text("⌃⇥ 分类")
                    .help("Control-Tab 切换分类；Command-1 至 Command-4 直接选择分类")
            }
            Spacer(minLength: MarginTokens.Spacing.sm)

            Button {
                isPreviewPresented.toggle()
            } label: {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    MarginMN4Icon(.singleDocument, size: 13, lineWidth: 1.50)
                    Text(isPreviewPresented ? "搜索结果" : "预览")
                }
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(
                isSelected: isPreviewPresented,
                palette: palette,
                horizontalPadding: MarginTokens.Spacing.xs,
                height: 24
            ))
            .disabled(selectedItem == nil || isEvaluating)
            .help(isPreviewPresented ? "返回搜索结果 (Esc / ⌘↩)" : "预览选中的结果 (⌘↩)")
        }
        .font(MarginTokens.Typography.caption)
        .foregroundStyle(palette.secondaryText.color)
        .padding(.horizontal, MarginTokens.Spacing.md)
        .frame(height: 30)
        .background(palette.toolbarBackground.color)
    }

    // MARK: - Search Evaluation Engine (FTS5 Pushdown + Comment + Outline Hierarchy + `#标签` Indexing)

    private func runEvaluation(immediate: Bool = false) {
        evaluationTask?.cancel()
        evaluationTask = nil
        guard store.isOmniSearchPresented else {
            isEvaluating = false
            return
        }
        normalizeDocumentFilter()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHeadless = (NSApp?.activationPolicy() == .prohibited) || (ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1")
        let requestedScope = scope
        let requestedMatchMode = matchMode
        let requestedDocumentFilterID = selectedDocumentFilterID
        let requestedRoute = store.activeRoute
        let activeStudySetSnapshot = searchStudySetID == nil ? nil : store.activeStudySet
        let activeStudySetID = activeStudySetSnapshot?.id
        let activeDocumentID = searchDocumentID
        let referenceDocumentID = store.secondaryReferenceDocumentID
        let contentRevision = store.contentMutationRevision
        let studySetFilter = requestedScope == .activeStudySet ? activeStudySetID : nil
        let documentFilter = requestedScope == .activeDocument
            ? activeDocumentID : requestedDocumentFilterID
        let nameScopeDocumentIDs: Set<String>?
        switch requestedScope {
        case .allLibrary:
            nameScopeDocumentIDs = nil
        case .activeStudySet:
            nameScopeDocumentIDs = Set(activeStudySetSnapshot?.documentIDs ?? [])
        case .activeDocument:
            nameScopeDocumentIDs = Set(activeDocumentID.map { [$0] } ?? [])
        }
        let documentsSnapshot = store.documents
        let studySetsSnapshot = store.studySets
        let nodesSnapshot = activeStudySetSnapshot == nil ? [] : store.nodes
        let excerptsSnapshot = store.excerpts
        let database = store.database
        selectedIndex = 0
        isPreviewPresented = false
        evaluatedItems = []
        tabCounts = [:]
        hasMoreNameResults = false
        searchErrorMessage = nil
        searchLatencyMs = 0
        isEvaluating = true

        let queryPlan: MarginSearchQueryPlan?
        do {
            if requestedMatchMode == .fullText && !trimmed.isEmpty && !trimmed.hasPrefix("#") {
                queryPlan = try MarginSearchQueryPlan(query: trimmed)
            } else {
                queryPlan = nil
            }
        } catch {
            searchErrorMessage = error.localizedDescription
            isEvaluating = false
            return
        }
        let quickCommandsSnapshot = requestedMatchMode == .fullText
            && requestedDocumentFilterID == nil
            && (trimmed.isEmpty || queryPlan?.allowsLiteralSupplement == true)
            ? matchingQuickCommands(for: trimmed.lowercased(), queryPlan: queryPlan) : []

        evaluationTask = Task { @MainActor in
            if !trimmed.isEmpty && !immediate && !isHeadless {
                do {
                    try await Task.sleep(nanoseconds: 120_000_000)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, store.isOmniSearchPresented else { return }

            let worker = Task.detached(priority: .userInitiated) {
                [database, trimmed, studySetFilter, documentFilter,
                 activeStudySetSnapshot, documentsSnapshot, studySetsSnapshot,
                 nodesSnapshot, excerptsSnapshot, quickCommandsSnapshot,
                 requestedMatchMode, nameScopeDocumentIDs, queryPlan]
                () -> (items: [OmniSearchItem], counts: [OmniSearchFilterTab: Int], latencyMs: Double, namesTruncated: Bool, errorMessage: String?)? in
                guard !Task.isCancelled else { return nil }
                let start = CFAbsoluteTimeGetCurrent()
                var documentTitles: [String: String] = [:]
                var epubDocumentIDs = Set<String>()
                for document in documentsSnapshot {
                    guard !Task.isCancelled else { return nil }
                    documentTitles[document.id] = document.title
                    if document.format == .epub { epubDocumentIDs.insert(document.id) }
                }
                var studySetTitles: [String: String] = [:]
                var liveStudySetIDs: [String] = []
                for studySet in studySetsSnapshot {
                    guard !Task.isCancelled else { return nil }
                    studySetTitles[studySet.id] = studySet.title
                    if !studySet.isTrashed,
                       documentFilter.map({ studySet.documentIDs.contains($0) }) ?? true {
                        liveStudySetIDs.append(studySet.id)
                    }
                }
                var items = OmniSearchResultBuffer(isIdle: trimmed.isEmpty)
                var namesTruncated = false

                let targetStudySetIDs: [String] = {
                    if let studySetFilter {
                        return activeStudySetSnapshot?.isTrashed == false ? [studySetFilter] : []
                    }
                    return liveStudySetIDs
                }()

                if requestedMatchMode == .documentNames {
                    // Filename lookup is independent of text indexing and never
                    // turns a filename (including "#") into a body/tag query.
                    let candidates = documentsSnapshot.filter { document in
                        !document.isTrashed
                            && (nameScopeDocumentIDs?.contains(document.id) ?? true)
                            && (documentFilter == nil || document.id == documentFilter)
                    }.sorted { lhs, rhs in
                        let leftDate = lhs.lastOpenedAt ?? lhs.updatedAt
                        let rightDate = rhs.lastOpenedAt ?? rhs.updatedAt
                        if leftDate != rightDate { return leftDate > rightDate }
                        let order = lhs.title.localizedStandardCompare(rhs.title)
                        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
                    }
                    for document in candidates {
                        guard !Task.isCancelled else { return nil }
                        let filename = URL(
                            fileURLWithPath: document.originalFilePath ?? document.filePath
                        ).lastPathComponent
                        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
                        guard trimmed.isEmpty
                            || document.title.range(of: trimmed, options: options) != nil
                            || filename.range(of: trimmed, options: options) != nil else { continue }
                        if items.isFull(.category(.documentName)) {
                            namesTruncated = true
                            break
                        }
                        let sourceName = filename.isEmpty ? document.title : filename
                        items.append(OmniSearchItem(
                            id: "document-name-\(document.id)",
                            tab: .documentName,
                            title: document.title.isEmpty ? sourceName : document.title,
                            snippet: Self.wrapKeyword(in: sourceName, query: trimmed),
                            breadcrumb: "\(document.sourceFormatDisplayName) · \(max(1, document.pageCount)) \(document.format == .epub ? "章" : "页")",
                            pageBadge: nil,
                            tags: document.tags,
                            colorIndex: nil,
                            payload: .document(documentID: document.id)
                        ))
                    }
                } else if trimmed.isEmpty {
                    var recentCount = 0
                    for node in nodesSnapshot {
                        guard !Task.isCancelled else { return nil }
                        if let studySetFilter, node.studySetID != studySetFilter { continue }
                        if let documentFilter, node.documentID != documentFilter { continue }
                        let documentName = node.documentID.flatMap { documentTitles[$0] }
                            ?? (activeStudySetSnapshot?.title ?? "知识卡片")
                        items.append(OmniSearchItem(
                            id: "idle-node-\(node.id)",
                            tab: .mindMapNode,
                            title: node.title.isEmpty ? "无标题卡片" : node.title,
                            snippet: node.bodyText.isEmpty ? (node.comments.first?.content ?? "脑图知识节点") : node.bodyText,
                            breadcrumb: documentName,
                            pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                            tags: node.tags,
                            colorIndex: node.colorIndex,
                            payload: .databaseHit(
                                SearchHit(
                                    kind: .mindMapNode,
                                    entityID: node.id,
                                    studySetID: node.studySetID,
                                    documentID: node.documentID,
                                    pageIndex: node.pageIndex,
                                    title: node.title,
                                    snippet: OmniSearchResultBuffer.clippedSnippet(node.bodyText),
                                    tags: node.tags
                                ),
                                colorIndex: node.colorIndex
                            )
                        ))
                        recentCount += 1
                        if recentCount == 10 { break }
                    }

                    // Populate Outline & Tag idle entries so `搜大纲与标签` segment is immediately rich on open
                    var seenIdleTags = Set<String>()
                    for node in nodesSnapshot {
                        guard !Task.isCancelled else { return nil }
                        if items.isFull(.outline) && items.isFull(.nodeTag) { break }
                        if let studySetFilter, node.studySetID != studySetFilter { continue }
                        if let documentFilter, node.documentID != documentFilter { continue }
                        if !node.title.isEmpty, !items.isFull(.outline) {
                            let ssTitle = studySetTitles[node.studySetID] ?? "大纲节点"
                            items.append(OmniSearchItem(
                                id: "idle-outline-\(node.id)",
                                tab: .outlineAndTag,
                                title: node.title,
                                snippet: node.bodyText.isEmpty ? "大纲结构节点" : node.bodyText,
                                breadcrumb: "\(ssTitle) › 结构大纲",
                                pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                tags: node.tags,
                                colorIndex: node.colorIndex,
                                payload: .outlineNode(
                                    nodeID: node.id,
                                    studySetID: node.studySetID,
                                    documentID: node.documentID,
                                    pageIndex: node.pageIndex,
                                    colorIndex: node.colorIndex
                                )
                            ))
                        }
                        for rawTag in node.tags {
                            guard !Task.isCancelled else { return nil }
                            if items.isFull(.nodeTag) { break }
                            let cleanTag = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                            guard !cleanTag.isEmpty, seenIdleTags.insert(cleanTag).inserted else { continue }
                            items.append(OmniSearchItem(
                                id: "idle-tag-\(cleanTag)",
                                tab: .outlineAndTag,
                                title: "#\(cleanTag)",
                                snippet: "关联卡片：\(node.title.isEmpty ? "知识节点" : node.title)",
                                breadcrumb: "全库 #标签索引",
                                pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                tags: [cleanTag],
                                colorIndex: node.colorIndex,
                                payload: .tagFilter(
                                    tag: cleanTag,
                                    studySetID: node.studySetID,
                                    nodeID: node.id,
                                    documentID: node.documentID
                                )
                            ))
                        }
                        if items.count >= 28 { break }
                    }
                } else {
                    let cleanTagQuery = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
                    var nodeColorMap: [String: Int] = [:]
                    for node in nodesSnapshot {
                        guard !Task.isCancelled else { return nil }
                        nodeColorMap[node.id] = node.colorIndex
                    }
                    var excerptColorMap: [String: Int] = [:]
                    for excerpt in excerptsSnapshot {
                        guard !Task.isCancelled else { return nil }
                        excerptColorMap[excerpt.id] = excerpt.colorIndex
                    }
                    if !trimmed.hasPrefix("#"), let queryPlan {
                        do {
                            guard !Task.isCancelled else { return nil }
                            let primaryHits = try database.searchFTSValidated(
                                plan: queryPlan,
                                studySetID: studySetFilter,
                                documentID: documentFilter,
                                limit: 120
                            )
                            guard !Task.isCancelled else { return nil }

                            // Keep the original ranking, then cache each category so
                            // switching filters is immediate even in a large library.
                            var hits = primaryHits
                            var seenHitIDs = Set(primaryHits.map { "\($0.kind.rawValue):\($0.entityID)" })
                            for kind in SearchHitKind.allCases {
                                guard !Task.isCancelled else { return nil }
                                if primaryHits.filter({ $0.kind == kind }).count >= 120 { continue }
                                let categoryHits = try database.searchFTSValidated(
                                    plan: queryPlan,
                                    studySetID: studySetFilter,
                                    documentID: documentFilter,
                                    kinds: [kind],
                                    limit: 120
                                )
                                guard !Task.isCancelled else { return nil }
                                for hit in categoryHits {
                                    let key = "\(hit.kind.rawValue):\(hit.entityID)"
                                    if seenHitIDs.insert(key).inserted {
                                        hits.append(hit)
                                    }
                                }
                            }

                            for hit in hits {
                                guard !Task.isCancelled else { return nil }
                                let tab: OmniSearchFilterTab
                                switch hit.kind {
                                case .documentPage: tab = .documentPage
                                case .ocrText: tab = .ocrText
                                case .excerpt: tab = .excerpt
                                case .mindMapNode: tab = .mindMapNode
                                case .comment: tab = .comment
                                case .flashcard: tab = .flashcard
                                }
                                let documentPart = hit.documentID.flatMap { documentTitles[$0] }
                                let studySetPart = hit.studySetID.flatMap { studySetTitles[$0] }
                                let breadcrumb = [studySetPart, documentPart].compactMap { $0 }.joined(separator: " › ")
                                let colorIndex: Int?
                                switch hit.kind {
                                case .mindMapNode: colorIndex = nodeColorMap[hit.entityID]
                                case .excerpt: colorIndex = excerptColorMap[hit.entityID]
                                default: colorIndex = nil
                                }
                                items.append(OmniSearchItem(
                                    id: "fts-\(hit.kind.rawValue)-\(hit.entityID)",
                                    tab: tab,
                                    title: hit.title.isEmpty ? hit.kind.displayTitle : hit.title,
                                    snippet: hit.snippet,
                                    breadcrumb: breadcrumb,
                                    pageBadge: Self.formatPageBadge(hit.pageIndex, isEPUB: hit.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                    tags: hit.tags,
                                    colorIndex: colorIndex,
                                    payload: .databaseHit(hit, colorIndex: colorIndex)
                                ))
                                // Structured queries use the already validated node
                                // hit in the outline category, never a raw text rescan.
                                if !queryPlan.allowsLiteralSupplement,
                                   hit.kind == .mindMapNode,
                                   let studySetID = hit.studySetID,
                                   !items.isFull(.outline) {
                                    items.append(OmniSearchItem(
                                        id: "outline-\(hit.entityID)",
                                        tab: .outlineAndTag,
                                        title: hit.title.isEmpty ? "大纲节点" : hit.title,
                                        snippet: hit.snippet,
                                        breadcrumb: "\(breadcrumb) › 大纲视图",
                                        pageBadge: Self.formatPageBadge(hit.pageIndex, isEPUB: hit.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                        tags: hit.tags,
                                        colorIndex: colorIndex,
                                        payload: .outlineNode(
                                            nodeID: hit.entityID,
                                            studySetID: studySetID,
                                            documentID: hit.documentID,
                                            pageIndex: hit.pageIndex,
                                            colorIndex: colorIndex ?? 0
                                        )
                                    ))
                                }
                            }
                        } catch {
                            return ([], [:], (CFAbsoluteTimeGetCurrent() - start) * 1000, false, error.localizedDescription)
                        }
                    }

                    let isTagQuery = trimmed.hasPrefix("#")
                    let canSupplement = isTagQuery || (queryPlan?.allowsLiteralSupplement ?? false)
                    for studySetID in targetStudySetIDs where canSupplement {
                        guard !Task.isCancelled else { return nil }
                        let needsComments = !isTagQuery && !items.isFull(.category(.comment))
                        let needsOutline = !isTagQuery && !items.isFull(.outline)
                        guard needsComments || needsOutline || !items.isFull(.nodeTag) else { break }
                        let candidateNodes: [MindMapNode]
                        if studySetID == activeStudySetSnapshot?.id {
                            candidateNodes = nodesSnapshot
                        } else {
                            candidateNodes = database.listNodes(studySetID: studySetID)
                        }
                        let nodeMap = Dictionary(uniqueKeysWithValues: candidateNodes.map { ($0.id, $0) })

                        for node in candidateNodes {
                            guard !Task.isCancelled else { return nil }
                            let needsComments = !isTagQuery && !items.isFull(.category(.comment))
                            let needsOutline = !isTagQuery && !items.isFull(.outline)
                            guard needsComments || needsOutline || !items.isFull(.nodeTag) else { break }
                            if let documentFilter, node.documentID != documentFilter { continue }

                            // 1. Comments use the same category allowance as FTS.
                            if needsComments {
                                for comment in node.comments {
                                    guard !Task.isCancelled else { return nil }
                                    if items.isFull(.category(.comment)) { break }
                                    guard queryPlan?.matchesLiteralSupplement(in: comment.content) == true else { continue }
                                    let documentPart = node.documentID.flatMap { documentTitles[$0] }
                                    let studySetPart = studySetTitles[node.studySetID]
                                    let breadcrumb = [studySetPart, documentPart, node.title]
                                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " › ")
                                    let highlighted = Self.wrapKeyword(in: comment.content, query: trimmed)
                                    items.append(OmniSearchItem(
                                        id: "comment-\(node.id)-\(comment.id)",
                                        tab: .comment,
                                        title: "\(node.title.isEmpty ? "卡片评论" : node.title) · \(comment.kind.displayTitle)",
                                        snippet: highlighted,
                                        breadcrumb: breadcrumb,
                                        pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                        tags: node.tags,
                                        colorIndex: node.colorIndex,
                                        payload: .databaseHit(
                                            SearchHit(
                                                kind: .comment,
                                                entityID: node.id,
                                                studySetID: node.studySetID,
                                                documentID: node.documentID,
                                                pageIndex: node.pageIndex,
                                                title: node.title,
                                                snippet: highlighted,
                                                tags: node.tags
                                            ),
                                            colorIndex: node.colorIndex
                                        )
                                    ))
                                }
                            }

                            // 2. Outline Hierarchy Path & `#标签` Match (`搜大纲与标签`)
                            let matchedTag: String? = items.isFull(.nodeTag) ? nil : node.tags.first(where: { rawTag in
                                let tag = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                                guard !tag.isEmpty else { return false }
                                if isTagQuery {
                                    return cleanTagQuery.isEmpty || tag.range(of: cleanTagQuery, options: .caseInsensitive) != nil
                                }
                                return queryPlan?.matchesLiteralSupplement(in: tag) == true
                            })
                            let titleMatched = needsOutline && queryPlan?.matchesLiteralSupplement(in: node.title) == true
                            let bodyMatched = needsOutline && !titleMatched && queryPlan?.matchesLiteralSupplement(in: node.bodyText) == true
                            if matchedTag != nil || titleMatched || bodyMatched {
                                var ancestorTitles: [String] = []
                                var curPID = node.parentID
                                var depthGuard = 0
                                while let pid = curPID, depthGuard < 5, let pNode = nodeMap[pid] {
                                    if !pNode.title.isEmpty { ancestorTitles.append(pNode.title) }
                                    curPID = pNode.parentID
                                    depthGuard += 1
                                }
                                let studySetPart = studySetTitles[node.studySetID] ?? "学习集"
                                let outlineTrail = ([studySetPart] + ancestorTitles.reversed()).joined(separator: " › ")

                                if let matchedTag {
                                    let primaryTag = matchedTag.hasPrefix("#") ? String(matchedTag.dropFirst()) : matchedTag
                                    items.append(OmniSearchItem(
                                        id: "tag-node-\(node.id)-\(primaryTag)",
                                        tab: .outlineAndTag,
                                        title: "#\(primaryTag) · \(node.title.isEmpty ? "脑图大纲节点" : node.title)",
                                        snippet: Self.wrapKeyword(in: node.bodyText.isEmpty ? node.title : node.bodyText, query: cleanTagQuery),
                                        breadcrumb: outlineTrail,
                                        pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                        tags: node.tags,
                                        colorIndex: node.colorIndex,
                                        payload: .tagFilter(
                                            tag: primaryTag,
                                            studySetID: node.studySetID,
                                            nodeID: node.id,
                                            documentID: node.documentID
                                        )
                                    ))
                                }

                                if titleMatched || bodyMatched {
                                    items.append(OmniSearchItem(
                                        id: "outline-\(node.id)",
                                        tab: .outlineAndTag,
                                        title: node.title.isEmpty ? "大纲节点" : node.title,
                                        snippet: Self.wrapKeyword(in: node.bodyText.isEmpty ? node.title : node.bodyText, query: trimmed),
                                        breadcrumb: "\(outlineTrail) › 大纲视图",
                                        pageBadge: Self.formatPageBadge(node.pageIndex, isEPUB: node.documentID.map { epubDocumentIDs.contains($0) } ?? false),
                                        tags: node.tags,
                                        colorIndex: node.colorIndex,
                                        payload: .outlineNode(
                                            nodeID: node.id,
                                            studySetID: node.studySetID,
                                            documentID: node.documentID,
                                            pageIndex: node.pageIndex,
                                            colorIndex: node.colorIndex
                                        )
                                    ))
                                }
                            }
                        }
                    }

                    // Document-level `#标签` matches
                    if studySetFilter == nil && canSupplement {
                        for doc in documentsSnapshot where !doc.isTrashed {
                            guard !Task.isCancelled else { return nil }
                            if items.isFull(.documentTag) { break }
                            if let documentFilter, doc.id != documentFilter { continue }
                            guard let tag = doc.tags.first(where: { rawTag in
                                let clean = rawTag.hasPrefix("#") ? String(rawTag.dropFirst()) : rawTag
                                guard !clean.isEmpty else { return false }
                                if isTagQuery {
                                    return cleanTagQuery.isEmpty || clean.range(of: cleanTagQuery, options: .caseInsensitive) != nil
                                }
                                return queryPlan?.matchesLiteralSupplement(in: clean) == true
                            }) else { continue }
                            let clean = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
                            items.append(OmniSearchItem(
                                id: "tag-doc-\(doc.id)-\(clean)",
                                tab: .outlineAndTag,
                                title: "#\(clean) · \(doc.title)",
                                snippet: "文档标签匹配 · 共 \(max(1, doc.pageCount)) \(doc.format == .epub ? "章" : "页")",
                                breadcrumb: "文档库 › #\(clean)",
                                pageBadge: doc.format == .epub ? "第1章" : "P.1",
                                tags: doc.tags,
                                colorIndex: nil,
                                payload: .tagFilter(tag: clean, studySetID: nil, nodeID: nil, documentID: doc.id)
                            ))
                        }
                    }
                }

                guard !Task.isCancelled else { return nil }
                if requestedMatchMode == .fullText {
                    items.append(contentsOf: quickCommandsSnapshot)
                }
                var counts: [OmniSearchFilterTab: Int] = [:]
                for item in items.values {
                    guard !Task.isCancelled else { return nil }
                    counts[item.tab, default: 0] += 1
                }
                return (items.values, counts, (CFAbsoluteTimeGetCurrent() - start) * 1000, namesTruncated, nil)
            }

            let result = await withTaskCancellationHandler(
                operation: { await worker.value },
                onCancel: { worker.cancel() }
            )
            guard !Task.isCancelled,
                  store.isOmniSearchPresented,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed,
                  scope == requestedScope,
                  matchMode == requestedMatchMode,
                  selectedDocumentFilterID == requestedDocumentFilterID,
                  store.activeRoute == requestedRoute,
                  searchStudySetID == activeStudySetID,
                  searchDocumentID == activeDocumentID,
                  store.secondaryReferenceDocumentID == referenceDocumentID,
                  store.contentMutationRevision == contentRevision,
                  let result else { return }
            evaluatedItems = result.items
            tabCounts = result.counts
            hasMoreNameResults = result.namesTruncated
            searchErrorMessage = result.errorMessage
            searchLatencyMs = result.latencyMs
            isEvaluating = false
            evaluationTask = nil
        }
    }

    private func cancelEvaluation() {
        evaluationTask?.cancel()
        evaluationTask = nil
        isEvaluating = false
    }

    private func refreshForContextChange() {
        if scope == .activeStudySet, searchStudySetID == nil {
            scope = searchDocumentID == nil ? .allLibrary : .activeDocument
            return
        }
        if scope == .activeDocument, searchDocumentID == nil {
            scope = searchStudySetID == nil ? .allLibrary : .activeStudySet
            return
        }
        selectedIndex = 0
        runEvaluation()
    }

    private func isQuickCommandAvailable(_ commandID: String) -> Bool {
        switch commandID {
        case "cmd.cycleTheme", "cmd.openShortcuts":
            return true
        case "cmd.splitDocMap", "cmd.splitDocOutline", "cmd.startReview":
            return isStudyWorkspaceActive
        case "cmd.openResearch":
            return isStudyWorkspaceActive || searchDocumentID != nil
        case "cmd.toggleRecall":
            return searchDocumentID != nil
        case "cmd.biDocCompare":
            guard isStudyWorkspaceActive else { return false }
            if store.secondaryReferenceDocumentID != nil { return true }
            guard let primaryID = store.activeDocument?.id else { return false }
            return store.mountedDocuments.contains { $0.id != primaryID && !$0.isTrashed }
        default:
            return false
        }
    }

    private func matchingQuickCommands(
        for qLower: String,
        queryPlan: MarginSearchQueryPlan? = nil
    ) -> [OmniSearchItem] {
        let commands: [(id: String, title: String, desc: String, keys: [String])] = [
            ("cmd.cycleTheme", "切换界面模板 (\(ThemePreset.canonicalPickerOrder.map(\.canonicalShortTitle).joined(separator: " / ")))", "切换至下一种阅读主题 (⇧⌘T)", ["theme", "light", "dark", "gray", "sepia", "green", "主题", "界面模板", "浅色", "暗黑", "灰色", "棕褐色", "绿色", "护眼"]),
            ("cmd.splitDocMap", "切换为「左脑图 · 右文档」经典分屏", "并排显示脑图与文档 (⌃1)", ["split", "mindmap", "分屏", "脑图", "双栏"]),
            ("cmd.biDocCompare", "开启/关闭双文对照视图", "并排对照阅读当前学习集中的两篇文档 (⌥⌘S)", ["compare", "dual", "双文对照", "对照", "并排"]),
            ("cmd.splitDocOutline", "切换为「文档 + 大纲」结构化模式", "边读文档边用 Tab/⇧Tab 组织层级大纲 (⌃4)", ["outline", "大纲", "结构"]),
            ("cmd.startReview", "进入复习卡片组（间隔复习）", "从脑图与重点挖空同步待复习卡片 (⌃6 / ⇧⌘R)", ["review", "fsrs", "anki", "flashcard", "复习", "复习卡片组", "闪卡"]),
            ("cmd.toggleRecall", "开启/关闭回忆模式（遮挡荧光笔与挖空）", "遮盖文档荧光笔与卡片重点挖空自测 (⇧Z / ⇧⌘M)", ["recall", "mask", "cloze", "遮挡", "回忆", "挖空"]),
            ("cmd.openResearch", "打开研究与词典", "查看词典释义与相关卡片 (⇧S / ⇧⌘D)", ["research", "dictionary", "研究", "词典"]),
            ("cmd.openShortcuts", "打开快捷键指南", "查看全部文档、脑图、大纲与复习快捷键 (⌘/)", ["shortcut", "key", "help", "快捷键"])
        ]
        return commands.compactMap { cmd in
            guard isQuickCommandAvailable(cmd.id) else { return nil }
            if let queryPlan {
                let content = ([cmd.title, cmd.desc] + cmd.keys).joined(separator: " ")
                guard queryPlan.matchesLiteralSupplement(in: content) else { return nil }
            } else if !qLower.isEmpty {
                let matched = cmd.title.lowercased().contains(qLower)
                    || cmd.desc.lowercased().contains(qLower)
                    || cmd.keys.contains(where: { $0.contains(qLower) })
                if !matched { return nil }
            }
            return OmniSearchItem(
                id: cmd.id,
                tab: .quickCommand,
                title: cmd.title,
                snippet: cmd.desc,
                breadcrumb: "工作区快捷指令",
                pageBadge: nil,
                tags: [],
                colorIndex: nil,
                payload: .quickCommand(cmd.id)
            )
        }
    }

    // MARK: - Instant Cross-Book Jump & Command Execution

    /// Results are snapshots. Revalidate at activation so a removed or moved
    /// source cannot change the view or selection of an unrelated study set.
    private func isSearchDestinationAvailable(_ payload: OmniSearchItem.Payload) -> Bool {
        func hasLiveStudySet(_ id: String?) -> Bool {
            guard let id, let studySet = store.database.getStudySet(id: id) else { return false }
            return !studySet.isTrashed
        }

        func hasLiveDocument(_ id: String?) -> Bool {
            guard let id, let document = store.database.getDocument(id: id) else { return false }
            return !document.isTrashed
        }

        func hasLiveNode(_ id: String, studySetID: String?) -> Bool {
            guard let studySetID, let node = store.database.getNode(id: id),
                  node.studySetID == studySetID else { return false }
            return hasLiveStudySet(studySetID)
        }

        switch payload {
        case .document(let documentID):
            guard hasLiveDocument(documentID) else { return false }
            if scope == .activeStudySet {
                guard let studySetID = searchStudySetID,
                      let studySet = store.database.getStudySet(id: studySetID),
                      !studySet.isTrashed else { return false }
                return studySet.documentIDs.contains(documentID)
            }
            return true
        case .quickCommand(let commandID):
            return isQuickCommandAvailable(commandID)
        case .databaseHit(let hit, _):
            if let studySetID = hit.studySetID, !studySetID.isEmpty, !hasLiveStudySet(studySetID) { return false }
            switch hit.kind {
            case .documentPage, .ocrText:
                return hasLiveDocument(hit.documentID)
            case .mindMapNode, .comment:
                return hasLiveNode(hit.entityID, studySetID: hit.studySetID)
            case .excerpt:
                guard let excerpt = store.database.getExcerpt(id: hit.entityID),
                      excerpt.studySetID == (hit.studySetID ?? "") else { return false }
                return hasLiveDocument(excerpt.documentID)
            case .flashcard:
                guard let card = store.database.getFlashcard(id: hit.entityID) else { return false }
                return card.studySetID == hit.studySetID && hasLiveStudySet(card.studySetID)
            }
        case .outlineNode(let nodeID, let studySetID, _, _, _):
            return hasLiveNode(nodeID, studySetID: studySetID)
        case .tagFilter(_, let studySetID, let nodeID, let documentID):
            if let nodeID { return hasLiveNode(nodeID, studySetID: studySetID) }
            if let documentID { return hasLiveDocument(documentID) }
            return true
        }
    }

    @discardableResult
    private func openSearchStudySet(_ studySetID: String) -> Bool {
        guard let studySet = store.database.getStudySet(id: studySetID),
              !studySet.isTrashed else {
            store.showToast("来源学习集已移除")
            return false
        }
        if store.activeRoute != .studySet(studySetID: studySetID) {
            store.openStudySet(studySet)
        }
        guard store.activeRoute == .studySet(studySetID: studySetID),
              store.activeStudySet?.id == studySetID else {
            store.showToast("无法打开来源学习集")
            return false
        }
        return true
    }

    private func sourceHighlightRect(for excerpt: Excerpt?) -> CodableRect? {
        guard let excerpt, let first = excerpt.rects.first else { return nil }
        let merged = excerpt.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
        return CodableRect(merged, isNormalized: first.isNormalized)
    }

    private func openSearchDocument(
        documentID: String,
        pageIndex: Int?,
        studySetID: String?,
        keyword: String,
        highlightRect: CodableRect? = nil,
        excerptID: String? = nil,
        nodeID: String? = nil
    ) {
        guard let document = store.database.getDocument(id: documentID),
              !document.isTrashed else {
            store.showToast("来源文档已移除")
            return
        }
        let sourceStudySetID = studySetID.flatMap { $0.isEmpty ? nil : $0 }
        let expectedRoute: ActiveWorkspaceRoute
        if let sourceStudySetID {
            guard let studySet = store.database.getStudySet(id: sourceStudySetID),
                  !studySet.isTrashed,
                  studySet.documentIDs.contains(documentID) else {
                store.showToast("来源文档已不在该学习集中，请从文档库打开")
                return
            }
            guard openSearchStudySet(sourceStudySetID) else { return }
            mn4RevealDocumentPane(in: store)
            mn4SelectPrimaryDocument(id: documentID, in: store)
            expectedRoute = .studySet(studySetID: sourceStudySetID)
        } else {
            store.openDocument(document)
            expectedRoute = .documentReader(documentID: documentID)
        }
        guard store.activeRoute == expectedRoute, store.activeDocument?.id == documentID else {
            store.showToast("无法打开来源文档")
            return
        }

        let currentDocument = store.activeDocument ?? document
        let page = min(max(0, pageIndex ?? store.activePageIndex), max(0, currentDocument.pageCount - 1))
        if document.format != .media { store.updateDocumentProgress(documentID: documentID, pageIndex: page) }
        let mediaRange = excerptID.flatMap { store.database.getExcerpt(id: $0)?.mediaRange }
        store.latestPulseJump = PulseJumpRequest(
            studySetID: sourceStudySetID,
            documentID: documentID,
            pageIndex: page,
            highlightRect: highlightRect,
            excerptID: excerptID,
            nodeID: sourceStudySetID == nil ? nil : nodeID,
            searchKeyword: keyword.isEmpty ? nil : keyword,
            mediaRange: mediaRange
        )
    }

    private func revealSearchNodeSource(_ nodeID: String, keyword: String) {
        guard let node = store.database.getNode(id: nodeID),
              store.activeRoute == .studySet(studySetID: node.studySetID) else { return }
        let excerpt: Excerpt? = node.excerptID.flatMap { store.database.getExcerpt(id: $0) }
            .flatMap { excerpt in
                guard excerpt.studySetID == node.studySetID,
                      node.documentID == nil || excerpt.documentID == node.documentID else { return nil }
                return excerpt
            }
        guard let documentID = node.documentID ?? excerpt?.documentID else { return }
        openSearchDocument(
            documentID: documentID,
            pageIndex: node.pageIndex ?? excerpt?.pageIndex,
            studySetID: node.studySetID,
            keyword: keyword,
            highlightRect: sourceHighlightRect(for: excerpt) ?? node.highlightRect,
            excerptID: excerpt?.id,
            nodeID: node.id
        )
    }

    private func activate(_ item: OmniSearchItem) {
        guard !isEvaluating else { return }
        guard isSearchDestinationAvailable(item.payload) else {
            store.showToast("搜索结果已变更，请重新选择")
            runEvaluation(immediate: true)
            return
        }
        let rawKeyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword: String
        if let plan = try? MarginSearchQueryPlan(query: rawKeyword) {
            let snippetText = item.snippet.replacingOccurrences(of: "【", with: "")
                .replacingOccurrences(of: "】", with: "")
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            let snippetTerm = plan.positiveHighlightTerms.first {
                snippetText.range(of: $0, options: options) != nil
            }
            let titleTerm = plan.positiveHighlightTerms.first {
                item.title.range(of: $0, options: options) != nil
            }
            keyword = snippetTerm ?? titleTerm ?? ""
        } else {
            keyword = rawKeyword
        }
        let scopedStudySetID = scope == .activeStudySet ? searchStudySetID : nil
        if case .quickCommand = item.payload {
            // Commands do not change reading location.
        } else if let document = store.activeDocument {
            store.recordReadingJump(fromDocID: document.id, fromPage: store.activePageIndex)
        }
        dismiss()

        switch item.payload {
        case .document(let documentID):
            openSearchDocument(
                documentID: documentID,
                pageIndex: nil,
                studySetID: scopedStudySetID,
                keyword: ""
            )

        case .quickCommand(let cmdID):
            switch cmdID {
            case "cmd.cycleTheme":
                store.cycleTheme()
            case "cmd.splitDocMap":
                store.updateActiveStudySet {
                    $0.viewMode = .splitDocAndMindMap
                    $0.splitOrientation = .leftMapRightDoc
                    $0.splitRatio = 0.54
                }
            case "cmd.biDocCompare":
                if !mn4ToggleDocumentComparison(in: store) {
                    store.showToast("请先关联另一篇文档以开启双文对照")
                }
            case "cmd.splitDocOutline":
                store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
            case "cmd.startReview":
                mn4BeginReview(in: store)
            case "cmd.toggleRecall":
                store.recallMaskEnabled.toggle()
            case "cmd.openResearch":
                store.isResearchDrawerOpen = true
            case "cmd.openShortcuts":
                store.isShortcutHUDPresented = true
            default:
                break
            }

        case .databaseHit(let hit, _):
            switch hit.kind {
            case .mindMapNode, .comment:
                guard let studySetID = hit.studySetID, openSearchStudySet(studySetID) else { return }
                store.jumpToMindMapNode(hit.entityID)
                revealSearchNodeSource(hit.entityID, keyword: keyword)

            case .excerpt:
                guard let excerpt = store.database.getExcerpt(id: hit.entityID) else { return }
                let studySetID = excerpt.studySetID.isEmpty ? nil : excerpt.studySetID
                let linkedNodeID: String? = excerpt.linkedNodeID.flatMap { nodeID in
                    guard let studySetID,
                          store.database.getNode(id: nodeID)?.studySetID == studySetID else { return nil }
                    return nodeID
                }
                if let studySetID {
                    guard openSearchStudySet(studySetID) else { return }
                    if let linkedNodeID {
                        store.jumpToMindMapNode(linkedNodeID)
                    }
                }
                openSearchDocument(
                    documentID: excerpt.documentID,
                    pageIndex: excerpt.pageIndex,
                    studySetID: studySetID,
                    keyword: keyword,
                    highlightRect: sourceHighlightRect(for: excerpt),
                    excerptID: excerpt.id,
                    nodeID: linkedNodeID
                )

            case .flashcard:
                guard let card = store.database.getFlashcard(id: hit.entityID) else {
                    store.showToast("复习卡片已移除")
                    return
                }
                mn4OpenFlashcardSearchResult(card, keyword: keyword, in: store)

            case .documentPage, .ocrText:
                guard let documentID = hit.documentID else { return }
                let explicitStudySetID = hit.studySetID.flatMap { $0.isEmpty ? nil : $0 }
                openSearchDocument(
                    documentID: documentID,
                    pageIndex: hit.pageIndex,
                    studySetID: explicitStudySetID ?? scopedStudySetID,
                    keyword: keyword
                )
            }

        case .outlineNode(let nodeID, let studySetID, _, _, _):
            guard openSearchStudySet(studySetID) else { return }
            let wasOutlineOnly = store.activeStudySet?.viewMode == .outlineOnly
            store.jumpToMindMapNode(nodeID)
            store.updateActiveStudySet {
                $0.viewMode = wasOutlineOnly ? .outlineOnly : .splitDocAndOutline
            }
            revealSearchNodeSource(nodeID, keyword: keyword)

        case .tagFilter(let tag, let studySetID, let nodeID, let documentID):
            if let nodeID, let studySetID {
                guard openSearchStudySet(studySetID) else { return }
                store.jumpToMindMapNode(nodeID)
                revealSearchNodeSource(nodeID, keyword: keyword)
            } else if let documentID {
                openSearchDocument(
                    documentID: documentID,
                    pageIndex: nil,
                    studySetID: nil,
                    keyword: ""
                )
            } else {
                store.openLibrary(section: .documents)
                store.showingTrash = false
                store.selectedFolderID = nil
                store.selectedTag = tag
            }
        }
    }

    private func dismiss() {
        deferredAppearTask?.cancel()
        deferredAppearTask = nil
        cancelEvaluation()
        isQueryFocused = false
        removeKeyMonitor()
        withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
            isOverlayVisible = false
            store.isOmniSearchPresented = false
        }
        store.omniSearchQuery = ""
    }

    // MARK: - Keyboard navigation (query arrows, Control-Tab, preview, Escape)

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard store.isOmniSearchPresented,
                  let ownerWindow = keyboardWindowReference.window,
                  event.window === ownerWindow,
                  ownerWindow.isKeyWindow,
                  ownerWindow.attachedSheet == nil,
                  NSApp.modalWindow == nil else { return event }
            if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if matchMode == .fullText {
                let segments = OmniSearchPrimarySegment.allCases
                if flags == .command,
                   let characters = event.charactersIgnoringModifiers,
                   let number = Int(characters), (1...segments.count).contains(number) {
                    primarySegment = segments[number - 1]
                    selectedTab = .all
                    selectedIndex = 0
                    return nil
                }
                if event.keyCode == 48 && (flags == .control || flags == [.control, .shift]),
                   let index = segments.firstIndex(of: primarySegment) {
                    let delta = flags.contains(.shift) ? -1 : 1
                    primarySegment = segments[(index + delta + segments.count) % segments.count]
                    selectedTab = .all
                    selectedIndex = 0
                    return nil
                }
            }
            // Plain Tab/Shift-Tab retain native focus traversal through the
            // query, filter menus, result buttons and preview controls.
            if flags == .command && (event.keyCode == 36 || event.keyCode == 76) {
                guard !isEvaluating, selectedItem != nil else { return event }
                isPreviewPresented.toggle()
                if !isPreviewPresented { isQueryFocused = true }
                return nil
            }
            guard flags.isEmpty else { return event }
            if event.keyCode == 53 {
                if isPreviewPresented {
                    isPreviewPresented = false
                    isQueryFocused = true
                } else {
                    dismiss()
                }
                return nil
            }
            // Only the query field delegates arrows/Return to result navigation.
            // Preview visibility does not imply focus: Tab may have moved to a
            // picker, Cancel, Return to Results, or a preview navigation button.
            guard isQueryFocused else { return event }
            switch event.keyCode {
            case 36, 76:
                guard !isEvaluating, let item = selectedItem else { return event }
                activate(item)
                return nil
            case 125:
                guard !visibleItems.isEmpty else { return event }
                selectedIndex = min(visibleItems.count - 1, clampedSelectedIndex + 1)
                return nil
            case 126:
                guard !visibleItems.isEmpty else { return event }
                selectedIndex = max(0, clampedSelectedIndex - 1)
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    // MARK: - Highlighted Snippet Formatter (`【...】` -> Accented Bold Span)

    nonisolated static func formatPageBadge(_ pageIndex: Int?, isEPUB: Bool = false) -> String? {
        guard let pageIndex, pageIndex >= 0 else { return nil }
        // Importers already normalize legacy source encodings. A long PDF or
        // EPUB section index must never be reduced to the low eight bits.
        let (displayPage, overflow) = pageIndex.addingReportingOverflow(1)
        guard !overflow else { return nil }
        return isEPUB ? "第\(displayPage)章" : "P.\(displayPage)"
    }

    private nonisolated static func wrapKeyword(in text: String, query: String) -> String {
        let cleanText = ClozeMarkupProjection.strip(text)
        guard !query.isEmpty, let r = cleanText.range(of: query, options: .caseInsensitive) else {
            return String(cleanText.prefix(120))
        }
        let s = cleanText.index(r.lowerBound, offsetBy: -28, limitedBy: cleanText.startIndex) ?? cleanText.startIndex
        // A pasted paragraph can itself be the match. Bound it before copying,
        // rather than first constructing a full matched paragraph for the row.
        let matchEnd = cleanText.index(r.lowerBound, offsetBy: 160, limitedBy: r.upperBound) ?? r.upperBound
        let e = matchEnd == r.upperBound
            ? (cleanText.index(r.upperBound, offsetBy: 44, limitedBy: cleanText.endIndex) ?? cleanText.endIndex)
            : matchEnd
        let before = String(cleanText[s..<r.lowerBound])
        let match = String(cleanText[r.lowerBound..<matchEnd])
        let after = String(cleanText[matchEnd..<e])
        let leading = s == cleanText.startIndex ? "" : "…"
        let trailing = e == cleanText.endIndex ? "" : "…"
        return "\(leading)\(before)【\(match)】\(after)\(trailing)"
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// Extracts normalized search terms from a user query (splitting whitespace/punctuation
    /// and stripping FTS5 operators) for precise substring highlighting without whole-sentence CJK overflow.
    nonisolated static func highlightTerms(from query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let withoutLeadingHash = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let ftsOperators: Set<String> = ["and", "or", "not", "near"]
        var terms: [String] = []
        var current = ""

        func flush() {
            let cleaned = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            guard !cleaned.isEmpty else { return }
            if ftsOperators.contains(cleaned.lowercased()) { return }
            // Strip field prefix like "title:foo" -> "foo"
            if let colon = cleaned.firstIndex(of: ":"), colon < cleaned.index(before: cleaned.endIndex) {
                let value = String(cleaned[cleaned.index(after: colon)...])
                if !value.isEmpty { terms.append(value) }
                return
            }
            terms.append(cleaned)
        }

        for ch in withoutLeadingHash {
            if ch.isWhitespace || "\"'()*^".contains(ch) {
                flush()
            } else {
                current.append(ch)
            }
        }
        flush()

        var seen = Set<String>()
        return terms
            .filter { seen.insert($0.lowercased()).inserted }
            .sorted { $0.count > $1.count }
    }

    /// Removes raw FTS5 `【`/`】` markers and deduplicates repeated title/body or masked-cloze/original sentences.
    nonisolated static func deduplicatedSnippet(_ raw: String, title: String = "", query: String = "") -> String {
        let stripped = ClozeMarkupProjection.strip(raw)
            .replacingOccurrences(of: "【", with: "")
            .replacingOccurrences(of: "】", with: "")
        let rawLines = stripped
            .components(separatedBy: .newlines)
            .map {
                $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }

        var uniqueLines: [String] = []
        var seenLines = Set<String>()
        for line in rawLines {
            let key = line.lowercased()
            if seenLines.insert(key).inserted {
                uniqueLines.append(line)
            }
        }

        var joined = uniqueLines.joined(separator: " ")
        joined = joined
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return "" }

        // Deduplicate exact doubled string: "A A" or "A · A"
        let words = joined.split(separator: " ", omittingEmptySubsequences: true)
        if words.count >= 2 && words.count.isMultiple(of: 2) {
            let half = words.count / 2
            let firstHalf = words[0..<half].joined(separator: " ")
            let secondHalf = words[half..<words.count].joined(separator: " ")
            if firstHalf.caseInsensitiveCompare(secondHalf) == .orderedSame {
                joined = firstHalf
            }
        }

        // Split into sentence segments separated by Chinese/English sentence terminators.
        var segments: [String] = []
        var current = ""
        let terminators: Set<Character> = ["。", "！", "？", ";", "；"]
        for ch in joined {
            current.append(ch)
            if terminators.contains(ch) {
                let s = current.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { segments.append(s) }
                current = ""
            }
        }
        let trailing = current.trimmingCharacters(in: .whitespaces)
        if !trailing.isEmpty {
            segments.append(trailing)
        }

        if segments.count > 1 {
            // Helper: strip masked cloze placeholders `[...]` / `{{...}}` and punctuation/whitespace for fuzzy comparison.
            func clozeNormalizedSkeleton(_ s: String) -> String {
                let noBrackets = s
                    .replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\{\\{c\\d+::(.*?)(?:::(.*?))?\\}\\}", with: "$1", options: .regularExpression)
                    .replacingOccurrences(of: "(?:…|\\.\\.\\.)+$", with: "", options: .regularExpression)
                let filtered = noBrackets.unicodeScalars.filter { scalar in
                    CharacterSet.alphanumerics.contains(scalar)
                        || (0x4E00...0x9FFF).contains(scalar.value)
                        || (0x3400...0x4DBF).contains(scalar.value)
                }
                return String(String.UnicodeScalarView(filtered)).lowercased()
            }

            func bigrams(_ s: String) -> Set<String> {
                let chars = Array(s)
                guard chars.count >= 2 else { return chars.isEmpty ? [] : [s] }
                var set = Set<String>()
                set.reserveCapacity(chars.count - 1)
                for idx in 0..<(chars.count - 1) {
                    set.insert(String(chars[idx...idx + 1]))
                }
                return set
            }

            func commonPrefixLength(_ a: String, _ b: String) -> Int {
                var count = 0
                for (ca, cb) in zip(a, b) {
                    if ca == cb { count += 1 } else { break }
                }
                return count
            }

            func areDuplicateSegments(_ lhs: String, _ rhs: String) -> Bool {
                let a = clozeNormalizedSkeleton(lhs)
                let b = clozeNormalizedSkeleton(rhs)
                guard a.count >= 4, b.count >= 4 else {
                    return lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
                if a == b { return true }
                if a.contains(b) || b.contains(a) { return true }
                if commonPrefixLength(a, b) >= 10 { return true }
                let bgA = bigrams(a)
                let bgB = bigrams(b)
                let inter = bgA.intersection(bgB).count
                let minCount = max(1, min(bgA.count, bgB.count))
                return Double(inter) / Double(minCount) >= 0.55
            }

            let queryTerms = highlightTerms(from: query)
            func preferenceScore(_ seg: String) -> (Int, Int, Int, Int) {
                let lower = seg.lowercased()
                let hits = queryTerms.reduce(0) { $0 + (lower.contains($1.lowercased()) ? 1 : 0) }
                let hasBracketMask = seg.contains("[") && seg.contains("]") ? 0 : 1
                let notTruncated = (seg.hasSuffix("...") || seg.hasSuffix("…")) ? 0 : 1
                return (hits, hasBracketMask, notTruncated, seg.count)
            }

            var dedupedSegs: [String] = []
            for seg in segments {
                if let dupIdx = dedupedSegs.firstIndex(where: { areDuplicateSegments($0, seg) }) {
                    // Replace with the cleaner/more informative sentence (e.g. unmasked original matching query).
                    if preferenceScore(seg) > preferenceScore(dedupedSegs[dupIdx]) {
                        dedupedSegs[dupIdx] = seg
                    }
                } else {
                    dedupedSegs.append(seg)
                }
            }
            joined = dedupedSegs.joined(separator: " ")
        }

        // If title is duplicated verbatim at the start of snippet alongside body, remove the redundant prefix.
        let cleanTitle = ClozeMarkupProjection.strip(title)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty, cleanTitle.count >= 2 {
            let doubledTitle = "\(cleanTitle) \(cleanTitle)"
            if joined.lowercased().hasPrefix(doubledTitle.lowercased()) {
                joined = String(joined.dropFirst(cleanTitle.count + 1))
            }
        }

        return joined
    }

    /// Splits cleaned text into highlighted and non-highlighted segments using precise query-term matching.
    nonisolated static func highlightSegments(in raw: String, query: String) -> [(text: String, isHighlighted: Bool)] {
        let clean = ClozeMarkupProjection.strip(raw)
        let stripped = clean
            .replacingOccurrences(of: "【", with: "")
            .replacingOccurrences(of: "】", with: "")
        guard !stripped.isEmpty else { return [] }

        let terms = highlightTerms(from: query)
        if !terms.isEmpty {
            var matchedRanges: [Range<String.Index>] = []
            for term in terms {
                var searchStart = stripped.startIndex
                while searchStart < stripped.endIndex,
                      let range = stripped.range(of: term, options: .caseInsensitive, range: searchStart..<stripped.endIndex) {
                    matchedRanges.append(range)
                    searchStart = range.upperBound
                }
            }
            if matchedRanges.isEmpty {
                return [(stripped, false)]
            }
            matchedRanges.sort { lhs, rhs in
                if lhs.lowerBound != rhs.lowerBound { return lhs.lowerBound < rhs.lowerBound }
                return lhs.upperBound > rhs.upperBound
            }
            var merged: [Range<String.Index>] = []
            for range in matchedRanges {
                if let last = merged.last, range.lowerBound <= last.upperBound {
                    let upper = max(last.upperBound, range.upperBound)
                    merged[merged.count - 1] = last.lowerBound..<upper
                } else {
                    merged.append(range)
                }
            }

            var result: [(String, Bool)] = []
            var cursor = stripped.startIndex
            for range in merged {
                if cursor < range.lowerBound {
                    result.append((String(stripped[cursor..<range.lowerBound]), false))
                }
                result.append((String(stripped[range]), true))
                cursor = range.upperBound
            }
            if cursor < stripped.endIndex {
                result.append((String(stripped[cursor..<stripped.endIndex]), false))
            }
            return result
        }

        // Legacy fallback when no query is provided and explicit `【...】` markers exist.
        guard clean.contains("【") && clean.contains("】") else {
            return [(stripped, false)]
        }
        var result: [(String, Bool)] = []
        var remainder = clean[...]
        while let openIdx = remainder.firstIndex(of: "【") {
            let before = remainder[..<openIdx]
            if !before.isEmpty {
                result.append((String(before), false))
            }
            let afterOpen = remainder[remainder.index(after: openIdx)...]
            if let closeIdx = afterOpen.firstIndex(of: "】") {
                let match = afterOpen[..<closeIdx]
                if !match.isEmpty {
                    result.append((String(match), true))
                }
                remainder = afterOpen[afterOpen.index(after: closeIdx)...]
            } else {
                result.append((String(remainder[openIdx...]), false))
                remainder = remainder[remainder.endIndex...]
            }
        }
        if !remainder.isEmpty {
            result.append((String(remainder), false))
        }
        return result
    }

    static func highlightedText(from raw: String, query: String = "", palette: MarginThemePalette) -> Text {
        let segments = highlightSegments(in: raw, query: query)
        guard !segments.isEmpty else {
            return Text("").foregroundColor(palette.secondaryText.color)
        }
        var combined = Text("")
        for segment in segments {
            if segment.isHighlighted {
                combined = combined + Text(segment.text)
                    .fontWeight(.bold)
                    .foregroundColor(palette.accent.color)
            } else {
                combined = combined + Text(segment.text)
                    .foregroundColor(palette.secondaryText.color)
            }
        }
        return combined
    }
}

// MARK: - Shared flashcard navigation for search and research results

@MainActor
func mn4OpenFlashcardSearchResult(
    _ card: Flashcard,
    keyword: String,
    in store: MarginWorkspaceStore
) {
    guard let currentCard = store.database.getFlashcard(id: card.id),
          currentCard.studySetID == card.studySetID,
          let studySet = store.database.getStudySet(id: currentCard.studySetID),
          !studySet.isTrashed else {
        store.showToast("复习卡片或来源学习集已移除")
        return
    }

    struct ReviewSearchCommand: Encodable {
        let tab = "cram"
        let cardID: String
        let deckName: String
        let isBackRevealed = false
    }

    do {
        let command = ReviewSearchCommand(cardID: currentCard.id, deckName: currentCard.deckName)
        let data = try JSONEncoder().encode(command)
        guard let payload = String(data: data, encoding: .utf8) else { return }
        store.database.setSetting(payload, forKey: "review.ui.command")
        store.openReviewDeck(deckID: currentCard.studySetID)
        guard store.activeRoute == .reviewDeck(deckID: currentCard.studySetID) else {
            store.database.setSetting("", forKey: "review.ui.command")
            store.showToast("无法打开复习卡片组")
            return
        }
        // The existing review command bridge also handles a result in the
        // already mounted deck; no study layout or source attachment changes.
        store.contentMutationRevision &+= 1
    } catch {
        store.showToast("无法打开复习卡片：\(error.localizedDescription)")
    }
}

// Custom MN4 popover filter button (zero native NSPopUpButton).
@MainActor
private struct OmniSearchFilterMenu: View {
    let title: String
    let accessibilityTitle: String
    let palette: MarginThemePalette
    let maximumLabelWidth: CGFloat?
    let items: () -> [MN4PopoverMenuItem]

    init(
        title: String,
        accessibilityTitle: String,
        palette: MarginThemePalette,
        maximumLabelWidth: CGFloat? = nil,
        items: @escaping () -> [MN4PopoverMenuItem]
    ) {
        self.title = title
        self.accessibilityTitle = accessibilityTitle
        self.palette = palette
        self.maximumLabelWidth = maximumLabelWidth
        self.items = items
    }

    private var labelWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: MarginTokens.FontSize.caption)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let measuredWidth = textWidth + 9 + MarginTokens.Spacing.xxs + MarginTokens.Spacing.xxs * 2
        return min(measuredWidth, maximumLabelWidth ?? measuredWidth)
    }

    var body: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 168,
            items: items
        ) {
            HStack(spacing: MarginTokens.Spacing.xxs) {
                Text(title)
                    .font(MarginTokens.Typography.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                MarginMN4Icon(.chevronDown, size: 9, lineWidth: 1.50)
            }
            .foregroundStyle(palette.secondaryText.color)
            .frame(width: labelWidth, height: 26)
        }
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(title)
        .help(accessibilityTitle)
    }
}

private struct OmniSearchCategoryButton: View {
    let segment: OmniSearchPrimarySegment
    let isSelected: Bool
    let palette: MarginThemePalette
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(segment.displayTitle)
                .font(MarginTokens.Typography.toolbarItem(selected: isSelected))
                .foregroundStyle(isSelected ? palette.primaryText.color : palette.secondaryText.color)
                .lineLimit(1)
                .padding(.horizontal, MarginTokens.Spacing.xs)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                        .fill(isSelected ? palette.segmentedActiveThumb.color
                              : (isHovered ? palette.hoverFill.color : Color.clear))
                )
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
        .workspacePointingHand()
        .accessibilityValue(isSelected ? "已选择" : "")
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
}

private struct MN4OmniPreviewActionButton: View {
    let title: String
    let palette: MarginThemePalette
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                Spacer(minLength: 0)
                MarginMN4Icon(.excerptJumpSource, size: 15.5, lineWidth: 1.55)
                    .foregroundStyle(palette.accent.color)
                Text(title)
                    .font(MarginTokens.Typography.toolbarItem(selected: true))
                    .foregroundStyle(palette.primaryText.color)
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isHovered ? palette.selectionFill.color : palette.cardBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(
                        isHovered ? palette.accent.withOpacity(0.42).color : palette.cardBorder.color,
                        lineWidth: MarginTokens.Stroke.subtle
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
        .workspacePointingHand()
    }
}

// MARK: - Inset Pill Result Rows with Local Hover Feedback

private struct OmniSearchRowView: View {
    let item: OmniSearchItem
    let query: String
    let isSelected: Bool
    let palette: MarginThemePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    private var normalizedSnippet: String {
        GlobalOmniSearchOverlayView.deduplicatedSnippet(item.snippet, title: item.title, query: query)
    }

    var body: some View {
        HStack(alignment: .top, spacing: MarginTokens.Spacing.sm) {
            MarginMN4Icon(item.tab.mn4IconKind, size: 16, lineWidth: 1.50)
                .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text(item.title)
                        .font(MarginTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if let page = item.pageBadge {
                        Text(page)
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }

                let snippet = normalizedSnippet
                if !snippet.isEmpty {
                    GlobalOmniSearchOverlayView.highlightedText(from: snippet, query: query, palette: palette)
                        .font(MarginTokens.Typography.subbarTitle)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }

                if !item.breadcrumb.isEmpty {
                    Text(item.breadcrumb)
                        .font(MarginTokens.Typography.caption)
                        .foregroundStyle(palette.mutedText.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(
                    isSelected ? palette.sidebarSelectionPill.color
                        : (isHovered ? palette.hoverFill.color : Color.clear)
                )
        )
        .padding(.horizontal, MarginTokens.Spacing.xs)
        .padding(.vertical, 1.5)
        .overlay(alignment: .bottom) {
            if !isSelected {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.65).color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.leading, 44)
                    .padding(.trailing, MarginTokens.Spacing.sm)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
        .workspacePointingHand()
    }
}

private struct FlowTagsRow: View {
    let tags: [String]
    let palette: MarginThemePalette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                ForEach(tags, id: \.self) { tag in
                    let clean = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
                    Text("#\(clean)")
                        .font(MarginTokens.Typography.caption.weight(.medium))
                        .foregroundStyle(palette.accent.color)
                }
            }
        }
    }
}
