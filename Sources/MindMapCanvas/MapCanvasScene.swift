import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Build and retain the scene, spatial envelopes and exact reflow endpoints.
extension MapCanvas {
    func rebuild(_ sheet: Sheet) {
        sampleReflow(at: motionTime)
        var previousNodes = nodes
        var previousFrames = presentationLayout?.frames ?? [:]
        let previousPaintBounds = sceneMotion == nil ? nodePaintBounds : nodes.mapValues { paintBounds(for: $0) }
        let previousBadgeFractions = nodes.mapValues {
            collapseBadgeFractions[$0.topic.id] ?? ($0.topic.collapsed ? 1 : 0)
        }
        // A successful drop starts at the ghost's released position. The
        // transaction still owns only final document geometry and one undo item.
        for (id, center) in pendingDropOrigins {
            guard let node = previousNodes[id] else { continue }
            let frame = CGRect(x: center.x - node.frame.width / 2,
                               y: center.y - node.frame.height / 2,
                               width: node.frame.width, height: node.frame.height)
            previousFrames[id] = frame
            previousNodes[id] = CanvasNode(topic: node.topic, depth: node.depth, branch: node.branch,
                parent: node.parent, frame: frame, skeleton: node.skeleton,
                outline: nodePath(frame, shape: node.topic.style.shape))
        }
        var previousNodeOpacity = nodes.mapValues { enteringOpacity[$0.topic.id] ?? 1 }
        // A branch reversed mid-collapse resumes from the pixels already shown,
        // including its partially faded descendants, rather than its old target.
        for node in retiringNodes where previousNodes[node.topic.id] == nil {
            previousNodes[node.topic.id] = node
            previousFrames[node.topic.id] = node.frame
            previousNodeOpacity[node.topic.id] = retiringAlphas[node.topic.id] ?? 0
        }
        let previousLayout = presentationLayout.map {
            LayoutResult(frames: previousFrames, edges: $0.edges,
                         cellGroups: $0.cellGroups, resolvedSkeletons: $0.resolvedSkeletons,
                         reversedSiblingOrder: $0.reversedSiblingOrder)
        }
        var previousEdges = Dictionary(edges.map { ($0.identity, $0) }, uniquingKeysWith: { _, last in last })
        if !pendingDropOrigins.isEmpty {
            previousEdges = previousEdges.mapValues { edge in
                // Only shift internal edges of the dragged subtree that moved together.
                // Never stretch an old (oldParent -> child) edge across the map to the drop ghost!
                guard pendingDropOrigins[edge.identity.parent] != nil,
                      pendingDropOrigins[edge.identity.child] != nil,
                      let a = nodes[edge.identity.parent]?.frame, let b = nodes[edge.identity.child]?.frame,
                      let nextA = previousNodes[edge.identity.parent]?.frame,
                      let nextB = previousNodes[edge.identity.child]?.frame else { return edge }
                let fromA = edge.parentAnchor ?? CGPoint(x: a.midX, y: a.midY)
                let fromB = edge.childAnchor ?? CGPoint(x: b.midX, y: b.midY)
                let toA = CGPoint(x: fromA.x + nextA.midX - a.midX, y: fromA.y + nextA.midY - a.midY)
                let toB = CGPoint(x: fromB.x + nextB.midX - b.midX, y: fromB.y + nextB.midY - b.midY)
                let path = CanvasMotionGeometry.retreat(presentedEdgePath(edge),
                    fromParent: fromA, fromChild: fromB, toParent: toA, toChild: toB, progress: 1)
                let padding = max(12, min(32, CGFloat(edge.style.lineWidth) * 2))
                return CanvasEdge(identity: edge.identity, path: path,
                    bounds: path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding),
                    branch: edge.branch, style: edge.style, parentAnchor: toA, childAnchor: toB)
            }
        }
        pendingDropOrigins.removeAll(keepingCapacity: true)
        var previousEdgeOpacity = Dictionary(edges.map { ($0.identity, enteringEdgeOpacity[$0.identity] ?? 1) },
                                             uniquingKeysWith: { _, last in last })
        for edge in retiringEdges where previousEdges[edge.identity] == nil {
            previousEdges[edge.identity] = edge
            previousEdgeOpacity[edge.identity] = retiringEdgeAlphas[edge.identity] ?? 0
        }
        var previousDecorations = Dictionary(decorations.map { ($0.identity, $0) }, uniquingKeysWith: { _, last in last })
        var previousDecorationOpacity = Dictionary(decorations.map {
            ($0.identity, enteringDecorationOpacity[$0.identity] ?? 1)
        }, uniquingKeysWith: { _, last in last })
        for decoration in retiringDecorations where previousDecorations[decoration.identity] == nil {
            previousDecorations[decoration.identity] = decoration
            previousDecorationOpacity[decoration.identity] = retiringDecorationAlphas[decoration.identity] ?? 0
        }
        let previousBounds = worldBounds
        let previousBoundaryBounds = boundaryBounds
        let previousSummaryBounds = summaryBounds
        let previousRelations = relationCurves
        let previousAnnotations = AnnotationPlacements(
            callouts: callouts.mapValues(\.body),
            boundaryLabels: boundaryLabels.mapValues(\.rect),
            summaryLabels: summaryLabels.mapValues(\.rect)
        )
        let effectiveSheet = focusedSheet(from: sheet)
        let targetLayout = MindLayout.compute(
            sheet,
            focusID: store?.focusID,
            expandedTopicIDs: store?.expandedOverflowTopicIDs ?? []
        )
        let targetAnnotations = AnnotationLayout.compute(effectiveSheet, layout: targetLayout)
        overflowPillRects = overflowPillRects.filter { targetLayout.frames[$0.key] != nil }
        sceneMotion = nil
        collapseBadgeFractions.removeAll(keepingCapacity: true)
        collapseBadgePulse = 0
        enteringOpacity.removeAll(keepingCapacity: true)
        retiringNodes.removeAll(keepingCapacity: true)
        retiringAlphas.removeAll(keepingCapacity: true)
        enteringEdgeOpacity.removeAll(keepingCapacity: true)
        retiringEdges.removeAll(keepingCapacity: true)
        retiringEdgeAlphas.removeAll(keepingCapacity: true)
        enteringDecorationOpacity.removeAll(keepingCapacity: true)
        retiringDecorations.removeAll(keepingCapacity: true)
        retiringDecorationAlphas.removeAll(keepingCapacity: true)
        applyScene(effectiveSheet, layout: targetLayout, placements: targetAnnotations, moving: false)
        let targetEdgeIDs = Set(edges.map(\.identity))
        let hasExitingEdges = previousEdges.keys.contains { !targetEdgeIDs.contains($0) }
        let targetDecorationIDs = Set(decorations.map(\.identity))
        let hasExitingDecorations = previousDecorations.keys.contains { !targetDecorationIDs.contains($0) }
        let hasPartialOpacity = previousNodeOpacity.values.contains { $0 < 1 } ||
            previousEdgeOpacity.values.contains { $0 < 1 } || previousDecorationOpacity.values.contains { $0 < 1 }
        guard allowsAnimation, !initialFit, !previousNodes.isEmpty,
              let previousLayout,
              previousLayout.frames != targetLayout.frames ||
                previousLayout.cellGroups != targetLayout.cellGroups ||
                hasPartialOpacity || hasExitingEdges || hasExitingDecorations else { return }

