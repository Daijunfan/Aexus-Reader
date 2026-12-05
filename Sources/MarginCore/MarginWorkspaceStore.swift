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
    private let isDefaultStore: Bool
    let mirrorsLegacyUserDefaults: Bool
    private var cachedVisibleNodeCount: Int = 0
    private var lastPublishedNodeCount: Int = 0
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
    @Published public var documents: [MarginDocument] = []
    @Published public var studySets: [StudySet] = []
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
    public private(set) var explicitReaderOpenID: UUID?
    @Published public var activePageIndex: Int = 0 {
        didSet { if oldValue != activePageIndex { syncIPCStatusCache() } }
    }

    @Published public var excerpts: [Excerpt] = []
    @Published public var annotations: [PageAnnotation] = []
    @Published public private(set) var virtualExcerptGroups: [String: String] = [:]
    @Published public internal(set) var pdfExtendedNotes: [PDFExtendedNote] = []
    @Published public var virtualPDFEditorRequest: VirtualPDFEditorRequest?
    @Published public var isPDFPageOrganizerExpanded = false
    @Published public var nodes: [MindMapNode] = [] {
        didSet {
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
    @Published public private(set) var pendingStudyXmindFocus: StudyXmindFocusRequest?

    // Sub-MindMap, Branch Focus & Filtering
    @Published public var activeChildMindMapOwnerID: String? = nil {
        didSet { if oldValue != activeChildMindMapOwnerID { syncIPCStatusCache(recomputeVisibleCount: true) } }
    }
    @Published public var focusedBranchNodeID: String? = nil {
        didSet { if oldValue != focusedBranchNodeID { syncIPCStatusCache(recomputeVisibleCount: true) } }
    }
    @Published public var filterCriteria: MindMapFilterCriteria = MindMapFilterCriteria() {
        didSet { if oldValue != filterCriteria { syncIPCStatusCache(recomputeVisibleCount: true) } }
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
        var contentChanged = folders != snapshot.folders
            || !Self.documentsHaveSameContent(documents, incomingDocuments)
            || studySets != snapshot.studySets
            || allFlashcards != snapshot.flashcards
            || allReviewLogs != snapshot.reviewLogs
        defer {
            isApplyingRepositorySnapshot = wasApplyingSnapshot
            syncIPCStatusCache(recomputeVisibleCount: contentChanged)
        }
        if let savedTheme = snapshot.theme, theme != savedTheme { theme = savedTheme }
        if let savedAlgorithm = snapshot.reviewAlgorithm, reviewAlgorithm != savedAlgorithm {
            reviewAlgorithm = savedAlgorithm
        }
        if folders != snapshot.folders { folders = snapshot.folders }
        if documents != incomingDocuments {
            invalidateHistoryForReorderedPDFs(current: documents, incoming: incomingDocuments)
            documents = incomingDocuments
        }
        if studySets != snapshot.studySets { studySets = snapshot.studySets }
        if allFlashcards != snapshot.flashcards { allFlashcards = snapshot.flashcards }
        if allReviewLogs != snapshot.reviewLogs { allReviewLogs = snapshot.reviewLogs }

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
        let contentChanged = applyStudySetSnapshot(snapshot)
        if contentChanged { contentMutationRevision &+= 1 }
        isApplyingRepositorySnapshot = wasApplyingSnapshot
        syncIPCStatusCache(recomputeVisibleCount: contentChanged || previousViewMode != currentStudySet.viewMode)
    }

    /// Applies only changed values; progress-only snapshots do not rebuild mind maps.
    private func applyStudySetSnapshot(_ snapshot: MarginStudySetSnapshot) -> Bool {
        let incomingDocuments = snapshot.documents.filter { !$0.isTrashed }.map(documentApplyingPendingProgress)
        let contentChanged = !Self.documentsHaveSameContent(mountedDocuments, incomingDocuments)
            || excerpts != snapshot.excerpts || virtualExcerptGroups != snapshot.virtualExcerptGroups
            || annotations != snapshot.annotations || pdfExtendedNotes != snapshot.pdfExtendedNotes
            || nodes != snapshot.nodes || frames != snapshot.frames
            || crossLinks != snapshot.crossLinks || studySetFlashcards != snapshot.flashcards
        var knownIDs = Set(documents.map(\.id))
        let additionalDocuments = incomingDocuments.filter { knownIDs.insert($0.id).inserted }
        if !additionalDocuments.isEmpty { documents.append(contentsOf: additionalDocuments) }
        if mountedDocuments != incomingDocuments { mountedDocuments = incomingDocuments }
        let nextDocument = snapshot.studySet.activeDocumentID.flatMap { activeID in
            incomingDocuments.first(where: { $0.id == activeID })
        } ?? incomingDocuments.first
        if activeDocument != nextDocument { activeDocument = nextDocument }
        let nextPageIndex = nextDocument?.currentPage ?? 0
        if activePageIndex != nextPageIndex { activePageIndex = nextPageIndex }
        if virtualExcerptGroups != snapshot.virtualExcerptGroups { virtualExcerptGroups = snapshot.virtualExcerptGroups }
        if excerpts != snapshot.excerpts { excerpts = snapshot.excerpts }
        if annotations != snapshot.annotations { annotations = snapshot.annotations }
        if pdfExtendedNotes != snapshot.pdfExtendedNotes { pdfExtendedNotes = snapshot.pdfExtendedNotes }
        if nodes != snapshot.nodes { nodes = snapshot.nodes }
        if frames != snapshot.frames { frames = snapshot.frames }
        if crossLinks != snapshot.crossLinks { crossLinks = snapshot.crossLinks }
        if studySetFlashcards != snapshot.flashcards { studySetFlashcards = snapshot.flashcards }
        return contentChanged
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
        var set = Set<String>()
        documents.filter { !$0.isTrashed }.forEach { set.formUnion($0.tags) }
        studySets.filter { !$0.isTrashed }.forEach { set.formUnion($0.tags) }
        nodes.forEach { set.formUnion($0.tags) }
        return set.sorted()
    }

    public var visibleMindMapNodes: [MindMapNode] {
        let excerptMap = Dictionary(uniqueKeysWithValues: excerpts.map { ($0.id, $0) })
        var pool = nodes.filter { node in
            if let owner = activeChildMindMapOwnerID {
                return node.childMindMapOwnerID == owner || node.id == owner
            } else {
                return node.childMindMapOwnerID == nil
            }
        }
        if let focusRoot = focusedBranchNodeID {
            let allowed = collectSubtreeIDs(rootID: focusRoot, in: pool)
            pool = pool.filter { allowed.contains($0.id) }
        }
        // Exclude descendants of collapsed nodes unless searching explicitly
        if filterCriteria.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let nodeMap = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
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
        if filterCriteria.isActive {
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
        return pool
    }

    private func collectSubtreeIDs(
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

    private func cachedReaderDocument(for documentID: String) -> MarginDocument? {
        if activeDocument?.id == documentID { return activeDocument }
        return mountedDocuments.first(where: { $0.id == documentID })
            ?? documents.first(where: { $0.id == documentID })
    }

    private func documentApplyingPendingProgress(_ document: MarginDocument) -> MarginDocument {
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

    // MARK: - Excerpt, OCR & Automatic MindMap Insertion

    @discardableResult
    public func createExcerpt(
        documentID: String,
        pageIndex: Int,
        kind: ExcerptKind = .text,
        text: String,
        ocrText: String? = nil,
        imagePath: String? = nil,
        rects: [CodableRect] = [],
        colorIndex: Int? = nil,
        clozeSpans: [ClozeSpan] = [],
        autoAddNode: Bool? = nil,
        insertAsChild: Bool? = nil,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        mediaRange: MediaTimeRange? = nil
    ) -> (Excerpt, MindMapNode?) {
        guard case .studySet = activeRoute, let ss = activeStudySet else {
            // A reader excerpt belongs to its document. Even an old caller passing
            // autoAddNode=true cannot silently create a learning set or map node.
            var excerpt = Excerpt(
                studySetID: "", documentID: documentID, pageIndex: max(0, pageIndex),
                kind: kind, text: text, ocrText: ocrText, imagePath: imagePath,
                rects: rects, colorIndex: colorIndex ?? activeColorIndex,
                clozeSpans: clozeSpans, isEmphasis: !clozeSpans.isEmpty,
                textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
            )
            let undoSnapshot = (isDocumentReaderVisible && activeDocument?.id == documentID)
                ? MarginUndoManager.shared.makeSnapshot(from: self, actionName: "新建文档摘录")
                : nil
            do {
                let (saved, virtualRows) = try performMutation {
                    try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                        guard let document = database.getDocument(id: documentID), !document.isTrashed else { return false }
                        if let mediaRange {
                            guard let info = document.mediaInfo, mediaRange.isContained(in: info) else {
                                throw MarginMediaError.invalidRange
                            }
                        }
                        excerpt.pageIndex = min(excerpt.pageIndex, max(1, document.pageCount) - 1)
                        try database.upsertExcerpt(excerpt)
                        return true
                    }
                }
                guard saved else {
                    showToast("文档已删除或位于回收站")
                    return (excerpt, nil)
                }
                if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
                if isDocumentReaderVisible, activeDocument?.id == documentID {
                    reloadActiveDocumentContents()
                }
            } catch {
                showToast("保存文档摘录失败：\(error.localizedDescription)")
            }
            return (excerpt, nil)
        }
        return createExcerptInStudySet(
            studySet: ss,
            documentID: documentID,
            pageIndex: pageIndex,
            kind: kind,
            text: text,
            ocrText: ocrText,
            imagePath: imagePath,
            rects: rects,
            colorIndex: colorIndex ?? activeColorIndex,
            clozeSpans: clozeSpans,
            autoAddNode: autoAddNode ?? ss.autoAddToMindMap,
            insertAsChild: insertAsChild ?? ss.autoInsertAsChild,
            textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
        )
    }

    /// Persists notes on the excerpt itself, including when no mind-map card exists.
    @discardableResult
    public func updateExcerptComment(excerptID: String, comment: String) -> Bool {
        let route = activeRoute
        let value: String? = comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : comment
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "编辑摘录备注")
        var didMutate = false
        do {
            let (saved, virtualRows) = try performMutation {
                try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                    guard var excerpt = database.getExcerpt(id: excerptID),
                          let document = database.getDocument(id: excerpt.documentID), !document.isTrashed else { return false }
                    switch route {
                    case .documentReader(let documentID):
                        guard excerpt.studySetID.isEmpty, excerpt.documentID == documentID else { return false }
                    case .studySet(let studySetID):
                        guard excerpt.studySetID == studySetID,
                              let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed,
                              studySet.documentIDs.contains(excerpt.documentID) else { return false }
                    case .library, .reviewDeck:
                        return false
                    }
                    guard excerpt.commentText != value else { return true }
                    excerpt.commentText = value
                    excerpt.updatedAt = Date()
                    try database.upsertExcerpt(excerpt)
                    didMutate = true
                    return true
                }
            }
            guard saved else {
                showToast("摘录、文档或学习集已不可用")
                return false
            }
            if didMutate, let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
            if isDocumentReaderVisible {
                reloadActiveDocumentContents()
            } else if let studySet = activeStudySet {
                reloadActiveStudySetContents(for: studySet)
            }
            return true
        } catch {
            showToast("保存摘录备注失败：\(error.localizedDescription)")
            return false
        }
    }

    private func createExcerptInStudySet(
        studySet: StudySet,
        documentID: String,
        pageIndex: Int,
        kind: ExcerptKind,
        text: String,
        ocrText: String?,
        imagePath: String?,
        rects: [CodableRect],
        colorIndex: Int,
        clozeSpans: [ClozeSpan],
        autoAddNode: Bool,
        insertAsChild: Bool,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        mediaRange: MediaTimeRange? = nil
    ) -> (Excerpt, MindMapNode?) {
        var excerpt = Excerpt(
            studySetID: studySet.id,
            documentID: documentID,
            pageIndex: pageIndex,
            kind: kind,
            text: text,
            ocrText: ocrText,
            imagePath: imagePath,
            rects: rects,
            colorIndex: colorIndex,
            clozeSpans: clozeSpans,
            isEmphasis: !clozeSpans.isEmpty,
            textGeometryAnchor: textGeometryAnchor, mediaRange: mediaRange
        )

        var createdNode = autoAddNode ? prepareReaderCaptureNode(for: excerpt, insertAsChild: insertAsChild) : nil
        excerpt.linkedNodeID = createdNode?.id

        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "新建摘录卡片")
        do {
            let (saved, virtualRows) = try performMutation {
                try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                    guard let currentStudySet = database.getStudySet(id: studySet.id),
                          !currentStudySet.isTrashed, currentStudySet.documentIDs.contains(documentID),
                          let document = database.getDocument(id: documentID), !document.isTrashed else { return false }
                    if let mediaRange {
                        guard let info = document.mediaInfo, mediaRange.isContained(in: info) else {
                            throw MarginMediaError.invalidRange
                        }
                    }
                    excerpt.pageIndex = max(0, min(pageIndex, max(1, document.pageCount) - 1))
                    excerpt.attachedNotebookAnchor = database.attachedNotebookAnchor(
                        in: currentStudySet, notebookID: documentID, pageIndex: excerpt.pageIndex
                    )
                    if var node = createdNode {
                        node.pageIndex = excerpt.pageIndex
                        createdNode = node
                    }
                    try database.upsertExcerpt(excerpt)
                    if let createdNode {
                        if let pid = createdNode.parentID,
                           var parentNode = database.getNode(id: pid),
                           parentNode.isCollapsed {
                            parentNode.isCollapsed = false
                            parentNode.updatedAt = Date()
                            try database.upsertNode(parentNode)
                        }
                        try database.upsertNode(createdNode)
                    }
                    return true
                }
            }
            guard saved else {
                excerpt.linkedNodeID = nil
                showToast("文档或学习集已删除、移除或位于回收站")
                reloadAll()
                return (excerpt, nil)
            }
            if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }

            excerpts = database.listExcerpts(studySetID: studySet.id)
            nodes = database.listNodes(studySetID: studySet.id)
            if let createdNode {
                focusedNodeID = createdNode.id
                selectedNodeIDs = [createdNode.id]
                layoutRefreshTrigger = UUID()
            }
            return (excerpt, createdNode)
        } catch {
            excerpt.linkedNodeID = nil
            showToast("保存摘录卡片失败：\(error.localizedDescription)")
            return (excerpt, nil)
        }
    }

    func prepareReaderCaptureNode(for excerpt: Excerpt, insertAsChild: Bool) -> MindMapNode {
        let anchorNode = focusedNodeID.flatMap { id in nodes.first(where: { $0.id == id }) }
            ?? activeChildMindMapOwnerID.flatMap { id in nodes.first(where: { $0.id == id }) }
            ?? nodes.first(where: { $0.parentID == nil })
        let targetParentID: String?
        if insertAsChild {
            targetParentID = anchorNode?.id
        } else {
            targetParentID = anchorNode?.parentID ?? anchorNode?.id
        }

        let parentObj = targetParentID.flatMap { pid in nodes.first(where: { $0.id == pid }) }
        let resolvedOwnerID = parentObj.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? activeChildMindMapOwnerID
        let siblings = nodes.filter { $0.parentID == targetParentID && $0.childMindMapOwnerID == resolvedOwnerID }
        let basePosX = (anchorNode?.x ?? 80) + (insertAsChild ? 290 : 0)
        var basePosY = (siblings.last?.y ?? (anchorNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 118)
        while nodes.contains(where: { $0.childMindMapOwnerID == resolvedOwnerID && hypot($0.x - basePosX, $0.y - basePosY) < 8.0 }) {
            basePosY += 118
        }

        let cleanText = (excerpt.ocrText?.isEmpty == false ? excerpt.ocrText! : excerpt.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let nodeBodyText = (!excerpt.clozeSpans.isEmpty && excerpt.ocrText == nil)
            ? excerpt.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines)
            : cleanText
        let shortTitle = excerpt.mediaRange.map { String((cleanText.isEmpty ? $0.label : cleanText).prefix(80)) }
            ?? Self.deriveCardTitle(from: cleanText, pageIndex: excerpt.pageIndex)

        return MindMapNode(
            studySetID: excerpt.studySetID,
            parentID: targetParentID,
            childMindMapOwnerID: resolvedOwnerID,
            title: shortTitle,
            bodyText: nodeBodyText,
            excerptID: excerpt.id,
            documentID: excerpt.documentID,
            pageIndex: excerpt.pageIndex,
            highlightRect: excerpt.rects.first,
            imagePath: excerpt.imagePath,
            colorIndex: excerpt.colorIndex,
            x: basePosX,
            y: basePosY,
            width: 248,
            height: excerpt.imagePath != nil ? 156 : max(84, min(168, Double(60 + (cleanText.count / 22) * 18))),
            sortOrder: siblings.count
        )
    }

    private static func deriveCardTitle(from text: String, pageIndex: Int) -> String {
        MarginTokens.deriveExcerptCardTitle(from: text, pageIndex: pageIndex, fallbackPrefix: "截图摘录")
    }

    nonisolated public static func nextClozeIndex(in text: String, existingSpans: [ClozeSpan] = []) -> Int {
        var maxIdx = existingSpans.map(\.clozeIndex).max() ?? 0
        if let regex = try? NSRegularExpression(pattern: #"\{\{[cC](\d+)::"#) {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if match.numberOfRanges > 1,
                   let idx = Int(ns.substring(with: match.range(at: 1))),
                   idx > maxIdx {
                    maxIdx = idx
                }
            }
        }
        return max(1, maxIdx + 1)
    }

    nonisolated public static func blockedClozeRanges(
        in rawText: String,
        existingSpans: [ClozeSpan] = []
    ) -> [NSRange] {
        let ns = rawText as NSString
        var blocked: [NSRange] = existingSpans.compactMap { span in
            let r = NSRange(location: span.location, length: span.length)
            guard r.location >= 0, r.length > 0, r.location + r.length <= ns.length else { return nil }
            return r
        }
        for pat in [#"\{\{[^{}]*\}\}"#, #"==[^=\n]+=="#] {
            if let regex = try? NSRegularExpression(pattern: pat) {
                blocked.append(contentsOf: regex.matches(in: rawText, range: NSRange(location: 0, length: ns.length)).map(\.range))
            }
        }
        return blocked
    }

    nonisolated public static func findUnclozedRange(
        of substring: String,
        in rawText: String,
        existingSpans: [ClozeSpan] = []
    ) -> NSRange? {
        guard !substring.isEmpty, !rawText.isEmpty else { return nil }
        let ns = rawText as NSString
        let blocked = blockedClozeRanges(in: rawText, existingSpans: existingSpans)
        var searchStart = 0
        while searchStart < ns.length {
            let candidate = ns.range(
                of: substring,
                options: [],
                range: NSRange(location: searchStart, length: ns.length - searchStart)
            )
            guard candidate.location != NSNotFound else { return nil }
            if !blocked.contains(where: { NSIntersectionRange($0, candidate).length > 0 }) {
                return candidate
            }
            searchStart = candidate.location + 1
        }
        return nil
    }

    public func addClozeToNodeOrExcerpt(nodeID: String, selectedSubstring: String, hint: String? = nil) {
        guard var node = nodes.first(where: { $0.id == nodeID }), !selectedSubstring.isEmpty else { return }
        let linkedExSpans = node.excerptID.flatMap { database.getExcerpt(id: $0)?.clozeSpans } ?? []
        let nextIdx = Self.nextClozeIndex(in: node.title + "\n" + node.bodyText, existingSpans: linkedExSpans)
        let cleanHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hintSuffix = (cleanHint?.isEmpty == false) ? "::\(cleanHint!)" : ""
        let token = "{{c\(nextIdx)::\(selectedSubstring)\(hintSuffix)}}"
        if let nsRange = Self.findUnclozedRange(of: selectedSubstring, in: node.bodyText),
           let swiftRange = Range(nsRange, in: node.bodyText) {
            node.bodyText.replaceSubrange(swiftRange, with: token)
        } else if (node.bodyText.isEmpty || !node.bodyText.contains(selectedSubstring)),
                  let nsRange = Self.findUnclozedRange(of: selectedSubstring, in: node.title),
                  let swiftRange = Range(nsRange, in: node.title) {
            node.title.replaceSubrange(swiftRange, with: token)
        } else if !node.bodyText.contains(selectedSubstring) && !node.title.contains(selectedSubstring) {
            node.bodyText += (node.bodyText.isEmpty ? "" : "\n") + token
        } else {
            return
        }
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "添加重点挖空")
        node.updatedAt = Date()
        let (saved, virtualRows) = (try? performMutation {
            try recordingVirtualExcerptRows(for: undoSnapshot) { () throws -> Bool in
                try database.upsertNode(node)
                if let exID = node.excerptID, var ex = database.getExcerpt(id: exID) {
                    if ex.text.contains("{{") {
                        if !ex.clozeSpans.isEmpty {
                            ex.text = ex.effectiveClozeMarkup
                            ex.clozeSpans.removeAll()
                        }
                        if let r = Self.findUnclozedRange(of: selectedSubstring, in: ex.text) {
                            ex.text = (ex.text as NSString).replacingCharacters(in: r, with: token)
                            ex.isEmphasis = true
                            try database.upsertExcerpt(ex)
                        }
                    } else if let r = Self.findUnclozedRange(of: selectedSubstring, in: ex.text, existingSpans: ex.clozeSpans) {
                        ex.clozeSpans.append(ClozeSpan(
                            clozeIndex: nextIdx,
                            location: r.location,
                            length: r.length,
                            answerText: selectedSubstring,
                            hint: (cleanHint?.isEmpty == false) ? cleanHint : nil
                        ))
                        ex.isEmphasis = true
                        try database.upsertExcerpt(ex)
                    }
                }
                // Keep linked review flashcards synchronized with updated cloze markup (including title-only cloze).
                let effectiveClozeText = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? node.title : node.bodyText
                for var card in database.listFlashcards(studySetID: node.studySetID)
                where card.sourceNodeID == node.id || (node.excerptID != nil && card.sourceExcerptID == node.excerptID) {
                    card.questionMode = .cloze
                    card.clozeMarkup = effectiveClozeText
                    card.backContent = effectiveClozeText
                    if card.isQuestionManuallyEdited != true {
                        card.frontTitle = node.title
                        card.frontPrompt = effectiveClozeText
                    }
                    try database.upsertFlashcard(card)
                }
                return true
            }
        }) ?? (false, nil)
        if saved, let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot, virtualRows: virtualRows) }
        if let ss = activeStudySet {
            reloadActiveStudySetContents(for: ss)
            allFlashcards = database.listFlashcards()
        }
        showToast("已添加重点挖空 c\(nextIdx)")
    }

    // MARK: - MindMap & Outline Editing Operations

    @discardableResult
    public func createNode(
        title: String,
        bodyText: String = "",
        parentID: String? = nil,
        colorIndex: Int? = nil,
        x: Double? = nil,
        y: Double? = nil
    ) -> MindMapNode? {
        guard case let .studySet(studySetID) = activeRoute,
              activeStudySet?.id == studySetID else { return nil }
        let effectiveParentID = parentID ?? focusedBranchNodeID ?? activeChildMindMapOwnerID
        do {
            let created = try performMutation {
                try database.inTransaction { () throws -> MindMapNode? in
                    guard let owner = database.getStudySet(id: studySetID), !owner.isTrashed else { return nil }
                    let liveNodes = database.listNodes(studySetID: studySetID)
                    var parentNode = effectiveParentID.flatMap { id in liveNodes.first { $0.id == id } }
                    guard effectiveParentID == nil || parentNode != nil else { return nil }
                    let inheritedOwnerID = parentNode.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID }
                        ?? activeChildMindMapOwnerID
                    if let inheritedOwnerID {
                        guard liveNodes.contains(where: { $0.id == inheritedOwnerID }) else { return nil }
                    }
                    let siblings = liveNodes.filter {
                        $0.parentID == effectiveParentID && $0.childMindMapOwnerID == inheritedOwnerID
                    }.sorted { $0.sortOrder < $1.sortOrder }
                    let posX = x ?? ((parentNode?.x ?? 100) + (parentNode != nil ? 290 : 0))
                    var posY = y ?? ((siblings.last?.y ?? (parentNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 114))
                    if x == nil && y == nil {
                        while liveNodes.contains(where: {
                            $0.childMindMapOwnerID == inheritedOwnerID && hypot($0.x - posX, $0.y - posY) < 8.0
                        }) { posY += 114 }
                    }
                    let sourceDocument = activeDocument.flatMap { document in
                        owner.documentIDs.contains(document.id) ? database.getDocument(id: document.id) : nil
                    }.flatMap { $0.isTrashed ? nil : $0 }
                    let node = MindMapNode(
                        studySetID: studySetID, parentID: effectiveParentID,
                        childMindMapOwnerID: inheritedOwnerID, title: title, bodyText: bodyText,
                        documentID: sourceDocument?.id,
                        pageIndex: sourceDocument.map { max(0, min(activePageIndex, max(1, $0.pageCount) - 1)) } ?? 0,
                        colorIndex: colorIndex ?? activeColorIndex, x: posX, y: posY,
                        sortOrder: siblings.count
                    )
                    if var expanded = parentNode, expanded.isCollapsed {
                        expanded.isCollapsed = false
                        expanded.updatedAt = Date()
                        try database.upsertNode(expanded)
                        parentNode = expanded
                    }
                    try database.upsertNode(node)
                    return node
                }
            }
            guard let created else {
                showToast("学习集或父卡片已删除或位于回收站")
                reloadAll()
                return nil
            }
            nodes = database.listNodes(studySetID: studySetID)
            if created.childMindMapOwnerID == activeChildMindMapOwnerID {
                focusedNodeID = created.id
                selectedNodeIDs = [created.id]
            }
            layoutRefreshTrigger = UUID()
            return created
        } catch {
            showToast("保存卡片失败：\(error.localizedDescription)")
            return nil
        }
    }

    public func updateNode(_ node: MindMapNode) {
        guard case let .studySet(studySetID) = activeRoute,
              studySetID == node.studySetID, activeStudySet?.id == studySetID else { return }
        var updated = node
        updated.updatedAt = Date()
        do {
            let saved = try performMutation {
                try database.inTransaction { () throws -> Bool in
                    guard let owner = database.getStudySet(id: studySetID), !owner.isTrashed,
                          let current = database.getNode(id: node.id), current.studySetID == studySetID else { return false }
                    if let parentID = updated.parentID {
                        guard let parent = database.getNode(id: parentID), parent.studySetID == studySetID else { return false }
                    }
                    try database.upsertNode(updated)
                    // Keep linked excerpts' color & linked flashcards' content/color synchronized atomically.
                    if current.colorIndex != updated.colorIndex {
                        var linkedExIDs = Set(updated.mergedExcerptIDs)
                        if let exID = updated.excerptID { linkedExIDs.insert(exID) }
                        for exID in linkedExIDs {
                            if var ex = database.getExcerpt(id: exID), ex.studySetID == studySetID {
                                ex.colorIndex = updated.colorIndex
                                ex.updatedAt = updated.updatedAt
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    let commentAppendix = updated.comments
                        .map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    let combinedBack = [updated.bodyText.trimmingCharacters(in: .whitespacesAndNewlines), commentAppendix]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                    let hasCloze = updated.bodyText.contains("{{") || updated.title.contains("{{")
                    let clozeSource = updated.bodyText.contains("{{") ? updated.bodyText : updated.title
                    for var card in database.listFlashcards(studySetID: studySetID)
                    where card.sourceNodeID == updated.id || (updated.excerptID != nil && card.sourceExcerptID == updated.excerptID) {
                        var cardChanged = false
                        if card.colorIndex != updated.colorIndex { card.colorIndex = updated.colorIndex; cardChanged = true }
                        if card.tags != updated.tags { card.tags = updated.tags; cardChanged = true }
                        if card.isQuestionManuallyEdited != true, !updated.title.isEmpty, card.frontTitle != updated.title {
                            card.frontTitle = updated.title; cardChanged = true
                        }
                        if !combinedBack.isEmpty, card.backContent != combinedBack {
                            card.backContent = combinedBack; cardChanged = true
                        }
                        if hasCloze {
                            if card.clozeMarkup != clozeSource { card.clozeMarkup = clozeSource; cardChanged = true }
                            if card.isQuestionManuallyEdited != true, card.frontPrompt != clozeSource {
                                card.frontPrompt = clozeSource; cardChanged = true
                            }
                        }
                        if card.imagePath != updated.imagePath { card.imagePath = updated.imagePath; cardChanged = true }
                        if cardChanged { try database.upsertFlashcard(card) }
                    }
                    return true
                }
            }
            guard saved else {
                showToast("卡片或学习集已删除或位于回收站")
                reloadAll()
                return
            }
            if let index = nodes.firstIndex(where: { $0.id == updated.id }) {
                nodes[index] = updated
            } else {
                nodes = database.listNodes(studySetID: studySetID)
            }
            excerpts = database.listExcerpts(studySetID: studySetID)
            allFlashcards = database.listFlashcards()
            studySetFlashcards = database.listFlashcards(studySetID: studySetID)
        } catch {
            showToast("保存卡片失败：\(error.localizedDescription)")
        }
    }

    private nonisolated static func outlineSiblingPrecedes(_ lhs: MindMapNode, _ rhs: MindMapNode) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    public func reorderNodeRelativeToSibling(movingID: String, targetSiblingID: String, placeBefore: Bool) {
        guard movingID != targetSiblingID,
              let target = nodes.first(where: { $0.id == targetSiblingID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == target.parentID && $0.childMindMapOwnerID == target.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        let targetIdx = siblings.firstIndex(where: { $0.id == targetSiblingID }) ?? siblings.count
        let insertIdx = placeBefore ? targetIdx : (targetIdx + 1)
        reparentNode(nodeID: movingID, newParentID: target.parentID, insertIndex: insertIdx,
                     targetOwnerID: target.childMindMapOwnerID)
    }

    /// The insertion index uses the destination list before the moving node is removed.
    public func reparentNode(nodeID: String, newParentID: String?, insertIndex: Int? = nil) {
        let parent = newParentID.flatMap { id in nodes.first(where: { $0.id == id }) }
        guard newParentID == nil || parent != nil else { return }
        let targetOwnerID: String?
        if let parent {
            targetOwnerID = parent.hasChildMindMap ? parent.id : parent.childMindMapOwnerID
        } else {
            targetOwnerID = activeChildMindMapOwnerID
        }
        reparentNode(nodeID: nodeID, newParentID: newParentID, insertIndex: insertIndex,
                     targetOwnerID: targetOwnerID)
    }

    private func reparentNode(nodeID: String, newParentID: String?, insertIndex: Int?, targetOwnerID: String?) {
        guard let ss = activeStudySet,
              var moving = nodes.first(where: { $0.id == nodeID }),
              nodeID != newParentID else { return }

        // Prevent both structural and child-mindmap ownership cycles.
        let descendants = collectSubtreeIDs(rootID: nodeID, in: nodes, includeChildMindMapOwned: true)
        if let newParentID, descendants.contains(newParentID) { return }
        if let targetOwnerID, descendants.contains(targetOwnerID) { return }

        let previousParentID = moving.parentID
        let previousOwnerID = moving.childMindMapOwnerID
        let previousSiblings = nodes
            .filter { $0.parentID == previousParentID && $0.childMindMapOwnerID == previousOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        let sameList = previousParentID == newParentID && previousOwnerID == targetOwnerID
        let oldIdxInSameParent = sameList
            ? previousSiblings.firstIndex(where: { $0.id == nodeID })
            : nil

        let newParentNode = newParentID.flatMap { pid in nodes.first(where: { $0.id == pid }) }
        let ownerChanged = (previousOwnerID != targetOwnerID)
        moving.parentID = newParentID
        moving.childMindMapOwnerID = targetOwnerID

        var siblings = nodes
            .filter { $0.parentID == newParentID && $0.id != nodeID && $0.childMindMapOwnerID == targetOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        var adjustedInsert = insertIndex ?? siblings.count
        if let oldIdx = oldIdxInSameParent, let reqIdx = insertIndex, oldIdx < reqIdx {
            adjustedInsert = reqIdx - 1
        }
        let clampedIdx = min(siblings.count, max(0, adjustedInsert))
        siblings.insert(moving, at: clampedIdx)

        var sameScopeDescendantIDs: Set<String> = []
        if ownerChanged {
            var queue: [String] = moving.hasChildMindMap ? [] : [nodeID]
            while let cur = queue.popLast() {
                for child in nodes where child.parentID == cur && child.id != nodeID && !sameScopeDescendantIDs.contains(child.id) {
                    sameScopeDescendantIDs.insert(child.id)
                    if !child.hasChildMindMap {
                        queue.append(child.id)
                    }
                }
            }
        }

        performMutation {
            try? database.inTransaction {
                if !sameList {
                    for (index, var sourceSibling) in previousSiblings.filter({ $0.id != nodeID }).enumerated() {
                        sourceSibling.sortOrder = index
                        sourceSibling.updatedAt = Date()
                        try database.upsertNode(sourceSibling)
                    }
                }
                if let newParentNode, var p = database.getNode(id: newParentNode.id), p.isCollapsed {
                    p.isCollapsed = false
                    try database.upsertNode(p)
                }
                for (i, var sib) in siblings.enumerated() {
                    sib.sortOrder = i
                    sib.updatedAt = Date()
                    try database.upsertNode(sib)
                }
                if ownerChanged && !sameScopeDescendantIDs.isEmpty {
                    let liveMap = Dictionary(uniqueKeysWithValues: database.listNodes(studySetID: ss.id).map { ($0.id, $0) })
                    for descID in sameScopeDescendantIDs {
                        if var desc = liveMap[descID] {
                            desc.childMindMapOwnerID = targetOwnerID
                            try database.upsertNode(desc)
                        }
                    }
                }
                if let oldOwnerID = previousOwnerID, oldOwnerID != targetOwnerID {
                    let liveAfter = database.listNodes(studySetID: ss.id)
                    if !liveAfter.contains(where: { $0.childMindMapOwnerID == oldOwnerID }),
                       var oldOwner = liveAfter.first(where: { $0.id == oldOwnerID }),
                       oldOwner.hasChildMindMap {
                        oldOwner.hasChildMindMap = false
                        try database.upsertNode(oldOwner)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        layoutRefreshTrigger = UUID()
    }

    /// Signature MarginNote Drag-to-Merge Cards
    public func mergeNodes(sourceIDs: [String], intoTargetID targetID: String) {
        guard let ss = activeStudySet,
              var target = nodes.first(where: { $0.id == targetID }) else { return }
        // Guard against merging an ancestor into its own descendant (which would orphan the subtree)
        var seenSourceIDs = Set<String>()
        let sources = sourceIDs
            .filter { $0 != targetID }
            .filter { srcID in !collectSubtreeIDs(rootID: srcID, in: nodes, includeChildMindMapOwned: true).contains(targetID) }
            .compactMap { id -> MindMapNode? in
                guard seenSourceIDs.insert(id).inserted else { return nil }
                return nodes.first(where: { $0.id == id })
            }
        guard !sources.isEmpty else { return }
        let mergedSourceSet = Set(sources.map(\.id))
        let targetHadChildMapOriginally = target.hasChildMindMap
        let sourceChildMapOwners = Set(sources.filter(\.hasChildMindMap).map(\.id))
        var affectedOldOwnerIDs = Set(sources.compactMap(\.childMindMapOwnerID))

        performMutation {
            try? database.inTransaction {
                let initialNodes = database.listNodes(studySetID: ss.id)
                let preMergeOwnedSurvivorIDs = Set(
                    initialNodes.filter { n in
                        n.id != target.id &&
                        !mergedSourceSet.contains(n.id) &&
                        ((targetHadChildMapOriginally && n.childMindMapOwnerID == target.id) ||
                         (n.childMindMapOwnerID.map { sourceChildMapOwners.contains($0) } ?? false))
                    }.map(\.id)
                )

                for src in sources {
                    if !src.bodyText.isEmpty {
                        target.bodyText = [target.bodyText, src.bodyText]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n\n")
                    } else if !src.title.isEmpty && src.title != target.title {
                        target.comments.append(CommentBlock(kind: .plainText, content: src.title))
                    }
                    if let exID = src.excerptID, exID != target.excerptID, !target.mergedExcerptIDs.contains(exID) {
                        if target.excerptID == nil {
                            target.excerptID = exID
                            if var ex = database.getExcerpt(id: exID) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                                target.documentID = ex.documentID
                                target.pageIndex = ex.pageIndex
                                target.highlightRect = ex.rects.first
                            }
                        } else {
                            target.mergedExcerptIDs.append(exID)
                            if var ex = database.getExcerpt(id: exID) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    for mergedEx in src.mergedExcerptIDs where mergedEx != target.excerptID {
                        if target.excerptID == nil {
                            target.excerptID = mergedEx
                            if var ex = database.getExcerpt(id: mergedEx) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                                target.documentID = ex.documentID
                                target.pageIndex = ex.pageIndex
                                target.highlightRect = ex.rects.first
                            }
                        } else {
                            if !target.mergedExcerptIDs.contains(mergedEx) {
                                target.mergedExcerptIDs.append(mergedEx)
                            }
                            if var ex = database.getExcerpt(id: mergedEx) {
                                ex.linkedNodeID = target.id
                                ex.colorIndex = target.colorIndex
                                ex.updatedAt = Date()
                                try database.upsertExcerpt(ex)
                            }
                        }
                    }
                    target.comments.append(contentsOf: src.comments)
                    for tag in src.tags where !target.tags.contains(tag) {
                        target.tags.append(tag)
                    }
                    if target.imagePath == nil, let img = src.imagePath {
                        target.imagePath = img
                    }

                    let currentNodes = database.listNodes(studySetID: ss.id)
                    for var child in currentNodes
                    where !mergedSourceSet.contains(child.id) && child.id != target.id && (child.parentID == src.id || child.childMindMapOwnerID == src.id) {
                        if let oldOwner = child.childMindMapOwnerID {
                            affectedOldOwnerIDs.insert(oldOwner)
                        }
                        if child.parentID == src.id {
                            child.parentID = target.id
                        }
                        if child.childMindMapOwnerID == src.id {
                            child.childMindMapOwnerID = target.id
                        }
                        try database.upsertNode(child)
                    }
                }

                for var card in database.listFlashcards(studySetID: ss.id)
                where card.sourceNodeID.map({ mergedSourceSet.contains($0) }) == true {
                    card.sourceNodeID = target.id
                    card.colorIndex = target.colorIndex
                    try database.upsertFlashcard(card)
                }
                for src in sources {
                    try database.deleteNode(id: src.id)
                }
                for link in database.listCrossLinks(studySetID: ss.id)
                where mergedSourceSet.contains(link.sourceNodeID) || mergedSourceSet.contains(link.targetNodeID) {
                    try database.deleteCrossLink(id: link.id)
                }
                for var peer in database.listNodes(studySetID: ss.id)
                where peer.id != target.id && !mergedSourceSet.contains(peer.id) && !Set(peer.linkedNodeIDs).isDisjoint(with: mergedSourceSet) {
                    peer.linkedNodeIDs.removeAll { mergedSourceSet.contains($0) }
                    try database.upsertNode(peer)
                }

                var postNodes = database.listNodes(studySetID: ss.id)
                let survivingIDs = Set(postNodes.filter { $0.id != target.id && !mergedSourceSet.contains($0.id) }.map(\.id))
                let targetHasActualOwnedMembers = !preMergeOwnedSurvivorIDs.isDisjoint(with: survivingIDs)
                target.hasChildMindMap = targetHasActualOwnedMembers
                let finalChildOwnerScope: String? = target.hasChildMindMap ? target.id : target.childMindMapOwnerID

                var unifyByID = Dictionary(uniqueKeysWithValues: postNodes.map { ($0.id, $0) })
                var unifyQueue: [String] = []
                var unifyVisited: Set<String> = []
                for var rootChild in postNodes
                where rootChild.id != target.id && !mergedSourceSet.contains(rootChild.id) &&
                      (rootChild.parentID == target.id || preMergeOwnedSurvivorIDs.contains(rootChild.id)) {
                    guard unifyVisited.insert(rootChild.id).inserted else { continue }
                    // Preserve nested Child MindMap owners' descendants; only unify rootChild itself + non-nested subtree
                    if rootChild.childMindMapOwnerID != finalChildOwnerScope {
                        if let prevO = rootChild.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                        rootChild.childMindMapOwnerID = finalChildOwnerScope
                        unifyByID[rootChild.id] = rootChild
                        try database.upsertNode(rootChild)
                    }
                    if !rootChild.hasChildMindMap {
                        unifyQueue.append(rootChild.id)
                    }
                }
                while let curID = unifyQueue.popLast() {
                    for var desc in unifyByID.values
                    where desc.parentID == curID && desc.id != target.id && !mergedSourceSet.contains(desc.id) && !unifyVisited.contains(desc.id) {
                        unifyVisited.insert(desc.id)
                        if desc.childMindMapOwnerID != finalChildOwnerScope {
                            if let prevO = desc.childMindMapOwnerID { affectedOldOwnerIDs.insert(prevO) }
                            desc.childMindMapOwnerID = finalChildOwnerScope
                            unifyByID[desc.id] = desc
                            try database.upsertNode(desc)
                        }
                        if !desc.hasChildMindMap {
                            unifyQueue.append(desc.id)
                        }
                    }
                }

                postNodes = database.listNodes(studySetID: ss.id)
                for oldOwnerID in affectedOldOwnerIDs where oldOwnerID != target.id && !mergedSourceSet.contains(oldOwnerID) {
                    if !postNodes.contains(where: { $0.childMindMapOwnerID == oldOwnerID }),
                       var oldOwner = postNodes.first(where: { $0.id == oldOwnerID }),
                       oldOwner.hasChildMindMap {
                        oldOwner.hasChildMindMap = false
                        try database.upsertNode(oldOwner)
                    }
                }
                target.linkedNodeIDs.removeAll { mergedSourceSet.contains($0) || $0 == target.id }
                target.height = min(260, target.height + Double(sources.count * 34))
                target.updatedAt = Date()
                try database.upsertNode(target)
            }
        }
        reloadActiveStudySetContents(for: ss)
        if activeChildMindMapOwnerID == target.id && !target.hasChildMindMap {
            activeChildMindMapOwnerID = nil
        }
        focusedNodeID = target.id
        selectedNodeIDs = [target.id]
        layoutRefreshTrigger = UUID()
        showToast("已合并 \(sources.count + 1) 张卡片")
    }

    public func indentNodeInOutline(_ nodeID: String) {
        guard let current = nodes.first(where: { $0.id == nodeID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == current.parentID && $0.childMindMapOwnerID == current.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        guard let idx = siblings.firstIndex(where: { $0.id == nodeID }), idx > 0 else { return }
        let previousSibling = siblings[idx - 1]
        reparentNode(nodeID: nodeID, newParentID: previousSibling.id)
    }

    public func outdentNodeInOutline(_ nodeID: String) {
        guard let current = nodes.first(where: { $0.id == nodeID }),
              let parentID = current.parentID,
              parentID != activeChildMindMapOwnerID,
              parentID != focusedBranchNodeID,
              let parent = nodes.first(where: { $0.id == parentID }) else { return }
        let siblings = nodes
            .filter { $0.parentID == parent.parentID && $0.childMindMapOwnerID == parent.childMindMapOwnerID }
            .sorted(by: Self.outlineSiblingPrecedes)
        guard let parentIndex = siblings.firstIndex(where: { $0.id == parent.id }) else { return }
        reparentNode(nodeID: nodeID, newParentID: parent.parentID, insertIndex: parentIndex + 1,
                     targetOwnerID: parent.childMindMapOwnerID)
    }

    public func toggleNodeCollapse(_ nodeID: String) {
        guard var node = nodes.first(where: { $0.id == nodeID }) else { return }
        node.isCollapsed.toggle()
        updateNode(node)
        layoutRefreshTrigger = UUID()
    }

    public func deleteNodes(ids: Set<String>) {
        guard let ss = activeStudySet, !ids.isEmpty else { return }
        var allToDelete = Set<String>()
        for id in ids {
            allToDelete.formUnion(collectSubtreeIDs(rootID: id, in: nodes, includeChildMindMapOwned: true))
        }
        let preDeleteFrames = database.listFrames(studySetID: ss.id)
        let originallyNonEmptyFrameIDs = Set(preDeleteFrames.filter { !$0.nodeIDs.isEmpty }.map(\.id))
        performMutation {
            try? database.inTransaction {
                for id in allToDelete {
                    try database.deleteNode(id: id)
                }
                let survivingNodes = database.listNodes(studySetID: ss.id)
                let survivingNodeIDs = Set(survivingNodes.map(\.id))
                var survivingReferencedExcerptIDs = Set<String>()
                for node in survivingNodes {
                    if let exID = node.excerptID { survivingReferencedExcerptIDs.insert(exID) }
                    for mergedID in node.mergedExcerptIDs { survivingReferencedExcerptIDs.insert(mergedID) }
                }
                for var ex in database.listExcerpts(studySetID: ss.id) where ex.linkedNodeID != nil && allToDelete.contains(ex.linkedNodeID!) {
                    if !survivingReferencedExcerptIDs.contains(ex.id) {
                        // Delete exclusively-linked excerpt highlights atomically with their card.
                        try database.deleteExcerpt(id: ex.id)
                    } else {
                        ex.linkedNodeID = nil
                        try database.upsertExcerpt(ex)
                    }
                }
                for var frame in database.listFrames(studySetID: ss.id) {
                    let originalCount = frame.nodeIDs.count
                    frame.nodeIDs.removeAll { allToDelete.contains($0) || !survivingNodeIDs.contains($0) }
                    let ownerDeleted: Bool = {
                        guard let fOwner = frame.childMindMapOwnerID else { return false }
                        return allToDelete.contains(fOwner) || !survivingNodeIDs.contains(fOwner)
                    }()
                    let becameEmptyAfterMemberDeletion = originallyNonEmptyFrameIDs.contains(frame.id) && frame.nodeIDs.isEmpty
                    if ownerDeleted || becameEmptyAfterMemberDeletion {
                        try database.deleteFrame(id: frame.id)
                    } else if frame.nodeIDs.count != originalCount {
                        try database.upsertFrame(frame)
                    }
                }
                for link in database.listCrossLinks(studySetID: ss.id) where allToDelete.contains(link.sourceNodeID) || allToDelete.contains(link.targetNodeID) {
                    try database.deleteCrossLink(id: link.id)
                }
                for var peer in database.listNodes(studySetID: ss.id) where !allToDelete.contains(peer.id) && !Set(peer.linkedNodeIDs).isDisjoint(with: allToDelete) {
                    peer.linkedNodeIDs.removeAll { allToDelete.contains($0) }
                    try database.upsertNode(peer)
                }
            }
        }
        reloadActiveStudySetContents(for: ss)
        selectedNodeIDs.removeAll()
        if let activeOwner = activeChildMindMapOwnerID {
            if allToDelete.contains(activeOwner) || nodes.first(where: { $0.id == activeOwner })?.hasChildMindMap != true {
                activeChildMindMapOwnerID = nil
            }
        }
        if let branchFocus = focusedBranchNodeID,
           allToDelete.contains(branchFocus) || !nodes.contains(where: { $0.id == branchFocus }) {
            focusedBranchNodeID = nil
        }
        let visibleIDs = Set(visibleMindMapNodes.map(\.id))
        if let f = focusedNodeID, allToDelete.contains(f) || !visibleIDs.contains(f) {
            focusedNodeID = visibleMindMapNodes.first(where: { $0.parentID == nil })?.id ?? visibleMindMapNodes.first?.id
        }
        layoutRefreshTrigger = UUID()
    }

    public func createFrame(title: String = "知识分组", nodeIDs: [String], colorIndex: Int? = nil, explicitRect: CGRect? = nil) {
        guard let ss = activeStudySet else { return }
        let memberNodes = nodes.filter { nodeIDs.contains($0.id) }
        let bounding: CGRect
        if let first = memberNodes.first {
            bounding = memberNodes.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }.insetBy(dx: -26, dy: -32)
        } else if let explicitRect, explicitRect.width > 20, explicitRect.height > 20 {
            bounding = explicitRect
        } else {
            bounding = CGRect(x: 120, y: 120, width: 380, height: 240)
        }
        let frame = MindMapFrame(
            studySetID: ss.id,
            childMindMapOwnerID: activeChildMindMapOwnerID,
            title: title,
            nodeIDs: nodeIDs,
            rect: CodableRect(bounding),
            colorIndex: colorIndex ?? activeColorIndex
        )
        performMutation { try? database.upsertFrame(frame) }
        frames = database.listFrames(studySetID: ss.id)
    }

    public func createCrossLink(sourceNodeID: String, targetNodeID: String, label: String = "关联", style: CrossLinkStyle = .curvedArrow) {
        guard let ss = activeStudySet, sourceNodeID != targetNodeID else { return }
        let link = CrossLink(
            studySetID: ss.id,
            sourceNodeID: sourceNodeID,
            targetNodeID: targetNodeID,
            label: label,
            colorIndex: activeColorIndex,
            style: style
        )
        performMutation {
            try? database.inTransaction {
                try database.upsertCrossLink(link)
                if var src = nodes.first(where: { $0.id == sourceNodeID }), !src.linkedNodeIDs.contains(targetNodeID) {
                    src.linkedNodeIDs.append(targetNodeID)
                    try database.upsertNode(src)
                }
                if var dst = nodes.first(where: { $0.id == targetNodeID }), !dst.linkedNodeIDs.contains(sourceNodeID) {
                    dst.linkedNodeIDs.append(sourceNodeID)
                    try database.upsertNode(dst)
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        showToast("已建立跨节点关联线")
    }

    public func deleteCrossLink(id: String) {
        guard let ss = activeStudySet,
              let existing = crossLinks.first(where: { $0.id == id }) else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "删除关联线")
        let remainingOther = crossLinks.contains {
            $0.id != id &&
            (($0.sourceNodeID == existing.sourceNodeID && $0.targetNodeID == existing.targetNodeID) ||
             ($0.sourceNodeID == existing.targetNodeID && $0.targetNodeID == existing.sourceNodeID))
        }
        performMutation {
            try? database.inTransaction {
                try database.deleteCrossLink(id: id)
                if !remainingOther {
                    if var src = nodes.first(where: { $0.id == existing.sourceNodeID }) {
                        src.linkedNodeIDs.removeAll { $0 == existing.targetNodeID }
                        try database.upsertNode(src)
                    }
                    if var dst = nodes.first(where: { $0.id == existing.targetNodeID }) {
                        dst.linkedNodeIDs.removeAll { $0 == existing.sourceNodeID }
                        try database.upsertNode(dst)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        layoutRefreshTrigger = UUID()
        showToast("已删除跨节点关联线")
    }

    public func convertBranchToChildMindMap(nodeID: String) {
        guard let ss = activeStudySet,
              var root = nodes.first(where: { $0.id == nodeID }) else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "转为子脑图")
        let priorOwner = root.childMindMapOwnerID
        let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var directSubtree = Set<String>()
        var childrenMap: [String: [MindMapNode]] = [:]
        for n in nodes {
            if let pid = n.parentID { childrenMap[pid, default: []].append(n) }
        }
        var queue = childrenMap[nodeID] ?? []
        while let cur = queue.popLast() {
            guard cur.childMindMapOwnerID == priorOwner else { continue }
            directSubtree.insert(cur.id)
            if !cur.hasChildMindMap {
                queue.append(contentsOf: childrenMap[cur.id] ?? [])
            }
        }
        performMutation {
            try? database.inTransaction {
                root.hasChildMindMap = true
                try database.upsertNode(root)
                for id in directSubtree {
                    if var desc = nodeByID[id] {
                        desc.childMindMapOwnerID = nodeID
                        try database.upsertNode(desc)
                    }
                }
                for var frame in database.listFrames(studySetID: ss.id)
                where frame.childMindMapOwnerID == priorOwner && !frame.nodeIDs.isEmpty {
                    if frame.nodeIDs.allSatisfy({ directSubtree.contains($0) }) {
                        frame.childMindMapOwnerID = nodeID
                        try database.upsertFrame(frame)
                    }
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        frames = database.listFrames(studySetID: ss.id)
        activeChildMindMapOwnerID = nodeID
        focusedBranchNodeID = nil
        focusedNodeID = nodeID
        selectedNodeIDs = [nodeID]
        mindMapCenterTrigger = UUID()
        layoutRefreshTrigger = UUID()
        showToast("已开启子脑图：\(root.title)")
    }

    // MARK: - Bidirectional Instant Jump + Pulse Highlight

    public func jumpToPDFSource(ofNodeID nodeID: String) {
        guard let node = nodes.first(where: { $0.id == nodeID }) else { return }
        let fallbackDocID = activeDocument?.id ?? activeStudySet?.activeDocumentID ?? activeStudySet?.documentIDs.first
        let docID = node.documentID ?? fallbackDocID
        guard let docID, let liveDoc = database.getDocument(id: docID), !liveDoc.isTrashed else {
            showToast("源文档已删除或位于回收站")
            return
        }
        _ = resolveCachedOrDBDocument(docID)
        let pageIdx = node.pageIndex ?? 0
        var rect = node.highlightRect
        let linkedExcerpt = node.excerptID.flatMap(database.getExcerpt(id:))
        if let ex = linkedExcerpt, !ex.rects.isEmpty {
            let first = ex.rects[0]
            let unionCGRect = ex.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            rect = CodableRect(unionCGRect, isNormalized: first.isNormalized)
        }

        if let prevDocID = activeDocument?.id {
            recordReadingJump(fromDocID: prevDocID, fromPage: activePageIndex)
        }
        if activeStudySet?.viewMode == .outlineOnly {
            updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
        } else if activeStudySet?.viewMode == .mindMapOnly || activeStudySet?.viewMode == .reviewMode {
            updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        }
        if let ssID = activeStudySet?.id, !(activeStudySet?.documentIDs.contains(docID) ?? false),
           database.getDocument(id: docID) != nil {
            attachDocument(docID, toStudySetID: ssID)
        }
        if activeDocument?.id != docID {
            selectMountedDocument(docID)
        }
        if liveDoc.format != .media { updateDocumentProgress(documentID: docID, pageIndex: pageIdx) }
        latestPulseJump = PulseJumpRequest(
            studySetID: activeStudySet?.id,
            documentID: docID,
            pageIndex: pageIdx,
            highlightRect: rect,
            excerptID: node.excerptID,
            nodeID: node.id,
            mediaRange: linkedExcerpt?.mediaRange
        )
    }

    public func jumpToPDFSource(ofExcerpt excerpt: Excerpt) {
        jumpToPDFSource(ofExcerpt: excerpt, nodeID: excerpt.linkedNodeID)
    }

    private func jumpToPDFSource(ofExcerpt excerpt: Excerpt, nodeID: String?) {
        guard let document = database.getDocument(id: excerpt.documentID), !document.isTrashed else {
            showToast("源文档已删除或位于回收站")
            return
        }
        if let previousDocumentID = activeDocument?.id {
            recordReadingJump(fromDocID: previousDocumentID, fromPage: activePageIndex)
        }
        if isDocumentReaderVisible || excerpt.studySetID.isEmpty {
            if activeRoute != .documentReader(documentID: document.id) { openDocument(document) }
        } else if let studySet = database.getStudySet(id: excerpt.studySetID),
                  !studySet.isTrashed, studySet.documentIDs.contains(document.id) {
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            selectMountedDocument(document.id)
            if let mode = activeStudySet?.viewMode {
                if mode == .outlineOnly {
                    updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                } else if mode == .mindMapOnly || mode == .reviewMode {
                    updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                }
            }
        } else {
            // Following a source does not silently attach it to a different learning set.
            openDocument(document)
        }
        guard activeDocument?.id == document.id else { return }
        if document.format != .media { updateDocumentProgress(documentID: document.id, pageIndex: excerpt.pageIndex) }
        let unionRect: CodableRect?
        if let first = excerpt.rects.first {
            let merged = excerpt.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            unionRect = CodableRect(merged, isNormalized: first.isNormalized)
        } else {
            unionRect = nil
        }
        latestPulseJump = PulseJumpRequest(
            studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
            documentID: document.id,
            pageIndex: activePageIndex,
            highlightRect: unionRect,
            excerptID: excerpt.id,
            nodeID: isDocumentReaderVisible ? nil : nodeID,
            mediaRange: excerpt.mediaRange
        )
    }

    /// Automatic document-to-map following never changes a route, pane layout,
    /// child-map scope, branch focus, filters, or collapsed branches.
    /// Explicit "Locate in mind map" commands continue to use jumpToMindMapNode.
    @discardableResult
    public func focusLinkedMindMapNodeGently(_ nodeID: String) -> Bool {
        guard studyLinkMode.linksDocumentToMap,
              case .studySet(let studyID) = activeRoute,
              let study = activeStudySet, study.id == studyID, !study.isTrashed,
              (study.viewMode == .splitDocAndMindMap && isMindMapVisible) || study.viewMode == .splitDocAndOutline,
              let document = activeDocument, !document.isTrashed,
              study.documentIDs.contains(document.id),
              visibleMindMapNodes.contains(where: { $0.id == nodeID && $0.studySetID == studyID }) else {
            return false
        }
        if focusedNodeID != nodeID { focusedNodeID = nodeID }
        let selection: Set<String> = [nodeID]
        if selectedNodeIDs != selection { selectedNodeIDs = selection }
        // Repeated selection still recenters after a manual pan; no reader pulse is emitted.
        mindMapCenterTrigger = UUID()
        return true
    }

    private struct MapTarget {
        let study: StudySet
        let id: String
        let topicID: UUID?
        let ownerID: String?
        let sourceIDs: [String]
        let legacy: MindMapNode?
    }

    private func mapTarget(_ selector: String, studyID: String? = nil) throws -> MapTarget? {
        let legacy = database.getNode(id: selector)
        func match(_ study: StudySet) throws -> MapTarget? {
            guard !study.isTrashed else { return nil }
            if let saved = try database.studyMindMap(id: study.id) {
                let book = try StudyXmindMigration.decodeWorkbook(saved.payload)
                guard let id = (try? StudyXmindMigration.resolveTopics([selector], in: book))?[selector] else { return nil }
                for sheet in book.sheets {
                    guard let topic = sheet.find(id) else { continue }
                    if legacy?.studySetID == study.id, id != StudyXmindMigration.topicID(selector),
                       topic.extras[StudyXmindMigration.legacyTopicKey] != .string(selector) { return nil }
                    let owner: String?
                    if case .string(let value)? = sheet.extras[StudyXmindMigration.legacyMapKey] { owner = value } else { owner = nil }
                    return MapTarget(study: study, id: legacy?.studySetID == study.id ? selector : id.uuidString,
                                     topicID: id, ownerID: owner, sourceIDs: StudyXmindMigration.excerptIDs(for: topic), legacy: nil)
                }
                return nil
            }
            guard let legacy, legacy.studySetID == study.id else { return nil }
            return MapTarget(study: study, id: legacy.id, topicID: nil, ownerID: legacy.childMindMapOwnerID, sourceIDs: [], legacy: legacy)
        }
        if let studyID, !studyID.isEmpty { return try database.getStudySet(id: studyID).flatMap(match) }
        if let active = activeStudySet, let target = try match(active) { return target }
        if let legacy, let study = database.getStudySet(id: legacy.studySetID) { return try match(study) }
        var result: MapTarget?
        for study in database.listStudySets(includeTrashed: false) where study.id != activeStudySet?.id {
            if let target = try match(study) {
                guard result == nil else { return nil }
                result = target
            }
        }
        return result
    }

    public func consumeStudyXmindFocus(_ request: StudyXmindFocusRequest) {
        if pendingStudyXmindFocus == request { pendingStudyXmindFocus = nil }
    }

    public func jumpToMindMapNode(_ nodeID: String) {
        do {
            if let target = try mapTarget(nodeID) { jumpToMindMapNode(target) }
        } catch { showToast(error.localizedDescription) }
    }

    private func jumpToMindMapNode(_ target: MapTarget) {
        if activeRoute != .studySet(studySetID: target.study.id) { openStudySet(target.study) }
        guard activeRoute == .studySet(studySetID: target.study.id) else { return }
        if let vm = activeStudySet?.viewMode,
           (vm == .docOnly || vm == .reviewMode || vm == .outlineOnly || vm == .splitDocAndOutline) {
            updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
        }
        if let topicID = target.topicID {
            activeChildMindMapOwnerID = target.ownerID
            focusedNodeID = target.id
            selectedNodeIDs = [target.id]
            mindMapCenterTrigger = UUID()
            pendingStudyXmindFocus = .init(studyID: target.study.id, topicID: topicID)
            return
        }
        guard let node = target.legacy else { return }
        let nodeID = node.id
        // Auto-unfold any collapsed ancestors so target node is guaranteed visible
        let nodeMap = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var cursor = node.parentID
        var unfoldedAny = false
        var guardDepth = 0
        performMutation {
            while let pid = cursor, guardDepth < 128 {
                guardDepth += 1
                if var anc = nodeMap[pid], anc.isCollapsed {
                    anc.isCollapsed = false
                    try? database.upsertNode(anc)
                    unfoldedAny = true
                }
                cursor = nodeMap[pid]?.parentID
            }
        }
        if unfoldedAny, let ss = activeStudySet {
            nodes = database.listNodes(studySetID: ss.id)
            layoutRefreshTrigger = UUID()
        }
        if let focusRoot = focusedBranchNodeID {
            let sub = collectSubtreeIDs(rootID: focusRoot, in: nodes)
            if !sub.contains(nodeID) {
                focusedBranchNodeID = nil
            }
        }
        activeChildMindMapOwnerID = node.childMindMapOwnerID
        focusedNodeID = nodeID
        selectedNodeIDs = [nodeID]
        mindMapCenterTrigger = UUID()
        pendingStudyXmindFocus = .init(studyID: node.studySetID, topicID: StudyXmindMigration.topicID(nodeID))
    }

    // MARK: - Live IPC Command Handler (CLI -> Running GUI)

    /// Tracks whether this process was launched/activated in the foreground by the user
    /// (Dock, Finder, `open`, etc.). Background launches (`open -g`) never become active
    /// until clicked, so IPC commands stay quietly in the background without stealing focus.
    public static var hasBeenUserActivated: Bool = false

    private var lastIPCActivateUptimeNs: UInt64 = 0

    private func activateAppAsyncForIPC() {
        guard ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] != "1" else { return }
        guard NSApplication.shared.activationPolicy() != .prohibited else { return }
        guard Self.hasBeenUserActivated, !NSApplication.shared.isActive else { return }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        guard nowNs >= lastIPCActivateUptimeNs + 500_000_000 else { return }
        lastIPCActivateUptimeNs = nowNs
        DispatchQueue.main.async {
            if Self.hasBeenUserActivated && !NSApplication.shared.isActive {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }

    private func resolveCachedOrDBDocument(_ docID: String) -> MarginDocument? {
        if let cached = cachedReaderDocument(for: docID) {
            return documentApplyingPendingProgress(cached)
        }
        guard let fetched = database.getDocument(id: docID) else { return nil }
        let updated = documentApplyingPendingProgress(fetched)
        documents.append(updated)
        return updated
    }

    private func resolveCachedOrDBStudySet(_ ssID: String) -> StudySet? {
        if let cached = studySets.first(where: { $0.id == ssID && !$0.isTrashed }) {
            return cached
        }
        guard let fetched = database.getStudySet(id: ssID), !fetched.isTrashed else { return nil }
        for dID in fetched.documentIDs where !documents.contains(where: { $0.id == dID }) {
            if let d = database.getDocument(id: dID) {
                documents.append(d)
            }
        }
        if let idx = studySets.firstIndex(where: { $0.id == ssID }) {
            studySets[idx] = fetched
        } else {
            studySets.insert(fetched, at: 0)
        }
        return fetched
    }

    public func handleIPCRequest(_ req: IPCRequest) -> IPCResponse {
        switch req.action {
        case .ping, .status:
            return makeStatusIPCResponse(id: req.id, message: "Aexus MarginReader GUI running")

        case .openStudySet:
            guard let studySetID = req.studySetID,
                  let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "StudySet not found")
            }
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            guard activeRoute == .studySet(studySetID: studySet.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Study workspace could not be opened")
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened study set \(studySet.title)")

        case .flushNotebookEditors:
            guard let path = req.liveArgs?["databasePath"] else { return .init(id: req.id, ok: false, message: "Missing library path") }
            func canonical(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
            guard canonical(path) == canonical(database.databasePath), let owner = activeRoute.notebookVersionOwner else {
                return .init(id: req.id, ok: true, message: "No editor for this library")
            }
            if let studyID = req.studySetID, owner != .init(kind: .study, id: studyID) {
                return .init(id: req.id, ok: true, message: "The selected study is not being edited")
            }
            if let documentID = req.documentID, owner != .init(kind: .document, id: documentID) {
                return .init(id: req.id, ok: true, message: "The selected document is not being edited")
            }
            do {
                try flushNotebookVersionEditors(for: owner)
                return .init(id: req.id, ok: true, message: "Editor state saved")
            } catch { return .init(id: req.id, ok: false, message: error.localizedDescription) }

        case .openReviewDeck:
            guard let deckID = req.studySetID,
                  let deck = database.getStudySet(id: deckID), !deck.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Review deck not found")
            }
            if activeRoute != .reviewDeck(deckID: deck.id) { openReviewDeck(deckID: deck.id) }
            guard activeRoute == .reviewDeck(deckID: deck.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Review workspace could not be opened")
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened review deck \(deck.title)")

        case .openDocument:
            guard let documentID = req.documentID,
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Document not found")
            }
            openDocument(document)
            guard activeRoute == .documentReader(documentID: document.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Document reader could not be opened")
            }
            if let pageIndex = req.pageIndex {
                explicitReaderOpenID = UUID()
                updateDocumentProgress(documentID: document.id, pageIndex: pageIndex)
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened document \(document.title)")

        case .selectReaderDocument:
            guard let documentID = req.documentID,
                  openReaderDocuments.contains(where: { $0.id == documentID }),
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab not found")
            }
            selectReaderDocument(documentID)
            guard activeRoute == .documentReader(documentID: documentID) else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab could not be selected")
            }
            return makeStatusIPCResponse(id: req.id, message: "Selected reader tab \(document.title)")

        case .closeReaderDocument:
            guard let documentID = req.documentID,
                  openReaderDocuments.contains(where: { $0.id == documentID }) else {
                return IPCResponse(id: req.id, ok: false, message: "Reader tab not found")
            }
            closeReaderDocument(documentID)
            return makeStatusIPCResponse(id: req.id, message: "Closed reader tab \(documentID)")

        case .jumpPDF:
            let priorReaderLocation = activeDocument.map { readingHistoryEntry(documentID: $0.id, pageIndex: activePageIndex) }
            let requestedExcerpt = req.excerptID.flatMap { database.getExcerpt(id: $0) }
            let explicitStudy: StudySet?
            if let studySetID = req.studySetID, !studySetID.isEmpty {
                guard let studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                    return IPCResponse(id: req.id, ok: false, message: "StudySet '\(studySetID)' not found")
                }
                explicitStudy = studySet
            } else {
                explicitStudy = nil
            }
            let fallbackDocumentID: String?
            if let studySet = explicitStudy {
                fallbackDocumentID = activeStudySet?.id == studySet.id
                    ? (activeDocument?.id ?? studySet.activeDocumentID ?? studySet.documentIDs.first)
                    : (studySet.activeDocumentID ?? studySet.documentIDs.first)
            } else {
                fallbackDocumentID = activeDocument?.id
            }
            guard let documentID = req.documentID ?? requestedExcerpt?.documentID ?? fallbackDocumentID,
                  let document = database.getDocument(id: documentID), !document.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "No available document")
            }
            if let studySet = explicitStudy {
                guard studySet.documentIDs.contains(document.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Document '\(document.id)' is not mounted in StudySet '\(studySet.title)'")
                }
                if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
                guard activeRoute == .studySet(studySetID: studySet.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Requested study workspace could not be opened")
                }
                selectMountedDocument(document.id)
            } else if case .studySet = activeRoute,
                      let studySet = activeStudySet, studySet.documentIDs.contains(document.id) {
                selectMountedDocument(document.id)
            } else if activeRoute != .documentReader(documentID: document.id) {
                // An unscoped document jump never searches for an arbitrary owner study.
                openDocument(document)
            }
            guard activeDocument?.id == document.id else {
                return IPCResponse(id: req.id, ok: false, message: "Document could not be mounted")
            }
            if case .studySet = activeRoute, let mode = activeStudySet?.viewMode,
               mode == .mindMapOnly || mode == .outlineOnly || mode == .reviewMode {
                updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
            }
            let matchingExcerpt = requestedExcerpt.flatMap { $0.documentID == document.id ? $0 : nil }
            let pageIndex = max(0, min(max(0, document.pageCount - 1), req.pageIndex ?? matchingExcerpt?.pageIndex ?? 0))
            if let priorReaderLocation,
               priorReaderLocation.documentID != document.id || priorReaderLocation.pageIndex != pageIndex {
                recordReadingJump(fromDocID: priorReaderLocation.documentID, fromPage: priorReaderLocation.pageIndex)
            }
            updateDocumentProgress(documentID: document.id, pageIndex: pageIndex)
            var highlightRect = req.highlightRect
            if highlightRect == nil, let excerpt = matchingExcerpt,
               excerpt.pageIndex == pageIndex, let first = excerpt.rects.first {
                let compatible = excerpt.rects.filter { $0.isNormalized == first.isNormalized }
                let merged = compatible.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
                highlightRect = CodableRect(merged, isNormalized: first.isNormalized)
            }
            latestPulseJump = PulseJumpRequest(
                studySetID: isDocumentReaderVisible ? nil : activeStudySet?.id,
                documentID: document.id, pageIndex: activePageIndex,
                highlightRect: highlightRect, excerptID: req.excerptID, nodeID: req.nodeID
            )
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Jumped to document \(document.id) page \(activePageIndex + 1)")

        case .focusNode:
            let target: MapTarget
            do {
                guard let selector = req.nodeID, let found = try mapTarget(selector, studyID: req.studySetID) else {
                    return IPCResponse(id: req.id, ok: false, message: "MindMap node not found in the requested StudySet")
                }
                target = found
            } catch { return IPCResponse(id: req.id, ok: false, message: error.localizedDescription) }
            if activeRoute == .studySet(studySetID: target.study.id) { reloadActiveStudySetContents(for: target.study) }
            jumpToMindMapNode(target)
            guard activeRoute == .studySet(studySetID: target.study.id) else {
                return IPCResponse(id: req.id, ok: false, message: "MindMap node could not be mounted")
            }
            if target.topicID != nil {
                if let source = target.sourceIDs.lazy.compactMap(database.getExcerpt(id:)).first(where: {
                    $0.studySetID == target.study.id && target.study.documentIDs.contains($0.documentID)
                        && database.getDocument(id: $0.documentID)?.isTrashed == false
                }) {
                    jumpToPDFSource(ofExcerpt: source, nodeID: target.id)
                }
            } else {
                jumpToPDFSource(ofNodeID: target.id)
            }
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Focused node \(target.id)")

        case .setTheme:
            guard let requestedTheme = req.theme else {
                return IPCResponse(id: req.id, ok: false, message: "Missing theme parameter")
            }
            if theme != requestedTheme { theme = requestedTheme }
            return makeStatusIPCResponse(id: req.id, message: "Switched theme to \(requestedTheme.rawValue)")

        case .setViewMode, .setSplitOrientation:
            if req.action == .setViewMode, req.viewMode == nil {
                return IPCResponse(id: req.id, ok: false, message: "Missing viewMode parameter")
            }
            guard req.viewMode != nil || req.splitOrientation != nil || req.splitRatio != nil else {
                return IPCResponse(id: req.id, ok: false, message: "Missing split configuration")
            }
            if let ratio = req.splitRatio, !ratio.isFinite {
                return IPCResponse(id: req.id, ok: false, message: "Split ratio must be finite")
            }
            let requestedStudyID = req.studySetID.flatMap { $0.isEmpty ? nil : $0 } ?? activeStudySet?.id
            guard let studySetID = requestedStudyID,
                  var studySet = database.getStudySet(id: studySetID), !studySet.isTrashed else {
                return IPCResponse(id: req.id, ok: false, message: "No active study set")
            }
            if req.viewMode == .reviewMode {
                // Review is navigation, not a persisted study layout.
                if let orientation = req.splitOrientation { studySet.splitOrientation = orientation }
                if let ratio = req.splitRatio, ratio.isFinite {
                    studySet.splitRatio = min(0.84, max(0.16, ratio))
                }
                if req.splitOrientation != nil || req.splitRatio?.isFinite == true {
                    do {
                        try performMutation { try database.upsertStudySet(studySet) }
                    } catch {
                        return IPCResponse(id: req.id, ok: false, message: error.localizedDescription)
                    }
                }
                openReviewDeck(deckID: studySet.id)
                guard activeRoute == .reviewDeck(deckID: studySet.id) else {
                    return IPCResponse(id: req.id, ok: false, message: "Review workspace could not be opened")
                }
                return makeStatusIPCResponse(id: req.id, message: "Opened review deck \(studySet.title)")
            }
            if activeRoute != .studySet(studySetID: studySet.id) { openStudySet(studySet) }
            guard activeRoute == .studySet(studySetID: studySet.id) else {
                return IPCResponse(id: req.id, ok: false, message: "Study workspace could not be opened")
            }
            updateActiveStudySet { current in
                if let mode = req.viewMode { current.viewMode = mode }
                if let orientation = req.splitOrientation { current.splitOrientation = orientation }
                if let ratio = req.splitRatio, ratio.isFinite {
                    current.splitRatio = min(0.84, max(0.16, ratio))
                }
            }
            guard activeRoute == .studySet(studySetID: studySet.id), let current = activeStudySet else {
                return IPCResponse(id: req.id, ok: false, message: "Study view could not be saved")
            }
            let matchesMode = req.viewMode.map { current.viewMode == $0 } ?? true
            let matchesOrientation = req.splitOrientation.map { current.splitOrientation == $0 } ?? true
            let matchesRatio = req.splitRatio.map { ratio in
                !ratio.isFinite || abs(current.splitRatio - min(0.84, max(0.16, ratio))) < 0.000_001
            } ?? true
            guard matchesMode && matchesOrientation && matchesRatio else {
                return IPCResponse(id: req.id, ok: false, message: "Study view could not be saved")
            }
            return makeStatusIPCResponse(id: req.id, message: "Updated study view and split configuration")

        case .setWorkspaceMode:
            let section = req.workspaceMode ?? .documents
            openLibrary(section: section)
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Switched library mode to \(section.rawValue)")

        case .reloadDatabase:
            reloadAll()
            return makeStatusIPCResponse(id: req.id, message: "Reloaded database state")

        case .readerControl:
            return handleReaderControlIPCRequest(req)

        case .setPresentation:
            return handlePresentationIPCRequest(req)

        case .search:
            let query = req.searchQuery ?? ""
            isShortcutHUDPresented = false
            omniSearchQuery = query
            isOmniSearchPresented = true
            activateAppAsyncForIPC()
            return makeStatusIPCResponse(id: req.id, message: "Opened OmniSearch for '\(query)'")
        }
    }

    public var visibleMindMapNodeCount: Int {
        guard isMindMapVisible else { return 0 }
        if let native = studyXmindExportSelection, native.studyID == activeStudySet?.id,
           let count = native.visibleTopicCount { return count }
        return visibleMindMapNodes.count
    }

    private func syncIPCStatusCache(recomputeVisibleCount: Bool = false) {
        guard !isApplyingRepositorySnapshot else { return }
        guard isDefaultStore else {
            MarginIPCStatusCache.shared.invalidateNonDefault()
            return
        }
        if recomputeVisibleCount {
            cachedVisibleNodeCount = visibleMindMapNodeCount
        }
        let snap = IPCResponse(
            id: "cached",
            ok: true,
            message: "Aexus MarginReader GUI running",
            activeWorkspaceMode: workspaceMode.rawValue,
            activeStudySetID: activeStudySet?.id,
            activeStudySetTitle: activeStudySet?.title,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            activeTheme: theme.rawValue,
            visibleNodeCount: cachedVisibleNodeCount,
            activeRoute: activeRoute,
            activeReviewDeckID: activeReviewDeckID,
            isMindMapVisible: isMindMapVisible,
            openReaderDocumentIDs: openReaderDocuments.map(\.id),
            readerState: readerControlState
        )
        MarginIPCStatusCache.shared.update(snap)
    }

    func makeStatusIPCResponse(id: String, message: String) -> IPCResponse {
        let vCount = visibleMindMapNodeCount
        if isDefaultStore {
            cachedVisibleNodeCount = vCount
        }
        let resp = IPCResponse(
            id: id,
            ok: true,
            message: message,
            activeWorkspaceMode: workspaceMode.rawValue,
            activeStudySetID: activeStudySet?.id,
            activeStudySetTitle: activeStudySet?.title,
            activeDocumentID: activeDocument?.id,
            activePageIndex: activePageIndex,
            focusedNodeID: focusedNodeID,
            activeTheme: theme.rawValue,
            visibleNodeCount: vCount,
            activeRoute: activeRoute,
            activeReviewDeckID: activeReviewDeckID,
            isMindMapVisible: isMindMapVisible,
            openReaderDocumentIDs: openReaderDocuments.map(\.id),
            readerState: readerControlState
        )
        if isDefaultStore {
            MarginIPCStatusCache.shared.update(resp)
        }
        return resp
    }
}
