import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MindMapCore

@MainActor
public struct TemplateGallery: View {
    private let onSelect: (Workbook) -> Void
    private let onBlank: () -> Void
    private let onClose: () -> Void
    private let home: GalleryHomeContext?
    private let searchRequest: Int
    private static let entries = TemplateLibrary.all.map { GalleryEntry(descriptor: $0) }
    private static let categoryCounts = Dictionary(grouping: TemplateLibrary.all, by: \.category).mapValues { $0.count }
    private static let recentCategory = "Recently used"
    private static let preferredCategories = ["Structures", "Structure Starters", "Starters", "Ideation", "Product", "Strategy", "Projects", "Learning", "Personal", "Operations", "Teams"]
    private enum Page: String { case recent, templates, favorites }
    private enum FocusTarget: Hashable { case search, grid, rename }
    private enum RecentViewMode { case grid, list }

    @State private var page: Page
    @State private var recentViewMode: RecentViewMode = .grid
    @State private var isDropTargeted = false
    @State private var trashTargetURL: URL?
    @State private var category: String?
    @State private var skeleton: Skeleton?
    @State private var query = ""
    @State private var selection: String?
    @State private var recentIDs = TemplateLibrary.recentIDs
    @State private var favoriteTemplates: Set<String>
    @State private var favoriteDocuments: Set<String>
    @State private var filtered: [GalleryEntry]
    @State private var showDetails = false
    @State private var sheetIndex = 0
    @State private var showLargePreview = false
    @State private var largerCards = false
    @State private var sortByName = false
    @State private var previewZoom: Double = 1
    @State private var previewZoomContinuous = false
    @State private var renameURL: URL?
    @State private var renameName = ""
    @State private var recentPreview: (url: URL, sheet: GallerySheet)?
    @State private var recentPreviewZoom: Double = 1
    @State private var recentPreviewZoomContinuous = false
    @State private var recentPreviewRequest: GalleryRecentPreviewRequest?
    @FocusState private var focus: FocusTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }
    private var hairline: CGFloat { MindMapTheme.hairline(for: displayScale) }

    public init(onSelect: @escaping (Workbook) -> Void,
                onBlank: @escaping () -> Void,
                onClose: @escaping () -> Void,
                home: GalleryHomeContext? = nil,
                searchRequest: Int = 0) {
        self.onSelect = onSelect
        self.onBlank = onBlank
        self.onClose = onClose
        self.home = home
        self.searchRequest = searchRequest
        let section = home?.initialSection ?? "templates"
        let initialPage: Page = section == "favorites" ? .favorites :
            ["templates", "structures"].contains(section) ? .templates : .recent
        let favoriteIDs = GalleryFavorites.templateIDs.intersection(Set(Self.entries.map(\.id)))
        _page = State(initialValue: initialPage)
        _category = State(initialValue: section == "structures" ? "Structures" : nil)
        _favoriteTemplates = State(initialValue: favoriteIDs)
        _favoriteDocuments = State(initialValue: GalleryFavorites.documentPaths)
        let initial: [GalleryEntry]
        switch initialPage {
        case .recent: initial = []
        case .favorites: initial = Self.entries.filter { favoriteIDs.contains($0.id) }
        case .templates:
            initial = section == "structures" ? Self.entries.filter { $0.descriptor.category == "Structures" } :
                Self.ordered(Self.entries)
        }
        _filtered = State(initialValue: initial)
        _selection = State(initialValue: initialPage == .recent ?
            home?.recentDocuments.first.map(Self.documentID) : initial.first?.id)
    }

    private static func ordered(_ values: [GalleryEntry]) -> [GalleryEntry] {
        values.filter { $0.descriptor.category == "Structures" } +
            values.filter { $0.descriptor.category != "Structures" }
    }

    private static func documentID(_ url: URL) -> String {
        "recent:" + url.standardizedFileURL.path
    }

    private var entries: [GalleryEntry] { Self.entries }

    private var categories: [String] {
        let available = Set(Self.categoryCounts.keys)
        return Self.preferredCategories.filter { available.contains($0) } +
            available.subtracting(Self.preferredCategories).sorted()
    }

    private var recentDocuments: [URL] {
        var seen = Set<String>()
        return (home?.recentDocuments ?? []).filter {
            $0.isFileURL && seen.insert($0.standardizedFileURL.path).inserted
        }
    }

    private var filteredRecent: [URL] {
        guard home != nil, page != .templates else { return [] }
        var values = recentDocuments
        if page == .favorites {
            var known = Set(values.map { $0.standardizedFileURL.path })
            let extra = favoriteDocuments.sorted().filter { known.insert($0).inserted }
            values.append(contentsOf: extra.map { URL(fileURLWithPath: $0) })
            values = values.filter { favoriteDocuments.contains($0.standardizedFileURL.path) }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            values = values.filter {
                $0.deletingPathExtension().lastPathComponent.localizedStandardContains(term) ||
                    $0.deletingLastPathComponent().path.localizedStandardContains(term)
            }
        }
        if sortByName {
            values.sort {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }
        return values
    }

    private var selected: GalleryEntry? {
        filtered.first { $0.id == selection }
    }

    private var selectedRecent: URL? {
        filteredRecent.first { Self.documentID($0) == selection }
    }

    private var gridIDs: [String] {
        filteredRecent.map(Self.documentID) + filtered.map(\.id)
    }

    private var pageTitle: String {
        switch page {
        case .recent: zh ? "最近使用" : "Recents"
        case .templates: category == "Structures" ? (zh ? "结构" : "Structures") : (zh ? "模板" : "Templates")
        case .favorites: zh ? "收藏" : "Favorites"
        }
    }

    private var searchPlaceholder: String {
        switch page {
        case .recent: zh ? "搜索最近思维导图" : "Search recent mind maps"
        case .templates: category == "Structures" ? (zh ? "搜索结构" : "Search structures") : (zh ? "搜索模板" : "Search templates")
        case .favorites: zh ? "搜索收藏" : "Search favorites"
        }
    }

    private func localizedCategory(_ value: String) -> String {
        guard zh else { return value }
        switch value {
        case Self.recentCategory: return "最近使用"
        case "Structures": return "结构"
        case "Structure Starters": return "结构入门"
        case "Starters": return "入门模板"
        case "Ideation": return "头脑风暴"
        case "Product": return "产品设计"
        case "Strategy": return "战略规划"
        case "Projects": return "项目管理"
        case "Learning": return "学习笔记"
        case "Personal": return "个人成长"
        case "Operations": return "运营管理"
        case "Teams": return "团队协作"
        default: return value
        }
    }

    private var canClose: Bool { home == nil || home?.resumeTitle != nil }
    private var overlayPresented: Bool {
        renameURL != nil || recentPreview != nil || showLargePreview
    }

    public var body: some View {
        navigationContent
            .disabled(overlayPresented)
            .accessibilityHidden(overlayPresented)
            .onExitCommand { closeGallery() }
            .overlay { galleryOverlay }
            .onChange(of: renameURL) { _, url in
                if url != nil { focus = .rename }
            }
            .onChange(of: overlayPresented) { _, presented in
                // Restore focus when state changes, not when an outgoing panel
                // finishes fading: another overlay may already be entering.
                focus = presented ? (renameURL == nil ? nil : .rename) : .grid
            }
            .onChange(of: focus) { _, next in
                if next != .grid { recentPreviewRequest = nil }
            }
            .onDisappear { recentPreviewRequest = nil }
            .transaction { transaction in
                if quietMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }

    private var layoutContent: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let sidebarWidth: CGFloat = 204
                let wide = geometry.size.width >= 1050
                let details = wide && showDetails && selected != nil
                HStack(spacing: 0) {
                    sidebar.frame(width: sidebarWidth)
                        .snapshotGeometry("gallery.sidebar")
                    GalleryHairline(vertical: true)
                    VStack(spacing: 0) {
                        header.snapshotGeometry("gallery.header")
                        filterBar.snapshotGeometry("gallery.filters")
                        pageGrid(width: max(200, geometry.size.width - sidebarWidth - (details ? 308 : 0)))
                            .snapshotGeometry("gallery.grid")
                        if !wide && showDetails && selected != nil {
                            compactDetails
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if details {
                        GalleryHairline(vertical: true)
                        detailPanel.frame(width: 308)
                            .snapshotGeometry("gallery.details")
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: quietMotion), value: showDetails)
            }
            if home == nil {
                GalleryHairline()
                footer.snapshotGeometry("gallery.footer")
            }
        }
        .foregroundStyle(MindMapTheme.primaryText)
        .tint(MindMapTheme.selection)
        .accentColor(MindMapTheme.selection)
        .background(MindMapTheme.panel)
        .frame(minWidth: 760, minHeight: 500)
        .overlay {
            if isDropTargeted && home != nil {
                dropOverlay
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedFiles(providers)
        }
        .alert(zh ? "移到废纸篓？" : "Move to Trash?", isPresented: Binding(
            get: { trashTargetURL != nil },
            set: { if !$0 { trashTargetURL = nil } }
        )) {
            Button(zh ? "取消" : "Cancel", role: .cancel) { trashTargetURL = nil }
            Button(zh ? "移到废纸篓" : "Move to Trash", role: .destructive) {
                if let url = trashTargetURL {
                    trashTargetURL = nil
                    moveDocumentToTrash(url)
                }
            }
        } message: {
            if let url = trashTargetURL {
                Text(zh ? "“\(url.lastPathComponent)”将被移到废纸篓。" : "\"\(url.lastPathComponent)\" will be moved to the Trash.")
            }
        }
    }

    private var dropOverlay: some View {
        ZStack {
            MindMapTheme.selection.opacity(0.08)
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous)
                .strokeBorder(MindMapTheme.selection, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .padding(MindMapTheme.Spacing.lg)
            VStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(.importFile, size: 32)
                    .foregroundStyle(MindMapTheme.selection)
                Text(zh ? "拖入 .xmind、.md、.mmd、.opml、.txt、.mm 或 .json 文件以打开" : "Drop .xmind, .md, .mmd, .opml, .txt, .mm, or .json file to open")
                    .font(MindMapTheme.Typography.heading)
                    .foregroundStyle(MindMapTheme.primaryText)
            }
            .padding(.horizontal, MindMapTheme.Spacing.xl)
            .padding(.vertical, MindMapTheme.Spacing.lg)
            .background(MindMapTheme.panel.opacity(0.96),
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous)
                    .strokeBorder(MindMapTheme.border, lineWidth: hairline)
            }
            .shadow(color: MindMapTheme.shadow, radius: MindMapTheme.Shadow.radius, y: MindMapTheme.Shadow.y)
        }
        .allowsHitTesting(false)
    }

    nonisolated private static let droppableExtensions: Set<String> = ["xmind", "json", "md", "markdown", "mmd", "mermaid", "opml", "txt", "text", "mm"]

    private func handleDroppedFiles(_ providers: [NSItemProvider]) -> Bool {
        guard let home else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else if let string = item as? String {
                    url = URL(string: string)
                } else {
                    url = nil
                }
                guard let url, url.isFileURL,
                      Self.droppableExtensions.contains(url.pathExtension.lowercased()) else { return }
                Task { @MainActor in
                    home.onOpenRecent(url)
                }
            }
        }
        return true
    }

    private func moveDocumentToTrash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            home?.onRecentAction(.remove(url))
        } catch {
            // Keep history intact if trashing fails (e.g. permissions).
        }
    }

    private var catalogContent: some View {
        layoutContent
            .onAppear {
                recentIDs = TemplateLibrary.recentIDs
                rebuildResults()
                focus = searchRequest == 0 ? .grid : .search
            }
            .onChange(of: query) { _, _ in rebuildResults() }
            .onChange(of: category) { _, _ in rebuildResults() }
            .onChange(of: skeleton) { _, _ in rebuildResults() }
            .onChange(of: page) { _, _ in rebuildResults() }
            .onChange(of: recentIDs) { _, _ in rebuildResults() }
            .onChange(of: favoriteTemplates) { _, _ in rebuildResults() }
            .onChange(of: favoriteDocuments) { _, _ in repairSelection() }
            .onChange(of: home?.recentDocuments ?? []) { _, _ in repairSelection() }
            .onChange(of: selection) { _, next in
                sheetIndex = 0
                previewZoom = 1
                if recentPreviewRequest?.documentID != next { recentPreviewRequest = nil }
            }
            .onChange(of: sheetIndex) { _, _ in
                previewZoomContinuous = false
                previewZoom = 1
            }
    }

    private var navigationContent: some View {
        catalogContent
            .onChange(of: searchRequest) { _, _ in
                if renameURL == nil, recentPreview == nil, !showLargePreview { focus = .search }
            }
            .onChange(of: home?.initialSection ?? "templates") { _, _ in applyHomeSection() }
            .onChange(of: home?.navigationRequest ?? 0) { _, _ in applyHomeSection() }
            .onReceive(NotificationCenter.default.publisher(for: GalleryHomeContext.documentRenamed)) { notification in
                guard let oldPath = notification.userInfo?["oldPath"] as? String,
                      let newPath = notification.userInfo?["newPath"] as? String else { return }
                if favoriteDocuments.remove(oldPath) != nil { favoriteDocuments.insert(newPath) }
                if selection == "recent:" + oldPath { selection = "recent:" + newPath }
            }
    }

    private var header: some View {
        HStack(spacing: MindMapTheme.Spacing.lg) {
            Text(pageTitle)
                .font(.system(size: 28, weight: .semibold))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: MindMapTheme.Spacing.md)
            HStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(.search).foregroundStyle(MindMapTheme.secondaryText)
                TextField(searchPlaceholder, text: $query)
                    .font(MindMapTheme.Typography.control)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .search)
                    .onSubmit { focus = .grid }
                    .onExitCommand {
                        if query.isEmpty { focus = .grid }
                        else { query = "" }
                    }
                    .accessibilityLabel(searchPlaceholder)
                if !query.isEmpty {
                    Button { query = ""; focus = .search } label: {
                        MindMapIcon(.close, size: 16)
                            .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                                   height: MindMapTheme.Metrics.minimumHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MindMapPressStyle())
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .help(zh ? "清除搜索" : "Clear search")
                    .accessibilityLabel(zh ? "清除搜索" : "Clear search")
                }
            }
            .padding(.horizontal, MindMapTheme.Spacing.md)
            .frame(width: 208, height: 30)
            .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(focus == .search ? MindMapTheme.selection : MindMapTheme.border,
                                  lineWidth: focus == .search ? MindMapTheme.Stroke.border : hairline)
            }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: focus == .search)
            .snapshotGeometry("gallery.search")
            if let home {
                Button(zh ? "打开…" : "Open…", action: home.onOpen)
                    .buttonStyle(GalleryControlStyle(bordered: true))
                    .snapshotGeometry("home.open")
                Button(action: onBlank) {
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        MindMapIcon(.plus, size: 14)
                        Text(zh ? "新建空白脑图" : "New Blank Map").fontWeight(.medium)
                    }
                }
                .buttonStyle(GalleryControlStyle(prominent: true))
                .help(zh ? "新建空白思维导图 (⇧⌘N)" : "Create a new blank mind map (⇧⌘N)")
                .snapshotGeometry("home.header.new")
            }
            if canClose {
                GalleryIconButton(icon: home == nil ? .close : .arrowRight,
                                  title: home == nil ? (zh ? "关闭模板库" : "Close Template Library") : (zh ? "返回 " : "Return to ") + (home?.resumeTitle ?? (zh ? "文档" : "Document")),
                                  action: closeGallery)
                    .snapshotGeometry(home == nil ? "gallery.close" : "home.resume")
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.xxl)
        .padding(.vertical, MindMapTheme.Spacing.xl)
        .background(MindMapTheme.panel)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if home != nil {
                        navigationRow(.recent, title: zh ? "最近使用" : "Recents", icon: .clock, count: recentDocuments.count)
                    }
                    navigationRow(.templates, title: zh ? "模板" : "Templates", icon: .templates, count: entries.count)
                    categoryRow("Structures", label: zh ? "结构" : "Structures", icon: .structure,
                                count: Self.categoryCounts["Structures"] ?? 0)
                    navigationRow(.favorites, title: zh ? "收藏" : "Favorites", icon: .star,
                                  count: favoriteTemplates.count + (home == nil ? 0 : favoriteDocuments.count))
                    if page == .templates {
                        GalleryHairline().padding(.vertical, MindMapTheme.Spacing.md)
                        Text(zh ? "分类合集" : "Collections")
                            .font(MindMapTheme.Typography.section)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .padding(.horizontal, MindMapTheme.Spacing.md)
                            .padding(.bottom, MindMapTheme.Spacing.sm)
                        categoryRow(Self.recentCategory, label: localizedCategory(Self.recentCategory),
                                    icon: .timer, count: recentIDs.count)
                        ForEach(categories.filter { $0 != "Structures" }, id: \.self) { item in
                            categoryRow(item, label: localizedCategory(item), icon: categoryIcon(item),
                                        count: Self.categoryCounts[item] ?? 0)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            VStack(spacing: 2) {
                GalleryHairline().padding(.bottom, MindMapTheme.Spacing.sm)
                GallerySidebarRow(title: zh ? "新建思维导图" : "New Mind Map", icon: .plusSquare, selected: false,
                                  action: onBlank)
                    .help(zh ? "新建思维导图" : "Create a new mind map")
                    .snapshotGeometry("gallery.blank")
                if let home {
                    GallerySidebarRow(title: zh ? "打开本地文件…" : "Open Local File…", icon: .folder, selected: false,
                                      action: home.onOpen)
                        .snapshotGeometry("home.sidebar.open")
                }
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.md)
        .padding(.top, MindMapTheme.Spacing.xl)
        .padding(.bottom, MindMapTheme.Spacing.md)
        .frame(maxHeight: .infinity)
        .background(MindMapTheme.chrome)
    }

    private func navigationRow(_ value: Page, title: String, icon: MindMapIcon.Name, count: Int) -> some View {
        GallerySidebarRow(title: title, icon: icon, count: count,
                          selected: page == value && (value != .templates || category == nil)) {
            showPage(value)
        }
        .snapshotGeometry("gallery.section." + value.rawValue)
        .snapshotGeometry(value == .templates ? "gallery.category.all" : "gallery.navigation." + value.rawValue)
    }

    private func categoryRow(_ value: String?, label: String, icon: MindMapIcon.Name, count: Int) -> some View {
        GallerySidebarRow(title: label, icon: icon, count: count,
                          selected: page == .templates && category == value) {
            page = .templates
            category = value
            focus = .grid
        }
        .snapshotGeometry("gallery.category." + (value ?? "all").lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private func categoryIcon(_ value: String) -> MindMapIcon.Name {
        switch value.lowercased() {
        case "structures", "structure starters", "starters": .structure
        case "ideation": .callout
        case "product": .document
        case "strategy": .focus
        case "projects": .calendar
        case "learning": .notes
        case "personal": .person
        case "operations": .settings
        case "teams": .relationship
        default: .folder
        }
    }

    private var filterBar: some View {
        HStack(spacing: MindMapTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                if page == .templates && category != "Structures" {
                    Text(category.map(localizedCategory) ?? (zh ? "全部模板" : "All templates"))
                        .font(MindMapTheme.Typography.heading)
                        .lineLimit(1)
                }
                Text(page == .recent && filteredRecent.isEmpty ? (zh ? "开始新的思维导图" : "Start a new mind map") : resultSummary)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .monospacedDigit()
            }
            .layoutPriority(1)
            Spacer(minLength: MindMapTheme.Spacing.sm)
            if page == .templates && category != "Structures" {
                GalleryStructureFilter(selection: $skeleton,
                                       palette: ThemePalette.lookup(selected?.descriptor.theme ?? ""))
                    .frame(maxWidth: 200, alignment: .trailing)
                    .snapshotGeometry("gallery.structure-filter")
            } else if page != .templates && home != nil {
                Picker(zh ? "排序方式" : "Sort documents", selection: $sortByName) {
                    Text(zh ? "最近打开" : "Recently Opened").tag(false)
                    Text(zh ? "名称" : "Name").tag(true)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 148)
                .help(zh ? "排序本地思维导图" : "Sort local mind maps")
                HStack(spacing: 2) {
                    GalleryIconButton(icon: .gridView, title: zh ? "网格视图" : "Grid view",
                                      selected: recentViewMode == .grid) {
                        withAnimation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: quietMotion)) {
                            recentViewMode = .grid
                        }
                    }
                    .snapshotGeometry("gallery.view.grid")
                    GalleryIconButton(icon: .listView, title: zh ? "列表视图" : "List view",
                                      selected: recentViewMode == .list) {
                        withAnimation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: quietMotion)) {
                            recentViewMode = .list
                        }
                    }
                    .snapshotGeometry("gallery.view.list")
                }
            }
            if page == .templates {
                GalleryIconButton(icon: largerCards ? .templates : .grid,
                                  title: largerCards ? (zh ? "显示更多卡片" : "Show more cards") : (zh ? "显示更大卡片" : "Show larger cards"),
                                  selected: largerCards) {
                    withAnimation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: quietMotion)) {
                        largerCards.toggle()
                    }
                }
                .snapshotGeometry("gallery.card-size")
            }
            if page != .recent {
                GalleryIconButton(icon: .sidebar, title: showDetails ? (zh ? "隐藏详情" : "Hide details") : (zh ? "显示模板详情" : "Show template details"),
                                  selected: showDetails) {
                    showDetails.toggle()
                }
                .snapshotGeometry("gallery.details-toggle")
                .disabled(selected == nil)
            }
            if skeleton != nil || !query.isEmpty {
                GalleryIconButton(icon: .reset, title: zh ? "重置筛选" : "Reset filters") {
                    skeleton = nil
                    query = ""
                }
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.xxl)
        .padding(.top, MindMapTheme.Spacing.xs)
        .padding(.bottom, MindMapTheme.Spacing.sm)
        .background(MindMapTheme.panel)
    }

    private var resultSummary: String {
        let count = filtered.count + filteredRecent.count
        if zh {
            let noun = page == .templates
                ? (category == "Structures" ? "个结构" : "个模板")
                : page == .recent ? "份思维导图" : "项"
            return "共 \(count) \(noun)"
        }
        let noun = page == .templates
            ? (category == "Structures" ? "structure" : "template")
            : page == .recent ? "mind map" : "item"
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    @ViewBuilder
    private func pageGrid(width: CGFloat) -> some View {
        if home == nil {
            grid(width: width)
        } else {
            // A section change keeps the same scroll/focus host. Stable card IDs
            // can then reflow instead of rebuilding the complete gallery.
            let section = page == .recent ? "recent" : page == .favorites ? "favorites" :
                category == "Structures" ? "structures" : "templates"
            grid(width: width)
                .background {
                    // Only the recorder marker changes identity. Its old name
                    // must disappear without replacing the scroll/focus host.
                    Color.clear
                        .snapshotGeometry("home.page." + section)
                        .id(section)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
    }

    private func grid(width: CGFloat) -> some View {
        // Give the live map previews the same generous scale as the desktop
        // gallery. Include gaps when deciding how many readable cards will fit.
        let columnSpacing: CGFloat = 22
        let minimumCardWidth: CGFloat = largerCards ? 420 : 320
        let usableWidth = max(0, width - MindMapTheme.Spacing.xxl * 2)
        let columns = max(1, Int((usableWidth + columnSpacing) / (minimumCardWidth + columnSpacing)))
        let layout = Array(repeating: GridItem(.flexible(), spacing: columnSpacing, alignment: .top), count: columns)
        let results = filtered
        let documents = filteredRecent
        let showsNewMap = home != nil && page == .recent && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let resultIDs = documents.map(Self.documentID) + results.map(\.id)
        return ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    if results.isEmpty && documents.isEmpty && !showsNewMap {
                        emptyResults.transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 26) {
                            if !documents.isEmpty || showsNewMap {
                                if page == .favorites { gridHeading(zh ? "思维导图" : "Mind maps", icon: .document) }
                                if recentViewMode == .list {
                                    VStack(spacing: 2) {
                                        HStack(spacing: MindMapTheme.Spacing.md) {
                                            Text(zh ? "名称" : "Name")
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.leading, 60)
                                            Text(zh ? "大小" : "Size")
                                                .frame(width: 68, alignment: .trailing)
                                            Text(zh ? "修改时间" : "Modified")
                                                .frame(width: 140, alignment: .trailing)
                                        }
                                        .font(MindMapTheme.Typography.section)
                                        .foregroundStyle(MindMapTheme.secondaryText)
                                        .padding(.horizontal, MindMapTheme.Spacing.md)
                                        .padding(.bottom, MindMapTheme.Spacing.xs)
                                        GalleryHairline()
                                        ForEach(documents, id: \.self) { url in
                                            recentRow(url)
                                                .id(Self.documentID(url))
                                                .transition(.opacity)
                                        }
                                    }
                                    if showsNewMap && documents.isEmpty {
                                        Text(zh ? "最近打开的思维导图会显示在这里。将 .xmind、.json、.md、.mmd 或 .opml 文件拖到此处即可打开。" : "Your recently opened mind maps will appear here. Drag a .xmind, .json, .md, .mmd, or .opml file here to open it.")
                                            .font(MindMapTheme.Typography.control)
                                            .foregroundStyle(MindMapTheme.secondaryText)
                                            .padding(.top, MindMapTheme.Spacing.md)
                                            .snapshotGeometry("gallery.empty")
                                    }
                                } else {
                                    LazyVGrid(columns: layout, alignment: .leading, spacing: 26) {
                                        if showsNewMap { newMapCard }
                                        ForEach(documents, id: \.self) { url in
                                            recentCard(url)
                                                .id(Self.documentID(url))
                                                .transition(.opacity)
                                        }
                                    }
                                    if showsNewMap && documents.isEmpty {
                                        Text(zh ? "最近打开的思维导图会显示在这里。" : "Your recently opened mind maps will appear here.")
                                            .font(MindMapTheme.Typography.control)
                                            .foregroundStyle(MindMapTheme.secondaryText)
                                            .snapshotGeometry("gallery.empty")
                                    }
                                }
                            }
                            if !results.isEmpty {
                                if page == .favorites { gridHeading(zh ? "模板" : "Templates", icon: .templates) }
                                LazyVGrid(columns: layout, alignment: .leading, spacing: 26) {
                                    ForEach(results) { entry in
                                        templateCard(entry)
                                            .id(entry.id)
                                            .transition(.opacity)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, MindMapTheme.Spacing.xxl)
                        .padding(.top, MindMapTheme.Spacing.sm)
                        .padding(.bottom, MindMapTheme.Spacing.xxl)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .animation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: quietMotion), value: resultIDs)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .grid)
            .onKeyPress(phases: [.down, .repeat]) { key in
                handleKey(key, columns: (page == .recent && recentViewMode == .list) ? 1 : columns)
            }
            .onChange(of: selection) { _, id in
                guard let id else { return }
                withAnimation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: quietMotion)) {
                    proxy.scrollTo(id)
                }
            }
        }
        .background(MindMapTheme.panel)
    }

    private var newMapCard: some View {
        Button(action: onBlank) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    MindMapTheme.controlFill.opacity(0.45)
                    MindMapIcon(.plus, size: 34)
                        .foregroundStyle(MindMapTheme.secondaryText.opacity(0.55))
                }
                .aspectRatio(1.62, contentMode: .fit)
                .clipped()
                GalleryHairline()
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                    Text(zh ? "新建思维导图" : "New Mind Map")
                        .font(MindMapTheme.Typography.control.weight(.medium))
                        .foregroundStyle(MindMapTheme.primaryText)
                        .lineLimit(1)
                    HStack(spacing: MindMapTheme.Spacing.xxs) {
                        MindMapIcon(.plusSquare, size: 12)
                        Text(zh ? "空白脑图" : "Blank map")
                            .lineLimit(1)
                        Spacer(minLength: MindMapTheme.Spacing.xs)
                        Text("⇧⌘N")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                }
                .padding(MindMapTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MindMapTheme.panel)
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous))
        }
        .buttonStyle(GalleryCardStyle(selected: false))
        .help(zh ? "新建思维导图 (⇧⌘N)" : "New Mind Map (⇧⌘N)")
        .accessibilityLabel(zh ? "新建思维导图" : "New Mind Map")
        .accessibilityIdentifier("home.new-map")
        .snapshotGeometry("home.new-map")
    }

    private func gridHeading(_ title: String, icon: MindMapIcon.Name) -> some View {
        HStack(spacing: MindMapTheme.Spacing.sm) {
            MindMapIcon(icon, size: 16)
            Text(title).font(MindMapTheme.Typography.section)
        }
        .foregroundStyle(MindMapTheme.secondaryText)
        .accessibilityAddTraits(.isHeader)
    }

    private func recentCard(_ url: URL) -> some View {
        GalleryRecentDocumentCard(
            url: url,
            selected: selection == Self.documentID(url),
            favorite: favoriteDocuments.contains(url.standardizedFileURL.path),
            keyboardPreviewEnabled: focus == .grid && !overlayPresented,
            previewRequest: recentPreviewRequest,
            isPreviewRequestCurrent: { requestID in
                guard let request = recentPreviewRequest,
                      request.id == requestID,
                      request.url.standardizedFileURL == url.standardizedFileURL,
                      selection == request.documentID,
                      selectedRecent?.standardizedFileURL == url.standardizedFileURL,
                      focus == .grid, !overlayPresented else { return false }
                return true
            },
            onSelect: { selection = Self.documentID(url); focus = .grid },
            onOpen: { home?.onOpenRecent(url) },
            onPreview: { url, preview in
                recentPreviewRequest = nil
                recentPreviewZoom = 1
                recentPreview = (url, preview)
                focus = nil
            },
            onFavorite: { toggleFavoriteDocument(url) },
            onRename: {
                renameName = url.deletingPathExtension().lastPathComponent
                renameURL = url
            },
            onAction: { home?.onRecentAction($0) },
            onTrash: { trashTargetURL = url }
        )
        .snapshotGeometry("home.document." + url.standardizedFileURL.path)
    }

    private func recentRow(_ url: URL) -> some View {
        GalleryRecentDocumentRow(
            url: url,
            selected: selection == Self.documentID(url),
            favorite: favoriteDocuments.contains(url.standardizedFileURL.path),
            keyboardPreviewEnabled: focus == .grid && !overlayPresented,
            previewRequest: recentPreviewRequest,
            isPreviewRequestCurrent: { requestID in
                guard let request = recentPreviewRequest,
                      request.id == requestID,
                      request.url.standardizedFileURL == url.standardizedFileURL,
                      selection == request.documentID,
                      selectedRecent?.standardizedFileURL == url.standardizedFileURL,
                      focus == .grid, !overlayPresented else { return false }
                return true
            },
            onSelect: { selection = Self.documentID(url); focus = .grid },
            onOpen: { home?.onOpenRecent(url) },
            onPreview: { url, preview in
                recentPreviewRequest = nil
                recentPreviewZoom = 1
                recentPreview = (url, preview)
                focus = nil
            },
            onFavorite: { toggleFavoriteDocument(url) },
            onRename: {
                renameName = url.deletingPathExtension().lastPathComponent
                renameURL = url
            },
            onAction: { home?.onRecentAction($0) },
            onTrash: { trashTargetURL = url }
        )
        .snapshotGeometry("home.document." + url.standardizedFileURL.path)
    }

    private var emptyResults: some View {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || skeleton != nil
        let title = searching ? (zh ? "未找到结果" : "No results found") : page == .recent ? (zh ? "暂无最近思维导图" : "No recent mind maps") :
            page == .favorites ? (zh ? "暂无收藏" : "No favorites yet") : category == Self.recentCategory ? (zh ? "暂无最近使用的模板" : "No recent templates") : (zh ? "未找到模板" : "No templates found")
        let message = searching ? (zh ? "请尝试其他关键词或结构筛选。" : "Try a different search or structure.") :
            page == .recent ? (zh ? "打开本地文件或开始一份新的思维导图。" : "Open a local file or start a new mind map.") :
            page == .favorites ? (zh ? "可通过右键菜单将思维导图或模板加入收藏。" : "Add mind maps and templates to Favorites from their menus.") :
            category == Self.recentCategory ? (zh ? "你使用过的模板会显示在这里。" : "Templates you create will appear here.") : (zh ? "请选择其他分类继续浏览。" : "Choose another category to explore.")
        return VStack(spacing: MindMapTheme.Spacing.md) {
            MindMapIcon(searching ? .search : page == .favorites ? .star : page == .recent ? .document : .timer, size: 32)
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(width: 64, height: 64)
                .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous))
            Text(title).font(MindMapTheme.Typography.heading)
            Text(message)
                .font(MindMapTheme.Typography.control)
                .foregroundStyle(MindMapTheme.secondaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: MindMapTheme.Spacing.sm) {
                if searching {
                    Button(zh ? "清除筛选" : "Clear Filters") { query = ""; skeleton = nil }
                        .buttonStyle(GalleryControlStyle(bordered: true))
                }
                if let home, page == .recent, !searching {
                    Button(zh ? "打开本地文件…" : "Open Local File…", action: home.onOpen)
                        .buttonStyle(GalleryControlStyle(bordered: true))
                }
                Button(zh ? "浏览模板" : "Browse Templates") { query = ""; showPage(.templates) }
                    .buttonStyle(GalleryControlStyle(bordered: true))
            }
            .padding(.top, MindMapTheme.Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, MindMapTheme.Spacing.xxl)
        .padding(.vertical, 64)
        .snapshotGeometry("gallery.empty")
    }

    private func templateCard(_ entry: GalleryEntry) -> some View {
        let active = selection == entry.id
        let favorite = favoriteTemplates.contains(entry.id)
        return Button {
            selection = entry.id
            focus = .grid
            if home != nil { create(entry) }
        } label: {
            VStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    if let sheet = entry.preview(at: 0) { GalleryMap(preview: sheet) }
                    else { MindMapTheme.panel }
                    HStack(spacing: MindMapTheme.Spacing.xs) {
                        if favorite {
                            MindMapIcon(.star, size: 14)
                                .foregroundStyle(MindMapTheme.brandAccent)
                                .padding(MindMapTheme.Spacing.xs)
                                .background(MindMapTheme.panel.opacity(0.94), in: Circle())
                        }
                        if entry.sheetCount > 1 {
                            HStack(spacing: MindMapTheme.Spacing.xxs) {
                                MindMapIcon(.sheets, size: 12)
                                Text("\(entry.sheetCount)").font(MindMapTheme.Typography.caption).monospacedDigit()
                            }
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .padding(.horizontal, MindMapTheme.Spacing.xs)
                            .padding(.vertical, MindMapTheme.Spacing.xxs)
                            .background(MindMapTheme.panel.opacity(0.94), in: Capsule())
                        }
                    }
                    .padding(MindMapTheme.Spacing.sm)
                    .accessibilityHidden(true)
                }
                .aspectRatio(1.62, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(active ? MindMapTheme.selection : MindMapTheme.border.opacity(0.65),
                                      lineWidth: active ? 1.5 : hairline)
                }
                .shadow(color: MindMapTheme.shadow, radius: 4, y: 2)
                Text(entry.descriptor.name)
                    .font(.system(size: 13))
                    .foregroundStyle(active ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, home == nil ? 4 : 30)
            }
            .padding(3)
        }
        .buttonStyle(NativeActionButtonStyle(
            identifier: "template-\(entry.id)", title: entry.descriptor.name,
            kind: .plain, selected: active,
            doubleAction: home == nil ? { create(entry) } : nil,
            menuItems: [
                .init(title: zh ? "创建脑图" : "Create Map", action: { create(entry) }),
                .init(title: zh ? "预览" : "Preview", action: { selection = entry.id; showLargePreview = true }),
                .init(title: favorite ? (zh ? "取消收藏" : "Remove from Favorites") : (zh ? "加入收藏" : "Add to Favorites"),
                      action: { toggleFavoriteTemplate(entry.id) })
            ]))
        // Keep the main card's native action separate from the preview control.
        .accessibilityIdentifier("template-\(entry.id)")
        .snapshotGeometry("gallery.card.\(entry.id)")
        .help(entry.descriptor.name + "\n" + entry.descriptor.subtitle)
        .accessibilityLabel(entry.descriptor.name)
        .accessibilityValue("\(entry.descriptor.skeleton.title), \(entry.topics) topics, \(entry.sheetCount) sheets\(favorite ? ", favorite" : "")")
        .accessibilityHint(home == nil ? "Select to preview. Double-click to create a new workbook." :
                           "Click to create a new mind map. Use the Preview button to explore first.")
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .accessibilityAction(named: Text("Create Workbook")) { create(entry) }
        .accessibilityAction(named: Text(favorite ? "Remove from Favorites" : "Add to Favorites")) {
            toggleFavoriteTemplate(entry.id)
        }
        .overlay(alignment: .bottomTrailing) {
            if home != nil {
                GalleryIconButton(icon: .eye, title: "Preview " + entry.descriptor.name) {
                    selection = entry.id
                    showLargePreview = true
                    focus = nil
                }
                .padding(.trailing, MindMapTheme.Spacing.xxs)
                .padding(.bottom, MindMapTheme.Spacing.xxs)
                .accessibilityIdentifier("template-preview-\(entry.id)")
                .snapshotGeometry("gallery.card.preview." + entry.id)
            }
        }
        .contextMenu {
            Button(zh ? "创建脑图" : "Create Map") { create(entry) }
            Button(zh ? "预览" : "Preview") { selection = entry.id; showLargePreview = true }
            Divider()
            Button(favorite ? (zh ? "取消收藏" : "Remove from Favorites") : (zh ? "加入收藏" : "Add to Favorites")) {
                toggleFavoriteTemplate(entry.id)
            }
        }
    }

    private var detailPanel: some View {
        ScrollView {
            if let entry = selected, let preview = entry.preview(at: sheetIndex) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                    Text(zh ? "预览" : "PREVIEW")
                        .font(MindMapTheme.Typography.section)
                        .tracking(0.7)
                        .foregroundStyle(MindMapTheme.secondaryText)
                    previewPanel(entry, height: 180)
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                        Text(entry.descriptor.name).font(MindMapTheme.Typography.heading)
                        Text(entry.descriptor.subtitle)
                            .font(MindMapTheme.Typography.control)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    GalleryHairline()
                    metadataRow(zh ? "结构" : "Structure", value: preview.sheet.skeleton.title, icon: .structure)
                    Text(preview.sheet.skeleton.explanation)
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    metadataRow(zh ? "主题" : "Theme", value: preview.palette.name, icon: .palette)
                    metadataRow(zh ? "节点数" : "Topics", value: "\(preview.sheet.allTopics.count)", icon: .outline)
                    metadataRow(zh ? "画布数" : "Sheets", value: "\(entry.sheetCount)", icon: .sheets)
                    GalleryHairline()
                    includedTopics(preview)
                }
                .padding(MindMapTheme.Spacing.lg)
            } else {
                VStack(spacing: MindMapTheme.Spacing.md) {
                    MindMapIcon(.search, size: 28)
                    Text(zh ? "选择模板以预览" : "Select a template to preview").font(MindMapTheme.Typography.control)
                }
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 64)
            }
        }
        .background(MindMapTheme.panel)
    }

    private func includedTopics(_ preview: GallerySheet) -> some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
            HStack {
                Text(zh ? "包含主题" : "INCLUDED TOPICS")
                    .font(MindMapTheme.Typography.section)
                    .foregroundStyle(MindMapTheme.secondaryText)
                Spacer(minLength: MindMapTheme.Spacing.xxs)
                GalleryIconButton(icon: .fit, title: zh ? "打开大图预览" : "Open full preview") { showLargePreview = true }
            }
            Text(preview.sheet.root.displayTitle)
                .font(MindMapTheme.Typography.control.weight(.medium))
                .lineLimit(2)
            ForEach(Array(preview.sheet.root.children.prefix(6))) { topic in
                HStack(alignment: .firstTextBaseline, spacing: MindMapTheme.Spacing.xs) {
                    Circle().fill(galleryColor(preview.palette.branches.first, fallback: MindMapTheme.accent))
                        .frame(width: 5, height: 5)
                    Text(topic.displayTitle).font(MindMapTheme.Typography.control).lineLimit(2)
                    Spacer(minLength: MindMapTheme.Spacing.xxs)
                    if !topic.children.isEmpty {
                        Text("\(topic.children.count)")
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText)
                    }
                }
            }
            if preview.sheet.root.children.count > 6 {
                Text("+ \(preview.sheet.root.children.count - 6) more branches")
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
        }
    }

    private func previewPanel(_ entry: GalleryEntry, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
            if let preview = entry.preview(at: sheetIndex) {
                ZStack(alignment: .bottomTrailing) {
                    GalleryMap(preview: preview, detailed: true)
                        .id(preview.sheet.id)
                        .transition(.opacity)
                    GalleryIconButton(icon: .fit, title: "Open larger preview") {
                        showLargePreview = true
                    }
                    .background(MindMapTheme.panel.opacity(0.94),
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                    .padding(MindMapTheme.Spacing.sm)
                }
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous)
                        .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                }
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion), value: preview.sheet.id)
                if entry.sheetCount > 1 { sheetPicker(entry) }
            }
        }
    }

    private func sheetPicker(_ entry: GalleryEntry) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: MindMapTheme.Spacing.xxs) {
                ForEach(Array(entry.sheetTitles.enumerated()), id: \.offset) { index, title in
                    Button {
                        guard sheetIndex != index else { return }
                        previewZoomContinuous = false
                        previewZoom = 1
                        sheetIndex = index
                    } label: {
                        HStack(spacing: MindMapTheme.Spacing.xs) {
                            MindMapIcon(.sheets, size: 16)
                            Text(title).lineLimit(1)
                        }
                    }
                    .buttonStyle(GalleryControlStyle(selected: index == sheetIndex))
                    .accessibilityAddTraits(index == sheetIndex ? [.isSelected] : [])
                    .help(title)
                }
            }
        }
    }

    private func metadataRow(_ label: String, value: String, icon: MindMapIcon.Name) -> some View {
        HStack(spacing: MindMapTheme.Spacing.sm) {
            MindMapIcon(icon, size: 18).foregroundStyle(MindMapTheme.secondaryText)
            Text(label).foregroundStyle(MindMapTheme.secondaryText)
            Spacer(minLength: MindMapTheme.Spacing.xxs)
            Text(value).fontWeight(.medium).lineLimit(1)
        }
        .font(MindMapTheme.Typography.control)
    }

    private var compactDetails: some View {
        VStack(spacing: 0) {
            if let entry = selected {
                GalleryHairline()
                HStack(spacing: MindMapTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        Text(entry.descriptor.name).font(MindMapTheme.Typography.control.weight(.medium))
                        Text(entry.descriptor.subtitle)
                            .font(MindMapTheme.Typography.caption)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .lineLimit(2)
                    }
                    Spacer(minLength: MindMapTheme.Spacing.xs)
                    Button { showLargePreview = true } label: {
                        Label { Text(zh ? "预览" : "Preview") } icon: { MindMapIcon(.fit, size: 18) }
                    }
                    .buttonStyle(GalleryControlStyle(bordered: true))
                }
                .padding(.horizontal, MindMapTheme.Spacing.xxl)
                .padding(.vertical, MindMapTheme.Spacing.md)
                .background(MindMapTheme.panel)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            if let url = selectedRecent {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(MindMapTheme.Typography.control.weight(.medium))
                        .lineLimit(1)
                    Text(url.deletingLastPathComponent().path)
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else if let entry = selected {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(entry.descriptor.name)
                        .font(MindMapTheme.Typography.control.weight(.medium))
                        .lineLimit(1)
                    Text(zh ? "\(entry.topics) 个主题 · \(entry.sheetCount) 张画布" : "\(entry.topics) topics · \(entry.sheetCount) sheet\(entry.sheetCount == 1 ? "" : "s")")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .monospacedDigit()
                }
                Button { showLargePreview = true } label: {
                    Label { Text(zh ? "预览" : "Preview") } icon: { MindMapIcon(.fit, size: 18) }
                }
                .buttonStyle(GalleryControlStyle())
                .help(zh ? "打开全屏脑图预览 (Space)" : "Open the full map preview (Space)")
                .snapshotGeometry("gallery.preview")
            } else {
                Text(page == .recent ? (zh ? "选择一份思维导图" : "Select a mind map") : (zh ? "选择一个模板" : "Select a template"))
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
            if selected != nil || selectedRecent != nil {
                GalleryIconButton(icon: .star,
                                  title: selectedIsFavorite ? (zh ? "取消收藏" : "Remove from Favorites") : (zh ? "加入收藏" : "Add to Favorites"),
                                  selected: selectedIsFavorite,
                                  action: toggleSelectedFavorite)
                    .snapshotGeometry("gallery.favorite")
            }
            Spacer(minLength: MindMapTheme.Spacing.md)
            Button(zh ? "空白脑图" : "Blank Map", action: onBlank)
                .buttonStyle(GalleryControlStyle(bordered: true))
                .snapshotGeometry("gallery.footer.blank")
            if let url = selectedRecent {
                Button {
                    home?.onOpenRecent(url)
                } label: {
                    HStack(spacing: MindMapTheme.Spacing.sm) {
                        Text(zh ? "打开脑图" : "Open Map").fontWeight(.medium)
                        MindMapIcon(.arrowRight, size: 18)
                    }
                }
                .buttonStyle(GalleryControlStyle(prominent: true))
                .help(zh ? "打开选中的思维导图 (Return)" : "Open selected mind map (Return)")
                .snapshotGeometry("home.document.open")
            } else if let home, page == .recent {
                Button(zh ? "打开本地文件…" : "Open Local File…", action: home.onOpen)
                    .buttonStyle(GalleryControlStyle(prominent: true))
                    .snapshotGeometry("home.footer.open")
            } else {
                Button {
                    if let entry = selected { create(entry) }
                } label: {
                    HStack(spacing: MindMapTheme.Spacing.sm) {
                        Text(zh ? "创建脑图" : "Create Map").fontWeight(.medium)
                        MindMapIcon(.arrowRight, size: 18)
                    }
                }
                .buttonStyle(GalleryControlStyle(prominent: true))
                .disabled(selected == nil)
                .help(zh ? "创建脑图 (Return)" : "Create map (Return)")
                .snapshotGeometry("gallery.create")
            }
        }
        .padding(.horizontal, MindMapTheme.Spacing.xxl)
        .padding(.vertical, MindMapTheme.Spacing.lg)
        .background(MindMapTheme.panel)
    }

    private var galleryOverlay: some View {
        GeometryReader { geometry in
            let margin = geometry.size.height < 600 ? MindMapTheme.Spacing.md : MindMapTheme.Spacing.xxl
            let width = min(980, max(700, geometry.size.width - margin * 2))
            let height = min(720, max(420, geometry.size.height - margin * 2))
            ZStack {
                if overlayPresented {
                    MindMapTheme.shadow.opacity(0.8)
                        .contentShape(Rectangle())
                        .onTapGesture { closeOverlay() }
                        .transition(.opacity)
                        .snapshotGeometry("gallery.overlay")
                    Group {
                        if renameURL != nil {
                            renameEditor
                        } else if let value = recentPreview {
                            recentPreviewPanel(url: value.url, preview: value.sheet)
                                .frame(width: width, height: height)
                        } else {
                            largePreview.frame(width: width, height: height)
                        }
                    }
                    .background(MindMapTheme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.popover, style: .continuous)
                            .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: MindMapTheme.shadow, radius: MindMapTheme.Shadow.radius, y: MindMapTheme.Shadow.y)
                    .transition(quietMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))
                    .onExitCommand { closeOverlay() }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .allowsHitTesting(overlayPresented)
            .accessibilityHidden(!overlayPresented)
            .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: quietMotion),
                       value: overlayPresented)
        }
    }

    private var renameEditor: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
            Text(zh ? "重命名思维导图" : "Rename Mind Map").font(MindMapTheme.Typography.heading)
            TextField(zh ? "名称" : "Name", text: $renameName)
                .font(MindMapTheme.Typography.control)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .rename)
                .onSubmit { commitRename() }
                .accessibilityLabel(zh ? "思维导图文件名" : "Mind map file name")
                .snapshotGeometry("home.rename.name")
            if !validRename && !renameName.isEmpty {
                Text(zh ? "名称不能包含斜杠、冒号或换行符。" : "Use a name without slashes, colons, or line breaks.")
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
            }
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Spacer()
                Button(zh ? "取消" : "Cancel") { closeOverlay() }
                    .buttonStyle(GalleryControlStyle(bordered: true))
                Button(zh ? "重命名" : "Rename") { commitRename() }
                    .buttonStyle(GalleryControlStyle(prominent: true))
                    .disabled(!validRename)
                    .snapshotGeometry("home.rename.confirm")
            }
        }
        .padding(MindMapTheme.Spacing.xxl)
        .frame(width: 380)
        .onAppear { focus = .rename }
        .snapshotGeometry("home.rename")
    }

    private func recentPreviewPanel(url: URL, preview: GallerySheet) -> some View {
        VStack(spacing: MindMapTheme.Spacing.lg) {
            HStack(spacing: MindMapTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(MindMapTheme.Typography.heading)
                        .lineLimit(1)
                    Text(url.deletingLastPathComponent().path)
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: MindMapTheme.Spacing.sm)
                Button(zh ? "完成" : "Done") { closeOverlay() }
                    .buttonStyle(GalleryControlStyle(bordered: true))
                    .keyboardShortcut(.cancelAction)
                    .snapshotGeometry("home.preview.close")
            }
            GalleryZoomViewport(zoom: $recentPreviewZoom, reduceMotion: quietMotion,
                                continuous: recentPreviewZoomContinuous,
                                geometry: GalleryPreviewGeometry(bounds: preview.bounds.insetBy(dx: -8, dy: -8),
                                                                 padding: 20)) {
                GalleryMap(preview: preview, detailed: true)
            }
            .id(preview.sheet.id)
            .frame(minHeight: 180, maxHeight: .infinity)
            .background(galleryColor(preview.sheet.options.background ?? preview.palette.canvas, fallback: .white))
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous)
                    .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel("Mind map preview")
            .accessibilityValue(previewDescription(preview))
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Button { recentPreviewZoom = steppedPreviewZoom(recentPreviewZoom, direction: -1) } label: {
                    MindMapIcon(.minus)
                }
                .buttonStyle(GalleryControlStyle())
                .disabled(recentPreviewZoom <= 1)
                .keyboardShortcut("-", modifiers: .command)
                .help("Zoom out preview (⌘−)")
                .accessibilityLabel("Zoom out preview")
                Slider(value: $recentPreviewZoom, in: 1...4, step: 0.25,
                       onEditingChanged: { recentPreviewZoomContinuous = $0 })
                    .frame(width: 96)
                    .accessibilityLabel("Preview zoom")
                    .accessibilityValue("\(Int((recentPreviewZoom * 100).rounded())) percent of fit")
                Button { recentPreviewZoom = steppedPreviewZoom(recentPreviewZoom, direction: 1) } label: {
                    MindMapIcon(.plus)
                }
                .buttonStyle(GalleryControlStyle())
                .disabled(recentPreviewZoom >= 4)
                .keyboardShortcut("=", modifiers: .command)
                .help("Zoom in preview (⌘+)")
                .accessibilityLabel("Zoom in preview")
                Button(recentPreviewZoom <= 1.001 ? (zh ? "适应" : "Fit") : "\(Int((recentPreviewZoom * 100).rounded()))%") {
                    recentPreviewZoom = 1
                }
                .buttonStyle(GalleryControlStyle(bordered: true))
                .monospacedDigit()
                .keyboardShortcut("0", modifiers: .command)
                .help(zh ? "适应预览 (⌘0)" : "Fit preview (⌘0). Percentages are relative to the fitted preview.")
                .accessibilityLabel(zh ? "适应预览" : "Fit preview")
                .accessibilityValue("\(Int((recentPreviewZoom * 100).rounded())) percent of fit")
                Spacer(minLength: MindMapTheme.Spacing.sm)
                Text(preview.sheet.title)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .lineLimit(1)
                Button(zh ? "打开脑图" : "Open Map") {
                    closeOverlay()
                    home?.onOpenRecent(url)
                }
                .buttonStyle(GalleryControlStyle(prominent: true))
                .snapshotGeometry("home.preview.open")
            }
        }
        .padding(MindMapTheme.Spacing.xl)
        .foregroundStyle(MindMapTheme.primaryText)
        .tint(MindMapTheme.selection)
        .accentColor(MindMapTheme.selection)
        .background(MindMapTheme.panel)
        .onDisappear {
            if recentPreview == nil { recentPreviewZoomContinuous = false }
        }
        .snapshotGeometry("home.preview")
    }

    private var largePreview: some View {
        VStack(spacing: MindMapTheme.Spacing.lg) {
            if let entry = selected, let preview = entry.preview(at: sheetIndex) {
                HStack(spacing: MindMapTheme.Spacing.lg) {
                    VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                        Text(entry.descriptor.name).font(MindMapTheme.Typography.heading)
                        Text(entry.descriptor.subtitle)
                            .font(MindMapTheme.Typography.control)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .lineLimit(2)
                    }
                    Spacer(minLength: MindMapTheme.Spacing.lg)
                    Button(zh ? "完成" : "Done") { closeOverlay() }
                        .buttonStyle(GalleryControlStyle(bordered: true))
                        .keyboardShortcut(.cancelAction)
                }
                GalleryZoomViewport(zoom: $previewZoom, reduceMotion: quietMotion,
                                    continuous: previewZoomContinuous,
                                    geometry: GalleryPreviewGeometry(bounds: preview.bounds.insetBy(dx: -8, dy: -8),
                                                                     padding: 20)) {
                    GalleryMap(preview: preview, detailed: true)
                }
                .id(preview.sheet.id)
                .frame(minHeight: 180, maxHeight: .infinity)
                .background(galleryColor(preview.sheet.options.background ?? preview.palette.canvas, fallback: .white))
                .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous)
                        .strokeBorder(MindMapTheme.border, lineWidth: hairline)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Map preview")
                .accessibilityValue(previewDescription(preview))
                .accessibilityHint("Pinch or use Command plus and Command minus to zoom. Scroll to explore the map.")
                if entry.sheetCount > 1 { sheetPicker(entry) }
                HStack(spacing: MindMapTheme.Spacing.sm) {
                    Button { stepPreviewZoom(-1) } label: { MindMapIcon(.minus) }
                        .buttonStyle(GalleryControlStyle())
                        .disabled(previewZoom <= 1)
                        .keyboardShortcut("-", modifiers: .command)
                        .help("Zoom out preview (⌘−)")
                        .accessibilityLabel("Zoom out preview")
                    Slider(value: $previewZoom, in: 1...4, step: 0.25,
                           onEditingChanged: { previewZoomContinuous = $0 })
                        .frame(width: 96)
                        .accessibilityLabel("Preview zoom")
                        .accessibilityValue("\(Int((previewZoom * 100).rounded())) percent of fit")
                    Button { stepPreviewZoom(1) } label: { MindMapIcon(.plus) }
                        .buttonStyle(GalleryControlStyle())
                        .disabled(previewZoom >= 4)
                        .keyboardShortcut("=", modifiers: .command)
                        .help("Zoom in preview (⌘+)")
                        .accessibilityLabel("Zoom in preview")
                    Button(previewZoom <= 1.001 ? (zh ? "适应" : "Fit") : "\(Int((previewZoom * 100).rounded()))%") {
                        previewZoom = 1
                    }
                    .monospacedDigit()
                    .buttonStyle(GalleryControlStyle(bordered: true))
                    .keyboardShortcut("0", modifiers: .command)
                    .help(zh ? "适应预览 (⌘0)" : "Fit preview (⌘0). Percentages are relative to the fitted preview.")
                    .accessibilityLabel(zh ? "适应预览" : "Fit preview")
                    .accessibilityValue("\(Int((previewZoom * 100).rounded())) percent of fit")
                    Spacer(minLength: MindMapTheme.Spacing.sm)
                    Text(zh ? "\(preview.sheet.allTopics.count) 个主题 · \(preview.sheet.title)" : "\(preview.sheet.allTopics.count) topics · \(preview.sheet.title)")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        closeOverlay()
                        create(entry)
                    } label: {
                        Label { Text(zh ? "创建脑图" : "Create Map") } icon: { MindMapIcon(.arrowRight, size: 18) }
                    }
                    .buttonStyle(GalleryControlStyle(prominent: true))
                }
            }
        }
        .padding(MindMapTheme.Spacing.xl)
        .frame(minWidth: 700, idealWidth: 850, minHeight: 420, idealHeight: 580)
        .foregroundStyle(MindMapTheme.primaryText)
        .tint(MindMapTheme.selection)
        .accentColor(MindMapTheme.selection)
        .background(MindMapTheme.panel)
        .onExitCommand { closeOverlay() }
        .onDisappear {
            if !showLargePreview { previewZoomContinuous = false }
        }
    }

    private func previewDescription(_ preview: GallerySheet) -> String {
        let branches = preview.sheet.root.children.prefix(6).map(\.displayTitle).joined(separator: ", ")
        let summary = "\(preview.sheet.title). \(preview.sheet.skeleton.title). \(preview.sheet.allTopics.count) topics. Central topic: \(preview.sheet.root.displayTitle)."
        return branches.isEmpty ? summary : summary + " Main branches: " + branches + "."
    }

    private func stepPreviewZoom(_ direction: Int) {
        previewZoom = steppedPreviewZoom(previewZoom, direction: direction)
    }

    private func steppedPreviewZoom(_ zoom: Double, direction: Int) -> Double {
        let stops: [Double] = [1, 1.25, 1.5, 2, 3, 4]
        if direction > 0 {
            return stops.first(where: { $0 > zoom + 0.001 }) ?? 4
        }
        return stops.last(where: { $0 < zoom - 0.001 }) ?? 1
    }

    private func applyHomeSection() {
        guard let home else { return }
        switch home.initialSection {
        case "favorites": page = .favorites; category = nil
        case "structures": page = .templates; category = "Structures"
        case "templates": page = .templates; category = nil
        default: page = .recent; category = nil
        }
        query = ""
        skeleton = nil
        showLargePreview = false
        recentPreview = nil
        renameURL = nil
        focus = .grid
        rebuildResults()
    }

    private func showPage(_ next: Page) {
        withAnimation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion)) {
            page = next
            category = nil
            skeleton = nil
            if next == .recent { showDetails = false }
        }
        focus = .grid
    }

    private func rebuildResults() {
        guard page != .recent else {
            filtered = []
            repairSelection()
            return
        }
        let recent = page == .templates && category == Self.recentCategory
        var values = TemplateLibrary.search(
            category: page == .templates && !recent ? category : nil,
            query: query, skeleton: page == .templates ? skeleton : nil
        ).map { GalleryEntry(descriptor: $0) }
        if recent {
            let lookup = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            values = recentIDs.compactMap { lookup[$0] }
        } else if page == .favorites {
            values = values.filter { favoriteTemplates.contains($0.id) }
        } else if category == nil, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, skeleton == nil {
            values = Self.ordered(values)
        }
        filtered = values
        repairSelection()
    }

    private func repairSelection() {
        let ids = gridIDs
        if let selection, ids.contains(selection) { return }
        selection = ids.first
        sheetIndex = 0
    }

    private var selectedIsFavorite: Bool {
        if let url = selectedRecent { return favoriteDocuments.contains(url.standardizedFileURL.path) }
        if let entry = selected { return favoriteTemplates.contains(entry.id) }
        return false
    }

    private func toggleFavoriteTemplate(_ id: String) {
        if !favoriteTemplates.insert(id).inserted { favoriteTemplates.remove(id) }
        GalleryFavorites.saveTemplateIDs(favoriteTemplates)
    }

    private func toggleFavoriteDocument(_ url: URL) {
        let path = url.standardizedFileURL.path
        if !favoriteDocuments.insert(path).inserted { favoriteDocuments.remove(path) }
        GalleryFavorites.saveDocumentPaths(favoriteDocuments)
    }

    private func toggleSelectedFavorite() {
        if let url = selectedRecent { toggleFavoriteDocument(url) }
        else if let entry = selected { toggleFavoriteTemplate(entry.id) }
    }

    private var renameBaseName: String {
        let name = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let suffix = renameURL?.pathExtension, !suffix.isEmpty,
              name.lowercased().hasSuffix("." + suffix.lowercased()) else { return name }
        return String(name.dropLast(suffix.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validRename: Bool {
        let name = renameBaseName
        return !name.isEmpty && name != "." && name != ".." &&
            !name.contains("/") && !name.contains(":") &&
            name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    private func closeGallery() {
        if renameURL != nil || recentPreview != nil || showLargePreview || recentPreviewRequest != nil {
            closeOverlay()
            return
        }
        guard canClose else { focus = .grid; return }
        onClose()
    }

    private func closeOverlay() {
        renameURL = nil
        recentPreview = nil
        showLargePreview = false
        previewZoomContinuous = false
        recentPreviewZoomContinuous = false
        recentPreviewRequest = nil
        focus = .grid
    }

    private func commitRename() {
        guard let url = renameURL, validRename else { return }
        let requestedName = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        renameURL = nil
        home?.onRecentAction(.rename(url, requestedName))
    }

    private func create(_ entry: GalleryEntry) {
        let workbook = entry.descriptor.makeWorkbook()
        TemplateLibrary.recordUse(entry.id)
        recentIDs = TemplateLibrary.recentIDs
        onSelect(workbook)
    }

    /// Favorites contain two independently laid-out grids. Preserve the visible
    /// column when moving between them, including a partially filled last row.
    private func verticalGridSelection(from id: String, columns: Int, direction: Int) -> String {
        let columnCount = max(1, columns)
        let sections = [filteredRecent.map(Self.documentID), filtered.map(\.id)]
        var rows: [[String]] = []
        for section in sections {
            for start in stride(from: 0, to: section.count, by: columnCount) {
                rows.append(Array(section[start..<min(start + columnCount, section.count)]))
            }
        }
        guard let row = rows.firstIndex(where: { $0.contains(id) }),
              let column = rows[row].firstIndex(of: id) else { return id }
        let nextRow = row + direction
        guard rows.indices.contains(nextRow) else { return id }
        return rows[nextRow][min(column, rows[nextRow].count - 1)]
    }

    private func handleKey(_ key: KeyPress, columns: Int) -> KeyPress.Result {
        guard focus == .grid, !showLargePreview, recentPreview == nil, renameURL == nil else { return .ignored }
        if key.modifiers.contains(.command), key.characters.lowercased() == "f" {
            focus = .search
            return .handled
        }
        guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        if key.key == .escape { closeGallery(); return .handled }
        let items = gridIDs
        guard !items.isEmpty else { return .ignored }
        let index = items.firstIndex { $0 == selection } ?? 0
        let next: Int
        switch key.key {
        case .leftArrow: next = index - 1
        case .rightArrow: next = index + 1
        case .upArrow:
            selection = verticalGridSelection(from: items[index], columns: columns, direction: -1)
            return .handled
        case .downArrow:
            selection = verticalGridSelection(from: items[index], columns: columns, direction: 1)
            return .handled
        case .home: next = 0
        case .end: next = items.count - 1
        case .return:
            guard key.phase == .down else { return .handled }
            if let url = selectedRecent { home?.onOpenRecent(url); return .handled }
            if let entry = selected { create(entry); return .handled }
            return .ignored
        case .space:
            guard key.phase == .down else { return .handled }
            if let url = selectedRecent {
                recentPreviewRequest = GalleryRecentPreviewRequest(url: url.standardizedFileURL)
                return .handled
            }
            if selected != nil { showLargePreview = true; return .handled }
            return .ignored
        default: return .ignored
        }
        selection = items[min(max(0, next), items.count - 1)]
        return .handled
    }
}
