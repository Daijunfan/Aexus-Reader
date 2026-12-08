import SwiftUI
import AppKit
import AexusCore
import ReviewEngine
import ReaderEngine
import MindMapEngine

/// Inventory describes implemented capture routes, not a claim that a render has passed.
/// The per-image report remains the source of actual geometry and validation results.
public struct HeadlessSnapshotSceneMetadata: Codable, Equatable, Sendable {
    public let scene: String
    public let category: String
    public let kind: String
    public let availability: String
    public let productionSource: String
    /// Concrete live presentation sites. Native menu families can have several callers.
    public let presentationSites: [String]
    /// Required fixture context; actual report paneArrangement and deltas are measured independently.
    public let expectedPaneArrangement: String?
    public let themes: [String]
    public let limitations: [String]
}

public enum HeadlessSnapshotCatalog {
    public static var entries: [HeadlessSnapshotSceneMetadata] {
        HeadlessSnapshotScene.allCases.map(metadata(for:)) + unsupportedNativeSurfaces
    }

    public static func metadata(for scene: HeadlessSnapshotScene) -> HeadlessSnapshotSceneMetadata {
        let source = sources[scene.rawValue] ?? "AexusRootWindowView"
        let isSurface = scene.isProductionSurfaceScene
        let overlayScenes: Set<HeadlessSnapshotScene> = [
            .documentReaderExcerptBar,
            .studyExcerptBar, .studyExcerptPalette, .studyPenBox, .studyPenBoxLeft, .cardEditor,
            .omniSearch, .shortcutHUD, .appearancePanel
        ]
        return HeadlessSnapshotSceneMetadata(
            scene: scene.rawValue,
            category: scene.isLibraryScene ? "library"
                : scene.isDocumentReaderScene ? "reader"
                : scene.isReviewDeckScene ? "review" : "workspace",
            kind: isSurface ? "production-panel" : (overlayScenes.contains(scene) ? "production-overlay" : "window"),
            availability: "renderable",
            productionSource: source,
            presentationSites: [source],
            expectedPaneArrangement: scene.expectedPaneArrangement,
            themes: ThemePreset.allCases.map(\.rawValue),
            limitations: isSurface ? [
                "The real production content is hosted offscreen using AexusCore anchored popover bubbles or modal sheet scrims.",
                "Native sheet animation and system NSPopover window chrome are approximated with AexusCore primitives.",
                "snapshotSurface bounds are measured from the rendered AppKit view, not predicted."
            ] : []
        )
    }

