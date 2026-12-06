import Foundation
import AppKit
import CoreGraphics
import MarginCore

// MARK: - Canvas-Specific Atomic Store Extensions (`MarginWorkspaceStore`)

@MainActor
extension MarginWorkspaceStore {

    /// Builds complete world-coordinate rects for ALL nodes across current scope, collapsed subtrees,
    /// unfocused branches, and nested Child MindMaps when solidifying an auto-layout into `.freeform`:
    /// - Currently visible cards preserve their exact on-screen coordinates (`0.0pt` shift);
    /// - Collapsed or out-of-focus cards receive deterministic expanded full-tree coordinates (`0.0pt` shift upon expand).
    private func buildMaterializedRectsForFreeform(
        from style: MindMapLayoutStyle,
        dragOverrides: [String: CGPoint] = [:]
    ) -> (visibleSnapshot: MindMapCanvasSnapshot, allNodeRects: [String: CGRect]) {
        let visibleSnap = AdvancedMindMapLayoutEngine.buildSnapshot(
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            layoutStyle: style,
            activeChildMindMapOwnerID: activeChildMindMapOwnerID,
            focusedRootNodeID: focusedBranchNodeID,
            dragOverrides: dragOverrides
        )
        var mergedRects = visibleSnap.nodeRects
        guard mergedRects.count < nodes.count else {
            return (visibleSnap, mergedRects)
        }

        let lockedVisibleIDs = Set(mergedRects.keys)
        let expandedNodes: [MindMapNode] = nodes.map { n in
            guard n.isCollapsed else { return n }
            var copy = n
            copy.isCollapsed = false
            return copy
        }

        var childrenByParent: [String: [MindMapNode]] = [:]
        for n in nodes {
            if let pid = n.parentID {
                childrenByParent[pid, default: []].append(n)
            }
        }

        let subtreeSafetyGap: CGFloat = 16
        let unfocusedSafetyGap: CGFloat = 48

        func rectsConflict(_ a: CGRect, _ b: CGRect, gap: CGFloat) -> Bool {
            let expandedB = b.insetBy(dx: -gap, dy: -gap)
            return a.intersects(expandedB)
        }

        func groupConflicts(_ group: [CGRect], with occupied: [CGRect], gap: CGFloat) -> Bool {
            for r in group {
                for occ in occupied where rectsConflict(r, occ, gap: gap) {
                    return true
                }
            }
            return false
        }

        func unionRect(of rects: [CGRect]) -> CGRect? {
            guard let first = rects.first else { return nil }
            return rects.dropFirst().reduce(first) { $0.union($1) }
        }

        func collectSameScopeDescendants(rootID: String, scopeOwner: String?) -> [String] {
            var result: [String] = []
            var visited: Set<String> = [rootID]
            var queue: [String] = [rootID]
            var head = 0
            while head < queue.count {
                let cur = queue[head]
                head += 1
                let kids = (childrenByParent[cur] ?? []).sorted {
                    if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.id < $1.id
                }
                for k in kids where k.childMindMapOwnerID == scopeOwner && !visited.contains(k.id) {
                    visited.insert(k.id)
                    result.append(k.id)
                    if !(k.hasChildMindMap && scopeOwner != k.id) {
                        queue.append(k.id)
                    }
                }
            }
            return result
        }

        func resolveSubtreeShift(
            candidateRects: [CGRect],
            occupied: [CGRect],
            anchorRect: CGRect,
            layoutCenter: CGPoint,
            style: MindMapLayoutStyle
        ) -> CGPoint {
            guard !candidateRects.isEmpty, !occupied.isEmpty else { return .zero }
            guard groupConflicts(candidateRects, with: occupied, gap: subtreeSafetyGap) else { return .zero }

            switch style {
            case .treeDown:
                var dx: CGFloat = 0
                var guardSteps = 0
                while guardSteps < occupied.count + 8 {
                    guardSteps += 1
                    var maxPush: CGFloat = 0
                    for r in candidateRects {
                        let shifted = r.offsetBy(dx: dx, dy: 0)
                        for occ in occupied where rectsConflict(shifted, occ, gap: subtreeSafetyGap) {
                            let needed = ceil((occ.maxX + subtreeSafetyGap) - r.minX)
                            if needed > dx {
                                maxPush = max(maxPush, needed - dx)
                            }
                        }
                    }
                    if maxPush <= 0 { break }
                    dx += maxPush
                }
                return CGPoint(x: dx, y: 0)

            case .radial:
                let vx = anchorRect.midX - layoutCenter.x
                let vy = anchorRect.midY - layoutCenter.y
                let norm = hypot(vx, vy)
                let ux = norm > 1.0 ? (vx / norm) : 1.0
                let uy = norm > 1.0 ? (vy / norm) : 0.0
                var stepDist: CGFloat = 16
                while stepDist <= 32768 {
                    let dx = round(ux * stepDist)
                    let dy = round(uy * stepDist)
                    let shifted = candidateRects.map { $0.offsetBy(dx: dx, dy: dy) }
                    if !groupConflicts(shifted, with: occupied, gap: subtreeSafetyGap) {
                        return CGPoint(x: dx, y: dy)
                    }
                    stepDist += 16
                }
                if let occBounds = unionRect(of: occupied), let candBounds = unionRect(of: candidateRects) {
                    return CGPoint(x: ceil(occBounds.maxX + subtreeSafetyGap - candBounds.minX), y: 0)
                }
                return .zero

            case .treeRight, .framework, .freeform:
                var dy: CGFloat = 0
                var guardSteps = 0
                while guardSteps < occupied.count + 8 {
                    guardSteps += 1
                    var maxPush: CGFloat = 0
                    for r in candidateRects {
                        let shifted = r.offsetBy(dx: 0, dy: dy)
                        for occ in occupied where rectsConflict(shifted, occ, gap: subtreeSafetyGap) {
                            let needed = ceil((occ.maxY + subtreeSafetyGap) - r.minY)
                            if needed > dy {
                                maxPush = max(maxPush, needed - dy)
                            }
                        }
                    }
                    if maxPush <= 0 { break }
                    dy += maxPush
                }
                return CGPoint(x: 0, y: dy)
            }
        }

        func nudgeIndividualRectIfNeeded(
            _ rect: CGRect,
            occupied: [CGRect],
            style: MindMapLayoutStyle,
            layoutCenter: CGPoint
        ) -> CGRect {
            let base = CGRect(x: round(rect.origin.x), y: round(rect.origin.y), width: rect.size.width, height: rect.size.height)
            guard occupied.contains(where: { $0.intersects(base.insetBy(dx: -2, dy: -2)) }) else {
                return base
            }
            if style == .radial {
                let vx = base.midX - layoutCenter.x
                let vy = base.midY - layoutCenter.y
                let norm = hypot(vx, vy)
                let ux = norm > 1.0 ? (vx / norm) : 1.0
                let uy = norm > 1.0 ? (vy / norm) : 0.0
                var stepDist: CGFloat = 16
                while stepDist <= 32768 {
                    let cand = CGRect(
                        x: round(base.origin.x + ux * stepDist),
                        y: round(base.origin.y + uy * stepDist),
                        width: base.width,
                        height: base.height
                    )
                    if !occupied.contains(where: { $0.intersects(cand.insetBy(dx: -subtreeSafetyGap, dy: -subtreeSafetyGap)) }) {
                        return cand
                    }
                    stepDist += 16
                }
            }
            var cur = base
            var guardSteps = 0
            while guardSteps < occupied.count + 32 {
                guardSteps += 1
                guard let hit = occupied.first(where: { $0.intersects(cur.insetBy(dx: -2, dy: -2)) }) else {
                    break
                }
                if style == .treeDown {
                    cur.origin.x = ceil(hit.maxX + subtreeSafetyGap)
                } else {
                    cur.origin.y = ceil(hit.maxY + subtreeSafetyGap)
                }
            }
            return cur
        }

        var scopes: [String?] = [activeChildMindMapOwnerID]
        if activeChildMindMapOwnerID != nil {
            scopes.append(nil)
        }
        for ownerID in Set(nodes.compactMap(\.childMindMapOwnerID)).sorted() where !scopes.contains(ownerID) {
            scopes.append(ownerID)
        }

        for scopeOwner in scopes {
            let scopedNodeIDs: Set<String> = Set(
                nodes.filter { n in
                    if let ownerID = scopeOwner {
                        return n.id == ownerID || n.childMindMapOwnerID == ownerID
                    } else {
                        return n.childMindMapOwnerID == nil
                    }
                }.map(\.id)
            )
            guard !scopedNodeIDs.isEmpty else { continue }

            var occupiedRects: [CGRect] = scopedNodeIDs.sorted().compactMap { mergedRects[$0] }

            // Category A: Hidden subtrees under already-locked visible collapsed nodes in the active scope
            if scopeOwner == activeChildMindMapOwnerID {
                let refExpandedSnap = AdvancedMindMapLayoutEngine.buildSnapshot(
                    nodes: expandedNodes,
                    frames: frames,
                    crossLinks: crossLinks,
                    layoutStyle: style,
                    activeChildMindMapOwnerID: scopeOwner,
                    focusedRootNodeID: focusedBranchNodeID
                )
                let layoutCenter: CGPoint = {
                    if let rootEntry = visibleSnap.nodeDepths.first(where: { $0.value == 0 }),
                       let rootRect = visibleSnap.nodeRects[rootEntry.key] {
                        return CGPoint(x: rootRect.midX, y: rootRect.midY)
                    }
                    let wb = visibleSnap.worldBounds
                    return CGPoint(x: wb.midX, y: wb.midY)
                }()

                let collapsedParents = visibleSnap.visibleNodes
                    .filter { lockedVisibleIDs.contains($0.id) && $0.isCollapsed }
                    .sorted { lhs, rhs in
                        let rl = mergedRects[lhs.id] ?? .zero
                        let rr = mergedRects[rhs.id] ?? .zero
                        if style == .treeDown {
                            if rl.minX != rr.minX { return rl.minX < rr.minX }
                            if rl.minY != rr.minY { return rl.minY < rr.minY }
                        } else {
                            if rl.minY != rr.minY { return rl.minY < rr.minY }
                            if rl.minX != rr.minX { return rl.minX < rr.minX }
                        }
                        return lhs.id < rhs.id
                    }

                for parentNode in collapsedParents {
                    guard let lockedParentRect = mergedRects[parentNode.id],
                          let refParentRect = refExpandedSnap.nodeRects[parentNode.id] else { continue }
                    let descIDs = collectSameScopeDescendants(rootID: parentNode.id, scopeOwner: scopeOwner)
                        .filter { mergedRects[$0] == nil }
                    guard !descIDs.isEmpty else { continue }

                    let anchorDelta = CGPoint(
                        x: lockedParentRect.midX - refParentRect.midX,
                        y: lockedParentRect.midY - refParentRect.midY
                    )
                    var orderedPairs: [(String, CGRect)] = []
                    for did in descIDs {
                        if let rr = refExpandedSnap.nodeRects[did] {
                            let anchored = CGRect(
                                x: round(rr.origin.x + anchorDelta.x),
                                y: round(rr.origin.y + anchorDelta.y),
                                width: rr.size.width,
                                height: rr.size.height
                            )
                            orderedPairs.append((did, anchored))
                        }
                    }
                    guard !orderedPairs.isEmpty else { continue }

                    let rigidShift = resolveSubtreeShift(
                        candidateRects: orderedPairs.map(\.1),
                        occupied: occupiedRects,
                        anchorRect: lockedParentRect,
                        layoutCenter: layoutCenter,
                        style: style
                    )
                    for (did, baseRect) in orderedPairs {
                        let shifted = CGRect(
                            x: round(baseRect.origin.x + rigidShift.x),
                            y: round(baseRect.origin.y + rigidShift.y),
                            width: baseRect.size.width,
                            height: baseRect.size.height
                        )
                        let safeRect = nudgeIndividualRectIfNeeded(
                            shifted,
                            occupied: occupiedRects,
                            style: style,
                            layoutCenter: layoutCenter
                        )
                        mergedRects[did] = safeRect
                        occupiedRects.append(safeRect)
                    }
                }
            }

            // Category B: Unfocused external nodes (and secondary child-mindmap scopes)
            let fullSnap = AdvancedMindMapLayoutEngine.buildSnapshot(
                nodes: expandedNodes,
                frames: frames,
                crossLinks: crossLinks,
                layoutStyle: style,
                activeChildMindMapOwnerID: scopeOwner,
                focusedRootNodeID: nil
            )

            let anchorTranslation: CGPoint = {
                if scopeOwner == activeChildMindMapOwnerID,
                   let focusID = focusedBranchNodeID,
                   let visibleFocusRect = visibleSnap.nodeRects[focusID],
                   let fullFocusRect = fullSnap.nodeRects[focusID] {
                    return CGPoint(
                        x: visibleFocusRect.minX - fullFocusRect.minX,
                        y: visibleFocusRect.minY - fullFocusRect.minY
                    )
                }
                if let ownerID = scopeOwner,
                   let lockedOwnerRect = mergedRects[ownerID],
                   let fullOwnerRect = fullSnap.nodeRects[ownerID] {
                    return CGPoint(
                        x: lockedOwnerRect.minX - fullOwnerRect.minX,
                        y: lockedOwnerRect.minY - fullOwnerRect.minY
                    )
                }
                return .zero
            }()

            let missingIDs = fullSnap.nodeRects.keys
                .filter { mergedRects[$0] == nil }
                .sorted()
            guard !missingIDs.isEmpty else { continue }

            var translatedPairs: [(String, CGRect)] = []
            translatedPairs.reserveCapacity(missingIDs.count)
            for nid in missingIDs {
                if let r = fullSnap.nodeRects[nid] {
                    translatedPairs.append((
                        nid,
                        CGRect(
                            x: round(r.origin.x + anchorTranslation.x),
                            y: round(r.origin.y + anchorTranslation.y),
                            width: r.size.width,
                            height: r.size.height
                        )
                    ))
                }
            }

            var externalRigidShift: CGPoint = .zero
            if !occupiedRects.isEmpty,
               groupConflicts(translatedPairs.map(\.1), with: occupiedRects, gap: subtreeSafetyGap),
               let occBounds = unionRect(of: occupiedRects),
               let extBounds = unionRect(of: translatedPairs.map(\.1)) {
                let dxCenter = extBounds.midX - occBounds.midX
                let dyCenter = extBounds.midY - occBounds.midY
                if abs(dxCenter) < 1.0 && abs(dyCenter) < 1.0 {
                    if style == .treeDown {
                        externalRigidShift = CGPoint(x: 0, y: floor((occBounds.minY - unfocusedSafetyGap) - extBounds.maxY))
                    } else {
                        externalRigidShift = CGPoint(x: floor((occBounds.minX - unfocusedSafetyGap) - extBounds.maxX), y: 0)
                    }
                } else if abs(dxCenter) >= abs(dyCenter) {
                    if dxCenter <= 0 {
                        externalRigidShift = CGPoint(x: min(0, floor((occBounds.minX - unfocusedSafetyGap) - extBounds.maxX)), y: 0)
                    } else {
                        externalRigidShift = CGPoint(x: max(0, ceil((occBounds.maxX + unfocusedSafetyGap) - extBounds.minX)), y: 0)
                    }
                } else {
                    if dyCenter <= 0 {
                        externalRigidShift = CGPoint(x: 0, y: min(0, floor((occBounds.minY - unfocusedSafetyGap) - extBounds.maxY)))
                    } else {
                        externalRigidShift = CGPoint(x: 0, y: max(0, ceil((occBounds.maxY + unfocusedSafetyGap) - extBounds.minY)))
                    }
                }
            }

            let extCenter: CGPoint = {
                if let occB = unionRect(of: occupiedRects) {
                    return CGPoint(x: occB.midX, y: occB.midY)
                }
                let wb = fullSnap.worldBounds
                return CGPoint(x: wb.midX, y: wb.midY)
            }()

            for (nid, baseRect) in translatedPairs {
                let shifted = CGRect(
                    x: round(baseRect.origin.x + externalRigidShift.x),
                    y: round(baseRect.origin.y + externalRigidShift.y),
                    width: baseRect.size.width,
                    height: baseRect.size.height
                )
                let safeRect = nudgeIndividualRectIfNeeded(
                    shifted,
                    occupied: occupiedRects,
                    style: style,
                    layoutCenter: extCenter
                )
                mergedRects[nid] = safeRect
                occupiedRects.append(safeRect)
            }
        }
        return (visibleSnap, mergedRects)
    }

