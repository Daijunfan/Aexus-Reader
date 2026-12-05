import SwiftUI
import MarginCore

/// Snapshot entry points reuse the same production popover content as the workspace.
@MainActor
public enum OutlinePopoverSnapshotFactory {
    public static func makeView(id: String, store: MarginWorkspaceStore) -> AnyView? {
        switch id {
        case "mindmap-filter-panel":
            return AnyView(MindMapFilterPopoverContent(store: store))
        case "outline-filter-panel":
            return AnyView(OutlineFilterPopoverContent(store: store))
        case "mindmap-style-panel", "mindmap-options-panel", "mindmap-hierarchy-panel",
             "mindmap-hierarchy-row-options-panel":
            return MindMapOwnedPopoverSnapshotFactory.makeView(id: id, store: store)
        case "outline-sort-panel":
            return AnyView(OutlineSortPopoverSnapshotContent(store: store))
        case "outline-expand-level-panel", "outline-more-panel", "outline-batch-color-panel":
            return OutlineOwnedPopoverSnapshotFactory.makeView(id: id, store: store)
        case "card-review-actions-panel", "card-color-panel", "card-comment-actions-panel",
             "card-image-panel", "card-formula-panel", "card-hierarchy-panel", "card-more-panel":
            return RichCardPopoverSnapshotFactory.makeView(id: id, store: store)
        default:
            // Native context menus require their actual AppKit presentation.
            return nil
        }
    }
}
