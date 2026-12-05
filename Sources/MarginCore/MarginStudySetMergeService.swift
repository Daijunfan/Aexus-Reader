import Foundation

public struct MarginStudySetMergeResult: Codable, Sendable {
    public let studySet: StudySet
    public let sourceStudySetIDs: [String]
    public let nodeCount: Int
    public let excerptCount: Int
    public let annotationCount: Int
    public let frameCount: Int
    public let crossLinkCount: Int
    public let flashcardCount: Int
    public let reviewLogCount: Int
    public let omittedInvalidReferenceCount: Int
}

public enum MarginStudySetMergeError: LocalizedError {
    case emptySources
    case emptyTitle
    case unavailableSource(String)
    case unavailableDocument(String)
    case invalidSourceContents(String)
    case coverPreferencePersistenceFailed

    public var errorDescription: String? {
        switch self {
        case .emptySources: return "请先选择需要合并或克隆的学习集"
        case .emptyTitle: return "学习集名称不能为空"
        case .unavailableSource(let id): return "学习集不存在或已在回收站中：\(id)"
        case .unavailableDocument(let id): return "学习集引用的文档不存在或已在回收站中：\(id)"
        case .invalidSourceContents(let id): return "学习集记录归属不一致，未创建副本：\(id)"
        case .coverPreferencePersistenceFailed: return "学习集封面偏好未能保存，已取消创建副本"
        }
    }
}