    /// Atomically updates positions of multiple dragged nodes (e.g. freeform move or frame drag)
    /// in a single SQLite WAL transaction so 120Hz drag-end commit takes < 1.5ms.
    public func commitNodePositions(_ originsByID: [String: CGPoint], switchToFreeformIfNeeded: Bool = false) {
        guard let ss = activeStudySet, !originsByID.isEmpty else { return }
        let localMap = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        guard originsByID.keys.contains(where: { localMap[$0] != nil }) else { return }

        let needsMaterializeFreeform = switchToFreeformIfNeeded && ss.layoutStyle != .freeform
        let materializedRects: [String: CGRect]? = needsMaterializeFreeform
            ? buildMaterializedRectsForFreeform(from: ss.layoutStyle, dragOverrides: originsByID).allNodeRects
            : nil

        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "移动脑图卡片")
        let now = Date()

        try? database.inTransaction {
            if needsMaterializeFreeform, var updatedSS = activeStudySet {
                updatedSS.layoutStyle = .freeform
                updatedSS.updatedAt = now
                try database.upsertStudySet(updatedSS)
                activeStudySet = updatedSS
                if let idx = studySets.firstIndex(where: { $0.id == updatedSS.id }) {
                    studySets[idx] = updatedSS
                }
                for var n in nodes {
                    if let pt = originsByID[n.id] {
                        n.x = Double(round(pt.x))
                        n.y = Double(round(pt.y))
                        if let snapRect = materializedRects?[n.id] {
                            n.width = Double(snapRect.size.width)
                            n.height = Double(snapRect.size.height)
                        }
                        n.updatedAt = now
                        try database.upsertNode(n)
                    } else if let snapRect = materializedRects?[n.id] {
                        n.x = Double(round(snapRect.origin.x))
                        n.y = Double(round(snapRect.origin.y))
                        n.width = Double(snapRect.size.width)
                        n.height = Double(snapRect.size.height)
                        n.updatedAt = now
                        try database.upsertNode(n)
                    }
                }
            } else {
                for (id, pt) in originsByID {
                    guard var n = localMap[id] else { continue }
                    n.x = Double(round(pt.x))
                    n.y = Double(round(pt.y))
                    n.updatedAt = now
                    try database.upsertNode(n)
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
    }

    /// Switches layout mode among the 5 MarginNote layouts (`treeRight`, `framework`, `treeDown`, `radial`, `freeform`)
    /// and persists deterministic world coordinates for downstream SVG/PNG export & CLI inspection.
    public func applyCanvasLayoutStyle(_ style: MindMapLayoutStyle) {
        guard let currentSS = activeStudySet else { return }
        if currentSS.layoutStyle == .freeform && style == .freeform { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "切换布局：\(style.displayTitle)")

        let snapshotLayoutStyle: MindMapLayoutStyle = (style == .freeform && currentSS.layoutStyle != .freeform)
            ? currentSS.layoutStyle
            : style
        let targetRects: [String: CGRect]
        if style == .freeform && currentSS.layoutStyle != .freeform {
            targetRects = buildMaterializedRectsForFreeform(from: snapshotLayoutStyle).allNodeRects
        } else {
            targetRects = AdvancedMindMapLayoutEngine.buildSnapshot(
                nodes: nodes,
                frames: frames,
                crossLinks: crossLinks,
                layoutStyle: snapshotLayoutStyle,
                activeChildMindMapOwnerID: activeChildMindMapOwnerID,
                focusedRootNodeID: focusedBranchNodeID
            ).nodeRects
        }
        let shouldPersistCoordinates = (style != .freeform) || (currentSS.layoutStyle != .freeform)
        let now = Date()
        try? database.inTransaction {
            if var ss = activeStudySet {
                ss.layoutStyle = style
                ss.updatedAt = now
                try database.upsertStudySet(ss)
                activeStudySet = ss
                if let idx = studySets.firstIndex(where: { $0.id == ss.id }) {
                    studySets[idx] = ss
                }
            }
            if shouldPersistCoordinates {
                for var node in nodes {
                    if let r = targetRects[node.id] {
                        node.x = Double(round(r.origin.x))
                        node.y = Double(round(r.origin.y))
                        node.width = Double(r.size.width)
                        node.height = Double(r.size.height)
                        node.updatedAt = now
                        try database.upsertNode(node)
                    }
                }
            }
        }
        if let ss = activeStudySet {
            nodes = database.listNodes(studySetID: ss.id)
        }
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        showToast("已切换布局：\(style.displayTitle)")
    }

    // MARK: - MindMapFrame Mutations

    public func updateFrame(_ frame: MindMapFrame) {
        guard let ss = activeStudySet else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "编辑分组框")
        try? database.upsertFrame(frame)
        frames = database.listFrames(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
    }

    public func deleteFrame(id: String) {
        guard let ss = activeStudySet else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "移除分组框")
        try? database.deleteFrame(id: id)
        frames = database.listFrames(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        showToast("已移除脑图分组框")
    }

    public func translateFrameAndMembers(frameID: String, delta: CGSize) {
        guard let ss = activeStudySet,
              var targetFrame = frames.first(where: { $0.id == frameID }) else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "移动分组框与卡片")

        let materialized = buildMaterializedRectsForFreeform(from: ss.layoutStyle)
        let currentSnapshot = materialized.visibleSnapshot
        let allRects = materialized.allNodeRects
        let baseFrameRect = currentSnapshot.resolvedFrames.first(where: { $0.id == frameID })?.worldRect
            ?? targetFrame.rect.cgRect
        var rect = baseFrameRect
        rect.origin.x += delta.width
        rect.origin.y += delta.height
        targetFrame.rect = CodableRect(rect)

        let memberSet = Set(targetFrame.nodeIDs)
        let needsMaterializeFreeform = (ss.layoutStyle != .freeform)
        let now = Date()

        try? database.inTransaction {
            if needsMaterializeFreeform, var updatedSS = activeStudySet {
                updatedSS.layoutStyle = .freeform
                updatedSS.updatedAt = now
                try database.upsertStudySet(updatedSS)
                activeStudySet = updatedSS
                if let idx = studySets.firstIndex(where: { $0.id == updatedSS.id }) {
                    studySets[idx] = updatedSS
                }
            }
            try database.upsertFrame(targetFrame)

            if needsMaterializeFreeform {
                for var n in nodes {
                    if let snapRect = allRects[n.id] {
                        n.x = Double(round(snapRect.origin.x + (memberSet.contains(n.id) ? delta.width : 0)))
                        n.y = Double(round(snapRect.origin.y + (memberSet.contains(n.id) ? delta.height : 0)))
                        n.width = Double(snapRect.size.width)
                        n.height = Double(snapRect.size.height)
                        n.updatedAt = now
                        try database.upsertNode(n)
                    } else if memberSet.contains(n.id) {
                        n.x += Double(delta.width)
                        n.y += Double(delta.height)
                        n.updatedAt = now
                        try database.upsertNode(n)
                    }
                }
            } else {
                for var n in nodes where memberSet.contains(n.id) {
                    n.x = Double(round(CGFloat(n.x) + delta.width))
                    n.y = Double(round(CGFloat(n.y) + delta.height))
                    n.updatedAt = now
                    try database.upsertNode(n)
                }
            }
        }
        frames = database.listFrames(studySetID: ss.id)
        nodes = database.listNodes(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
    }

    // MARK: - Bidirectional MindMapNode <-> Excerpt Atomic Persistence + Undo

    private static func parsePlainTextAndClozeSpans(from markup: String) -> (plainText: String, spans: [ClozeSpan]) {
        let tokens = CardClozeMarkup.tokens(in: markup)
        guard !tokens.isEmpty else {
            return (markup, [])
        }

        // Token ranges and persisted excerpt spans both use UTF-16 offsets.
        let ns = markup as NSString
        let plain = NSMutableString()
        var spans: [ClozeSpan] = []
        spans.reserveCapacity(tokens.count)
        var cursor = 0
        for token in tokens {
            if token.range.location > cursor {
                plain.append(ns.substring(with: NSRange(location: cursor, length: token.range.location - cursor)))
            }
            let startLoc = plain.length
            plain.append(token.answer)
            spans.append(ClozeSpan(
                clozeIndex: max(1, token.index),
                location: startLoc,
                length: (token.answer as NSString).length,
                answerText: token.answer,
                hint: token.hint
            ))
            cursor = token.range.location + token.range.length
        }
        if cursor < ns.length {
            plain.append(ns.substring(from: cursor))
        }
        return (plain as String, spans)
    }

    private enum NodeExcerptSyncError: LocalizedError {
        case workspaceChanged
        case studySetUnavailable
        case nodeUnavailable
        case excerptUnavailable

        nonisolated var errorDescription: String? {
            switch self {
            case .workspaceChanged:
                return "当前工作区已切换，请返回卡片所属学习集后再保存"
            case .studySetUnavailable:
                return "学习集已删除或已移至回收站"
            case .nodeUnavailable:
                return "卡片已删除或已移至其他学习集"
            case .excerptUnavailable:
                return "关联摘录已删除或已移至其他学习集"
            }
        }
    }

    /// Commits the node and its linked excerpt/flashcard changes atomically.
    /// Returns false without publishing edited content or undo history when persistence fails.
    @discardableResult
    public func syncNodeAndLinkedExcerpt(
        _ node: MindMapNode,
        previousNode: MindMapNode? = nil,
        recordUndoActionName: String? = nil
    ) -> Bool {
        do {
            guard case let .studySet(studySetID) = activeRoute,
                  studySetID == node.studySetID,
                  let currentStudySet = activeStudySet,
                  currentStudySet.id == studySetID,
                  !currentStudySet.isTrashed else {
                throw NodeExcerptSyncError.workspaceChanged
            }

            // Capture before mutation, but do not clear redo or append undo until COMMIT succeeds.
            let undoSnapshot = recordUndoActionName.flatMap {
                MarginUndoManager.shared.makeSnapshot(from: self, actionName: $0)
            }
            var updated = node
            let now = Date()
            var colorChanged = false
            var didUpdateFlashcards = false

            try database.inTransaction {
                guard let storedStudySet = database.getStudySet(id: studySetID),
                      !storedStudySet.isTrashed else {
                    throw NodeExcerptSyncError.studySetUnavailable
                }
                // upsertNode can insert a missing row, so validate existence under the transaction lock.
                guard let storedNode = database.getNode(id: updated.id),
                      storedNode.studySetID == studySetID else {
                    throw NodeExcerptSyncError.nodeUnavailable
                }
                let prev = previousNode.flatMap {
                    $0.id == updated.id && $0.studySetID == studySetID ? $0 : nil
                } ?? nodes.first(where: { $0.id == updated.id && $0.studySetID == studySetID }) ?? storedNode
                let titleCarriesClozeForExistingBody = !prev.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && (updated.title.contains("{{c") || updated.title.contains("{{C"))
                if updated.title != prev.title,
                   updated.bodyText == prev.bodyText,
                   !titleCarriesClozeForExistingBody,
                   (prev.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prev.bodyText == prev.title),
                   updated.excerptID != nil {
                    updated.bodyText = updated.title
                }
                updated.updatedAt = now
                colorChanged = prev.colorIndex != updated.colorIndex

                var linkedExcerptIDSet = Set(updated.mergedExcerptIDs)
                if let primaryID = updated.excerptID {
                    linkedExcerptIDSet.insert(primaryID)
                }
                let candidateFlashcards = database.listFlashcards(studySetID: studySetID).filter { card in
                    card.sourceNodeID == updated.id
                        || (card.sourceExcerptID.map { linkedExcerptIDSet.contains($0) } ?? false)
                }

                try database.upsertNode(updated)

                if let primaryID = updated.excerptID {
                    guard var ex = database.getExcerpt(id: primaryID), ex.studySetID == studySetID else {
                        throw NodeExcerptSyncError.excerptUnavailable
                    }
                    ex.colorIndex = updated.colorIndex
                    ex.tags = updated.tags

                    let trimmedBody = updated.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedTitle = updated.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawTextSource = !trimmedBody.isEmpty ? updated.bodyText : updated.title
                    let parsedBody = Self.parsePlainTextAndClozeSpans(from: rawTextSource)

                    if !parsedBody.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (trimmedBody.isEmpty && trimmedTitle.isEmpty && ex.imagePath == nil) {
                        ex.text = parsedBody.plainText
                    }

                    var combinedSpans = parsedBody.spans
                    var hasAnyCloze = !parsedBody.spans.isEmpty

                    if !trimmedBody.isEmpty && (updated.title.contains("{{c") || updated.title.contains("{{C")) {
                        let parsedTitle = Self.parsePlainTextAndClozeSpans(from: updated.title)
                        if !parsedTitle.spans.isEmpty {
                            hasAnyCloze = true
                            for span in parsedTitle.spans {
                                let alreadyCovered = combinedSpans.contains {
                                    $0.clozeIndex == span.clozeIndex && $0.answerText == span.answerText
                                }
                                guard !alreadyCovered else { continue }
                                if let r = MarginWorkspaceStore.findUnclozedRange(
                                    of: span.answerText,
                                    in: ex.text,
                                    existingSpans: combinedSpans
                                ) {
                                    combinedSpans.append(ClozeSpan(
                                        clozeIndex: span.clozeIndex,
                                        location: r.location,
                                        length: r.length,
                                        answerText: span.answerText,
                                        hint: span.hint
                                    ))
                                }
                            }
                        }
                    }

                    ex.clozeSpans = combinedSpans.sorted { $0.location < $1.location }
                    ex.isEmphasis = hasAnyCloze
                    ex.updatedAt = now
                    try database.upsertExcerpt(ex)
                }

                for exID in updated.mergedExcerptIDs where exID != updated.excerptID {
                    guard var mex = database.getExcerpt(id: exID), mex.studySetID == studySetID else {
                        throw NodeExcerptSyncError.excerptUnavailable
                    }
                    if mex.colorIndex != updated.colorIndex {
                        mex.colorIndex = updated.colorIndex
                        mex.updatedAt = now
                        try database.upsertExcerpt(mex)
                    }
                }

                let rawTitle = updated.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawBody = updated.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedCloze = Self.resolvedNodeClozeContent(rawTitle: rawTitle, rawBody: rawBody)
                let hasCloze = resolvedCloze.hasCloze
                let syncedFrontTitle = rawTitle.isEmpty ? Self.smartTruncateTitle(rawBody, limit: 48) : rawTitle
                let syncedFrontPrompt = hasCloze ? resolvedCloze.markup : (syncedFrontTitle.isEmpty ? "回忆卡片要点" : syncedFrontTitle)
                var syncedBackParts: [String] = []
                if !rawBody.isEmpty && rawBody != syncedFrontTitle {
                    syncedBackParts.append(rawBody)
                }
                for comment in updated.comments where !comment.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    syncedBackParts.append(comment.content)
                }
                let syncedBackContent = syncedBackParts.isEmpty ? syncedFrontTitle : syncedBackParts.joined(separator: "\n\n")
                let syncedClozeMarkup = hasCloze ? resolvedCloze.markup : ""
                let syncedQuestionMode: FlashcardQuestionMode = hasCloze ? .cloze : .titleToContent

                for var card in candidateFlashcards {
                    var changed = false
                    if card.colorIndex != updated.colorIndex {
                        card.colorIndex = updated.colorIndex
                        changed = true
                    }
                    if card.tags != updated.tags {
                        card.tags = updated.tags
                        changed = true
                    }
                    if card.sourceNodeID == updated.id {
                        let targetTitle = syncedFrontTitle.isEmpty ? "未命名卡片" : syncedFrontTitle
                        if card.frontTitle != targetTitle {
                            card.frontTitle = targetTitle
                            changed = true
                        }
                        if card.frontPrompt != syncedFrontPrompt {
                            card.frontPrompt = syncedFrontPrompt
                            changed = true
                        }
                        if card.backContent != syncedBackContent {
                            card.backContent = syncedBackContent
                            changed = true
                        }
                        if card.clozeMarkup != syncedClozeMarkup {
                            card.clozeMarkup = syncedClozeMarkup
                            changed = true
                        }
                        if card.questionMode != syncedQuestionMode {
                            card.questionMode = syncedQuestionMode
                            changed = true
                        }
                        if let img = updated.imagePath, card.imagePath != img {
                            card.imagePath = img
                            changed = true
                        }
                    }
                    if changed {
                        try database.upsertFlashcard(card)
                        didUpdateFlashcards = true
                    }
                }
            }

            if let undoSnapshot {
                MarginUndoManager.shared.pushSnapshot(undoSnapshot)
            }
            nodes = database.listNodes(studySetID: studySetID)
            excerpts = database.listExcerpts(studySetID: studySetID)
            if didUpdateFlashcards {
                studySetFlashcards = database.listFlashcards(studySetID: studySetID)
                allFlashcards = database.listFlashcards()
            }
            if colorChanged {
                layoutRefreshTrigger = UUID()
            }
            contentMutationRevision &+= 1
            return true
        } catch {
            showToast("保存卡片失败：\(error.localizedDescription)")
            return false
        }
    }

    // MARK: - CrossLink Mutations

    public func updateCrossLink(_ link: CrossLink) {
        guard let ss = activeStudySet else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "编辑关联线")
        try? database.upsertCrossLink(link)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
    }

