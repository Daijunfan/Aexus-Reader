import AppKit
import CoreGraphics
import MarginCore

/// Used by the live canvas event path and non-UI regression checks.
/// A click selects; only an unmodified repeat click on the same node may edit.
enum MindMapNodeActivationPolicy {
    static let dragThresholdInScreenPoints: CGFloat = 4

    static func permitsSelectedNodeAction(
        tool: MindMapToolMode,
        modifiers: NSEvent.ModifierFlags,
        isSpacePanning: Bool
    ) -> Bool {
        let selectionOrToolModifiers: NSEvent.ModifierFlags = [.command, .shift, .control, .option]
        return tool == .select && !isSpacePanning
            && modifiers.intersection(selectionOrToolModifiers).isEmpty
    }

    static func shouldBeginInlineEdit(
        nodeID: String,
        previousNodeID: String?,
        clickCount: Int,
        tool: MindMapToolMode,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        clickCount == 2 && previousNodeID == nodeID
            && permitsSelectedNodeAction(tool: tool, modifiers: modifiers, isSpacePanning: false)
    }

    /// A hierarchy drop moves selected subtrees once, preserving descendants that
    /// are also selected. Selection order remains the order of the resulting roots.
    static func hierarchyMovingRoots(
        orderedNodeIDs: [String],
        nodes: [MindMapNode]
    ) -> [String] {
        let nodeByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let selectedIDs = Set(orderedNodeIDs.filter { nodeByID[$0] != nil })
        var seenIDs = Set<String>()
        return orderedNodeIDs.filter { nodeID in
            guard let node = nodeByID[nodeID], seenIDs.insert(nodeID).inserted else { return false }
            var parentID = node.parentID
            var visited: Set<String> = [nodeID]
            while let ancestorID = parentID {
                // Malformed legacy cycles must not hang an input handler or move a
                // descendant independently when no safe subtree root exists.
                guard visited.insert(ancestorID).inserted else { return false }
                if selectedIDs.contains(ancestorID) { return false }
                parentID = nodeByID[ancestorID]?.parentID
            }
            return true
        }
    }

    static func isDrag(worldDelta: CGSize, zoomScale: CGFloat) -> Bool {
        guard worldDelta.width.isFinite, worldDelta.height.isFinite,
              zoomScale.isFinite, zoomScale > 0 else { return false }
        // NSEvent positions are in points, independently of the display backing scale.
        return hypot(worldDelta.width, worldDelta.height) * zoomScale > dragThresholdInScreenPoints
    }
}
