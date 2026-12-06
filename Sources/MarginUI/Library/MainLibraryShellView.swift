import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MarginCore
import ReaderEngine
import ReviewEngine

// MARK: - Bridge Registration Helper

public enum MarginLibraryBootstrap {
    @MainActor
    public static func register() {
        MarginUIBridgeRegistry.shared.makeMainLibraryView = { store in
            AnyView(MainLibraryShellView(store: store))
        }
    }
}

public typealias MarginLibraryRootView = MainLibraryShellView

// MARK: - Native AppKit Full-Height Window Titlebar Integrator & Header Drag Handle

struct LibraryWindowTitlebarIntegrator: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> TitlebarConfigNSView {
        let v = TitlebarConfigNSView()
        v.wantsDarkAppearance = isDark
        return v
    }

    func updateNSView(_ nsView: TitlebarConfigNSView, context: Context) {
        nsView.wantsDarkAppearance = isDark
        nsView.applyWindowConfiguration()
    }

    @MainActor
    final class TitlebarConfigNSView: NSView {
        var wantsDarkAppearance: Bool = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyWindowConfiguration()
        }

        func applyWindowConfiguration() {
            guard let window, !(window is NSPanel) else { return }
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.titleVisibility != .hidden {
                window.titleVisibility = .hidden
            }
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            let targetAppearance = NSAppearance(named: wantsDarkAppearance ? .darkAqua : .aqua)
            if window.appearance?.name != targetAppearance?.name {
                window.appearance = targetAppearance
            }
            guard !window.styleMask.contains(.fullScreen) else { return }
            let trafficCenterY: CGFloat = 16
            let specs: [(NSWindow.ButtonType, CGFloat)] = [
                (.closeButton, 20.0),
                (.miniaturizeButton, 40.0),
                (.zoomButton, 60.0)
            ]
            for (kind, centerX) in specs {
                if let btn = window.standardWindowButton(kind), let sv = btn.superview {
                    let targetX = round(centerX - btn.frame.width * 0.5)
                    let targetY: CGFloat = sv.isFlipped
                        ? round(trafficCenterY - btn.frame.height * 0.5)
                        : round(sv.bounds.height - trafficCenterY - btn.frame.height * 0.5)
                    if targetX >= 0, targetY >= 0,
                       (abs(btn.frame.origin.x - targetX) > 0.5 || abs(btn.frame.origin.y - targetY) > 0.5) {
                        btn.setFrameOrigin(NSPoint(x: targetX, y: targetY))
                    }
                }
            }
        }
    }
}

struct MN4RightHeaderWindowDragHandle: NSViewRepresentable {
    var identifier: String? = nil

    func makeNSView(context: Context) -> NSView {
        let view = HeaderDragNSView()
        updateIdentifiers(on: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        updateIdentifiers(on: nsView)
    }

    private func updateIdentifiers(on view: NSView) {
        view.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        view.setAccessibilityElement(identifier != nil)
        view.setAccessibilityIdentifier(identifier)
    }

    private final class HeaderDragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
                return
            }
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Library metadata loaded outside SwiftUI rendering

struct LibraryShelfMetadataSnapshot: Sendable {
    var countsByStudySet: [String: (nodes: Int, excerpts: Int)] = [:]
    var miniNodesByStudySet: [String: [LibraryMiniNodePreview]] = [:]
    var coverPaletteIndices: [String: Int] = [:]
    var documentCardCounts: [String: Int] = [:]

    /// A cancelled load never publishes a partial snapshot. Headless callers may
    /// prepare this value before constructing the production library view.
    static func load(
        studySets: [StudySet], database: MarginDatabase,
        includeCoverPreferences: Bool = true
    ) -> Self? {
        var snapshot = Self()
        for studySet in studySets {
            guard !Task.isCancelled else { return nil }
            let nodes = database.listNodes(studySetID: studySet.id)
            guard !Task.isCancelled else { return nil }
            let excerpts = database.listExcerpts(studySetID: studySet.id)
            snapshot.countsByStudySet[studySet.id] = (nodes.count, excerpts.count)
            snapshot.miniNodesByStudySet[studySet.id] = Array(
                nodes.lazy.filter { $0.childMindMapOwnerID == nil }.prefix(48)
            ).map { node in
                LibraryMiniNodePreview(
                    id: node.id, parentID: node.parentID,
                    x: node.x, y: node.y, width: node.width, height: node.height,
                    colorIndex: node.colorIndex, title: node.title, bodyText: node.bodyText
                )
            }
            if includeCoverPreferences {
                snapshot.coverPaletteIndices[studySet.id] =
                    MN4StudySetCoverColorPreference.resolvedIndex(for: studySet.id, in: database)
            }

            guard !studySet.isTrashed else { continue }
            if excerpts.isEmpty {
                let count = max(0, nodes.count - 1)
                if count > 0, let documentID = studySet.activeDocumentID ?? studySet.documentIDs.first {
                    snapshot.documentCardCounts[documentID, default: 0] += count
                }
            } else {
                for excerpt in excerpts {
                    snapshot.documentCardCounts[excerpt.documentID, default: 0] += 1
                }
            }
        }
        return Task.isCancelled ? nil : snapshot
    }
}

private struct LibraryShelfMetadataSnapshotKey: EnvironmentKey {
    static let defaultValue: LibraryShelfMetadataSnapshot? = nil
}

extension EnvironmentValues {
    var mn4LibraryMetadataSnapshot: LibraryShelfMetadataSnapshot? {
        get { self[LibraryShelfMetadataSnapshotKey.self] }
        set { self[LibraryShelfMetadataSnapshotKey.self] = newValue }
    }
}

@MainActor
final class LibraryShelfMetadataCache: ObservableObject {
    @Published private(set) var snapshot = LibraryShelfMetadataSnapshot()
    private var loadTask: Task<Void, Never>?
    private var requestID = UUID()