    // MARK: - Child MindMap Navigation & Scoped Interactive Node Creation

    /// Purges any stale hidden node IDs from `selectedNodeIDs` and `focusedNodeID` so canvas/outline actions never mutate out-of-scope cards.
    public func sanitizeSelectionToVisibleScope() {
        let visibleIDs = Set(visibleMindMapNodes.map(\.id))
        selectedNodeIDs = selectedNodeIDs.intersection(visibleIDs)
        if let fid = focusedNodeID, !visibleIDs.contains(fid) {
            focusedNodeID = selectedNodeIDs.first
                ?? visibleMindMapNodes.first(where: { $0.parentID == nil })?.id
                ?? visibleMindMapNodes.first?.id
            if let resolved = focusedNodeID, selectedNodeIDs.isEmpty {
                selectedNodeIDs = [resolved]
            }
        }
    }

    /// Jumps from an active Child MindMap to `targetOwnerID` (either an ancestor Child MindMap or `nil` for Main MindMap),
    /// locating the direct child-map host card within `targetOwnerID` and selecting it cleanly instead of leaving hidden sub-cards selected.
    public func navigateToChildMindMapScope(_ targetOwnerID: String?) {
        let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var hostInTarget: MindMapNode? = nil
        var cursorID = activeChildMindMapOwnerID
        var visited = Set<String>()
        while let cid = cursorID, cid != targetOwnerID, visited.insert(cid).inserted, let curNode = nodeByID[cid] {
            if curNode.childMindMapOwnerID == targetOwnerID {
                hostInTarget = curNode
                break
            }
            cursorID = curNode.childMindMapOwnerID
        }

        focusedBranchNodeID = nil
        activeChildMindMapOwnerID = targetOwnerID
        if let host = hostInTarget {
            focusedNodeID = host.id
            selectedNodeIDs = [host.id]
        } else if let ownerID = targetOwnerID, nodeByID[ownerID] != nil {
            focusedNodeID = ownerID
            selectedNodeIDs = [ownerID]
        } else {
            sanitizeSelectionToVisibleScope()
        }
        mindMapCenterTrigger = UUID()
        layoutRefreshTrigger = UUID()
    }

