import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import AexusCore
import ReaderEngine
import ReviewEngine

@MainActor
private struct LibraryShelfScrollView<Content: View>: View {
    let axes: Axis.Set
    let focusedItemID: String?
    let content: Content

    init(
        _ axes: Axis.Set = .vertical,
        focusedItemID: String?,
        @ViewBuilder content: () -> Content
    ) {
        self.axes = axes
        self.focusedItemID = focusedItemID
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(axes) {
                content
            }
            .defaultScrollAnchor(.topLeading)
            .onChange(of: focusedItemID, initial: true) { _, itemID in
                if let itemID {
                    // The default anchor moves only far enough to reveal the focused row/card.
                    proxy.scrollTo(itemID)
                }
            }
        }
    }
}

extension MainLibraryShellView {
    private var focusedShelfItemID: String? {
        switch libraryShelfFocus {
        case .some(.document(let id)), .some(.studySet(let id)): return id
        case .none: return nil
        }
    }

    // MARK: - Main Shelf Canvas (`Documents` / `StudySets` / `Review` / `Trash`)

    private var shelfBottomClearance: CGFloat {
        (isBatchMode || activeSelectionCount > 0)
            ? AexusTokens.floatingToolCapsuleHeight + AexusTokens.Spacing.section + AexusTokens.Spacing.lg
            : AexusTokens.Spacing.section
    }

    static let readerShelfOuterPadding: CGFloat = 28
    static let readerShelfHorizontalSpacing: CGFloat = 44
    static let readerShelfVerticalSpacing: CGFloat = 28

    static func readerAdaptiveShelfColumnCount(stageWidth: CGFloat) -> Int {
        let usable = max(1, stageWidth - readerShelfOuterPadding * 2)
        return max(1, Int((usable + readerShelfHorizontalSpacing) / (160 + readerShelfHorizontalSpacing)))
    }

