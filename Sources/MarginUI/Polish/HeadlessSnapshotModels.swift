import Foundation
import MarginCore

// MARK: - Structured Offscreen Snapshot & UI Geometry Report Models

public enum HeadlessSnapshotScene: String, CaseIterable, Codable, Sendable {
    case libraryDocs = "library-docs"
    case libraryDocsList = "library-docs-list"
    case libraryFolder = "library-folder"
    case libraryStudySets = "library-studysets"
    case libraryStudySetsList = "library-studysets-list"
    case libraryReview = "library-review"
    case libraryEmpty = "library-empty"
    case libraryBackup = "library-backup"
    case libraryVersions = "library-versions"
    case libraryTrash = "library-trash"
    case documentReader = "document-reader"
    case documentReaderEPUB = "document-reader-epub"
    case documentReaderEPUBPaged = "document-reader-epub-paged"
    case documentReaderEPUBTwoPage = "document-reader-epub-two-page"
    case documentReaderEPUBAppearance = "document-reader-epub-appearance"
    case documentReaderEPUBImmersive = "document-reader-epub-immersive"
    case documentReaderEPUBImmersiveWriting = "document-reader-epub-immersive-writing"
    case documentReaderEPUBImmersiveRecall = "document-reader-epub-immersive-recall"
    case documentReaderProgressPreview = "document-reader-progress-preview"
    case documentReaderEPUBProgressPreview = "document-reader-epub-progress-preview"
    case documentReaderHorizontal = "document-reader-horizontal"
    case documentReaderTwoPage = "document-reader-two-page"
    case documentReaderAnnotations = "document-reader-annotations"
    case documentReaderImmersive = "document-reader-immersive"
    case documentReaderImmersiveWriting = "document-reader-immersive-writing"
    case documentReaderImmersiveRecall = "document-reader-immersive-recall"
    case documentReaderResearch = "document-reader-research"
    case documentReaderLibrary = "document-reader-library"
    case documentReaderTabsHidden = "document-reader-tabs-hidden"
    case documentReaderDimmed = "document-reader-dimmed"
    case documentReaderAnnotationsHidden = "document-reader-annotations-hidden"
    case documentReaderAnnotationsVisible = "document-reader-annotations-visible"
    case documentReaderProgressHidden = "document-reader-progress-hidden"
    case reviewFilters = "review-filters"
    case studyNavigator = "study-navigator"
    case exportPageSelection = "export-page-selection-thumbnails"
    case reviewSourceCard = "review-source-card"
    case documentReaderDrawer = "document-reader-drawer"
    case documentReaderThumbnails = "document-reader-thumbnails"
    case documentReaderBookmarks = "document-reader-bookmarks"
    case documentReaderExcerpts = "document-reader-excerpts"
    case documentReaderAppearance = "document-reader-appearance"
    case documentReaderAttachStudySet = "document-reader-attach-study-set"
    case documentReaderAttachNewStudySet = "document-reader-attach-new-study-set"
    case documentReaderOpenDocument = "document-reader-open-document"
    case documentReaderVirtualPDFEditor = "document-reader-virtual-pdf-editor"
    case documentReaderExcerptBar = "document-reader-excerpt-bar"
    case studySplit = "study-split"
    case studySplitInspector = "study-split-inspector"
    case studySplitLiveCode = "study-split-livecode"
    case mindmapLiveCode = "mindmap-livecode"
    case studyExcerptBar = "study-excerpt-bar"
    case studyPenBox = "study-pen-box"
    case mindmapDetail = "mindmap-detail"
    case outline = "outline"
    case cardEditor = "card-editor"
    case reviewDeck = "review-deck"
    case reviewCard = "review-card"
    case reviewFront = "review-front"
    case studyDrawer = "study-drawer"
    case omniSearch = "omni-search"
    case reviewStats = "review-stats"
    case libraryReviewList = "library-review-list"
    case studySplitDocLeft = "study-split-doc-left"
    case studySplitDocTop = "study-split-doc-top"
    case studySplitMapTop = "study-split-map-top"
    case studyComparison = "study-comparison"
    case researchDrawer = "research-drawer"
    case shortcutHUD = "shortcut-hud"
    case appearancePanel = "appearance-panel"
    case reviewBack = "review-back"
    case studyThumbnails = "study-thumbnails"
    case studyAnnotations = "study-annotations"
    case studyBookmarks = "study-bookmarks"
    case studyExcerpts = "study-excerpts"
    case studyPenBoxLeft = "study-pen-box-left"
    case libraryReviewSelected = "library-review-selected"
    case libraryReviewListSelected = "library-review-list-selected"
    case libraryReviewSession = "library-review-session"
    case libraryReviewReturned = "library-review-returned"

