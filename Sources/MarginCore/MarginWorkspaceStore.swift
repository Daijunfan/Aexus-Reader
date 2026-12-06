import Foundation
import CoreFoundation
import Combine
import SwiftUI
import AppKit
import Darwin
import notify

public struct StudyXmindFocusRequest: Equatable, Sendable {
    public let id = UUID()
    public let studyID: String
    public let topicID: UUID
}

public extension Notification.Name {
    /// Delivered synchronously while the outgoing study set and its nodes remain current.
    static let marginWorkspaceWillChangeStudySet = Notification.Name(
        "com.aexus.marginreader.workspaceWillChangeStudySet"
    )
}

@MainActor
public final class MarginWorkspaceStore: ObservableObject {
    public static let shared = MarginWorkspaceStore(database: .shared, isDefaultStore: true)

    public let database: MarginDatabase
    public let repository: any WorkspaceRepository
    public let documentIndexingScope: MarginDocumentIndexingScope
    public let preferencePersistencePolicy: MarginPreferencePersistencePolicy
    let isDefaultStore: Bool
    var lastIPCActivateUptimeNs: UInt64 = 0
    let mirrorsLegacyUserDefaults: Bool
    var cachedVisibleNodeCount: Int = 0
    private var lastPublishedNodeCount: Int = 0
    private var cachedVisibleMindMapNodes: [MindMapNode]? = nil
    private var cachedAllUniqueTags: [String]? = nil
    private var cachedDocumentByID: [String: MarginDocument]? = nil
    private var cachedNodeByID: [String: MindMapNode]? = nil
    private var cachedExcerptByID: [String: Excerpt]? = nil
    private let libraryMetadataUpdateSubject = PassthroughSubject<Void, Never>()
    lazy var versionAutosave = NotebookVersionAutosave(self)
    @Published public var notebookHistory: NotebookHistoryRequest?
    @Published public var libraryUtilitySection: LibraryUtilitySection?
    @Published public internal(set) var libraryBackupOpenRequest: LibraryBackupOpenRequest?
    @Published public var autoNotebookVersions = false {
        didSet {
            guard autoNotebookVersions != oldValue else { return }
            persistWorkspacePreference("history.auto-versions", value: String(autoNotebookVersions)) { autoNotebookVersions = oldValue }
            versionAutosave.synchronizeRoute()
        }
    }

    /// Shelf counts can refresh after an external edit without republishing equal models.
    public var libraryMetadataUpdates: AnyPublisher<Void, Never> {
        libraryMetadataUpdateSubject.eraseToAnyPublisher()
    }

    // Workspace navigation is independent of the library section and study layout.
    @Published public private(set) var activeRoute: ActiveWorkspaceRoute = .library(section: .documents) {
        didSet {
            if oldValue != activeRoute { syncIPCStatusCache(recomputeVisibleCount: true) }
            if autoNotebookVersions, oldValue.notebookVersionOwner != activeRoute.notebookVersionOwner { versionAutosave.synchronizeRoute() }
        }
    }
    @Published public private(set) var openReaderDocuments: [MarginDocument] = [] {
        didSet {
            if oldValue.map(\.id) != openReaderDocuments.map(\.id) { syncIPCStatusCache() }
        }
    }

    public var isLibraryVisible: Bool {
        if case .library = activeRoute { return true }
        return false
    }

    public var isDocumentReaderVisible: Bool {
        if case .documentReader = activeRoute { return true }
        return false
    }

    public var isMindMapVisible: Bool {
        guard case .studySet = activeRoute, let studySet = activeStudySet else { return false }
        return studySet.viewMode == .splitDocAndMindMap || studySet.viewMode == .mindMapOnly
    }

    public var activeReviewDeckID: String? {
        if case .reviewDeck(let deckID) = activeRoute { return deckID }
        return nil
    }

    /// An empty owner is a document-local record, never a synthetic learning set.
    /// A nil owner means that the current route does not accept reader annotations.
    public var readerAnnotationStudySetID: String? {
        switch activeRoute {
        case .documentReader: return ""
        case .studySet: return activeStudySet?.id
        case .library, .reviewDeck: return nil
        }
    }

    // Library State
    @Published public var workspaceMode: WorkspaceMode = .documents {
        didSet {
            guard oldValue != workspaceMode else { return }
            if isLibraryVisible { activeRoute = .library(section: workspaceMode) }
            syncIPCStatusCache()
        }
    }
    @Published public var libraryViewStyle: LibraryViewStyle = .grid
    @Published public var folders: [CategoryFolder] = []
    @Published public var documents: [MarginDocument] = [] {
        didSet { cachedAllUniqueTags = nil; cachedDocumentByID = nil }
    }
    @Published public var studySets: [StudySet] = [] {
        didSet { cachedAllUniqueTags = nil }
    }
    @Published public var allFlashcards: [Flashcard] = []
    @Published public var allReviewLogs: [ReviewLog] = []

    @Published public var selectedFolderID: String? = nil
    @Published public var selectedTag: String? = nil
    @Published public var showingTrash: Bool = false
    @Published public var librarySearchQuery: String = ""
    @Published public var selectedDocumentIDs: Set<String> = []
    @Published public var selectedStudySetIDs: Set<String> = []