/// Non-destructive copy into a new study set. One source is a clone, multiple
/// sources are a merge. The transaction reads current records, remaps every
/// structured identity, and leaves source sets, source documents and shared media
/// files untouched. No model migration or application launch is required.
public enum MarginStudySetMergeService {
    public static func merge(
        sourceStudySetIDs: [String],
        title: String? = nil,
        in database: MarginDatabase
    ) throws -> MarginStudySetMergeResult {
        var seen = Set<String>()
        let sourceIDs = sourceStudySetIDs.filter { seen.insert($0).inserted }
        guard !sourceIDs.isEmpty, sourceIDs.allSatisfy({ !$0.isEmpty }) else {
            throw MarginStudySetMergeError.emptySources
        }
        let requestedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if requestedTitle?.isEmpty == true { throw MarginStudySetMergeError.emptyTitle }

        return try database.inTransaction {
            let sources = try sourceIDs.map { try Source(id: $0, database: database) }
            let first = sources[0].studySet
            let now = Date()
            var documentIDs: [String] = []
            var documentSet = Set<String>()
            var tags: [String] = []
            var tagSet = Set<String>()
            for source in sources {
                let references = source.studySet.documentIDs
                    + source.excerpts.map(\.documentID)
                    + source.annotations.map(\.documentID)
                    + source.extendedNotes.map(\.documentID)
                    + source.nodes.compactMap(\.documentID)
                    + source.cards.compactMap(\.documentID)
                for id in references where documentSet.insert(id).inserted {
                    guard let document = database.getDocument(id: id), !document.isTrashed else {
                        throw MarginStudySetMergeError.unavailableDocument(id)
                    }
                    documentIDs.append(id)
                }
                for tag in source.studySet.tags where tagSet.insert(tag).inserted { tags.append(tag) }
            }
            var combinedInkLayers: [String: ReaderInkLayerState] = [:]
            var copiedInkLayerIDs: [String: [String: [String: String]]] = [:]
            var attachedNotebooks: [AttachedPDFNotebook] = []
            var boundDocuments = Set<String>()
            for source in sources {
                for pair in source.studySet.attachedNotebooks ?? [] {
                    let endpoints = [pair.sourceDocumentID, pair.notebookDocumentID]
                    guard boundDocuments.isDisjoint(with: endpoints) else { continue }
                    attachedNotebooks.append(pair)
                    boundDocuments.formUnion(endpoints)
                }
                for (documentID, state) in source.studySet.inkLayersByDocument ?? [:] where documentSet.contains(documentID) {
                    if var combined = combinedInkLayers[documentID] {
                        copiedInkLayerIDs[source.studySet.id, default: [:]][documentID] = combined.appendCustomLayers(from: state)
                        combinedInkLayers[documentID] = combined
                    } else {
                        combinedInkLayers[documentID] = state
                    }
                }
            }
            let target = StudySet(
                title: requestedTitle ?? (sources.count == 1 ? first.title + " 副本" : "合并学习集"),
                documentIDs: documentIDs,
                activeDocumentID: first.activeDocumentID.flatMap { documentSet.contains($0) ? $0 : nil } ?? documentIDs.first,
                layoutStyle: first.layoutStyle,
                splitOrientation: first.splitOrientation,
                splitRatio: first.splitRatio,
                viewMode: first.viewMode,
                autoAddToMindMap: first.autoAddToMindMap,
                autoInsertAsChild: first.autoInsertAsChild,
                autoOCR: first.autoOCR,
                folderID: sources.allSatisfy({ $0.studySet.folderID == first.folderID }) ? first.folderID : nil,
                tags: tags, isPinned: false, isTrashed: false, createdAt: now, updatedAt: now,
                inkLayersByDocument: combinedInkLayers.isEmpty ? nil : combinedInkLayers,
                attachedNotebooks: attachedNotebooks.isEmpty ? nil : attachedNotebooks
            )
            let nodeIDs = try freshIDs(sources.flatMap { $0.nodes.map(\.id) })
            let excerptIDs = try freshIDs(sources.flatMap { $0.excerpts.map(\.id) })
            let cardIDs = try freshIDs(sources.flatMap { $0.cards.map(\.id) })
            var omitted = 0
            var linkCount = 0
            var logCount = 0
            var nextRootOrder = 0
            var nextTopY: Double?

            func mapped(_ id: String?, through map: [String: String]) -> String? {
                guard let id else { return nil }
                if let result = map[id] { return result }
                omitted += 1
                return nil
            }

            try database.upsertStudySet(target)
            // Clone preserves the explicit source cover across GUI and CLI.
            // A merge keeps the existing new-set default policy. Read back because
            // setSetting has a nonthrowing API; failed persistence must roll back
            // the new study set along with every copied record.
            if sources.count == 1 {
                let prefix = "mn4.studySet.coverPaletteIndex."
                if let preference = database.getSetting(forKey: prefix + first.id) {
                    let key = prefix + target.id
                    database.setSetting(preference, forKey: key)
                    guard database.getSetting(forKey: key) == preference else {
                        throw MarginStudySetMergeError.coverPreferencePersistenceFailed
                    }
                }
            }
            for source in sources {
                var parents = sanitizedParents(source.nodes, omitted: &omitted)
                // The destination has one top-level canvas. Translate successive
                // source canvases without changing any child-map coordinates.
                let topNodes = source.nodes.filter { $0.childMindMapOwnerID == nil }
                let topFrames = source.frames.filter { $0.childMindMapOwnerID == nil }
                let minimumY = (topNodes.map(\.y) + topFrames.map { $0.rect.y }).min() ?? 0
                let maximumY = (topNodes.map { $0.y + $0.height } + topFrames.map { $0.rect.y + $0.rect.height }).max() ?? minimumY
                let offsetY = nextTopY.map { $0 - minimumY } ?? 0
                if !topNodes.isEmpty || !topFrames.isEmpty { nextTopY = maximumY + offsetY + 96 }

                for var excerpt in source.excerpts {
                    excerpt.id = excerptIDs[excerpt.id]!
                    excerpt.studySetID = target.id
                    excerpt.linkedNodeID = mapped(excerpt.linkedNodeID, through: nodeIDs)
                    excerpt.clozeSpans = excerpt.clozeSpans.map { span in
                        var copy = span
                        copy.id = UUID().uuidString
                        return copy
                    }
                    excerpt.updatedAt = now
                    try database.upsertArchivedExcerpt(excerpt)
                }
                for var node in source.nodes {
                    let oldID = node.id
                    node.id = nodeIDs[oldID]!
                    node.studySetID = target.id
                    node.parentID = parents.removeValue(forKey: oldID).flatMap { nodeIDs[$0] }
                    node.childMindMapOwnerID = mapped(node.childMindMapOwnerID, through: nodeIDs)
                    node.excerptID = mapped(node.excerptID, through: excerptIDs)
                    node.mergedExcerptIDs = node.mergedExcerptIDs.compactMap { mapped($0, through: excerptIDs) }
                    node.linkedNodeIDs = node.linkedNodeIDs.compactMap { mapped($0, through: nodeIDs) }
                    node.comments = node.comments.map { comment in
                        var copy = comment
                        copy.id = UUID().uuidString
                        return copy
                    }
                    if node.childMindMapOwnerID == nil {
                        node.y += offsetY
                        if node.parentID == nil {
                            node.sortOrder = nextRootOrder
                            nextRootOrder += 1
                        }
                    }
                    node.updatedAt = now
                    try database.upsertNode(node)
                }
                for var note in source.extendedNotes {
                    note.id = UUID().uuidString
                    note.studySetID = target.id
                    note.sourceExcerptID = note.sourceExcerptID.flatMap { excerptIDs[$0] }
                    note.revision = 0
                    for i in note.blocks.indices { note.blocks[i].id = UUID().uuidString }
                    for i in note.strokes.indices { note.strokes[i].id = UUID().uuidString }
                    try database.savePDFExtendedNote(note)
                }
                for var annotation in source.annotations {
                    annotation.id = UUID().uuidString
                    annotation.studySetID = target.id
                    annotation.linkedNodeID = mapped(annotation.linkedNodeID, through: nodeIDs)
                    if let id = annotation.inkLayerID,
                       let fresh = copiedInkLayerIDs[source.studySet.id]?[annotation.documentID]?[id] {
                        annotation.inkLayerID = fresh
                    }
                    try database.upsertAnnotation(annotation)
                }
                for var frame in source.frames {
                    frame.id = UUID().uuidString
                    frame.studySetID = target.id
                    frame.childMindMapOwnerID = mapped(frame.childMindMapOwnerID, through: nodeIDs)
                    frame.nodeIDs = frame.nodeIDs.compactMap { mapped($0, through: nodeIDs) }
                    if frame.childMindMapOwnerID == nil { frame.rect.y += offsetY }
                    try database.upsertFrame(frame)
                }
                for var link in source.links {
                    guard let from = nodeIDs[link.sourceNodeID], let to = nodeIDs[link.targetNodeID], from != to else {
                        omitted += 1
                        continue
                    }
                    link.id = UUID().uuidString
                    link.studySetID = target.id
                    link.sourceNodeID = from
                    link.targetNodeID = to
                    try database.upsertCrossLink(link)
                    linkCount += 1
                }
                for var card in source.cards {
                    card.id = cardIDs[card.id]!
                    card.studySetID = target.id
                    card.sourceNodeID = mapped(card.sourceNodeID, through: nodeIDs)
                    card.sourceExcerptID = mapped(card.sourceExcerptID, through: excerptIDs)
                    // FSRS/SM-2 state, due dates, deck names and media references
                    // are copied by value, rather than silently resetting review.
                    try database.upsertFlashcard(card)
                }
                for var log in source.logs {
                    guard let cardID = cardIDs[log.cardID] else {
                        omitted += 1
                        continue
                    }
                    log.id = UUID().uuidString
                    log.studySetID = target.id
                    log.cardID = cardID
                    try database.insertReviewLog(log)
                    logCount += 1
                }
            }
            for source in sources where !source.virtualSync.pages.isEmpty || !source.virtualSync.members.isEmpty {
                try database.restoreVirtualExcerptSyncArchive(source.virtualSync, studySetID: target.id, excerptIDMap: excerptIDs)
            }
            try StudyXmindMigration.copyWorkbooks(sources: sources.map(\.studySet), to: target,
                                                   database: database, nodeIDs: nodeIDs, excerptIDs: excerptIDs)
            guard let storedTarget = database.getStudySet(id: target.id) else {
                throw MarginStudySetMergeError.invalidSourceContents(target.id)
            }
            return MarginStudySetMergeResult(
                studySet: storedTarget, sourceStudySetIDs: sourceIDs,
                nodeCount: sources.reduce(0) { $0 + $1.nodes.count },
                excerptCount: sources.reduce(0) { $0 + $1.excerpts.count },
                annotationCount: sources.reduce(0) { $0 + $1.annotations.count },
                frameCount: sources.reduce(0) { $0 + $1.frames.count },
                crossLinkCount: linkCount,
                flashcardCount: sources.reduce(0) { $0 + $1.cards.count },
                reviewLogCount: logCount, omittedInvalidReferenceCount: omitted
            )
        }
    }