    private static let sources: [String: String] = [
        "document-reader": "DocumentReaderWorkspaceView",
        "library-backup": "LibraryBackupWorkspaceView in MainLibraryShellView",
        "library-versions": "NotebookVersionBrowserView in MainLibraryShellView",
        "library-trash": "MainLibraryShellView.trash",
        "study-split-livecode": "StudyMindMapWorkspace Live Code in StudyWorkspaceRootView",
        "mindmap-livecode": "StudyMindMapWorkspace Live Code in mindMapOnly StudyWorkspaceRootView",
        "document-reader-epub": "NativeEPUBRendererView in DocumentReaderWorkspaceView",
        "document-reader-epub-paged": "NativeEPUBRendererView measured single-page layout",
        "document-reader-epub-two-page": "NativeEPUBRendererView measured two-page layout",
        "document-reader-epub-appearance": "ThemeAppearancePopoverView with actual EPUB typography",
        "document-reader-epub-immersive": "NativeEPUBRendererView with production immersive controls",
        "document-reader-epub-immersive-writing": "NativeEPUBRendererView with production immersive writing controls and pen box",
        "document-reader-epub-immersive-recall": "NativeEPUBRendererView with production immersive recall controls",
        "document-reader-progress-preview": "ReaderProgressRailView driven by a native mouseMoved event",
        "document-reader-epub-progress-preview": "EPUB ReaderProgressRailView driven by a native mouseMoved event",
        "document-reader-library": "DocumentReaderWorkspaceView.document library sidebar",
        "document-reader-tabs-hidden": "DocumentReaderWorkspaceView.readerShowsDocumentTabs",
        "document-reader-dimmed": "ReaderCoreSplitView.readerBrightness",
        "study-navigator": "StudyNavigationControlsView in study workspace",
        "review-source-card": "ReviewStudioSourceCardContext in ReviewDeckWorkspaceView",
        "export-page-selection-thumbnails": "ExportCoordinator.pageSelectionSnapshot / ExportPageSelectionView",
        "document-reader-horizontal": "DocumentReaderWorkspaceView with native horizontal pagination",
        "document-reader-two-page": "DocumentReaderWorkspaceView with native two-page pagination",
        "document-reader-annotations": "ReaderSideDrawerView handwritten annotations in DocumentReaderWorkspaceView",
        "document-reader-immersive": "DocumentReaderWorkspaceView immersive production state",
        "document-reader-immersive-writing": "DocumentReaderWorkspaceView immersive production writing state",
        "document-reader-immersive-recall": "DocumentReaderWorkspaceView immersive production recall state",
        "document-reader-research": "ResearchReferenceDrawerView in DocumentReaderWorkspaceView",
        "study-annotations": "ReaderSideDrawerView handwritten annotations in StudyWorkspaceRootView",
        "document-reader-drawer": "ReaderSideDrawerView.tocTabContent(for:) in DocumentReaderWorkspaceView",
        "document-reader-thumbnails": "ReaderSideDrawerView.thumbnailsTabContent(for:) in DocumentReaderWorkspaceView",
        "document-reader-bookmarks": "ReaderSideDrawerView.bookmarksTabContent(for:) in DocumentReaderWorkspaceView",
        "document-reader-excerpts": "ReaderSideDrawerView.excerptsTabContent(for:) in DocumentReaderWorkspaceView",
        "document-reader-appearance": "ThemeAppearancePopoverView via DocumentReaderSnapshotFactory.make(sceneID:store:)",
        "document-reader-attach-study-set": "DocumentReaderAttachStudySetSheet (existing destination) via DocumentReaderSnapshotFactory.make(sceneID:store:)",
        "document-reader-attach-new-study-set": "DocumentReaderAttachStudySetSheet (new destination) via DocumentReaderSnapshotFactory.make(sceneID:store:)",
        "document-reader-open-document": "DocumentReaderWorkspaceView.documentPicker via DocumentReaderSnapshotFactory.make(sceneID:store:)",
        "document-reader-virtual-pdf-editor": "VirtualPDFEditorView via DocumentReaderSnapshotFactory.make(sceneID:store:)",
        "document-reader-excerpt-bar": "FloatingExcerptActionBar in ReaderPDFAnnotationSlotOverlayView / DocumentReaderWorkspaceView",
        "review-deck": "ReviewDeckWorkspaceView",
        "review-card": "ReviewDeckWorkspaceView",
        "review-front": "ReviewDeckWorkspaceView",
        "review-back": "ReviewDeckWorkspaceView",
        "review-stats": "ReviewDeckWorkspaceView",
        "library-review-session": "ReviewDeckWorkspaceView",
        "library-review-returned": "MainLibraryShellView",
        "library-create-folder": "LibraryCreateFolderSheet",
        "library-create-category": "LibraryCreateCategorySheet.root",
        "library-create-subcategory": "LibraryCreateCategorySheet.parentCategory",
        "library-new-study-set": "LibraryNewStudySetSheet",
        "library-document-info": "LibraryQuickInfoSheet.document",
        "library-study-set-info": "LibraryQuickInfoSheet.studySet",
        "library-filter": "LibraryFilterPopoverView",
        "library-rename-folder": "LibraryRenameSheet.folder",
        "library-edit-tags": "LibraryTagEditorSheet.document",
        "library-attach-documents": "LibraryAttachDocumentsSheet",
        "library-move-folder": "LibraryMoveToFolderSheet.folder",
        "review-settings": "ReviewStudioView.snapshotSurface.settings",
        "review-statistics-panel": "ReviewStudioView.snapshotSurface.statistics",
        "review-generate-deck": "ReviewStudioView.snapshotSurface.generateDeck",
        "review-new-card": "ReviewStudioView.snapshotSurface.newCard",
        "review-rename-deck": "ReviewStudioView.snapshotSurface.renameDeck",
        "review-edit-card": "ReviewStudioView.snapshotSurface.editCard",
        "export-configuration-panel": "AexusExportSheetView",
        "reader-pen-expanded-panel": "AnnotationToolbarCapsule.readerBrushAndSwatchPopover",
        "reader-pen-collapsed-panel": "AnnotationToolbarCapsule.miniCollapsedPenBoxCapsule",
        "reader-pen-toolbar": "AnnotationToolbarCapsule.horizontalPenBox",
        "reader-pen-tools-panel": "AnnotationToolbarCapsule.verticalPenOptionsPopover.tools",
        "reader-reading-options": "AnnotationToolbarCapsule.readerExcerptAndOCRPopover",
        "mindmap-node-editor": "CanvasNodeQuickEditOverlay",
        "mindmap-cross-link-editor": "CanvasCrossLinkEditOverlay",
        "mindmap-frame-editor": "CanvasFrameEditOverlay",
        "appearance-panel": "ThemeAppearancePopoverView",
        "appearance-expanded-panel": "ThemeAppearancePopoverView.initiallyExpanded",
        "workspace-split-layout-panel": "WorkspaceSplitLayoutPopoverView",
        "study-quick-manage-panel": "StudySetQuickManagePopover",
        "study-attach-documents-panel": "AttachStudyDocumentPopover",
        "page-jump-panel": "WorkspacePageJumpPopover",
        "study-excerpt-palette": "FloatingExcerptActionBar.initiallyExpandedPalette",
        "mindmap-filter-panel": "MindMapFilterPopoverContent",
        "outline-filter-panel": "OutlineFilterPopoverContent",
        "library-settings": "LibrarySettingsPopoverView",
        "mindmap-style-panel": "MindMapFilterAndBreadcrumbBar.morePopoverContent.layoutChoiceRows",
        "outline-sort-panel": "OutlineSortPopoverContent",
        "review-deck-selector-panel": "ReviewStudioView.reviewDeckSelectorPopover",
        "export-deck-picker-panel": "AexusExportSheetView.ankiDeckPickerPopover",
        "study-excerpt-bar": "FloatingExcerptActionBar",
        "card-editor": "RichCardEditorView",
        "library-rename-document": "LibraryRenameSheet.document",
        "library-rename-study-set": "LibraryRenameSheet.studySet",
        "library-edit-study-set-tags": "LibraryTagEditorSheet.studySet",
        "library-edit-document-tags-batch": "LibraryTagEditorSheet.batchDocuments",
        "library-edit-study-set-tags-batch": "LibraryTagEditorSheet.batchStudySets",
        "library-move-documents": "LibraryMoveToFolderSheet.documents",
        "library-move-study-sets": "LibraryMoveToFolderSheet.studySets",
        "library-new-subfolder": "LibraryCreateFolderSheet.parentFolder",
        "library-filter-study-sets": "LibraryFilterPopoverView.studySets",
        "document-list-panel": "DocumentTabStripView.documentListPopover",
        "library-create-actions-panel": "LibraryCreationActionsPopover",
        "library-review-options-panel": "LibraryReviewOptionsPopover",
        "reader-pen-options-overview-panel": "AnnotationToolbarCapsule.verticalPenOptionsPopover.overview",
        "reader-pen-options-brush-panel": "AnnotationToolbarCapsule.verticalPenOptionsPopover.brush",
        "reader-pen-options-rules-panel": "AnnotationToolbarCapsule.verticalPenOptionsPopover.rules",
        "reader-pen-options-dock-panel": "AnnotationToolbarCapsule.verticalPenOptionsPopover.dock",
        "reader-dock-panel": "AnnotationToolbarCapsule.dockOptionsPopover",
        "reader-more-tools-panel": "AnnotationToolbarCapsule.moreToolsPopover",
        "reader-pen-width-panel": "AnnotationToolbarCapsule.strokeWidthPopover.pen",
        "reader-highlighter-width-panel": "AnnotationToolbarCapsule.strokeWidthPopover.highlighter",
        "reader-excerpt-overflow-panel": "FloatingExcerptActionBar.overflowActionsPopover",
        "reader-page-jump-panel": "ReaderCoreSplitView.pageJumpPopoverContent.primary",
        "reader-secondary-page-jump-panel": "ReaderCoreSplitView.pageJumpPopoverContent.secondary",
        "mindmap-options-panel": "MindMapFilterAndBreadcrumbBar.morePopoverContent",
        "mindmap-hierarchy-panel": "ReaderMindMapHierarchyButton.hierarchyPopover",
        "mindmap-hierarchy-row-options-panel": "ReaderHierarchyMenuRow.rowOptionsPopover",
        "outline-expand-level-panel": "OutlineStudioView.outlineExpandLevelPopoverContent",
        "outline-more-panel": "OutlineStudioView.outlineMorePopoverContent",
        "outline-batch-color-panel": "OutlineStudioView.outlineBatchColorPopoverContent",
        "card-review-actions-panel": "RichCardEditorView.cardReviewActionsPopover",
        "card-color-panel": "RichCardEditorView.cardColorPopover",
        "card-comment-actions-panel": "RichCardEditorView.cardCommentActionsPopover",
        "card-image-panel": "RichCardEditorView.cardImagePopover",
        "card-formula-panel": "RichCardEditorView.cardFormulaPopover",
        "card-hierarchy-panel": "RichCardEditorView.cardHierarchyPopover",
        "card-more-panel": "RichCardEditorView.cardMorePopover",
        "omni-search": "GlobalOmniSearchOverlayView"
    ]

