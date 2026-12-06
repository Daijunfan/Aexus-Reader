import SwiftUI
import AppKit
import PDFKit
import MarginCore
import XmindCore

// MARK: - MarginNote 4 Page Finder (`目录 / 缩略 / 书签 / 标注 / 卡片`)

/// A passive native measurement surface that follows the live drawer's bounds.
private struct ReaderDrawerNativeRegionMarker: NSViewRepresentable {
    let identifier: String

    func makeNSView(context: Context) -> NSView {
        let view = PassiveRegionView(frame: .zero)
        updateIdentifiers(on: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        updateIdentifiers(on: nsView)
    }

    private func updateIdentifiers(on view: NSView) {
        view.identifier = NSUserInterfaceItemIdentifier(identifier)
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityElement(false)
    }

    private final class PassiveRegionView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct FlattenedTOCRow: Identifiable {
    let item: TOCItem
    let depth: Int
    let hasChildren: Bool
    var id: String { item.id }
}

private struct ReaderAnnotationPageGroup: Identifiable {
    let pageIndex: Int
    let annotations: [PageAnnotation]
    var id: Int { pageIndex }
}

public struct ReaderSideDrawerView: View {
    private enum SourceTOCMemoryCache {
        private struct Entry {
            let items: [TOCItem]
            let revision: ReaderDocumentSourceRevision
            let estimatedCost: Int
        }

        private static let maximumEntryCount = 16
        private static let maximumEstimatedCost = 8 * 1_024 * 1_024
        private static let lock = NSLock()
        private static var entries: [String: Entry] = [:]
        private static var accessOrder: [String] = []
        private static var totalEstimatedCost = 0

        static func value(for key: String) -> (items: [TOCItem], revision: ReaderDocumentSourceRevision)? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[key] else { return nil }
            accessOrder.removeAll { $0 == key }
            accessOrder.append(key)
            return (items: entry.items, revision: entry.revision)
        }

        static func removeValue(for key: String) {
            lock.lock()
            defer { lock.unlock() }
            if let removed = entries.removeValue(forKey: key) {
                totalEstimatedCost -= removed.estimatedCost
            }
            accessOrder.removeAll { $0 == key }
        }

        static func store(
            _ items: [TOCItem],
            revision: ReaderDocumentSourceRevision,
            for key: String
        ) {
            let cost = estimatedCost(of: items)
            lock.lock()
            defer { lock.unlock() }
            if let previous = entries.removeValue(forKey: key) {
                totalEstimatedCost -= previous.estimatedCost
            }
            accessOrder.removeAll { $0 == key }
            // Oversized outlines stay in the active drawer without being retained globally.
            guard let cost else { return }
            entries[key] = Entry(items: items, revision: revision, estimatedCost: cost)
            accessOrder.append(key)
            totalEstimatedCost += cost
            while entries.count > maximumEntryCount || totalEstimatedCost > maximumEstimatedCost {
                guard let oldestKey = accessOrder.first else { break }
                accessOrder.removeFirst()
                if let evicted = entries.removeValue(forKey: oldestKey) {
                    totalEstimatedCost -= evicted.estimatedCost
                }
            }
        }

        private static func estimatedCost(of items: [TOCItem]) -> Int? {
            var pending = items
            var total = 0
            while let item = pending.popLast() {
                let itemCost = 128 + item.id.utf8.count + item.title.utf8.count
                guard itemCost <= maximumEstimatedCost - total else { return nil }
                total += itemCost
                pending.append(contentsOf: item.children)
            }
            return total
        }
    }

    private static var isHeadlessEnvironment: Bool {
        ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1"
            || NSApplication.shared.activationPolicy() == .prohibited
    }

    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var thumbCache = ReaderPageThumbnailCache.shared
    private let expandedOrganizer: Bool

    @State private var tocItems: [TOCItem]
    @State private var tocSourceKey: String?
    @State private var tocSourceItems: [TOCItem]
    @State private var tocSourceRevision: ReaderDocumentSourceRevision? = nil
    @State private var hasLoadedTOCSource: Bool = false
    @State private var tocLoadTask: Task<Void, Never>? = nil
    @State private var tocSourceProbeTask: Task<Void, Never>? = nil
    @State private var tocSourceProbeID: UUID? = nil
    @State private var isDrawerVisible = false
    @State private var isLoadingTOC: Bool = false
    @State private var collapsedTOCItemIDs: Set<String> = []
    @State private var tocChapterExcerptCounts: [String: Int] = [:]
    @State private var tocSearchText: String = ""
    @State private var customTOCTitle: String = ""
    @State private var showAddTOCBar: Bool = false
    @State private var editingTOCItemID: String? = nil
    @State private var isEditingTOC = false
    @State private var selectedTOCItemIDs: Set<String> = []
    @State private var showResetTOCConfirmation = false
    @State private var isResettingTOC = false
    @State private var tocResetTask: Task<Void, Never>? = nil

    @State private var onlyAnnotatedPages: Bool = false
    @State private var bookmarkNoteDraft: String = ""
    @State private var editingBookmarkPage: Int? = nil

    @State private var excerptFilterColor: Int? = nil
    @State private var excerptOnlyCloze: Bool = false
    @State private var excerptSearchText: String = ""
    @State private var hoveredRowID: String? = nil
    @State private var isOrganizePagesHovered: Bool = false
    @State private var thumbnailDocumentPath: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var drawerTabNamespace

    public init(store: MarginWorkspaceStore, expandedOrganizer: Bool = false) {
        self.store = store
        self.expandedOrganizer = expandedOrganizer
        _thumbnailDocumentPath = State(initialValue: store.activeDocument?.filePath)
        if let doc = store.activeDocument {
            let key = "\(doc.id)|\(doc.filePath)"
            let resolvedSource: (items: [TOCItem], revision: ReaderDocumentSourceRevision)?
            if let cached = SourceTOCMemoryCache.value(for: key) {
                resolvedSource = cached
            } else if Self.isHeadlessEnvironment {
                // Offscreen initialization already extracts synchronously. Capture the
                // revision before reading, never assign a new stamp to an old tree.
                let revision = ReaderDocumentSourceRevision.read(filePath: doc.filePath)
                let syncLoaded = DocumentTOCEngine.loadSourceTOC(
                    for: doc,
                    includeHeuristicFallback: true
                )
                SourceTOCMemoryCache.store(syncLoaded, revision: revision, for: key)
                resolvedSource = (items: syncLoaded, revision: revision)
            } else {
                resolvedSource = nil
            }

            if let source = resolvedSource {
                let merged = DocumentTOCEngine.resolveTOC(
                    sourceItems: source.items, for: doc, database: store.database
                )
                _tocSourceKey = State(initialValue: key)
                _tocSourceItems = State(initialValue: source.items)
                _tocSourceRevision = State(initialValue: source.revision)
                _hasLoadedTOCSource = State(initialValue: true)
                _tocItems = State(initialValue: merged)
            } else {
                _tocSourceKey = State(initialValue: nil)
                _tocSourceItems = State(initialValue: [])
                _tocItems = State(initialValue: DocumentTOCEngine.resolveTOC(
                    sourceItems: [], for: doc, database: store.database
                ))
            }
        } else {
            _tocSourceKey = State(initialValue: nil)
            _tocSourceItems = State(initialValue: [])
            _tocItems = State(initialValue: [])
        }
    }

    private var palette: MarginThemePalette { store.palette }

    private var drawerInputBackground: Color {
        palette.subtleSurface.color
    }

    public var body: some View {
        VStack(spacing: 0) {
            if expandedOrganizer, let doc = store.activeDocument, doc.format == .pdf {
                ReaderPDFPageOrganizer(store: store, document: doc, rows: organizerRows(for: doc), toc: tocItems)
            } else {
                HStack(spacing: 0) {
                    mn4FiveTabUnderlineHeader
                    if store.activeDocument?.format == .pdf {
                        Button {
                            store.isPDFPageOrganizerExpanded = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(isOrganizePagesHovered ? palette.primaryText.color : palette.secondaryText.color)
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                        .fill(isOrganizePagesHovered ? palette.hoverFill.color : Color.clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .onHover { isOrganizePagesHovered = $0 }
                        .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isOrganizePagesHovered)
                        .mn4ReaderPointingHand()
                        .help("展开页面查找器并多选重组")
                        .accessibilityLabel("展开页面查找器并多选重组")
                        .accessibilityIdentifier("reader.drawer.organizePages")
                        .padding(.trailing, 4)
                    }
                }

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)

                drawerBodyRouter
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: expandedOrganizer ? nil : MarginTokens.sideDrawerWidth)
        .background(palette.cardBackground.color)
        .background {
            ReaderDrawerNativeRegionMarker(
                identifier: "reader.drawer.\(store.activeDrawerTab.rawValue)"
            )
            .allowsHitTesting(false)
        }
        .onAppear {
            isDrawerVisible = true
            thumbnailDocumentPath = store.activeDocument?.filePath
            reloadTOC()
            updateTOCChapterExcerptCounts(excerpts: store.excerpts)
            scheduleTOCSourceRevisionCheck()
        }
        .onReceive(store.libraryMetadataUpdates) { _ in
            scheduleTOCSourceRevisionCheck()
        }
        .onChange(of: tocItems) { _, _ in
            // An external edit may move an unchecked item into a selected subtree.
            // Clear the selection so a later batch cannot affect an unchecked child.
            selectedTOCItemIDs = []
            if !collapsedTOCItemIDs.isEmpty {
                collapsedTOCItemIDs.formIntersection(
                    flattenedTOC(items: tocItems, filter: "", includeCollapsed: true).map(\.id)
                )
            }
            updateTOCChapterExcerptCounts(excerpts: store.excerpts)
        }
        .onReceive(store.$excerpts) { excerpts in
            updateTOCChapterExcerptCounts(excerpts: excerpts)
        }
        .onChange(of: store.activeDocument?.pageCount) { _, _ in
            updateTOCChapterExcerptCounts(excerpts: store.excerpts)
        }
        .onChange(of: store.activeDocument?.id) { _, _ in
            cancelTOCSourceRevisionCheck()
            tocResetTask?.cancel()
            tocResetTask = nil
            isResettingTOC = false
            showResetTOCConfirmation = false
            editingTOCItemID = nil
            isEditingTOC = false
            selectedTOCItemIDs = []
            editingBookmarkPage = nil
            bookmarkNoteDraft = ""
            customTOCTitle = ""
            tocSearchText = ""
            collapsedTOCItemIDs = []
            showAddTOCBar = false
            excerptSearchText = ""
            excerptFilterColor = nil
            excerptOnlyCloze = false
            onlyAnnotatedPages = false
            hoveredRowID = nil
            reloadTOC()
            scheduleTOCSourceRevisionCheck()
        }
        .onChange(of: store.activeDocument?.filePath) { oldPath, newPath in
            cancelTOCSourceRevisionCheck()
            tocResetTask?.cancel()
            tocResetTask = nil
            isResettingTOC = false
            showResetTOCConfirmation = false
            if let oldPath, oldPath != newPath {
                thumbCache.cancelRequests(for: oldPath)
            }
            thumbnailDocumentPath = newPath
            reloadTOC()
            scheduleTOCSourceRevisionCheck()
        }
        .onChange(of: store.contentMutationRevision) { _, _ in reloadTOC() }
        .onChange(of: store.activeDrawerTab) { _, newTab in
            if newTab == .toc { reloadTOC() }
        }
        .onDisappear {
            isDrawerVisible = false
            cancelTOCSourceRevisionCheck()
            if let outgoingPath = thumbnailDocumentPath {
                thumbCache.cancelRequests(for: outgoingPath)
            }
            thumbnailDocumentPath = nil
            tocResetTask?.cancel()
            tocResetTask = nil
            isResettingTOC = false
            if tocLoadTask != nil {
                tocLoadTask?.cancel()
                tocLoadTask = nil
                isLoadingTOC = false
            }
        }
    }

    // MARK: - Five-Tab Page Finder Header

    private static let annotationTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private var drawerTabs: [ReaderDrawerTab] { [.toc, .thumbnails, .bookmarks, .annotations, .excerpts] }

    private var mn4FiveTabUnderlineHeader: some View {
        HStack(spacing: 0) {
            ForEach(drawerTabs, id: \.self) { tab in
                drawerTabItem(tab)
                if tab != .excerpts {
                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(width: MarginTokens.Stroke.hairline, height: 12)
                }
            }
        }
        .padding(2)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                .fill(palette.segmentedTrack.color)
        )
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: MarginTokens.docTabBarHeight)
        .background(palette.toolbarBackground.color)
    }