    private static func freshIDs(_ ids: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for id in ids {
            guard !id.isEmpty, result[id] == nil else {
                throw MarginStudySetMergeError.invalidSourceContents(id)
            }
            result[id] = UUID().uuidString
        }
        return result
    }

    /// A missing parent becomes a root; a cycle is broken once. Iterative walks
    /// avoid recursion and repeatedly scanning long parent chains.
    private static func sanitizedParents(_ nodes: [MindMapNode], omitted: inout Int) -> [String: String] {
        let available = Set(nodes.map(\.id))
        var parents: [String: String] = [:]
        for node in nodes {
            guard let parent = node.parentID else { continue }
            if available.contains(parent), parent != node.id { parents[node.id] = parent }
            else { omitted += 1 }
        }
        var finished = Set<String>()
        for node in nodes where !finished.contains(node.id) {
            var path: [String] = []
            var visiting = Set<String>()
            var current: String? = node.id
            while let id = current, !finished.contains(id) {
                guard visiting.insert(id).inserted else {
                    parents.removeValue(forKey: id)
                    omitted += 1
                    break
                }
                path.append(id)
                current = parents[id]
            }
            finished.formUnion(path)
        }
        return parents
    }

    private struct Source {
        let studySet: StudySet
        let excerpts: [Excerpt]
        let virtualSync: VirtualExcerptSyncArchive
        let nodes: [MindMapNode]
        let annotations: [PageAnnotation]
        let extendedNotes: [PDFExtendedNote]
        let frames: [MindMapFrame]
        let links: [CrossLink]
        let cards: [Flashcard]
        let logs: [ReviewLog]

