import Foundation
import CoreGraphics
import AexusCore

/// Geometry-only adaptation of a registered strategy to the current visible canvas.
/// Stored nodes, measured card sizes, selection and canvas scope remain authoritative.
enum MindMapRegisteredLayoutGeometry {
    // Leave room for the renderer's zoom, offsets and integer position quantization.
    private static let maximumCoordinate = CGFloat(Int.max) / 1_024

    /// Nil means use the contextual builtin layout without any extra geometry pass.
    /// A custom strategy receives only the visible tree, with local parent/owner fields
    /// and the already measured rectangles. An entered child-map owner that has visible
    /// children becomes an ordinary local parent in this value copy, so a strategy may
    /// delegate to the builtin without collapsing the entered scope again. Child-map
    /// entry nodes without visible children retain their flag. Stored models and icons
    /// are unchanged; returned content and size mutations are ignored.
    /// Unknown IDs are ignored; missing or invalid coordinates retain builtin positions.
    /// For duplicate IDs, the first valid coordinate wins.
    static func positionOverrides(
        style: MindMapLayoutStyle,
        visibleNodes: [MindMapNode],
        childrenByParent: [String: [String]],
        nodeRects: [String: CGRect],
        origin: CGPoint
    ) -> [String: CGPoint]? {
        guard let strategy = AexusProviders.mindMapLayouts.allProviders.first,
              !(strategy is DefaultMindMapLayoutStrategy) else { return nil }

        var visibleParentByID: [String: String] = [:]
        for (parentID, childIDs) in childrenByParent {
            for childID in childIDs { visibleParentByID[childID] = parentID }
        }
        let localNodes = visibleNodes.map { node in
            var copy = node
            copy.parentID = visibleParentByID[node.id]
            copy.childMindMapOwnerID = nil
            if copy.hasChildMindMap, let children = childrenByParent[node.id], !children.isEmpty {
                copy.hasChildMindMap = false
            }
            if let rect = nodeRects[node.id] {
                copy.x = Double(rect.minX)
                copy.y = Double(rect.minY)
                copy.width = Double(rect.width)
                copy.height = Double(rect.height)
            }
            return copy
        }

        let proposed = strategy.computeLayout(style: style, nodes: localNodes, origin: origin)
        var accepted: [String: CGPoint] = [:]
        var seen = Set<String>()
        for node in proposed {
            guard let builtinRect = nodeRects[node.id], node.x.isFinite, node.y.isFinite else { continue }
            let point = CGPoint(x: CGFloat(node.x), y: CGFloat(node.y))
            let rect = CGRect(origin: point, size: builtinRect.size)
            guard isFinite(rect),
                  abs(rect.minX) <= maximumCoordinate, abs(rect.maxX) <= maximumCoordinate,
                  abs(rect.minY) <= maximumCoordinate, abs(rect.maxY) <= maximumCoordinate,
                  seen.insert(node.id).inserted else { continue }
            if point != builtinRect.origin { accepted[node.id] = point }
        }
        return accepted
    }