    case libraryNotebookCreation = "library-notebook-creation"
    case libraryCreateFolder = "library-create-folder"
    case libraryCreateCategory = "library-create-category"
    case libraryCreateSubcategory = "library-create-subcategory"
    case libraryNewStudySet = "library-new-study-set"
    case libraryDocumentInfo = "library-document-info"
    case libraryStudySetInfo = "library-study-set-info"
    case libraryFilter = "library-filter"
    case libraryRenameFolder = "library-rename-folder"
    case libraryEditTags = "library-edit-tags"
    case libraryAttachDocuments = "library-attach-documents"
    case libraryMoveFolder = "library-move-folder"
    case reviewSettings = "review-settings"
    case reviewStatisticsPanel = "review-statistics-panel"
    case reviewGenerateDeck = "review-generate-deck"
    case reviewNewCard = "review-new-card"
    case reviewRenameDeck = "review-rename-deck"
    case reviewEditCard = "review-edit-card"
    case exportConfiguration = "export-configuration-panel"
    case readerPenExpandedPanel = "reader-pen-expanded-panel"
    case readerPenCollapsedPanel = "reader-pen-collapsed-panel"
    case readerPenToolbar = "reader-pen-toolbar"
    case readerPenToolsPanel = "reader-pen-tools-panel"
    case readerReadingOptions = "reader-reading-options"
    case mindmapNodeEditor = "mindmap-node-editor"
    case mindmapCrossLinkEditor = "mindmap-cross-link-editor"
    case mindmapFrameEditor = "mindmap-frame-editor"
    case appearanceExpandedPanel = "appearance-expanded-panel"
    case workspaceSplitLayoutPanel = "workspace-split-layout-panel"
    case studyQuickManagePanel = "study-quick-manage-panel"
    case studyAttachDocumentsPanel = "study-attach-documents-panel"
    case pageJumpPanel = "page-jump-panel"
    case studyExcerptPalette = "study-excerpt-palette"
    case mindmapFilterPanel = "mindmap-filter-panel"
    case outlineFilterPanel = "outline-filter-panel"
    case librarySettings = "library-settings"
    case mindmapStylePanel = "mindmap-style-panel"
    case outlineSortPanel = "outline-sort-panel"
    case reviewDeckSelectorPanel = "review-deck-selector-panel"
    case exportDeckPickerPanel = "export-deck-picker-panel"

    case libraryRenameDocument = "library-rename-document"
    case libraryRenameStudySet = "library-rename-study-set"
    case libraryEditStudySetTags = "library-edit-study-set-tags"
    case libraryEditDocumentTagsBatch = "library-edit-document-tags-batch"
    case libraryEditStudySetTagsBatch = "library-edit-study-set-tags-batch"
    case libraryMoveDocuments = "library-move-documents"
    case libraryMoveStudySets = "library-move-study-sets"
    case libraryNewSubfolder = "library-new-subfolder"
    case libraryFilterStudySets = "library-filter-study-sets"
    case documentListPanel = "document-list-panel"

    case libraryCreateActionsPanel = "library-create-actions-panel"
    case libraryReviewOptionsPanel = "library-review-options-panel"

    case readerPenOptionsOverviewPanel = "reader-pen-options-overview-panel"
    case readerPenOptionsBrushPanel = "reader-pen-options-brush-panel"
    case readerPenOptionsRulesPanel = "reader-pen-options-rules-panel"
    case readerPenOptionsDockPanel = "reader-pen-options-dock-panel"
    case readerDockPanel = "reader-dock-panel"
    case readerMoreToolsPanel = "reader-more-tools-panel"
    case readerPenWidthPanel = "reader-pen-width-panel"
    case readerHighlighterWidthPanel = "reader-highlighter-width-panel"
    case readerExcerptOverflowPanel = "reader-excerpt-overflow-panel"
    case readerPageJumpPanel = "reader-page-jump-panel"
    case readerSecondaryPageJumpPanel = "reader-secondary-page-jump-panel"