    /// Interactive UI entry point for creating a card on Canvas, Dock, Outline, or Inspector:
    /// - Validates parent against visible scope;
    /// - If the effective parent `p` owns a Child MindMap (`p.hasChildMindMap && activeChildMindMapOwnerID != p.id`),
    ///   automatically enters `p`'s Child MindMap (`focusedBranchNodeID = nil`) before creating the card so the new card is 100% visible and editable.
    @discardableResult
    public func createNodeInteractive(
        title: String,
        bodyText: String = "",
        parentID: String? = nil,
        colorIndex: Int? = nil,
        x: Double? = nil,
        y: Double? = nil,
        undoActionName: String? = nil
    ) -> MindMapNode? {
        guard activeStudySet != nil else { return nil }
        if let actionName = undoActionName {
            MarginUndoManager.shared.recordSnapshot(in: self, actionName: actionName)
        }
        let resolvedParentID: String?
        if let explicitParent = parentID {
            resolvedParentID = explicitParent
        } else if let focusRoot = focusedBranchNodeID {
            resolvedParentID = focusRoot
        } else if let childOwner = activeChildMindMapOwnerID {
            resolvedParentID = childOwner
        } else {
            resolvedParentID = nil
        }

        var useExplicitCoords = true
        if let pid = resolvedParentID,
           let parentNode = nodes.first(where: { $0.id == pid }),
           parentNode.hasChildMindMap,
           activeChildMindMapOwnerID != parentNode.id {
            enterChildMindMap(ownerNodeID: parentNode.id)
            useExplicitCoords = false
        }

        return createNode(
            title: title,
            bodyText: bodyText,
            parentID: resolvedParentID,
            colorIndex: colorIndex,
            x: useExplicitCoords ? x : nil,
            y: useExplicitCoords ? y : nil
        )
    }

    public func enterChildMindMap(ownerNodeID: String) {
        guard let node = nodes.first(where: { $0.id == ownerNodeID }) else { return }
        if !node.hasChildMindMap {
            convertBranchToChildMindMap(nodeID: ownerNodeID)
        } else {
            activeChildMindMapOwnerID = ownerNodeID
            focusedBranchNodeID = nil
            focusedNodeID = ownerNodeID
            selectedNodeIDs = [ownerNodeID]
            mindMapCenterTrigger = UUID()
            layoutRefreshTrigger = UUID()
        }
    }


    public func exitCurrentChildMindMap() {
        guard let currentOwnerID = activeChildMindMapOwnerID else { return }
        let parentOwner = nodes.first(where: { $0.id == currentOwnerID })?.childMindMapOwnerID
        activeChildMindMapOwnerID = parentOwner
        focusedBranchNodeID = nil
        focusedNodeID = currentOwnerID
        selectedNodeIDs = [currentOwnerID]
        mindMapCenterTrigger = UUID()
        layoutRefreshTrigger = UUID()
    }

    // MARK: - Review Flashcard Deck Integration (1:1 MN4 `添加到复习`)

    public func isNodeInReviewDeck(_ nodeID: String) -> Bool {
        studySetFlashcards.contains { $0.sourceNodeID == nodeID }
    }

    public func areNodesInReviewDeck(_ nodeIDs: [String]) -> Bool {
        let valid = nodeIDs.filter { id in nodes.contains(where: { $0.id == id }) }
        guard !valid.isEmpty else { return false }
        let inDeckSet = Set(studySetFlashcards.compactMap(\.sourceNodeID))
        return valid.allSatisfy { inDeckSet.contains($0) }
    }