    deinit {
        loadTask?.cancel()
    }

    func refresh(
        studySets: [StudySet], database: MarginDatabase,
        coverPaletteCache: MN4StudySetCoverPaletteCache
    ) {
        cancel()
        let currentRequestID = requestID
        let worker = Task.detached(priority: .utility) {
            LibraryShelfMetadataSnapshot.load(
                studySets: studySets, database: database, includeCoverPreferences: false
            )
        }
        loadTask = Task { @MainActor [weak self] in
            async let paletteRefresh: Void = coverPaletteCache.refresh(studySetIDs: studySets.map(\.id))
            let loaded = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            await paletteRefresh
            guard !Task.isCancelled, let loaded, let self,
                  self.requestID == currentRequestID else { return }
            self.snapshot = loaded
            self.loadTask = nil
        }
    }

    func cancel() {
        requestID = UUID()
        loadTask?.cancel()
        loadTask = nil
    }
}

// MARK: - 1:1 MarginNote 4 Main Library Window (`MainLibraryShellView`)

public struct MainLibraryShellView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @ObservedObject private var coverPaletteCache: MN4StudySetCoverPaletteCache

    @Environment(\.mn4WindowIsFullScreen) private var envWindowFullScreen
    @Environment(\.mn4LibraryMetadataSnapshot) private var preparedLibraryMetadata
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var isSidebarVisible: Bool = true
    @State var isWindowFullScreen: Bool = false
    @State var smartCollection: LibrarySmartCollection = .all
    private var backupSession: LibraryBackupWorkspaceModel?
    @State var expandedFolderIDs: Set<String> = []
    @State var sortField: LibrarySortField = .recent
    @State var sortAscending: Bool = false
    @State var selectedFormatFilter: DocumentFormat? = nil
    @State var readingStatusFilter: LibraryReadingStatusFilter = .all
    @State var isFilterPopoverPresented: Bool = false
    @State var isSortPopoverPresented: Bool = false
    @State var isCreationPopoverPresented: Bool = false
    @State var isBatchMode: Bool = false
    @State var isWindowDropTargeted: Bool = false
    @State var isThemePopoverShown: Bool = false
    @State var isToolbarThemePopoverPresented: Bool = false
    @State var isLibrarySearchExpanded: Bool = false

    // Modal state and metadata prepared independently of view rendering.
    @State private var observedLibraryRoute: ActiveWorkspaceRoute
    @State private var observedLibraryTrashState: Bool
    @State var isNewStudySetPresented: Bool = false
    @State var isBlankNotebookPresented: Bool = false
    @State var preselectedDocIDsForStudySet: Set<String> = []
    @State var newFolderParentTarget: NewFolderParentRequest? = nil
    @State var renameTarget: RenameTargetItem? = nil
    @State var tagTarget: TagTargetItem? = nil
    @State var attachDocsTargetStudySet: StudySet? = nil
    @State var quickInfoTarget: QuickInfoTargetItem? = nil
    @State var moveToFolderTarget: MoveToFolderTargetItem? = nil
    @State var directDeleteTarget: LibraryDirectDeleteTarget? = nil
    @State var anchorDocumentID: String? = nil
    @State var anchorStudySetID: String? = nil

    enum LibraryShelfFocus: Equatable, Sendable {
        case document(String)
        case studySet(String)
    }

    /// A selection belongs to one browsing scope. Navigation, search and filters
    /// start a fresh browse session rather than carrying an old batch mode.
    private struct SelectionScope: Equatable {
        let mode: WorkspaceMode
        let showingTrash: Bool
        let folderID: String?
        let tag: String?
        let smartCollection: LibrarySmartCollection
        let searchQuery: String
        let format: DocumentFormat?
        let readingStatus: LibraryReadingStatusFilter
        let route: ActiveWorkspaceRoute
    }

    private var selectionScope: SelectionScope {
        SelectionScope(
            mode: store.workspaceMode,
            showingTrash: store.showingTrash,
            folderID: store.selectedFolderID,
            tag: store.selectedTag,
            smartCollection: smartCollection,
            searchQuery: store.librarySearchQuery,
            format: selectedFormatFilter,
            readingStatus: readingStatusFilter,
            route: store.activeRoute
        )
    }

    @State var libraryShelfFocus: LibraryShelfFocus? = nil
    @State var libraryStageWidth: CGFloat = 0
    @StateObject var shelfMetadata: LibraryShelfMetadataCache
    @State var libraryKeyMonitor: Any? = nil
    @StateObject var libraryKeyboardWindowReference = LibraryKeyboardWindowReference()
    @FocusState var isInlineSearchFocused: Bool

    public init(store: MarginWorkspaceStore) {
        self.store = store
        self._observedLibraryRoute = State(initialValue: store.activeRoute)
        self._observedLibraryTrashState = State(initialValue: store.showingTrash)
        self._coverPaletteCache = ObservedObject(wrappedValue: MN4StudySetCoverPaletteCache.shared(for: store.database))
        self._shelfMetadata = StateObject(wrappedValue: LibraryShelfMetadataCache())
    }

    init(store: MarginWorkspaceStore, backupSession: LibraryBackupWorkspaceModel) {
        self.init(store: store)
        self.backupSession = backupSession
    }

