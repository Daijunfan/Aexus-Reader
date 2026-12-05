import Foundation

public enum ReaderExcerptMutationError: LocalizedError {
    case unavailable, wrongOwner, invalidColor, changed
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "摘录已不存在，请重新选择"
        case .wrongOwner: return "阅读内容已切换，请重新选择摘录"
        case .invalidColor: return "摘录颜色必须在 0...15 范围内"
        case .changed: return "摘录已变化，请重新选择"
        }
    }
}

/// The reader UI and live CLI share owner validation, transactions and undo semantics.
@MainActor
public extension MarginWorkspaceStore {
    @discardableResult
    func recolorReaderExcerpt(id: String, colorIndex: Int) throws -> Bool {
        guard (0...15).contains(colorIndex) else { throw ReaderExcerptMutationError.invalidColor }
        let original = try ownedReaderExcerpt(id: id)
        guard let snapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "修改摘录颜色") else {
            throw ReaderExcerptMutationError.wrongOwner
        }
        let (didSave, virtualRows) = try recordingVirtualExcerptRows(for: snapshot) { () throws -> Bool in
            guard var existing = database.getExcerpt(id: id),
                  existing.studySetID == original.studySetID,
                  existing.documentID == original.documentID else { return false }
            let now = Date()
            existing.colorIndex = colorIndex
            existing.updatedAt = now
            try database.upsertExcerpt(existing)
            var updatedNodeID: String?
            var siblingExcerptIDs = Set<String>()
            if let nodeID = existing.linkedNodeID, var node = database.getNode(id: nodeID),
               node.studySetID == existing.studySetID {
                node.colorIndex = colorIndex
                node.updatedAt = now
                try database.upsertNode(node)
                updatedNodeID = node.id
                if let primaryID = node.excerptID, primaryID != existing.id {
                    siblingExcerptIDs.insert(primaryID)
                }
                for mergedID in node.mergedExcerptIDs where mergedID != existing.id {
                    siblingExcerptIDs.insert(mergedID)
                }
            }
            for siblingID in siblingExcerptIDs {
                if var sibling = database.getExcerpt(id: siblingID),
                   sibling.studySetID == existing.studySetID {
                    sibling.colorIndex = colorIndex
                    sibling.updatedAt = now
                    try database.upsertExcerpt(sibling)
                }
            }
            for var card in database.listFlashcards(studySetID: existing.studySetID)
            where card.sourceExcerptID == existing.id
                || (card.sourceExcerptID.map { siblingExcerptIDs.contains($0) } == true)
                || (updatedNodeID != nil && card.sourceNodeID == updatedNodeID) {
                card.colorIndex = colorIndex
                try database.upsertFlashcard(card)
            }
            return true
        }
        guard didSave else { throw ReaderExcerptMutationError.changed }
        MarginUndoManager.shared.pushSnapshot(snapshot, virtualRows: virtualRows)
        activeColorIndex = colorIndex
        refreshReaderExcerptMutation()
        return true
    }

    @discardableResult
    func deleteReaderExcerpt(id: String) throws -> Bool {
        let original = try ownedReaderExcerpt(id: id)
        guard let snapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: "删除摘录") else {
            throw ReaderExcerptMutationError.wrongOwner
        }
        var paperHistory: PDFExcerptDeletionHistory?
        let (didDelete, virtualRows) = try recordingVirtualExcerptRows(for: snapshot) { () throws -> Bool in
            guard let existing = database.getExcerpt(id: id),
                  existing.studySetID == original.studySetID,
                  existing.documentID == original.documentID else { return false }
            // Inspect linked node BEFORE deleting the excerpt so we know whether it was a manual card
            // (excerptID == nil) vs an excerpt-backed card (excerptID == id) and whether it has other merged excerpts.
            let preDeleteNode: MindMapNode? = {
                guard !existing.studySetID.isEmpty, let nodeID = existing.linkedNodeID else { return nil }
                guard let node = database.getNode(id: nodeID), node.studySetID == existing.studySetID else { return nil }
                return node
            }()
            paperHistory = try database.recordingPDFExcerptDeletion(existing) {
                try database.deleteExcerpt(id: id)
                if var node = preDeleteNode {
                    let nodeID = node.id
                    let wasPrimaryExcerpt = (node.excerptID == id)
                    let survivingMerged = node.mergedExcerptIDs.filter { $0 != id && database.getExcerpt(id: $0) != nil }
                    let hasChildren = database.listNodes(studySetID: existing.studySetID).contains {
                        $0.parentID == nodeID || $0.childMindMapOwnerID == nodeID
                    }
                    let hasOtherLinkedExcerpts = database.listExcerpts(studySetID: existing.studySetID).contains {
                        $0.id != id && $0.linkedNodeID == nodeID
                    }
                    if wasPrimaryExcerpt && !survivingMerged.isEmpty {
                        // Promote the first surviving merged excerpt to primary excerptID and keep the card intact.
                        let promotedID = survivingMerged[0]
                        node.excerptID = promotedID
                        node.mergedExcerptIDs = Array(survivingMerged.dropFirst())
                        if var promoted = database.getExcerpt(id: promotedID) {
                            promoted.linkedNodeID = node.id
                            promoted.updatedAt = Date()
                            try database.upsertExcerpt(promoted)
                            node.documentID = promoted.documentID
                            node.pageIndex = promoted.pageIndex
                            node.highlightRect = promoted.rects.first
                        }
                        node.updatedAt = Date()
                        try database.upsertNode(node)
                    } else if wasPrimaryExcerpt && survivingMerged.isEmpty && !hasChildren && !hasOtherLinkedExcerpts {
                        // Exclusively-linked leaf excerpt card -> delete atomically with its highlight.
                        try database.deleteNode(id: nodeID)
                        for link in database.listCrossLinks(studySetID: existing.studySetID)
                        where link.sourceNodeID == nodeID || link.targetNodeID == nodeID {
                            try database.deleteCrossLink(id: link.id)
                        }
                        for var frame in database.listFrames(studySetID: existing.studySetID)
                        where frame.nodeIDs.contains(nodeID) {
                            frame.nodeIDs.removeAll { $0 == nodeID }
                            try database.upsertFrame(frame)
                        }
                    } else if node.mergedExcerptIDs.contains(id) {
                        // Manual card or card with surviving primary excerpt: just strip deleted mergedExcerptID.
                        node.mergedExcerptIDs = survivingMerged
                        node.updatedAt = Date()
                        try database.upsertNode(node)
                    }
                }
            }
            return true
        }
        guard didDelete else { throw ReaderExcerptMutationError.changed }
        if let paperHistory {
            MarginUndoManager.shared.recordPDFExcerptDeletion(paperHistory, for: original, in: self)
        } else {
            MarginUndoManager.shared.pushSnapshot(snapshot, virtualRows: virtualRows)
        }
        refreshReaderExcerptMutation()
        return true
    }

    private func ownedReaderExcerpt(id: String) throws -> Excerpt {
        guard let excerpt = database.getExcerpt(id: id) else { throw ReaderExcerptMutationError.unavailable }
        guard let owner = readerAnnotationStudySetID, owner == excerpt.studySetID,
              !isDocumentReaderVisible || excerpt.documentID == activeDocument?.id else {
            throw ReaderExcerptMutationError.wrongOwner
        }
        return excerpt
    }

    private func refreshReaderExcerptMutation() {
        allFlashcards = database.listFlashcards()
        if isDocumentReaderVisible {
            reloadActiveDocumentContents()
        } else if let studySet = activeStudySet {
            reloadActiveStudySetContents(for: studySet)
        }
    }
}
