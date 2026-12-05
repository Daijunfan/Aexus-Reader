import Foundation
import CoreGraphics

// MARK: - Study Set MindMap Clipboard Paste & Linkage Helpers (`MarginWorkspaceStore+StudyLinkage`)

@MainActor
public extension MarginWorkspaceStore {

    /// Atomically inserts copied/cut MindMap cards into the active Study Set inside a single SQLite transaction,
    /// clearing exclusive excerpt links (`excerptID` / `mergedExcerptIDs`) so pasted clones never hijack source highlights,
    /// and remapping internal `parentID`, `childMindMapOwnerID`, and `linkedNodeIDs` cleanly.
    @discardableResult
    func pasteCopiedNodes(
        _ cards: [MindMapNode],
        targetParent: String? = nil,
        origin: CGPoint? = nil,
        actionName: String = "粘贴卡片"
    ) -> [String] {
        guard case .studySet(let routeStudySetID) = activeRoute,
              let studySet = activeStudySet,
              studySet.id == routeStudySetID,
              !studySet.isTrashed,
              !cards.isEmpty else { return [] }

        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: self, actionName: actionName)
        let mappedIDs = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, UUID().uuidString) })
        let existingIDs = Set(nodes.map(\.id))
        let minX = cards.map(\.x).min() ?? 0
        let minY = cards.map(\.y).min() ?? 0
        let now = Date()

        let resolvedTargetParent: String? = {
            if let explicit = targetParent, existingIDs.contains(explicit) { return explicit }
            if let focusRoot = focusedBranchNodeID, existingIDs.contains(focusRoot) { return focusRoot }
            return activeChildMindMapOwnerID
        }()
        let targetParentNode = resolvedTargetParent.flatMap { pid in nodes.first(where: { $0.id == pid }) }
        let inheritedOwnerID: String? = targetParentNode.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? activeChildMindMapOwnerID

        var pastedNodes: [MindMapNode] = []
        var pastedRoots: [String] = []
        pastedNodes.reserveCapacity(cards.count)

        for original in cards {
            guard let newID = mappedIDs[original.id] else { continue }
            var card = original
            card.id = newID
            card.studySetID = studySet.id
            let mappedParent = original.parentID.flatMap { mappedIDs[$0] }
            card.parentID = mappedParent ?? resolvedTargetParent
            card.childMindMapOwnerID = original.childMindMapOwnerID.flatMap { mappedIDs[$0] } ?? inheritedOwnerID
            card.hasChildMindMap = cards.contains { $0.childMindMapOwnerID == original.id }
            card.excerptID = nil
            card.mergedExcerptIDs = []
            card.linkedNodeIDs = original.linkedNodeIDs.compactMap { mappedIDs[$0] ?? (existingIDs.contains($0) ? $0 : nil) }
            card.comments = original.comments.map { comment in
                var copy = comment
                copy.id = UUID().uuidString
                return copy
            }
            card.x = origin.map { Double($0.x) + original.x - minX } ?? (original.x + 28)
            card.y = origin.map { Double($0.y) + original.y - minY } ?? (original.y + 28)
            card.createdAt = now
            card.updatedAt = now
            pastedNodes.append(card)
            if mappedParent == nil {
                pastedRoots.append(newID)
            }
        }

        guard !pastedNodes.isEmpty else { return [] }

        do {
            try database.inTransaction {
                guard let storedStudySet = database.getStudySet(id: studySet.id),
                      !storedStudySet.isTrashed else {
                    throw NSError(domain: "MarginStudyLinkage", code: 1, userInfo: [NSLocalizedDescriptionKey: "学习集已删除或位于回收站"])
                }
                if let pid = resolvedTargetParent, var parent = database.getNode(id: pid), parent.isCollapsed {
                    parent.isCollapsed = false
                    parent.updatedAt = now
                    try database.upsertNode(parent)
                }
                for node in pastedNodes {
                    try database.upsertNode(node)
                }
            }
        } catch {
            showToast("粘贴卡片失败：\(error.localizedDescription)")
            return []
        }

        if let undoSnapshot {
            MarginUndoManager.shared.pushSnapshot(undoSnapshot)
        }
        nodes = database.listNodes(studySetID: studySet.id)
        let rootSelection = Set(pastedRoots.isEmpty ? pastedNodes.map(\.id) : pastedRoots)
        selectedNodeIDs = rootSelection
        focusedNodeID = pastedRoots.first ?? pastedNodes.first?.id
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        showToast("已粘贴 \(pastedNodes.count) 张卡片")
        return pastedRoots
    }
}