    // MARK: - Library geometry normalized from the official macOS reference
    // The V9 spec separates screenshot pixels from these implementation points.
    static let v7SidebarWidth: CGFloat = LibraryChromeTokens.sidebarWidth
    static let v7TopBarHeight: CGFloat = MarginTokens.libraryTopBarHeight
    static let libraryActionBarHeight: CGFloat = LibraryChromeTokens.actionBarHeight
    // Match macOS's real 32pt NSTitlebarContainerView so Row 1 controls sit 100% below titlebar & HostingScrollView.
    static let v7SidebarTrafficLightSafeHeight: CGFloat = 32
    static let v7ShelfHorizontalPadding: CGFloat = 28
    static let shelfGridCellWidth: CGFloat = 160
    static let shelfGridSpacing: CGFloat = 24

    static func shelfGridColumns(stageWidth: CGFloat) -> [GridItem] {
        let usable = max(320, stageWidth - v7ShelfHorizontalPadding * 2)
        let count = max(2, Int((usable + shelfGridSpacing) / (shelfGridCellWidth + shelfGridSpacing)))
        return Array(
            repeating: GridItem(.fixed(shelfGridCellWidth), spacing: shelfGridSpacing, alignment: .top),
            count: count
        )
    }

    var palette: MarginThemePalette { store.palette }
    var theme: MN4LibraryTheme { MN4LibraryTheme(palette: palette) }

    /// Exact 5-theme shelf stage canvas (`01_MN4_EXACT_FRONTEND_SPEC.md`: `#EDF0F4` / `#191919` / `#323232` / `#EAE4D2` / `#DFF1BD`).
    var resolvedShelfBackground: Color {
        palette.libraryShelfBackground.color
    }