    public func toggleNodesInReviewDeck(_ nodeIDs: [String]) {
        guard let ss = activeStudySet else { return }
        let targetNodes = nodeIDs.compactMap { id in nodes.first(where: { $0.id == id }) }
        guard !targetNodes.isEmpty else { return }

        if areNodesInReviewDeck(targetNodes.map(\.id)) {
            let targetIDSet = Set(targetNodes.map(\.id))
            let toRemove = studySetFlashcards.filter { card in
                guard let nid = card.sourceNodeID else { return false }
                return targetIDSet.contains(nid)
            }
            guard !toRemove.isEmpty else { return }
            MarginUndoManager.shared.recordSnapshot(in: self, actionName: "从复习移出卡片")
            try? database.inTransaction {
                for card in toRemove {
                    try database.deleteFlashcard(id: card.id)
                }
            }
            studySetFlashcards = database.listFlashcards(studySetID: ss.id)
            allFlashcards = database.listFlashcards()
            contentMutationRevision &+= 1
            showToast("已从复习移出 \(toRemove.count) 张卡片")
            return
        }

        let existingByNodeID = Dictionary(
            studySetFlashcards.compactMap { c -> (String, Flashcard)? in
                guard let nid = c.sourceNodeID else { return nil }
                return (nid, c)
            },
            uniquingKeysWith: { first, _ in first }
        )

        let nodesToAdd = targetNodes.filter { existingByNodeID[$0.id] == nil }
        guard !nodesToAdd.isEmpty else { return }
        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "添加到复习")

