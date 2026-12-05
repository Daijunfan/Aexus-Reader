import Foundation

/// Native presentation inventory, kept separate from real SwiftUI content factories.
/// The 24 SwiftUI menu families below identify all 29 context-menu call sites found
/// by the V10 static audit. They do not claim native menu images or bounds exist.
enum HeadlessSnapshotNativeCatalog {
    private struct Entry: Sendable {
        let id: String
        let category: String
        let source: String
        let sites: [String]

        init(_ id: String, _ category: String, _ source: String, _ sites: [String]) {
            self.id = id
            self.category = category
            self.source = source
            self.sites = sites
        }
    }

    static var entries: [HeadlessSnapshotSceneMetadata] {
        inventory.map { entry in
            HeadlessSnapshotSceneMetadata(
                scene: entry.id,
                category: entry.category,
                kind: "native-presentation",
                availability: "unsupported",
                productionSource: entry.source,
                presentationSites: entry.sites,
                expectedPaneArrangement: nil,
                themes: [],
                limitations: [
                    "The real native presentation has no registered safe prohibited offscreen capture route.",
                    "These are live call-site families, not captured SwiftUI panel equivalents.",
                    "Not included in --scene all; no fabricated image or bounds is emitted."
                ]
            )
        }
    }

    private static let inventory: [Entry] = [
        Entry("library-context-menu", "library", "MarginEmptyStateHeroView.contextMenu", [
            "Sources/MarginUI/Polish/MarginEmptyStateHeroView.swift:MarginEmptyStateHeroView.body"
        ]),
        Entry("document-context-menu", "library", "LibraryDocumentContextMenu", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentGridCard.body",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentListRow.body"
        ]),
        Entry("folder-context-menu", "library", "Library folder context menus", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryFolderGridCard.folderMenuItems",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryFolderListRow.body",
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.renderFolderBranch"
        ]),
        Entry("study-set-context-menu", "library", "LibraryStudySetContextMenu", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryStudySetGridCard.body",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryStudySetListRow.body"
        ]),
        Entry("library-review-deck-context-menu", "library", "ReviewDeckShelfCard.deckMenuItems", [
            "Sources/MarginUI/Library/LibraryStudySetsAndReviewView.swift:ReviewDeckShelfCard.body"
        ]),
        Entry("library-tag-context-menu", "library", "LibrarySidebarView.tagsCollapsibleSection", [
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.tagsCollapsibleSection"
        ]),
        Entry("library-trash-context-menu", "library", "Library trash context menus", [
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.trashRow",
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.trashActionSubBar"
        ]),
        Entry("document-tab-context-menu", "workspace", "MN4DocumentTabItemView.tabContextMenuItems", [
            "Sources/MarginUI/Workspace/DocumentTabStripView.swift:MN4DocumentTabItemView.body"
        ]),
        Entry("omni-search-result-context-menu", "workspace", "GlobalOmniSearchOverlayView.resultsListView", [
            "Sources/MarginUI/Workspace/GlobalOmniSearchOverlayView.swift:GlobalOmniSearchOverlayView.resultsListView"
        ]),
        Entry("study-set-title-context-menu", "workspace", "StudyTopToolbarView.studySetTitleButton", [
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.studySetTitleButton"
        ]),
        Entry("workspace-pen-toolbox-context-menu", "workspace", "StudyTopToolbarView.penToolboxToggleButton", [
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.penToolboxToggleButton"
        ]),
        Entry("reader-toc-context-menu", "reader", "ReaderSideDrawerView.tocTreeRowView", [
            "Sources/ReaderEngine/Annotations/ReaderSideDrawerView.swift:ReaderSideDrawerView.tocTreeRowView"
        ]),
        Entry("reader-bookmark-context-menu", "reader", "ReaderSideDrawerView.bookmarksTabContent", [
            "Sources/ReaderEngine/Annotations/ReaderSideDrawerView.swift:ReaderSideDrawerView.bookmarksTabContent"
        ]),
        Entry("reader-excerpt-context-menu", "reader", "ReaderSideDrawerView.excerptCardRow", [
            "Sources/ReaderEngine/Annotations/ReaderSideDrawerView.swift:ReaderSideDrawerView.excerptCardRow"
        ]),
        Entry("mindmap-favorite-action-context-menu", "workspace", "MN4FloatingNodeActionCapsule.menuButton", [
            "Sources/MindMapEngine/Canvas/MindMapCanvasView.swift:MN4FloatingNodeActionCapsule.menuButton"
        ]),
        Entry("mindmap-hierarchy-context-menu", "workspace", "MN4MindMapHierarchyButton.contextMenu", [
            "Sources/MindMapEngine/EditorAndOutline/ChildMindMapAndFilterBar.swift:MN4MindMapHierarchyButton.body"
        ]),
        Entry("mindmap-hierarchy-row-context-menu", "workspace", "MN4HierarchyMenuRow.rowActions", [
            "Sources/MindMapEngine/EditorAndOutline/ChildMindMapAndFilterBar.swift:MN4HierarchyMenuRow.body"
        ]),
        Entry("outline-context-menu", "workspace", "OutlineStudioView.outlineContextMenu", [
            "Sources/MindMapEngine/EditorAndOutline/OutlineStudioView.swift:OutlineStudioView.outlineContextMenu"
        ]),
        Entry("card-tag-context-menu", "workspace", "MN4InlineTagToken.contextMenu", [
            "Sources/MindMapEngine/EditorAndOutline/RichCardEditorControls.swift:MN4InlineTagToken.body"
        ]),
        Entry("card-excerpt-context-menu", "workspace", "RichCardEditorView.primaryExcerptStreamBlock", [
            "Sources/MindMapEngine/EditorAndOutline/RichCardEditorView.swift:RichCardEditorView.primaryExcerptStreamBlock"
        ]),
        Entry("card-comment-context-menu", "workspace", "RichCardEditorView.commentStreamBlock", [
            "Sources/MindMapEngine/EditorAndOutline/RichCardEditorView.swift:RichCardEditorView.commentStreamBlock"
        ]),
        Entry("review-browser-card-context-menu", "review", "ReviewStudioView.cardBrowserRow", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioBrowser.swift:ReviewStudioView.cardBrowserRow"
        ]),
        Entry("review-card-context-menu", "review", "ReviewStudioView.flashcardPaperView", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioCardStage.swift:ReviewStudioView.flashcardPaperView"
        ]),
        Entry("review-deck-context-menu", "review", "ReviewStudioView.deckCoverCardView", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioDeckHome.swift:ReviewStudioView.deckCoverCardView"
        ]),
        Entry("mindmap-context-menu", "workspace", "MindMapInfiniteCanvasNSView.menu(for:)", [
            "Sources/MindMapEngine/Canvas/MindMapInfiniteCanvasNSView.swift:MindMapInfiniteCanvasNSView.menu(for:)"
        ]),
        Entry("document-import-panel", "library", "NSOpenPanel", [
            "Sources/MarginUI/Library/LibraryDragDropAndExporter.swift:LibraryImportExportCoordinator.presentImportPanel"
        ]),
        Entry("package-import-panel", "workspace", "NSOpenPanel package import", [
            "Sources/MarginUI/Library/LibraryDragDropAndExporter.swift:LibraryImportExportCoordinator.presentImportPackagePanel",
            "Sources/MarginUI/Workspace/StudyWorkspaceRootView.swift:StudyWorkspaceRootView.runInteractivePackageImport",
            "Sources/ReviewEngine/Exporters/ExportCoordinator.swift:MarginExportSheetView.runImportDialog"
        ]),
        Entry("card-image-file-panel", "workspace", "NSOpenPanel image import and replacement", [
            "Sources/MindMapEngine/EditorAndOutline/RichCardEditorView.swift:RichCardEditorView.importImageCommentBlock",
            "Sources/MindMapEngine/EditorAndOutline/RichCardEditorView.swift:RichCardEditorView.pickImageForExistingBlock"
        ]),
        Entry("export-save-panel", "workspace", "NSSavePanel", [
            "Sources/ReviewEngine/Exporters/ExportCoordinator.swift:MarginExportSheetView.runExportDialog",
            "Sources/MarginUI/Library/LibraryDragDropAndExporter.swift:LibraryImportExportCoordinator.presentExportPanel",
            "Sources/MarginUI/Library/LibraryDragDropAndExporter.swift:LibraryImportExportCoordinator.presentDocumentExportPanel",
            "Sources/MarginUI/Workspace/StudyWorkspaceRootView.swift:StudyWorkspaceRootView.runInteractiveExport"
        ]),
        // Native Menu controls below remain closed in panel snapshots. Their opened
        // presentation is a separate unsupported surface, including nested submenus.
        Entry("document-settings-menu", "workspace", "DocumentTabStripView.documentSettingsMenu", [
            "Sources/MarginUI/Workspace/DocumentTabStripView.swift:DocumentTabStripView.documentSettingsMenu (Menu #1)",
            "Sources/MarginUI/Workspace/DocumentTabStripView.swift:DocumentTabStripView.documentSettingsMenu (Menu #2)",
            "Sources/MarginUI/Workspace/DocumentTabStripView.swift:DocumentTabStripView.documentSettingsMenu (Menu #3)"
        ]),
        Entry("floating-study-pill-menu", "workspace", "MN4CollapsedFloatingStudyPillView.body", [
            "Sources/MarginUI/Workspace/StudyWorkspaceRootView.swift:MN4CollapsedFloatingStudyPillView.body (Menu #1)",
            "Sources/MarginUI/Workspace/StudyWorkspaceRootView.swift:MN4CollapsedFloatingStudyPillView.body (Menu #2)"
        ]),
        Entry("omni-search-filter-menu", "workspace", "OmniSearchFilterMenu.body", [
            "Sources/MarginUI/Workspace/GlobalOmniSearchOverlayView.swift:OmniSearchFilterMenu.body (Menu #1)"
        ]),
        Entry("workspace-reader-tool-menu", "workspace", "StudyTopToolbarView.primaryReaderToolMenu", [
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.primaryReaderToolMenu (Menu #1)"
        ]),
        Entry("workspace-auto-excerpt-menu", "workspace", "StudyTopToolbarView.automaticExcerptSettingsMenu", [
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.automaticExcerptSettingsMenu (Menu #1)"
        ]),
        Entry("workspace-more-menu", "workspace", "StudyTopToolbarView.moreMenuButton", [
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.moreMenuButton (Menu #1)",
            "Sources/MarginUI/Workspace/StudyTopToolbarView.swift:StudyTopToolbarView.moreMenuButton (Menu #2)"
        ]),
        Entry("library-more-menu", "library", "LibraryMoreMenu.body", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryMoreMenu.body (Menu #1)"
        ]),
        Entry("library-document-action-submenus", "library", "LibraryDocumentContextMenu.body", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentContextMenu.body (Menu #1)",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentContextMenu.body (Menu #2)",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentContextMenu.body (Menu #3)",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryDocumentContextMenu.body (Menu #4)"
        ]),
        Entry("library-study-set-action-submenus", "library", "LibraryStudySetContextMenu.body", [
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryStudySetContextMenu.body (Menu #1)",
            "Sources/MarginUI/Library/LibraryCardsAndTableView.swift:LibraryStudySetContextMenu.body (Menu #2)"
        ]),
        Entry("library-sidebar-navigation-menu", "library", "LibrarySidebarView.sidebarTrafficLightTopBar", [
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.sidebarTrafficLightTopBar (Menu #1)",
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.sidebarTrafficLightTopBar (Menu #2)"
        ]),
        Entry("library-folder-section-menu", "library", "LibrarySidebarView.foldersTreeSection", [
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.foldersTreeSection (Menu #1)"
        ]),
        Entry("library-folder-import-menu", "library", "LibrarySidebarView.renderFolderBranch", [
            "Sources/MarginUI/Library/LibrarySidebarView.swift:LibrarySidebarView.renderFolderBranch (Menu #1)"
        ]),
        Entry("library-batch-action-menus", "library", "MainLibraryShellView.bottomBatchActionBar", [
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.bottomBatchActionBar (Menu #1)",
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.bottomBatchActionBar (Menu #2)"
        ]),
        Entry("reader-page-controls-menu", "reader", "ReaderCoreSplitView.mn4CornerPageMicroCapsule", [
            "Sources/ReaderEngine/Core/ReaderCoreSplitView.swift:ReaderCoreSplitView.mn4CornerPageMicroCapsule (Menu #1)"
        ]),
        Entry("reader-tool-capsule-menu", "reader", "ReaderCoreSplitView.builtInFloatingToolCapsule", [
            "Sources/ReaderEngine/Core/ReaderCoreSplitView.swift:ReaderCoreSplitView.builtInFloatingToolCapsule (Menu #1)"
        ]),
        Entry("outline-color-submenu", "workspace", "OutlineStudioView.outlineContextMenu", [
            "Sources/MindMapEngine/EditorAndOutline/OutlineStudioView.swift:OutlineStudioView.outlineContextMenu (Menu #1)"
        ]),
        Entry("review-generate-deck-menus", "review", "ReviewStudioView.generateDeckPopover", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioPopovers.swift:ReviewStudioView.generateDeckPopover (Menu #1)",
            "Sources/ReviewEngine/Scheduler/ReviewStudioPopovers.swift:ReviewStudioView.generateDeckPopover (Menu #2)",
            "Sources/ReviewEngine/Scheduler/ReviewStudioPopovers.swift:ReviewStudioView.generateDeckPopover (Menu #3)"
        ]),
        Entry("review-card-edit-menu", "review", "ReviewStudioView.editCardPopover", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioPopovers.swift:ReviewStudioView.editCardPopover (Menu #1)"
        ]),
        Entry("review-queue-menu", "review", "ReviewStudioView.leftQueueSidebar", [
            "Sources/ReviewEngine/Scheduler/ReviewStudioCardStage.swift:ReviewStudioView.leftQueueSidebar (Menu #1)"
        ]),
        Entry("library-sort-menu", "library", "MainLibraryShellView.libraryDisplayMenu", [
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.libraryDisplayMenu (Menu #1)",
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.libraryDisplayMenu (Menu #2)",
            "Sources/MarginUI/Library/LibraryToolbarAndSubBarsView.swift:MainLibraryShellView.libraryDisplayMenu (Menu #3)"
        ])
    ]
}
