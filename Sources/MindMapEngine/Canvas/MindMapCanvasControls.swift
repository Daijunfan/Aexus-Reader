import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import AexusCore

extension MindMapInfiniteCanvasNSView {
    /// Visual circle rect for leaf-only outer `+` quick-add port (strictly outside cardRect so card text is never occluded!)
    private func leafQuickAddPortVisualRect(for cardRect: CGRect) -> CGRect {
        let d: CGFloat = 15.0
        if snapshot.layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - d * 0.5, y: cardRect.maxY + 6.0, width: d, height: d)
        } else {
            return CGRect(x: cardRect.maxX + 6.0, y: cardRect.midY - d * 0.5, width: d, height: d)
        }
    }

    /// Seamless hover & click hit rect bridging the 6pt outer gap from leaf card edge to the outer `+` port
    func quickAddPlusPortRect(for cardRect: CGRect) -> CGRect {
        if snapshot.layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - 11.0, y: cardRect.maxY - 2.0, width: 22.0, height: 26.0)
        } else {
            return CGRect(x: cardRect.maxX - 2.0, y: cardRect.midY - 11.0, width: 26.0, height: 22.0)
        }
    }

    func isEligibleForLeafQuickAddPort(_ nodeID: String) -> Bool {
        guard snapshot.layoutStyle != .radial else { return false }
        let hasHidden = (snapshot.hiddenDescendantCounts[nodeID] ?? 0) > 0
        let hasVisibleKids = !(snapshot.childIDsByParent[nodeID] ?? []).isEmpty
        return !hasHidden && !hasVisibleKids
    }

    /// Aexus Reader 4-way surrounding `+` quick-create handles (Top / Bottom / Left / Right) for a single selected node:
    /// - Horizontal trees (`.treeRight` / `.framework` / `.radial` / `.freeform`):
    ///   Right = `.child`, Bottom = `.siblingAfter`, Top = `.siblingBefore`, Left = `.parentOrReverseChild`
    /// - Vertical tree (`.treeDown`):
    ///   Bottom = `.child`, Right = `.siblingAfter`, Left = `.siblingBefore`, Top = `.parentOrReverseChild`
    /// - Whenever an edge center has a `collapsedBadge` or expanded branch port, that edge's `+` handle shifts along the edge (≥18pt)
    ///   rather than being omitted, keeping all 4 handles crisp, non-overlapping, and independently clickable.
    func selectedNodeQuickAddHandles(for node: MindMapNode, cardRect: CGRect) -> [SelectedQuickAddHandle] {
        let hiddenCount = snapshot.hiddenDescendantCounts[node.id] ?? 0
        let hasVisibleKids = !(snapshot.childIDsByParent[node.id] ?? []).isEmpty
        let branchObstacleRect: CGRect? = {
            if hiddenCount > 0 {
                return ReaderNodeCardRenderer.collapsedPortBadgeWorldRect(
                    for: cardRect,
                    count: hiddenCount,
                    layoutStyle: snapshot.layoutStyle
                ).insetBy(dx: -4.0, dy: -4.0)
            }
            if hasVisibleKids && snapshot.layoutStyle != .radial && snapshot.layoutStyle != .freeform {
                return ReaderNodeCardRenderer.expandedBranchPortWorldRect(
                    for: cardRect,
                    layoutStyle: snapshot.layoutStyle
                ).insetBy(dx: -4.5, dy: -4.5)
            }
            return nil
        }()

        let specs: [(edge: QuickAddHandleEdge, kind: QuickAddHandleKind)]
        if snapshot.layoutStyle == .treeDown {
            specs = [
                (.bottom, .child),
                (.right, .siblingAfter),
                (.left, .siblingBefore),
                (.top, .parentOrReverseChild)
            ]
        } else {
            specs = [
                (.right, .child),
                (.bottom, .siblingAfter),
                (.top, .siblingBefore),
                (.left, .parentOrReverseChild)
            ]
        }

        var handles: [SelectedQuickAddHandle] = []
        handles.reserveCapacity(4)

        for spec in specs {
            let isHovered = hoveredQuickAddHandle?.nodeID == node.id && hoveredQuickAddHandle?.edge == spec.edge
            let baseD: CGFloat = spec.kind == .child ? 18.0 : 16.0
            let d: CGFloat = isHovered ? (baseD + 2.0) : baseD

            var center: CGPoint
            switch spec.edge {
            case .top:
                center = CGPoint(x: cardRect.midX, y: cardRect.minY - 14.0)
            case .bottom:
                center = CGPoint(x: cardRect.midX, y: cardRect.maxY + 14.0)
            case .left:
                center = CGPoint(x: cardRect.minX - 14.0, y: cardRect.midY)
            case .right:
                center = CGPoint(x: cardRect.maxX + 14.0, y: cardRect.midY)
            }

            if let obstacle = branchObstacleRect {
                let candidateHit = CGRect(
                    x: center.x - d * 0.5 - 4.0,
                    y: center.y - d * 0.5 - 4.0,
                    width: d + 8.0,
                    height: d + 8.0
                )
                if candidateHit.intersects(obstacle) {
                    switch spec.edge {
                    case .right, .left:
                        let shiftedUp = obstacle.minY - d * 0.5 - 5.0
                        let delta = max(18.0, center.y - shiftedUp)
                        center.y -= delta
                    case .bottom, .top:
                        let shiftedRight = obstacle.maxX + d * 0.5 + 5.0
                        let delta = max(18.0, shiftedRight - center.x)
                        center.x += delta
                    }
                }
            }

            let visualRect = CGRect(
                x: center.x - d * 0.5,
                y: center.y - d * 0.5,
                width: d,
                height: d
            )
            let hitRect = visualRect.insetBy(dx: -4.0, dy: -4.0)
            handles.append(
                SelectedQuickAddHandle(
                    nodeID: node.id,
                    edge: spec.edge,
                    kind: spec.kind,
                    visualRect: visualRect,
                    hitRect: hitRect
                )
            )
        }

        return handles
    }

    @discardableResult
    func executeQuickAddHandle(_ handle: SelectedQuickAddHandle, in store: AexusWorkspaceStore) -> MindMapNode? {
        guard let sourceNode = snapshot.nodeByID[handle.nodeID] ?? store.nodes.first(where: { $0.id == handle.nodeID }) else {
            return nil
        }
        let cardRect = snapshot.nodeRects[sourceNode.id] ?? sourceNode.frameRect
        let isScopedRoot = (sourceNode.id == store.activeChildMindMapOwnerID) || (sourceNode.id == store.focusedBranchNodeID)
        let isRoot = (sourceNode.parentID == nil) || isScopedRoot

        var createdNode: MindMapNode? = nil

        switch handle.kind {
        case .child:
            let pos = (snapshot.layoutStyle == .treeDown)
                ? CGPoint(x: cardRect.minX, y: cardRect.maxY + 72.0)
                : CGPoint(x: cardRect.maxX + 72.0, y: cardRect.minY)
            createdNode = store.createNodeInteractive(
                title: "新建子卡片",
                parentID: sourceNode.id,
                colorIndex: sourceNode.colorIndex,
                x: Double(pos.x),
                y: Double(pos.y),
                undoActionName: "新建子卡片"
            )

        case .siblingBefore, .siblingAfter:
            let placeBefore = handle.kind == .siblingBefore
            let pos: CGPoint
            if isScopedRoot {
                if snapshot.layoutStyle == .treeDown {
                    pos = CGPoint(
                        x: placeBefore ? cardRect.minX - 72.0 : cardRect.maxX + 72.0,
                        y: cardRect.maxY + 72.0
                    )
                } else {
                    pos = CGPoint(
                        x: cardRect.maxX + 72.0,
                        y: placeBefore ? cardRect.minY - 72.0 : cardRect.maxY + 24.0
                    )
                }
            } else if snapshot.layoutStyle == .treeDown {
                pos = CGPoint(
                    x: placeBefore ? cardRect.minX - 268.0 : cardRect.maxX + 48.0,
                    y: cardRect.minY
                )
            } else {
                pos = CGPoint(
                    x: cardRect.minX,
                    y: placeBefore ? cardRect.minY - 114.0 : cardRect.maxY + 32.0
                )
            }

            let title = isScopedRoot ? "新建子卡片" : "新建同级卡片"
            let parentID: String? = isScopedRoot ? sourceNode.id : sourceNode.parentID
            if let created = store.createNodeInteractive(
                title: title,
                parentID: parentID,
                colorIndex: sourceNode.colorIndex,
                x: Double(pos.x),
                y: Double(pos.y),
                undoActionName: title
            ) {
                if !isScopedRoot {
                    store.reorderNodeRelativeToSibling(
                        movingID: created.id, targetSiblingID: sourceNode.id, placeBefore: placeBefore
                    )
                } else if placeBefore {
                    store.reparentNode(nodeID: created.id, newParentID: sourceNode.id, insertIndex: 0)
                }
                if !isScopedRoot || placeBefore {
                    store.focusedNodeID = created.id
                    store.selectedNodeIDs = [created.id]
                    createdNode = store.nodes.first(where: { $0.id == created.id }) ?? created
                } else {
                    createdNode = created
                }
            }

        case .parentOrReverseChild:
            let pos = (snapshot.layoutStyle == .treeDown)
                ? CGPoint(x: cardRect.minX, y: cardRect.minY - 124.0)
                : CGPoint(x: cardRect.minX - 280.0, y: cardRect.minY)
            if !isRoot {
                createdNode = store.insertParentWrappingNode(around: sourceNode.id, preferredOrigin: pos)
            } else {
                createdNode = store.createNodeInteractive(
                    title: "新建子卡片",
                    parentID: sourceNode.id,
                    colorIndex: sourceNode.colorIndex,
                    x: Double(pos.x),
                    y: Double(pos.y),
                    undoActionName: "新建子卡片"
                )
            }
        }

        if let createdNode {
            syncWithStore(store, forceRebuildLayout: true)
            controller?.beginInlineEditingNode(createdNode.id)
            syncSelectionViewportOverlays()
        }
        return createdNode
    }

    func hitTestSelectedQuickAddHandle(at worldPt: CGPoint) -> SelectedQuickAddHandle? {
        guard showsSelectedNodeControls, NSEvent.modifierFlags.contains(.option) else { return nil }
        guard let store, store.selectedNodeIDs.count == 1,
              let selID = store.selectedNodeIDs.first,
              let node = snapshot.nodeByID[selID],
              let rect = snapshot.nodeRects[selID] else { return nil }
        for handle in selectedNodeQuickAddHandles(for: node, cardRect: rect) {
            if handle.hitRect.contains(worldPt) {
                return handle
            }
        }
        return nil
    }

    enum SelectedFooterAction: CaseIterable {
        case edit, link, review, source
    }

    private func selectedFooterActions(
        for node: MindMapNode, cardRect: CGRect
    ) -> [(action: SelectedFooterAction, rect: CGRect)] {
        let unit = 1.0 / max(0.65, zoomScale)
        let diameter = 17.0 * unit
        let leftActions: [SelectedFooterAction] = [.edit, .link, .review]
        var actions = leftActions.enumerated().map { index, action in
            let center = CGPoint(
                x: cardRect.minX + (12.0 + CGFloat(index) * 23.0) * unit,
                y: cardRect.maxY
            )
            return (action: action, rect: CGRect(
                x: center.x - diameter * 0.5, y: center.y - diameter * 0.5,
                width: diameter, height: diameter
            ))
        }
        if node.documentID != nil || node.excerptID != nil || !node.mergedExcerptIDs.isEmpty {
            actions.append((action: .source, rect: CGRect(
                x: cardRect.maxX - diameter * 0.5, y: cardRect.maxY - diameter * 0.5,
                width: diameter, height: diameter
            )))
        }
        return actions
    }

    func hitTestSelectedFooterAction(
        at point: CGPoint
    ) -> (nodeID: String, action: SelectedFooterAction)? {
        guard showsSelectedNodeControls, let store, store.selectedNodeIDs.count == 1,
              let nodeID = store.selectedNodeIDs.first,
              let node = snapshot.nodeByID[nodeID], let rect = snapshot.nodeRects[nodeID] else { return nil }
        // A neighboring card drawn above this control keeps its own ordinary click target.
        if let coveringNodeID = snapshot.nodeSpatialIndex.topmostHit(at: point, slop: 0),
           coveringNodeID != nodeID { return nil }
        for item in selectedFooterActions(for: node, cardRect: rect) {
            if item.rect.insetBy(dx: -3.0, dy: -3.0).contains(point) {
                return (nodeID, item.action)
            }
        }
        return nil
    }

    func footerActionTitle(_ action: SelectedFooterAction) -> String {
        switch action {
        case .edit: return "编辑卡片"
        case .link: return "连接卡片"
        case .review: return "添加到复习 / 移出复习"
        case .source: return "回到原文"
        }
    }

    func drawSelectedFooterActions(
        for node: MindMapNode, cardRect: CGRect, in ctx: CGContext, palette: AexusThemePalette
    ) {
        let unit = 1.0 / max(0.65, zoomScale)
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [])
        for item in selectedFooterActions(for: node, cardRect: cardRect) {
            let rect = item.rect
            ctx.setFillColor(palette.cardBackground.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(1.1 * unit)
            ctx.strokeEllipse(in: rect.insetBy(dx: 0.45 * unit, dy: 0.45 * unit))
            let iconRect = rect.insetBy(dx: 4.0 * unit, dy: 4.0 * unit)
            switch item.action {
            case .edit:
                ReaderNodeCardRenderer.drawVectorCommentGlyph(
                    in: ctx, rect: iconRect, color: palette.accent.cgColor
                )
            case .link:
                ctx.saveGState()
                ctx.translateBy(x: rect.midX, y: rect.midY)
                ctx.scaleBy(x: unit * 0.65, y: unit * 0.65)
                ReaderNodeCardRenderer.drawVectorChainLinkGlyph(
                    in: ctx, center: .zero, color: palette.accent.cgColor
                )
                ctx.restoreGState()
            case .review:
                let star = CGMutablePath()
                for index in 0..<10 {
                    let angle = -.pi / 2.0 + Double(index) * .pi / 5.0
                    let radius = (index.isMultiple(of: 2) ? 4.8 : 2.1) * unit
                    let point = CGPoint(
                        x: rect.midX + CGFloat(cos(angle)) * radius,
                        y: rect.midY + CGFloat(sin(angle)) * radius
                    )
                    if index == 0 { star.move(to: point) } else { star.addLine(to: point) }
                }
                star.closeSubpath()
                ctx.addPath(star)
                ctx.setFillColor(palette.accent.cgColor)
                if store?.isNodeInReviewDeck(node.id) == true { ctx.fillPath() } else { ctx.strokePath() }
            case .source:
                ctx.setLineWidth(1.3 * unit)
                ctx.move(to: CGPoint(x: iconRect.minX, y: iconRect.midY))
                ctx.addLine(to: CGPoint(x: iconRect.maxX, y: iconRect.midY))
                ctx.move(to: CGPoint(x: iconRect.midX, y: iconRect.minY))
                ctx.addLine(to: CGPoint(x: iconRect.maxX, y: iconRect.midY))
                ctx.addLine(to: CGPoint(x: iconRect.midX, y: iconRect.maxY))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    func drawSelectedQuickAddHandles(for node: MindMapNode, cardRect: CGRect, in ctx: CGContext, palette: AexusThemePalette) {
        let handles = selectedNodeQuickAddHandles(for: node, cardRect: cardRect)
        ctx.saveGState()
        for handle in handles {
            let isHovered = hoveredQuickAddHandle?.nodeID == handle.nodeID && hoveredQuickAddHandle?.edge == handle.edge
            let rect = handle.visualRect

            // Subtle outer halo ring matching canvas surface so handle pops cleanly against wires/cards
            ctx.setFillColor(palette.mindMapBackground.cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: -1.5, dy: -1.5))

            if isHovered {
                ctx.setFillColor(palette.accent.cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(palette.onAccentForeground.cgColor)
            } else {
                ctx.setFillColor(palette.cardElevatedBackground.cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(palette.accent.withOpacity(0.82).cgColor)
                ctx.setLineWidth(1.25)
                ctx.strokeEllipse(in: rect.insetBy(dx: 0.6, dy: 0.6))
                ctx.setStrokeColor(palette.accent.cgColor)
            }

            let arm: CGFloat = (handle.kind == .child ? 4.2 : 3.6) + (isHovered ? 0.5 : 0.0)
            ctx.setLineWidth(1.55)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: rect.midX - arm, y: rect.midY))
            ctx.addLine(to: CGPoint(x: rect.midX + arm, y: rect.midY))
            ctx.move(to: CGPoint(x: rect.midX, y: rect.midY - arm))
            ctx.addLine(to: CGPoint(x: rect.midX, y: rect.midY + arm))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    func hitTestOuterCollapseOrPortNode(at worldPt: CGPoint) -> String? {
        let searchBox = CGRect(x: worldPt.x - 32, y: worldPt.y - 32, width: 64, height: 64)
        let nearby = snapshot.nodeSpatialIndex.queryEntries(intersecting: searchBox)
        for entry in nearby.reversed() {
            guard let rect = snapshot.nodeRects[entry.id] else { continue }
            let hidden = snapshot.hiddenDescendantCounts[entry.id] ?? 0
            if hidden > 0 {
                let badge = ReaderNodeCardRenderer.collapsedPortBadgeWorldRect(
                    for: rect,
                    count: hidden,
                    layoutStyle: snapshot.layoutStyle
                ).insetBy(dx: -4, dy: -4)
                if badge.contains(worldPt) {
                    return entry.id
                }
            } else if (snapshot.childIDsByParent[entry.id]?.isEmpty == false)
                && snapshot.layoutStyle != .radial
                && snapshot.layoutStyle != .freeform {
                let port = ReaderNodeCardRenderer.expandedBranchPortWorldRect(
                    for: rect,
                    layoutStyle: snapshot.layoutStyle
                ).insetBy(dx: -4.5, dy: -4.5)
                if port.contains(worldPt) {
                    return entry.id
                }
            }
        }
        return nil
    }

    func drawHoverPorts(for node: MindMapNode, cardRect: CGRect, in ctx: CGContext, palette: AexusThemePalette) {
        guard isEligibleForLeafQuickAddPort(node.id) else { return }
        let portRect = leafQuickAddPortVisualRect(for: cardRect)
        let wireColor = ReaderNodeCardRenderer.branchWireCGColor(colorIndex: node.colorIndex, palette: palette)

        ctx.saveGState()
        // Subtle 6pt stem connecting outer leaf `+` port to card edge
        ctx.setStrokeColor(wireColor)
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)
        if snapshot.layoutStyle == .treeDown {
            ctx.move(to: CGPoint(x: cardRect.midX, y: cardRect.maxY - 0.5))
            ctx.addLine(to: CGPoint(x: portRect.midX, y: portRect.minY))
        } else {
            ctx.move(to: CGPoint(x: cardRect.maxX - 0.5, y: cardRect.midY))
            ctx.addLine(to: CGPoint(x: portRect.minX, y: portRect.midY))
        }
        ctx.strokePath()

        ctx.setFillColor(palette.accent.cgColor)
        ctx.fillEllipse(in: portRect)

        ctx.setStrokeColor(palette.onAccentForeground.cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        let arm: CGFloat = 3.4
        ctx.move(to: CGPoint(x: portRect.midX - arm, y: portRect.midY))
        ctx.addLine(to: CGPoint(x: portRect.midX + arm, y: portRect.midY))
        ctx.move(to: CGPoint(x: portRect.midX, y: portRect.midY - arm))
        ctx.addLine(to: CGPoint(x: portRect.midX, y: portRect.midY + arm))
        ctx.strokePath()
        ctx.restoreGState()
    }

}
