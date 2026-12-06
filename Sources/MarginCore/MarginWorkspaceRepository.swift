import Foundation

/// Value data only: native document and view objects never cross the repository boundary.
public struct MarginStudySetSnapshot: Sendable {
    public let studySet: StudySet
    public let documents: [MarginDocument]
    public let excerpts: [Excerpt]
    public let virtualExcerptGroups: [String: String]
    public let annotations: [PageAnnotation]
    public let pdfExtendedNotes: [PDFExtendedNote]
    public let nodes: [MindMapNode]
    public let frames: [MindMapFrame]
    public let crossLinks: [CrossLink]
    public let flashcards: [Flashcard]

    public init(
        studySet: StudySet,
        documents: [MarginDocument],
        excerpts: [Excerpt],
        annotations: [PageAnnotation],
        nodes: [MindMapNode],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        flashcards: [Flashcard],
        pdfExtendedNotes: [PDFExtendedNote] = [], virtualExcerptGroups: [String: String] = [:]
    ) {
        self.studySet = studySet
        self.documents = documents
        self.excerpts = excerpts
        self.virtualExcerptGroups = virtualExcerptGroups
        self.annotations = annotations
        self.pdfExtendedNotes = pdfExtendedNotes
        self.nodes = nodes
        self.frames = frames
        self.crossLinks = crossLinks
        self.flashcards = flashcards
    }
}

public struct MarginWorkspaceSnapshot: Sendable {
    public let theme: ThemePreset?
    public let reviewAlgorithm: ReviewAlgorithm?
    public let folders: [CategoryFolder]
    public let documents: [MarginDocument]
    public let studySets: [StudySet]
    public let flashcards: [Flashcard]
    public let reviewLogs: [ReviewLog]
    public let activeStudySet: MarginStudySetSnapshot?
    public let preferenceRecords: [MarginPreferenceRecord]

    public init(
        theme: ThemePreset?,
        reviewAlgorithm: ReviewAlgorithm?,
        folders: [CategoryFolder],
        documents: [MarginDocument],
        studySets: [StudySet],
        flashcards: [Flashcard],
        reviewLogs: [ReviewLog],
        activeStudySet: MarginStudySetSnapshot?,
        preferenceRecords: [MarginPreferenceRecord] = []
    ) {
        self.theme = theme
        self.reviewAlgorithm = reviewAlgorithm
        self.folders = folders
        self.documents = documents
        self.studySets = studySets
        self.flashcards = flashcards
        self.reviewLogs = reviewLogs
        self.activeStudySet = activeStudySet
        self.preferenceRecords = preferenceRecords
    }
}

public protocol WorkspaceRepository: Sendable {
    func loadWorkspace(activeStudySetID: String?) async throws -> MarginWorkspaceSnapshot
}

/// Serializes background loads while the database retains ownership of connection locking.
public actor MarginWorkspaceRepository: WorkspaceRepository {
    private let database: MarginDatabase

    public init(database: MarginDatabase) {
        self.database = database
    }

    public func loadWorkspace(activeStudySetID: String?) throws -> MarginWorkspaceSnapshot {
        try Task.checkCancellation()
        let snapshot = try Self.readWorkspace(database: database, activeStudySetID: activeStudySetID)
        try Task.checkCancellation()
        return snapshot
    }

    // Shared by synchronous callers and the repository actor. All tables are
    // materialized in one deferred read transaction without a change broadcast.
    nonisolated static func readWorkspace(
        database: MarginDatabase,
        activeStudySetID: String?
    ) throws -> MarginWorkspaceSnapshot {
        let cached = database.cachedWorkspaceSnapshot(activeStudySetID: activeStudySetID)
        if let snapshot = cached.snapshot {
            return snapshot
        }
        let snapshot = try database.withReadSnapshot {
            try makeWorkspaceSnapshot(database: database, activeStudySetID: activeStudySetID)
        }
        if let version = cached.version {
            database.storeWorkspaceSnapshot(snapshot, activeStudySetID: activeStudySetID, version: version)
        }
        return snapshot
    }

    nonisolated private static func makeWorkspaceSnapshot(
        database: MarginDatabase,
        activeStudySetID: String?
    ) throws -> MarginWorkspaceSnapshot {
        let preferenceRecords = try MarginPreferenceCatalog.list(in: database)
        let theme = database.getSetting(forKey: "theme_preset").flatMap(ThemePreset.init(rawValue:))
        let algorithm = (
            database.getSetting(forKey: "review_algorithm")
                ?? database.getSetting(forKey: "review.algorithm")
        ).flatMap(ReviewAlgorithm.init(rawValue:))
        let folders = database.listFolders()
        var documents = database.listDocuments(includeTrashed: true)
        let studySets = database.listStudySets(includeTrashed: true)
        let flashcards = database.listFlashcards()
        let reviewLogs = database.listReviewLogs()
        let selectedStudySet = activeStudySetID.flatMap { id in
            studySets.first { $0.id == id && !$0.isTrashed }
        }
        let activeStudySet = try selectedStudySet.map { studySet in
            try readStudySet(database: database, studySet: studySet, documents: documents, documentsAreFreshInSnapshot: true)
        }
        if let activeStudySet {
            var knownIDs = Set(documents.map(\.id))
            for document in activeStudySet.documents where knownIDs.insert(document.id).inserted {
                documents.append(document)
            }
        }
        return MarginWorkspaceSnapshot(
            theme: theme,
            reviewAlgorithm: algorithm,
            folders: folders,
            documents: documents,
            studySets: studySets,
            flashcards: flashcards,
            reviewLogs: reviewLogs,
            activeStudySet: activeStudySet,
            preferenceRecords: preferenceRecords
        )
    }

    nonisolated static func readStudySet(
        database: MarginDatabase,
        studySet: StudySet,
        documents: [MarginDocument],
        documentsAreFreshInSnapshot: Bool = false
    ) throws -> MarginStudySetSnapshot {
        // When called inside `readWorkspace`'s single read transaction, `documents` is
        // already complete and consistent, avoiding N+1 per-document SQLite queries.
        var documentMap: [String: MarginDocument] = Dictionary(minimumCapacity: documents.count)
        for doc in documents where !doc.isTrashed {
            documentMap[doc.id] = doc
        }
        if !documentsAreFreshInSnapshot {
            for documentID in studySet.documentIDs {
                if let document = database.getDocument(id: documentID), !document.isTrashed {
                    documentMap[documentID] = document
                } else {
                    documentMap.removeValue(forKey: documentID)
                }
            }
        }
        return MarginStudySetSnapshot(
            studySet: studySet,
            documents: studySet.documentIDs.compactMap { documentMap[$0] },
            excerpts: database.listExcerpts(studySetID: studySet.id),
            annotations: database.listAnnotations(studySetID: studySet.id),
            nodes: database.listNodes(studySetID: studySet.id),
            frames: database.listFrames(studySetID: studySet.id),
            crossLinks: database.listCrossLinks(studySetID: studySet.id),
            flashcards: database.listFlashcards(studySetID: studySet.id),
            pdfExtendedNotes: try database.listPDFExtendedNotes(studySetID: studySet.id),
            virtualExcerptGroups: try database.virtualExcerptGroups(studySetID: studySet.id)
        )
    }
}