        init(id: String, database: MarginDatabase) throws {
            guard let studySet = database.getStudySet(id: id), !studySet.isTrashed else {
                throw MarginStudySetMergeError.unavailableSource(id)
            }
            self.studySet = studySet
            excerpts = database.listExcerpts(studySetID: id)
            virtualSync = try database.virtualExcerptSyncArchive(studySetID: id)
            nodes = database.listNodes(studySetID: id)
            annotations = database.listAnnotations(studySetID: id)
            extendedNotes = try database.listPDFExtendedNotes(studySetID: id)
            frames = database.listFrames(studySetID: id)
            links = database.listCrossLinks(studySetID: id)
            cards = database.listFlashcards(studySetID: id)
            logs = database.listReviewLogs(studySetID: id)
            guard excerpts.allSatisfy({ $0.studySetID == id }), nodes.allSatisfy({ $0.studySetID == id }),
                  annotations.allSatisfy({ $0.studySetID == id }), frames.allSatisfy({ $0.studySetID == id }),
                  links.allSatisfy({ $0.studySetID == id }), cards.allSatisfy({ $0.studySetID == id }),
                  logs.allSatisfy({ $0.studySetID == id }) else {
                throw MarginStudySetMergeError.invalidSourceContents(id)
            }
        }
    }
}