    static func readerAdaptiveShelfColumns(stageWidth: CGFloat) -> [GridItem] {
        let usable = max(1, stageWidth - readerShelfOuterPadding * 2)
        let count = readerAdaptiveShelfColumnCount(stageWidth: stageWidth)
        let cardWidth = min(160, usable)
        let spacing = count > 1
            ? min(96, max(readerShelfHorizontalSpacing, floor((usable - CGFloat(count) * cardWidth) / CGFloat(count - 1))))
            : readerShelfHorizontalSpacing
        return Array(
            repeating: GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top),
            count: count
        )
    }

    // Aexus Reader macOS deck library: content previews on near-square paper tiles.
    // Keep this separate from document columns so keyboard navigation can use the same count.
    static let readerReviewShelfPadding: CGFloat = 28
    static let readerReviewShelfSpacing: CGFloat = 44

    static func readerReviewDeckColumnCount(stageWidth: CGFloat) -> Int {
        let usable = max(1, stageWidth - readerReviewShelfPadding * 2)
        return max(1, Int((usable + readerReviewShelfSpacing) / (LibraryCardTokens.reviewDeckCardWidth + readerReviewShelfSpacing)))
    }

    static func readerReviewDeckColumns(stageWidth: CGFloat) -> [GridItem] {
        let usable = max(1, stageWidth - readerReviewShelfPadding * 2)
        let count = readerReviewDeckColumnCount(stageWidth: stageWidth)
        let width = min(LibraryCardTokens.reviewDeckCardWidth, usable)
        return Array(
            repeating: GridItem(.fixed(width), spacing: readerReviewShelfSpacing, alignment: .top),
            count: count
        )
    }

    static func readerStudySetColumnCount(stageWidth: CGFloat) -> Int {
        readerReviewDeckColumnCount(stageWidth: stageWidth)
    }

    static func readerStudySetColumns(stageWidth: CGFloat) -> [GridItem] {
        readerReviewDeckColumns(stageWidth: stageWidth)
    }

    private func shelfSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.secondaryText.color)
            .lineLimit(1)
            .padding(.leading, 4)
    }

    /// Resolves subfolders at the current directory level for both `文档` and `学习集` views.
    /// - Shows all direct children (`parentID == store.selectedFolderID`), including newly created empty folders or folders holding only documents.
    /// - When a search query is active, matches folders by name instead of hiding all folders.
    /// - Never lets document-only filters (`selectedFormatFilter` / `readingStatusFilter`) suppress folders in `学习集` mode.
    private func resolvedShelfSubfolders(respectDocumentFilters: Bool) -> [CategoryFolder] {
        guard !store.showingTrash,
              store.selectedTag == nil,
              smartCollection == .all else {
            return []
        }
        if respectDocumentFilters && (selectedFormatFilter != nil || readingStatusFilter != .all) {
            return []
        }
        let q = store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.folders
            .filter { folder in
                guard folder.parentID == store.selectedFolderID else { return false }
                if q.isEmpty { return true }
                return folder.name.lowercased().contains(q)
            }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    @ViewBuilder
    func mainContentCanvas(stageWidth: CGFloat) -> some View {
        if store.showingTrash {
            trashCombinedContentView(stageWidth: stageWidth)
        } else {
            switch store.workspaceMode {
            case .documents:
                documentsContentView(stageWidth: stageWidth)
            case .studySets:
                studySetsContentView(stageWidth: stageWidth)
            case .review:
                if filteredStudySets.isEmpty && (
                    hasActiveLibraryScope
                        || store.selectedFolderID != nil
                        || !store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    emptyLibraryPlaceholder(
                        icon: "magnifyingglass",
                        primaryActionTitle: "前往学习集",
                        primaryAction: { store.openLibrary(section: .studySets) },
                        secondaryActionTitle: nil,
                        secondaryAction: nil
                    )
                } else {
                    LibraryReviewDashboardView(
                        store: store,
                        filteredStudySets: filteredStudySets,
                        stageWidth: stageWidth,
                        isBatchMode: isBatchMode,
                        focusedStudySetID: focusedShelfItemID,
                        onSelectStudySet: { id, mode in
                            handleStudySetSelection(id, modifier: mode, orderedIDs: filteredStudySets.map(\.id))
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    func documentsContentView(stageWidth: CGFloat) -> some View {
        let docs = filteredDocuments
        let subfolders = resolvedShelfSubfolders(respectDocumentFilters: true)
        let cardCounts = docCardCountMap
        let fMap = folderMap
        let tableWidth = max(AexusTokens.libraryListMinimumWidth, stageWidth - AexusTokens.libraryShelfHorizontalPadding * 2)

        if docs.isEmpty && subfolders.isEmpty {
            let isRootScope = store.selectedFolderID == nil
            emptyLibraryPlaceholder(
                icon: "doc.badge.plus",
                primaryActionTitle: "导入本地文档",
                primaryAction: { LibraryImportExportCoordinator.presentImportPanel(store: store, intoFolderID: store.selectedFolderID) },
                secondaryActionTitle: isRootScope ? ReaderStrings.Library.openSampleGuide : nil,
                secondaryAction: isRootScope ? { store.libraryImportSampleTutorials() } : nil
            )
        } else if store.libraryViewStyle == .grid {
            LibraryShelfScrollView(focusedItemID: focusedShelfItemID) {
                VStack(alignment: .leading, spacing: 24) {
                    if !subfolders.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            shelfSectionHeader("文件夹 · \(subfolders.count)")

                            LazyVGrid(
                                columns: Self.readerAdaptiveShelfColumns(stageWidth: stageWidth),
                                alignment: .leading,
                                spacing: Self.readerShelfVerticalSpacing
                            ) {
                                ForEach(subfolders) { folder in
                                    LibraryFolderGridCard(
                                        store: store,
                                        folder: folder,
                                        itemCount: folderSubtreeItemCount(folder.id),
                                        previewDocuments: folderSubtreePreviewDocuments(folder.id),
                                        lastModified: folderSubtreeLastModified(folder),
                                        itemUnitLabel: "份文档",
                                        onOpenFolder: {
                                            store.selectedFolderID = folder.id
                                            expandedFolderIDs.insert(folder.id)
                                        },
                                        onRenameFolder: { renameTarget = .folder(folder) },
                                        onCreateSubfolder: { newFolderParentTarget = NewFolderParentRequest(parentID: folder.id) }
                                    )
                                }
                            }
                        }
                    }

                    if !docs.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            if !subfolders.isEmpty {
                                shelfSectionHeader("全部 · \(docs.count) 个文档")
                            }

                            LazyVGrid(
                                columns: Self.readerAdaptiveShelfColumns(stageWidth: stageWidth),
                                alignment: .leading,
                                spacing: Self.readerShelfVerticalSpacing
                            ) {
                                ForEach(docs) { doc in
                                    LibraryDocumentGridCard(
                                        store: store,
                                        document: doc,
                                        cardCount: cardCounts[doc.id] ?? 0,
                                        folderName: doc.folderID.flatMap { fMap[$0]?.name },
                                        isBatchMode: isBatchMode,
                                        isSelected: store.selectedDocumentIDs.contains(doc.id),
                                        onSelect: { mode in handleDocSelection(doc.id, modifier: mode, orderedIDs: docs.map(\.id)) },
                                        onOpen: { store.openDocument(doc) },
                                        onCreateStudySetFromDoc: {
                                            preselectedDocIDsForStudySet = [doc.id]
                                            isNewStudySetPresented = true
                                        },
                                        onQuickInfo: { quickInfoTarget = .document(doc) },
                                        onRename: { renameTarget = .document(doc) },
                                        onEditTags: { tagTarget = .document(doc) },
                                        onDirectDelete: { directDeleteTarget = .documents(ids: [doc.id], titles: [doc.title]) }
                                    )
                                    .id(doc.id)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Self.readerShelfOuterPadding)
                .padding(.top, 40)
                .padding(.bottom, shelfBottomClearance)
            }
        } else {
            let showSelectionSlot = isBatchMode || !store.selectedDocumentIDs.isEmpty
            libraryTableScrollView {
                VStack(spacing: 0) {
                    LibraryListTableHeaderBar(
                        isStudySetMode: false,
                        sortField: $sortField,
                        sortAscending: $sortAscending,
                        palette: palette,
                        availableWidth: tableWidth,
                        showSelectionSlot: showSelectionSlot
                    )

                    LazyVStack(spacing: 0) {
                        ForEach(subfolders) { folder in
                            LibraryFolderListRow(
                                store: store,
                                folder: folder,
                                itemCount: folderSubtreeItemCount(folder.id),
                                availableWidth: tableWidth,
                                showSelectionSlot: showSelectionSlot,
                                onOpenFolder: {
                                    store.selectedFolderID = folder.id
                                    expandedFolderIDs.insert(folder.id)
                                },
                                onRenameFolder: { renameTarget = .folder(folder) }
                            )
                        }

                        ForEach(docs) { doc in
                            LibraryDocumentListRow(
                                store: store,
                                document: doc,
                                cardCount: cardCounts[doc.id] ?? 0,
                                folderName: doc.folderID.flatMap { fMap[$0]?.name },
                                isBatchMode: isBatchMode,
                                isSelected: store.selectedDocumentIDs.contains(doc.id),
                                availableWidth: tableWidth,
                                showSelectionSlot: showSelectionSlot,
                                onSelect: { mode in handleDocSelection(doc.id, modifier: mode, orderedIDs: docs.map(\.id)) },
                                onOpen: { store.openDocument(doc) },
                                onCreateStudySet: {
                                    preselectedDocIDsForStudySet = [doc.id]
                                    isNewStudySetPresented = true
                                },
                                onQuickInfo: { quickInfoTarget = .document(doc) },
                                onRename: { renameTarget = .document(doc) },
                                onEditTags: { tagTarget = .document(doc) },
                                onDirectDelete: { directDeleteTarget = .documents(ids: [doc.id], titles: [doc.title]) }
                            )
                            .id(doc.id)
                        }
                    }
                }
                .frame(width: tableWidth)
                .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(theme.paperBorder, lineWidth: AexusTokens.Stroke.hairline)
                )
                .padding(.horizontal, AexusTokens.libraryShelfHorizontalPadding)
                .padding(.top, 18)
                .padding(.bottom, shelfBottomClearance)
            }
        }
    }

    @ViewBuilder
    func studySetsContentView(stageWidth: CGFloat) -> some View {
        let sets = filteredStudySets
        let subfolders = resolvedShelfSubfolders(respectDocumentFilters: false)
        let dMap = documentMap
        let fMap = folderMap
        let statsMap = studySetStatsMap
        let tableWidth = max(AexusTokens.libraryListMinimumWidth, stageWidth - AexusTokens.libraryShelfHorizontalPadding * 2)

        if sets.isEmpty && subfolders.isEmpty {
            emptyLibraryPlaceholder(
                icon: "plus",
                primaryActionTitle: "新建学习集…",
                primaryAction: {
                    preselectedDocIDsForStudySet = []
                    isNewStudySetPresented = true
                },
                secondaryActionTitle: ReaderStrings.Library.importMarginNotes,
                secondaryAction: { LibraryImportExportCoordinator.presentImportPackagePanel(store: store) }
            )
        } else if store.libraryViewStyle == .grid {
            LibraryShelfScrollView(focusedItemID: focusedShelfItemID) {
                VStack(alignment: .leading, spacing: 24) {
                    if !subfolders.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            shelfSectionHeader("文件夹 · \(subfolders.count)")

                            LazyVGrid(
                                columns: Self.readerStudySetColumns(stageWidth: stageWidth),
                                alignment: .leading,
                                spacing: Self.readerShelfVerticalSpacing
                            ) {
                                ForEach(subfolders) { folder in
                                    LibraryFolderGridCard(
                                        store: store,
                                        folder: folder,
                                        itemCount: folderSubtreeItemCount(folder.id),
                                        previewDocuments: folderSubtreePreviewDocuments(folder.id),
                                        lastModified: folderSubtreeLastModified(folder),
                                        itemUnitLabel: "个学习集",
                                        onOpenFolder: {
                                            store.selectedFolderID = folder.id
                                            expandedFolderIDs.insert(folder.id)
                                        },
                                        onRenameFolder: { renameTarget = .folder(folder) },
                                        onCreateSubfolder: { newFolderParentTarget = NewFolderParentRequest(parentID: folder.id) }
                                    )
                                    .frame(width: 160)
                                }
                            }
                        }
                    }

                    if !sets.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            if !subfolders.isEmpty {
                                shelfSectionHeader("全部 · \(sets.count) 个学习集")
                            }

                            LazyVGrid(
                                columns: Self.readerStudySetColumns(stageWidth: stageWidth),
                                alignment: .leading,
                                spacing: Self.readerShelfVerticalSpacing
                            ) {
                                ForEach(sets) { ss in
                                    LibraryStudySetGridCard(
                                        store: store,
                                        studySet: ss,
                                        linkedDocs: ss.documentIDs.compactMap { dMap[$0] },
                                        stats: statsMap[ss.id] ?? LibraryStudySetStats(nodeCount: 0, excerptCount: 0, flashcardCount: 0, dueCount: 0),
                                        previewNodes: resolvedMiniNodes(for: ss.id),
                                        coverPaletteIndex: resolvedCoverPaletteIndex(for: ss.id),
                                        folderName: ss.folderID.flatMap { fMap[$0]?.name },
                                        isBatchMode: isBatchMode,
                                        isSelected: store.selectedStudySetIDs.contains(ss.id),
                                        onSelect: { mode in handleStudySetSelection(ss.id, modifier: mode, orderedIDs: sets.map(\.id)) },
                                        onOpen: { store.openStudySet(ss) },
                                        onStartReview: { store.openReviewDeck(deckID: ss.id) },
                                        onAttachDocuments: { attachDocsTargetStudySet = ss },
                                        onQuickInfo: { quickInfoTarget = .studySet(ss) },
                                        onRename: { renameTarget = .studySet(ss) },
                                        onEditTags: { tagTarget = .studySet(ss) },
                                        onDirectDelete: { directDeleteTarget = .studySets(ids: [ss.id], titles: [ss.title]) }
                                    )
                                    .id(ss.id)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Self.readerShelfOuterPadding)
                .padding(.top, 40)
                .padding(.bottom, shelfBottomClearance)
            }
        } else {
            let showSelectionSlot = isBatchMode || !store.selectedStudySetIDs.isEmpty
            libraryTableScrollView {
                VStack(spacing: 0) {
                    LibraryListTableHeaderBar(
                        isStudySetMode: true,
                        sortField: $sortField,
                        sortAscending: $sortAscending,
                        palette: palette,
                        availableWidth: tableWidth,
                        showSelectionSlot: showSelectionSlot
                    )

                    LazyVStack(spacing: 0) {
                        ForEach(subfolders) { folder in
                            LibraryFolderListRow(
                                store: store,
                                folder: folder,
                                itemCount: folderSubtreeItemCount(folder.id),
                                availableWidth: tableWidth,
                                showSelectionSlot: showSelectionSlot,
                                onOpenFolder: {
                                    store.selectedFolderID = folder.id
                                    expandedFolderIDs.insert(folder.id)
                                },
                                onRenameFolder: { renameTarget = .folder(folder) }
                            )
                        }

                        ForEach(sets) { ss in
                            LibraryStudySetListRow(
                                store: store,
                                studySet: ss,
                                linkedDocs: ss.documentIDs.compactMap { dMap[$0] },
                                stats: statsMap[ss.id] ?? LibraryStudySetStats(nodeCount: 0, excerptCount: 0, flashcardCount: 0, dueCount: 0),
                                coverPaletteIndex: resolvedCoverPaletteIndex(for: ss.id),
                                folderName: ss.folderID.flatMap { fMap[$0]?.name },
                                isBatchMode: isBatchMode,
                                isSelected: store.selectedStudySetIDs.contains(ss.id),
                                availableWidth: tableWidth,
                                showSelectionSlot: showSelectionSlot,
                                onSelect: { mode in handleStudySetSelection(ss.id, modifier: mode, orderedIDs: sets.map(\.id)) },
                                onOpen: { store.openStudySet(ss) },
                                onStartReview: { store.openReviewDeck(deckID: ss.id) },
                                onAttachDocuments: { attachDocsTargetStudySet = ss },
                                onQuickInfo: { quickInfoTarget = .studySet(ss) },
                                onRename: { renameTarget = .studySet(ss) },
                                onEditTags: { tagTarget = .studySet(ss) },
                                onDirectDelete: { directDeleteTarget = .studySets(ids: [ss.id], titles: [ss.title]) }
                            )
                            .id(ss.id)
                        }
                    }
                }
                .frame(width: tableWidth)
                .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous)
                        .strokeBorder(theme.paperBorder, lineWidth: AexusTokens.Stroke.hairline)
                )
                .padding(.horizontal, AexusTokens.libraryShelfHorizontalPadding)
                .padding(.top, 18)
                .padding(.bottom, shelfBottomClearance)
            }
        }
    }

    @ViewBuilder
    func trashCombinedContentView(stageWidth: CGFloat) -> some View {
        let docs = filteredDocuments
        let sets = filteredStudySets
        let dMap = documentMap
        let fMap = folderMap
        let statsMap = studySetStatsMap
        let tableWidth = max(AexusTokens.libraryListMinimumWidth, stageWidth - AexusTokens.libraryShelfHorizontalPadding * 2)

        if docs.isEmpty && sets.isEmpty {
            emptyLibraryPlaceholder(
                icon: "doc.text",
                primaryActionTitle: "返回文档库",
                primaryAction: {
                    store.showingTrash = false
                    store.openLibrary(section: .documents)
                },
                secondaryActionTitle: nil,
                secondaryAction: nil
            )
        } else {
            libraryTableScrollView {
                VStack(alignment: .leading, spacing: AexusTokens.Spacing.xxl) {
                    if !sets.isEmpty {
                        shelfSectionHeader("已删除的学习集 · \(sets.count)")

                        VStack(spacing: 0) {
                            LibraryListTableHeaderBar(
                                isStudySetMode: true,
                                sortField: $sortField,
                                sortAscending: $sortAscending,
                                palette: palette,
                                availableWidth: tableWidth,
                                showSelectionSlot: true,
                                isTrashMode: true
                            )
                            ForEach(sets) { ss in
                                LibraryStudySetListRow(
                                    store: store,
                                    studySet: ss,
                                    linkedDocs: ss.documentIDs.compactMap { dMap[$0] },
                                    stats: statsMap[ss.id] ?? LibraryStudySetStats(nodeCount: 0, excerptCount: 0, flashcardCount: 0, dueCount: 0),
                                    coverPaletteIndex: resolvedCoverPaletteIndex(for: ss.id),
                                    folderName: ss.folderID.flatMap { fMap[$0]?.name },
                                    isBatchMode: true,
                                    isSelected: store.selectedStudySetIDs.contains(ss.id),
                                    availableWidth: tableWidth,
                                    onSelect: { mode in handleStudySetSelection(ss.id, modifier: mode == .replace ? .toggle : mode, orderedIDs: sets.map(\.id)) },
                                    onOpen: {},
                                    onStartReview: {},
                                    onAttachDocuments: {},
                                    onRename: {},
                                    onEditTags: {}
                                )
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous).strokeBorder(theme.paperBorder, lineWidth: AexusTokens.Stroke.hairline))
                    }

                    if !docs.isEmpty {
                        shelfSectionHeader("已删除的文档 · \(docs.count)")

                        VStack(spacing: 0) {
                            LibraryListTableHeaderBar(
                                isStudySetMode: false,
                                sortField: $sortField,
                                sortAscending: $sortAscending,
                                palette: palette,
                                availableWidth: tableWidth,
                                showSelectionSlot: true,
                                isTrashMode: true
                            )
                            ForEach(docs) { doc in
                                LibraryDocumentListRow(
                                    store: store,
                                    document: doc,
                                    cardCount: 0,
                                    folderName: doc.folderID.flatMap { fMap[$0]?.name },
                                    isBatchMode: true,
                                    isSelected: store.selectedDocumentIDs.contains(doc.id),
                                    availableWidth: tableWidth,
                                    onSelect: { mode in handleDocSelection(doc.id, modifier: mode == .replace ? .toggle : mode, orderedIDs: docs.map(\.id)) },
                                    onOpen: {},
                                    onCreateStudySet: {},
                                    onRename: {},
                                    onEditTags: {}
                                )
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: AexusTokens.Radius.control, style: .continuous).strokeBorder(theme.paperBorder, lineWidth: AexusTokens.Stroke.hairline))
                    }
                }
                .frame(width: tableWidth)
                .padding(.horizontal, AexusTokens.libraryShelfHorizontalPadding)
                .padding(.top, 18)
                .padding(.bottom, AexusTokens.floatingToolCapsuleHeight + AexusTokens.Spacing.section + AexusTokens.Spacing.xl)
            }
        }
    }

    func libraryTableScrollView<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        let tableContent = content()
        return GeometryReader { viewport in
            LibraryShelfScrollView([.horizontal, .vertical], focusedItemID: focusedShelfItemID) {
                VStack(alignment: .leading, spacing: 0) {
                    tableContent
                    Spacer(minLength: 0)
                }
                .frame(
                    minWidth: viewport.size.width,
                    minHeight: viewport.size.height,
                    alignment: .topLeading
                )
            }
        }
    }

    @ViewBuilder
    func emptyLibraryPlaceholder(
        icon: String,
        primaryActionTitle: String,
        primaryAction: @escaping () -> Void,
        secondaryActionTitle: String?,
        secondaryAction: (() -> Void)?
    ) -> some View {
        let hasActiveFiltersOrSearch = !store.librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (!store.showingTrash && hasActiveLibraryScope)
        let dropFolderID = store.selectedFolderID
        if !hasActiveFiltersOrSearch && !store.showingTrash && (dropFolderID != nil || store.workspaceMode == .documents) {
            let isSubfolder = dropFolderID != nil
            let isStudySets = store.workspaceMode == .studySets
            let title = isSubfolder
                ? (isStudySets ? "此文件夹暂无学习集" : "此文件夹暂无文档")
                : "暂无文档"
            let subtitle = isSubfolder
                ? (isStudySets
                    ? "可在此新建学习集，或将已有学习集拖入当前文件夹。"
                    : "导入 PDF、EPUB、Markdown 或图片到当前文件夹，\n或直接将文件拖入此处。")
                : "导入 PDF、EPUB、Markdown 或图片开始阅读，\n亦可直接将文件拖入此处。"
            LibraryBalancedEmptyStateView(
                iconKind: isStudySets ? .libraryStudySets : .libraryDocuments,
                title: title,
                subtitle: subtitle,
                palette: palette,
                primaryActionTitle: primaryActionTitle,
                primaryActionIcon: isStudySets ? .libraryAddStudySet : .importDocument,
                secondaryActionTitle: isSubfolder ? nil : secondaryActionTitle,
                shortcutHints: isStudySets
                    ? [("⌘N", "新建学习集"), ("⇧⌘N", "新建文件夹")]
                    : [("⌘O", "导入文档"), ("⌘N", "新建学习集"), ("⌘F", "搜索")],
                onPrimaryAction: primaryAction,
                onSecondaryAction: isSubfolder ? nil : secondaryAction,
                onDropFileURLs: { urls in
                    LibraryImportExportCoordinator.handleIncomingURLs(urls, store: store, targetFolderID: dropFolderID)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(AexusTokens.Spacing.section)
        } else {
            let preset: AexusEmptyStatePreset = {
                if hasActiveFiltersOrSearch { return .emptySearchResults }
                if store.showingTrash { return .emptyTrash }
                if store.workspaceMode == .review { return .emptyReviewQueue }
                return store.workspaceMode == .studySets ? .emptyStudySets : .emptyDocuments
            }()
            AexusEmptyStateHeroView(
                preset: preset,
                palette: palette,
                primaryActionTitle: hasActiveFiltersOrSearch ? "清除搜索与筛选" : primaryActionTitle,
                primaryActionIcon: hasActiveFiltersOrSearch ? "xmark.circle" : icon,
                secondaryActionTitle: hasActiveFiltersOrSearch ? nil : secondaryActionTitle,
                onPrimaryAction: hasActiveFiltersOrSearch ? {
                    store.librarySearchQuery = ""
                    store.selectedTag = nil
                    smartCollection = .all
                    selectedFormatFilter = nil
                    readingStatusFilter = .all
                } : primaryAction,
                onSecondaryAction: hasActiveFiltersOrSearch ? nil : secondaryAction,
                onDropFileURLs: store.showingTrash ? nil : { urls in
                    LibraryImportExportCoordinator.handleIncomingURLs(urls, store: store, targetFolderID: dropFolderID)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(AexusTokens.Spacing.section)
        }
    }
}

private struct LibraryBalancedEmptyStateView: View {
    let iconKind: ReaderIconKind
    let title: String
    let subtitle: String
    let palette: AexusThemePalette
    let primaryActionTitle: String
    let primaryActionIcon: ReaderIconKind
    let secondaryActionTitle: String?
    let shortcutHints: [(keys: String, label: String)]
    let onPrimaryAction: () -> Void
    let onSecondaryAction: (() -> Void)?
    let onDropFileURLs: (([URL]) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false

    private var showsFileDropTarget: Bool {
        onDropFileURLs != nil && isDropTargeted
    }

    var body: some View {
        VStack(spacing: AexusTokens.Spacing.lg + 2) {
            ZStack {
                RoundedRectangle(cornerRadius: AexusTokens.Radius.modal, style: .continuous)
                    .fill(showsFileDropTarget ? palette.sidebarSelectionPill.color : palette.cardBackground.color)
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: AexusTokens.Radius.modal, style: .continuous)
                            .strokeBorder(
                                showsFileDropTarget ? palette.accent.withOpacity(0.55).color : palette.cardBorder.color,
                                lineWidth: AexusTokens.Stroke.hairline
                            )
                    )
                    .readerShadow(AexusTokens.Elevation.subtleControl(isDark: palette.isDark))

                ReaderIcon(iconKind, size: 24, lineWidth: 1.5)
                    .foregroundStyle(showsFileDropTarget ? palette.accent.color : palette.secondaryText.color)
            }
            .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: showsFileDropTarget)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(showsFileDropTarget ? "松开以导入文档" : subtitle)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(palette.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 10) {
                Button(action: onPrimaryAction) {
                    HStack(spacing: 6) {
                        ReaderIcon(primaryActionIcon, size: 15, lineWidth: 1.5)
                            .foregroundStyle(palette.accent.color)
                        Text(primaryActionTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(ReaderLibraryDialogButtonStyle(palette: palette, role: .secondary))

                if let secondaryTitle = secondaryActionTitle, let onSecondaryAction {
                    Button(action: onSecondaryAction) {
                        Text(secondaryTitle)
                            .font(.system(size: 12.5, weight: .regular))
                            .lineLimit(1)
                    }
                    .buttonStyle(ReaderLibraryDialogButtonStyle(palette: palette, role: .secondary))
                }
            }
            .padding(.top, 2)

            if !shortcutHints.isEmpty && !showsFileDropTarget {
                HStack(spacing: AexusTokens.Spacing.lg + 2) {
                    ForEach(Array(shortcutHints.enumerated()), id: \.offset) { _, hint in
                        HStack(spacing: AexusTokens.Spacing.xs) {
                            AexusKbdBadgeView(hint.keys, palette: palette, compact: true)
                            Text(hint.label)
                                .font(AexusTokens.Typography.caption)
                                .foregroundStyle(palette.mutedText.color)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let onDropFileURLs else { return false }
            let group = DispatchGroup()
            let lock = NSLock()
            var urls: [URL] = []
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let resolved: URL?
                    if let data = item as? Data {
                        resolved = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolved = url
                    } else if let string = item as? String {
                        resolved = URL(string: string)
                    } else {
                        resolved = nil
                    }
                    if let resolved {
                        lock.lock()
                        urls.append(resolved)
                        lock.unlock()
                    }
                }
            }
            group.notify(queue: .main) {
                if !urls.isEmpty {
                    onDropFileURLs(urls)
                }
            }
            return true
        }
    }
}

// MARK: - Review Deck Library (Aexus Reader macOS paper tiles and real card previews)

struct LibraryReviewDashboardView: View {
    @ObservedObject var store: AexusWorkspaceStore
    let filteredStudySets: [StudySet]
    var stageWidth: CGFloat = 1120
    var isBatchMode: Bool = false
    var focusedStudySetID: String? = nil
    var onSelectStudySet: (String, LibrarySelectionModifier) -> Void

    private var palette: AexusThemePalette { store.palette }

    var body: some View {
        // Reuse the published library snapshot; never query the database for each visible tile.
        let cardsByStudySet = Dictionary(grouping: store.allFlashcards, by: \.studySetID)
        let documentsByID = Dictionary(uniqueKeysWithValues: store.documents.map { ($0.id, $0) })
        let now = Date()

        VStack(spacing: 0) {
            if filteredStudySets.isEmpty {
                AexusEmptyStateHeroView(
                    preset: .emptyReviewQueue,
                    palette: palette,
                    primaryActionTitle: "前往学习集建卡",
                    onPrimaryAction: { store.openLibrary(section: .studySets) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(AexusTokens.Spacing.section)
            } else {
                LibraryShelfScrollView(focusedItemID: focusedStudySetID) {
                    if store.libraryViewStyle == .grid {
                        LazyVGrid(
                            columns: MainLibraryShellView.readerReviewDeckColumns(stageWidth: stageWidth),
                            alignment: .leading,
                            spacing: 24
                        ) {
                            ForEach(filteredStudySets) { studySet in
                                deckView(
                                    for: studySet,
                                    cards: cardsByStudySet[studySet.id] ?? [],
                                    document: studySet.documentIDs.compactMap { documentsByID[$0] }.first,
                                    now: now,
                                    isList: false
                                )
                                .id(studySet.id)
                            }
                        }
                        .padding(.horizontal, MainLibraryShellView.readerReviewShelfPadding)
                        .padding(.top, 40)
                        .padding(.bottom, bottomClearance)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredStudySets) { studySet in
                                deckView(
                                    for: studySet,
                                    cards: cardsByStudySet[studySet.id] ?? [],
                                    document: studySet.documentIDs.compactMap { documentsByID[$0] }.first,
                                    now: now,
                                    isList: true
                                )
                                .id(studySet.id)
                            }
                        }
                        .padding(.horizontal, MainLibraryShellView.readerReviewShelfPadding)
                        .padding(.top, 20)
                        .padding(.bottom, bottomClearance)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(palette.libraryShelfBackground.color)
    }

    private var bottomClearance: CGFloat {
        (isBatchMode || !store.selectedStudySetIDs.isEmpty)
            ? AexusTokens.floatingToolCapsuleHeight + AexusTokens.Spacing.section + AexusTokens.Spacing.lg
            : AexusTokens.Spacing.section
    }

    private func deckView(
        for studySet: StudySet,
        cards: [Flashcard],
        document: AexusDocument?,
        now: Date,
        isList: Bool
    ) -> some View {
        let metrics = ReviewDeckLibraryMetrics(cards: cards, now: now)
        let containsImage = cards.prefix(3).contains { !($0.imagePath ?? "").isEmpty }
        let previewLimit = isList ? 1 : (containsImage ? 2 : 3)
        return ReviewDeckShelfCard(
            store: store,
            studySet: studySet,
            previewCards: Array(cards.prefix(previewLimit)),
            fallbackDocument: document,
            metrics: metrics,
            isList: isList,
            isBatchMode: isBatchMode,
            isSelected: store.selectedStudySetIDs.contains(studySet.id),
            onSelect: { mode in onSelectStudySet(studySet.id, mode) }
        )
    }
}

private struct ReviewDeckLibraryMetrics {
    let total: Int
    let due: Int
    let newCount: Int

    init(cards: [Flashcard], now: Date) {
        total = cards.count
        due = cards.reduce(0) { $0 + ($1.dueAt <= now ? 1 : 0) }
        newCount = cards.reduce(0) { $0 + ($1.state == .new ? 1 : 0) }
    }

    var summary: String {
        "共 \(total) 张卡片，\(due) 张待复习，\(newCount) 张新卡片"
    }
}

private struct ReviewDeckShelfCard: View {
    @ObservedObject var store: AexusWorkspaceStore
    let studySet: StudySet
    let previewCards: [Flashcard]
    let fallbackDocument: AexusDocument?
    let metrics: ReviewDeckLibraryMetrics
    let isList: Bool
    let isBatchMode: Bool
    let isSelected: Bool
    let onSelect: (LibrarySelectionModifier) -> Void
    @State private var isHovered = false

    private var palette: AexusThemePalette { store.palette }
    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: LibraryCardTokens.cardCornerRadius, style: .continuous)
    }

    var body: some View {
        Group {
            if isList {
                listContent
            } else {
                gridContent
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .animation(WorkspaceMotion.microHover, value: isHovered)
        .marginPointingHand()
        .libraryPrimaryAction(
            isBatchMode: isBatchMode,
            isTrashed: studySet.isTrashed,
            onSelect: onSelect,
            onOpen: startReview
        )
        .onDrag {
            NSItemProvider(object: LibraryDragPayload.encodeStudySet(studySet.id) as NSString)
        }
        .contextMenu { deckMenuItems }
        .help("\(studySet.title)\n\(metrics.summary)\n单击进入复习，Command 单击多选，Shift 单击连续选择")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(studySet.title)
        .accessibilityValue(metrics.summary)
        .accessibilityAction(named: Text("开始复习")) { startReview() }
        .accessibilityAction(named: Text("选择卡片组")) { onSelect(.toggle) }
        .accessibilityIdentifier("reader.review.deck.\(studySet.id)")
    }

    private var gridContent: some View {
        let cardFill: Color = palette.preset == .darkBlack
            ? palette.cardElevatedBackground.withOpacity(0.84).color
            : palette.cardBackground.color

        return VStack(spacing: 0) {
            contentPreview
                .frame(height: LibraryCardTokens.reviewDeckCoverHeight)
                .padding(.horizontal, 10)
                .padding(.top, 8)

            Text(studySet.title)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(isSelected && palette.preset != .softGray ? palette.accent.color : palette.primaryText.color)
                .lineLimit(2)
                .truncationMode(.tail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .frame(height: LibraryCardTokens.reviewDeckTitleHeight, alignment: .top)
                .padding(.horizontal, 10)

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                moreMenu
            }
            .frame(height: LibraryCardTokens.reviewDeckFooterHeight)
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity)
        .background(cardFill)
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(
                isSelected ? palette.accent.color : palette.cardBorder.opacity(isHovered ? 0.90 : 0.45),
                lineWidth: isSelected ? AexusTokens.Stroke.selection : AexusTokens.Stroke.hairline
            )
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                if metrics.due > 0 {
                    Text("\(metrics.due)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(palette.onAccentForeground.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .frame(minWidth: 20, minHeight: 18)
                        .background(palette.statusDanger.color, in: Capsule())
                        .help("\(metrics.due) 张待复习卡片")
                }
                if isBatchMode || isSelected {
                    selectionMark
                }
            }
            .padding(6)
        }
        .readerShadow(isHovered || isSelected
            ? AexusTokens.Elevation.card(isDark: palette.isDark)
            : AexusTokens.Elevation.cover(isDark: palette.isDark))
    }

    private var listContent: some View {
        HStack(spacing: 12) {
            if isBatchMode || !store.selectedStudySetIDs.isEmpty {
                selectionMark
            }
            contentPreview
                .frame(width: 62, height: 46)
                .clipped()
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(studySet.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected && palette.preset != .softGray ? palette.accent.color : palette.primaryText.color)
                    .lineLimit(1)
                Text("\(metrics.total) 张卡片 · \(metrics.due) 张待复习")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(palette.secondaryText.color)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: startReview) {
                ReaderIcon(.play, size: 16, lineWidth: 1.5)
                    .foregroundStyle(palette.accent.color)
            }
            .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette))
            .help("开始复习")
            .accessibilityLabel("开始复习 \(studySet.title)")
            .disabled(studySet.isTrashed)

            moreMenu
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            isSelected ? palette.sidebarSelectionPill.color
                : (isHovered ? palette.hoverFill.color : palette.cardBackground.color)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.divider.color)
                .frame(height: AexusTokens.Stroke.hairline)
        }
    }

    private var selectionMark: some View {
        Button {
            onSelect(.toggle)
        } label: {
            ReaderIcon(isSelected ? .selectionCircleOn : .selectionCircleOff, size: 18)
                .foregroundStyle(isSelected ? palette.accent.color : palette.secondaryText.color)
                .background(Circle().fill(palette.cardBackground.color))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSelected ? "取消选择卡片组" : "选择卡片组")
    }

    private var contentPreview: some View {
        ReviewDeckContentPreview(
            cards: previewCards,
            fallbackDocument: fallbackDocument,
            palette: palette,
            mediaDirectoryURL: store.database.mediaDirectoryURL,
            isCompact: isList
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var moreMenu: some View {
        ReaderCustomPopoverButton(
            palette: palette,
            arrowEdge: .bottom,
            minWidth: 210,
            maxWidth: 268,
            controlID: "reader.library.reviewDeck.more.\(studySet.id)",
            controlLabel: "卡片组操作",
            sections: {
                [
                    ReaderPopoverMenuSection(id: "primary", items: [
                        ReaderPopoverMenuItem(id: "deck.review", title: "开始复习", iconKind: .play, isDisabled: studySet.isTrashed) {
                            startReview()
                        },
                        ReaderPopoverMenuItem(id: "deck.sync", title: "从学习集同步卡片到复习", iconKind: .refresh, isDisabled: studySet.isTrashed) {
                            store.libraryGenerateFlashcardsForDeck(studySetID: studySet.id)
                        },
                        ReaderPopoverMenuItem(id: "deck.openStudy", title: "在学习集中打开", iconKind: .libraryStudySets, isDisabled: studySet.isTrashed) {
                            openInStudyWorkspace()
                        }
                    ]),
                    ReaderPopoverMenuSection(id: "export", items: [
                        ReaderPopoverMenuItem(id: "deck.exportAnki", title: "导出 Anki 卡片组 (.apkg)…", iconKind: .exportShare, isDisabled: metrics.total == 0 || studySet.isTrashed) {
                            LibraryImportExportCoordinator.presentExportPanel(format: .anki, studySet: studySet, store: store)
                        },
                        ReaderPopoverMenuItem(id: "deck.reset", title: "重置复习进度", iconKind: .refresh, isDestructive: true, isDisabled: metrics.total == 0 || studySet.isTrashed) {
                            store.libraryResetDeckProgress(studySetID: studySet.id)
                        }
                    ])
                ]
            }
        ) {
            ReaderIcon(.ellipsis, size: 14.5)
                .foregroundStyle(isHovered ? palette.primaryText.color : palette.secondaryText.color)
                .frame(width: 24, height: 22)
        }
        .accessibilityLabel("卡片组操作")
        .help("卡片组操作")
    }

    private func startReview() {
        guard !studySet.isTrashed else { return }
        store.openReviewDeck(deckID: studySet.id)
    }

    private func openInStudyWorkspace() {
        guard !studySet.isTrashed else { return }
        store.openStudySet(studySet)
    }

    @ViewBuilder
    private var deckMenuItems: some View {
        Button(action: startReview) {
            Label { Text("开始复习") } icon: { ReaderIcon(.play) }
        }
        .disabled(studySet.isTrashed)

        Button {
            store.libraryGenerateFlashcardsForDeck(studySetID: studySet.id)
        } label: {
            Label { Text("从学习集同步卡片到复习") } icon: { ReaderIcon(.refresh) }
        }
        .disabled(studySet.isTrashed)

        Button(action: openInStudyWorkspace) {
            Label { Text("在学习集中打开") } icon: { ReaderIcon(.libraryStudySets) }
        }
        .disabled(studySet.isTrashed)

        Divider()

        Button {
            LibraryImportExportCoordinator.presentExportPanel(format: .anki, studySet: studySet, store: store)
        } label: {
            Label { Text("导出 Anki 卡片组 (.apkg)…") } icon: { ReaderIcon(.exportShare) }
        }
        .disabled(metrics.total == 0 || studySet.isTrashed)

        Button(role: .destructive) {
            store.libraryResetDeckProgress(studySetID: studySet.id)
        } label: {
            Label { Text("重置复习进度") } icon: { ReaderIcon(.refresh) }
        }
        .disabled(metrics.total == 0 || studySet.isTrashed)
    }
}

// Aexus Reader review deck 3-card stack preview.
private struct ReviewDeckContentPreview: View {
    let cards: [Flashcard]
    let fallbackDocument: AexusDocument?
    let palette: AexusThemePalette
    let mediaDirectoryURL: URL
    let isCompact: Bool

    var body: some View {
        Group {
            if !cards.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(cards) { card in
                        ReviewDeckExcerptThumbnail(
                            card: card,
                            palette: palette,
                            mediaDirectoryURL: mediaDirectoryURL,
                            isCompact: isCompact
                        )
                    }
                }
                .frame(maxWidth: 138, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if let document = fallbackDocument {
                LibraryDocumentCoverView(
                    document: document,
                    palette: palette,
                    cornerRadius: 2,
                    mediaDirectoryURL: mediaDirectoryURL
                )
                .aspectRatio(72.0 / 98.0, contentMode: .fit)
                .frame(maxWidth: 72, maxHeight: 98)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 7) {
                    ReaderIcon(.libraryReview, size: 26, lineWidth: 1.3)
                    Text("暂无卡片")
                        .font(.system(size: 10))
                }
                .foregroundStyle(palette.mutedText.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .clipped()
    }
}

@MainActor
private struct ReviewDeckExcerptThumbnail: View {
    let card: Flashcard
    let palette: AexusThemePalette
    let mediaDirectoryURL: URL
    let isCompact: Bool
    @State private var thumbnail: NSImage?
    @State private var loadedThumbnailKey: String?

    private var thumbnailKey: String {
        guard let path = card.imagePath, !path.isEmpty else { return "" }
        return "review-deck-image|\(mediaDirectoryURL.path)|\(path)|320"
    }

    private var title: String {
        let value = card.frontTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? card.frontPrompt : value
    }

    private var content: String {
        let value = card.backContent.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? card.frontPrompt : value
    }

    var body: some View {
        let swatch = AexusTokens.swatch(card.colorIndex)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                Text(verbatim: title)
                    .font(.system(size: 6.8, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(height: 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(swatch.headerFill(isDark: palette.isDark).color)

            if let thumbnail, loadedThumbnailKey == thumbnailKey {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: isCompact ? 28 : 38)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
            } else {
                Text(verbatim: content)
                    .font(.system(size: 7))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
            }
        }
        .foregroundStyle(palette.primaryText.color)
        .background(palette.cardBackground.color)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(swatch.borderStroke(isDark: palette.isDark).color, lineWidth: 0.5)
        }
        .task(id: thumbnailKey) {
            await loadThumbnail()
        }
    }

    private func loadThumbnail() async {
        let key = thumbnailKey
        guard !key.isEmpty, let rawPath = card.imagePath else {
            thumbnail = nil
            loadedThumbnailKey = nil
            return
        }
        if let cached = LibraryCoverCache.shared.cachedImage(forKey: key) {
            thumbnail = cached
            loadedThumbnailKey = key
            return
        }
        let mediaURL = mediaDirectoryURL
        let data = await Task.detached(priority: .utility) {
            ReviewDeckImageDecoder.thumbnailData(rawPath: rawPath, mediaDirectoryURL: mediaURL)
        }.value
        guard !Task.isCancelled, key == thumbnailKey,
              let data, let image = NSImage(data: data) else { return }
        LibraryCoverCache.shared.storeImage(image, forKey: key)
        thumbnail = image
        loadedThumbnailKey = key
    }
}

// ImageIO reads and downsamples off the main actor. Only immutable thumbnail bytes cross back.
private enum ReviewDeckImageDecoder {
    nonisolated static func thumbnailData(rawPath: String, mediaDirectoryURL: URL) -> Data? {
        let url: URL
        if let fileURL = URL(string: rawPath), fileURL.isFileURL {
            url = fileURL
        } else if rawPath.hasPrefix("/") {
            url = URL(fileURLWithPath: rawPath)
        } else {
            url = mediaDirectoryURL.appendingPathComponent(rawPath)
        }
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, "public.png" as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