        var addedCount = 0
        try? database.inTransaction {
            for node in nodesToAdd {
                let rawTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedCloze = Self.resolvedNodeClozeContent(rawTitle: rawTitle, rawBody: rawBody)
                let hasCloze = resolvedCloze.hasCloze
                let linkedEx = node.excerptID.flatMap { self.database.getExcerpt(id: $0) }
                    ?? node.mergedExcerptIDs.compactMap { self.database.getExcerpt(id: $0) }.first

                let frontTitle = rawTitle.isEmpty ? Self.smartTruncateTitle(rawBody, limit: 48) : rawTitle
                let frontPrompt = hasCloze ? resolvedCloze.markup : (frontTitle.isEmpty ? "回忆卡片要点" : frontTitle)
                var backParts: [String] = []
                if !rawBody.isEmpty && rawBody != frontTitle {
                    backParts.append(rawBody)
                }
                for comment in node.comments where !comment.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    backParts.append(comment.content)
                }
                let backContent = backParts.isEmpty ? frontTitle : backParts.joined(separator: "\n\n")

                let card = Flashcard(
                    studySetID: ss.id,
                    deckName: ss.title,
                    sourceNodeID: node.id,
                    sourceExcerptID: node.excerptID ?? linkedEx?.id,
                    documentID: node.documentID ?? linkedEx?.documentID,
                    pageIndex: node.pageIndex ?? linkedEx?.pageIndex,
                    highlightRect: linkedEx?.rects.first,
                    questionMode: hasCloze ? .cloze : .titleToContent,
                    frontTitle: frontTitle.isEmpty ? "未命名卡片" : frontTitle,
                    frontPrompt: frontPrompt,
                    backContent: backContent,
                    clozeMarkup: hasCloze ? resolvedCloze.markup : "",
                    imagePath: node.imagePath ?? linkedEx?.imagePath,
                    tags: node.tags,
                    colorIndex: node.colorIndex
                )
                try database.upsertFlashcard(card)
                addedCount += 1
            }
        }

        studySetFlashcards = database.listFlashcards(studySetID: ss.id)
        allFlashcards = database.listFlashcards()
        contentMutationRevision &+= 1
        if addedCount > 0 {
            showToast("\(MarginMN4Strings.MindMap.addToReview)：+\(addedCount) 张")
        }
    }

    // MARK: - Gentle Single-Click Card -> Reader Source Highlight Sync

    /// Gently synchronizes the Document Reader pane to the selected MindMap node's source highlight
    /// when a Reader pane is currently visible (`.splitDocAndMindMap` or `.splitDocAndOutline`),
    /// without forcing a view-mode switch when the user is working in `.mindMapOnly`.
    public func syncReaderToNodeSourceGently(_ nodeID: String) {
        guard studyLinkMode.linksMapToDocument,
              let ss = activeStudySet, activeRoute == .studySet(studySetID: ss.id),
              ss.viewMode == .splitDocAndMindMap || ss.viewMode == .splitDocAndOutline,
              let node = nodes.first(where: { $0.id == nodeID && $0.studySetID == ss.id }) else { return }

        let linkedEx: Excerpt? = {
            let sourceIDs = node.excerptID.map { [$0] } ?? []
            for id in sourceIDs + node.mergedExcerptIDs {
                if let found = excerpts.first(where: { $0.id == id }) ?? database.getExcerpt(id: id) {
                    // Referenced/cloned cards may retain an excerpt from another
                    // set; the destination document must still be mounted below.
                    return found
                }
            }
            return nil
        }()
        guard let docID = node.documentID ?? linkedEx?.documentID,
              ss.documentIDs.contains(docID),
              let targetDoc = mountedDocuments.first(where: { $0.id == docID }) ?? database.getDocument(id: docID),
              !targetDoc.isTrashed else { return }

        // Automatic following never opens a hidden reader, attaches documents or
        // changes card selection. Explicit source commands keep their own behavior.
        if activeDocument?.id != docID {
            selectMountedDocument(docID)
        }
        guard activeDocument?.id == docID else { return }

        let sourceExcerpt = linkedEx?.documentID == docID ? linkedEx : nil
        let rawPageIdx = max(0, node.pageIndex ?? sourceExcerpt?.pageIndex ?? 0)
        let pageIdx = targetDoc.pageCount > 1 ? min(rawPageIdx, targetDoc.pageCount - 1) : rawPageIdx
        var sourceRect = node.highlightRect
        if let first = sourceExcerpt?.rects.first, let sourceExcerpt {
            let unionRect = sourceExcerpt.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            sourceRect = CodableRect(unionRect, isNormalized: first.isNormalized)
        }
        updateDocumentProgress(documentID: docID, pageIndex: pageIdx)
        latestPulseJump = PulseJumpRequest(
            studySetID: ss.id,
            documentID: docID,
            pageIndex: pageIdx,
            highlightRect: sourceRect,
            excerptID: sourceExcerpt?.id,
            nodeID: node.id
        )
    }

    // MARK: - Group Multiple Selected Nodes Under a New Summary Parent Card (1:1 MN4 `新建父卡片`)

    @discardableResult
    public func groupNodesUnderNewParent(
        _ nodeIDs: [String],
        currentNodeRects: [String: CGRect]
    ) -> MindMapNode? {
        guard let ss = activeStudySet else { return nil }
        let idSet = Set(nodeIDs)
        let topLevel = nodeIDs.compactMap { id -> MindMapNode? in
            guard let n = nodes.first(where: { $0.id == id }) else { return nil }
            var cur = n.parentID
            var visited = Set<String>([id])
            while let pid = cur, visited.insert(pid).inserted {
                if idSet.contains(pid) { return nil }
                cur = nodes.first(where: { $0.id == pid })?.parentID
            }
            return n
        }.sorted { a, b in
            let ay = currentNodeRects[a.id]?.minY ?? CGFloat(a.y)
            let by = currentNodeRects[b.id]?.minY ?? CGFloat(b.y)
            if abs(ay - by) > 1 { return ay < by }
            return a.sortOrder < b.sortOrder
        }
        guard topLevel.count >= 2 else { return nil }

        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "新建父卡片归组")
        let first = topLevel[0]
        let commonParentID: String? = topLevel.allSatisfy({ $0.parentID == first.parentID }) ? first.parentID : activeChildMindMapOwnerID
        let anchorRect = currentNodeRects[first.id]
        let newX = Double((anchorRect?.minX ?? CGFloat(first.x)) - 120)
        let newY = Double(anchorRect?.minY ?? CGFloat(first.y))

        guard var newParent = createNode(
            title: "归纳主题",
            parentID: commonParentID,
            colorIndex: first.colorIndex,
            x: newX,
            y: newY
        ) else { return nil }

        newParent.sortOrder = first.sortOrder
        let now = Date()
        try? database.inTransaction {
            try database.upsertNode(newParent)
            for (idx, child) in topLevel.enumerated() {
                if var fresh = database.getNode(id: child.id) {
                    fresh.parentID = newParent.id
                    fresh.sortOrder = idx * 10
                    fresh.updatedAt = now
                    try database.upsertNode(fresh)
                }
            }
        }
        nodes = database.listNodes(studySetID: ss.id)
        selectedNodeIDs = [newParent.id]
        focusedNodeID = newParent.id
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        return newParent
    }

    // MARK: - Detach Dragged Node(s) onto Blank Canvas as Floating / Reordered Root Topics

    public func detachNodesToBlankCanvas(
        _ nodeIDs: [String],
        dropWorldPoint: CGPoint,
        currentNodeRects: [String: CGRect]
    ) {
        guard let ss = activeStudySet else { return }
        let idSet = Set(nodeIDs)
        let topLevelDragged = nodeIDs.compactMap { id -> MindMapNode? in
            guard let n = nodes.first(where: { $0.id == id }) else { return nil }
            var cur = n.parentID
            var visited = Set<String>([id])
            while let pid = cur, visited.insert(pid).inserted {
                if idSet.contains(pid) { return nil }
                cur = nodes.first(where: { $0.id == pid })?.parentID
            }
            return n
        }
        guard !topLevelDragged.isEmpty else { return }

        let hadParent = topLevelDragged.contains { $0.parentID != nil }
        MarginUndoManager.shared.recordSnapshot(
            in: self,
            actionName: hadParent ? "拖出为独立根卡片" : "调整根卡片位置"
        )

        let scopeOwner = activeChildMindMapOwnerID
        let otherRoots = nodes
            .filter { n in
                !idSet.contains(n.id)
                    && n.childMindMapOwnerID == scopeOwner
                    && (n.parentID == nil || (scopeOwner != nil && n.parentID == scopeOwner))
            }
            .sorted { a, b in
                let ay = currentNodeRects[a.id]?.midY ?? CGFloat(a.y)
                let by = currentNodeRects[b.id]?.midY ?? CGFloat(b.y)
                if abs(ay - by) > 1 { return ay < by }
                return a.sortOrder < b.sortOrder
            }

        let insertIndex = otherRoots.firstIndex { r in
            let ry = currentNodeRects[r.id]?.midY ?? CGFloat(r.y)
            return dropWorldPoint.y < ry
        } ?? otherRoots.count

        var newRootOrder: [String] = otherRoots.map(\.id)
        newRootOrder.insert(contentsOf: topLevelDragged.map(\.id), at: min(insertIndex, newRootOrder.count))

        let now = Date()
        let baseAnchorRect = currentNodeRects[topLevelDragged[0].id]
        try? database.inTransaction {
            for (idx, dragged) in topLevelDragged.enumerated() {
                guard var fresh = database.getNode(id: dragged.id) else { continue }
                fresh.parentID = scopeOwner
                let relDX: CGFloat
                let relDY: CGFloat
                if let anchor = baseAnchorRect, let r = currentNodeRects[dragged.id] {
                    relDX = r.minX - anchor.minX
                    relDY = r.minY - anchor.minY
                } else {
                    relDX = 0
                    relDY = CGFloat(idx) * 96
                }
                fresh.x = Double(dropWorldPoint.x + relDX)
                fresh.y = Double(dropWorldPoint.y + relDY)
                fresh.updatedAt = now
                try database.upsertNode(fresh)
            }

            for (orderIdx, rootID) in newRootOrder.enumerated() {
                if var rootNode = database.getNode(id: rootID) {
                    rootNode.sortOrder = orderIdx * 10
                    rootNode.updatedAt = now
                    try database.upsertNode(rootNode)
                }
            }
        }

        nodes = database.listNodes(studySetID: ss.id)
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
    }

    /// Inserts a new parent wrapper card immediately above `nodeID` in the hierarchy (`oldParent -> newParent -> target`),
    /// preserving `target`'s exact sibling slot and atomically persisting both nodes in a single transaction.
    @discardableResult
    public func insertParentWrappingNode(
        around nodeID: String,
        preferredOrigin: CGPoint? = nil
    ) -> MindMapNode? {
        guard let ss = activeStudySet,
              let target = nodes.first(where: { $0.id == nodeID }),
              target.studySetID == ss.id else { return nil }

        MarginUndoManager.shared.recordSnapshot(in: self, actionName: "新建父卡片")
        let now = Date()
        let newX = Double(preferredOrigin?.x ?? CGFloat(target.x - 280))
        let newY = Double(preferredOrigin?.y ?? CGFloat(target.y))

        let newParent = MindMapNode(
            studySetID: ss.id,
            parentID: target.parentID,
            childMindMapOwnerID: target.childMindMapOwnerID,
            title: "新建父卡片",
            bodyText: "",
            documentID: target.documentID ?? activeDocument?.id,
            pageIndex: target.pageIndex ?? activePageIndex,
            colorIndex: target.colorIndex,
            x: newX,
            y: newY,
            sortOrder: target.sortOrder,
            createdAt: now,
            updatedAt: now
        )

        do {
            try database.inTransaction {
                let liveNodes = database.listNodes(studySetID: ss.id)
                let peerSiblings = liveNodes
                    .filter { $0.parentID == target.parentID && $0.childMindMapOwnerID == target.childMindMapOwnerID }
                    .sorted {
                        if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                        if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                        return $0.id < $1.id
                    }

                var parentCopy = newParent
                for (idx, var sib) in peerSiblings.enumerated() {
                    if sib.id == target.id {
                        parentCopy.sortOrder = idx
                    } else if sib.sortOrder != idx {
                        sib.sortOrder = idx
                        sib.updatedAt = now
                        try database.upsertNode(sib)
                    }
                }
                try database.upsertNode(parentCopy)

                if var updatedTarget = database.getNode(id: target.id) {
                    updatedTarget.parentID = parentCopy.id
                    updatedTarget.sortOrder = 0
                    updatedTarget.updatedAt = now
                    try database.upsertNode(updatedTarget)
                }
            }
        } catch {
            return nil
        }

        nodes = database.listNodes(studySetID: ss.id)
        let persisted = nodes.first(where: { $0.id == newParent.id }) ?? newParent
        selectedNodeIDs = [persisted.id]
        focusedNodeID = persisted.id
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        return persisted
    }

    // MARK: - Cross-Split Reader -> MindMap Canvas Drag & Drop Creation

    public enum CanvasExternalDropDisposition: Sendable {
        case floatingRoot(CGPoint)
        case mergeInto(String)
        case attachChild(String)
        case siblingBefore(String)
        case siblingAfter(String)
        case linkTo(String)
    }

    @discardableResult
    public func handleCanvasExternalDrop(
        droppedText: String?,
        droppedImageData: Data?,
        disposition: CanvasExternalDropDisposition,
        existingExcerptID: String? = nil
    ) -> Bool {
        guard case .studySet(let routeStudySetID) = activeRoute,
              let ss = activeStudySet, ss.id == routeStudySetID,
              !ss.isTrashed else { return false }
        let existingSourceExcerpt: Excerpt? = existingExcerptID.flatMap { id in
            guard let ex = database.getExcerpt(id: id), ex.studySetID == ss.id else { return nil }
            return ex
        }
        let trimmedDroppedText = (droppedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanText = !trimmedDroppedText.isEmpty
            ? trimmedDroppedText
            : (existingSourceExcerpt?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // Validate without changing navigation or history before persistence succeeds.
        switch disposition {
        case .mergeInto(let targetID):
            guard let t = database.getNode(id: targetID), t.studySetID == ss.id else { return false }
        case .attachChild(let parentID):
            guard let p = database.getNode(id: parentID), p.studySetID == ss.id else { return false }
        case .siblingBefore(let targetID), .siblingAfter(let targetID), .linkTo(let targetID):
            guard let s = database.getNode(id: targetID), s.studySetID == ss.id else { return false }
        case .floatingRoot:
            break
        }

        var savedImgRelativePath: String? = nil
        if let imgData = droppedImageData {
            guard !imgData.isEmpty,
                  let rep = NSBitmapImageRep(data: imgData),
                  let png = rep.representation(using: .png, properties: [:]),
                  !png.isEmpty else {
                showToast("拖入图片无法解码或转换，未创建卡片")
                return false
            }
            let dst = database.mediaDirectoryURL.appendingPathComponent(
                "drop_\(UUID().uuidString.lowercased()).png"
            )
            do {
                try png.write(to: dst, options: .atomic)
                // Only a completed file write may be referenced by a persisted card.
                savedImgRelativePath = dst.path
            } catch {
                showToast("保存拖入图片失败：\(error.localizedDescription)")
                return false
            }
        }

        guard !cleanText.isEmpty || savedImgRelativePath != nil || existingSourceExcerpt != nil else { return false }
        if case .mergeInto(let targetID) = disposition,
           let ex = existingSourceExcerpt,
           ex.linkedNodeID == targetID {
            selectedNodeIDs = [targetID]
            focusedNodeID = targetID
            showToast("该摘录已关联到此卡片")
            return true
        }
        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(
            from: self, actionName: "拖拽摘录到脑图"
        )

        let docID = existingSourceExcerpt?.documentID ?? activeDocument?.id ?? ss.activeDocumentID ?? ss.documentIDs.first
        let pageIdx = existingSourceExcerpt?.pageIndex ?? activePageIndex
        let now = Date()
        let colorIdx = existingSourceExcerpt?.colorIndex ?? activeColorIndex
        let effectiveImagePath = savedImgRelativePath ?? existingSourceExcerpt?.imagePath
        let effectiveHighlightRect: CodableRect? = {
            guard let first = existingSourceExcerpt?.rects.first, let ex = existingSourceExcerpt else { return nil }
            let merged = ex.rects.dropFirst().reduce(first.cgRect) { $0.union($1.cgRect) }
            return CodableRect(merged, isNormalized: first.isNormalized)
        }()

        let cardTitle: String = {
            if !cleanText.isEmpty {
                let firstLine = cleanText.components(separatedBy: .newlines).first ?? cleanText
                return Self.smartTruncateTitle(firstLine, limit: 42)
            }
            return "图片摘录 P.\(pageIdx + 1)"
        }()
        let cardBody: String = cleanText == cardTitle ? "" : cleanText

        var childMapToEnterAfterCommit: String?
        var didUpdateFlashcards = false
        var persistenceFailure: String?
        let txOutcome: (nodeID: String, toast: String)?
        do {
            txOutcome = try database.inTransaction { () throws -> (nodeID: String, toast: String)? in
                guard let currentStudySet = database.getStudySet(id: ss.id),
                      !currentStudySet.isTrashed else { return nil }
                // Reuse existing real highlight excerpt when dragged from Document; only synthesize a new excerpt
                // when no existing highlight was provided AND there is an active document.
                var linkedExcerpt: Excerpt? = existingSourceExcerpt
                if linkedExcerpt == nil, let docID, existingExcerptID == nil {
                    // Only create a document excerpt if an existing matching unlinked excerpt on this page is found,
                    // otherwise keep the card clean without ghost zero-rect highlights on the PDF/EPUB page.
                    let existingOnPage = database.listExcerpts(studySetID: ss.id).first { ex in
                        ex.documentID == docID && ex.pageIndex == pageIdx && ex.linkedNodeID == nil
                            && !cleanText.isEmpty && ex.text.trimmingCharacters(in: .whitespacesAndNewlines) == cleanText
                    }
                    linkedExcerpt = existingOnPage
                }

                @MainActor
                func detachExcerptFromPreviousOwner(_ ex: Excerpt, newOwnerID: String) throws {
                    guard let oldNodeID = ex.linkedNodeID, oldNodeID != newOwnerID,
                          var oldNode = database.getNode(id: oldNodeID),
                          oldNode.studySetID == ss.id else { return }
                    var changed = false
                    if oldNode.mergedExcerptIDs.contains(ex.id) {
                        oldNode.mergedExcerptIDs.removeAll { $0 == ex.id }
                        changed = true
                    }
                    if oldNode.excerptID == ex.id {
                        if let promotedID = oldNode.mergedExcerptIDs.first {
                            oldNode.mergedExcerptIDs.removeFirst()
                            oldNode.excerptID = promotedID
                            if let promotedEx = database.getExcerpt(id: promotedID) {
                                oldNode.documentID = promotedEx.documentID
                                oldNode.pageIndex = promotedEx.pageIndex
                                if let firstRect = promotedEx.rects.first {
                                    let union = promotedEx.rects.dropFirst().reduce(firstRect.cgRect) { $0.union($1.cgRect) }
                                    oldNode.highlightRect = CodableRect(union, isNormalized: firstRect.isNormalized)
                                }
                            }
                        } else {
                            oldNode.excerptID = nil
                        }
                        changed = true
                    }
                    if changed {
                        oldNode.updatedAt = now
                        try database.upsertNode(oldNode)
                    }
                }

                switch disposition {
                case .mergeInto(let targetID):
                    if let ex = linkedExcerpt {
                        if ex.linkedNodeID == targetID {
                            return (targetID, "该摘录已关联到此卡片")
                        }
                        try detachExcerptFromPreviousOwner(ex, newOwnerID: targetID)
                    }
                    guard var target = database.getNode(id: targetID),
                          target.studySetID == ss.id else { return nil }
                    if var ex = linkedExcerpt {
                        ex.linkedNodeID = target.id
                        ex.colorIndex = target.colorIndex
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                        if target.excerptID == nil {
                            target.excerptID = ex.id
                        } else if target.excerptID != ex.id && !target.mergedExcerptIDs.contains(ex.id) {
                            target.mergedExcerptIDs.append(ex.id)
                        }
                        if target.documentID == nil { target.documentID = ex.documentID }
                        if target.pageIndex == nil { target.pageIndex = ex.pageIndex }
                        if target.highlightRect == nil { target.highlightRect = effectiveHighlightRect }
                    }
                    if !cleanText.isEmpty {
                        if target.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            target.bodyText = cleanText
                        } else {
                            target.bodyText += "\n\n" + cleanText
                        }
                    }
                    if let img = effectiveImagePath {
                        if target.imagePath == nil {
                            target.imagePath = img
                        } else if target.imagePath != img {
                            target.comments.append(CommentBlock(
                                kind: .image, content: "", imagePath: img, createdAt: now
                            ))
                        }
                    }
                    target.updatedAt = now
                    try database.upsertNode(target)

                    // Sync linked Review Flashcards atomically on merge
                    let rawTitle = target.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawBody = target.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedCloze = Self.resolvedNodeClozeContent(rawTitle: rawTitle, rawBody: rawBody)
                    let hasCloze = resolvedCloze.hasCloze
                    let syncedTitle = rawTitle.isEmpty ? Self.smartTruncateTitle(rawBody, limit: 48) : rawTitle
                    var backParts: [String] = []
                    if !rawBody.isEmpty && rawBody != syncedTitle { backParts.append(rawBody) }
                    for c in target.comments where !c.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        backParts.append(c.content)
                    }
                    let syncedBack = backParts.isEmpty ? syncedTitle : backParts.joined(separator: "\n\n")
                    for var card in database.listFlashcards(studySetID: ss.id) where card.sourceNodeID == target.id {
                        card.frontTitle = syncedTitle.isEmpty ? "未命名卡片" : syncedTitle
                        card.frontPrompt = hasCloze ? resolvedCloze.markup : (syncedTitle.isEmpty ? "回忆卡片要点" : syncedTitle)
                        card.backContent = syncedBack
                        card.clozeMarkup = hasCloze ? resolvedCloze.markup : ""
                        card.questionMode = hasCloze ? .cloze : .titleToContent
                        if let img = target.imagePath { card.imagePath = img }
                        try database.upsertFlashcard(card)
                        didUpdateFlashcards = true
                    }
                    return (target.id, "已合并摘录到卡片")

                case .attachChild(let parentID):
                    let newNodeID = UUID().uuidString
                    if let ex = linkedExcerpt {
                        try detachExcerptFromPreviousOwner(ex, newOwnerID: newNodeID)
                    }
                    guard var parentNode = database.getNode(id: parentID),
                          parentNode.studySetID == ss.id else { return nil }
                    if parentNode.hasChildMindMap && activeChildMindMapOwnerID != parentNode.id {
                        childMapToEnterAfterCommit = parentNode.id
                    }
                    if parentNode.isCollapsed {
                        parentNode.isCollapsed = false
                        parentNode.updatedAt = now
                        try database.upsertNode(parentNode)
                    }
                    let inheritedOwnerID: String? = parentNode.hasChildMindMap ? parentNode.id : parentNode.childMindMapOwnerID
                    let liveNodes = database.listNodes(studySetID: ss.id)
                    let siblings = liveNodes.filter { $0.parentID == parentID && $0.childMindMapOwnerID == inheritedOwnerID }
                    let posX = parentNode.x + 290
                    var posY = (siblings.last?.y ?? parentNode.y) + (siblings.isEmpty ? 0 : 114)
                    while liveNodes.contains(where: { $0.childMindMapOwnerID == inheritedOwnerID && hypot($0.x - posX, $0.y - posY) < 8.0 }) {
                        posY += 114
                    }
                    let nextSort = (siblings.map(\.sortOrder).max().map { $0 + 1 } ?? siblings.count)
                    let newNode = MindMapNode(
                        id: newNodeID,
                        studySetID: ss.id,
                        parentID: parentID,
                        childMindMapOwnerID: inheritedOwnerID,
                        title: cardTitle,
                        bodyText: cardBody,
                        excerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: [],
                        documentID: linkedExcerpt?.documentID ?? docID,
                        pageIndex: linkedExcerpt?.pageIndex ?? pageIdx,
                        highlightRect: effectiveHighlightRect,
                        imagePath: effectiveImagePath,
                        colorIndex: colorIdx,
                        x: posX,
                        y: posY,
                        sortOrder: nextSort,
                        createdAt: now,
                        updatedAt: now
                    )
                    if var ex = linkedExcerpt {
                        ex.linkedNodeID = newNode.id
                        ex.colorIndex = colorIdx
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                    }
                    try database.upsertNode(newNode)
                    return (newNode.id, "已挂载为子卡片")

                case .siblingBefore(let targetID), .siblingAfter(let targetID):
                    let newNodeID = UUID().uuidString
                    if let ex = linkedExcerpt {
                        try detachExcerptFromPreviousOwner(ex, newOwnerID: newNodeID)
                    }
                    guard let targetSibling = database.getNode(id: targetID),
                          targetSibling.studySetID == ss.id else { return nil }
                    let placeBefore: Bool = {
                        if case .siblingBefore = disposition { return true }
                        return false
                    }()
                    let effectiveParentID = targetSibling.parentID
                    let inheritedOwnerID = targetSibling.childMindMapOwnerID
                    if let pid = effectiveParentID, var pNode = database.getNode(id: pid), pNode.isCollapsed {
                        pNode.isCollapsed = false
                        pNode.updatedAt = now
                        try database.upsertNode(pNode)
                    }
                    let liveNodes = database.listNodes(studySetID: ss.id)
                    var orderedSiblings = liveNodes
                        .filter { $0.parentID == effectiveParentID && $0.childMindMapOwnerID == inheritedOwnerID }
                        .sorted {
                            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                            return $0.id < $1.id
                        }
                    let posX = targetSibling.x
                    var posY = targetSibling.y + (placeBefore ? -96 : 96)
                    while liveNodes.contains(where: { $0.childMindMapOwnerID == inheritedOwnerID && hypot($0.x - posX, $0.y - posY) < 8.0 }) {
                        posY += (placeBefore ? -96 : 96)
                    }
                    let newNode = MindMapNode(
                        id: newNodeID,
                        studySetID: ss.id,
                        parentID: effectiveParentID,
                        childMindMapOwnerID: inheritedOwnerID,
                        title: cardTitle,
                        bodyText: cardBody,
                        excerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: [],
                        documentID: linkedExcerpt?.documentID ?? docID,
                        pageIndex: linkedExcerpt?.pageIndex ?? pageIdx,
                        highlightRect: effectiveHighlightRect,
                        imagePath: effectiveImagePath,
                        colorIndex: colorIdx,
                        x: posX,
                        y: posY,
                        sortOrder: 0,
                        createdAt: now,
                        updatedAt: now
                    )
                    let targetIdx = orderedSiblings.firstIndex(where: { $0.id == targetID }) ?? orderedSiblings.count
                    let insertIdx = min(orderedSiblings.count, max(0, placeBefore ? targetIdx : (targetIdx + 1)))
                    orderedSiblings.insert(newNode, at: insertIdx)
                    if var ex = linkedExcerpt {
                        ex.linkedNodeID = newNode.id
                        ex.colorIndex = colorIdx
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                    }
                    for (idx, var sib) in orderedSiblings.enumerated() {
                        sib.sortOrder = idx
                        sib.updatedAt = now
                        try database.upsertNode(sib)
                    }
                    return (newNode.id, "已插入同级卡片")

                case .linkTo(let targetID):
                    let newNodeID = UUID().uuidString
                    if let ex = linkedExcerpt {
                        try detachExcerptFromPreviousOwner(ex, newOwnerID: newNodeID)
                    }
                    guard var targetNode = database.getNode(id: targetID),
                          targetNode.studySetID == ss.id else { return nil }
                    let isScopedRoot = (activeChildMindMapOwnerID == targetNode.id) || (focusedBranchNodeID == targetNode.id)
                    let inheritedOwnerID: String? = isScopedRoot
                        ? (targetNode.hasChildMindMap ? targetNode.id : targetNode.childMindMapOwnerID)
                        : targetNode.childMindMapOwnerID
                    let effectiveParentID: String? = isScopedRoot ? targetNode.id : targetNode.parentID
                    if isScopedRoot && targetNode.isCollapsed {
                        targetNode.isCollapsed = false
                    }
                    let liveNodes = database.listNodes(studySetID: ss.id)
                    let siblings = liveNodes.filter { $0.parentID == effectiveParentID && $0.childMindMapOwnerID == inheritedOwnerID }
                    let posX = targetNode.x + 280
                    var posY = targetNode.y + 44
                    while liveNodes.contains(where: { $0.childMindMapOwnerID == inheritedOwnerID && hypot($0.x - posX, $0.y - posY) < 8.0 }) {
                        posY += 108
                    }
                    let nextSort = (siblings.map(\.sortOrder).max().map { $0 + 1 } ?? siblings.count)
                    var newNode = MindMapNode(
                        id: newNodeID,
                        studySetID: ss.id,
                        parentID: effectiveParentID,
                        childMindMapOwnerID: inheritedOwnerID,
                        title: cardTitle,
                        bodyText: cardBody,
                        excerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: [],
                        documentID: linkedExcerpt?.documentID ?? docID,
                        pageIndex: linkedExcerpt?.pageIndex ?? pageIdx,
                        highlightRect: effectiveHighlightRect,
                        imagePath: effectiveImagePath,
                        colorIndex: colorIdx,
                        x: posX,
                        y: posY,
                        sortOrder: nextSort,
                        createdAt: now,
                        updatedAt: now
                    )
                    newNode.linkedNodeIDs.append(targetID)
                    if !targetNode.linkedNodeIDs.contains(newNode.id) {
                        targetNode.linkedNodeIDs.append(newNode.id)
                        targetNode.updatedAt = now
                    }
                    if var ex = linkedExcerpt {
                        ex.linkedNodeID = newNode.id
                        ex.colorIndex = colorIdx
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                    }
                    try database.upsertNode(newNode)
                    try database.upsertNode(targetNode)
                    let link = CrossLink(
                        studySetID: ss.id,
                        sourceNodeID: newNode.id,
                        targetNodeID: targetID,
                        label: "",
                        colorIndex: colorIdx,
                        style: .dashed
                    )
                    try database.upsertCrossLink(link)
                    return (newNode.id, "已摘录并建立卡片关联")

                case .floatingRoot(let worldPt):
                    let newNodeID = UUID().uuidString
                    if let ex = linkedExcerpt {
                        try detachExcerptFromPreviousOwner(ex, newOwnerID: newNodeID)
                    }
                    let effectiveParentID = focusedBranchNodeID ?? activeChildMindMapOwnerID
                    let inheritedOwnerID = activeChildMindMapOwnerID
                    let liveNodes = database.listNodes(studySetID: ss.id)
                    let siblings = liveNodes.filter { $0.parentID == effectiveParentID && $0.childMindMapOwnerID == inheritedOwnerID }
                    let nextSort = (siblings.map(\.sortOrder).max().map { $0 + 1 } ?? siblings.count)
                    let newNode = MindMapNode(
                        id: newNodeID,
                        studySetID: ss.id,
                        parentID: effectiveParentID,
                        childMindMapOwnerID: inheritedOwnerID,
                        title: cardTitle,
                        bodyText: cardBody,
                        excerptID: linkedExcerpt?.id,
                        mergedExcerptIDs: [],
                        documentID: linkedExcerpt?.documentID ?? docID,
                        pageIndex: linkedExcerpt?.pageIndex ?? pageIdx,
                        highlightRect: effectiveHighlightRect,
                        imagePath: effectiveImagePath,
                        colorIndex: colorIdx,
                        x: Double(worldPt.x),
                        y: Double(worldPt.y),
                        sortOrder: nextSort,
                        createdAt: now,
                        updatedAt: now
                    )
                    if var ex = linkedExcerpt {
                        ex.linkedNodeID = newNode.id
                        ex.colorIndex = colorIdx
                        ex.updatedAt = now
                        try database.upsertExcerpt(ex)
                    }
                    try database.upsertNode(newNode)
                    return (newNode.id, "已摘录成脑图卡片")
                }
            }
        } catch {
            txOutcome = nil
            persistenceFailure = error.localizedDescription
        }

        guard let outcome = txOutcome else {
            if let imgPath = savedImgRelativePath {
                try? FileManager.default.removeItem(atPath: imgPath)
            }
            showToast("拖入内容保存失败：\(persistenceFailure ?? "目标学习集或卡片已不可用")")
            return false
        }

        // A failed file write or SQL transaction must leave redo and canvas scope intact.
        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
        nodes = database.listNodes(studySetID: ss.id)
        excerpts = database.listExcerpts(studySetID: ss.id)
        crossLinks = database.listCrossLinks(studySetID: ss.id)
        if didUpdateFlashcards {
            studySetFlashcards = database.listFlashcards(studySetID: ss.id)
            allFlashcards = database.listFlashcards()
        }
        if let childMapToEnterAfterCommit {
            activeChildMindMapOwnerID = childMapToEnterAfterCommit
            focusedBranchNodeID = nil
        }
        selectedNodeIDs = [outcome.nodeID]
        focusedNodeID = outcome.nodeID
        contentMutationRevision &+= 1
        layoutRefreshTrigger = UUID()
        showToast(outcome.toast)
        return true
    }

    // MARK: - Math & Cloze Boundary-Safe Title Truncation and Cloze Deduplication

    /// Truncates `text` to at most `limit` characters without ever cutting inside a
    /// `$$...$$`, `$...$`, or `{{...}}` block. If the cut point lands inside a protected
    /// span, backs up before that span (or preserves the complete span when it starts
    /// at the beginning of the string).
    public static func smartTruncateTitle(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, trimmed.count > limit else { return trimmed }

        let protectedSpans = findProtectedMarkupSpans(in: trimmed)
        var cutIndex = trimmed.index(trimmed.startIndex, offsetBy: limit)

        if let enclosing = protectedSpans.first(where: { $0.lowerBound < cutIndex && cutIndex < $0.upperBound }) {
            let beforeSpan = trimmed[..<enclosing.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !beforeSpan.isEmpty {
                cutIndex = enclosing.lowerBound
            } else {
                // Span starts at the beginning (or only whitespace precedes it): preserve the full block.
                cutIndex = enclosing.upperBound
            }
        }

        let slice = String(trimmed[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        if cutIndex >= trimmed.endIndex {
            return slice
        }
        return slice.isEmpty ? trimmed : "\(slice)…"
    }

    private static func findProtectedMarkupSpans(in text: String) -> [Range<String.Index>] {
        var spans: [Range<String.Index>] = []
        var i = text.startIndex
        let end = text.endIndex

        while i < end {
            let ch = text[i]
            // Escaped delimiter
            if ch == "\\" {
                let next = text.index(after: i)
                i = next < end ? text.index(after: next) : end
                continue
            }
            // Cloze block: {{...}}
            if ch == "{", let next = text.index(i, offsetBy: 1, limitedBy: end), next < end, text[next] == "{" {
                var j = text.index(after: next)
                var foundEnd: String.Index?
                while j < end {
                    if text[j] == "}", let jNext = text.index(j, offsetBy: 1, limitedBy: end), jNext < end, text[jNext] == "}" {
                        foundEnd = text.index(after: jNext)
                        break
                    }
                    j = text.index(after: j)
                }
                if let close = foundEnd {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            // Display math: $$...$$
            if ch == "$", let next = text.index(i, offsetBy: 1, limitedBy: end), next < end, text[next] == "$" {
                var j = text.index(after: next)
                var foundEnd: String.Index?
                while j < end {
                    if text[j] == "\\" {
                        let skip = text.index(after: j)
                        j = skip < end ? text.index(after: skip) : end
                        continue
                    }
                    if text[j] == "$", let jNext = text.index(j, offsetBy: 1, limitedBy: end), jNext < end, text[jNext] == "$" {
                        foundEnd = text.index(after: jNext)
                        break
                    }
                    j = text.index(after: j)
                }
                if let close = foundEnd {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            // Inline math: $...$ (single line, non-empty)
            if ch == "$" {
                var j = text.index(after: i)
                var foundEnd: String.Index?
                while j < end {
                    if text[j] == "\\" {
                        let skip = text.index(after: j)
                        j = skip < end ? text.index(after: skip) : end
                        continue
                    }
                    if text[j] == "\n" {
                        break
                    }
                    if text[j] == "$" {
                        if j > text.index(after: i) {
                            foundEnd = text.index(after: j)
                        }
                        break
                    }
                    j = text.index(after: j)
                }
                if let close = foundEnd {
                    spans.append(i..<close)
                    i = close
                    continue
                }
            }
            i = text.index(after: i)
        }
        return spans
    }

    public static func resolvedNodeClozeContent(rawTitle: String, rawBody: String) -> (hasCloze: Bool, markup: String) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleHasCloze = title.contains("{{c") || title.contains("{{C")
        let bodyHasCloze = body.contains("{{c") || body.contains("{{C")
        guard titleHasCloze || bodyHasCloze else {
            return (false, "")
        }
        if title.isEmpty { return (bodyHasCloze, body) }
        if body.isEmpty { return (titleHasCloze, title) }

        if isTitleRedundantWithBody(title: title, body: body) {
            return (true, bodyHasCloze ? body : title)
        }
        if titleHasCloze && bodyHasCloze {
            return (true, "\(title)\n\(body)")
        }
        return (true, bodyHasCloze ? body : title)
    }

    private static let clozeStripRegex = try! NSRegularExpression(
        pattern: #"\{\{(?:[cC]\d+::)?([^{}:]+)(?:::[^{}]+)?\}\}"#
    )

    private static func stripClozeSyntax(_ raw: String) -> String {
        guard raw.contains("{{") else { return raw }
        let ns = raw as NSString
        return clozeStripRegex.stringByReplacingMatches(
            in: raw,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "$1"
        )
    }

    private static func isTitleRedundantWithBody(title: String, body: String) -> Bool {
        func normalize(_ s: String, stripEllipsis: Bool) -> String {
            var work = stripClozeSyntax(s).trimmingCharacters(in: .whitespacesAndNewlines)
            if stripEllipsis {
                while work.hasSuffix("…") || work.hasSuffix("...") {
                    if work.hasSuffix("…") {
                        work.removeLast()
                    } else if work.hasSuffix("...") {
                        work.removeLast(3)
                    }
                    work = work.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return work
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .lowercased()
        }

        let normTitle = normalize(title, stripEllipsis: true)
        let normBody = normalize(body, stripEllipsis: false)
        guard !normTitle.isEmpty, !normBody.isEmpty else { return false }
        return normBody == normTitle || normBody.hasPrefix(normTitle)
    }
}