    case mindmapOptionsPanel = "mindmap-options-panel"
    case mindmapHierarchyPanel = "mindmap-hierarchy-panel"
    case mindmapHierarchyRowOptionsPanel = "mindmap-hierarchy-row-options-panel"
    case outlineExpandLevelPanel = "outline-expand-level-panel"
    case outlineMorePanel = "outline-more-panel"
    case outlineBatchColorPanel = "outline-batch-color-panel"
    case cardReviewActionsPanel = "card-review-actions-panel"
    case cardColorPanel = "card-color-panel"
    case cardCommentActionsPanel = "card-comment-actions-panel"
    case cardImagePanel = "card-image-panel"
    case cardFormulaPanel = "card-formula-panel"
    case cardHierarchyPanel = "card-hierarchy-panel"
    case cardMorePanel = "card-more-panel"

    public var includesWindowTrafficLights: Bool {
        true
    }

    public var isLibraryScene: Bool {
        rawValue.hasPrefix("library-") && self != .libraryReviewSession
    }

    public var isDocumentReaderScene: Bool {
        rawValue == "document-reader" || rawValue.hasPrefix("document-reader-")
    }

    public var isImmersiveReaderScene: Bool {
        [.documentReaderImmersive, .documentReaderImmersiveWriting, .documentReaderImmersiveRecall,
         .documentReaderEPUBImmersive, .documentReaderEPUBImmersiveWriting, .documentReaderEPUBImmersiveRecall].contains(self)
    }

    /// The legacy library session name now captures the independent review route.
    public var isReviewDeckScene: Bool {
        rawValue.hasPrefix("review-") || self == .libraryReviewSession
            || self == .exportConfiguration || self == .exportDeckPickerPanel
    }

    /// Required configured workspace context, independent of measured view frames.
    /// nil means this scene does not require both document and synthesis panes.
    public var expectedPaneArrangement: String? {
        guard !isDocumentReaderScene else { return nil }
        switch self {
        case .studySplitDocTop, .studySplitMapTop:
            return "stacked"
        case .studySplit, .studySplitInspector, .studySplitLiveCode, .studySplitDocLeft, .studyExcerptBar, .studyExcerptPalette,
             .studyPenBox, .studyPenBoxLeft, .outline, .cardEditor, .studyDrawer, .studyNavigator,
             .studyThumbnails, .studyBookmarks, .studyExcerpts, .studyAnnotations, .omniSearch,
             .researchDrawer, .shortcutHUD, .appearancePanel, .appearanceExpandedPanel,
             .workspaceSplitLayoutPanel, .studyQuickManagePanel, .studyAttachDocumentsPanel,
             .pageJumpPanel, .documentListPanel:
            return "side-by-side"
        default:
            if rawValue.hasPrefix("reader-") || rawValue.hasPrefix("outline-") || rawValue.hasPrefix("card-") {
                return "side-by-side"
            }
            return nil
        }
    }
}

public struct UIElementBoundingBox: Codable, Equatable, Sendable {
    public let role: String
    public let identifier: String
    public let label: String
    /// Top-left origin coordinates in logical points (`pt`) within the rendered window
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(role: String, identifier: String, label: String, x: Double, y: Double, width: Double, height: Double) {
        self.role = role
        self.identifier = identifier
        self.label = label
        self.x = (x * 100).rounded() / 100
        self.y = (y * 100).rounded() / 100
        self.width = (width * 100).rounded() / 100
        self.height = (height * 100).rounded() / 100
    }
}

public struct HeadlessSnapshotItemReport: Codable, Equatable, Sendable {
    public let scene: String
    public let theme: String
    public let imagePath: String
    public let boundsJSONPath: String?
    public let pointWidth: Int
    public let pointHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scaleFactor: Double
    public let topLeftSampleHex: String
    public let sidebarSampleHex: String
    public let stageSampleHex: String
    public let nonUniformPixelRatio: Double
    public let elementCount: Int
    public let keyRegions: [String: UIElementBoundingBox]
    public let elements: [UIElementBoundingBox]
    /// Actual AppKit host frames, rounded to the same 0.01 pt precision as bounds.
    public let paneArrangement: String?
    public let topDeltaPt: Double?
    public let leftDeltaPt: Double?
    public let widthDeltaPt: Double?
    public let issues: [String]
    /// Observed store state at capture time; optional for decoding older reports.
    public var activeRoute: ActiveWorkspaceRoute? = nil
    public var isMindMapVisible: Bool? = nil
    public var activeDocumentID: String? = nil
    public var activeReviewDeckID: String? = nil
    /// Independently observed production PDFKit state, not requested preference state.
    public var nativePDFViews: [HeadlessPDFViewState]? = nil
    public var nativeEPUBView: HeadlessEPUBViewState? = nil
}