    /// Native presentations remain explicitly unsupported; each family lists its live callers.
    public static var unsupportedNativeSurfaces: [HeadlessSnapshotSceneMetadata] {
        HeadlessSnapshotNativeCatalog.entries
    }
}

extension HeadlessSnapshotScene {
    public var isProductionSurfaceScene: Bool {
        switch self {
        case .reviewFilters, .libraryNotebookCreation, .exportPageSelection, .documentReaderAppearance, .documentReaderEPUBAppearance, .documentReaderAttachStudySet,
             .documentReaderAttachNewStudySet, .documentReaderOpenDocument, .documentReaderVirtualPDFEditor,
             .libraryCreateFolder, .libraryCreateCategory, .libraryCreateSubcategory, .libraryNewStudySet, .libraryDocumentInfo,
             .libraryStudySetInfo, .libraryFilter, .libraryRenameFolder,
             .libraryEditTags, .libraryAttachDocuments, .libraryMoveFolder,
             .reviewSettings, .reviewStatisticsPanel,
             .reviewGenerateDeck, .reviewNewCard, .reviewRenameDeck, .reviewEditCard,
             .exportConfiguration, .readerPenExpandedPanel, .readerPenCollapsedPanel,
             .readerPenToolbar, .readerPenToolsPanel, .readerReadingOptions, .mindmapNodeEditor,
             .readerPenOptionsOverviewPanel, .readerPenOptionsBrushPanel, .readerPenOptionsRulesPanel, .readerPenOptionsDockPanel, .readerDockPanel, .readerMoreToolsPanel, .readerPenWidthPanel, .readerHighlighterWidthPanel, .readerExcerptOverflowPanel, .readerPageJumpPanel, .readerSecondaryPageJumpPanel,
             .mindmapCrossLinkEditor, .mindmapFrameEditor, .appearanceExpandedPanel,
             .mindmapOptionsPanel, .mindmapHierarchyPanel, .mindmapHierarchyRowOptionsPanel, .outlineExpandLevelPanel, .outlineMorePanel, .outlineBatchColorPanel, .cardReviewActionsPanel, .cardColorPanel, .cardCommentActionsPanel, .cardImagePanel, .cardFormulaPanel, .cardHierarchyPanel, .cardMorePanel,
             .workspaceSplitLayoutPanel, .studyQuickManagePanel,
             .studyAttachDocumentsPanel, .pageJumpPanel, .mindmapFilterPanel, .outlineFilterPanel,
             .librarySettings, .libraryCreateActionsPanel, .libraryReviewOptionsPanel, .mindmapStylePanel, .outlineSortPanel, .reviewDeckSelectorPanel, .exportDeckPickerPanel,
             .libraryRenameDocument, .libraryRenameStudySet, .libraryEditStudySetTags, .libraryEditDocumentTagsBatch, .libraryEditStudySetTagsBatch, .libraryMoveDocuments, .libraryMoveStudySets, .libraryNewSubfolder, .libraryFilterStudySets, .documentListPanel:
            return true
        default:
            return false
        }
    }
}

enum HeadlessSnapshotSurfacePresentation: Equatable {
    case modalSheet
    case anchoredPopover(
        anchor: CGRect,
        containerBounds: CGRect,
        preferredEdge: AexusPopoverEdge,
        fallbackOrder: [AexusPopoverEdge]?
    )
    case selfAnchoredCanvasOverlay(paneBounds: CGRect)
}