    var folderMap: [String: CategoryFolder] {
        Dictionary(store.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var documentMap: [String: MarginDocument] {
        Dictionary(store.documents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var linkedDocumentIDSet: Set<String> {
        var ids = Set<String>()
        for ss in store.studySets where !ss.isTrashed {
            ids.formUnion(ss.documentIDs)
        }
        return ids
    }

    var allAvailableTags: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        if store.workspaceMode == .documents {
            for document in store.documents where !document.isTrashed {
                for rawTag in document.tags {
                    let clean = MarginWorkspaceStore.normalizeSingleTag(rawTag)
                    if !clean.isEmpty { counts[clean, default: 0] += 1 }
                }
            }
        } else {
            for studySet in store.studySets where !studySet.isTrashed {
                for rawTag in studySet.tags {
                    let clean = MarginWorkspaceStore.normalizeSingleTag(rawTag)
                    if !clean.isEmpty { counts[clean, default: 0] += 1 }
                }
            }
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.localizedStandardCompare(rhs.0) == .orderedAscending
            }
    }

    var activeFilterCount: Int {
        var n = 0
        if store.selectedTag != nil { n += 1 }
        if selectedFormatFilter != nil { n += 1 }
        if readingStatusFilter != .all { n += 1 }
        return n
    }

    var libraryMetadataSnapshot: LibraryShelfMetadataSnapshot {
        preparedLibraryMetadata ?? shelfMetadata.snapshot
    }

    func resolvedNodeExcerptCounts(for studySetID: String) -> (nodes: Int, excerpts: Int) {
        libraryMetadataSnapshot.countsByStudySet[studySetID] ?? (nodes: 0, excerpts: 0)
    }

    func resolvedMiniNodes(for studySetID: String) -> [LibraryMiniNodePreview] {
        libraryMetadataSnapshot.miniNodesByStudySet[studySetID] ?? []
    }

    func resolvedCoverPaletteIndex(for studySetID: String) -> Int? {
        if let snapshot = preparedLibraryMetadata {
            return snapshot.coverPaletteIndices[studySetID]
        }
        return coverPaletteCache.index(for: studySetID)
    }

    var studySetStatsMap: [String: LibraryStudySetStats] {
        let now = Date()
        var flashBySet: [String: (total: Int, due: Int)] = [:]
        for card in store.allFlashcards {
            flashBySet[card.studySetID, default: (total: 0, due: 0)].total += 1
            if card.dueAt <= now {
                flashBySet[card.studySetID, default: (total: 0, due: 0)].due += 1
            }
        }
        var stats: [String: LibraryStudySetStats] = [:]
        for studySet in store.studySets {
            let counts = resolvedNodeExcerptCounts(for: studySet.id)
            let cards = flashBySet[studySet.id] ?? (total: 0, due: 0)
            stats[studySet.id] = LibraryStudySetStats(
                nodeCount: counts.nodes, excerptCount: counts.excerpts,
                flashcardCount: cards.total, dueCount: cards.due
            )
        }
        return stats
    }

    func refreshCachedStudySetCounts() {
        guard preparedLibraryMetadata == nil else { return }
        shelfMetadata.refresh(
            studySets: store.studySets, database: store.database, coverPaletteCache: coverPaletteCache
        )
    }

    var docCardCountMap: [String: Int] {
        libraryMetadataSnapshot.documentCardCounts
    }

    func folderSubtreeIDs(_ folderID: String) -> Set<String> {
        var childrenByParent: [String: [String]] = [:]
        for folder in store.folders {
            if let parentID = folder.parentID {
                childrenByParent[parentID, default: []].append(folder.id)
            }
        }
        var ids: Set<String> = [folderID]
        var pending = [folderID]
        while let current = pending.popLast() {
            for childID in childrenByParent[current] ?? [] {
                if ids.insert(childID).inserted {
                    pending.append(childID)
                }
            }
        }
        return ids
    }

    var allowedFolderSubtree: Set<String>? {
        store.selectedFolderID.map { folderSubtreeIDs($0) }
    }

    var visibleShelfSubfolders: [CategoryFolder] {
        guard !store.showingTrash,
              store.selectedTag == nil,
              selectedFormatFilter == nil,
              readingStatusFilter == .all,
              smartCollection == .all,
              store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return store.folders
            .filter { $0.parentID == store.selectedFolderID }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func folderSubtreeItemCount(_ folderID: String) -> Int {
        let ids = folderSubtreeIDs(folderID)
        switch store.workspaceMode {
        case .documents:
            return store.documents.filter { !$0.isTrashed && ($0.folderID.map(ids.contains) ?? false) }.count
        case .studySets, .review:
            return store.studySets.filter { !$0.isTrashed && ($0.folderID.map(ids.contains) ?? false) }.count
        }
    }

    func folderSubtreePreviewDocuments(_ folderID: String, limit: Int = 3) -> [MarginDocument] {
        let ids = folderSubtreeIDs(folderID)
        let directDocs = store.documents
            .filter { !$0.isTrashed && ($0.folderID.map(ids.contains) ?? false) }
            .sorted { ($0.lastOpenedAt ?? $0.updatedAt) > ($1.lastOpenedAt ?? $1.updatedAt) }
        if !directDocs.isEmpty {
            return Array(directDocs.prefix(limit))
        }
        // In study-set mode, fall back to documents linked by study sets inside this folder.
        let docsByID = documentMap
        var seen = Set<String>()
        var linked: [MarginDocument] = []
        for ss in store.studySets where !ss.isTrashed && (ss.folderID.map(ids.contains) ?? false) {
            for docID in ss.documentIDs where seen.insert(docID).inserted {
                if let doc = docsByID[docID], !doc.isTrashed {
                    linked.append(doc)
                    if linked.count >= limit { return linked }
                }
            }
        }
        return linked
    }

    func folderSubtreeLastModified(_ folder: CategoryFolder) -> Date {
        let ids = folderSubtreeIDs(folder.id)
        var latest = folder.createdAt
        for doc in store.documents where !doc.isTrashed && (doc.folderID.map(ids.contains) ?? false) {
            let candidate = doc.lastOpenedAt ?? doc.updatedAt
            if candidate > latest { latest = candidate }
        }
        for ss in store.studySets where !ss.isTrashed && (ss.folderID.map(ids.contains) ?? false) {
            if ss.updatedAt > latest { latest = ss.updatedAt }
        }
        return latest
    }

    var filteredDocuments: [MarginDocument] {
        let q = store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let linkedSet: Set<String> = readingStatusFilter == .inStudySet ? linkedDocumentIDSet : []
        let folderScope = store.showingTrash ? nil : allowedFolderSubtree
        let selectedCategoryScope = store.selectedTag.map { store.libraryCategoryScope(for: $0) }

        let filtered = store.documents.filter { doc in
            if store.showingTrash {
                if !doc.isTrashed { return false }
            } else {
                if doc.isTrashed { return false }
                if let subtree = folderScope {
                    guard let fid = doc.folderID, subtree.contains(fid) else { return false }
                } else {
                    switch smartCollection {
                    case .all: break
                    case .pinned: if !doc.isPinned { return false }
                    case .recent: if (doc.lastOpenedAt ?? doc.updatedAt) < cutoff { return false }
                    case .uncategorized: if !MarginWorkspaceStore.normalizeTagList(doc.tags).isEmpty { return false }
                    }
                }
                if let scope = selectedCategoryScope {
                    if !doc.tags.contains(where: { scope.contains(MarginWorkspaceStore.normalizeSingleTag($0)) }) {
                        return false
                    }
                }
                if let fmt = selectedFormatFilter, doc.format != fmt {
                    return false
                }
                switch readingStatusFilter {
                case .all:
                    break
                case .unread:
                    if doc.readingProgress > 0.01 { return false }
                case .reading:
                    if doc.readingProgress <= 0.01 || doc.readingProgress >= 0.98 { return false }
                case .completed:
                    if doc.readingProgress < 0.98 { return false }
                case .bookmarked:
                    if doc.bookmarks.isEmpty { return false }
                case .inStudySet:
                    if !linkedSet.contains(doc.id) { return false }
                }
            }

            if !q.isEmpty {
                let hay = ([doc.title, doc.filePath] + doc.tags).joined(separator: " ").lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }

        return filtered.sorted { a, b in
            if !store.showingTrash && a.isPinned != b.isPinned {
                return a.isPinned && !b.isPinned
            }
            let comparison: ComparisonResult
            switch sortField {
            case .recent:
                comparison = compareLibraryValues(a.lastOpenedAt ?? a.updatedAt, b.lastOpenedAt ?? b.updatedAt)
            case .updated:
                comparison = compareLibraryValues(a.updatedAt, b.updatedAt)
            case .created:
                comparison = compareLibraryValues(a.createdAt, b.createdAt)
            case .title:
                comparison = a.title.localizedStandardCompare(b.title)
            case .progress:
                comparison = compareLibraryValues(a.readingProgress, b.readingProgress)
            case .size:
                comparison = compareLibraryValues(a.fileSize, b.fileSize)
            case .cards:
                comparison = compareLibraryValues(a.pageCount, b.pageCount)
            }
            return librarySortPrecedes(comparison, lhsID: a.id, rhsID: b.id)
        }
    }

    var filteredStudySets: [StudySet] {
        let q = store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let stats = sortField == .progress || sortField == .cards ? studySetStatsMap : [:]
        let folderScope = store.showingTrash ? nil : allowedFolderSubtree
        let selectedCategoryScope = store.selectedTag.map { store.libraryCategoryScope(for: $0) }
        let documentsByID = !q.isEmpty || sortField == .size ? documentMap : [:]

        let filtered = store.studySets.filter { ss in
            if store.showingTrash {
                if !ss.isTrashed { return false }
            } else {
                if ss.isTrashed { return false }
                if let subtree = folderScope {
                    guard let fid = ss.folderID, subtree.contains(fid) else { return false }
                } else {
                    switch smartCollection {
                    case .all: break
                    case .pinned: if !ss.isPinned { return false }
                    case .recent: if ss.updatedAt < cutoff { return false }
                    case .uncategorized: if !MarginWorkspaceStore.normalizeTagList(ss.tags).isEmpty { return false }
                    }
                }
                if let scope = selectedCategoryScope {
                    if !ss.tags.contains(where: { scope.contains(MarginWorkspaceStore.normalizeSingleTag($0)) }) {
                        return false
                    }
                }
            }

            if !q.isEmpty {
                let linkedNames = ss.documentIDs.compactMap { documentsByID[$0]?.title }.joined(separator: " ")
                let hay = ([ss.title, linkedNames] + ss.tags).joined(separator: " ").lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }

        var sizesByStudySet: [String: Int64] = [:]
        if sortField == .size {
            for studySet in filtered {
                sizesByStudySet[studySet.id] = studySet.documentIDs.reduce(Int64(0)) {
                    $0 + (documentsByID[$1]?.fileSize ?? 0)
                }
            }
        }

        return filtered.sorted { a, b in
            if !store.showingTrash && a.isPinned != b.isPinned {
                return a.isPinned && !b.isPinned
            }
            let comparison: ComparisonResult
            switch sortField {
            case .recent, .updated:
                comparison = compareLibraryValues(a.updatedAt, b.updatedAt)
            case .created:
                comparison = compareLibraryValues(a.createdAt, b.createdAt)
            case .title:
                comparison = a.title.localizedStandardCompare(b.title)
            case .size:
                comparison = compareLibraryValues(sizesByStudySet[a.id] ?? 0, sizesByStudySet[b.id] ?? 0)
            case .progress:
                comparison = compareLibraryValues(stats[a.id]?.dueCount ?? 0, stats[b.id]?.dueCount ?? 0)
            case .cards:
                comparison = compareLibraryValues(stats[a.id]?.nodeCount ?? 0, stats[b.id]?.nodeCount ?? 0)
            }
            return librarySortPrecedes(comparison, lhsID: a.id, rhsID: b.id)
        }
    }

    func compareLibraryValues<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if rhs < lhs { return .orderedDescending }
        return .orderedSame
    }

    func librarySortPrecedes(_ comparison: ComparisonResult, lhsID: String, rhsID: String) -> Bool {
        if comparison == .orderedSame {
            return lhsID < rhsID
        }
        return comparison == (sortAscending ? .orderedAscending : .orderedDescending)
    }

    var selectedVisibleDocumentIDs: Set<String> {
        guard !store.selectedDocumentIDs.isEmpty else { return [] }
        return store.selectedDocumentIDs.intersection(filteredDocuments.map(\.id))
    }

    var selectedVisibleStudySetIDs: Set<String> {
        guard !store.selectedStudySetIDs.isEmpty else { return [] }
        return store.selectedStudySetIDs.intersection(filteredStudySets.map(\.id))
    }

    var selectedTrashDocumentIDs: Set<String> {
        selectedVisibleDocumentIDs.intersection(store.documents.filter(\.isTrashed).map(\.id))
    }

    var selectedTrashStudySetIDs: Set<String> {
        selectedVisibleStudySetIDs.intersection(store.studySets.filter(\.isTrashed).map(\.id))
    }

    var activeSelectionCount: Int {
        if store.showingTrash {
            return selectedTrashDocumentIDs.count + selectedTrashStudySetIDs.count
        }
        switch store.workspaceMode {
        case .documents:
            return selectedVisibleDocumentIDs.count
        case .studySets, .review:
            return selectedVisibleStudySetIDs.count
        }
    }

    var currentHeaderTitle: String {
        if store.showingTrash {
            return MarginMN4Strings.Library.trash
        }
        return store.workspaceMode.mn4SidebarTitle
    }

    var currentScopeSummaryPrefix: String {
        switch smartCollection {
        case .all: return "全部"
        case .recent: return "最近"
        case .pinned: return "收藏"
        case .uncategorized: return "未分类"
        }
    }

    private var hasPresentedLibrarySheet: Bool {
        isNewStudySetPresented || isBlankNotebookPresented || newFolderParentTarget != nil || renameTarget != nil
            || tagTarget != nil || attachDocsTargetStudySet != nil
            || quickInfoTarget != nil || moveToFolderTarget != nil || directDeleteTarget != nil
    }

    private func synchronizeLibraryRoute() {
        guard observedLibraryRoute != store.activeRoute
            || observedLibraryTrashState != store.showingTrash else { return }
        dismissLibraryPresentations()
        clearLibrarySelection()
        observedLibraryRoute = store.activeRoute
        observedLibraryTrashState = store.showingTrash
    }

    private func dismissLibraryPresentations() {
        isNewStudySetPresented = false
        isBlankNotebookPresented = false
        preselectedDocIDsForStudySet.removeAll()
        newFolderParentTarget = nil
        renameTarget = nil
        tagTarget = nil
        attachDocsTargetStudySet = nil
        quickInfoTarget = nil
        moveToFolderTarget = nil
        directDeleteTarget = nil
        isCreationPopoverPresented = false
        isSortPopoverPresented = false
        isFilterPopoverPresented = false
        isThemePopoverShown = false
        isToolbarThemePopoverPresented = false
        isInlineSearchFocused = false
        isWindowDropTargeted = false
    }

    @MainActor
    private func handleLibraryPresentationRequest(_ request: MarginUIPresentationRequest) {
        guard store.isLibraryVisible,
              store.uiPresentationRequest?.id == request.id else { return }
        synchronizeLibraryRoute()
        switch request.surface {
        case .libraryNewFolder, .libraryRenameFolder, .libraryMove, .libraryNewStudySet,
             .libraryDocumentInfo, .libraryStudySetInfo, .librarySort, .libraryFilter, .appearance:
            break
        default:
            return
        }
        defer {
            if store.uiPresentationRequest?.id == request.id {
                store.uiPresentationRequest = nil
            }
        }

        // Dismissal must still work after its source item has been deleted.
        guard request.isPresented else {
            switch request.surface {
            case .libraryNewFolder: newFolderParentTarget = nil
            case .libraryRenameFolder:
                if let target = renameTarget, case .folder(_) = target { renameTarget = nil }
            case .libraryMove: moveToFolderTarget = nil
            case .libraryNewStudySet: isNewStudySetPresented = false
            case .libraryDocumentInfo:
                if let target = quickInfoTarget, case .document(_) = target { quickInfoTarget = nil }
            case .libraryStudySetInfo:
                if let target = quickInfoTarget, case .studySet(_) = target { quickInfoTarget = nil }
            case .libraryFilter: isFilterPopoverPresented = false
            case .appearance:
                isThemePopoverShown = false
                isToolbarThemePopoverPresented = false
            default: break
            }
            return
        }

        guard request.surface != .librarySort else {
            store.toastMessage = "请从书库右上角的显示菜单选择排序方式"
            return
        }
        guard !hasPresentedLibrarySheet else {
            store.toastMessage = "请先关闭当前对话框，再打开新的面板"
            return
        }
        let document = request.documentID.flatMap { id in
            store.documents.first { $0.id == id && !$0.isTrashed }
        }
        let studySet = request.studySetID.flatMap { id in
            store.studySets.first { $0.id == id && !$0.isTrashed }
        }
        let folder = request.folderID.flatMap { id in
            store.folders.first { $0.id == id }
        }

        switch request.surface {
        case .libraryNewFolder:
            guard request.folderID == nil || folder != nil else {
                store.toastMessage = "目标文件夹已不存在"
                return
            }
            newFolderParentTarget = NewFolderParentRequest(parentID: folder?.id)
        case .libraryRenameFolder:
            guard let folder else {
                store.toastMessage = "请选择一个仍然存在的文件夹"
                return
            }
            renameTarget = .folder(folder)
        case .libraryMove:
            let targetCount = [request.documentID, request.studySetID, request.folderID].compactMap { $0 }.count
            guard targetCount == 1 else {
                store.toastMessage = "移动操作需要指定一个文档、学习集或文件夹"
                return
            }
            if let document {
                moveToFolderTarget = .documents([document.id])
            } else if let studySet {
                moveToFolderTarget = .studySets([studySet.id])
            } else if let folder {
                moveToFolderTarget = .folder(folder)
            } else {
                store.toastMessage = "要移动的项目已不存在或已在回收站中"
                return
            }
        case .libraryNewStudySet:
            guard request.documentID == nil || document != nil else {
                store.toastMessage = "所选文档已不存在或已在回收站中"
                return
            }
            preselectedDocIDsForStudySet = document.map { Set([$0.id]) }
                ?? store.selectedDocumentIDs.intersection(store.documents.filter { !$0.isTrashed }.map(\.id))
            isNewStudySetPresented = true
        case .libraryDocumentInfo:
            guard let document else {
                store.toastMessage = "文档已不存在或已在回收站中"
                return
            }
            quickInfoTarget = .document(document)
        case .libraryStudySetInfo:
            guard let studySet else {
                store.toastMessage = "学习集已不存在或已在回收站中"
                return
            }
            quickInfoTarget = .studySet(studySet)
        case .libraryFilter:
            isFilterPopoverPresented = true
        case .appearance:
            isSidebarVisible = true
            isThemePopoverShown = true
        default:
            return
        }

        isCreationPopoverPresented = false
        isSortPopoverPresented = false
        isToolbarThemePopoverPresented = false
        if request.surface != .libraryFilter { isFilterPopoverPresented = false }
        if request.surface != .appearance { isThemePopoverShown = false }
        isInlineSearchFocused = false
        store.isOmniSearchPresented = false
    }

    public var body: some View {
        ZStack {
            LibraryWindowTitlebarIntegrator(isDark: palette.isDark)
                .frame(width: 0, height: 0)

            HStack(spacing: 0) {
                if isSidebarVisible {
                    LibrarySidebarView(
                        store: store,
                        isSidebarVisible: $isSidebarVisible,
                        smartCollection: $smartCollection,
                        expandedFolderIDs: $expandedFolderIDs,
                        isThemePopoverShown: $isThemePopoverShown,
                        isWindowFullScreen: isWindowFullScreen || envWindowFullScreen,
                        onRequestNewStudySet: {
                            synchronizeLibraryRoute()
                            preselectedDocIDsForStudySet = store.selectedDocumentIDs
                            isNewStudySetPresented = true
                        },
                        onRequestRenameFolder: { folder in
                            synchronizeLibraryRoute()
                            renameTarget = .folder(folder)
                        },
                        onNavigate: {
                            store.libraryUtilitySection = nil
                            dismissLibraryPresentations()
                            clearLibrarySelection()
                        },
                        selectedUtility: store.libraryUtilitySection,
                        onShowUtility: { destination in
                            dismissLibraryPresentations()
                            clearLibrarySelection()
                            store.libraryUtilitySection = destination
                        }
                    )
                    .transition(.move(edge: .leading))

                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(width: 0.5)
                }

                // Main stage: centered title, separate shelf actions, then document content.
                if store.libraryUtilitySection == .versions {
                    NotebookVersionBrowser(
                        store: store,
                        owner: nil,
                        topSafeInset: (isWindowFullScreen || envWindowFullScreen) ? 0 : MainLibraryShellView.v7SidebarTrafficLightSafeHeight
                    ) { store.libraryUtilitySection = nil }
                } else if store.libraryUtilitySection == .backups {
                    LibraryBackupWorkspace(
                        store: store,
                        model: backupSession,
                        topSafeInset: (isWindowFullScreen || envWindowFullScreen) ? 0 : MainLibraryShellView.v7SidebarTrafficLightSafeHeight
                    ) { store.libraryUtilitySection = nil }
                } else { GeometryReader { stageGeo in
                    let stageWidth = stageGeo.size.width

                    VStack(spacing: 0) {
                        rightModeHeaderBar()
                        libraryShelfActionBar(stageWidth: stageWidth)

                        if store.showingTrash {
                            trashActionSubBar
                        } else if hasActiveLibraryScope {
                            mn4CategoryAndActionSubBar
                        }

                        ZStack(alignment: .bottom) {
                            mainContentCanvas(stageWidth: stageWidth)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if isBatchMode || activeSelectionCount > 0 {
                                responsiveBatchActionBar(stageWidth: stageWidth)
                                    .padding(.bottom, MarginTokens.Spacing.xl)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                    .background(resolvedShelfBackground)
                    .onAppear { libraryStageWidth = stageWidth }
                    .onChange(of: stageWidth) { _, newWidth in
                        libraryStageWidth = newWidth
                    }
                } }
            }
            .ignoresSafeArea(.container, edges: .top)

            // Full-bleed Drag & Drop Highlight Overlay
            if isWindowDropTargeted && !store.showingTrash {
                RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                    .fill(theme.activeBlue.opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: MarginTokens.Stroke.selection, dash: [MarginTokens.Spacing.sm, MarginTokens.Spacing.xs]))
                            .foregroundStyle(theme.activeBlue)
                    )
                    .overlay(
                        VStack(spacing: MarginTokens.Spacing.sm) {
                            MarginMN4Icon(.importDocument, size: MarginTokens.emptyStateIconSize)
                                .foregroundStyle(theme.activeBlue)
                            Text("松开鼠标导入至「\(dropDestinationLabel)」")
                                .font(MarginTokens.Typography.emptyStateTitle)
                                .foregroundStyle(theme.primaryText)
                            Text("支持 PDF · EPUB · Markdown · 图片 · 文件夹 · .marginnotes · .marginpkg · .opml")
                                .font(MarginTokens.Typography.subbarTitle)
                                .foregroundStyle(theme.secondaryText)
                        }
                        .padding(.horizontal, MarginTokens.Spacing.section)
                        .padding(.vertical, MarginTokens.Spacing.xxl)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
                                .fill(theme.sidebarBackground)
                                .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
                        )
                    )
                    .padding(MarginTokens.Spacing.xl)
                    .allowsHitTesting(false)
            }
        }
        .background(
            LibraryKeyboardWindowAnchor(reference: libraryKeyboardWindowReference)
                .frame(width: 0, height: 0)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isWindowDropTargeted) { providers in
            guard store.isLibraryVisible, !store.showingTrash else { return false }
            return LibraryImportExportCoordinator.handleDropProviders(providers, store: store, targetFolderID: store.selectedFolderID)
        }
        .sheet(isPresented: $isBlankNotebookPresented) {
            LibraryBlankNotebookSheet(
                store: store,
                folderID: store.selectedFolderID,
                categoryTags: store.selectedTag.map { [$0] } ?? []
            ) { document in
                store.openDocument(document)
            }
        }
        .sheet(isPresented: $isNewStudySetPresented) {
            LibraryNewStudySetSheet(
                store: store,
                initialSelectedDocIDs: preselectedDocIDsForStudySet
            )
        }
        .sheet(item: $newFolderParentTarget) { req in
            LibraryCreateFolderSheet(store: store, parentID: req.parentID) { created in
                if let pid = req.parentID {
                    expandedFolderIDs.insert(pid)
                }
                store.selectedFolderID = created.id
                store.showingTrash = false
            }
        }
        .sheet(item: $renameTarget) { item in
            LibraryRenameSheet(store: store, target: item)
        }
        .sheet(item: $tagTarget) { item in
            LibraryTagEditorSheet(store: store, target: item)
        }
        .sheet(item: $attachDocsTargetStudySet) { targetSS in
            LibraryAttachDocumentsSheet(store: store, studySet: targetSS)
        }
        .sheet(item: $quickInfoTarget) { infoItem in
            LibraryQuickInfoSheet(
                store: store,
                target: infoItem,
                studySetStats: studySetStatsMap,
                studySetMiniNodes: Dictionary(
                    uniqueKeysWithValues: store.studySets.map { ($0.id, resolvedMiniNodes(for: $0.id)) }
                )
            )
        }
        .sheet(item: $moveToFolderTarget) { moveTarget in
            LibraryMoveToFolderSheet(store: store, target: moveTarget)
        }
        .sheet(item: $directDeleteTarget) { target in
            LibraryDirectDeleteConfirmationSheet(
                store: store,
                target: target,
                onDismiss: { directDeleteTarget = nil },
                onConfirmed: { clearLibrarySelection() }
            )
        }
        .onAppear {
            refreshCachedStudySetCounts()
            installLibraryKeyboardMonitor()
            store.libraryIndexPendingEPUBDocuments()
            isWindowFullScreen = envWindowFullScreen
                || (libraryKeyboardWindowReference.window?.styleMask.contains(.fullScreen) ?? false)
        }
        .onChange(of: envWindowFullScreen) { _, newValue in
            isWindowFullScreen = newValue
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
            guard let owner = libraryKeyboardWindowReference.window,
                  let window = notification.object as? NSWindow, window === owner else { return }
            isWindowFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            guard let owner = libraryKeyboardWindowReference.window,
                  let window = notification.object as? NSWindow, window === owner else { return }
            isWindowFullScreen = false
        }
        .onDisappear {
            dismissLibraryPresentations()
            clearLibrarySelection()
            shelfMetadata.cancel()
            removeLibraryKeyboardMonitor()
        }
        .onChange(of: store.documents.map(\.id)) { _, _ in
            store.libraryIndexPendingEPUBDocuments()
        }
        .onReceive(store.$uiPresentationRequest) { request in
            guard let request else { return }
            // Defer until the @Published setter has completed before acknowledging.
            Task { @MainActor in
                handleLibraryPresentationRequest(request)
            }
        }
        .onReceive(store.$studySets.dropFirst()) { studySets in
            guard preparedLibraryMetadata == nil else { return }
            // @Published delivers before assignment: use the emitted value.
            // Equal study-set values can still accompany an external DB change.
            shelfMetadata.refresh(
                studySets: studySets, database: store.database, coverPaletteCache: coverPaletteCache
            )
        }
        .onChange(of: store.contentMutationRevision) { _, _ in
            refreshCachedStudySetCounts()
        }
        .onChange(of: isInlineSearchFocused) { _, isFocused in
            if isFocused {
                isLibrarySearchExpanded = true
            } else if store.librarySearchQuery.isEmpty {
                isLibrarySearchExpanded = false
            }
        }
        .onChange(of: store.activeRoute) { _, _ in
            // IPC navigation and presentation may arrive in either order.
            // The handler and this observer clear the outgoing state only once.
            synchronizeLibraryRoute()
        }
        .onChange(of: selectionScope) { _, _ in
            clearLibrarySelection()
        }
        .onChange(of: store.showingTrash) { _, _ in
            synchronizeLibraryRoute()
        }
        .onChange(of: store.workspaceMode) { _, newMode in
            if newMode != .documents {
                selectedFormatFilter = nil
                readingStatusFilter = .all
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryImportExportCoordinator.revealImportedDocumentsNotification)) { notification in
            guard let sourceStore = notification.object as? MarginWorkspaceStore,
                  sourceStore === store else { return }
            let docIDs = (notification.userInfo?["documentIDs"] as? [String]) ?? []
            guard !docIDs.isEmpty else { return }
            let formatRaws = (notification.userInfo?["formats"] as? [String]) ?? []
            let titles = (notification.userInfo?["titles"] as? [String]) ?? []
            let filePaths = (notification.userInfo?["filePaths"] as? [String]) ?? []
            let tagLists = (notification.userInfo?["tags"] as? [[String]]) ?? []

            if let formatFilter = selectedFormatFilter {
                let allMatchFormat = !formatRaws.isEmpty && formatRaws.allSatisfy { $0 == formatFilter.rawValue }
                if !allMatchFormat {
                    selectedFormatFilter = nil
                }
            }
            if readingStatusFilter != .all && readingStatusFilter != .unread {
                readingStatusFilter = .all
            }
            switch smartCollection {
            case .all, .recent:
                break
            case .pinned:
                smartCollection = .all
            case .uncategorized:
                let allUncategorized = tagLists.allSatisfy { MarginWorkspaceStore.normalizeTagList($0).isEmpty }
                if !allUncategorized {
                    smartCollection = .all
                }
            }
            let query = store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !query.isEmpty {
                let allMatchSearch = zip(zip(titles, filePaths), tagLists).allSatisfy { pair, tags in
                    let hay = ([pair.0, pair.1] + tags).joined(separator: " ").lowercased()
                    return hay.contains(query)
                }
                if !allMatchSearch {
                    store.librarySearchQuery = ""
                }
            }
            let importedIDSet = Set(docIDs)
            store.selectedDocumentIDs = importedIDSet
            if let firstID = docIDs.first {
                libraryShelfFocus = .document(firstID)
            }
            // Re-assert selection after SwiftUI processes any selectionScope transition from mode/trash switch.
            Task { @MainActor in
                guard store.isLibraryVisible, store.workspaceMode == .documents, !store.showingTrash else { return }
                let existing = Set(store.documents.filter { !$0.isTrashed }.map(\.id))
                let valid = importedIDSet.intersection(existing)
                if !valid.isEmpty {
                    store.selectedDocumentIDs = valid
                    if let firstID = docIDs.first(where: { valid.contains($0) }) {
                        libraryShelfFocus = .document(firstID)
                    }
                }
            }
        }
    }

}
