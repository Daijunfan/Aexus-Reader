import SwiftUI
import MarginCore

enum RichCardPopoverSnapshotSurface: String {
    case reviewActions = "card-review-actions-panel"
    case color = "card-color-panel"
    case commentActions = "card-comment-actions-panel"
    case image = "card-image-panel"
    case formula = "card-formula-panel"
    case hierarchy = "card-hierarchy-panel"
    case more = "card-more-panel"
}

/// Requires an active study set with loaded, real nodes. The comment panel additionally
/// requires at least two comments. No records, selection or persistent preferences are seeded.
@MainActor
enum RichCardPopoverSnapshotFactory {
    static func makeView(id: String, store: MarginWorkspaceStore) -> AnyView? {
        guard case .studySet(let studySetID) = store.activeRoute,
              store.activeStudySet?.id == studySetID,
              let surface = RichCardPopoverSnapshotSurface(rawValue: id) else { return nil }
        let reviewNodeIDs = Set(store.studySetFlashcards.compactMap { card -> String? in card.sourceNodeID })
        let candidates = store.nodes.filter { node in
            node.studySetID == studySetID
                && (surface != .commentActions || node.comments.count >= 2)
        }.sorted { lhs, rhs in
            if surface == .reviewActions {
                let lhsHasReview = reviewNodeIDs.contains(lhs.id)
                let rhsHasReview = reviewNodeIDs.contains(rhs.id)
                if lhsHasReview != rhsHasReview { return lhsHasReview }
            }
            if lhs.comments.count != rhs.comments.count { return lhs.comments.count > rhs.comments.count }
            let lhsHasContent = !lhs.bodyText.isEmpty || lhs.excerptID != nil
            let rhsHasContent = !rhs.bodyText.isEmpty || rhs.excerptID != nil
            if lhsHasContent != rhsHasContent { return lhsHasContent }
            return lhs.id < rhs.id
        }
        guard let node = candidates.first else { return nil }

        let commentID: String?
        if surface == .commentActions {
            // Prefer a populated interior row so both movement conditions are genuine.
            // With exactly two comments the second row legitimately has only Move Up.
            let lastIndex = node.comments.count - 1
            let interiorIndex = node.comments.indices.first {
                $0 > 0 && $0 < lastIndex && !node.comments[$0].content.isEmpty
            }
            commentID = node.comments[interiorIndex ?? 1].id
        } else {
            commentID = nil
        }
        return AnyView(RichCardEditorView(
            store: store,
            nodeID: node.id,
            snapshotSurface: surface,
            commentID: commentID
        ))
    }
}