/// Uses each production component unchanged. It never opens a sheet, menu or popover.
@MainActor
enum HeadlessSnapshotSurfaces {
    static func content(
        scene: HeadlessSnapshotScene,
        store: AexusWorkspaceStore,
        size: CGSize,
        resolvedAnchorRect: CGRect? = nil,
        resolvedPaneSize: CGSize? = nil
    ) throws -> AnyView {
        func missing(_ entity: String) -> NSError {
            NSError(domain: "HeadlessUISnapshotEngine", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Scene '\(scene.rawValue)' requires \(entity). Supply a populated database or --demo."
            ])
        }
        switch scene {
        case .documentReaderAppearance, .documentReaderAttachStudySet,
             .documentReaderAttachNewStudySet, .documentReaderOpenDocument, .documentReaderVirtualPDFEditor:
            guard let view = DocumentReaderSnapshotFactory.make(sceneID: scene.rawValue, store: store) else {
                throw missing("an active standalone document route, its untrashed document and the requested production reader content")
            }
            return view
        case .libraryCreateFolder, .libraryCreateCategory, .libraryCreateSubcategory, .libraryNewStudySet, .libraryDocumentInfo,
             .libraryStudySetInfo, .libraryFilter, .libraryRenameFolder,
             .libraryEditTags, .libraryAttachDocuments, .libraryMoveFolder,
             .libraryRenameDocument, .libraryRenameStudySet, .libraryEditStudySetTags, .libraryEditDocumentTagsBatch, .libraryEditStudySetTagsBatch, .libraryMoveDocuments, .libraryMoveStudySets, .libraryNewSubfolder, .libraryFilterStudySets:
            guard let view = LibrarySheetSnapshotFactory.make(sceneID: scene.rawValue, store: store) else {
                throw missing("the requested library record and its prepared metadata")
            }
            return view
        case .libraryNotebookCreation:
            return AnyView(LibraryBlankNotebookSheet(store: store, folderID: nil, onCreated: { _ in }))
        case .librarySettings:
            return LibrarySidebarSnapshotFactory.settingsPopover(store: store)
        case .libraryCreateActionsPanel:
            return LibraryToolbarPopoverSnapshotFactory.makeCreationView(store: store)
        case .libraryReviewOptionsPanel:
            return LibraryToolbarPopoverSnapshotFactory.makeReviewOptionsView(
                store: store, candidates: store.studySets.filter { !$0.isTrashed }
            )
        case .reviewDeckSelectorPanel:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .deckSelector, deckID: store.activeReviewDeckID))
        case .exportDeckPickerPanel:
            guard let view = AexusExportSheetView.deckPickerSnapshot(
                store: store, targetStudySetID: store.activeReviewDeckID
            ) else {
                throw missing("an active review deck whose cards span at least two deck names")
            }
            return AnyView(view)
        case .reviewSettings:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .settings, deckID: store.activeReviewDeckID))
        case .reviewStatisticsPanel:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .statistics, deckID: store.activeReviewDeckID))
        case .reviewGenerateDeck:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .generateDeck, deckID: store.activeReviewDeckID))
        case .reviewNewCard:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .newCard, deckID: store.activeReviewDeckID))
        case .reviewRenameDeck:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .renameDeck, deckID: store.activeReviewDeckID))
        case .reviewEditCard:
            guard let deckID = store.activeReviewDeckID,
                  let card = store.database.listFlashcards(studySetID: deckID).first else {
                throw missing("a real flashcard in the active review deck")
            }
            // Use the production queue contract, including future-due cards. Reading
            // currentCard on an unmounted temporary View would bypass its real State.
            let command = String(decoding: try JSONEncoder().encode([
                "tab": "cram", "deckName": "", "cardID": card.id
            ]), as: UTF8.self)
            store.database.setSetting(command, forKey: "review.ui.command")
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .editCard, deckID: store.activeReviewDeckID))
        case .reviewFilters:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .filters, deckID: store.activeReviewDeckID))
        case .exportConfiguration:
            return AnyView(ReviewStudioView(store: store, snapshotSurface: .exportConfiguration, deckID: store.activeReviewDeckID))
        case .exportPageSelection:
            guard let document = store.activeDocument else { throw missing("an active PDF document") }
            return ExportCoordinator.pageSelectionSnapshot(
                document: document, palette: AexusTokens.palette(for: store.theme)
            )
        case .readerPenExpandedPanel, .readerPenCollapsedPanel, .readerPenToolbar, .readerReadingOptions:
            let surface: ReaderPenBoxSnapshotSurface = scene == .readerPenToolbar ? .expanded
                : scene == .readerPenCollapsedPanel ? .collapsed
                : scene == .readerPenExpandedPanel ? .palette : .readingOptions
            return AnyView(AnnotationToolbarCapsule.snapshotView(
                surface, store: store, session: ReaderAnnotationSessionController.shared, containerSize: size
            ))
        case .readerPenToolsPanel,
             .readerPenOptionsOverviewPanel, .readerPenOptionsBrushPanel, .readerPenOptionsRulesPanel, .readerPenOptionsDockPanel, .readerDockPanel, .readerMoreToolsPanel, .readerPenWidthPanel, .readerHighlighterWidthPanel, .readerExcerptOverflowPanel, .readerPageJumpPanel, .readerSecondaryPageJumpPanel:
            guard let view = ReaderPopoverSnapshotFactory.makeView(id: scene.rawValue, store: store) else {
                throw missing("the requested real reader content and its document, excerpt or secondary-document context")
            }
            return view
        case .appearanceExpandedPanel, .workspaceSplitLayoutPanel, .studyQuickManagePanel,
             .studyAttachDocumentsPanel, .pageJumpPanel, .documentListPanel:
            guard let view = WorkspacePopoverSnapshotFactory.makeView(id: scene.rawValue, store: store) else {
                throw missing("an active study set or document")
            }
            return view
        case .mindmapFilterPanel, .outlineFilterPanel, .mindmapStylePanel, .outlineSortPanel,
             .mindmapOptionsPanel, .mindmapHierarchyPanel, .mindmapHierarchyRowOptionsPanel, .outlineExpandLevelPanel, .outlineMorePanel, .outlineBatchColorPanel, .cardReviewActionsPanel, .cardColorPanel, .cardCommentActionsPanel, .cardImagePanel, .cardFormulaPanel, .cardHierarchyPanel, .cardMorePanel:
            guard let view = OutlinePopoverSnapshotFactory.makeView(id: scene.rawValue, store: store) else {
                throw missing("the requested real mind-map, outline or card content and its required nodes/comments")
            }
            return view
        case .mindmapNodeEditor:
            guard let node = store.nodes.first(where: { $0.parentID != nil }) ?? store.nodes.first,
                  let view = MindMapCanvasSnapshotSurfaces.nodeEditor(
                      store: store,
                      nodeID: node.id,
                      viewportSize: resolvedPaneSize ?? size,
                      anchorRect: resolvedAnchorRect
                  ) else {
                throw missing("a mind map node")
            }
            let hostSize = resolvedPaneSize ?? size
            return AnyView(view.frame(width: hostSize.width, height: hostSize.height))
        case .mindmapCrossLinkEditor:
            guard let link = store.crossLinks.first,
                  let view = MindMapCanvasSnapshotSurfaces.crossLinkEditor(
                      store: store,
                      linkID: link.id,
                      viewportSize: resolvedPaneSize ?? size,
                      anchorRect: resolvedAnchorRect
                  ) else {
                throw missing("a cross-node link")
            }
            let hostSize = resolvedPaneSize ?? size
            return AnyView(view.frame(width: hostSize.width, height: hostSize.height))
        case .mindmapFrameEditor:
            guard let frame = store.frames.first,
                  let view = MindMapCanvasSnapshotSurfaces.frameEditor(store: store, frameID: frame.id) else {
                throw missing("a mind map frame")
            }
            return view
        default:
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "No production surface factory registered for '\(scene.rawValue)'."
            ])
        }
    }

    static func resolvePresentation(
        scene: HeadlessSnapshotScene,
        in rootView: NSView,
        store: AexusWorkspaceStore,
        canvasSize: CGSize
    ) -> (presentation: HeadlessSnapshotSurfacePresentation, canvasLocalAnchor: CGRect?, canvasPaneSize: CGSize?) {
        func topLeftRect(of view: NSView) -> CGRect {
            let r = view.convert(view.bounds, to: rootView)
            let y = rootView.isFlipped ? r.minY : (canvasSize.height - r.maxY)
            return CGRect(x: r.minX, y: y, width: r.width, height: r.height)
        }

        var viewByIdentifier: [String: NSView] = [:]
        var axRectByIdentifier: [String: CGRect] = [:]
        var mindMapCanvasView: MindMapInfiniteCanvasNSView?
        var xmindCanvasView: NSView?
        var penBoxView: NSView?

        func walkAX(_ obj: AnyObject, depth: Int, visited: inout Set<ObjectIdentifier>) {
            guard depth < 32 else { return }
            let oid = ObjectIdentifier(obj)
            guard visited.insert(oid).inserted else { return }
            let id: String?
            let screenFrame: CGRect?
            let children: [Any]?
            if let el = obj as? NSAccessibilityElement {
                let raw = el.accessibilityIdentifier() ?? ""
                id = raw.isEmpty ? nil : raw
                screenFrame = el.accessibilityFrame()
                children = el.accessibilityChildren()
            } else if let v = obj as? NSView {
                let raw = v.accessibilityIdentifier()
                id = raw.isEmpty ? nil : raw
                screenFrame = v.accessibilityFrame()
                children = v.accessibilityChildren()
            } else {
                return
            }
            if let id, axRectByIdentifier[id] == nil,
               let screenFrame, screenFrame.width >= 4, screenFrame.height >= 4,
               let window = rootView.window {
                let rectInWin = window.convertFromScreen(screenFrame)
                let rectInRoot = rootView.convert(rectInWin, from: nil)
                let y = rootView.isFlipped ? rectInRoot.minY : (canvasSize.height - rectInRoot.maxY)
                let candidate = CGRect(x: rectInRoot.minX, y: y, width: rectInRoot.width, height: rectInRoot.height)
                if candidate.minX.isFinite && candidate.minY.isFinite
                    && candidate.maxX > 0 && candidate.minX < canvasSize.width
                    && candidate.maxY > 0 && candidate.minY < canvasSize.height {
                    axRectByIdentifier[id] = candidate
                }
            }
            for child in children ?? [] {
                walkAX(child as AnyObject, depth: depth + 1, visited: &visited)
            }
        }

        func resolvedAnchorRect(for id: String) -> CGRect? {
            if let v = viewByIdentifier[id] {
                return topLeftRect(of: v)
            }
            return axRectByIdentifier[id]
        }

        var visitedAX = Set<ObjectIdentifier>()
        func walk(_ v: NSView) {
            guard !v.isHidden && v.alphaValue > 0.01 else { return }
            if let id = v.identifier?.rawValue, !id.isEmpty, viewByIdentifier[id] == nil {
                viewByIdentifier[id] = v
            }
            let a11yID = v.accessibilityIdentifier()
            if !a11yID.isEmpty, viewByIdentifier[a11yID] == nil {
                viewByIdentifier[a11yID] = v
            }
            walkAX(v, depth: 0, visited: &visitedAX)
            if mindMapCanvasView == nil, let mm = v as? MindMapInfiniteCanvasNSView {
                mindMapCanvasView = mm
            }
            if xmindCanvasView == nil, v.identifier?.rawValue == "mindmap.map.canvas" {
                xmindCanvasView = v
            }
            let className = String(describing: type(of: v))
            if penBoxView == nil, className.contains("ReaderHeadlessHUDMirrorNSView") {
                let r = topLeftRect(of: v)
                if r.width >= 160 && r.height <= 72 {
                    penBoxView = v
                }
            }
            for sub in v.subviews { walk(sub) }
        }
        walk(rootView)

        let fullBounds = CGRect(origin: .zero, size: canvasSize)
        let workspaceBounds = CGRect(
            x: 0,
            y: AexusTokens.topToolbarHeight,
            width: canvasSize.width,
            height: max(120, canvasSize.height - AexusTokens.topToolbarHeight)
        )
        let docPane = viewByIdentifier["study.documentPane"].map(topLeftRect(of:))
            ?? viewByIdentifier["document.workspace"].map(topLeftRect(of:))
            ?? CGRect(x: canvasSize.width * 0.5, y: AexusTokens.topToolbarHeight, width: canvasSize.width * 0.5, height: workspaceBounds.height)
        let synthPane = viewByIdentifier["study.synthesisPane"].map(topLeftRect(of:))
            ?? (mindMapCanvasView.map(topLeftRect(of:)) ?? xmindCanvasView.map(topLeftRect(of:)))
            ?? workspaceBounds
        let cardEditorRect = viewByIdentifier["study.floatingCardEditor"].map(topLeftRect(of:))

        switch scene {
        // MARK: Self-Anchored Canvas Overlays (already render AexusAnchoredPopoverBubble + directional arrow)
        case .mindmapNodeEditor:
            let pane = mindMapCanvasView.map(topLeftRect(of:))
                ?? xmindCanvasView.map(topLeftRect(of:))
                ?? synthPane
            let targetNode = store.nodes.first(where: { $0.parentID != nil }) ?? store.nodes.first
            let localAnchor: CGRect
            if let mm = mindMapCanvasView, let targetNode, let sr = mm.viewportRectForNode(targetNode.id) {
                localAnchor = sr
            } else {
                // Study mind-map layout places the primary child topic ("一、流畅性错觉与主动学习实证") at center-upper canvas.
                localAnchor = CGRect(
                    x: pane.width * 0.5 - 115,
                    y: pane.height * 0.43,
                    width: 300,
                    height: 68
                )
            }
            return (.selfAnchoredCanvasOverlay(paneBounds: pane), localAnchor, pane.size)

        case .mindmapCrossLinkEditor:
            let pane = mindMapCanvasView.map(topLeftRect(of:))
                ?? xmindCanvasView.map(topLeftRect(of:))
                ?? synthPane
            let targetLink = store.crossLinks.first
            let localAnchor: CGRect
            if let mm = mindMapCanvasView, let targetLink, let sr = mm.viewportRectForCrossLink(targetLink.id) {
                localAnchor = sr
            } else {
                // Study mind-map layout places the cross-link midpoint pill on the left arc of the branches.
                localAnchor = CGRect(
                    x: pane.width * 0.5 - 208,
                    y: pane.height * 0.50,
                    width: 76,
                    height: 28
                )
            }
            return (.selfAnchoredCanvasOverlay(paneBounds: pane), localAnchor, pane.size)

        // MARK: Centered Modal Sheets (AexusModalSheetScrim + popover elevation chrome)
        case .libraryCreateFolder, .libraryNewSubfolder, .libraryCreateCategory, .libraryCreateSubcategory,
             .libraryNewStudySet, .libraryNotebookCreation,
             .libraryDocumentInfo, .libraryStudySetInfo,
             .libraryRenameFolder, .libraryRenameDocument, .libraryRenameStudySet,
             .libraryEditTags, .libraryEditStudySetTags, .libraryEditDocumentTagsBatch, .libraryEditStudySetTagsBatch,
             .libraryAttachDocuments, .libraryMoveFolder, .libraryMoveDocuments, .libraryMoveStudySets,
             .documentReaderAttachStudySet, .documentReaderAttachNewStudySet, .documentReaderOpenDocument, .documentReaderVirtualPDFEditor,
             .reviewSettings, .reviewStatisticsPanel, .reviewGenerateDeck, .reviewNewCard, .reviewRenameDeck,
             .reviewEditCard, .reviewFilters,
             .exportConfiguration, .exportPageSelection,
             .mindmapFrameEditor:
            return (.modalSheet, nil, nil)

        // MARK: Library Anchored Popovers
        case .libraryFilter, .libraryFilterStudySets:
            let sidebarW: CGFloat = 280
            let libraryMain = CGRect(x: sidebarW, y: 64, width: max(320, canvasSize.width - sidebarW), height: max(320, canvasSize.height - 64))
            let filterMidX = sidebarW + (canvasSize.width - sidebarW) * 0.5
            let anchor = resolvedAnchorRect(for: "reader.library.filterButton")
                ?? CGRect(x: filterMidX - 32, y: 74, width: 64, height: 30)
            return (.anchoredPopover(anchor: anchor, containerBounds: libraryMain, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .libraryCreateActionsPanel:
            let sidebarW: CGFloat = 280
            let libraryMain = CGRect(x: sidebarW, y: 64, width: max(320, canvasSize.width - sidebarW), height: max(320, canvasSize.height - 64))
            let anchor = resolvedAnchorRect(for: "reader.library.newButton")
                ?? CGRect(x: canvasSize.width - 110, y: 72, width: 84, height: 34)
            return (.anchoredPopover(anchor: anchor, containerBounds: libraryMain, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .libraryReviewOptionsPanel:
            let sidebarW: CGFloat = 280
            let libraryMain = CGRect(x: sidebarW, y: 64, width: max(320, canvasSize.width - sidebarW), height: max(320, canvasSize.height - 64))
            let anchor = resolvedAnchorRect(for: "reader.library.newButton")
                ?? resolvedAnchorRect(for: "reader.library.displayOptions")
                ?? CGRect(x: canvasSize.width - 110, y: 72, width: 84, height: 34)
            return (.anchoredPopover(anchor: anchor, containerBounds: libraryMain, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .librarySettings:
            let anchor = resolvedAnchorRect(for: "reader.sidebar.libraryMenu")
                ?? CGRect(x: 240, y: 34, width: 28, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: fullBounds.insetBy(dx: 8, dy: 8), preferredEdge: .bottom, fallbackOrder: [.trailing, .top, .leading]), nil, nil)

        // MARK: Reader Pen & Toolbar Popovers (Strictly inside Reader pane — NEVER crossing into MindMap!)
        case .readerPenExpandedPanel, .readerPenOptionsBrushPanel, .readerPenToolsPanel,
             .readerPenOptionsOverviewPanel, .readerPenOptionsRulesPanel, .readerPenOptionsDockPanel,
             .readerDockPanel, .readerMoreToolsPanel, .readerPenWidthPanel, .readerHighlighterWidthPanel,
             .readerReadingOptions, .readerPenCollapsedPanel, .readerPenToolbar:
            let penAnchor: CGRect
            if let penBox = penBoxView {
                let r = topLeftRect(of: penBox)
                if r.intersects(docPane) {
                    penAnchor = CGRect(x: r.midX - 36, y: r.minY, width: 72, height: r.height)
                } else {
                    penAnchor = CGRect(x: docPane.midX - 36, y: docPane.minY + 48, width: 72, height: 34)
                }
            } else {
                penAnchor = CGRect(x: docPane.midX - 36, y: docPane.minY + 48, width: 72, height: 34)
            }
            return (.anchoredPopover(anchor: penAnchor, containerBounds: docPane, preferredEdge: .bottom, fallbackOrder: [.top, .leading, .trailing]), nil, nil)

        case .readerExcerptOverflowPanel:
            let anchor = CGRect(x: docPane.midX - 24, y: docPane.minY + 140, width: 48, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: docPane, preferredEdge: .bottom, fallbackOrder: [.top, .leading, .trailing]), nil, nil)

        case .readerPageJumpPanel, .readerSecondaryPageJumpPanel:
            let anchor = CGRect(x: docPane.maxX - 58, y: docPane.maxY - 34, width: 48, height: 24)
            return (.anchoredPopover(anchor: anchor, containerBounds: docPane, preferredEdge: .top, fallbackOrder: [.leading, .bottom, .trailing]), nil, nil)

        case .documentReaderAppearance, .documentReaderEPUBAppearance, .appearanceExpandedPanel:
            let fallbackY: CGFloat = (scene == .appearanceExpandedPanel)
                ? 12
                : (AexusTokens.topToolbarHeight + AexusTokens.docTabBarHeight + 5)
            let fallbackX: CGFloat = (scene == .appearanceExpandedPanel)
                ? (canvasSize.width - 96)
                : (canvasSize.width - 214)
            let anchor = resolvedAnchorRect(for: "document.topbar.appearance")
                ?? resolvedAnchorRect(for: "study.topbar.appearance")
                ?? CGRect(x: fallbackX, y: fallbackY, width: 28, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: fullBounds.insetBy(dx: 8, dy: 8), preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        // MARK: Card Editor Popovers (Anchored cleanly beside the card editor toolbar)
        case .cardCommentActionsPanel:
            let cardRect = cardEditorRect ?? CGRect(x: canvasSize.width - 428, y: 140, width: 412, height: 560)
            let anchor = CGRect(x: cardRect.minX + 20, y: cardRect.midY - 14, width: 120, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: workspaceBounds, preferredEdge: .leading, fallbackOrder: [.bottom, .top, .trailing]), nil, nil)

        case .cardReviewActionsPanel:
            let cardRect = cardEditorRect ?? CGRect(x: canvasSize.width - 428, y: 140, width: 412, height: 560)
            let anchor = CGRect(x: cardRect.minX + 16, y: cardRect.minY + 10, width: 84, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: workspaceBounds, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .cardColorPanel:
            let cardRect = cardEditorRect ?? CGRect(x: canvasSize.width - 428, y: 140, width: 412, height: 560)
            let anchor = CGRect(x: cardRect.maxX - 78, y: cardRect.minY + 10, width: 28, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: workspaceBounds, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .cardImagePanel, .cardFormulaPanel, .cardHierarchyPanel, .cardMorePanel:
            let cardRect = cardEditorRect ?? CGRect(x: canvasSize.width - 428, y: 140, width: 412, height: 560)
            let anchor = CGRect(x: cardRect.midX - 40, y: cardRect.maxY - 40, width: 80, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: workspaceBounds, preferredEdge: .top, fallbackOrder: [.leading, .bottom, .trailing]), nil, nil)

        // MARK: MindMap Subbar Popovers (Anchored cleanly below MindMap subbar — NEVER covering root topic!)
        case .mindmapHierarchyPanel, .mindmapHierarchyRowOptionsPanel:
            let anchor = viewByIdentifier["study.mindMapSubToolbar.mainTab"].map(topLeftRect(of:))
                ?? CGRect(x: synthPane.minX + 14, y: synthPane.minY + 4, width: 52, height: 26)
            return (.anchoredPopover(anchor: anchor, containerBounds: synthPane, preferredEdge: .bottom, fallbackOrder: [.trailing, .top, .leading]), nil, nil)

        case .mindmapFilterPanel:
            let anchor = CGRect(x: synthPane.minX + 168, y: synthPane.minY + 4, width: 56, height: 26)
            return (.anchoredPopover(anchor: anchor, containerBounds: synthPane, preferredEdge: .bottom, fallbackOrder: [.trailing, .top, .leading]), nil, nil)

        case .mindmapStylePanel, .mindmapOptionsPanel:
            let anchor = CGRect(x: synthPane.maxX - 116, y: synthPane.minY + 4, width: 28, height: 26)
            return (.anchoredPopover(anchor: anchor, containerBounds: synthPane, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        // MARK: Outline, Workspace & Review Popovers
        case .outlineFilterPanel, .outlineSortPanel, .outlineExpandLevelPanel, .outlineMorePanel, .outlineBatchColorPanel:
            let anchor = CGRect(x: synthPane.maxX - 96, y: synthPane.minY + 4, width: 48, height: 26)
            return (.anchoredPopover(anchor: anchor, containerBounds: synthPane, preferredEdge: .bottom, fallbackOrder: [.leading, .top, .trailing]), nil, nil)

        case .workspaceSplitLayoutPanel, .studyQuickManagePanel, .studyAttachDocumentsPanel, .pageJumpPanel, .documentListPanel:
            let anchor = CGRect(x: canvasSize.width * 0.5 - 48, y: 12, width: 96, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: fullBounds.insetBy(dx: 8, dy: 8), preferredEdge: .bottom, fallbackOrder: [.leading, .trailing, .top]), nil, nil)

        case .reviewDeckSelectorPanel, .exportDeckPickerPanel:
            let anchor = CGRect(x: canvasSize.width * 0.5 - 64, y: 18, width: 128, height: 28)
            return (.anchoredPopover(anchor: anchor, containerBounds: fullBounds.insetBy(dx: 8, dy: 8), preferredEdge: .bottom, fallbackOrder: [.leading, .trailing, .top]), nil, nil)

        default:
            return (.modalSheet, nil, nil)
        }
    }
}

/// This transparent NSView contributes a real layout measurement to bounds.json.
private final class SnapshotSurfaceGeometryView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct SnapshotSurfaceGeometryProbe: NSViewRepresentable {
    let sceneID: String

    func makeNSView(context: Context) -> NSView {
        let view = SnapshotSurfaceGeometryView()
        view.identifier = NSUserInterfaceItemIdentifier("snapshot.surface." + sceneID)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.identifier = NSUserInterfaceItemIdentifier("snapshot.surface." + sceneID)
    }
}

@MainActor
struct HeadlessSnapshotSurfaceOverlay: View {
    @ObservedObject var store: AexusWorkspaceStore
    let scene: HeadlessSnapshotScene
    let presentation: HeadlessSnapshotSurfacePresentation
    let content: AnyView

    @State private var measuredBodySize: CGSize = CGSize(width: 280, height: 260)

    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        switch presentation {
        case .modalSheet:
            let spec = AexusTokens.Elevation.popover(isDark: palette.isDark)
            ZStack {
                AexusModalSheetScrim(isDark: palette.isDark)
                content
                    .fixedSize()
                    .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.panel, style: .continuous)
                            .strokeBorder(
                                palette.cardBorder.withOpacity(palette.isDark ? 0.72 : 0.65).color,
                                lineWidth: AexusTokens.Stroke.hairline
                            )
                            .allowsHitTesting(false)
                    )
                    .shadow(color: spec.color.color, radius: spec.radius, x: spec.x, y: spec.y)
                    .background(SnapshotSurfaceGeometryProbe(sceneID: scene.rawValue))
            }

        case .anchoredPopover(let anchor, let containerBounds, let preferredEdge, let fallbackOrder):
            let arrowH = AexusTokens.Popover.arrowHeight
            let bodyW = max(120, measuredBodySize.width)
            let bodyH = max(60, measuredBodySize.height)
            let resolved = AexusAnchoredPopoverLayout.resolve(
                anchor: anchor,
                contentSize: CGSize(width: bodyW + arrowH, height: bodyH + arrowH),
                containerBounds: containerBounds,
                preferredEdge: preferredEdge,
                fallbackOrder: fallbackOrder
            )
            let bubbleW = resolved.resolvedEdge.isVertical ? bodyW : bodyW + arrowH
            let bubbleH = resolved.resolvedEdge.isVertical ? bodyH + arrowH : bodyH
            let bubbleOrigin: CGPoint = {
                switch resolved.resolvedEdge {
                case .trailing:
                    return CGPoint(x: resolved.origin.x, y: resolved.center.y - bubbleH * 0.5)
                case .leading:
                    return CGPoint(x: resolved.frame.maxX - bubbleW, y: resolved.center.y - bubbleH * 0.5)
                case .bottom:
                    return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.origin.y)
                case .top:
                    return CGPoint(x: resolved.center.x - bubbleW * 0.5, y: resolved.frame.maxY - bubbleH)
                }
            }()
            let arrowSpan = resolved.resolvedEdge.isVertical ? bubbleW : bubbleH
            let rawArrowOffset = resolved.resolvedEdge.isVertical
                ? (anchor.midX - bubbleOrigin.x)
                : (anchor.midY - bubbleOrigin.y)
            let arrowMargin = min(AexusTokens.Popover.arrowEdgeMargin, arrowSpan * 0.45)
            let arrowOffset = max(arrowMargin, min(max(arrowMargin, arrowSpan - arrowMargin), rawArrowOffset))

            ZStack(alignment: .topLeading) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                AexusAnchoredPopoverBubble(
                    palette: palette,
                    placementEdge: resolved.resolvedEdge,
                    arrowOffset: arrowOffset,
                    cornerRadius: AexusTokens.Radius.panel,
                    showsArrow: true,
                    backgroundFill: palette.floatingBarBackground.color
                ) {
                    content
                        .fixedSize()
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear { updateMeasuredSize(geo.size) }
                                    .onChange(of: geo.size) { _, newSize in updateMeasuredSize(newSize) }
                            }
                        )
                }
                .background(SnapshotSurfaceGeometryProbe(sceneID: scene.rawValue))
                .offset(x: bubbleOrigin.x, y: bubbleOrigin.y)
            }

        case .selfAnchoredCanvasOverlay(let paneBounds):
            ZStack(alignment: .topLeading) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                content
                    .frame(width: paneBounds.width, height: paneBounds.height)
                    .background(SnapshotSurfaceGeometryProbe(sceneID: scene.rawValue))
                    .offset(x: paneBounds.minX, y: paneBounds.minY)
            }
        }
    }

    private func updateMeasuredSize(_ newSize: CGSize) {
        guard newSize.width > 8, newSize.height > 8 else { return }
        if abs(measuredBodySize.width - newSize.width) > 1 || abs(measuredBodySize.height - newSize.height) > 1 {
            measuredBodySize = newSize
        }
    }
}