        let targetNodes = nodes
        let entering = Set(targetNodes.keys).subtracting(previousNodes.keys)
        var enteringOrigins: [UUID: CGPoint] = [:]
        for id in entering {
            var parent = targetNodes[id]?.parent
            var visited = Set<UUID>()
            while let ancestor = parent, visited.insert(ancestor).inserted {
                if let node = previousNodes[ancestor] {
                    enteringOrigins[id] = CGPoint(x: node.frame.midX, y: node.frame.midY)
                    break
                }
                parent = targetNodes[ancestor]?.parent
            }
        }
        var retiring: [RetiringNode] = []
        for (id, node) in previousNodes where targetNodes[id] == nil {
            var parent = node.parent
            var destination = CGPoint(x: node.frame.midX, y: node.frame.midY)
            var visited = Set<UUID>()
            while let ancestor = parent, visited.insert(ancestor).inserted {
                if let retained = targetNodes[ancestor] {
                    destination = CGPoint(x: retained.frame.midX, y: retained.frame.midY)
                    break
                }
                parent = previousNodes[ancestor]?.parent
            }
            let presented = CanvasNode(topic: node.topic, depth: node.depth, branch: node.branch,
                parent: node.parent, frame: node.frame, skeleton: node.skeleton,
                outline: node.outline, outlineOffset: node.outlineOffset)
            retiring.append(RetiringNode(node: node, presented: presented, destination: destination,
                                         opacity: previousNodeOpacity[id] ?? 1))
        }
        let retirementDestinations = Dictionary(retiring.map { ($0.node.topic.id, $0.destination) },
            uniquingKeysWith: { _, last in last })
        let exitingDecorations = previousDecorations.values.compactMap { decoration -> RetiringDecoration? in
            guard !targetDecorationIDs.contains(decoration.identity) else { return nil }
            let owner = decoration.geometry.owner
            let destination = targetNodes[owner].map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                ?? retirementDestinations[owner]
                ?? CGPoint(x: decoration.bounds.midX, y: decoration.bounds.midY)
            return RetiringDecoration(decoration: decoration, destination: destination,
                                      opacity: previousDecorationOpacity[decoration.identity] ?? 1)
        }
        let retiringRailDestinations = Dictionary(exitingDecorations.compactMap { item -> (UUID, CGPoint)? in
            guard item.decoration.kind != .matrixCell, item.decoration.kind != .matrixHeader else { return nil }
            return (item.decoration.geometry.owner, item.destination)
        }, uniquingKeysWith: { _, last in last })
        let exitingEdges = previousEdges.values.compactMap { edge -> RetiringEdge? in
            guard !targetEdgeIDs.contains(edge.identity),
                  let sourceParent = previousNodes[edge.identity.parent]?.frame,
                  let sourceChild = previousNodes[edge.identity.child]?.frame else { return nil }
            let a = CGPoint(x: sourceParent.midX, y: sourceParent.midY)
            let b = CGPoint(x: sourceChild.midX, y: sourceChild.midY)
            let parentSurvives = targetNodes[edge.identity.parent] != nil
            let childSurvives = targetNodes[edge.identity.child] != nil
            let isReparented = childSurvives && targetNodes[edge.identity.child]?.parent != edge.identity.parent
            let nextA = targetNodes[edge.identity.parent].map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                ?? retirementDestinations[edge.identity.parent] ?? a
            let fromA = edge.parentAnchor ?? a, fromB = edge.childAnchor ?? b
            // Shared rail junctions are not points on the parent silhouette.
            // They contract with that rail, so its child stubs stay connected.
            let toA = retiringRailDestinations[edge.identity.parent].flatMap {
                sourceParent.insetBy(dx: -1, dy: -1).contains(fromA) ? nil : $0
            } ?? CGPoint(x: fromA.x + nextA.x - a.x, y: fromA.y + nextA.y - a.y)
            let toB: CGPoint
            if isReparented {
                // Never morph the old (oldParent -> child) edge across the map to the new parent!
                // Retire it cleanly in place anchored to the old parent while fading out.
                toB = CGPoint(x: fromB.x + nextA.x - a.x, y: fromB.y + nextA.y - a.y)
            } else if !childSurvives && parentSurvives {
                // Child deleted, undone, or collapsed under a surviving parent:
                // contract cleanly into the parent's anchor so no detached diagonal stub dangles below.
                toB = toA
            } else {
                let nextB = targetNodes[edge.identity.child].map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                    ?? retirementDestinations[edge.identity.child] ?? b
                toB = CGPoint(x: fromB.x + nextB.x - b.x, y: fromB.y + nextB.y - b.y)
            }
            let presented = CanvasEdge(identity: edge.identity, path: presentedEdgePath(edge),
                bounds: edge.bounds, branch: edge.branch, style: edge.style,
                parentAnchor: fromA, childAnchor: fromB)
            return RetiringEdge(edge: edge, presented: presented, opacity: previousEdgeOpacity[edge.identity] ?? 1,
                                fromParent: fromA, fromChild: fromB, toParent: toA, toChild: toB)
        }
        var startNodeOpacity: [UUID: CGFloat] = [:]
        for id in targetNodes.keys {
            let opacity = previousNodeOpacity[id] ?? 0
            if opacity < 1 { startNodeOpacity[id] = opacity }
        }
        var startEdgeOpacity: [LayoutEdge: CGFloat] = [:]
        for id in targetEdgeIDs {
            let opacity = previousEdgeOpacity[id] ?? 0
            if opacity < 1 { startEdgeOpacity[id] = opacity }
        }
        var startDecorationOpacity: [CanvasDecorationID: CGFloat] = [:]
        for id in targetDecorationIDs {
            let opacity = previousDecorationOpacity[id] ?? 0
            if opacity < 1 { startDecorationOpacity[id] = opacity }
        }
        let began = max(motionTime, sceneSampleTime)
        sceneSampleTime = began
        let tween = CanvasLayoutTween(from: previousLayout, to: targetLayout, enteringOrigins: enteringOrigins)
        let startLayout = tween.value(at: 0)
        let targetStructure = structureScene
        var startStructure = StructureGeometry.compute(effectiveSheet, layout: startLayout)
        let computedDecorations = Dictionary(zip(decorationIdentities(startStructure.decorations), startStructure.decorations),
                                             uniquingKeysWith: { _, last in last })
        let decorationIDs = decorationIdentities(targetStructure.decorations)
        var collapsedRailOwners = Set<UUID>()
        startStructure.decorations = zip(decorationIDs, targetStructure.decorations).map { identity, target in
            if let shown = previousDecorations[identity]?.geometry,
               shown.points.count == target.points.count { return shown }
            if let routed = computedDecorations[identity], routed.points.count == target.points.count { return routed }
            let frame = startLayout.frames[target.owner] ?? .zero
            let origin = CGPoint(x: frame.midX, y: frame.midY)
            if target.kind != .matrixCell, target.kind != .matrixHeader { collapsedRailOwners.insert(target.owner) }
            return StructureDecoration(owner: target.owner, kind: target.kind,
                points: target.points.map { _ in origin },
                rect: target.rect.map { _ in CGRect(origin: origin, size: .zero) }, title: target.title)
        }
        let targetConnections = Dictionary(targetStructure.connections.map {
            (LayoutEdge(parent: $0.parent, child: $0.child), $0)
        }, uniquingKeysWith: { _, last in last })
        startStructure.connections = startStructure.connections.map { connection in
            let identity = LayoutEdge(parent: connection.parent, child: connection.child)
            if let shown = previousEdges[identity], (previousEdgeOpacity[identity] ?? 1) < 1,
               let a = shown.parentAnchor, let b = shown.childAnchor {
                return anchoredConnection(connection, parent: a, child: b)
            }
            guard previousEdges[identity] == nil, collapsedRailOwners.contains(connection.parent),
                  let parent = startLayout.frames[connection.parent],
                  let child = startLayout.frames[connection.child],
                  let endChild = targetLayout.frames[connection.child],
                  let target = targetConnections[identity], let endpoint = target.points.last else { return connection }
            let a = CGPoint(x: parent.midX, y: parent.midY)
            let b = CGPoint(x: endpoint.x + child.midX - endChild.midX, y: endpoint.y + child.midY - endChild.midY)
            return anchoredConnection(target, parent: a, child: b)
        }
        let structureTween = CanvasStructureTween(from: startStructure, to: targetStructure)
        let alignedStart = structureTween.value(at: 0)
        let startConnections = Dictionary(alignedStart.connections.map {
            (LayoutEdge(parent: $0.parent, child: $0.child), $0)
        }, uniquingKeysWith: { _, last in last })
        // Every interpolated control point lies inside this union of endpoint
        // control hulls. 64pt covers the full clamped taper, hand-drawn wobble
        // and painted stroke margin, even when the curve's tight box changes.
        let edgeEnvelopes = edges.enumerated().map { ordinal, edge in
            let from = startConnections[edge.identity]?.bounds ?? edge.bounds
            let to = targetConnections[edge.identity]?.bounds ?? edge.bounds
            return (ordinal, from.union(to).union(edge.bounds).insetBy(dx: -64, dy: -64))
        }
        let finiteEdgeEnvelopes = edgeEnvelopes.allSatisfy { isFinitePaintRect($0.1) }
        // The tween retains this exact target sequence at every progress value.
        // Admit only a complete accepted sequence; malformed or filtered scenes
        // continue through the existing per-frame construction and validation.
        var canRetainEdgeMembership = finiteEdgeEnvelopes &&
            edges.count == targetStructure.connections.count &&
            alignedStart.connections.count == targetStructure.connections.count
        if canRetainEdgeMembership {
            for ordinal in edges.indices {
                let start = alignedStart.connections[ordinal]
                let target = targetStructure.connections[ordinal]
                let identity = edges[ordinal].identity
                guard identity == LayoutEdge(parent: target.parent, child: target.child),
                      identity == LayoutEdge(parent: start.parent, child: start.child),
                      start.kind == target.kind, start.points.count == target.points.count,
                      start.points.count >= 2,
                      Self.finiteMotionPoints(start.points), Self.finiteMotionPoints(target.points),
                      isFinitePaintRect(start.bounds.insetBy(dx: -64, dy: -64)),
                      isFinitePaintRect(target.bounds.insetBy(dx: -64, dy: -64)) else {
                    canRetainEdgeMembership = false
                    break
                }
            }
        }
        let retainedEdgeEnvelopes = canRetainEdgeMembership ? edgeEnvelopes.map { $0.1 } : nil
        let startDecorations = Dictionary(zip(decorationIDs, alignedStart.decorations), uniquingKeysWith: { _, last in last })
        let decorationEnvelopes = decorations.enumerated().map { ordinal, decoration in
            let source = startDecorations[decoration.identity].flatMap {
                canvasDecoration($0, identity: decoration.identity, color: decoration.color, label: decoration.label)
            }?.bounds ?? decoration.bounds
            return (ordinal, source.union(decoration.bounds))
        }
        let nodeEnvelopes = targetNodes.map { id, node in
            let source = startLayout.frames[id] ?? node.frame
            let target = node.frame.union(collapseRect(node))
            return (id, source.union(previousPaintBounds[id] ?? source).union(target).insetBy(dx: -24, dy: -24))
        }
        let paintEnvelopes = targetNodes.map { id, node in
            let target = nodePaintBounds[id] ?? node.frame
            let source = previousPaintBounds[id] ?? startLayout.frames[id] ?? target
            return (id, source.union(target).union(startLayout.frames[id] ?? target).insetBy(dx: -24, dy: -24))
        }
        var startBadges: [UUID: CGFloat] = [:]
        var targetBadges: [UUID: CGFloat] = [:]
        for (id, node) in targetNodes where !node.topic.children.isEmpty {
            let start = previousBadgeFractions[id] ?? (node.topic.collapsed ? 1 : 0)
            let target: CGFloat = node.topic.collapsed ? 1 : 0
            if abs(start - target) > 0.000_001 { startBadges[id] = start; targetBadges[id] = target }
        }
        let motion = SceneMotion(
            sheet: effectiveSheet, tween: tween,
            structureTween: structureTween,
            targetStructure: targetStructure, terminal: TerminalRenderState(self), decorationIDs: decorationIDs,
            nodeTemplates: targetNodes.values.sorted { (nodePaintRanks[$0.topic.id] ?? 0) < (nodePaintRanks[$1.topic.id] ?? 0) }
                .map { NodeMotionTemplate(node: $0, targetFrame: $0.frame, targetOutline: $0.outline) },
            widthChangingNodeIDs: targetLayout.frames.compactMap { id, frame in
                startLayout.frames[id]?.width != frame.width ? id : nil
            },
            edgeTemplates: edges, edgeEnvelopeIDs: edges.map(\.identity),
            edgeEnvelopeIndex: finiteEdgeEnvelopes ? CanvasSpatialIndex(edgeEnvelopes) : nil,
            retainedEdgeEnvelopes: retainedEdgeEnvelopes,
            decorationEnvelopeIDs: decorations.map(\.identity),
            decorationEnvelopeIndex: decorationEnvelopes.allSatisfy { isFinitePaintRect($0.1) } ? CanvasSpatialIndex(decorationEnvelopes) : nil,
            nodeEnvelopeIndex: CanvasSpatialIndex(nodeEnvelopes),
            paintEnvelopeIndex: CanvasSpatialIndex(paintEnvelopes),
            targetLayout: targetLayout,
            startAnnotations: previousAnnotations,
            targetAnnotations: targetAnnotations,
            startBoundaryBounds: previousBoundaryBounds,
            targetBoundaryBounds: boundaryBounds,
            startSummaryBounds: previousSummaryBounds,
            targetSummaryBounds: summaryBounds,
            startRelations: previousRelations,
            targetRelations: relationCurves,
            fixedBounds: previousBounds.union(worldBounds),
            targetBounds: worldBounds,
            startNodeOpacity: startNodeOpacity, startEdgeOpacity: startEdgeOpacity,
            startDecorationOpacity: startDecorationOpacity,
            startBadgeFractions: startBadges, targetBadgeFractions: targetBadges,
            retiring: retiring, retiringEdges: exitingEdges, retiringDecorations: exitingDecorations,
            began: began, duration: CanvasTokens.Motion.reflowDuration
        )
        sceneMotion = motion
        retiringNodes = retiring.map(\.presented)
        retiringEdges = exitingEdges.map(\.presented)
        sampleReflow(at: began)
        startAnimationLink()
    }

    // Pure value ordering must not inherit the view's MainActor isolation:
    // an actor-isolated sort closure otherwise checks its executor per compare.
    nonisolated private static func sortOverviewRectangles(_ rectangles: inout [CGRect]) {
        rectangles.sort { left, right in
            let leftY = left.origin.y, rightY = right.origin.y
            return leftY == rightY ? left.origin.x < right.origin.x : leftY > rightY
        }
    }

    // Overview arrays require stored nonnegative sizes. Reading the stored
    // fields avoids repeated CGRectGetMin/Max/Width calls in this hot path;
    // for this validated domain, origin is exactly the rectangle's minimum.
    @inline(__always) private func isFiniteOverviewRect(_ rect: CGRect) -> Bool {
        let origin = rect.origin, size = rect.size
        return origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite &&
            size.width >= 0 && size.height >= 0 &&
            (origin.x + size.width).isFinite && (origin.y + size.height).isFinite
    }

    private func isFinitePaintRect(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite &&
            rect.maxX.isFinite && rect.maxY.isFinite && rect.width.isFinite && rect.height.isFinite
    }

    private func anchoredConnection(_ target: StructureConnection, parent: CGPoint, child: CGPoint) -> StructureConnection {
        let source = StructureConnection(parent: target.parent, child: target.child,
            points: [parent, child], kind: .polyline, skeleton: target.skeleton)
        return CanvasStructureTween(from: StructureScene(connections: [source]),
            to: StructureScene(connections: [target])).value(at: 0).connections.first ?? target
    }

    private func decorationIdentities(_ items: [StructureDecoration]) -> [CanvasDecorationID] {
        var counts: [CanvasDecorationID: Int] = [:]
        return items.map { item in
            let group = CanvasDecorationID(owner: item.owner, kind: item.kind.rawValue, ordinal: 0)
            let ordinal = counts[group, default: 0]
            counts[group] = ordinal + 1
            return CanvasDecorationID(owner: item.owner, kind: item.kind.rawValue, ordinal: ordinal)
        }
    }

    func canvasDecoration(_ geometry: StructureDecoration, identity: CanvasDecorationID,
                                  color: NSColor, label: NSAttributedString?) -> CanvasDecoration? {
        let path = geometry.path
        var bounds = geometry.bounds
        if let label, geometry.rect == nil, let point = geometry.points.last {
            let size = label.size()
            bounds = bounds.union(CGRect(x: point.x + 5, y: point.y + 5, width: size.width, height: size.height))
        }
        guard !bounds.isNull, !bounds.isInfinite,
              bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.maxX.isFinite, bounds.maxY.isFinite else { return nil }
        return CanvasDecoration(identity: identity, geometry: geometry, kind: geometry.kind,
            path: path, bounds: bounds.insetBy(dx: -8, dy: -8), rect: geometry.rect, color: color, label: label)
    }

    /// Rebuild render geometry from a cached layout. No layout solving,
    /// annotation placement, document mutation or image decoding occurs per frame.
    func applyScene(_ sheet: Sheet, layout: LayoutResult, placements: AnnotationPlacements,
                            moving: Bool, relations: [UUID: CanvasCurve]? = nil,
                            structure: StructureScene? = nil,
                            boundaryBoundsOverride: [UUID: CGRect]? = nil,
                            summaryBoundsOverride: [UUID: CGRect]? = nil) {
        let profilesMotion = moving && snapshotMotionTime != nil
        var phaseStarted = profilesMotion ? CACurrentMediaTime() : 0
        func recordPhase(_ name: String) {
            guard profilesMotion else { return }
            let now = CACurrentMediaTime()
            reflowPhaseMilliseconds[name] = (now - phaseStarted) * 1_000
            phaseStarted = now
        }
        let previousFrames = moving ? (presentationLayout?.frames ?? [:]) : [:]
        let retainedEdgeEnvelopes = moving ? sceneMotion?.retainedEdgeEnvelopes : nil
        overviewGeneration &+= 1
        invalidateOverviewRaster()
        overviewPathBounds = .null
        if !moving {
            nodes.removeAll(keepingCapacity: true)
            nodePaintRanks.removeAll(keepingCapacity: true)
            reversedSiblingOrder = layout.reversedSiblingOrder
        }
        if retainedEdgeEnvelopes == nil { edges.removeAll(keepingCapacity: true) }
        decorations.removeAll(keepingCapacity: true)
        structurePath = CGMutablePath()
        overviewEdgePath = CGMutablePath()
        overviewCellPath = CGMutablePath()
        if !moving { textCache.removeAll(keepingCapacity: true) }
        // Widths can interpolate; invalidate only changed wrap widths on a
        // presentation frame, retaining stable title measurements while panning.
        if moving {
            for id in sceneMotion?.widthChangingNodeIDs ?? [] where previousFrames[id]?.width != layout.frames[id]?.width {
                textMeasureCache.removeValue(forKey: id)
            }
        } else { textMeasureCache.removeAll(keepingCapacity: true) }
        worldBounds = moving ? (sceneMotion?.fixedBounds ?? .null) : .null
        minimapPath = CGMutablePath()
        overviewNodeRects.removeAll(keepingCapacity: true)
        overviewNodeRects.reserveCapacity(layout.frames.count)
        overviewNodeRectsValid = true
        overviewNodeRectsSorted = false
        if !moving { updatePalette() }
        recordPhase("sceneReset")
        if moving, let motion = sceneMotion {
            // Membership, topic metadata and paint ranks are fixed during a
            // reflow. Reuse exact authored silhouettes for translations; size
            // changes still rebuild the shape so clamped radii remain correct.
            var translatedNodes = 0, reusedNodes = 0, rebuiltNodes = 0
            for template in motion.nodeTemplates {
                let node = template.node
                guard let frame = layout.frames[node.topic.id] else { continue }
                let outline: CGPath
                let offset: CGPoint
                let translation = CGPoint(x: frame.minX - template.targetFrame.minX, y: frame.minY - template.targetFrame.minY)
                if frame == template.targetFrame {
                    outline = template.targetOutline; offset = .zero; reusedNodes += 1
                } else if frame.size == template.targetFrame.size, translation.x.isFinite, translation.y.isFinite {
                    // Keep the exact transform, materializing a CGPath only for
                    // actual drawing/hit testing, rather than every hidden node.
                    outline = template.targetOutline; offset = translation; translatedNodes += 1
                } else {
                    outline = nodePath(frame, shape: effectiveShape(for: node.topic, depth: node.depth)); offset = .zero; rebuiltNodes += 1
                }
                // Topic metadata and dictionary membership stay fixed. Only
                // these small presentation fields change on a display tick.
                node.frame = frame; node.outline = outline; node.outlineOffset = offset
                overviewNodeRects.append(frame)
                overviewNodeRectsValid = overviewNodeRectsValid && isFiniteOverviewRect(frame)
            }
            minimapPath.addRects(overviewNodeRects)
            if profilesMotion {
                reflowPhaseMilliseconds["translatedNodes"] = Double(translatedNodes)
                reflowPhaseMilliseconds["reusedNodes"] = Double(reusedNodes)
                reflowPhaseMilliseconds["rebuiltNodes"] = Double(rebuiltNodes)
            }
        } else {
        var stack: [(Topic, Int, Int, UUID?, Skeleton)] = [(sheet.root, 0, 0, nil, sheet.skeleton)]
        for (i, topic) in sheet.floating.enumerated() { stack.append((topic, 0, i+1, nil, .right)) }
        while let (topic, depth, branch, parent, inherited) = stack.popLast() {
            guard let frame = layout.frames[topic.id] else { continue }
            let skeleton = layout.resolvedSkeletons[topic.id] ?? topic.skeleton ?? inherited
            nodePaintRanks[topic.id] = nodePaintRanks.count
            nodes[topic.id] = CanvasNode(topic: topic, depth: depth, branch: branch, parent: parent, frame: frame, skeleton: skeleton, outline: nodePath(frame, shape: effectiveShape(for: topic, depth: depth)))
            worldBounds = worldBounds.union(frame)
            minimapPath.addRect(frame)
            overviewNodeRects.append(frame)
            overviewNodeRectsValid = overviewNodeRectsValid && isFiniteOverviewRect(frame)
            if !topic.collapsed {
                for (i, child) in topic.children.enumerated().reversed() {
                    let childMode: Skeleton
                    if let resolved = layout.resolvedSkeletons[child.id] {
                        // Manual positions may cross the parent's axis. The solver's
                        // original branch assignment remains the source of truth.
                        childMode = resolved
                    } else {
                        // Compatibility for layouts constructed without mode metadata.
                        switch skeleton {
                        case .mindmap, .clockwise, .counterclockwise:
                            childMode = (layout.frames[child.id]?.midX ?? frame.midX) >= frame.midX ? .right : .left
                        case .timelineHorizontal:
                            childMode = i.isMultiple(of: 2) ? .organization : .organizationUp
                        case .timelineHorizontalUp: childMode = .organizationUp
                        case .timelineHorizontalDown, .matrix: childMode = .organization
                        case .matrixColumn: childMode = .right
                        case .fishboneLeft: childMode = .right
                        case .fishboneRight: childMode = .left
                        case .timelineVertical:
                            childMode = i.isMultiple(of: 2) ? .right : .left
                        default:
                            childMode = skeleton
                        }
                    }
                    stack.append((child, depth+1, depth == 0 ? i : branch, topic.id, childMode))
                }
            }
        }
        }
        recordPhase("nodeGeometry")
        // Keep the original winding path and node paint/hit order untouched.
        // Ordering this separate rectangle array reduces native scan conversion
        // work; its build cost remains part of the production scene update.
        if overviewNodeRectsValid, overviewNodeRects.count == nodes.count, overviewNodeRects.count >= 256 {
            Self.sortOverviewRectangles(&overviewNodeRects)
            overviewNodeRectsSorted = true
        }
        recordPhase("overviewSort")
        updateAnnotations(sheet, placements: placements, reusingText: moving)
        if moving { updateMovingAccessories(from: previousFrames) }
        else { updateAccessories(); searchRevision = -1 }

        // Keep decoded images across unrelated edits. Invalidate only sources
        // that changed or left the visible tree; never flush the whole cache
        // while drawing a frame containing many images.
        if !moving {
        let staleImages = imageSources.keys.filter { imageSources[$0] != nodes[$0]?.topic.image }
        for id in staleImages {
            images.removeObject(forKey: id as NSUUID)
            imageSources.removeValue(forKey: id)
            failedImages.remove(id)
        }

        topicNumbers.removeAll(keepingCapacity: true)
        taskProgress.removeAll(keepingCapacity: true)
        taskRollupCounts.removeAll(keepingCapacity: true)
        descendantCounts.removeAll(keepingCapacity: true)
        usedSheetMarkers.removeAll(keepingCapacity: true)
        var seenMarkers = Set<String>()
        let numberingFormat = sheet.numberingStyle?.lowercased() ?? "decimal"
        func formatNumberToken(_ index: Int, depth: Int) -> String {
            let n = index + 1
            if numberingFormat.contains("alpha") || numberingFormat.hasPrefix("a") {
                let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
                let base = String(letters[(n - 1) % 26])
                return depth > 1 ? base.lowercased() : base
            }
            if numberingFormat.contains("roman") || numberingFormat.hasPrefix("i") {
                let values = [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")]
                var rem = n, out = ""
                for (v, sym) in values { while rem >= v { out += sym; rem -= v } }
                return depth > 1 ? out.lowercased() : out
            }
            return String(n)
        }
        var ordered: [Topic] = []
        ordered.reserveCapacity(nodes.count)
        var pending: [(Topic, String, Int)] = [(sheet.root, "", 0)]
        pending.append(contentsOf: sheet.floating.map { ($0, "", 1) })
        while let (topic, number, depth) = pending.popLast() {
            ordered.append(topic)
            for m in topic.markers where seenMarkers.insert(m).inserted {
                usedSheetMarkers.append(m)
            }
            if sheet.options.numbering, !number.isEmpty { topicNumbers[topic.id] = number }
            for (index, child) in topic.children.enumerated().reversed() {
                let token = formatNumberToken(index, depth: depth + 1)
                let childNumber = sheet.options.numbering
                    ? (number.isEmpty ? token : number + "." + token)
                    : ""
                pending.append((child, childNumber, depth + 1))
            }
        }
        var totals: [UUID: (sum: Int, count: Int, done: Int)] = [:]
        totals.reserveCapacity(ordered.count)
        for topic in ordered.reversed() {
            descendantCounts[topic.id] = topic.children.reduce(topic.children.count) {
                $0 + (descendantCounts[$1.id] ?? 0)
            }
            var sum = 0, count = 0, done = 0
            for child in topic.children {
                if let value = totals[child.id] {
                    sum += value.sum
                    count += value.count
                    done += value.done
                }
            }
            if count == 0, let task = topic.task {
                let p = max(0, min(100, task.progress))
                sum = p
                count = 1
                done = p >= 100 ? 1 : 0
            }
            if count > 0 {
                taskProgress[topic.id] = sum / count
                taskRollupCounts[topic.id] = (done: done, total: count)
            }
            totals[topic.id] = (sum, count, done)
        }
        }
        recordPhase("accessories")
        // Motion indexes conservatively enclose the complete path between
        // endpoints. Repacking two R-trees per tick adds no hit-test precision;
        // exact topic/paint rectangles still decide every candidate below.
        if moving, let motion = sceneMotion { nodeIndex = motion.nodeEnvelopeIndex }
        else {
            nodeIndex = CanvasSpatialIndex(nodes.map { id, node in
                (id, node.frame.insetBy(dx: -22, dy: -22).union(collapseRect(node).insetBy(dx: -3, dy: -3)))
            })
        }
        if moving, let motion = sceneMotion { nodePaintIndex = motion.paintEnvelopeIndex }
        else {
            nodePaintBounds = nodes.mapValues { paintBounds(for: $0) }
            nodePaintIndex = CanvasSpatialIndex(nodePaintBounds.map { ($0.key, $0.value) })
        }
        if !moving { for rect in nodePaintBounds.values { worldBounds = worldBounds.union(rect) } }
        recordPhase("nodeIndexes")
        // The Core scene is the single source of structural geometry for canvas,
        // export and presentation. In particular, never turn a fishbone rib,
        // organization bus, bracket, or timeline tick into a generic curve.
        let scene = structure ?? StructureGeometry.compute(sheet, layout: layout)
        structureScene = scene
        recordPhase("structureGeometry")
        // Retain only the two immutable arrays once. Repeatedly unwrapping the
        // large SceneMotion value in this loop needlessly retains all its maps.
        let edgeTemplates = moving ? (sceneMotion?.edgeTemplates ?? []) : []
        let edgeEnvelopeIDs = moving ? (sceneMotion?.edgeEnvelopeIDs ?? []) : []
        var edgeOrderMatches = true
        if let envelopes = retainedEdgeEnvelopes,
           envelopes.count == scene.connections.count, edgeTemplates.count == scene.connections.count {
            // Membership and ordinal identity were validated once for this tween.
            // Keep the array and its objects; resolve current culling hulls only
            // when a detailed draw actually considers an edge.
            edges = edgeTemplates
            for ordinal in edges.indices {
                let edge = edges[ordinal], connection = scene.connections[ordinal]
                edge.path = nil
                edge.geometry = connection
                edge.bounds = envelopes[ordinal]
                edge.currentBoundsPending = true
                edge.strokeBounds = []
                edge.parentAnchor = connection.points.first
                edge.childAnchor = connection.points.last
            }
        } else {
            if retainedEdgeEnvelopes != nil { edges.removeAll(keepingCapacity: true) }
            edges.reserveCapacity(scene.connections.count)
            for connection in scene.connections {
                guard connection.points.count >= 2 else { continue }
                let identity = LayoutEdge(parent: connection.parent, child: connection.child)
                let edge: CanvasEdge
                if moving, edges.count < edgeTemplates.count,
                   edgeTemplates[edges.count].identity == identity {
                    // Overview and offscreen connections need their raw geometry,
                    // not thousands of unused styled CGPaths. Exact paths are made
                    // by the actual draw consumer and frozen before retirement.
                    edge = edgeTemplates[edges.count]
                    edge.path = nil
                    edge.geometry = connection
                    edge.bounds = connection.bounds.insetBy(dx: -64, dy: -64)
                    edge.currentBoundsPending = false
                    edge.strokeBounds = []
                    edge.parentAnchor = connection.points.first
                    edge.childAnchor = connection.points.last
                } else {
                    guard let child = nodes[connection.child] else { continue }
                    let style = child.topic.style
                    let useTapered = effectiveTapered(for: child.topic, depth: child.depth, sheet: sheet, skeleton: connection.skeleton)
                    let inTreeTable = layout.isInsideTreeTable(child.topic.id)
                    let underlineMaxY: CGFloat? = (!inTreeTable && effectiveShape(for: child.topic, depth: child.depth).contains("underline"))
                        ? child.frame.maxY : nil
                    let path = connectionPath(connection, style: style, tapered: useTapered, underlineChildMaxY: underlineMaxY)
                    let padding = max(10, min(32, CGFloat(style.lineWidth) * 2.5))
                    let bounds = path.isEmpty ? .null : path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
                    let strokeBounds: [CGRect] = !moving && !useTapered && !path.isEmpty && max(bounds.width, bounds.height) > 512
                        ? strokePrecisionBounds(for: path, padding: padding) : []
                    edge = CanvasEdge(identity: identity, path: path, bounds: bounds, branch: child.branch,
                        style: style, isTapered: useTapered, strokeBounds: strokeBounds,
                        parentAnchor: connection.points.first, childAnchor: connection.points.last, geometry: connection)
                }
                guard isFinitePaintRect(edge.bounds) else { continue }
                if moving {
                    edgeOrderMatches = edgeOrderMatches && edges.count < edgeEnvelopeIDs.count && edgeEnvelopeIDs[edges.count] == identity
                }
                edges.append(edge)
                if !moving { worldBounds = worldBounds.union(edge.bounds) }
            }
        }
        recordPhase("edgeDescriptors")
        for edge in edges {
            // Append the identical raw overview elements in accepted edge order.
            // This phase is separate so native path assembly is measured without
            // per-edge clocks or changing any submitted path geometry.
            if let connection = edge.geometry, !connection.suppressesStroke, let first = connection.points.first {
                overviewEdgePath.move(to: first)
                if connection.kind == .cubic, connection.points.count == 4 {
                    overviewEdgePath.addCurve(to: connection.points[3], control1: connection.points[1], control2: connection.points[2])
                } else {
                    for point in connection.points.dropFirst() { overviewEdgePath.addLine(to: point) }
                }
            }
        }
        recordPhase("edgeOverviewGeometry")
        if profilesMotion {
            reflowPhaseMilliseconds["edgePaths"] = (reflowPhaseMilliseconds["edgeDescriptors"] ?? 0) +
                (reflowPhaseMilliseconds["edgeOverviewGeometry"] ?? 0)
        }
        if moving, let motion = sceneMotion, let prepared = motion.edgeEnvelopeIndex,
           edgeOrderMatches, edges.count == motion.edgeEnvelopeIDs.count {
            edgeIndex = prepared
        } else { edgeIndex = CanvasSpatialIndex(edges.enumerated().map { ($0.offset, $0.element.bounds) }) }
        recordPhase("edgeIndex")
        decorations.reserveCapacity(scene.decorations.count)
        var decorationOrderMatches = true
        let identities = moving ? (sceneMotion?.decorationIDs ?? decorationIdentities(scene.decorations))
            : decorationIdentities(scene.decorations)
        for (identity, decoration) in zip(identities, scene.decorations) {
            guard let owner = nodes[decoration.owner] else { continue }
            let color = owner.topic.id == rootID ? ink : (NSColor.canvasHex(owner.topic.style.branchColor) ?? NSColor.canvasHex(owner.topic.style.border) ?? branchColor(owner.branch))
            let label: NSAttributedString? = decoration.title.flatMap { title in
                guard !title.isEmpty else { return nil }
                return NSAttributedString(string: title, attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: ink.withAlphaComponent(0.78)
                ])
            }
            guard let rendered = canvasDecoration(decoration, identity: identity, color: color, label: label) else { continue }
            if moving, let motion = sceneMotion {
                decorationOrderMatches = decorationOrderMatches && decorations.count < motion.decorationEnvelopeIDs.count && motion.decorationEnvelopeIDs[decorations.count] == identity
            }
            decorations.append(rendered)
            if !moving { worldBounds = worldBounds.union(rendered.bounds) }
            // A combined overview path cannot encode individual fade values.
            // Transitional rails/cells are drawn separately at their real alpha.
            if !moving || sceneMotion?.startDecorationOpacity[identity] == nil {
                if decoration.kind == .matrixCell || decoration.kind == .matrixHeader { overviewCellPath.addPath(rendered.path) }
                else { structurePath.addPath(rendered.path) }
            }
        }
        recordPhase("decorationPaths")
        if moving, let motion = sceneMotion, let prepared = motion.decorationEnvelopeIndex,
           decorationOrderMatches, decorations.count == motion.decorationEnvelopeIDs.count {
            decorationIndex = prepared
        } else { decorationIndex = CanvasSpatialIndex(decorations.enumerated().map { ($0.offset, $0.element.bounds) }) }
        recordPhase("decorationIndex")
        boundaryBounds = boundaryBoundsOverride ?? Dictionary(sheet.boundaries.map { ($0.id, subtreeBounds($0.topics)) }, uniquingKeysWith: { _, last in last })
        summaryBounds = summaryBoundsOverride ?? Dictionary(sheet.summaries.map { ($0.id, subtreeBounds($0.topics)) }, uniquingKeysWith: { _, last in last })
        boundaryPaintBounds.removeAll(keepingCapacity: true)
        for boundary in sheet.boundaries {
            let raw = boundaryBounds[boundary.id] ?? .null
            guard !raw.isNull else { continue }
            let box = AnnotationLayout.boundaryBox(for: raw)
            let pill = boundaryTitlePillRect(for: boundary, box: box)
            let painted = paintBoundsForBoundary(box, label: pill ?? boundaryLabels[boundary.id]?.rect)
            boundaryPaintBounds[boundary.id] = painted
            if !moving { worldBounds = worldBounds.union(painted) }
        }
        summaryPaintBounds.removeAll(keepingCapacity: true)
        let rootMidX = nodes[sheet.root.id]?.frame.midX ?? 0
        for summary in sheet.summaries {
            let raw = summaryBounds[summary.id] ?? .null
            guard !raw.isNull else { continue }
            if let label = summaryLabels[summary.id] {
                let connector = summaryConnector(from: raw, to: label.rect, rootMidX: rootMidX)
                if !connector.isEmpty { summaryConnectors[summary.id] = connector }
            }
            let painted = paintBoundsForSummary(raw, label: summaryLabels[summary.id]?.rect,
                                                connector: summaryConnectors[summary.id], rootMidX: rootMidX)
            summaryPaintBounds[summary.id] = painted
            if !moving { worldBounds = worldBounds.union(painted) }
        }
        relationCurves.removeAll(keepingCapacity: true)
        relationshipPaintBounds.removeAll(keepingCapacity: true)
        for relation in sheet.relationships {
            guard let a = nodes[relation.source]?.frame, let b = nodes[relation.target]?.frame else { continue }
            let curve: CanvasCurve
            if let interpolated = relations?[relation.id] { curve = interpolated }
            else {
                let base = relationshipCurve(a, b, source: relation.source, target: relation.target, title: relation.title)
                curve = CanvasCurve(a: base.a, b: base.b, c1: relation.control1 ?? base.c1, c2: relation.control2 ?? base.c2)
            }
            relationCurves[relation.id] = curve
            let isStraight = relation.lineShape?.lowercased() == "straight"
            let painted = paintBounds(for: curve, title: relation.title, isStraight: isStraight)
            relationshipPaintBounds[relation.id] = painted
            if !moving { worldBounds = worldBounds.union(painted) }
        }
        if let activeRelation, relationCurves[activeRelation] == nil { self.activeRelation = nil }
        recordPhase("relationships")
        // A moving scene uses vector overview drawing; its raster extent is
        // needed only after the exact terminal geometry is installed.
        if !moving {
            for path in [overviewCellPath, overviewEdgePath, structurePath] where !path.isEmpty {
                overviewPathBounds = overviewPathBounds.union(path.boundingBoxOfPath)
            }
        }
        presentationLayout = layout
        recordPhase("annotationBounds")
    }
}