    /// Builtin framework groups are emitted in postorder. Rebuilding in that same
    /// order includes each child's final cards, container and brace in its parent's
    /// subtree bounds, even when a provider moves nested chapters independently.
    static func rebuildFramework(
        groups: [MindMapFrameworkGroup],
        connectors: [MindMapRoutedConnector],
        nodeRects: [String: CGRect],
        childrenByParent: [String: [String]]
    ) -> (groups: [MindMapFrameworkGroup], connectors: [MindMapRoutedConnector])? {
        var subtreeBounds = nodeRects
        var rebuilt: [MindMapFrameworkGroup] = []
        rebuilt.reserveCapacity(groups.count)
        var groupsByParent: [String: MindMapFrameworkGroup] = [:]
        let padding = AdvancedMindMapLayoutEngine.frameworkInnerPadding

        for group in groups {
            guard let parentRect = nodeRects[group.parentID] else { return nil }
            let childIDs = childrenByParent[group.parentID] ?? []
            var childrenBounds: CGRect = .null
            var topChildCenter = CGFloat.greatestFiniteMagnitude
            var bottomChildCenter = -CGFloat.greatestFiniteMagnitude
            for childID in childIDs {
                guard let rect = nodeRects[childID], let subtree = subtreeBounds[childID] else { return nil }
                childrenBounds = childrenBounds.isNull ? subtree : childrenBounds.union(subtree)
                topChildCenter = min(topChildCenter, rect.midY)
                bottomChildCenter = max(bottomChildCenter, rect.midY)
            }
            guard !childrenBounds.isNull else { return nil }
            let padded = childrenBounds.insetBy(dx: -padding, dy: -padding)
            // Keep the brace tip inside the vertical culling extent even when the
            // custom strategy places a parent above or below its entire chapter.
            let minY = min(padded.minY, parentRect.midY - 10)
            let maxY = max(padded.maxY, parentRect.midY + 10)
            let container = CGRect(x: padded.minX, y: minY, width: padded.width, height: maxY - minY)
            let start = ReaderNodeCardRenderer.branchDepartureWorldPoint(for: parentRect, layoutStyle: .framework)
            let tip = CGPoint(x: container.minX - AdvancedMindMapLayoutEngine.frameworkBraceWidth, y: parentRect.midY)
            let top = CGPoint(x: container.minX - 4, y: min(container.minY + 10, topChildCenter - 8))
            let bottom = CGPoint(x: container.minX - 4, y: max(container.maxY - 10, bottomChildCenter + 8))
            guard isFinite(container), isFinite(start), isFinite(tip), isFinite(top), isFinite(bottom) else { return nil }

            let updated = MindMapFrameworkGroup(
                id: group.id, parentID: group.parentID,
                braceStart: start, braceTip: tip, braceTop: top, braceBottom: bottom,
                containerRect: container, colorIndex: group.colorIndex, depth: group.depth
            )
            let extent = parentRect.union(bounds(of: updated))
            guard isFinite(extent) else { return nil }
            subtreeBounds[group.parentID] = extent
            groupsByParent[group.parentID] = updated
            rebuilt.append(updated)
        }

        let routed = connectors.map { connector in
            guard connector.kind == .frameworkStem,
                  let group = groupsByParent[connector.parentID] else { return connector }
            let middleX = group.braceStart.x + (group.braceTip.x - group.braceStart.x) * 0.5
            return MindMapRoutedConnector(
                id: connector.id, parentID: connector.parentID, childID: connector.childID,
                start: group.braceStart,
                control1: CGPoint(x: middleX, y: group.braceStart.y),
                control2: CGPoint(x: middleX, y: group.braceTip.y),
                end: group.braceTip, colorIndex: connector.colorIndex,
                depth: connector.depth, lineWidth: connector.lineWidth, kind: connector.kind
            )
        }
        return (rebuilt, routed)
    }

    static func bounds(of group: MindMapFrameworkGroup) -> CGRect {
        var rect = group.containerRect
        for point in [group.braceStart, group.braceTip, group.braceTop, group.braceBottom] {
            let minX = min(rect.minX, point.x)
            let minY = min(rect.minY, point.y)
            rect = CGRect(
                x: minX, y: minY,
                width: max(rect.maxX, point.x) - minX,
                height: max(rect.maxY, point.y) - minY
            )
        }
        return rect
    }

    static func isFiniteGeometry(
        nodeRects: [String: CGRect],
        connectors: [MindMapRoutedConnector],
        groups: [MindMapFrameworkGroup],
        frames: [MindMapResolvedFrame],
        links: [MindMapResolvedCrossLink],
        worldBounds: CGRect
    ) -> Bool {
        isFinite(worldBounds)
            && nodeRects.values.allSatisfy { isFinite($0) }
            && connectors.allSatisfy {
                isFinite($0.start) && isFinite($0.control1) && isFinite($0.control2)
                    && isFinite($0.end) && isFinite($0.boundingBox)
            }
            && groups.allSatisfy {
                isFinite($0.braceStart) && isFinite($0.braceTip)
                    && isFinite($0.braceTop) && isFinite($0.braceBottom)
                    && isFinite($0.containerRect) && isFinite(bounds(of: $0))
            }
            && frames.allSatisfy { isFinite($0.worldRect) && isFinite($0.headerRect) }
            && links.allSatisfy {
                isFinite($0.start) && isFinite($0.control1) && isFinite($0.control2)
                    && isFinite($0.end) && isFinite($0.midPoint)
                    && isFinite($0.labelPillRect) && isFinite($0.boundingBox)
            }
    }

    private static func isFinite(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.width >= 0 && rect.height >= 0
            && isFinite(rect.origin) && rect.width.isFinite && rect.height.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.midX.isFinite && rect.midY.isFinite
    }
}