    // Active Study Workspace State
    @Published public var activeStudySet: StudySet? = nil {
        willSet {
            if activeStudySet?.id != newValue?.id { postStudySetWillChangeNotification() }
        }
        didSet {
            if oldValue?.id != activeStudySet?.id || oldValue?.title != activeStudySet?.title
                || oldValue?.viewMode != activeStudySet?.viewMode {
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }
    @Published public var mountedDocuments: [MarginDocument] = []
    @Published public var activeDocument: MarginDocument? = nil {
        didSet { if oldValue?.id != activeDocument?.id { syncIPCStatusCache() } }
    }
    /// Distinguishes explicitly paged reader opens from native layout-driven progress.
    public internal(set) var explicitReaderOpenID: UUID?
    @Published public var activePageIndex: Int = 0 {
        didSet { if oldValue != activePageIndex { syncIPCStatusCache() } }
    }

    @Published public var excerpts: [Excerpt] = [] {
        didSet { cachedExcerptByID = nil; if filterCriteria.isActive { cachedVisibleMindMapNodes = nil } }
    }
    @Published public var annotations: [PageAnnotation] = []
    @Published public private(set) var virtualExcerptGroups: [String: String] = [:] {
        didSet { if filterCriteria.isActive { cachedVisibleMindMapNodes = nil } }
    }
    @Published public internal(set) var pdfExtendedNotes: [PDFExtendedNote] = []
    @Published public var virtualPDFEditorRequest: VirtualPDFEditorRequest?
    @Published public var isPDFPageOrganizerExpanded = false
    @Published public var nodes: [MindMapNode] = [] {
        didSet {
            cachedVisibleMindMapNodes = nil
            cachedAllUniqueTags = nil
            cachedNodeByID = nil
            // Publish after insertion/removal. Geometry-only drag updates keep the
            // cached count and do not repeat map filtering on every pointer event.
            if lastPublishedNodeCount != nodes.count {
                lastPublishedNodeCount = nodes.count
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }
    @Published public var frames: [MindMapFrame] = []
    @Published public var crossLinks: [CrossLink] = []
    @Published public var studySetFlashcards: [Flashcard] = []

    // Appearance & Tool Modes
    @Published public var theme: ThemePreset = .lightWhite {
        didSet {
            guard oldValue != theme else { return }
            persistWorkspacePreference("theme", value: theme.rawValue) { theme = oldValue }
        }
    }
    @Published public var pdfExtendedDefaultMode: PDFExtendedNote.Mode = .embedded {
        didSet {
            guard oldValue != pdfExtendedDefaultMode else { return }
            persistWorkspacePreference("reader.extended-note-mode", value: pdfExtendedDefaultMode.rawValue) {
                pdfExtendedDefaultMode = oldValue
            }
        }
    }

    /// Zero uses the page's automatic gutter width. A drag stores PDF points so zooming preserves its size.
    @Published public var pdfExtendedMarginWidth: Double = 0 {
        didSet {
            guard oldValue != pdfExtendedMarginWidth else { return }
            persistWorkspacePreference("reader.extended-note-margin-width", value: String(pdfExtendedMarginWidth)) {
                pdfExtendedMarginWidth = oldValue
            }
        }
    }

    @Published public var readerDisplayMode: ReaderDisplayMode = .continuous {
        didSet {
            guard oldValue != readerDisplayMode else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.display-mode", value: readerDisplayMode.rawValue) {
                readerDisplayMode = oldValue
            }
        }
    }
    /// Enables vertical two-page continuous spread (`PDFDisplayMode.twoUpContinuous`) when `readerDisplayMode == .continuous`.
    @Published public var readerTwoPageContinuous: Bool = false {
        didSet {
            guard oldValue != readerTwoPageContinuous else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.two-page-continuous", value: String(readerTwoPageContinuous)) {
                readerTwoPageContinuous = oldValue
            }
        }
    }

    @Published public var readerHandDoubleClickNote = false {
        didSet {
            guard oldValue != readerHandDoubleClickNote else { return }
            persistWorkspacePreference("reader.hand-double-click-note", value: String(readerHandDoubleClickNote)) {
                readerHandDoubleClickNote = oldValue
            }
        }
    }
    @Published public var isDocumentLibrarySidebarOpen: Bool = false {
        didSet {
            guard oldValue != isDocumentLibrarySidebarOpen else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.library-visible", value: String(isDocumentLibrarySidebarOpen)) { isDocumentLibrarySidebarOpen = oldValue }
        }
    }
    @Published public var readerShowsDocumentTabs: Bool = true {
        didSet {
            guard oldValue != readerShowsDocumentTabs else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.shows-tabs", value: String(readerShowsDocumentTabs)) { readerShowsDocumentTabs = oldValue }
        }
    }
    @Published public var readerShowsProgress: Bool = true {
        didSet {
            guard oldValue != readerShowsProgress else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.shows-progress", value: String(readerShowsProgress)) { readerShowsProgress = oldValue }
        }
    }
    @Published public var isReaderImmersive: Bool = false {
        didSet {
            guard oldValue != isReaderImmersive else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.immersive", value: String(isReaderImmersive)) { isReaderImmersive = oldValue }
        }
    }
    @Published public var readerShowsAnnotations: Bool = true {
        didSet {
            guard oldValue != readerShowsAnnotations else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.shows-annotations", value: String(readerShowsAnnotations)) { readerShowsAnnotations = oldValue }
        }
    }
    /// Reader-local brightness, never the physical display brightness.
    @Published public var readerBrightness: Double = 1.0 {
        didSet {
            guard oldValue != readerBrightness else { return }
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.brightness", value: String(readerBrightness)) { readerBrightness = oldValue }
        }
    }
    @Published public var readerEPUBFontFamily: String = "system" {
        didSet {
            guard oldValue != readerEPUBFontFamily else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.epub-font", value: readerEPUBFontFamily) { readerEPUBFontFamily = oldValue }
        }
    }
    @Published public var readerEPUBFontSize: Double = 16 {
        didSet {
            guard oldValue != readerEPUBFontSize else { return }
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.epub-font-size", value: String(readerEPUBFontSize)) { readerEPUBFontSize = oldValue }
        }
    }
    @Published public var readerEPUBLineSpacing: Double = 1.5 {
        didSet {
            guard oldValue != readerEPUBLineSpacing else { return }
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.epub-line-spacing", value: String(readerEPUBLineSpacing)) { readerEPUBLineSpacing = oldValue }
        }
    }
    @Published public var readerEPUBParagraphSpacing: Double = 0.6 {
        didSet {
            guard oldValue != readerEPUBParagraphSpacing else { return }
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.epub-paragraph-spacing", value: String(readerEPUBParagraphSpacing)) { readerEPUBParagraphSpacing = oldValue }
        }
    }
    @Published public var readerEPUBMargin: Double = 52 {
        didSet {
            guard oldValue != readerEPUBMargin else { return }
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.epub-margin", value: String(readerEPUBMargin)) { readerEPUBMargin = oldValue }
        }
    }
    @Published public var readerEPUBJustified: Bool = true {
        didSet {
            guard oldValue != readerEPUBJustified else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.epub-justified", value: String(readerEPUBJustified)) { readerEPUBJustified = oldValue }
        }
    }
    @Published public var studyLinkMode: StudyLinkMode = .both {
        didSet {
            guard oldValue != studyLinkMode else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("study.link-mode", value: studyLinkMode.rawValue) { studyLinkMode = oldValue }
        }
    }
    @Published public var readerToolMode: ReaderToolMode = .selectText {
        didSet {
            guard oldValue != readerToolMode else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.tool-mode", value: readerToolMode.rawValue) { readerToolMode = oldValue }
        }
    }
    @Published public var mindMapToolMode: MindMapToolMode = .select {
        didSet {
            guard oldValue != mindMapToolMode else { return }
            persistWorkspacePreference("map.tool-mode", value: mindMapToolMode.rawValue) { mindMapToolMode = oldValue }
        }
    }
    @Published public var activeColorIndex: Int = 0 {
        didSet {
            guard oldValue != activeColorIndex else { return }
            persistWorkspacePreference("excerpt.color", value: String(activeColorIndex)) { activeColorIndex = oldValue }
        }
    }
    @Published public var readerZoomScale: Double = 1.0 {
        didSet {
            guard oldValue != readerZoomScale else { return }
            syncActiveReaderViewportZoom(readerZoomScale)
            defer { syncIPCStatusCache() }
            queueWorkspacePreference("reader.zoom", value: String(readerZoomScale)) { readerZoomScale = oldValue }
        }
    }
    @Published public var mindMapZoomScale: Double = 1.0 {
        didSet {
            guard oldValue != mindMapZoomScale else { return }
            queueWorkspacePreference("map.zoom", value: String(mindMapZoomScale)) { mindMapZoomScale = oldValue }
        }
    }

    // Drawers, Popovers & Focus
    @Published public var isLeftDrawerOpen: Bool = true {
        didSet {
            guard oldValue != isLeftDrawerOpen else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.navigator-visible", value: String(isLeftDrawerOpen)) { isLeftDrawerOpen = oldValue }
        }
    }
    @Published public var activeDrawerTab: ReaderDrawerTab = .toc {
        didSet {
            guard oldValue != activeDrawerTab else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.navigator-tab", value: activeDrawerTab.rawValue) { activeDrawerTab = oldValue }
        }
    }
    @Published public var isCardInspectorOpen: Bool = false
    /// Ephemeral UI state for the embedded Xmind Format Inspector in Study mode.
    @Published public var isStudyXmindInspectorOpen: Bool = false
    /// Ephemeral minimum synthesis-pane width requested while an embedded side panel
    /// (Format Inspector or Marker drawer) is open; drives temporary split borrowing
    /// without mutating the user's persisted `StudySet.splitRatio`.
    @Published public var activeStudySidePanelMinSynthWidth: CGFloat = 0
    @Published public var editingNodeID: String? = nil
    @Published public var focusedNodeID: String? = nil {
        didSet { if oldValue != focusedNodeID { syncIPCStatusCache() } }
    }
    @Published public var selectedNodeIDs: Set<String> = []
    @Published public var studyXmindExportSelection: StudyXmindExportSelection? {
        didSet {
            if oldValue?.studyID != studyXmindExportSelection?.studyID ||
                oldValue?.visibleTopicCount != studyXmindExportSelection?.visibleTopicCount {
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }
    @Published public internal(set) var pendingStudyXmindFocus: StudyXmindFocusRequest?

    // Sub-MindMap, Branch Focus & Filtering
    @Published public var activeChildMindMapOwnerID: String? = nil {
        didSet {
            if oldValue != activeChildMindMapOwnerID {
                cachedVisibleMindMapNodes = nil
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }
    @Published public var focusedBranchNodeID: String? = nil {
        didSet {
            if oldValue != focusedBranchNodeID {
                cachedVisibleMindMapNodes = nil
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }
    @Published public var filterCriteria: MindMapFilterCriteria = MindMapFilterCriteria() {
        didSet {
            if oldValue != filterCriteria {
                cachedVisibleMindMapNodes = nil
                syncIPCStatusCache(recomputeVisibleCount: true)
            }
        }
    }

    // Overlays & Review Settings
    @Published public var uiPresentationRequest: MarginUIPresentationRequest? = nil
    @Published public var isOmniSearchPresented: Bool = false
    @Published public var omniSearchQuery: String = ""
    @Published public var isShortcutHUDPresented: Bool = false
    @Published public var isStudyNavigatorOpen: Bool = false {
        didSet { if oldValue != isStudyNavigatorOpen { syncIPCStatusCache() } }
    }
    @Published public private(set) var researchSettingsRevision: UInt64 = 0

    func didApplyResearchSettings() {
        researchSettingsRevision &+= 1
    }

    @Published public var researchBrowserCommandRequest: ResearchBrowserCommandRequest? = nil {
        didSet { if oldValue != researchBrowserCommandRequest { syncIPCStatusCache() } }
    }
    @Published public var researchBrowserCommandResult: ResearchBrowserCommandResult? = nil {
        didSet { if oldValue != researchBrowserCommandResult { syncIPCStatusCache() } }
    }
    @Published public var researchQueryRequest: MarginResearchQueryRequest? = nil {
        didSet { if oldValue != researchQueryRequest { syncIPCStatusCache() } }
    }
    @Published public var isResearchDrawerOpen: Bool = false {
        didSet {
            guard oldValue != isResearchDrawerOpen else { return }
            defer { syncIPCStatusCache() }
            persistWorkspacePreference("reader.inspector-visible", value: String(isResearchDrawerOpen)) { isResearchDrawerOpen = oldValue }
        }
    }
    @Published public var recallMaskEnabled: Bool = false {
        didSet {
            guard oldValue != recallMaskEnabled else { return }
            persistWorkspacePreference("excerpt.recall-mask", value: String(recallMaskEnabled)) { recallMaskEnabled = oldValue }
        }
    }
    @Published public var darkModePreserveImageColors: Bool = true {
        didSet {
            guard oldValue != darkModePreserveImageColors else { return }
            persistWorkspacePreference("reader.preserve-image-colors", value: String(darkModePreserveImageColors)) {
                darkModePreserveImageColors = oldValue
            }
        }
    }
    @Published public var secondaryReferenceDocumentID: String? = nil
    @Published public var previewedPDFReadingFolds: Set<UUID> = []
    @Published public var reviewAlgorithm: ReviewAlgorithm = .fsrs {
        didSet {
            guard oldValue != reviewAlgorithm else { return }
            persistWorkspacePreference("review.algorithm", value: reviewAlgorithm.rawValue) { reviewAlgorithm = oldValue }
        }
    }
    @Published public var contentMutationRevision: UInt64 = 0

    // Reading Location History (⌘[ / ⌘])
    @Published public var readingBackStack: [ReaderHistoryEntry] = [] {
        didSet { syncIPCStatusCache() }
    }
    @Published public var readingForwardStack: [ReaderHistoryEntry] = [] {
        didSet { syncIPCStatusCache() }
    }

    private var readerViewportLocations: [String: ReaderHistoryEntry] = [:]
    /// Mounted native reader handles measured page stepping and weighted book progress.
    public var readerViewportNavigationHandler: ((ReaderViewportNavigationCommand) -> Bool)?

    public func recordReaderViewport(documentID: String, pageIndex: Int, anchor: ReaderViewportAnchor) {
        guard cachedReaderDocument(for: documentID) != nil else { return }
        let entry = ReaderHistoryEntry(documentID: documentID, pageIndex: pageIndex, viewportAnchor: anchor)
        if readerViewportLocations[documentID] != entry { readerViewportLocations[documentID] = entry }
        if readerViewportLocations.count > 120 {
            let visible = Set(openReaderDocuments.map(\.id) + mountedDocuments.map(\.id))
            readerViewportLocations = readerViewportLocations.filter { visible.contains($0.key) }
        }
    }

    func syncActiveReaderViewportZoom(_ zoom: Double) {
        let clamped = zoom.isFinite ? min(5, max(0.25, zoom)) : 1.0
        if let docID = activeDocument?.id, let entry = readerViewportLocations[docID],
           let existing = entry.viewportAnchor, abs(existing.zoom - clamped) > 0.0001 {
            let updatedAnchor = ReaderViewportAnchor(kind: existing.kind, x: existing.x, y: existing.y, zoom: clamped)
            readerViewportLocations[docID] = ReaderHistoryEntry(
                documentID: entry.documentID,
                pageIndex: entry.pageIndex,
                viewportAnchor: updatedAnchor
            )
        }
        if var published = MarginLiveTelemetryBridge.shared.currentPublishedViewport(),
           published.documentID == activeDocument?.id,
           abs(published.zoomScale - clamped) > 0.0001 {
            published.zoomScale = clamped
            MarginLiveTelemetryBridge.shared.updateViewport(published)
        }
    }

    public func readingHistoryEntry(documentID: String, pageIndex: Int) -> ReaderHistoryEntry {
        if let entry = readerViewportLocations[documentID] {
            if entry.pageIndex == max(0, pageIndex) { return entry }
            // In continuous PDF mode currentPage is the dominant page, while the
            // currentDestination may be on the preceding page at the viewport top.
            if entry.viewportAnchor?.kind == "pdf",
               activeDocument?.id == documentID, pageIndex == activePageIndex {
                return entry
            }
        }
        return ReaderHistoryEntry(documentID: documentID, pageIndex: pageIndex)
    }

    // Live Jump & Toast Signals
    @Published public var latestPulseJump: PulseJumpRequest? = nil
    @Published public var mindMapCenterTrigger: UUID = UUID()
    @Published public var mindMapFitAllTrigger: UUID = UUID()
    @Published public var layoutRefreshTrigger: UUID = UUID()
    @Published public var toastMessage: String? = nil

    private var darwinNotifyToken: Int32 = -1
    var suppressDarwinUntilUptimeNs: UInt64 = 0
    private var backgroundReloadTask: Task<Void, Never>?
    private var databaseNotificationTask: Task<Void, Never>?
    private var reloadGeneration: UInt64 = 0
    var isApplyingRepositorySnapshot = false
    var preferenceTokens: [String: String] = [:]
    var preferenceRecords: [String: MarginPreferenceRecord] = [:]
    var legacyDefaultsObservation: AnyCancellable?
    var preferencePersistenceTask: Task<Void, Never>?
    var preferenceWorker: Task<MarginPreferenceSyncResult, Error>?
    var preferenceCompletionTask: Task<Void, Never>?
    var preferenceWorkerGeneration: UInt64 = 0
    var preferencePersistenceFailures: [String: Error] = [:]
    var legacyMigrationCompleted = false
    var legacyObservedValues: [String: MarginPreferenceValue] = [:]
    var pendingPreferenceValues: [String: MarginPreferenceValue] = [:]
    var pendingPreferenceExpected: [String: MarginPreferenceRecord] = [:]
    var inFlightPreferenceValues: [String: MarginPreferenceValue] = [:]
    var inFlightPreferenceExpected: [String: MarginPreferenceRecord] = [:]
    private var isPostingStudySetTransition = false
    private var isDiscardingUnavailableStudySet = false

    // Passive reader events are values, not workspace content mutations.
    private let readerProgressCommitGate = MarginReaderProgressCommitGate()
    private var pendingReaderProgress: [String: MarginReaderProgressSample] = [:]
    private var readerProgressPersistenceTask: Task<Void, Never>?
    private var readerProgressWorker: Task<Void, Error>?
    private var readerProgressRevision: UInt64 = 0
    private var preferenceSnapshotRevision: UInt64 = 0
    private var acceptedReaderProgressEvents = 0
    private var duplicateReaderProgressEvents = 0
    private var completedReaderProgressBatches = 0
    private var readerProgressRetryAttempt = 0
    private var smartCropWorkers: [String: (token: UUID, task: Task<MarginDocument?, Error>)] = [:]

    public var palette: MarginThemePalette {
        MarginTokens.palette(for: theme)
    }

    public convenience init(
        database: MarginDatabase,
        indexingScope: MarginDocumentIndexingScope = MarginDocumentIndexingScope(),
        preferencePersistencePolicy: MarginPreferencePersistencePolicy = .background
    ) {
        self.init(
            database: database, isDefaultStore: false, indexingScope: indexingScope,
            preferencePersistencePolicy: preferencePersistencePolicy
        )
    }

    public convenience init(
        database: MarginDatabase,
        repository: any WorkspaceRepository,
        indexingScope: MarginDocumentIndexingScope = MarginDocumentIndexingScope(),
        preferencePersistencePolicy: MarginPreferencePersistencePolicy = .background
    ) {
        self.init(
            database: database, isDefaultStore: false, repository: repository, indexingScope: indexingScope,
            preferencePersistencePolicy: preferencePersistencePolicy
        )
    }

    // Internal access allows isolated tests to exercise the live IPC publication path.
    init(
        database: MarginDatabase,
        isDefaultStore: Bool,
        repository: (any WorkspaceRepository)? = nil,
        indexingScope: MarginDocumentIndexingScope = MarginDocumentIndexingScope(),
        preferencePersistencePolicy: MarginPreferencePersistencePolicy = .background
    ) {
        self.database = database
        self.repository = repository ?? MarginWorkspaceRepository(database: database)
        self.documentIndexingScope = indexingScope
        self.preferencePersistencePolicy = preferencePersistencePolicy
        self.isDefaultStore = isDefaultStore
        self.mirrorsLegacyUserDefaults = isDefaultStore
            && ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1"
            && !CommandLine.arguments.contains("--headless")
            && NSApp?.activationPolicy() != .prohibited
        legacyMigrationCompleted = !mirrorsLegacyUserDefaults
        if mirrorsLegacyUserDefaults { legacyObservedValues = persistedLegacyPreferenceValues() }
        reloadAll()
        syncIPCStatusCache(recomputeVisibleCount: true)
        registerDarwinObserver()
        registerLegacyPreferenceObserver()
        migrateLegacyPreferencesIfNeeded()
    }

    deinit {
        backgroundReloadTask?.cancel()
        databaseNotificationTask?.cancel()
        preferencePersistenceTask?.cancel()
        preferenceWorker?.cancel()
        preferenceCompletionTask?.cancel()
        readerProgressPersistenceTask?.cancel()
        // An already-started value-only database batch is allowed to finish.
        if darwinNotifyToken != -1 {
            notify_cancel(darwinNotifyToken)
        }
    }

    private func registerDarwinObserver() {
        var token: Int32 = 0
        let status = notify_register_dispatch(
            database.changeNotificationName,
            &token,
            DispatchQueue.main
        ) { [weak self] (_: Int32) in
            Task { @MainActor [weak self] in
                self?.scheduleDatabaseNotificationReload()
            }
        }
        if status == NOTIFY_STATUS_OK {
            self.darwinNotifyToken = token
        }
    }

    /// Keep a trailing refresh even when an external writer notifies during a local mutation.
    private func scheduleDatabaseNotificationReload() {
        if autoNotebookVersions { versionAutosave.changed() }
        guard databaseNotificationTask == nil else { return }
        databaseNotificationTask = Task { @MainActor [weak self] in
            do {
                // Collapse a burst into one read without extending the delay for each notification.
                try await Task.sleep(nanoseconds: 20_000_000)
                while !Task.isCancelled {
                    guard let deadline = self?.suppressDarwinUntilUptimeNs else { return }
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now < deadline {
                        try await Task.sleep(nanoseconds: deadline - now)
                        continue
                    }
                    guard let self, !Task.isCancelled else { return }
                    self.databaseNotificationTask = nil
                    self.reloadAllInBackground()
                    return
                }
            } catch {
                // Cancellation means a synchronous reload or a newer explicit request owns refresh.
            }
        }
    }

    func performMutation<T>(_ block: () throws -> T) rethrows -> T {
        suppressDarwinUntilUptimeNs = DispatchTime.now().uptimeNanoseconds + 60_000_000
        defer {
            suppressDarwinUntilUptimeNs = DispatchTime.now().uptimeNanoseconds + 60_000_000
            contentMutationRevision &+= 1
            if autoNotebookVersions { versionAutosave.changed() }
            syncIPCStatusCache(recomputeVisibleCount: true)
        }
        return try block()
    }

    /// Preference changes invalidate in-flight reads without invalidating content layout.
    func invalidatePreferenceSnapshot() {
        preferenceSnapshotRevision &+= 1
    }

    public func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self?.toastMessage == text {
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Reload & Computed Helpers

    /// Retains immediate completion for IPC, headless snapshots and existing mutation callers.
    public func reloadAll() {
        invalidateBackgroundReload()
        do {
            let snapshot = try MarginWorkspaceRepository.readWorkspace(
                database: database,
                activeStudySetID: activeStudySet?.id
            )
            applyWorkspaceSnapshot(snapshot)
            libraryMetadataUpdateSubject.send(())
        } catch {
            showToast("工作区刷新失败：\(error.localizedDescription)")
        }
    }

    /// Database change notifications use the repository actor rather than reading on MainActor.
    public func reloadAllInBackground() {
        invalidateBackgroundReload()
        let generation = reloadGeneration
        let mutationRevision = contentMutationRevision
        let progressRevision = readerProgressRevision
        let preferenceRevision = preferenceSnapshotRevision
        let studySetID = activeStudySet?.id
        let documentID = activeDocument?.id
        let route = activeRoute
        let repository = self.repository
        backgroundReloadTask = Task { @MainActor [weak self, repository] in
            do {
                let snapshot = try await repository.loadWorkspace(activeStudySetID: studySetID)
                guard !Task.isCancelled, let self, self.reloadGeneration == generation else { return }
                self.backgroundReloadTask = nil
                guard self.contentMutationRevision == mutationRevision,
                      self.readerProgressRevision == progressRevision,
                      self.preferenceSnapshotRevision == preferenceRevision,
                      self.activeStudySet?.id == studySetID,
                      self.activeDocument?.id == documentID,
                      self.activeRoute == route else {
                    // An edit or navigation overtook this read. Keep its state and request fresh data.
                    self.reloadAllInBackground()
                    return
                }
                self.applyWorkspaceSnapshot(snapshot)
                self.libraryMetadataUpdateSubject.send(())
            } catch is CancellationError {
                // A newer request owns publication.
            } catch {
                guard !Task.isCancelled, let self, self.reloadGeneration == generation else { return }
                self.backgroundReloadTask = nil
                self.showToast("工作区刷新失败：\(error.localizedDescription)")
            }
        }
    }

    private func invalidateBackgroundReload() {
        reloadGeneration &+= 1
        backgroundReloadTask?.cancel()
        backgroundReloadTask = nil
        databaseNotificationTask?.cancel()
        databaseNotificationTask = nil
    }

    private func applyWorkspaceSnapshot(_ snapshot: MarginWorkspaceSnapshot) {
        let wasApplyingSnapshot = isApplyingRepositorySnapshot
        isApplyingRepositorySnapshot = true
        let incomingDocuments = snapshot.documents.map(documentApplyingPendingProgress)
        let foldersChanged = folders != snapshot.folders
        let docsExactChanged = documents != incomingDocuments
        let docsContentChanged = docsExactChanged && !Self.documentsHaveSameContent(documents, incomingDocuments)
        let studySetsChanged = studySets != snapshot.studySets
        let flashcardsChanged = allFlashcards != snapshot.flashcards
        let reviewLogsChanged = allReviewLogs != snapshot.reviewLogs
        var contentChanged = foldersChanged || docsContentChanged || studySetsChanged || flashcardsChanged || reviewLogsChanged
        defer {
            isApplyingRepositorySnapshot = wasApplyingSnapshot
            syncIPCStatusCache(recomputeVisibleCount: contentChanged)
        }
        if let savedTheme = snapshot.theme, theme != savedTheme { theme = savedTheme }
        if let savedAlgorithm = snapshot.reviewAlgorithm, reviewAlgorithm != savedAlgorithm {
            reviewAlgorithm = savedAlgorithm
        }
        if foldersChanged { folders = snapshot.folders }
        if docsExactChanged {
            invalidateHistoryForReorderedPDFs(current: documents, incoming: incomingDocuments)
            documents = incomingDocuments
        }
        if studySetsChanged { studySets = snapshot.studySets }
        if flashcardsChanged { allFlashcards = snapshot.flashcards }
        if reviewLogsChanged { allReviewLogs = snapshot.reviewLogs }

        let liveDocuments = Dictionary(uniqueKeysWithValues: incomingDocuments.filter { !$0.isTrashed }.map { ($0.id, $0) })
        let readerTabs = openReaderDocuments.compactMap { liveDocuments[$0.id] }
        if openReaderDocuments != readerTabs { openReaderDocuments = readerTabs }

        if case .documentReader(let documentID) = activeRoute {
            if let document = readerTabs.first(where: { $0.id == documentID }) {
                if mountedDocuments != readerTabs { mountedDocuments = readerTabs }
                if activeDocument != document { activeDocument = document }
                if activePageIndex != document.currentPage { activePageIndex = document.currentPage }
                loadDocumentOwnedContents(documentID: documentID)
            } else if let replacement = readerTabs.first {
                openDocument(replacement)
                contentChanged = true
            } else {
                openLibrary(section: .documents)
                contentChanged = true
            }
        } else if let studySnapshot = snapshot.activeStudySet {
            if activeStudySet != studySnapshot.studySet {
                activeStudySet = studySnapshot.studySet
                contentChanged = true
            }
            let studyContentChanged = applyStudySetSnapshot(studySnapshot)
            contentChanged = contentChanged || studyContentChanged
        } else if activeStudySet != nil {
            // This persisted scope has gone away; a draft flush could recreate deleted records.
            let wasDiscarding = isDiscardingUnavailableStudySet
            isDiscardingUnavailableStudySet = true
            defer { isDiscardingUnavailableStudySet = wasDiscarding }
            closeStudySet()
            if !excerpts.isEmpty { excerpts = [] }
            if !virtualExcerptGroups.isEmpty { virtualExcerptGroups = [:] }
            if !annotations.isEmpty { annotations = [] }
            if !pdfExtendedNotes.isEmpty { pdfExtendedNotes = [] }
            if !nodes.isEmpty { nodes = [] }
            if !frames.isEmpty { frames = [] }
            if !crossLinks.isEmpty { crossLinks = [] }
            if !studySetFlashcards.isEmpty { studySetFlashcards = [] }
            contentChanged = true
        }
        if let pendingReviewUI = database.getSetting(forKey: "review.ui.command"),
           !pendingReviewUI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            contentChanged = true
        }
        if contentChanged { contentMutationRevision &+= 1 }
        if !snapshot.preferenceRecords.isEmpty {
            applyPreferenceSnapshot(snapshot.preferenceRecords)
        }
    }

    private func invalidateHistoryForReorderedPDFs(current: [MarginDocument], incoming: [MarginDocument]) {
        let byID = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
        let changed = Set(current.compactMap { document -> String? in
            guard let previous = document.virtualPDF?.pages,
                  let next = byID[document.id]?.virtualPDF?.pages,
                  !next.starts(with: previous) else { return nil }
            return document.id
        })
        guard !changed.isEmpty else { return }
        // Position-only history and old undo payloads contain ordinal pages.
        // They cannot be replayed after those positions acquire new meanings.
        readingBackStack.removeAll { changed.contains($0.documentID) }
        readingForwardStack.removeAll { changed.contains($0.documentID) }
        for id in changed { MarginUndoManager.shared.clearHistory(forDocumentID: id) }
        for study in studySets where !changed.isDisjoint(with: study.documentIDs) {
            MarginUndoManager.shared.clearHistory(forStudySetID: study.id)
        }
    }

    public func reloadActiveStudySetContents(for studySet: StudySet) {
        guard activeStudySet?.id == studySet.id else { return }
        guard let currentStudySet = database.getStudySet(id: studySet.id), !currentStudySet.isTrashed else {
            reloadAll()
            return
        }
        let previousViewMode = activeStudySet?.viewMode
        let snapshot: MarginStudySetSnapshot
        do {
            snapshot = try MarginWorkspaceRepository.readStudySet(database: database, studySet: currentStudySet, documents: documents)
        } catch {
            showToast(error.localizedDescription)
            return
        }
        let wasApplyingSnapshot = isApplyingRepositorySnapshot
        isApplyingRepositorySnapshot = true
        if activeStudySet != currentStudySet { activeStudySet = currentStudySet }
        var contentChanged = applyStudySetSnapshot(snapshot)
        if let pendingReviewUI = database.getSetting(forKey: "review.ui.command"),
           !pendingReviewUI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            contentChanged = true
        }
        if contentChanged { contentMutationRevision &+= 1 }
        isApplyingRepositorySnapshot = wasApplyingSnapshot
        syncIPCStatusCache(recomputeVisibleCount: contentChanged || previousViewMode != currentStudySet.viewMode)
    }

    /// Applies only changed values; progress-only snapshots do not rebuild mind maps.
    private func applyStudySetSnapshot(_ snapshot: MarginStudySetSnapshot) -> Bool {
        let incomingDocuments = snapshot.documents.filter { !$0.isTrashed }.map(documentApplyingPendingProgress)
        let mountedExactChanged = mountedDocuments != incomingDocuments
        let mountedContentChanged = mountedExactChanged && !Self.documentsHaveSameContent(mountedDocuments, incomingDocuments)
        let excerptsChanged = excerpts != snapshot.excerpts
        let virtualGroupsChanged = virtualExcerptGroups != snapshot.virtualExcerptGroups
        let annotationsChanged = annotations != snapshot.annotations
        let extendedNotesChanged = pdfExtendedNotes != snapshot.pdfExtendedNotes
        let nodesChanged = nodes != snapshot.nodes
        let framesChanged = frames != snapshot.frames
        let crossLinksChanged = crossLinks != snapshot.crossLinks
        let flashcardsChanged = studySetFlashcards != snapshot.flashcards
        let contentChanged = mountedContentChanged || excerptsChanged || virtualGroupsChanged
            || annotationsChanged || extendedNotesChanged || nodesChanged
            || framesChanged || crossLinksChanged || flashcardsChanged
        let existingDocs = documentIndexByID()
        let additionalDocuments = incomingDocuments.filter { existingDocs[$0.id] == nil }
        if !additionalDocuments.isEmpty { documents.append(contentsOf: additionalDocuments) }
        if mountedExactChanged { mountedDocuments = incomingDocuments }
        let nextDocument = snapshot.studySet.activeDocumentID.flatMap { activeID in
            incomingDocuments.first(where: { $0.id == activeID })
        } ?? incomingDocuments.first
        if activeDocument != nextDocument { activeDocument = nextDocument }
        let nextPageIndex = nextDocument?.currentPage ?? 0
        if activePageIndex != nextPageIndex { activePageIndex = nextPageIndex }
        if virtualGroupsChanged { virtualExcerptGroups = snapshot.virtualExcerptGroups }
        if excerptsChanged { excerpts = snapshot.excerpts }
        if annotationsChanged { annotations = snapshot.annotations }
        if extendedNotesChanged { pdfExtendedNotes = snapshot.pdfExtendedNotes }
        if nodesChanged { nodes = snapshot.nodes }
        if framesChanged { frames = snapshot.frames }
        if crossLinksChanged { crossLinks = snapshot.crossLinks }
        if flashcardsChanged { studySetFlashcards = snapshot.flashcards }
        return contentChanged
    }

    /// O(1) indexed lookups backed by lazily-maintained dictionaries invalidated on mutation.
    public func documentIndexByID() -> [String: MarginDocument] {
        if let cached = cachedDocumentByID { return cached }
        var map = Dictionary<String, MarginDocument>(minimumCapacity: documents.count)
        for d in documents { map[d.id] = d }
        cachedDocumentByID = map
        return map
    }

    public func nodeIndexByID() -> [String: MindMapNode] {
        if let cached = cachedNodeByID { return cached }
        var map = Dictionary<String, MindMapNode>(minimumCapacity: nodes.count)
        for n in nodes { map[n.id] = n }
        cachedNodeByID = map
        return map
    }

    public func excerptIndexByID() -> [String: Excerpt] {
        if let cached = cachedExcerptByID { return cached }
        var map = Dictionary<String, Excerpt>(minimumCapacity: excerpts.count)
        for e in excerpts { map[e.id] = e }
        cachedExcerptByID = map
        return map
    }

    private static func documentsHaveSameContent(
        _ lhs: [MarginDocument], _ rhs: [MarginDocument]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { left, right in
            var comparable = left
            comparable.currentPage = right.currentPage
            comparable.readingProgress = right.readingProgress
            comparable.lastOpenedAt = right.lastOpenedAt
            comparable.smartCropEnabled = right.smartCropEnabled
            return comparable == right
        }
    }

    public var allUniqueTags: [String] {
        if let cached = cachedAllUniqueTags { return cached }
        var set = Set<String>()
        for d in documents where !d.isTrashed { set.formUnion(d.tags) }
        for s in studySets where !s.isTrashed { set.formUnion(s.tags) }
        for n in nodes { set.formUnion(n.tags) }
        let sorted = set.sorted()
        cachedAllUniqueTags = sorted
        return sorted
    }

    public var visibleMindMapNodes: [MindMapNode] {
        if let cached = cachedVisibleMindMapNodes { return cached }
        var pool: [MindMapNode]
        if let owner = activeChildMindMapOwnerID {
            pool = nodes.filter { $0.childMindMapOwnerID == owner || $0.id == owner }
        } else {
            // Fast path: when no node belongs to a child mind map, avoid an array copy.
            let hasChildMapOwned = nodes.contains { $0.childMindMapOwnerID != nil }
            pool = hasChildMapOwned ? nodes.filter { $0.childMindMapOwnerID == nil } : nodes
        }
        if let focusRoot = focusedBranchNodeID {
            let allowed = collectSubtreeIDs(rootID: focusRoot, in: pool)
            pool = pool.filter { allowed.contains($0.id) }
        }
        // Exclude descendants of collapsed nodes unless searching explicitly
        if filterCriteria.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let hasCollapsed = pool.contains(where: \.isCollapsed)
            if hasCollapsed {
                var nodeMap = Dictionary<String, MindMapNode>(minimumCapacity: pool.count)
                for n in pool { nodeMap[n.id] = n }
                pool = pool.filter { node in
                    var cursor = node.parentID
                    var guardDepth = 0
                    while let pid = cursor, guardDepth < 128 {
                        guardDepth += 1
                        if let ancestor = nodeMap[pid], ancestor.isCollapsed {
                            return false
                        }
                        cursor = nodeMap[pid]?.parentID
                    }
                    return true
                }
            }
        }
        if filterCriteria.isActive {
            let excerptMap = excerptIndexByID()
            var sources: Set<String> = []
            if !filterCriteria.documentIDs.isEmpty {
                sources = Set(excerpts.lazy.filter { self.filterCriteria.documentIDs.contains($0.documentID) }.map(\.id))
                let groups = Set(sources.compactMap { virtualExcerptGroups[$0] })
                sources.formUnion(groups)
                if !groups.isEmpty {
                    for (member, group) in virtualExcerptGroups where groups.contains(group) { sources.insert(member) }
                }
            }
            pool = pool.filter { node in
                let exc = node.excerptID.flatMap { excerptMap[$0] }
                return filterCriteria.matches(node: node, excerpt: exc,
                                              additionalExcerpts: node.mergedExcerptIDs.compactMap { excerptMap[$0] }, documentSourceIDs: sources)
            }
        }
        cachedVisibleMindMapNodes = pool
        return pool
    }

    func collectSubtreeIDs(
        rootID: String,
        in pool: [MindMapNode],
        includeChildMindMapOwned: Bool = false
    ) -> Set<String> {
        var childrenMap: [String: [String]] = [:]
        for n in pool {
            if let pid = n.parentID {
                childrenMap[pid, default: []].append(n.id)
            }
            if includeChildMindMapOwned, let ownerID = n.childMindMapOwnerID {
                childrenMap[ownerID, default: []].append(n.id)
            }
        }
        var visited: Set<String> = [rootID]
        var stack: [String] = [rootID]
        while let cur = stack.popLast() {
            for child in childrenMap[cur] ?? [] where !visited.contains(child) {
                visited.insert(child)
                stack.append(child)
            }
        }
        return visited
    }

    // MARK: - Folders & Document Import

    @discardableResult
    public func createFolder(name: String, parentID: String? = nil) -> CategoryFolder {
        let folder = CategoryFolder(name: name, parentID: parentID, sortOrder: folders.count)
        performMutation {
            try? database.upsertFolder(folder)
        }
        folders = database.listFolders()
        return folder
    }

    public func renameFolder(id: String, newName: String) {
        do {
            try performMutation {
                try database.inTransaction {
                    guard var folder = database.getFolder(id: id) else { return }
                    guard folder.name != newName else { return }
                    folder.name = newName
                    try database.upsertFolder(folder)
                }
            }
            let refreshed = database.listFolders()
            if folders != refreshed { folders = refreshed }
        } catch {
            showToast("文件夹重命名失败：\(error.localizedDescription)")
        }
    }

    public func deleteFolder(id: String) {
        performMutation { try? database.deleteFolder(id: id) }
        folders = database.listFolders()
    }

    @discardableResult
    public func importDocuments(urls: [URL], folderID: String?) -> [MarginDocument] {
        importDocuments(urls: urls, intoFolderID: folderID)
    }

    public func attachDocumentToStudySet(documentID: String, studySetID: String) {
        attachDocument(documentID, toStudySetID: studySetID)
    }

    @discardableResult
    public func importDocuments(urls: [URL], intoFolderID folderID: String? = nil) -> [MarginDocument] {
        let importer = MarginDocumentImportService(database: database, indexingScope: documentIndexingScope)
        var imported: [MarginDocument] = []
        var failures: [String] = []
        for url in urls {
            do {
                let document = try performMutation {
                    try importer.importDocument(at: url, folderID: folderID)
                }
                imported.append(document)
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        documents = database.listDocuments(includeTrashed: true)
        if let firstFailure = failures.first {
            let prefix = imported.isEmpty ? "" : "已导入 \(imported.count) 份文档；"
            showToast("\(prefix)\(failures.count) 份导入失败：\(firstFailure)")
        } else if !imported.isEmpty {
            showToast("已导入 \(imported.count) 份文档")
        }
        return imported
    }

    /// Interactive imports keep provider conversion and SQLite work off MainActor.
    /// Existing synchronous imports remain available for deterministic callers.
    public func importDocumentsInBackground(
        urls: [URL], intoFolderID folderID: String? = nil
    ) async -> [MarginDocument] {
        let importer = MarginDocumentImportService(database: database, indexingScope: documentIndexingScope)
        let worker = Task.detached(priority: .userInitiated) {
            () -> (imported: [MarginDocument], failures: [String]) in
            var imported: [MarginDocument] = []
            var failures: [String] = []
            for url in urls {
                if Task.isCancelled { break }
                do {
                    let document = try autoreleasepool {
                        try importer.importDocument(at: url, folderID: folderID)
                    }
                    imported.append(document)
                } catch is CancellationError {
                    break
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            return (imported, failures)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !result.imported.isEmpty {
            contentMutationRevision &+= 1
            await refreshDocumentListAfterImport()
            // Guarantee newly imported documents are immediately present in `self.documents`
            // even if a concurrent revision bump caused the background reload retry loop to defer.
            for importedDoc in result.imported {
                if !documents.contains(where: { $0.id == importedDoc.id }) {
                    documents.insert(importedDoc, at: 0)
                }
            }
            syncIPCStatusCache()
        }
        if let firstFailure = result.failures.first {
            let prefix = result.imported.isEmpty ? "" : "已导入 \(result.imported.count) 份文档；"
            showToast("\(prefix)\(result.failures.count) 份导入失败：\(firstFailure)")
        } else if !result.imported.isEmpty {
            showToast("已导入 \(result.imported.count) 份文档")
        }
        return result.imported
    }

    private func refreshDocumentListAfterImport() async {
        let database = self.database
        // Retry a read overtaken by an edit; never replace newer in-memory metadata.
        for _ in 0..<3 {
            let contentRevision = contentMutationRevision
            let progressRevision = readerProgressRevision
            let preferenceRevision = preferenceSnapshotRevision
            let loaded = await Task.detached(priority: .userInitiated) {
                database.listDocuments(includeTrashed: true)
            }.value
            guard contentMutationRevision == contentRevision,
                  readerProgressRevision == progressRevision,
                  preferenceSnapshotRevision == preferenceRevision else { continue }
            let updated = loaded.map(documentApplyingPendingProgress)
            if documents != updated { documents = updated }
            return
        }
        reloadAllInBackground()
    }

    public func moveDocumentToTrash(_ id: String, isTrashed: Bool = true) {
        guard var doc = database.getDocument(id: id) else { return }
        doc.isTrashed = isTrashed
        performMutation { try? database.upsertDocument(doc) }
        documents = database.listDocuments(includeTrashed: true)
        if isTrashed { closeReaderDocument(id) }
        if let studySet = activeStudySet { reloadActiveStudySetContents(for: studySet) }
    }

    public func trashDocument(id: String) {
        moveDocumentToTrash(id, isTrashed: true)
        selectedDocumentIDs.remove(id)
        showToast("已移入回收站")
    }

    public func trashStudySet(id: String) {
        guard var ss = database.getStudySet(id: id) else { return }
        ss.isTrashed = true
        performMutation { try? database.upsertStudySet(ss) }
        selectedStudySetIDs.remove(id)
        studySets = database.listStudySets(includeTrashed: true)
        if activeStudySet?.id == id {
            let wasDiscarding = isDiscardingUnavailableStudySet
            isDiscardingUnavailableStudySet = true
            closeStudySet()
            isDiscardingUnavailableStudySet = wasDiscarding
        }
        showToast("已移入回收站")
    }

    /// Permanently deletes a document (whether live or already in Trash), removing ONLY its managed
    /// copy inside app storage while leaving any external original local file untouched.
    public func deleteDocumentPermanently(id: String) {
        pendingReaderProgress.removeValue(forKey: id)
        do {
            try database.deleteDocumentPermanently(id: id)
        } catch {
            showToast("彻底删除文档失败：\(error.localizedDescription)")
            return
        }
        MarginUndoManager.shared.clearHistory(forDocumentID: id)
        selectedDocumentIDs.remove(id)
        closeReaderDocument(id)
        documents = database.listDocuments(includeTrashed: true)
        studySets = database.listStudySets(includeTrashed: true)
        if let studySet = activeStudySet {
            reloadActiveStudySetContents(for: studySet)
        }
        allFlashcards = database.listFlashcards()
        showToast("已彻底删除（原本地文件不受影响）")
    }

    /// Permanently deletes a study set (whether live or already in Trash) without touching any external files.
    public func deleteStudySetPermanently(id: String) {
        do {
            try database.deleteStudySetPermanently(id: id)
        } catch {
            showToast("彻底删除学习集失败：\(error.localizedDescription)")
            return
        }
        MarginUndoManager.shared.clearHistory(forStudySetID: id)
        selectedStudySetIDs.remove(id)
        studySets = database.listStudySets(includeTrashed: true)
        allFlashcards = database.listFlashcards()
        if activeStudySet?.id == id {
            let wasDiscarding = isDiscardingUnavailableStudySet
            isDiscardingUnavailableStudySet = true
            closeStudySet()
            isDiscardingUnavailableStudySet = wasDiscarding
        }
        showToast("已彻底删除学习集")
    }

    /// Explicit navigation retains immediate persistence and model updates.
    /// Passive PDF/EPUB scrolling should use recordReaderProgress instead.
    public func updateDocumentProgress(documentID: String, pageIndex: Int) {
        if documentID == secondaryReferenceDocumentID, attachedNotebookComparison != nil, let primary = activeDocument {
            if let page = attachedComparisonPage(from: documentID, pageIndex: pageIndex), page < primary.pageCount {
                updateDocumentProgress(documentID: primary.id, pageIndex: page)
            }
            return
        }
        guard let document = cachedReaderDocument(for: documentID)
            ?? database.getDocument(id: documentID) else { return }
        let clamped = max(0, min(pageIndex, max(1, document.pageCount) - 1))
        if activeDocument?.id == documentID, activePageIndex != clamped {
            activePageIndex = clamped
        }
        guard pendingReaderProgress[documentID] != nil || document.currentPage != clamped else { return }

        let sample = MarginReaderProgressSample(documentID: documentID, pageIndex: clamped, filePath: document.filePath)
        readerProgressCommitGate.register(sample)
        pendingReaderProgress[documentID] = sample
        readerProgressRevision &+= 1
        do {
            let saved = try database.updateDocumentReadingProgress(
                documentID: documentID, pageIndex: clamped, lastOpenedAt: sample.recordedAt, expectedFilePath: sample.filePath,
                ifCurrent: { [gate = readerProgressCommitGate] in gate.isCurrent(sample) }
            )
            if saved != nil { publishReaderProgress(sample) }
            pendingReaderProgress.removeValue(forKey: documentID)
            readerProgressCommitGate.finish(sample)
        } catch {
            // Keep the value for an explicit flush/retry; never replay old metadata.
            publishReaderProgress(sample)
            scheduleReaderProgressPersistence()
            showToast("阅读进度保存失败：\(error.localizedDescription)")
        }
    }

    /// Records native scrolling without reading SQLite, indexing text or invalidating
    /// the mind-map content revision. One pending value is retained per document.
    public func recordReaderProgress(documentID: String, pageIndex: Int) {
        if documentID == secondaryReferenceDocumentID, attachedNotebookComparison != nil, let primary = activeDocument {
            if let page = attachedComparisonPage(from: documentID, pageIndex: pageIndex), page < primary.pageCount {
                recordReaderProgress(documentID: primary.id, pageIndex: page)
            }
            return
        }
        guard let document = cachedReaderDocument(for: documentID) else { return }
        let clamped = max(0, min(pageIndex, max(1, document.pageCount) - 1))
        let current = pendingReaderProgress[documentID]?.pageIndex ?? document.currentPage
        guard current != clamped else {
            duplicateReaderProgressEvents += 1
            return
        }

        let sample = MarginReaderProgressSample(documentID: documentID, pageIndex: clamped, filePath: document.filePath)
        readerProgressCommitGate.register(sample)
        pendingReaderProgress[documentID] = sample
        readerProgressRevision &+= 1
        acceptedReaderProgressEvents += 1
        readerProgressRetryAttempt = 0

        if activeDocument?.id == documentID {
            if activePageIndex != clamped { activePageIndex = clamped }
        } else if let index = mountedDocuments.firstIndex(where: { $0.id == documentID }) {
            // Older secondary-pane consumers still read the mounted document value.
            let updated = sample.applying(to: mountedDocuments[index])
            if mountedDocuments[index] != updated { mountedDocuments[index] = updated }
        }
        scheduleReaderProgressPersistence()
    }

    /// Reconcile a freshly opened native document with current metadata, including shrinkage.
    /// This merges into the latest record and never overwrites a concurrent rename or tags.
    @discardableResult
    public func reconcileReaderPageCount(documentID: String, pageCount: Int, expectedFilePath: String) -> Bool {
        guard pageCount > 0,
              let cached = cachedReaderDocument(for: documentID), !cached.isTrashed,
              cached.filePath == expectedFilePath else { return false }
        guard cached.pageCount != pageCount else { return true }
        let priorPendingSample = pendingReaderProgress[documentID]
        let desiredPage = priorPendingSample?.pageIndex
            ?? (activeDocument?.id == documentID ? activePageIndex : cached.currentPage)
        let sample = MarginReaderProgressSample(
            documentID: documentID, pageIndex: min(pageCount - 1, max(0, desiredPage)), filePath: expectedFilePath
        )
        readerProgressCommitGate.register(sample)
        readerProgressRevision &+= 1
        do {
            let updated: MarginDocument? = try database.inTransaction {
                guard var fresh = database.getDocument(id: documentID),
                      !fresh.isTrashed, fresh.filePath == expectedFilePath else { return nil }
                fresh.pageCount = pageCount
                fresh.currentPage = sample.pageIndex
                fresh.readingProgress = Double(sample.pageIndex + 1) / Double(pageCount)
                try database.upsertDocument(fresh)
                return fresh
            }
            guard let updated else {
                readerProgressCommitGate.finish(sample)
                if let priorPendingSample { readerProgressCommitGate.register(priorPendingSample) }
                return false
            }
            pendingReaderProgress.removeValue(forKey: documentID)
            readerProgressCommitGate.finish(sample)
            if let i = documents.firstIndex(where: { $0.id == documentID }) { documents[i] = updated }
            if let i = mountedDocuments.firstIndex(where: { $0.id == documentID }) { mountedDocuments[i] = updated }
            if let i = openReaderDocuments.firstIndex(where: { $0.id == documentID }) { openReaderDocuments[i] = updated }
            if activeDocument?.id == documentID {
                activeDocument = updated
                activePageIndex = updated.currentPage
            }
            return true
        } catch {
            readerProgressCommitGate.finish(sample)
            if let priorPendingSample { readerProgressCommitGate.register(priorPendingSample) }
            showToast("文档页数更新失败：\(error.localizedDescription)")
            return false
        }
    }

    /// Includes uncommitted native scrolling for secondary-pane navigation checks.
    public func readerPageIndex(for documentID: String) -> Int? {
        guard let document = cachedReaderDocument(for: documentID) else { return nil }
        let page: Int
        if documentID == secondaryReferenceDocumentID, let primary = activeDocument,
           attachedNotebookComparison != nil {
            page = attachedComparisonPage(from: primary.id, pageIndex: activePageIndex) ?? 0
        } else {
            page = pendingReaderProgress[documentID]?.pageIndex ?? document.currentPage
        }
        return min(max(0, document.pageCount - 1), max(0, page))
    }

    public var readerProgressDiagnostics: MarginReaderProgressDiagnostics {
        MarginReaderProgressDiagnostics(
            acceptedEvents: acceptedReaderProgressEvents,
            duplicateEvents: duplicateReaderProgressEvents,
            completedBatches: completedReaderProgressBatches,
            pendingDocuments: pendingReaderProgress.count
        )
    }

    /// Shutdown awaits accepted reading positions and pending crop-setting writes.
    /// An explicit jump invalidates older samples even when their worker already started.
    public func flushPendingReaderProgress() async throws {
        readerProgressPersistenceTask?.cancel()
        readerProgressPersistenceTask = nil
        let cropWorkers = smartCropWorkers.values.map { $0.task }
        var cropFailure: Error?
        for worker in cropWorkers {
            do { _ = try await worker.value }
            catch { if cropFailure == nil { cropFailure = error } }
        }
        while !pendingReaderProgress.isEmpty || readerProgressWorker != nil {
            try await persistReaderProgressBatch()
            readerProgressPersistenceTask?.cancel()
            readerProgressPersistenceTask = nil
        }
        if let cropFailure { throw cropFailure }
    }

    func cachedReaderDocument(for documentID: String) -> MarginDocument? {
        if activeDocument?.id == documentID { return activeDocument }
        return mountedDocuments.first(where: { $0.id == documentID })
            ?? documents.first(where: { $0.id == documentID })
    }

    func documentApplyingPendingProgress(_ document: MarginDocument) -> MarginDocument {
        pendingReaderProgress[document.id]?.applying(to: document) ?? document
    }

    private func publishReaderProgress(_ sample: MarginReaderProgressSample) {
        if let current = activeDocument, current.id == sample.documentID {
            let updated = sample.applying(to: current)
            if activePageIndex != updated.currentPage { activePageIndex = updated.currentPage }
            if current != updated { activeDocument = updated }
        }
        if let index = mountedDocuments.firstIndex(where: { $0.id == sample.documentID }) {
            let updated = sample.applying(to: mountedDocuments[index])
            if mountedDocuments[index] != updated { mountedDocuments[index] = updated }
        }
        if let index = documents.firstIndex(where: { $0.id == sample.documentID }) {
            let updated = sample.applying(to: documents[index])
            if documents[index] != updated { documents[index] = updated }
        }
        if let index = openReaderDocuments.firstIndex(where: { $0.id == sample.documentID }) {
            let updated = sample.applying(to: openReaderDocuments[index])
            if openReaderDocuments[index] != updated { openReaderDocuments[index] = updated }
        }
    }

    private func scheduleReaderProgressPersistence(
        immediately: Bool = false, delayNanoseconds: UInt64 = 250_000_000
    ) {
        guard !pendingReaderProgress.isEmpty else { return }
        if immediately {
            readerProgressPersistenceTask?.cancel()
            readerProgressPersistenceTask = nil
        }
        guard readerProgressPersistenceTask == nil else { return }
        readerProgressPersistenceTask = Task { @MainActor [weak self] in
            do {
                if !immediately { try await Task.sleep(nanoseconds: delayNanoseconds) }
                guard !Task.isCancelled, let self else { return }
                self.readerProgressPersistenceTask = nil
                try await self.persistReaderProgressBatch()
                self.readerProgressRetryAttempt = 0
                // Continuous scrolling gets at most one batch per coalescing interval.
                self.scheduleReaderProgressPersistence()
            } catch is CancellationError {
                // A flush or immediate drain now owns persistence.
            } catch {
                guard let self else { return }
                self.readerProgressRetryAttempt += 1
                if self.readerProgressRetryAttempt <= 3 {
                    let delay = UInt64(500_000_000) << (self.readerProgressRetryAttempt - 1)
                    self.scheduleReaderProgressPersistence(delayNanoseconds: delay)
                } else {
                    self.showToast("阅读进度保存失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func persistReaderProgressBatch() async throws {
        if let worker = readerProgressWorker {
            try await worker.value
            return
        }
        guard !pendingReaderProgress.isEmpty else { return }
        let batch = Array(pendingReaderProgress.values)
        let database = self.database
        let gate = readerProgressCommitGate
        let worker = Task<Void, Error> { @MainActor [weak self] in
            // Clear before waiters resume so a concurrent flush can start the next batch.
            defer { self?.readerProgressWorker = nil }
            let savedTokens = try await Task.detached(priority: .utility) {
                [database, gate, batch] () throws -> Set<UUID> in
                var saved: Set<UUID> = []
                for sample in batch {
                    let document = try database.updateDocumentReadingProgress(
                        documentID: sample.documentID, pageIndex: sample.pageIndex,
                        lastOpenedAt: sample.recordedAt, expectedFilePath: sample.filePath,
                        ifCurrent: { gate.isCurrent(sample) }
                    )
                    if document != nil { saved.insert(sample.token) }
                }
                return saved
            }.value
            guard let self else { return }
            self.completedReaderProgressBatches += 1
            for sample in batch {
                if self.pendingReaderProgress[sample.documentID]?.token == sample.token {
                    if savedTokens.contains(sample.token) { self.publishReaderProgress(sample) }
                    self.pendingReaderProgress.removeValue(forKey: sample.documentID)
                    // Reject a workspace snapshot that read the pre-commit database.
                    self.readerProgressRevision &+= 1
                }
                gate.finish(sample)
            }
        }
        readerProgressWorker = worker
        try await worker.value
    }

    /// Serializes rapid changes per document and publishes just the affected values.
    /// Other document fields are read and preserved inside the database transaction.
    @discardableResult
    public func updateDocumentSmartCrop(documentID: String, enabled: Bool) async -> Bool {
        let database = self.database
        let previous = smartCropWorkers[documentID]?.task
        let token = UUID()
        invalidatePreferenceSnapshot()
        let worker = Task.detached(priority: .userInitiated) { () async throws -> MarginDocument? in
            if let previous { _ = try? await previous.value }
            return try database.updateDocumentSmartCrop(documentID: documentID, enabled: enabled)
        }
        smartCropWorkers[documentID] = (token, worker)
        defer {
            if smartCropWorkers[documentID]?.token == token {
                smartCropWorkers.removeValue(forKey: documentID)
            }
        }
        do {
            guard let saved = try await worker.value else { return false }
            guard smartCropWorkers[documentID]?.token == token else { return true }
            invalidatePreferenceSnapshot()
            if var current = activeDocument, current.id == documentID,
               current.smartCropEnabled != saved.smartCropEnabled {
                current.smartCropEnabled = saved.smartCropEnabled
                activeDocument = documentApplyingPendingProgress(current)
            }
            if let index = mountedDocuments.firstIndex(where: { $0.id == documentID }),
               mountedDocuments[index].smartCropEnabled != saved.smartCropEnabled {
                var current = mountedDocuments[index]
                current.smartCropEnabled = saved.smartCropEnabled
                mountedDocuments[index] = documentApplyingPendingProgress(current)
            }
            if let index = documents.firstIndex(where: { $0.id == documentID }),
               documents[index].smartCropEnabled != saved.smartCropEnabled {
                var current = documents[index]
                current.smartCropEnabled = saved.smartCropEnabled
                documents[index] = documentApplyingPendingProgress(current)
            }
            if let index = openReaderDocuments.firstIndex(where: { $0.id == documentID }),
               openReaderDocuments[index].smartCropEnabled != saved.smartCropEnabled {
                var current = openReaderDocuments[index]
                current.smartCropEnabled = saved.smartCropEnabled
                openReaderDocuments[index] = documentApplyingPendingProgress(current)
            }
            return true
        } catch {
            if smartCropWorkers[documentID]?.token == token {
                showToast("裁边设置保存失败：\(error.localizedDescription)")
            }
            return false
        }
    }

    public func toggleBookmark(documentID: String, pageIndex: Int) {
        guard var doc = database.getDocument(id: documentID) else { return }
        if let i = doc.bookmarks.firstIndex(of: pageIndex) {
            doc.bookmarks.remove(at: i)
        } else {
            doc.bookmarks.append(pageIndex)
            doc.bookmarks.sort()
        }
        performMutation { try? database.upsertDocument(doc) }
        let updated = documentApplyingPendingProgress(doc)
        if activeDocument?.id == documentID, activeDocument != updated { activeDocument = updated }
        if let index = mountedDocuments.firstIndex(where: { $0.id == documentID }),
           mountedDocuments[index] != updated { mountedDocuments[index] = updated }
        if let index = documents.firstIndex(where: { $0.id == documentID }),
           documents[index] != updated { documents[index] = updated }
        if let index = openReaderDocuments.firstIndex(where: { $0.id == documentID }),
           openReaderDocuments[index] != updated { openReaderDocuments[index] = updated }
    }

    // MARK: - StudySet Management

    private func postStudySetWillChangeNotification() {
        guard !isPostingStudySetTransition, !isDiscardingUnavailableStudySet else { return }
        isPostingStudySetTransition = true
        defer { isPostingStudySetTransition = false }
        NotificationCenter.default.post(name: .marginWorkspaceWillChangeStudySet, object: self)
    }

    @discardableResult
    public func createStudySet(title: String, documentIDs: [String], folderID: String? = nil, openImmediately: Bool = true) -> StudySet {
        let studySet = StudySet(
            title: title,
            documentIDs: documentIDs,
            activeDocumentID: documentIDs.first,
            folderID: folderID
        )
        let rootNode = MindMapNode(
            studySetID: studySet.id,
            parentID: nil,
            title: title,
            bodyText: "核心知识框架根节点",
            documentID: documentIDs.first,
            pageIndex: 0,
            colorIndex: 7,
            x: 80,
            y: 220,
            width: 248,
            height: 86,
            sortOrder: 0
        )
        performMutation {
            try? database.inTransaction {
                try database.upsertStudySet(studySet)
                try database.upsertNode(rootNode)
            }
        }
        studySets = database.listStudySets(includeTrashed: true)
        if openImmediately {
            openStudySet(studySet)
        }
        return studySet
    }

    /// Returns to a library section without retaining the outgoing workspace's content or tools.
    public func openLibrary(section: WorkspaceMode) {
        if autoNotebookVersions, !versionAutosave.leavingForHome() { return }
        libraryUtilitySection = nil
        libraryBackupOpenRequest = nil
        clearWorkspaceForNavigation()
        workspaceMode = section
        activeRoute = .library(section: section)
    }

    /// Opens a document on its own. This operation never creates or updates a learning set.
    public func openDocument(_ document: MarginDocument) {
        guard let stored = database.getDocument(id: document.id), !stored.isTrashed else {
            showToast("文档已删除或位于回收站")
            return
        }
        explicitReaderOpenID = nil
        let fresh = documentApplyingPendingProgress(stored)
        if isDocumentReaderVisible {
            invalidateBackgroundReload()
            scheduleReaderProgressPersistence(immediately: true)
            resetWorkspacePresentations(clearReadingHistory: false)
        } else {
            clearWorkspaceForNavigation()
        }
        if let index = openReaderDocuments.firstIndex(where: { $0.id == fresh.id }) {
            openReaderDocuments[index] = fresh
        } else {
            openReaderDocuments.append(fresh)
        }
        if let index = documents.firstIndex(where: { $0.id == fresh.id }) {
            if documents[index] != fresh { documents[index] = fresh }
        } else {
            documents.append(fresh)
        }
        mountedDocuments = openReaderDocuments
        activeDocument = fresh
        activePageIndex = max(0, min(fresh.currentPage, max(1, fresh.pageCount) - 1))
        loadDocumentOwnedContents(documentID: fresh.id)
        workspaceMode = .documents
        activeRoute = .documentReader(documentID: fresh.id)
    }

    /// Reorders existing open tabs without reopening either document or resetting its viewport.
    public func moveReaderDocument(_ documentID: String, before targetID: String) {
        guard documentID != targetID,
              let source = openReaderDocuments.firstIndex(where: { $0.id == documentID }),
              openReaderDocuments.contains(where: { $0.id == targetID }) else { return }
        var reordered = openReaderDocuments
        let document = reordered.remove(at: source)
        guard let destination = reordered.firstIndex(where: { $0.id == targetID }) else { return }
        reordered.insert(document, at: destination)
        openReaderDocuments = reordered
        if isDocumentReaderVisible { mountedDocuments = reordered }
        syncIPCStatusCache()
    }

    public func moveReaderDocument(_ documentID: String, after targetID: String) {
        guard documentID != targetID,
              let source = openReaderDocuments.firstIndex(where: { $0.id == documentID }),
              openReaderDocuments.contains(where: { $0.id == targetID }) else { return }
        var reordered = openReaderDocuments
        let document = reordered.remove(at: source)
        guard let destination = reordered.firstIndex(where: { $0.id == targetID }) else { return }
        reordered.insert(document, at: destination + 1)
        openReaderDocuments = reordered
        if isDocumentReaderVisible { mountedDocuments = reordered }
        syncIPCStatusCache()
    }

    public func selectReaderDocument(_ documentID: String) {
        guard let document = openReaderDocuments.first(where: { $0.id == documentID }) else { return }
        guard let fresh = database.getDocument(id: documentID), !fresh.isTrashed else {
            closeReaderDocument(documentID)
            return
        }
        if isDocumentReaderVisible, activeDocument?.id == document.id { return }
        openDocument(fresh)
    }

    public func closeReaderDocument(_ documentID: String) {
        guard let index = openReaderDocuments.firstIndex(where: { $0.id == documentID }) else { return }
        if autoNotebookVersions, openReaderDocuments.count == 1, activeRoute == .documentReader(documentID: documentID) {
            do { try flushNotebookVersionEditors(for: .init(kind: .document, id: documentID)) }
            catch { showToast(error.localizedDescription); return }
        }
        scheduleReaderProgressPersistence(immediately: true)
        openReaderDocuments.remove(at: index)
        // A neighboring tab may have disappeared through another window or the CLI.
        openReaderDocuments = openReaderDocuments.compactMap { document in
            guard let fresh = database.getDocument(id: document.id), !fresh.isTrashed else { return nil }
            return documentApplyingPendingProgress(fresh)
        }
        guard isDocumentReaderVisible else { return }
        if activeDocument?.id == documentID
            || !openReaderDocuments.contains(where: { $0.id == activeDocument?.id }) {
            if openReaderDocuments.isEmpty {
                openLibrary(section: .documents)
            } else {
                let replacement = openReaderDocuments[min(index, openReaderDocuments.count - 1)]
                openDocument(replacement)
            }
        } else {
            mountedDocuments = openReaderDocuments
            if secondaryReferenceDocumentID == documentID { secondaryReferenceDocumentID = nil }
        }
    }

    /// Refreshes document-local records after a reader edit without mounting a study context.
    public func reloadActiveDocumentContents() {
        guard case .documentReader(let documentID) = activeRoute else { return }
        guard let stored = database.getDocument(id: documentID), !stored.isTrashed else {
            closeReaderDocument(documentID)
            return
        }
        let fresh = documentApplyingPendingProgress(stored)
        if let index = openReaderDocuments.firstIndex(where: { $0.id == documentID }),
           openReaderDocuments[index] != fresh {
            openReaderDocuments[index] = fresh
        }
        if mountedDocuments != openReaderDocuments { mountedDocuments = openReaderDocuments }
        if activeDocument != fresh { activeDocument = fresh }
        if activePageIndex != fresh.currentPage { activePageIndex = fresh.currentPage }
        loadDocumentOwnedContents(documentID: documentID)
    }

    private func loadDocumentOwnedContents(documentID: String) {
        let incomingExcerpts = database.listDocumentExcerpts(documentID: documentID)
        let incomingAnnotations = database.listDocumentAnnotations(documentID: documentID)
        let notes = try? database.listPDFExtendedNotes(documentID: documentID)
        let changed = excerpts != incomingExcerpts || annotations != incomingAnnotations || (notes.map { pdfExtendedNotes != $0 } ?? false)
        if excerpts != incomingExcerpts { excerpts = incomingExcerpts }
        if annotations != incomingAnnotations { annotations = incomingAnnotations }
        if let notes, notes != pdfExtendedNotes { pdfExtendedNotes = notes }
        if changed { contentMutationRevision &+= 1 }
    }

    public func openStudySet(_ studySet: StudySet) {
        guard var fresh = database.getStudySet(id: studySet.id), !fresh.isTrashed else { return }
        // Older releases stored review navigation as a study layout. Explicit study
        // entry restores a learning layout; review navigation never rewrites it.
        if fresh.viewMode == .reviewMode {
            fresh.viewMode = .splitDocAndMindMap
            do {
                try performMutation { try database.upsertStudySet(fresh) }
            } catch {
                showToast("打开学习集失败：\(error.localizedDescription)")
                return
            }
            if let index = studySets.firstIndex(where: { $0.id == fresh.id }) { studySets[index] = fresh }
        }
        clearWorkspaceForNavigation()
        activeStudySet = fresh
        reloadActiveStudySetContents(for: fresh)
        focusedNodeID = nodes.first(where: { $0.parentID == nil })?.id ?? nodes.first?.id
        selectedNodeIDs = focusedNodeID.map { [$0] } ?? []
        workspaceMode = .studySets
        activeRoute = .studySet(studySetID: fresh.id)
    }

    public func openReviewDeck(deckID: String) {
        guard let deck = database.getStudySet(id: deckID), !deck.isTrashed else {
            showToast("复习卡组已删除或位于回收站")
            return
        }
        clearWorkspaceForNavigation()
        // Review services retain their real study/card owner, while the root mounts
        // only the review host. No reader/map split or study toolbar is rendered.
        activeStudySet = deck
        reloadActiveStudySetContents(for: deck)
        workspaceMode = .review
        activeRoute = .reviewDeck(deckID: deck.id)
    }

    @available(*, deprecated, message: "Use openDocument(_:) for independent reading.")
    public func openDocumentInQuickStudySet(_ doc: MarginDocument) {
        openDocument(doc)
    }

    public func closeStudySet() {
        let section: WorkspaceMode
        switch activeRoute {
        case .documentReader: section = .documents
        case .reviewDeck: section = .review
        case .studySet: section = .studySets
        case .library(let current): section = current
        }
        openLibrary(section: section)
    }

    /// Explicitly attaches a document. Merely reading or annotating never calls this API.
    public func addDocumentToStudySet(
        documentID: String, studySetID: String, openStudySet shouldOpenStudySet: Bool = true
    ) {
        let preservedRoute = activeRoute
        let preservedDocumentID = activeStudySet?.id == studySetID ? activeDocument?.id : nil
        let preservedPageIndex = activePageIndex
        do {
            let updated = try performMutation {
                try database.inTransaction { () throws -> StudySet? in
                    guard let document = database.getDocument(id: documentID), !document.isTrashed,
                          var studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else { return nil }
                    if !studySet.documentIDs.contains(documentID) { studySet.documentIDs.append(documentID) }
                    if shouldOpenStudySet {
                        studySet.activeDocumentID = documentID
                    } else if studySet.activeDocumentID == nil {
                        // Background import attaches first; only its navigation owner
                        // may later choose the imported document as the active tab.
                        if let preservedDocumentID, studySet.documentIDs.contains(preservedDocumentID) {
                            studySet.activeDocumentID = preservedDocumentID
                        } else {
                            studySet.activeDocumentID = documentID
                        }
                    }
                    try database.upsertStudySet(studySet)
                    return studySet
                }
            }
            guard let updated else {
                showToast("文档或学习集已删除或位于回收站")
                return
            }
            studySets = database.listStudySets(includeTrashed: true)
            if shouldOpenStudySet {
                openStudySet(updated)
            } else if activeStudySet?.id == updated.id {
                activeStudySet = updated
                reloadActiveStudySetContents(for: updated)
                // Review may retain a source page different from the saved study tab.
                if activeRoute == preservedRoute, let preservedDocumentID,
                   let document = mountedDocuments.first(where: { $0.id == preservedDocumentID }) {
                    let current = documentApplyingPendingProgress(document)
                    if activeDocument != current { activeDocument = current }
                    let pageIndex = max(0, min(preservedPageIndex, max(1, current.pageCount) - 1))
                    if activePageIndex != pageIndex { activePageIndex = pageIndex }
                }
            }
        } catch {
            showToast("加入学习集失败：\(error.localizedDescription)")
        }
    }

    private func clearWorkspaceForNavigation() {
        isPDFPageOrganizerExpanded = false
        invalidateBackgroundReload()
        scheduleReaderProgressPersistence(immediately: true)
        // Its willSet notification flushes the outgoing editor while its records exist.
        activeStudySet = nil
        resetWorkspacePresentations(clearReadingHistory: true)
        mountedDocuments = []
        activeDocument = nil
        activePageIndex = 0
        excerpts = []
        virtualExcerptGroups = [:]
        annotations = []
        pdfExtendedNotes = []
        nodes = []
        frames = []
        crossLinks = []
        studySetFlashcards = []
    }

    private func resetWorkspacePresentations(clearReadingHistory: Bool) {
        uiPresentationRequest = nil
        isOmniSearchPresented = false
        isShortcutHUDPresented = false
        isStudyNavigatorOpen = false
        researchQueryRequest = nil
        researchBrowserCommandRequest = nil
        researchBrowserCommandResult = nil
        // Reader navigator/inspector visibility is a user preference. Route transitions
        // must not overwrite it; each workspace controls whether those panes are mounted.
        isCardInspectorOpen = false
        isStudyXmindInspectorOpen = false
        activeStudySidePanelMinSynthWidth = 0
        editingNodeID = nil
        focusedNodeID = nil
        pendingStudyXmindFocus = nil
        if studyXmindExportSelection?.visibleTopicCount != nil { studyXmindExportSelection?.visibleTopicCount = nil }
        selectedNodeIDs.removeAll()
        selectedDocumentIDs.removeAll()
        selectedStudySetIDs.removeAll()
        activeChildMindMapOwnerID = nil
        focusedBranchNodeID = nil
        filterCriteria = MindMapFilterCriteria()
        secondaryReferenceDocumentID = nil
        latestPulseJump = nil
        if clearReadingHistory {
            readingBackStack.removeAll()
            readingForwardStack.removeAll()
        }
    }

    public func attachDocument(_ docID: String, toStudySetID studySetID: String) {
        addDocumentToStudySet(documentID: docID, studySetID: studySetID, openStudySet: false)
    }

    public func selectActiveDocument(_ doc: MarginDocument) {
        selectMountedDocument(doc.id)
    }

    public func selectMountedDocument(_ docID: String) {
        if isDocumentReaderVisible {
            selectReaderDocument(docID)
            return
        }
        guard let studySetID = activeStudySet?.id else { return }
        do {
            let selected = try performMutation {
                try database.inTransaction { () throws -> (studySet: StudySet, document: MarginDocument)? in
                    guard var current = database.getStudySet(id: studySetID), !current.isTrashed,
                          current.documentIDs.contains(docID),
                          let document = database.getDocument(id: docID), !document.isTrashed else { return nil }
                    if current.activeDocumentID != docID {
                        current.activeDocumentID = docID
                        try database.upsertStudySet(current)
                    }
                    return (current, document)
                }
            }
            guard let selected else {
                showToast("文档或学习集已删除、移除或位于回收站")
                reloadAll()
                return
            }
            scheduleReaderProgressPersistence(immediately: true)
            activeStudySet = selected.studySet
            if let index = studySets.firstIndex(where: { $0.id == studySetID }) {
                studySets[index] = selected.studySet
            }
            let document = documentApplyingPendingProgress(selected.document)
            if let index = mountedDocuments.firstIndex(where: { $0.id == docID }) {
                if mountedDocuments[index] != document { mountedDocuments[index] = document }
            } else {
                mountedDocuments.append(document)
            }
            if activeDocument != document { activeDocument = document }
            if activePageIndex != document.currentPage { activePageIndex = document.currentPage }
        } catch {
            showToast("切换学习集文档失败：\(error.localizedDescription)")
        }
    }

    public func updateActiveStudySet(_ mutate: (inout StudySet) -> Void) {
        guard let studySetID = activeStudySet?.id else { return }
        do {
            let updated = try performMutation {
                try database.inTransaction { () throws -> (studySet: StudySet, opensReview: Bool)? in
                    guard var current = database.getStudySet(id: studySetID), !current.isTrashed else { return nil }
                    let previous = current
                    mutate(&current)
                    current.removeUnavailableAttachedNotebooks()
                    let opensReview = current.viewMode == .reviewMode
                    if opensReview {
                        current.viewMode = previous.viewMode == .reviewMode ? .splitDocAndMindMap : previous.viewMode
                    }
                    if current != previous { try database.upsertStudySet(current) }
                    return (current, opensReview)
                }
            }
            guard let updated else {
                showToast("学习集已删除或位于回收站")
                reloadAll()
                return
            }
            activeStudySet = updated.studySet
            if let index = studySets.firstIndex(where: { $0.id == studySetID }) {
                studySets[index] = updated.studySet
            }
            if updated.opensReview, activeRoute != .reviewDeck(deckID: studySetID) {
                openReviewDeck(deckID: studySetID)
            }
            syncIPCStatusCache(recomputeVisibleCount: true)
        } catch {
            showToast("保存学习集设置失败：\(error.localizedDescription)")
        }
    }

    public func cycleTheme() {
        let all = ThemePreset.allCases
        let nextIdx = ((all.firstIndex(of: theme) ?? 0) + 1) % all.count
        theme = all[nextIdx]
        showToast("主题：\(theme.displayTitle)")
    }

    public func triggerMindMapFitAll() {
        mindMapFitAllTrigger = UUID()
    }

}
