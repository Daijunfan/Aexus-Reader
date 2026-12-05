import SwiftUI
import MarginCore

/// Prepares real library sheet content before offscreen hosting. Required records
/// come from the supplied store; unsupported or unavailable scenes return nil.
@MainActor
enum LibrarySheetSnapshotFactory {
    static let supportedSceneIDs: [String] = [
        "library-filter",
        "library-filter-study-sets",
        "library-new-folder",
        "library-create-category",
        "library-create-subcategory",
        "library-new-subfolder",
        "library-new-studyset",
        "library-rename",
        "library-rename-document",
        "library-rename-study-set",
        "library-tags",
        "library-edit-study-set-tags",
        "library-edit-document-tags-batch",
        "library-edit-study-set-tags-batch",
        "library-attach-documents",
        "library-move-folder",
        "library-move-documents",
        "library-move-study-sets",
        "library-document-info",
        "library-studyset-info"
    ]

    static func make(sceneID: String, store: MarginWorkspaceStore) -> AnyView? {
        switch sceneID {
        case "library-filter", "library-filter-study-sets":
            // The caller prepares an isolated store's mode before mounting this View.
            if sceneID == "library-filter-study-sets", store.workspaceMode != .studySets {
                return nil
            }
            return AnyView(LibraryFilterSnapshotContent(
                store: store,
                availableTags: tagCounts(in: store)
            ))
        case "library-new-folder", "library-create-folder", "library-new-subfolder":
            let parentID = sceneID == "library-new-subfolder" ? store.folders.first?.id : nil
            guard sceneID != "library-new-subfolder" || parentID != nil else { return nil }
            return AnyView(LibraryCreateFolderSheet(store: store, parentID: parentID) { created in
                store.selectedFolderID = created.id
                store.showingTrash = false
            })
        case "library-create-category", "library-create-subcategory":
            let parentName = sceneID == "library-create-subcategory" ? store.libraryCategories.first?.name : nil
            guard sceneID != "library-create-subcategory" || parentName != nil else { return nil }
            return AnyView(LibraryCreateCategorySheet(store: store, parentName: parentName) { _ in })
        case "library-new-studyset", "library-new-study-set":
            return AnyView(LibraryNewStudySetSheet(store: store, initialSelectedDocIDs: []))
        case "library-rename", "library-rename-folder":
            guard let folder = store.folders.first else { return nil }
            return AnyView(LibraryRenameSheet(store: store, target: .folder(folder)))
        case "library-rename-document":
            guard let document = store.documents.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryRenameSheet(store: store, target: .document(document)))
        case "library-rename-study-set":
            guard let studySet = store.studySets.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryRenameSheet(store: store, target: .studySet(studySet)))
        case "library-tags", "library-edit-tags":
            guard let document = store.documents.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryTagEditorSheet(store: store, target: .document(document)))
        case "library-edit-study-set-tags":
            guard let studySet = store.studySets.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryTagEditorSheet(store: store, target: .studySet(studySet)))
        case "library-edit-document-tags-batch":
            guard let ids = firstTwoIDs(store.documents.lazy.filter { !$0.isTrashed }.map(\.id)) else { return nil }
            return AnyView(LibraryTagEditorSheet(store: store, target: .batchDocuments(ids)))
        case "library-edit-study-set-tags-batch":
            guard let ids = firstTwoIDs(store.studySets.lazy.filter { !$0.isTrashed }.map(\.id)) else { return nil }
            return AnyView(LibraryTagEditorSheet(store: store, target: .batchStudySets(ids)))
        case "library-attach-documents":
            guard let studySet = store.studySets.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryAttachDocumentsSheet(store: store, studySet: studySet))
        case "library-move-folder":
            guard let folder = store.folders.first else { return nil }
            return AnyView(LibraryMoveToFolderSheet(store: store, target: .folder(folder)))
        case "library-move-documents":
            guard let ids = firstTwoIDs(store.documents.lazy.filter { !$0.isTrashed }.map(\.id)) else { return nil }
            return AnyView(LibraryMoveToFolderSheet(store: store, target: .documents(ids)))
        case "library-move-study-sets":
            guard let ids = firstTwoIDs(store.studySets.lazy.filter { !$0.isTrashed }.map(\.id)) else { return nil }
            return AnyView(LibraryMoveToFolderSheet(store: store, target: .studySets(ids)))
        case "library-document-info":
            guard let document = store.documents.first(where: { !$0.isTrashed }) else { return nil }
            return AnyView(LibraryQuickInfoSheet(
                store: store,
                target: .document(document),
                studySetStats: [:],
                studySetMiniNodes: [:]
            ))
        case "library-studyset-info", "library-study-set-info":
            guard let studySet = store.studySets.first(where: { !$0.isTrashed }) else { return nil }
            return studySetInfo(studySet, store: store)
        default:
            return nil
        }
    }

    /// Preserve the store's record order while ignoring repeated record IDs.
    private static func firstTwoIDs<IDs: Sequence>(_ candidates: IDs) -> Set<String>? where IDs.Element == String {
        var selected = Set<String>()
        for id in candidates {
            selected.insert(id)
            if selected.count == 2 { return selected }
        }
        return nil
    }

    private static func studySetInfo(_ studySet: StudySet, store: MarginWorkspaceStore) -> AnyView? {
        guard let metadata = LibraryShelfMetadataSnapshot.load(
            studySets: [studySet],
            database: store.database
        ), let counts = metadata.countsByStudySet[studySet.id] else { return nil }

        let cards = store.database.listFlashcards(studySetID: studySet.id)
        let now = Date()
        let stats = LibraryStudySetStats(
            nodeCount: counts.nodes,
            excerptCount: counts.excerpts,
            flashcardCount: cards.count,
            dueCount: cards.lazy.filter { $0.dueAt <= now }.count
        )
        let coverCache = MN4StudySetCoverPaletteCache.shared(for: store.database)
        coverCache.setCachedIndex(metadata.coverPaletteIndices[studySet.id], for: studySet.id)
        return withExtendedLifetime(coverCache) {
            AnyView(LibraryQuickInfoSheet(
                store: store,
                target: .studySet(studySet),
                studySetStats: [studySet.id: stats],
                studySetMiniNodes: metadata.miniNodesByStudySet
            ))
        }
    }

    private static func tagCounts(in store: MarginWorkspaceStore) -> [(tag: String, count: Int)] {
        let itemTags = store.workspaceMode == .documents
            ? store.documents.filter { !$0.isTrashed }.map(\.tags)
            : store.studySets.filter { !$0.isTrashed }.map(\.tags)
        var counts: [String: Int] = [:]
        for tags in itemTags {
            for tag in MarginWorkspaceStore.normalizeTagList(tags) {
                counts[tag, default: 0] += 1
            }
        }
        return counts.map { (tag: $0.key, count: $0.value) }.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.tag.localizedStandardCompare(rhs.tag) == .orderedAscending
        }
    }
}

/// The wrapper owns the same mutable bindings supplied by the live library shell.
@MainActor
private struct LibraryFilterSnapshotContent: View {
    @ObservedObject var store: MarginWorkspaceStore
    let availableTags: [(tag: String, count: Int)]
    @State private var selectedFormat: DocumentFormat? = nil
    @State private var readingStatus: LibraryReadingStatusFilter = .all
    @State private var smartCollection: LibrarySmartCollection = .all

    var body: some View {
        LibraryFilterPopoverView(
            store: store,
            availableTags: availableTags,
            selectedFormat: $selectedFormat,
            readingStatus: $readingStatus,
            smartCollection: $smartCollection
        )
    }
}