    private func drawerTabItem(_ tab: ReaderDrawerTab) -> some View {
        let selected = store.activeDrawerTab == tab
        let icon: MarginMN4IconKind = switch tab {
        case .toc: .readerContents
        case .thumbnails: .gridView
        case .bookmarks: .bookmark
        case .annotations: .inkPen
        case .excerpts: .outlineHierarchy
        }
        return Button {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.snappySpring, reduceMotion: reduceMotion)) {
                store.activeDrawerTab = tab
            }
        } label: {
            MarginMN4Icon(icon, size: 17, lineWidth: 1.50)
            .foregroundStyle(selected ? palette.primaryText.color : palette.secondaryText.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                        .fill(palette.segmentedActiveThumb.color)
                        .mn4Shadow(MarginTokens.Elevation.subtleControl(isDark: palette.isDark))
                        .matchedGeometryEffect(id: "reader.drawer.activeTab", in: drawerTabNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .accessibilityLabel(drawerTabTitle(tab))
        .accessibilityValue(selected ? "已选中" : "")
        .accessibilityIdentifier("reader.drawer.tab.\(tab.rawValue)")
        .help(drawerTabTitle(tab))
    }

    private func drawerTabTitle(_ tab: ReaderDrawerTab) -> String {
        switch tab {
        case .toc: return "目录"
        case .thumbnails: return "缩略"
        case .bookmarks: return "书签"
        case .annotations: return "标注"
        case .excerpts: return "卡片"
        }
    }

    @ViewBuilder
    private var drawerBodyRouter: some View {
        if let doc = store.activeDocument {
            switch store.activeDrawerTab {
            case .toc:
                tocTabContent(for: doc)
            case .thumbnails:
                thumbnailsTabContent(for: doc)
            case .bookmarks:
                bookmarksTabContent(for: doc)
            case .annotations:
                annotationsTabContent(for: doc)
            case .excerpts:
                excerptsTabContent(for: doc)
            }
        } else {
            emptyDrawerState(icon: .libraryDocuments, message: "尚未打开文档")
        }
    }

    private func emptyDrawerState(icon: MarginMN4IconKind, message: String) -> some View {
        VStack(spacing: MarginTokens.Spacing.sm) {
            Spacer()
            MarginMN4Icon(icon, size: 24)
                .foregroundStyle(palette.mutedText.color)
            Text(message)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.mutedText.color)
            Spacer()
        }
    }

    // MARK: - Tab 1: 目录 (Collapsible Tree Indentation + Right-Aligned Page Numbers + Active Chapter Highlight)

    @ViewBuilder
    private func tocTabContent(for doc: MarginDocument) -> some View {
        let flatRows = flattenedTOC(items: tocItems, filter: tocSearchText)
        let indentableIDs = tocIndentableItemIDs(
            in: flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)
        )
        let activeTOCItemID = resolveActiveChapterID(
            in: tocItems,
            currentPage: store.activePageIndex,
            visibleItemIDs: Set(flatRows.map(\.id))
        )

        VStack(spacing: 0) {
            tocSearchAndAddHeader(for: doc)

            Rectangle()
                .fill(palette.divider.color.opacity(0.75))
                .frame(height: MarginTokens.Stroke.hairline)

            if flatRows.isEmpty {
                emptyTOCPlaceholder(for: doc)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(flatRows) { entry in
                                tocTreeRowView(
                                    entry: entry,
                                    isActiveChapter: entry.item.id == activeTOCItemID,
                                    excerptCount: tocChapterExcerptCounts[entry.item.id] ?? 0,
                                    canIndent: indentableIDs.contains(entry.id),
                                    doc: doc
                                )
                                .id(entry.item.id)
                            }
                        }
                        .padding(.vertical, MarginTokens.Spacing.xxs)
                    }
                    .onAppear {
                        if let activeTOCItemID { proxy.scrollTo(activeTOCItemID, anchor: .center) }
                    }
                    .onChange(of: activeTOCItemID) { _, newID in
                        if let newID {
                            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.segmentEase, reduceMotion: reduceMotion)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }

            tocFooterBar(count: flatRows.count, doc: doc)
        }
    }

    private func tocSearchAndAddHeader(for doc: MarginDocument) -> some View {
        VStack(spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.search, size: 12)
                        .foregroundStyle(palette.mutedText.color)
                    TextField(
                        "",
                        text: $tocSearchText,
                        prompt: Text("搜索章节标题").foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                    if !tocSearchText.isEmpty {
                        Button {
                            tocSearchText = ""
                        } label: {
                            MarginMN4Icon(.closeCross, size: 11)
                                .foregroundStyle(palette.mutedText.color)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(height: 25)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(drawerInputBackground)
                )

                if doc.format == .pdf {
                    Button {
                        withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                            editingTOCItemID = nil
                            isEditingTOC = false
                            selectedTOCItemIDs = []
                            customTOCTitle = ""
                            showAddTOCBar.toggle()
                        }
                    } label: {
                        MarginMN4Icon(showAddTOCBar ? .closeCross : .plus, size: 12)
                            .foregroundStyle(showAddTOCBar ? palette.secondaryText.color : palette.accent.color)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(drawerInputBackground)
                            )
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand(enabled: hasLoadedTOCSource && !isResettingTOC)
                    .disabled(!hasLoadedTOCSource || isResettingTOC)
                    .opacity((hasLoadedTOCSource && !isResettingTOC) ? 1.0 : 0.35)
                    .help(showAddTOCBar ? "关闭目录编辑" : "在当前页 (P.\(store.activePageIndex + 1)) 新增目录项")
                }
            }

            if showAddTOCBar {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    TextField(
                        "",
                        text: $customTOCTitle,
                        prompt: Text(editingTOCItemID == nil ? "输入 P.\(store.activePageIndex + 1) 章节标题…" : "输入新的章节标题…")
                            .foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 25)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(drawerInputBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .strokeBorder(palette.accent.color.opacity(0.65), lineWidth: MarginTokens.Stroke.hairline)
                        )
                        .onSubmit { submitCustomTOC(for: doc) }

                    Button {
                        submitCustomTOC(for: doc)
                    } label: {
                        Text(editingTOCItemID == nil ? "添加" : "保存")
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(palette.onAccentForeground.color)
                            .padding(.horizontal, MarginTokens.Spacing.md)
                            .frame(height: 25)
                            .background(
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                    .fill(palette.accent.color)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(customTOCTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .mn4ReaderPointingHand()
                }
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func emptyTOCPlaceholder(for doc: MarginDocument) -> some View {
        let hasSearch = !tocSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isLoading = isLoadingTOC || tocLoadTask != nil
        let message = hasSearch
            ? "未找到匹配章节"
            : (isLoading ? "正在读取目录…" : "未检测到内嵌目录")
        let actionTitle = hasSearch
            ? "清除搜索"
            : (doc.format == .pdf ? "智能提取文档章节" : "此格式的目录不可编辑")

        return VStack(spacing: MarginTokens.Spacing.md) {
            Spacer()
            MarginMN4Icon(.outlineHierarchy, size: 24)
                .foregroundStyle(palette.mutedText.color)
            Text(message)
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.secondaryText.color)
            if hasSearch || doc.format == .pdf {
                Button {
                    if hasSearch {
                        tocSearchText = ""
                    } else if doc.format == .pdf {
                        resetDocumentTOC(for: doc, includeHeuristicFallback: true)
                    }
                } label: {
                    Text(actionTitle)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 27)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!hasSearch && (isLoading || isResettingTOC))
                .mn4ReaderPointingHand(enabled: hasSearch || (!isLoading && !isResettingTOC))
            } else {
                Text(actionTitle)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
            }
            Spacer()
        }
        .padding(MarginTokens.Spacing.lg)
    }

    private func tocTreeRowView(
        entry: FlattenedTOCRow,
        isActiveChapter: Bool,
        excerptCount: Int,
        canIndent: Bool,
        doc: MarginDocument
    ) -> some View {
        let rowKey = "toc-\(entry.item.id)"
        let isHovered = hoveredRowID == rowKey
        let isCollapsed = collapsedTOCItemIDs.contains(entry.item.id)
        let rowHeight: CGFloat = excerptCount > 0 ? 42 : MarginTokens.Spacing.section + MarginTokens.Spacing.xxs

        return HStack(spacing: MarginTokens.Spacing.xxs) {
            if isEditingTOC {
                Button {
                    toggleTOCSelection(entry.item)
                } label: {
                    MarginMN4Icon(selectedTOCItemIDs.contains(entry.id) ? .selectionCircleOn : .selectionCircleOff, size: 17)
                        .foregroundStyle(selectedTOCItemIDs.contains(entry.id) ? palette.accent.color : palette.mutedText.color)
                        .frame(width: 23, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择 \(entry.item.title) 及子目录")
                .accessibilityValue(selectedTOCItemIDs.contains(entry.id) ? "已选择" : "未选择")
                .accessibilityIdentifier("reader.drawer.toc.select.\(entry.id)")
            }
            if entry.hasChildren && tocSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    if isCollapsed {
                        collapsedTOCItemIDs.remove(entry.item.id)
                    } else {
                        collapsedTOCItemIDs.insert(entry.item.id)
                    }
                } label: {
                    MarginMN4Icon(isCollapsed ? .chevronRight : .chevronDown, size: 10)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 13, height: MarginTokens.Spacing.section + MarginTokens.Spacing.xxs)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 13)
            }

            Button {
                if isEditingTOC {
                    toggleTOCSelection(entry.item)
                } else {
                    jumpToTOCItem(entry.item, in: doc)
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: MarginTokens.Spacing.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.item.title)
                            .font(MarginTokens.Typography.toolbarItem(selected: isActiveChapter))
                            .foregroundStyle(isActiveChapter ? palette.accent.color : palette.primaryText.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(entry.item.title)
                            .multilineTextAlignment(.leading)
                        if excerptCount > 0 {
                            Text("\(excerptCount) 张卡片")
                                .font(MarginTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    Text("\(entry.item.pageIndex + 1)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(isActiveChapter ? palette.accent.color : palette.mutedText.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .frame(minHeight: rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.item.title)，第 \(entry.item.pageIndex + 1) \(doc.format == .epub ? "章" : "页")")
            .accessibilityValue(excerptCount > 0 ? "\(excerptCount) 张卡片" : "")
            .accessibilityIdentifier("reader.drawer.toc.item.\(entry.item.id)")
        }
        .padding(.leading, CGFloat(6 + min(entry.depth, 12) * 13))
        .padding(.trailing, MarginTokens.Spacing.sm)
        .frame(minHeight: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(isActiveChapter ? palette.selectionFill.color : (isHovered ? palette.hoverFill.color : Color.clear))
        )
        .padding(.horizontal, MarginTokens.Spacing.xs)
        .padding(.vertical, 1)
        .overlay(alignment: .bottom) {
            if !isActiveChapter {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.55).color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
            }
        }
        .onHover { h in hoveredRowID = h ? rowKey : (hoveredRowID == rowKey ? nil : hoveredRowID) }
        .animation(MarginTokens.Motion.resolve(MarginTokens.Motion.microHover, reduceMotion: reduceMotion), value: isHovered)
        .mn4ReaderPointingHand()
        .modifier(VirtualPDFPageDrag(enabled: doc.format == .pdf, batch: {
            if isEditingTOC && selectedTOCItemIDs.contains(entry.id) {
                return selectedTOCRootRows(in: flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)).map { chapterPages($0, in: doc) }
            }
            return [chapterPages(entry, in: doc)]
        }))
        .contextMenu {
            Button("跳转到第 \(entry.item.pageIndex + 1) \(doc.format == .epub ? "章" : "页")") {
                jumpToTOCItem(entry.item, in: doc)
            }
            if doc.format == .pdf {
                Button("将本章加入重组清单") { presentReorganization(chapterPages(entry, in: doc)) }
                if let fold = doc.pdfReadingFolds?.first(where: { $0.chapterID == entry.item.id }) {
                    Button("取消本章折叠") { store.removePDFReadingFolds([fold.id], for: doc) }
                } else {
                    Button("折叠本章书页") { foldChapter(entry, in: doc) }
                }
            }
            if !store.isDocumentReaderVisible {
                Button("将此章节转为脑图卡片") {
                    guard store.activeStudySet != nil else { return }
                    let targetPage = max(0, min(max(1, doc.pageCount) - 1, entry.item.pageIndex))
                    MarginUndoManager.shared.recordSnapshot(in: store, actionName: "插入目录章节卡片")
                    guard var node = store.createNode(
                        title: entry.item.title,
                        bodyText: "目录章节 · P.\(targetPage + 1)",
                        parentID: store.focusedNodeID
                    ) else {
                        store.showToast("未能创建章节卡片")
                        return
                    }
                    node.documentID = doc.id
                    node.pageIndex = targetPage
                    store.updateNode(node)
                }
                .disabled(store.activeStudySet == nil)
            }
            if doc.format == .pdf {
                Divider()
                Button("重命名目录项") {
                    isEditingTOC = false
                    selectedTOCItemIDs = []
                    editingTOCItemID = entry.item.id
                    customTOCTitle = entry.item.title
                    showAddTOCBar = true
                }
                .disabled(!hasLoadedTOCSource || isResettingTOC)
                Button("增加缩进") {
                    _ = applyTOCEdit(.indent(itemID: entry.item.id), to: doc)
                }
                .disabled(!canIndent || !hasLoadedTOCSource || isResettingTOC)
                Button("减少缩进") {
                    _ = applyTOCEdit(.outdent(itemID: entry.item.id), to: doc)
                }
                .disabled(entry.depth == 0 || !hasLoadedTOCSource || isResettingTOC)
                Button("删除目录项及子目录", role: .destructive) {
                    _ = applyTOCEdit(.delete(itemID: entry.item.id), to: doc)
                }
                .disabled(!hasLoadedTOCSource || isResettingTOC)
            }
        }
    }

    private func tocFooterBar(count: Int, doc: MarginDocument) -> some View {
        let isStudyMode = !store.isDocumentReaderVisible
        return VStack(spacing: 0) {
            HStack(spacing: isStudyMode ? 4 : 6) {
                if doc.format == .pdf {
                    Button(isEditingTOC ? "完成" : "编辑") {
                        isEditingTOC.toggle()
                        selectedTOCItemIDs = []
                        showAddTOCBar = false
                        editingTOCItemID = nil
                        showResetTOCConfirmation = false
                    }
                    .buttonStyle(.plain)
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.accent.color)
                    .fixedSize()
                    .disabled(!hasLoadedTOCSource || isResettingTOC)
                    .accessibilityIdentifier("reader.drawer.toc.edit")
                    ReaderPDFFoldControls(store: store, document: doc)
                }
                Text(isStudyMode ? "\(count) 节" : "共 \(count) 节")
                    .font(MarginTokens.Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(palette.mutedText.color)
                    .lineLimit(1)
                    .fixedSize()

                Spacer(minLength: 2)

                if isResettingTOC {
                    ProgressView().controlSize(.small)
                } else {
                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: 186,
                        isDisabled: !hasLoadedTOCSource,
                        sections: { [
                            MN4PopoverMenuSection(id: "expand", items: [
                                MN4PopoverMenuItem(
                                    id: "expand-all",
                                    title: "展开全部章节",
                                    isDisabled: collapsedTOCItemIDs.isEmpty,
                                    action: { collapsedTOCItemIDs = [] }
                                ),
                                MN4PopoverMenuItem(
                                    id: "collapse-all",
                                    title: "收起全部章节",
                                    action: {
                                        collapsedTOCItemIDs = Set(
                                            flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)
                                                .filter(\.hasChildren).map(\.id)
                                        )
                                    }
                                )
                            ]),
                            MN4PopoverMenuSection(id: "reload", items: [
                                MN4PopoverMenuItem(
                                    id: "reload-toc",
                                    title: "重新读取文档目录",
                                    action: { reloadTOC(forceSourceReload: true, announceResult: true) }
                                )
                            ] + (doc.format == .pdf ? [
                                MN4PopoverMenuItem(
                                    id: "reset-toc",
                                    title: "还原原始目录…",
                                    isDestructive: true,
                                    action: { showResetTOCConfirmation = true }
                                )
                            ] : []))
                        ] }
                    ) {
                        HStack(spacing: 3) {
                            Text("目录")
                                .font(MarginTokens.Typography.subbarTitle)
                                .lineLimit(1)
                                .fixedSize()
                            MarginMN4Icon(.chevronDown, size: 9.5, lineWidth: 1.45)
                        }
                        .fixedSize()
                        .foregroundStyle(hasLoadedTOCSource ? palette.secondaryText.color : palette.mutedText.color)
                        .padding(.horizontal, isStudyMode ? 4 : 6)
                        .frame(height: 22)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("目录操作")
                    .accessibilityIdentifier("reader.drawer.toc.actions")
                }

                if isStudyMode {
                    Button {
                        _ = DocumentTOCEngine.importTOCToMindMap(items: tocItems, document: doc, store: store)
                    } label: {
                        HStack(spacing: 3) {
                            MarginMN4Icon(.mindMapTree, size: 11)
                            Text("入脑图")
                                .font(MarginTokens.Typography.subbarTitle)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .fixedSize()
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(palette.selectionFill.color.opacity(0.75))
                        )
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                    .help("目录生成脑图")
                    .accessibilityLabel("目录生成脑图")
                }
            }
            .padding(.horizontal, isStudyMode ? MarginTokens.Spacing.sm : MarginTokens.Spacing.md)
            .frame(height: MarginTokens.readerBottomRailHeight)
            .background(palette.toolbarBackground.color)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.65).color)
                    .frame(height: MarginTokens.Stroke.hairline)
            }

            if isEditingTOC {
                tocBatchEditingBar(for: doc)
            }

            if showResetTOCConfirmation {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    Text("还原原始目录？").font(MarginTokens.Typography.caption)
                    Spacer(minLength: 0)
                    Button("取消") { showResetTOCConfirmation = false }
                    Button("还原", role: .destructive) { resetDocumentTOC(for: doc) }
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .padding(.vertical, MarginTokens.Spacing.xs)
                .background(palette.subtleSurface.color)
            }
        }
    }

    private enum TOCBatchAction {
        case delete, indent, outdent
    }

    private func tocBatchEditingBar(for document: MarginDocument) -> some View {
        let allRows = flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)
        let selectedRoots = selectedTOCRootRows(in: allRows)
        let indentableIDs = tocIndentableItemIDs(in: allRows)
        let allSelected = !allRows.isEmpty && selectedTOCItemIDs.count == allRows.count
        return HStack(spacing: MarginTokens.Spacing.sm) {
            Button(allSelected ? "取消全选" : "全选") {
                selectedTOCItemIDs = allSelected ? [] : Set(allRows.map(\.id))
            }
            .accessibilityIdentifier("reader.drawer.toc.selectAll")
            Text("已选 \(selectedTOCItemIDs.count)")
                .foregroundStyle(palette.mutedText.color)
                .monospacedDigit()
            Spacer(minLength: 0)
            Button("缩进") {
                applySelectedTOCEdit(.indent, to: document)
            }
            .disabled(selectedRoots.isEmpty || selectedRoots.contains { !indentableIDs.contains($0.id) })
            .accessibilityLabel("增加所选目录缩进")
            .accessibilityIdentifier("reader.drawer.toc.indent")
            Button("反缩进") {
                applySelectedTOCEdit(.outdent, to: document)
            }
            .disabled(selectedRoots.isEmpty || selectedRoots.contains { $0.depth == 0 })
            .accessibilityLabel("减少所选目录缩进")
            .accessibilityIdentifier("reader.drawer.toc.outdent")
            Button(role: .destructive) {
                applySelectedTOCEdit(.delete, to: document)
            } label: {
                MarginMN4Icon(.libraryTrash, size: 13)
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .disabled(selectedRoots.isEmpty)
            .accessibilityLabel("删除所选目录及子目录")
            .accessibilityIdentifier("reader.drawer.toc.delete")
        }
        .buttonStyle(.plain)
        .font(MarginTokens.Typography.caption)
        .foregroundStyle(palette.accent.color)
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .frame(height: 32)
        .background(palette.subtleSurface.color)
        .disabled(!hasLoadedTOCSource || isResettingTOC)
    }

    private func toggleTOCSelection(_ item: TOCItem) {
        let subtreeIDs = Set(flattenedTOC(items: [item], filter: "", includeCollapsed: true).map(\.id))
        if selectedTOCItemIDs.contains(item.id) {
            selectedTOCItemIDs.subtract(subtreeIDs)
            // Deselecting a child must not leave its ancestor selected: a later
            // delete of that ancestor would otherwise still remove the excluded child.
            var ancestors: [FlattenedTOCRow] = []
            for row in flattenedTOC(items: tocItems, filter: "", includeCollapsed: true) {
                while let last = ancestors.last, last.depth >= row.depth { ancestors.removeLast() }
                if row.id == item.id {
                    selectedTOCItemIDs.subtract(ancestors.map(\.id))
                    break
                }
                ancestors.append(row)
            }
        } else {
            selectedTOCItemIDs.formUnion(subtreeIDs)
        }
    }

    private func tocIndentableItemIDs(in rows: [FlattenedTOCRow]) -> Set<String> {
        var precedingSiblings: [String] = []
        var result: Set<String> = []
        for row in rows {
            if row.depth < precedingSiblings.count {
                result.insert(row.id)
                precedingSiblings.removeSubrange(row.depth...)
            }
            precedingSiblings.append(row.id)
        }
        return result
    }

    private func selectedTOCRootRows(in rows: [FlattenedTOCRow]) -> [FlattenedTOCRow] {
        var roots: [FlattenedTOCRow] = []
        var selectedAncestorDepth: Int?
        for row in rows {
            if let depth = selectedAncestorDepth {
                if row.depth > depth { continue }
                selectedAncestorDepth = nil
            }
            if selectedTOCItemIDs.contains(row.id) {
                roots.append(row)
                selectedAncestorDepth = row.depth
            }
        }
        return roots
    }

    private func applySelectedTOCEdit(_ action: TOCBatchAction, to document: MarginDocument) {
        guard document.format == .pdf, hasLoadedTOCSource, !isResettingTOC,
              let current = store.activeDocument, current.id == document.id,
              current.filePath == document.filePath, !current.isTrashed else { return }
        let rows = flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)
        let roots = selectedTOCRootRows(in: rows)
        guard !roots.isEmpty else { return }
        let edits: [DocumentTOCEdit]
        switch action {
        case .delete:
            edits = roots.map { .delete(itemID: $0.id) }
        case .indent:
            // Moving earlier siblings first keeps the selected siblings together.
            edits = roots.map { .indent(itemID: $0.id) }
        case .outdent:
            // Each item is inserted immediately after its parent; reverse application
            // therefore preserves the original visual order.
            edits = roots.reversed().map { .outdent(itemID: $0.id) }
        }
        do {
            tocItems = try DocumentTOCEngine.applyTOCEdits(
                edits, to: current, sourceItems: tocSourceItems, store: store
            )
            selectedTOCItemIDs = []
        } catch {
            let committed = (error as? DocumentTOCEditError)?.persistenceSucceeded == true
            if committed {
                tocItems = DocumentTOCEngine.resolveTOC(
                    sourceItems: tocSourceItems, for: current, database: store.database
                )
                selectedTOCItemIDs = []
            }
            store.showToast(committed ? error.localizedDescription : "目录批量修改失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Tab 2: 缩略图 (Clean MN4 2-Column Paper Grid, Zero Segmented Picker Chrome)

    @ViewBuilder
    private func thumbnailsTabContent(for doc: MarginDocument) -> some View {
        let pageCount = max(0, doc.pageCount)
        let bookmarkSet = Set(doc.bookmarks.filter { (0..<pageCount).contains($0) })
        let excerptCounts = pageExcerptCounts(for: doc.id)
        let inkCounts = pageInkCounts(for: doc.id)
        let annotatedSet = Set(bookmarkSet.union(excerptCounts.keys).union(inkCounts.keys)
            .filter { (0..<pageCount).contains($0) })
        let pages = onlyAnnotatedPages ? annotatedSet.sorted() : Array(0..<pageCount)

        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xxs) {
                mn4MiniFilterTab(
                    title: "全部 (\(doc.pageCount))",
                    selected: !onlyAnnotatedPages
                ) {
                    onlyAnnotatedPages = false
                }
                mn4MiniFilterTab(
                    title: "已批注 (\(annotatedSet.count))",
                    selected: onlyAnnotatedPages
                ) {
                    onlyAnnotatedPages = true
                }
                if doc.format == .pdf {
                    Button {
                        if doc.virtualPDF == nil {
                            presentReorganization(VirtualPDFSelection(documentID: doc.id, firstPage: store.activePageIndex))
                        } else {
                            store.virtualPDFEditorRequest = .init(mode: .edit(doc.id))
                        }
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent.color)
                    .help("重组书页")
                    .accessibilityLabel("重组书页")
                    .accessibilityIdentifier("reader.drawer.reorganize")
                }
            }
            .padding(MarginTokens.Spacing.xs)

            Rectangle()
                .fill(palette.divider.color.opacity(0.75))
                .frame(height: MarginTokens.Stroke.hairline)

            if pages.isEmpty {
                emptyDrawerState(icon: .highlighter, message: "暂无含摘录或批注的页面")
            } else {
                let _ = thumbCache.revision
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: MarginTokens.Spacing.sm), GridItem(.flexible(), spacing: MarginTokens.Spacing.sm)],
                            spacing: 10
                        ) {
                            ForEach(pages, id: \.self) { pageIdx in
                                thumbnailCell(
                                    pageIdx: pageIdx,
                                    doc: doc,
                                    isBookmarked: bookmarkSet.contains(pageIdx),
                                    excerptCount: excerptCounts[pageIdx] ?? 0,
                                    inkCount: inkCounts[pageIdx] ?? 0
                                )
                                .id(pageIdx)
                                .contextMenu {
                                    Button("跳转到第 \(pageIdx + 1) \(doc.format == .epub ? "章" : "页")") {
                                        jumpToPage(pageIdx, in: doc)
                                    }
                                    Button(bookmarkSet.contains(pageIdx) ? "取消书签" : "添加书签") {
                                        toggleDrawerBookmark(documentID: doc.id, pageIndex: pageIdx)
                                    }
                                    virtualPageMenu(in: doc, pageIndex: pageIdx)
                                }
                            }
                        }
                        .padding(MarginTokens.Spacing.sm)
                    }
                    .onAppear {
                        let initialWindow = Array(pages.prefix(8))
                        thumbCache.prefetch(
                            filePath: doc.filePath,
                            pageIndices: initialWindow,
                            theme: store.theme,
                            preserveImageColors: store.darkModePreserveImageColors
                        )
                        proxy.scrollTo(store.activePageIndex, anchor: .center)
                    }
                    .onChange(of: store.activePageIndex) { _, newPage in
                        withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.segmentEase, reduceMotion: reduceMotion)) {
                            proxy.scrollTo(newPage, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func mn4MiniFilterTab(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(MarginTokens.Typography.toolbarItem(selected: selected))
                .foregroundStyle(selected ? palette.accent.color : palette.secondaryText.color)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                        .fill(selected ? palette.selectionFill.color : drawerInputBackground)
                )
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
    }

    private func thumbnailCell(
        pageIdx: Int,
        doc: MarginDocument,
        isBookmarked: Bool,
        excerptCount: Int,
        inkCount: Int
    ) -> some View {
        let isCurrent = pageIdx == store.activePageIndex
        let paperBg = PDFThemeFilterPipeline.paperBackgroundRGBA(for: store.theme).color
        let thumbnail: NSImage? = Self.isHeadlessEnvironment
            ? thumbCache.thumbnailSynchronousIfNeeded(
                for: doc.filePath,
                pageIndex: pageIdx,
                theme: store.theme,
                preserveImageColors: store.darkModePreserveImageColors
            )
            : thumbCache.thumbnail(
                for: doc.filePath,
                pageIndex: pageIdx,
                theme: store.theme,
                preserveImageColors: store.darkModePreserveImageColors
            )
        let paperAspectRatio: CGFloat = {
            guard let thumbnail, thumbnail.size.width > 0, thumbnail.size.height > 0 else { return 0.735 }
            return thumbnail.size.width / thumbnail.size.height
        }()

        return Button {
            jumpToPage(pageIdx, in: doc)
        } label: {
            Rectangle()
                .fill(paperBg)
                .aspectRatio(paperAspectRatio, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Text("\(pageIdx + 1)")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }
                .overlay(
                    Rectangle()
                        .strokeBorder(
                            isCurrent ? palette.accent.color : palette.cardBorder.color,
                            lineWidth: isCurrent ? MarginTokens.Stroke.selection : MarginTokens.Stroke.hairline
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if excerptCount > 0 {
                        Text("\(excerptCount) 张卡片")
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.darkFloatingHUDText.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.darkFloatingHUD.color))
                            .padding(3)
                    } else if inkCount > 0 {
                        MarginMN4Icon(.inkPen, size: 11)
                            .foregroundStyle(palette.darkFloatingHUDText.color)
                            .padding(4)
                            .background(Capsule().fill(palette.darkFloatingHUD.color))
                            .padding(3)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isBookmarked {
                        MarginMN4Icon(.bookmarkFilled, size: 12)
                            .foregroundStyle(palette.statusDanger.color)
                            .padding(3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text("\(pageIdx + 1)")
                        .font(MarginTokens.Typography.microNumeric)
                        .foregroundStyle(isCurrent ? palette.accent.color : palette.secondaryText.color)
                        .frame(minWidth: 23, minHeight: 23)
                        .background(Circle().fill(palette.cardBackground.opacity(0.94)))
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isCurrent ? palette.accent.color : palette.mutedText.color,
                                    lineWidth: MarginTokens.Stroke.subtle
                                )
                        )
                        .offset(x: -5, y: 8)
                }
                .padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .mn4ReaderPointingHand()
        .accessibilityLabel("第 \(pageIdx + 1) \(doc.format == .epub ? "章" : "页")")
        .help("第 \(pageIdx + 1) \(doc.format == .epub ? "章" : "页") · \(excerptCount) 张卡片")
        .background {
            ReaderDrawerNativeRegionMarker(
                identifier: "reader.thumbnail.\(thumbnail == nil ? "pending" : "ready").\(doc.id).\(pageIdx)"
            )
            .allowsHitTesting(false)
        }
        .modifier(VirtualPDFPageDrag(enabled: doc.format == .pdf) {
            VirtualPDFSelection(documentID: doc.id, firstPage: pageIdx)
        })
    }

    // MARK: - Tab 3: Bookmarked Page Grid & Inline Note Editor

    private func toggleDrawerBookmark(documentID: String, pageIndex: Int) {
        guard let current = store.activeDocument, current.id == documentID,
              !current.isTrashed, (0..<max(0, current.pageCount)).contains(pageIndex),
              let previous = store.database.getDocument(id: documentID) else { return }
        let wasBookmarked = previous.bookmarks.contains(pageIndex)
        store.toggleBookmark(documentID: documentID, pageIndex: pageIndex)
        guard let updated = store.database.getDocument(id: documentID) else { return }
        // The store merges pending scroll progress; a raw database model could
        // otherwise rewind the active document while a bookmark is toggled.
        if store.isDocumentReaderVisible { store.reloadActiveDocumentContents() }
        guard updated.bookmarks.contains(pageIndex) != wasBookmarked else {
            store.showToast("书签未保存，请重试")
            return
        }
        if !updated.bookmarks.contains(pageIndex), editingBookmarkPage == pageIndex {
            editingBookmarkPage = nil
            bookmarkNoteDraft = ""
        }
    }

    @ViewBuilder
    private func bookmarksTabContent(for doc: MarginDocument) -> some View {
        let pageCount = max(0, doc.pageCount)
        let bookmarks = Array(Set(doc.bookmarks.filter { (0..<pageCount).contains($0) })).sorted()
        let isCurBookmarked = bookmarks.contains(store.activePageIndex)
        let excerptCounts = pageExcerptCounts(for: doc.id)
        let inkCounts = pageInkCounts(for: doc.id)

        VStack(spacing: 0) {
            HStack {
                Text("当前第 \(store.activePageIndex + 1) \(doc.format == .epub ? "章" : "页")")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
                Spacer()
                Button {
                    toggleDrawerBookmark(documentID: doc.id, pageIndex: store.activePageIndex)
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xxs) {
                        MarginMN4Icon(isCurBookmarked ? .bookmarkFilled : .bookmark, size: 14)
                        Text(isCurBookmarked ? "取消书签" : "添加书签")
                            .font(MarginTokens.Typography.subbarTitle)
                    }
                    .foregroundStyle(isCurBookmarked ? palette.secondaryText.color : palette.accent.color)
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isCurBookmarked ? drawerInputBackground : palette.selectionFill.color)
                    )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 36)

            Rectangle()
                .fill(palette.divider.color.opacity(0.75))
                .frame(height: MarginTokens.Stroke.hairline)

            if bookmarks.isEmpty {
                emptyDrawerState(icon: .bookmark, message: "尚未添加书签")
            } else {
                let _ = thumbCache.revision
                ScrollView {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: MarginTokens.Spacing.sm),
                            GridItem(.flexible(), spacing: MarginTokens.Spacing.sm)
                        ],
                        alignment: .center,
                        spacing: 12
                    ) {
                        ForEach(bookmarks, id: \.self) { pageIdx in
                            thumbnailCell(
                                pageIdx: pageIdx,
                                doc: doc,
                                isBookmarked: true,
                                excerptCount: excerptCounts[pageIdx] ?? 0,
                                inkCount: inkCounts[pageIdx] ?? 0
                            )
                            .contextMenu {
                                Button("跳转到第 \(pageIdx + 1) \(doc.format == .epub ? "章" : "页")") {
                                    jumpToPage(pageIdx, in: doc)
                                }
                                Button("编辑书签备注") {
                                    editingBookmarkPage = pageIdx
                                    let noteKey = DocumentTOCEngine.bookmarkNoteKey(documentID: doc.id, pageIndex: pageIdx)
                                    bookmarkNoteDraft = store.database.getSetting(forKey: noteKey) ?? ""
                                }
                                Button("移除书签", role: .destructive) {
                                    toggleDrawerBookmark(documentID: doc.id, pageIndex: pageIdx)
                                }
                                virtualPageMenu(in: doc, pageIndex: pageIdx)
                            }
                        }
                    }
                    .padding(MarginTokens.Spacing.sm)
                }

                if let editingBookmarkPage, bookmarks.contains(editingBookmarkPage) {
                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(height: MarginTokens.Stroke.hairline)
                    bookmarkRow(pageIdx: editingBookmarkPage, doc: doc)
                }
            }
        }
    }

    private func bookmarkRow(pageIdx: Int, doc: MarginDocument) -> some View {
        let noteKey = DocumentTOCEngine.bookmarkNoteKey(documentID: doc.id, pageIndex: pageIdx)
        let customLabel = store.database.getSetting(forKey: noteKey) ?? ""
        let pageTexts = store.database.getDocumentPageText(documentID: doc.id, pageIndex: pageIdx)
        let pageText = pageTexts.map { $0.rawText.isEmpty ? $0.ocrText : $0.rawText } ?? ""
        let snippet = pageText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isCurrent = store.activePageIndex == pageIdx

        return VStack(alignment: .leading, spacing: MarginTokens.Spacing.xxs) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                Button {
                    jumpToPage(pageIdx, in: doc)
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.bookmarkFilled, size: 12)
                            .foregroundStyle(palette.statusDanger.color)
                        Text(customLabel.isEmpty ? "书签 · 第 \(pageIdx + 1) \(doc.format == .epub ? "章" : "页")" : customLabel)
                            .font(MarginTokens.Typography.toolbarItem(selected: isCurrent))
                            .foregroundStyle(isCurrent ? palette.accent.color : palette.primaryText.color)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(pageIdx + 1)")
                            .font(MarginTokens.Typography.microNumeric)
                            .foregroundStyle(palette.mutedText.color)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    editingBookmarkPage = (editingBookmarkPage == pageIdx) ? nil : pageIdx
                    bookmarkNoteDraft = customLabel
                } label: {
                    MarginMN4Icon(.renamePencil, size: 12)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)

                Button {
                    toggleDrawerBookmark(documentID: doc.id, pageIndex: pageIdx)
                } label: {
                    MarginMN4Icon(.closeCross, size: 12)
                        .foregroundStyle(palette.mutedText.color)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
            }

            if !snippet.isEmpty {
                Text(String(snippet.prefix(84)))
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(2)
                    .padding(.leading, MarginTokens.Spacing.xl)
            }

            if editingBookmarkPage == pageIdx {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    TextField(
                        "",
                        text: $bookmarkNoteDraft,
                        prompt: Text("输入书签备注…").foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, MarginTokens.Spacing.sm)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(drawerInputBackground)
                        )
                        .onSubmit { saveBookmarkNote(pageIndex: pageIdx, in: doc) }

                    Button("确定") {
                        saveBookmarkNote(pageIndex: pageIdx, in: doc)
                    }
                    .buttonStyle(.plain)
                    .font(MarginTokens.Typography.sectionHeader)
                    .foregroundStyle(palette.accent.color)
                }
                .padding(.leading, MarginTokens.Spacing.xl)
                .padding(.top, MarginTokens.Spacing.xxs / 2)
            }
        }
        .padding(.horizontal, MarginTokens.Spacing.md)
        .padding(.vertical, MarginTokens.Spacing.sm)
        .background(isCurrent ? palette.selectionFill.color.opacity(0.45) : Color.clear)
    }

    private func saveBookmarkNote(pageIndex: Int, in document: MarginDocument) {
        guard let current = store.activeDocument, current.id == document.id,
              current.filePath == document.filePath, !current.isTrashed,
              current.bookmarks.contains(pageIndex),
              (0..<max(0, current.pageCount)).contains(pageIndex) else { return }
        let key = DocumentTOCEngine.bookmarkNoteKey(documentID: current.id, pageIndex: pageIndex)
        let draft = bookmarkNoteDraft
        store.database.setSetting(draft, forKey: key)
        guard store.database.getSetting(forKey: key) == draft else {
            store.showToast("书签备注未保存，请重试")
            return
        }
        editingBookmarkPage = nil
        bookmarkNoteDraft = ""
    }

    // MARK: - Tab 4: Excerpt Rows (Official Flat List, Hairlines & Trailing Color Index)

    @ViewBuilder
    private func excerptsTabContent(for doc: MarginDocument) -> some View {
        let filteredExcerpts = filterDocumentExcerpts(for: doc)

        VStack(spacing: 0) {
            excerptFilterHeader

            Rectangle()
                .fill(palette.divider.color.opacity(0.75))
                .frame(height: MarginTokens.Stroke.hairline)

            if filteredExcerpts.isEmpty {
                emptyDrawerState(icon: .excerptCreateCard, message: "暂无匹配摘录")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredExcerpts) { ex in
                            excerptCardRow(ex)
                        }
                    }
                    .padding(.vertical, MarginTokens.Spacing.xxs)
                }
            }
        }
    }

    private var excerptFilterHeader: some View {
        VStack(spacing: MarginTokens.Spacing.xs) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                HStack(spacing: MarginTokens.Spacing.xs) {
                    MarginMN4Icon(.search, size: 13, lineWidth: 1.45)
                        .foregroundStyle(palette.mutedText.color)
                    TextField(
                        "",
                        text: $excerptSearchText,
                        prompt: Text("搜索当前文档摘录").foregroundStyle(palette.mutedText.color)
                    )
                        .textFieldStyle(.plain)
                        .font(MarginTokens.Typography.subbarTitle)
                        .foregroundStyle(palette.primaryText.color)
                }
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(drawerInputBackground)
                )

                Button {
                    excerptOnlyCloze.toggle()
                } label: {
                    MarginMN4Icon(.excerptClozeBracket, size: 14, lineWidth: 1.5)
                        .foregroundStyle(excerptOnlyCloze ? palette.accent.color : palette.secondaryText.color)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(excerptOnlyCloze ? palette.selectionFill.color : drawerInputBackground)
                        )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .help("仅看含重点挖空 {{c1::…}} 的摘录")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        excerptFilterColor = nil
                    } label: {
                        Text("全部")
                            .font(MarginTokens.Typography.toolbarItem(selected: excerptFilterColor == nil))
                            .foregroundStyle(excerptFilterColor == nil ? palette.accent.color : palette.secondaryText.color)
                            .padding(.horizontal, MarginTokens.Spacing.xs)
                            .frame(height: 20)
                            .background(
                                Capsule().fill(excerptFilterColor == nil ? palette.selectionFill.color : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()

                    ForEach(MarginTokens.highlightPalette) { swatch in
                        Button {
                            excerptFilterColor = (excerptFilterColor == swatch.index) ? nil : swatch.index
                        } label: {
                            MarginMN4SwatchDot(
                                colorIndex: swatch.index,
                                size: 13.5,
                                isSelected: excerptFilterColor == swatch.index,
                                onDarkSurface: palette.isDark
                            )
                        }
                        .buttonStyle(.plain)
                        .mn4ReaderPointingHand()
                        .help(swatch.name)
                    }
                }
                .padding(.vertical, 2)
                .padding(.trailing, 18)
            }
            .mask(
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 18)
                }
            )
        }
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, MarginTokens.Spacing.sm)
    }

    private func excerptCardRow(_ ex: Excerpt) -> some View {
        let swatch = MarginTokens.swatch(ex.colorIndex)
        let rowKey = "ex-\(ex.id)"
        let isHovered = hoveredRowID == rowKey

        return ZStack(alignment: .bottomTrailing) {
            Button {
                store.jumpToPDFSource(ofExcerpt: ex)
            } label: {
                HStack(alignment: .top, spacing: 0) {
                    Circle()
                        .fill(palette.secondaryText.color)
                        .frame(width: 4.5, height: 4.5)
                        .frame(width: 12)
                        .padding(.leading, MarginTokens.Spacing.xs)
                        .padding(.top, 12)

                    VStack(alignment: .leading, spacing: MarginTokens.Spacing.xs) {
                        if let imgPath = ex.imagePath {
                            ZStack {
                                if let nsImg = thumbCache.thumbnail(
                                    for: imgPath,
                                    pageIndex: 0,
                                    theme: .lightWhite,
                                    preserveImageColors: true
                                ) {
                                    Image(nsImage: nsImg)
                                        .resizable()
                                        .scaledToFit()
                                } else {
                                    Rectangle()
                                        .fill(palette.subtleSurface.color)
                                    MarginMN4Icon(.imagePhoto, size: 22)
                                        .foregroundStyle(palette.mutedText.color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 96)
                            .clipShape(Rectangle())
                        }

                        Self.projectedExcerptText(
                            ex.effectiveClozeMarkup,
                            recallMasked: store.recallMaskEnabled,
                            accent: swatch.cardHeader.color,
                            isDark: palette.isDark
                        )
                        .font(MarginTokens.Typography.outlineBody)
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                        if let comment = ex.commentText,
                           !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let cleanComment = store.recallMaskEnabled
                                ? ClozeMarkupProjection.masked(comment)
                                : ClozeMarkupProjection.strip(comment)
                            HStack(alignment: .top, spacing: MarginTokens.Spacing.xs) {
                                MarginMN4Icon(.excerptCommentBubble, size: 12)
                                    .accessibilityHidden(true)
                                Text(cleanComment)
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                            }
                            .font(MarginTokens.Typography.caption)
                            .foregroundStyle(palette.secondaryText.color)
                            .help(cleanComment)
                            .accessibilityLabel("备注：\(cleanComment)")
                        }

                        HStack(spacing: MarginTokens.Spacing.xs) {
                            Text("P.\(ex.pageIndex + 1)")
                                .font(MarginTokens.Typography.microNumeric)
                                .foregroundStyle(palette.mutedText.color)

                            if ex.kind == .ocrText {
                                Text("OCR")
                                    .font(MarginTokens.Typography.caption)
                                    .foregroundStyle(palette.secondaryText.color)
                            }

                            Spacer()
                            if ex.linkedNodeID != nil {
                                Color.clear.frame(width: 20, height: 20)
                            }
                        }
                    }
                    .padding(.horizontal, MarginTokens.Spacing.sm)
                    .padding(.trailing, MarginTokens.Spacing.xs)
                    .padding(.vertical, MarginTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Sibling controls keep a mind-map click from also triggering the
            // row's source-navigation action.
            if !store.isDocumentReaderVisible, let nodeID = ex.linkedNodeID {
                Button {
                    store.jumpToMindMapNode(nodeID)
                } label: {
                    MarginMN4Icon(.mindMapTree, size: 13.5, lineWidth: 1.45)
                        .foregroundStyle(palette.accent.color)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("定位到关联脑图卡片")
                .accessibilityLabel("定位到关联脑图卡片")
                .padding(.trailing, MarginTokens.Spacing.sm + MarginTokens.Spacing.xs)
                .padding(.bottom, MarginTokens.Spacing.sm)
            }
        }
        .background(isHovered ? palette.hoverFill.color : palette.cardBackground.color)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(swatch.cardHeader.color)
                .frame(width: 3)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { h in hoveredRowID = h ? rowKey : (hoveredRowID == rowKey ? nil : hoveredRowID) }
        .mn4ReaderPointingHand()
        .modifier(VirtualPDFPageDrag(enabled: store.activeDocument?.format == .pdf, batch: {
            guard let doc = store.activeDocument else { return [] }
            return ReaderPDFPageSelections.payload([.init(id: ex.id, title: ClozeMarkupProjection.strip(ex.text), page: ex.pageIndex,
                                                           rects: ex.rects, excerptIDs: [ex.id])], document: doc)
        }))
        .contextMenu {
            Button("跳转到原文位置 (P.\(ex.pageIndex + 1))") {
                store.jumpToPDFSource(ofExcerpt: ex)
            }
            if let doc = store.activeDocument, doc.format == .pdf {
                Button("将摘录原页加入重组清单") {
                    let row = ReaderPDFPageChoice(id: ex.id, title: ClozeMarkupProjection.strip(ex.text), page: ex.pageIndex, rects: ex.rects, excerptIDs: [ex.id])
                    if let choice = ReaderPDFPageSelections.payload([row], document: doc).first { presentReorganization(choice) }
                }
                Button("多选书页项目…") { store.isPDFPageOrganizerExpanded = true }
            }
            if !store.isDocumentReaderVisible, let nid = ex.linkedNodeID {
                Button("定位关联脑图卡片") {
                    store.jumpToMindMapNode(nid)
                }
            }
            Button("设为重点填空 {{c1::…}}") {
                MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为重点挖空")
                _ = try? ClozeMarkupEngine.applyCloze(excerptID: ex.id, database: store.database)
                if store.isDocumentReaderVisible {
                    store.reloadActiveDocumentContents()
                } else if let ss = store.activeStudySet {
                    store.reloadActiveStudySetContents(for: ss)
                }
            }
            Divider()
            Button("删除摘录", role: .destructive) {
                ReaderAnnotationSessionController.shared.deleteExcerpt(id: ex.id, store: store)
            }
        }
    }

    // MARK: - Tab 4: Handwriting and Shape Annotations

    @ViewBuilder
    private func annotationsTabContent(for doc: MarginDocument) -> some View {
        let groups = annotationPageGroups(for: doc)
        let annotationCount = groups.reduce(0) { $0 + $1.annotations.count }

        VStack(spacing: 0) {
            HStack(spacing: MarginTokens.Spacing.xs) {
                MarginMN4Icon(.inkPen, size: 12)
                Text("\(groups.count) 页 · \(annotationCount) 处标注")
                    .font(MarginTokens.Typography.caption)
                Spacer()
                ReaderInkLayerPicker(store: store, documentID: doc.id, iconOnly: true)
            }
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 30)

            Rectangle()
                .fill(palette.divider.color)
                .frame(height: MarginTokens.Stroke.hairline)

            if groups.isEmpty {
                emptyDrawerState(icon: .inkPen, message: "当前文档暂无手写标注")
            } else {
                let _ = thumbCache.revision
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(groups) { group in
                                Section {
                                    ForEach(group.annotations) { annotation in
                                        annotationNavigationRow(annotation, in: doc)
                                    }
                                } header: {
                                    annotationPageHeader(group, in: doc)
                                        .id(group.pageIndex)
                                }
                            }
                        }
                    }
                    .onAppear {
                        if groups.contains(where: { $0.pageIndex == store.activePageIndex }) {
                            proxy.scrollTo(store.activePageIndex, anchor: .top)
                        }
                    }
                    .onChange(of: store.activePageIndex) { _, page in
                        guard groups.contains(where: { $0.pageIndex == page }) else { return }
                        withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.segmentEase, reduceMotion: reduceMotion)) {
                            proxy.scrollTo(page, anchor: .top)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("reader.drawer.annotations.content")
    }

    private func annotationPageHeader(_ group: ReaderAnnotationPageGroup, in doc: MarginDocument) -> some View {
        let thumbnail = thumbCache.thumbnail(
            for: doc.filePath,
            pageIndex: group.pageIndex,
            theme: store.theme,
            preserveImageColors: store.darkModePreserveImageColors
        )
        return Button {
            jumpToPage(group.pageIndex, in: doc)
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                ZStack {
                    Rectangle().fill(PDFThemeFilterPipeline.paperBackgroundRGBA(for: store.theme).color)
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                    }
                }
                .frame(width: 32, height: 42)
                .overlay(Rectangle().strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline))
                .accessibilityHidden(true)

                Text("第 \(group.pageIndex + 1) \(doc.format == .epub ? "章" : "页")")
                    .font(MarginTokens.Typography.subbarTitle)
                Spacer()
                Text("\(group.annotations.count) 处")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
            }
            .foregroundStyle(group.pageIndex == store.activePageIndex ? palette.accent.color : palette.primaryText.color)
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .padding(.vertical, MarginTokens.Spacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(palette.subtleSurface.color)
        .help("跳转到第 \(group.pageIndex + 1) \(doc.format == .epub ? "章" : "页")的手写标注")
        .background {
            ReaderDrawerNativeRegionMarker(
                identifier: "reader.thumbnail.\(thumbnail == nil ? "pending" : "ready").\(doc.id).\(group.pageIndex)"
            )
            .allowsHitTesting(false)
        }
    }

    private func annotationNavigationRow(_ annotation: PageAnnotation, in doc: MarginDocument) -> some View {
        let rowID = "annotation-\(annotation.id)"
        let hasAttachedSource = store.canFollowAttachedNotebook(notebookID: doc.id)
        return Button {
            if hasAttachedSource {
                store.followAttachedNotebookSource(of: annotation)
            } else {
                jumpToAnnotation(annotation, in: doc)
            }
        } label: {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.inkPen, size: 14)
                    .foregroundStyle(MarginTokens.swatch(annotation.colorIndex).cardHeader.color)
                    .accessibilityHidden(true)
                Text(annotationTitle(annotation.kind))
                    .font(MarginTokens.Typography.outlineBody)
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text(Self.annotationTimeFormatter.string(from: annotation.createdAt))
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.mutedText.color)
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hoveredRowID == rowID ? palette.hoverFill.color : palette.cardBackground.color)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.divider.color).frame(height: MarginTokens.Stroke.hairline)
        }
        .onHover { hovering in hoveredRowID = hovering ? rowID : (hoveredRowID == rowID ? nil : hoveredRowID) }
        .mn4ReaderPointingHand()
        .accessibilityLabel("第 \(annotation.pageIndex + 1) \(doc.format == .epub ? "章" : "页")，\(annotationTitle(annotation.kind))")
        .accessibilityIdentifier("reader.annotation.\(annotation.id)")
        .help(hasAttachedSource ? "回到附属笔记本对应的原文位置" : "定位到原文中的这处标注")
        .modifier(VirtualPDFPageDrag(enabled: doc.format == .pdf) {
            ReaderPDFPageSelections.payload([annotationChoice(annotation, in: doc)], document: doc)
        })
        .contextMenu {
            Button("定位到标注位置") { jumpToAnnotation(annotation, in: doc) }
            if doc.format == .pdf {
                Button("将标注所在原页加入重组清单") {
                    let selections = ReaderPDFPageSelections.payload([annotationChoice(annotation, in: doc)], document: doc)
                    if !selections.isEmpty { store.virtualPDFEditorRequest = .init(mode: .create, selections: selections) }
                }
                Button("多选书页项目…") { store.isPDFPageOrganizerExpanded = true }
            }
            if !store.isDocumentReaderVisible, let nodeID = annotation.linkedNodeID {
                Button("定位关联脑图卡片") { store.jumpToMindMapNode(nodeID) }
            }
        }
    }

    @ViewBuilder
    private func virtualPageMenu(in document: MarginDocument, pageIndex: Int) -> some View {
        if document.format == .pdf {
            Button("将此页加入重组清单") {
                presentReorganization(.init(documentID: document.id, firstPage: pageIndex))
            }
            Button("多选书页项目…") { store.isPDFPageOrganizerExpanded = true }
            if document.virtualPDF != nil {
                Button("打开来源页") {
                    store.jumpToVirtualPDFSource(document: document, pageIndex: pageIndex)
                }
            }
        }
    }

    private func presentReorganization(_ selection: VirtualPDFSelection) {
        store.virtualPDFEditorRequest = .init(mode: .create, selection: selection)
    }

    private func chapterPages(_ entry: FlattenedTOCRow, in document: MarginDocument) -> VirtualPDFSelection {
        let range = DocumentTOCEngine.chapterPageRange(for: entry.id, in: tocItems, pageCount: document.pageCount)
            ?? entry.item.pageIndex...entry.item.pageIndex
        return .init(documentID: document.id, firstPage: range.lowerBound, lastPage: range.upperBound, kind: .contents)
    }

    private func organizerRows(for doc: MarginDocument) -> [ReaderPDFPageChoice] {
        switch store.activeDrawerTab {
        case .toc:
            return flattenedTOC(items: tocItems, filter: "", includeCollapsed: true).map {
                .init(id: $0.id, title: $0.item.title, page: $0.item.pageIndex, depth: $0.depth, chapterID: $0.id)
            }
        case .thumbnails:
            return (0..<max(0, doc.pageCount)).map {
                .init(id: "page-\($0)", title: "第 \($0 + 1) 页", page: $0)
            }
        case .bookmarks:
            return Set(doc.bookmarks).sorted().filter { (0..<doc.pageCount).contains($0) }.map { i in
                let key = MarginDocumentTOCResolver.bookmarkNoteKey(documentID: doc.id, pageIndex: i)
                let title = store.database.getSetting(forKey: key) ?? ""
                return .init(id: "bookmark-\(i)", title: title.isEmpty ? "书签" : title, page: i)
            }
        case .annotations:
            return annotationPageGroups(for: doc).flatMap { $0.annotations.map { annotationChoice($0, in: doc) } }
        case .excerpts:
            return filterDocumentExcerpts(for: doc).map { ex in
                let rawTitle = ex.text.isEmpty ? (ex.ocrText ?? "区域摘录") : ex.text
                return .init(id: ex.id, title: ClozeMarkupProjection.strip(rawTitle),
                             page: ex.pageIndex, rects: ex.rects, excerptIDs: [ex.id])
            }
        }
    }

    private func annotationChoice(_ ann: PageAnnotation, in doc: MarginDocument) -> ReaderPDFPageChoice {
        let ids = ann.linkedNodeID.map { node in
            store.excerpts.filter { $0.documentID == doc.id && $0.pageIndex == ann.pageIndex && $0.linkedNodeID == node }.map(\.id)
        } ?? []
        let text = ann.textContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let region = ann.rect.cgRect.standardized
        let source = !region.isEmpty && !region.isInfinite && !region.isNull ? ann.rect : annotationNavigationBounds(ann)
        return .init(id: ann.id, title: text.isEmpty ? annotationTitle(ann.kind) : text, page: ann.pageIndex,
                     rects: source.map { [$0] } ?? [], excerptIDs: ids)
    }

    private func foldChapter(_ entry: FlattenedTOCRow, in document: MarginDocument) {
        let chapter = chapterPages(entry, in: document)
        let bands = (chapter.firstPage...chapter.lastPage).map { PDFReadingFold.Band(pageIndex: $0, from: 0, to: 1) }
        store.savePDFReadingFold(.init(title: entry.item.title, chapterID: entry.item.id, bands: bands), for: document)
    }

    private func annotationTitle(_ kind: AnnotationKind) -> String {
        switch kind {
        case .inkPen: return "手写笔"
        case .highlighterStroke: return "荧光笔"
        case .textbox: return "文本框"
        case .rect: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .line: return "直线"
        }
    }

    private func annotationPageGroups(for doc: MarginDocument) -> [ReaderAnnotationPageGroup] {
        let layers = store.readerInkLayers(for: doc.id)
        let annotations = store.annotations.filter {
            $0.documentID == doc.id && $0.pageIndex >= 0 && $0.pageIndex < max(1, doc.pageCount)
                && layers.displayOpacity(of: $0, recalling: store.recallMaskEnabled) != nil
        }
        return Dictionary(grouping: annotations, by: \.pageIndex).map { page, items in
            ReaderAnnotationPageGroup(
                pageIndex: page,
                annotations: items.sorted {
                    $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
                }
            )
        }.sorted { $0.pageIndex < $1.pageIndex }
    }

    private func jumpToAnnotation(_ annotation: PageAnnotation, in doc: MarginDocument) {
        guard let current = store.activeDocument, current.id == doc.id,
              current.filePath == doc.filePath, !current.isTrashed,
              annotation.documentID == doc.id,
              (0..<max(0, current.pageCount)).contains(annotation.pageIndex) else { return }
        if store.activePageIndex != annotation.pageIndex {
            store.recordReadingJump(fromDocID: doc.id, fromPage: store.activePageIndex)
        }
        store.updateDocumentProgress(documentID: doc.id, pageIndex: annotation.pageIndex)
        guard store.activeDocument?.id == doc.id, store.activePageIndex == annotation.pageIndex else { return }
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.isDocumentReaderVisible ? nil : store.activeStudySet?.id,
            documentID: doc.id,
            pageIndex: annotation.pageIndex,
            highlightRect: annotationNavigationBounds(annotation)
        )
    }

    private func annotationNavigationBounds(_ annotation: PageAnnotation) -> CodableRect? {
        let rect = annotation.rect
        if rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
           rect.width > 0, rect.height > 0 {
            let minimumExtent = rect.isNormalized ? 0.005 : 2.0
            return CodableRect(
                x: rect.x, y: rect.y,
                width: max(minimumExtent, rect.width),
                height: max(minimumExtent, rect.height),
                isNormalized: rect.isNormalized
            )
        }
        let points = annotation.points.filter { $0.x.isFinite && $0.y.isFinite }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
        // Stored annotation geometry defines its coordinate space; small PDF coordinates
        // are not necessarily normalized coordinates.
        let normalized = rect.isNormalized
        let minimumExtent = normalized ? 0.005 : 2.0
        return CodableRect(
            x: minX, y: minY,
            width: max(minimumExtent, maxX - minX),
            height: max(minimumExtent, maxY - minY),
            isNormalized: normalized
        )
    }

    // MARK: - Data & Navigation Helpers

    private func pageExcerptCounts(for docID: String) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        for ex in store.excerpts where ex.documentID == docID {
            counts[ex.pageIndex, default: 0] &+= 1
        }
        return counts
    }

    private func pageInkCounts(for docID: String) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        let layers = store.readerInkLayers(for: docID)
        for ann in store.annotations where ann.documentID == docID
            && layers.displayOpacity(of: ann, recalling: store.recallMaskEnabled) != nil {
            counts[ann.pageIndex, default: 0] &+= 1
        }
        return counts
    }

    private func filterDocumentExcerpts(for doc: MarginDocument) -> [Excerpt] {
        let q = excerptSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.excerpts.filter { ex in
            guard ex.documentID == doc.id else { return false }
            if let c = excerptFilterColor, ex.colorIndex != c { return false }
            if excerptOnlyCloze {
                let hasCloze = ex.isEmphasis || !ex.clozeSpans.isEmpty || ClozeMarkupProjection.contains(ex.text)
                if !hasCloze { return false }
            }
            if !q.isEmpty {
                let stripped = ClozeMarkupProjection.strip(ex.text)
                let hay = "\(stripped) \(ex.text) \(ex.ocrText ?? "") \(ex.commentText ?? "") \(ex.tags.joined(separator: " "))".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    /// Projects raw excerpt cloze markup via `XmindCore.ClozeMarkupProjection` so excerpt
    /// rows never leak raw `{{cN::...}}` syntax.
    public static func projectedExcerptText(
        _ raw: String,
        recallMasked: Bool,
        accent: Color,
        isDark: Bool
    ) -> Text {
        if recallMasked {
            return Text(ClozeMarkupProjection.masked(raw))
        }
        let projected = ClozeMarkupProjection.project(raw)
        guard projected.hasClozes else {
            return Text(projected.plainText)
        }
        var attributed = AttributedString(projected.plainText)
        let totalLen = (projected.plainText as NSString).length
        for span in projected.spans {
            guard span.range.location >= 0, NSMaxRange(span.range) <= totalLen,
                  let swiftRange = Range(span.range, in: projected.plainText),
                  let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
                continue
            }
            attributed[lower..<upper].backgroundColor = accent.opacity(isDark ? 0.24 : 0.18)
            attributed[lower..<upper].underlineStyle = Text.LineStyle(pattern: .solid, color: accent.opacity(0.82))
        }
        return Text(attributed)
    }

    private func submitCustomTOC(for doc: MarginDocument) {
        let clean = customTOCTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, doc.format == .pdf else { return }
        let edit: DocumentTOCEdit
        if let itemID = editingTOCItemID {
            edit = .rename(itemID: itemID, title: clean)
        } else {
            edit = .insert(title: clean, pageIndex: store.activePageIndex, parentID: nil)
        }
        guard applyTOCEdit(edit, to: doc) else { return }
        customTOCTitle = ""
        editingTOCItemID = nil
        showAddTOCBar = false
    }
    @discardableResult
    private func applyTOCEdit(_ edit: DocumentTOCEdit, to doc: MarginDocument) -> Bool {
        guard doc.format == .pdf, hasLoadedTOCSource, !isResettingTOC,
              let current = store.activeDocument, current.id == doc.id,
              current.filePath == doc.filePath, !current.isTrashed else { return false }
        do {
            tocItems = try DocumentTOCEngine.applyTOCEdit(
                edit, to: current, sourceItems: tocSourceItems, store: store
            )
            return true
        } catch {
            let committed = (error as? DocumentTOCEditError)?.persistenceSucceeded == true
            if committed {
                tocItems = DocumentTOCEngine.resolveTOC(
                    sourceItems: tocSourceItems, for: doc, database: store.database
                )
            }
            store.showToast(committed ? error.localizedDescription : "目录修改失败：\(error.localizedDescription)")
            return committed
        }
    }

    private func resetDocumentTOC(for doc: MarginDocument, includeHeuristicFallback: Bool = false) {
        guard doc.format == .pdf, !isResettingTOC,
              let current = store.activeDocument, current.id == doc.id,
              current.filePath == doc.filePath, !current.isTrashed else { return }
        cancelTOCSourceRevisionCheck()
        tocResetTask?.cancel()
        tocLoadTask?.cancel()
        tocLoadTask = nil
        isLoadingTOC = false
        isResettingTOC = true
        showResetTOCConfirmation = false
        tocResetTask = Task { @MainActor in
            let extraction = Task.detached(priority: .utility) { [document = doc] in
                let revision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
                let items = DocumentTOCEngine.loadSourceTOC(
                    for: document, includeHeuristicFallback: includeHeuristicFallback
                )
                let endingRevision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
                return (items: items, revision: revision, endingRevision: endingRevision)
            }
            let source = await withTaskCancellationHandler {
                await extraction.value
            } onCancel: {
                extraction.cancel()
            }
            guard !Task.isCancelled, let current = store.activeDocument,
                  current.id == doc.id, current.filePath == doc.filePath else { return }
            // A reset persists a virtual outline. Do not freeze a tree extracted across
            // a source replacement into that authoritative override.
            guard source.revision == source.endingRevision else {
                isResettingTOC = false
                tocResetTask = nil
                reloadTOC(forceSourceReload: true)
                store.showToast("文档已更新，目录正在刷新，请重试还原")
                return
            }
            do {
                var undoWarning: String?
                do {
                    tocItems = try DocumentTOCEngine.resetTOC(
                        for: current, nativeItems: source.items, store: store
                    )
                } catch let error as DocumentTOCEditError where error.persistenceSucceeded {
                    tocItems = DocumentTOCEngine.resolveTOC(
                        sourceItems: source.items, for: current, database: store.database
                    )
                    undoWarning = error.localizedDescription
                }
                let sourceKey = "\(current.id)|\(current.filePath)"
                SourceTOCMemoryCache.store(source.items, revision: source.revision, for: sourceKey)
                tocSourceKey = sourceKey
                tocSourceItems = source.items
                tocSourceRevision = source.revision
                hasLoadedTOCSource = true
                collapsedTOCItemIDs = []
                editingTOCItemID = nil
                customTOCTitle = ""
                showAddTOCBar = false
                store.showToast(undoWarning ?? (includeHeuristicFallback ? "已重新提取文档目录" : "已还原原始目录"))
            } catch {
                store.showToast("目录还原失败：\(error.localizedDescription)")
            }
            isResettingTOC = false
            tocResetTask = nil
            scheduleTOCSourceRevisionCheck()
        }
    }

    private func cancelTOCSourceRevisionCheck() {
        tocSourceProbeTask?.cancel()
        tocSourceProbeTask = nil
        tocSourceProbeID = nil
    }

    /// Metadata events can arrive in bursts even when published document values compare
    /// equal. Compare against the revision captured before extraction, never a new baseline.
    private func scheduleTOCSourceRevisionCheck() {
        guard isDrawerVisible, let document = store.activeDocument, !document.isTrashed else {
            cancelTOCSourceRevisionCheck()
            return
        }
        cancelTOCSourceRevisionCheck()
        let requestID = UUID()
        let sourceKey = "\(document.id)|\(document.filePath)"
        tocSourceProbeID = requestID
        tocSourceProbeTask = Task { @MainActor in
            defer {
                if tocSourceProbeID == requestID {
                    tocSourceProbeTask = nil
                    tocSourceProbeID = nil
                }
            }
            do {
                try await Task.sleep(nanoseconds: 80_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, isDrawerVisible, tocSourceProbeID == requestID,
                  store.activeDocument?.id == document.id,
                  store.activeDocument?.filePath == document.filePath else { return }
            let probe = Task.detached(priority: .utility) {
                ReaderDocumentSourceRevision.read(filePath: document.filePath)
            }
            let revision = await withTaskCancellationHandler {
                await probe.value
            } onCancel: {
                probe.cancel()
            }
            guard !Task.isCancelled, isDrawerVisible, tocSourceProbeID == requestID,
                  let current = store.activeDocument, current.id == document.id,
                  current.filePath == document.filePath, !current.isTrashed,
                  tocSourceKey == sourceKey, hasLoadedTOCSource,
                  tocLoadTask == nil, !isResettingTOC,
                  let loadedRevision = tocSourceRevision,
                  loadedRevision != revision else { return }
            // The reload clears source/thumbnail caches together. Its completion schedules
            // another probe, so replacement during extraction cannot become a stale cache.
            reloadTOC(forceSourceReload: true)
        }
    }

    private func reloadTOC(
        forceSourceReload: Bool = false,
        announceResult: Bool = false
    ) {
        guard let doc = store.activeDocument else {
            cancelTOCSourceRevisionCheck()
            tocLoadTask?.cancel()
            tocLoadTask = nil
            isLoadingTOC = false
            tocSourceKey = nil
            tocSourceItems = []
            tocSourceRevision = nil
            hasLoadedTOCSource = false
            tocItems = []
            collapsedTOCItemIDs = []
            return
        }
        guard !isResettingTOC else { return }

        let sourceKey = "\(doc.id)|\(doc.filePath)"
        let changedDocument = tocSourceKey != sourceKey
        if forceSourceReload {
            SourceTOCMemoryCache.removeValue(for: sourceKey)
            thumbCache.invalidate(filePath: doc.filePath)
            tocSourceRevision = nil
            hasLoadedTOCSource = false
        }

        // Keep the active outline even if the bounded shared cache evicted it.
        // Unrelated edits must also leave an in-flight explicit refresh running.
        if !forceSourceReload, !changedDocument, hasLoadedTOCSource || tocLoadTask != nil {
            mergeCustomTOC(for: doc)
            return
        }

        if !forceSourceReload, let cached = SourceTOCMemoryCache.value(for: sourceKey) {
            tocLoadTask?.cancel()
            tocLoadTask = nil
            isLoadingTOC = false
            tocSourceKey = sourceKey
            tocSourceItems = cached.items
            tocSourceRevision = cached.revision
            hasLoadedTOCSource = true
            if changedDocument {
                collapsedTOCItemIDs = []
                tocSearchText = ""
            }
            mergeCustomTOC(for: doc)
            scheduleTOCSourceRevisionCheck()
            return
        }

        if Self.isHeadlessEnvironment {
            tocLoadTask?.cancel()
            tocLoadTask = nil
            isLoadingTOC = false
            tocSourceKey = sourceKey
            if changedDocument {
                collapsedTOCItemIDs = []
                tocSearchText = ""
            }
            let revision = ReaderDocumentSourceRevision.read(filePath: doc.filePath)
            let sourceItems = DocumentTOCEngine.loadSourceTOC(
                for: doc,
                includeHeuristicFallback: true
            )
            SourceTOCMemoryCache.store(sourceItems, revision: revision, for: sourceKey)
            tocSourceItems = sourceItems
            tocSourceRevision = revision
            hasLoadedTOCSource = true
            mergeCustomTOC(for: doc)
            scheduleTOCSourceRevisionCheck()
            if announceResult {
                store.showToast(
                    sourceItems.isEmpty
                        ? "未扫描到章节编号，可点击右上角 + 手动添加"
                        : "已智能提取 \(sourceItems.count) 个章节"
                )
            }
            return
        }

        tocLoadTask?.cancel()
        tocSourceKey = sourceKey
        if changedDocument {
            tocSourceItems = []
            tocSourceRevision = nil
            hasLoadedTOCSource = false
            collapsedTOCItemIDs = []
            tocSearchText = ""
        }
        isLoadingTOC = tocSourceItems.isEmpty
        mergeCustomTOC(for: doc)

        tocLoadTask = Task { @MainActor in
            let extractionTask = Task.detached(priority: .utility) { [document = doc] in
                let revision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
                let items = DocumentTOCEngine.loadSourceTOC(
                    for: document,
                    includeHeuristicFallback: true
                )
                return (items: items, revision: revision)
            }
            let source = await withTaskCancellationHandler {
                await extractionTask.value
            } onCancel: {
                extractionTask.cancel()
            }

            guard !Task.isCancelled,
                  tocSourceKey == sourceKey,
                  let currentDocument = store.activeDocument,
                  currentDocument.id == doc.id,
                  currentDocument.filePath == doc.filePath else {
                return
            }

            SourceTOCMemoryCache.store(source.items, revision: source.revision, for: sourceKey)
            tocSourceItems = source.items
            tocSourceRevision = source.revision
            hasLoadedTOCSource = true
            isLoadingTOC = false
            mergeCustomTOC(for: currentDocument)
            tocLoadTask = nil
            scheduleTOCSourceRevisionCheck()

            if announceResult {
                store.showToast(
                    source.items.isEmpty
                        ? "未扫描到章节编号，可点击右上角 + 手动添加"
                        : "已智能提取 \(source.items.count) 个章节"
                )
            }
        }
    }

    private func mergeCustomTOC(for doc: MarginDocument) {
        tocItems = DocumentTOCEngine.resolveTOC(
            sourceItems: tocSourceItems, for: doc, database: store.database
        )
    }

    private func jumpToTOCItem(_ item: TOCItem, in doc: MarginDocument) {
        guard let current = store.activeDocument, current.id == doc.id,
              current.filePath == doc.filePath, !current.isTrashed, current.pageCount > 0 else { return }
        let targetPage = min(current.pageCount - 1, max(0, item.pageIndex))
        if store.activePageIndex != targetPage || doc.format == .markdown || doc.format == .epub {
            store.recordReadingJump(fromDocID: doc.id, fromPage: store.activePageIndex)
        }
        store.updateDocumentProgress(documentID: doc.id, pageIndex: targetPage)
        guard store.activeDocument?.id == doc.id, store.activePageIndex == targetPage else { return }
        let isFolded = current.pdfReadingFolds?.contains {
            $0.chapterID == item.id && !store.previewedPDFReadingFolds.contains($0.id)
        } ?? false
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.isDocumentReaderVisible ? nil : store.activeStudySet?.id,
            documentID: doc.id,
            pageIndex: targetPage,
            searchKeyword: isFolded ? nil : item.title
        )
    }

    private func jumpToPage(_ pageIndex: Int, in doc: MarginDocument) {
        guard let current = store.activeDocument, current.id == doc.id,
              current.filePath == doc.filePath, !current.isTrashed, current.pageCount > 0 else { return }
        let targetPage = min(current.pageCount - 1, max(0, pageIndex))
        if store.activePageIndex != targetPage {
            store.recordReadingJump(fromDocID: doc.id, fromPage: store.activePageIndex)
        }
        store.updateDocumentProgress(documentID: doc.id, pageIndex: targetPage)
        guard store.activeDocument?.id == doc.id, store.activePageIndex == targetPage else { return }
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.isDocumentReaderVisible ? nil : store.activeStudySet?.id,
            documentID: doc.id,
            pageIndex: targetPage
        )
    }

    private func resolveActiveChapterID(
        in items: [TOCItem],
        currentPage: Int,
        visibleItemIDs: Set<String>
    ) -> String? {
        Self.resolveActiveChapterID(
            in: items,
            currentPage: currentPage,
            visibleItemIDs: visibleItemIDs
        )
    }

    static func resolveActiveChapterID(
        in items: [TOCItem],
        currentPage: Int,
        visibleItemIDs: Set<String>
    ) -> String? {
        var bestID: String?
        var bestPage = Int.min
        var pending: [(item: TOCItem, visibleAncestorID: String?)] = items.reversed().map {
            (item: $0, visibleAncestorID: nil)
        }
        while let entry = pending.popLast() {
            let item = entry.item
            let visibleID = visibleItemIDs.contains(item.id) ? item.id : entry.visibleAncestorID
            if item.pageIndex <= currentPage {
                let isCloserPage = item.pageIndex > bestPage
                let isSamePrecedingPage = item.pageIndex == bestPage && bestPage < currentPage
                let isFirstVisibleOnSamePage = item.pageIndex == bestPage && bestID == nil && visibleID != nil
                if isCloserPage || isSamePrecedingPage || isFirstVisibleOnSamePage {
                    bestPage = item.pageIndex
                    // A collapsed child highlights its visible parent; scrollTo must
                    // never target a row that the LazyVStack did not create.
                    bestID = visibleID
                }
            }
            pending.append(contentsOf: item.children.reversed().map {
                (item: $0, visibleAncestorID: visibleID)
            })
        }
        return bestID
    }

    /// Iterative traversal also handles deeply nested imported outlines without
    /// consuming one call-stack frame per chapter.
    private func flattenedTOC(
        items: [TOCItem],
        filter: String,
        includeCollapsed: Bool = false
    ) -> [FlattenedTOCRow] {
        var result: [FlattenedTOCRow] = []
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var pending: [(item: TOCItem, depth: Int)] = items.reversed().map {
            (item: $0, depth: 0)
        }
        while let entry = pending.popLast() {
            let item = entry.item
            if query.isEmpty || item.title.localizedCaseInsensitiveContains(query) {
                result.append(FlattenedTOCRow(
                    item: item,
                    depth: entry.depth,
                    hasChildren: query.isEmpty && !item.children.isEmpty
                ))
            }
            if includeCollapsed || !query.isEmpty || !collapsedTOCItemIDs.contains(item.id) {
                pending.append(contentsOf: item.children.reversed().map {
                    (item: $0, depth: entry.depth + 1)
                })
            }
        }
        return result
    }

    /// A chapter includes its descendants up to the next chapter at the same or
    /// a shallower level. Sparse page totals avoid allocating an array per PDF page.
    /// The current model has page anchors, so headings sharing a page share its cards.
    private func updateTOCChapterExcerptCounts(excerpts: [Excerpt]) {
        guard let document = store.activeDocument, document.pageCount > 0, !tocItems.isEmpty else {
            if !tocChapterExcerptCounts.isEmpty { tocChapterExcerptCounts = [:] }
            return
        }
        let pageCount = document.pageCount
        let rows = flattenedTOC(items: tocItems, filter: "", includeCollapsed: true)
        var pageCounts: [Int: Int] = [:]
        for excerpt in excerpts where excerpt.documentID == document.id
            && (0..<pageCount).contains(excerpt.pageIndex) {
            pageCounts[excerpt.pageIndex, default: 0] += 1
        }
        let pages = pageCounts.keys.sorted()
        var prefixTotals = [0]
        prefixTotals.reserveCapacity(pages.count + 1)
        for page in pages {
            prefixTotals.append(prefixTotals[prefixTotals.count - 1] + (pageCounts[page] ?? 0))
        }
        func countBefore(_ page: Int) -> Int {
            var lower = 0
            var upper = pages.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if pages[middle] < page {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return prefixTotals[lower]
        }

        var nextChapterPage = Array(repeating: pageCount, count: rows.count)
        var pending: [Int] = []
        for index in rows.indices {
            while let previous = pending.last, rows[previous].depth >= rows[index].depth {
                nextChapterPage[previous] = min(pageCount, max(0, rows[index].item.pageIndex))
                pending.removeLast()
            }
            pending.append(index)
        }
        var counts: [String: Int] = [:]
        for index in rows.indices {
            let start = min(pageCount - 1, max(0, rows[index].item.pageIndex))
            let end = min(pageCount, max(start + 1, nextChapterPage[index]))
            let count = countBefore(end) - countBefore(start)
            if count > 0 { counts[rows[index].id] = count }
        }
        if counts != tocChapterExcerptCounts { tocChapterExcerptCounts = counts }
    }
}

private struct VirtualPDFPageDrag: ViewModifier {
    let enabled: Bool
    let batch: () -> [VirtualPDFSelection]

    init(enabled: Bool, selection: @escaping () -> VirtualPDFSelection) {
        self.enabled = enabled
        self.batch = { [selection()] }
    }

    init(enabled: Bool, batch: @escaping () -> [VirtualPDFSelection]) {
        self.enabled = enabled
        self.batch = batch
    }

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { VirtualPDFSelection.itemProvider(for: batch()) }
        } else {
            content
        }
    }
}
