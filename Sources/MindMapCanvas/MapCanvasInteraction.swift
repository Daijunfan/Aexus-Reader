import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Native pointer, keyboard, context-menu and clipboard actions.
extension MapCanvas {
    // MARK: Native pointer and keyboard interaction
    func updateCanvasTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseMoved,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(area); tracking = area
        super.updateTrackingAreas()
    }
    func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow,from:nil) }

    func imageRect(for node: CanvasNode) -> CGRect? {
        if let resize = imageResize, resize.topic == node.topic.id { return resize.preview }
        return node.topic.imageDisplayRect(in: node.frame.insetBy(dx: 8, dy: 8))
    }

    private func imageCorners(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    func drawImageHandles(_ rect: CGRect, ctx: CGContext) {
        let side = 7 / camera.scale
        ctx.saveGState()
        ctx.setStrokeColor(chromeAccent.cgColor)
        ctx.setLineWidth(1 / camera.scale)
        ctx.stroke(rect)
        for point in imageCorners(rect) {
            let handle = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
            let path = CGPath(roundedRect: handle, cornerWidth: 1.5 / camera.scale,
                              cornerHeight: 1.5 / camera.scale, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(paper.cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func imageResizeHit(_ point: CGPoint) -> CanvasImageResize? {
        guard let store else { return nil }
        let radius = 7 / camera.scale
        var closest: CanvasImageResize?
        var closestDistance = CGFloat.infinity
        for id in store.selection.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let node = nodes[id], let data = node.topic.image,
                  let rect = imageRect(for: node) else { continue }
            let corners = imageCorners(rect)
            for (index, corner) in corners.enumerated() {
                let dx = point.x - corner.x, dy = point.y - corner.y
                guard abs(dx) <= radius, abs(dy) <= radius else { continue }
                // Handles overlap at overview zoom. Uniform camera scaling means
                // nearest world distance also selects the nearest screen corner.
                let distance = dx * dx + dy * dy
                guard distance < closestDistance, nodeImage(node) != nil else { continue }
                closestDistance = distance
                closest = CanvasImageResize(
                    topic: id, sheet: store.sheet.id, revision: store.revision, image: data,
                    originalSize: rect.size, opposite: corners[(index + 2) % 4],
                    sign: CGPoint(x: index == 0 || index == 3 ? -1 : 1, y: index < 2 ? -1 : 1),
                    grabOffset: CGPoint(x: dx, y: dy), preview: rect)
                if distance == 0 { return closest }
            }
        }
        return closest
    }

    private func updateImageResize(at point: CGPoint) {
        guard var resize = imageResize else { return }
        let proposed = CGSize(width: max(1, (point.x - resize.grabOffset.x - resize.opposite.x) * resize.sign.x),
                              height: max(1, (point.y - resize.grabOffset.y - resize.opposite.y) * resize.sign.y))
        let size = TopicMedia.resizedImageSize(from: resize.originalSize, to: proposed)
        resize.preview = CGRect(x: resize.sign.x < 0 ? resize.opposite.x - size.width : resize.opposite.x,
                                y: resize.sign.y < 0 ? resize.opposite.y - size.height : resize.opposite.y,
                                width: size.width, height: size.height)
        imageResize = resize
        needsDisplay = true
    }

    func stopAutoPan() {
        autoPanActive = false
        lastAutoPanTimestamp = 0
        lastDragScreenPoint = nil
        if cameraMotion == nil, sceneMotion == nil, zoomHUDDeadline == 0,
           !hasTransientAnimation, !hasHoverAnimation {
            stopAnimationLink()
        }
    }

    func stopHoverDwellTimer() {
        hoverDwellTimer?.invalidate()
        hoverDwellTimer = nil
        hoverDwellTopicID = nil
    }

    private func updateAutoPan(for screenPoint: CGPoint) {
        lastDragScreenPoint = screenPoint
        let edgeMargin = CanvasTokens.Interaction.autoPanEdgeMargin
        let nearEdge = screenPoint.x < edgeMargin || screenPoint.x > bounds.width - edgeMargin
            || screenPoint.y < edgeMargin || screenPoint.y > bounds.height - edgeMargin
        if nearEdge {
            if !autoPanActive {
                autoPanActive = true
                lastAutoPanTimestamp = motionTime
                startAnimationLink()
            }
        } else {
            stopAutoPan()
        }
    }

    @discardableResult
    func stepAutoPan(at timestamp: CFTimeInterval) -> Bool {
        guard autoPanActive, let p = lastDragScreenPoint,
              (dragID != nil || marquee != nil || relationHandle != nil || relationEndpointDrag != nil || dragCalloutTopicID != nil) else {
            if autoPanActive { stopAutoPan() }
            return false
        }
        let dt = lastAutoPanTimestamp > 0 ? min(0.05, max(0, timestamp - lastAutoPanTimestamp)) : (1.0 / 120.0)
        lastAutoPanTimestamp = timestamp
        guard dt > 0 else { return false }
        let margin = CanvasTokens.Interaction.autoPanEdgeMargin
        let maxStep = CanvasTokens.Interaction.autoPanMaxSpeedPerSecond * CGFloat(dt)
        var dx: CGFloat = 0, dy: CGFloat = 0
        if p.x < margin { dx = maxStep * (1 - max(0, p.x) / margin) }
        else if p.x > bounds.width - margin { dx = -maxStep * (1 - max(0, bounds.width - p.x) / margin) }
        if p.y < margin { dy = maxStep * (1 - max(0, p.y) / margin) }
        else if p.y > bounds.height - margin { dy = -maxStep * (1 - max(0, bounds.height - p.y) / margin) }
        guard dx != 0 || dy != 0 else { stopAutoPan(); return false }
        camera.translation.x += dx
        camera.translation.y += dy
        if let start = mouseStart, marquee != nil || dragCalloutTopicID != nil {
            let shifted = CGPoint(x: start.x + dx, y: start.y + dy)
            mouseStart = shifted
            if dragCalloutTopicID != nil {
                dragCalloutPreviewOffset = CGPoint(
                    x: (p.x - shifted.x) / camera.scale,
                    y: (p.y - shifted.y) / camera.scale
                )
            }
        }
        let w = camera.world(p)
        if dragID != nil {
            dragWorldPoint = CGPoint(x: w.x + dragOffset.x, y: w.y + dragOffset.y)
            updateDragFeedback()
        } else if relationHandle != nil {
            relationPreview = w
        } else if var ep = relationEndpointDrag {
            ep.currentWorld = w
            ep.targetTopic = hit(w)
            relationEndpointDrag = ep
        }
        return true
    }

    private func scheduleHoverDwellIfNeeded(target: UUID?) {
        guard let target, let node = nodes[target], node.topic.collapsed, !node.topic.children.isEmpty else {
            stopHoverDwellTimer()
            return
        }
        if hoverDwellTopicID == target { return }
        stopHoverDwellTimer()
        hoverDwellTopicID = target
        hoverDwellTimer = Timer.scheduledTimer(withTimeInterval: CanvasTokens.Motion.hoverDwellExpandDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.dragID != nil, self.dragTarget == target, let store = self.store else { return }
                store.modifyTopic(target) { $0.collapsed = false }
                self.stopHoverDwellTimer()
                self.refresh()
            }
        }
    }

    func cancelPointerInteraction() {
        stopAutoPan()
        stopHoverDwellTimer()
        if panning || rightMousePanning { NSCursor.pop() }
        panning = false
        rightMousePanning = false
        rightMouseStart = nil
        minimapPanning = false
        imageResize = nil
        widthResize = nil
        mouseStart = nil
        dragID = nil
        dragTarget = nil
        dragWorldPoint = nil
        dragInsertion = nil
        dragCueIdentity = nil
        dragCueMotion = nil
        presentedDragCue = nil
        dragTargetGlow.removeAll(keepingCapacity: true)
        dragLiftBegan = nil
        dragLiftFraction = 1
        dragForbidden.removeAll(keepingCapacity: true)
        dragGroup.removeAll(keepingCapacity: true)
        dragGroupSet.removeAll(keepingCapacity: true)
        dragCalloutTopicID = nil
        dragCalloutPreviewOffset = nil
        relationHandle = nil
        relationPreview = nil
        relationEndpointDrag = nil
        marquee = nil
        didDrag = false
        pressedOverflowPillTopicID = nil
        if cameraMotion == nil, sceneMotion == nil, zoomHUDDeadline == 0, !hasTransientAnimation, !hasHoverAnimation { stopAnimationLink() }
        updateCursorForCurrentState()
    }

    private func moveMinimapViewport(to point: CGPoint, animated: Bool = false) {
        guard !worldBounds.isNull, !worldBounds.isInfinite else { return }
        sampleCamera(at: motionTime)
        let rect = minimapRect
        let clamped = CGPoint(x: max(rect.minX, min(rect.maxX, point.x)),
                              y: max(rect.minY, min(rect.maxY, point.y)))
        let world = clamped.applying(minimapTransform().inverted())
        var target = camera
        target.translation = CGPoint(x: bounds.midX - world.x * camera.scale,
                                     y: bounds.midY - world.y * camera.scale)
        moveCamera(to: target, animated: animated)
    }

    private func deleteSelectedItem() {
        guard let store else { return }
        if store.selectedAnnotation != nil {
            activeRelation = nil
            relationHandle = nil
            relationPreview = nil
            relationEndpointDrag = nil
            store.deleteSelectedAnnotation()
            return
        }
        if !store.selection.isEmpty { activeRelation = nil }
        if let id = activeRelation {
            activeRelation = nil
            relationHandle = nil
            relationPreview = nil
            store.deleteRelationship(id)
        } else {
            store.deleteSelection()
        }
    }

    private func paintedAbove(_ a: UUID, _ b: UUID) -> Bool {
        let priorityA = store?.selection.contains(a) == true ? 2 : a == hoverID ? 1 : 0
        let priorityB = store?.selection.contains(b) == true ? 2 : b == hoverID ? 1 : 0
        if priorityA != priorityB { return priorityA > priorityB }
        let depthA = nodes[a]?.depth ?? 0, depthB = nodes[b]?.depth ?? 0
        if depthA != depthB { return depthA > depthB }
        return (nodePaintRanks[a] ?? 0) > (nodePaintRanks[b] ?? 0)
    }

    func hit(_ world: CGPoint) -> UUID? {
        let r = CGRect(x: world.x - 1, y: world.y - 1, width: 2, height: 2)
        var topID: UUID?
        for id in nodeIndex.query(r) {
            guard let node = nodes[id] else { continue }
            let shape = effectiveShape(for: node.topic, depth: node.depth)
            let usesFrame = shape.contains("underline") || shape.contains("none") || shape == "bracket"
            guard usesFrame ? node.frame.contains(world) : presentedOutline(node).contains(world) else { continue }

            let candidateID = node.topic.id
            if let topID, !paintedAbove(candidateID, topID) { continue }
            topID = candidateID
        }
        return topID
    }

    func calloutHit(_ world: CGPoint) -> UUID? {
        guard camera.scale > 0.24 else { return nil }
        let r = CGRect(x: world.x - 2, y: world.y - 2, width: 4, height: 4)
        for id in nodePaintIndex.query(r).sorted(by: paintedAbove) {
            guard let callout = callouts[id] else { continue }
            if callout.path.contains(world) || callout.tail.contains(world) { return id }
        }
        return nil
    }

    func boundaryHit(_ world: CGPoint) -> UUID? {
        guard let sheet = store?.sheet else { return nil }
        let tol = max(6, 7 / camera.scale)
        for boundary in sheet.boundaries.reversed() {
            guard let raw = boundaryBounds[boundary.id], !raw.isNull else { continue }
            let box = AnnotationLayout.boundaryBox(for: raw)
            if let pill = boundaryTitlePillRect(for: boundary, box: box),
               pill.insetBy(dx: -3 / camera.scale, dy: -3 / camera.scale).contains(world) {
                return boundary.id
            }
            let outer = box.insetBy(dx: -tol, dy: -tol)
            let inner = box.insetBy(dx: tol, dy: tol)
            if outer.contains(world) && !inner.contains(world) {
                return boundary.id
            }
        }
        return nil
    }

    func summaryHit(_ world: CGPoint) -> UUID? {
        guard let sheet = store?.sheet else { return nil }
        let tol = max(6, 7 / camera.scale)
        let rootMidX = nodes[sheet.root.id]?.frame.midX ?? 0
        for summary in sheet.summaries.reversed() {
            if let label = summaryLabels[summary.id],
               label.rect.insetBy(dx: -9, dy: -6).contains(world) {
                return summary.id
            }
            guard let raw = summaryBounds[summary.id], !raw.isNull else { continue }
            let left = raw.midX < rootMidX
            let sign: CGFloat = left ? -1 : 1
            let x = (left ? raw.minX : raw.maxX) + 15 * sign
            let braceRect = CGRect(x: min(x, x + 24 * sign), y: raw.minY, width: 24, height: raw.height)
                .insetBy(dx: -tol, dy: -tol)
            if braceRect.contains(world) { return summary.id }
        }
        return nil
    }

    func relationshipHit(_ world: CGPoint) -> UUID? {
        guard let sheet = store?.sheet else { return nil }
        let tol = 8 / camera.scale
        for r in sheet.relationships.reversed() {
            guard let c = relationCurves[r.id],
                  (relationshipPaintBounds[r.id] ?? c.bounds).insetBy(dx: -tol - 4, dy: -tol - 4).contains(world) else { continue }
            if let pill = relationshipLabelPillRect(for: r, curve: c),
               pill.insetBy(dx: -3 / camera.scale, dy: -3 / camera.scale).contains(world) {
                return r.id
            }
            let isStraight = r.lineShape?.lowercased() == "straight"
            if isStraight {
                let steps = 24
                if (0...steps).contains(where: { i in
                    let t = CGFloat(i) / CGFloat(steps)
                    let pt = CGPoint(x: c.a.x + (c.b.x - c.a.x) * t, y: c.a.y + (c.b.y - c.a.y) * t)
                    return hypot(pt.x - world.x, pt.y - world.y) < tol
                }) { return r.id }
            } else {
                if (0...48).contains(where: { i in
                    let pt = c.point(CGFloat(i) / 48)
                    return hypot(pt.x - world.x, pt.y - world.y) < tol
                }) { return r.id }
            }
        }
        return nil
    }

    private func taskCheckboxHit(_ world: CGPoint) -> UUID? {
        guard camera.scale > CanvasTokens.Interaction.detailsScaleThreshold else { return nil }
        let r = CGRect(x: world.x - 2, y: world.y - 2, width: 4, height: 4)
        for id in nodeIndex.query(r).sorted(by: paintedAbove) {
            guard let node = nodes[id], let box = taskCheckboxRect(for: node) else { continue }
            if box.insetBy(dx: -3, dy: -3).contains(world) { return id }
        }
        return nil
    }

    private func labelBadgeHit(_ world: CGPoint) -> UUID? {
        guard camera.scale > CanvasTokens.Interaction.detailsScaleThreshold else { return nil }
        let r = CGRect(x: world.x - 2, y: world.y - 2, width: 4, height: 4)
        for id in nodeIndex.query(r).sorted(by: paintedAbove) {
            guard let badges = labelBadges[id] else { continue }
            if badges.contains(where: { $0.rect.insetBy(dx: -2, dy: -2).contains(world) }) { return id }
        }
        return nil
    }

    private func widthResizeHit(_ world: CGPoint) -> CanvasWidthResize? {
        guard let store, store.selection.count == 1, let id = store.selectedID,
              editingNode != id, let node = nodes[id], camera.scale > CanvasTokens.Interaction.widthResizeScaleThreshold else { return nil }
        let handles = widthResizeHandles(for: node)
        let pad = 4 / camera.scale
        if handles.right.insetBy(dx: -pad, dy: -pad).contains(world) {
            return CanvasWidthResize(topic: id, side: 1, startWorldX: world.x,
                                     initialWidth: node.frame.width, currentWidth: node.frame.width)
        }
        if handles.left.insetBy(dx: -pad, dy: -pad).contains(world) {
            return CanvasWidthResize(topic: id, side: -1, startWorldX: world.x,
                                     initialWidth: node.frame.width, currentWidth: node.frame.width)
        }
        return nil
    }

    private func quickAddHit(_ world: CGPoint) -> UUID? {
        guard let id = hoverID, editingNode != id, camera.scale > CanvasTokens.Interaction.quickAddScaleThreshold,
              let node = nodes[id], let rect = quickAddRect(for: node) else { return nil }
        return rect.insetBy(dx: -3, dy: -3).contains(world) ? id : nil
    }

    private func detailsBadgeHit(_ world: CGPoint) -> (topicID: UUID, badge: CanvasDetailsBadge)? {
        let padding = min(6, 2 / camera.scale)
        let region = CGRect(x: world.x - padding, y: world.y - padding,
                            width: 2 * padding, height: 2 * padding)
        let foregroundBody = hit(world)
        var best: (topicID: UUID, badge: CanvasDetailsBadge, distance: CGFloat)?
        for id in nodePaintIndex.query(region) {
            guard let node = nodes[id], camera.scale > CanvasTokens.Interaction.detailsScaleThreshold || id == rootID
                || store?.selection.contains(id) == true || searchMatches.contains(id) else { continue }
            if let foregroundBody, foregroundBody != id, paintedAbove(foregroundBody, id) { continue }
            for badge in detailsBadges(for: node) where badge.rect.insetBy(dx: -padding, dy: -padding).contains(world) {
                let distance = hypot(world.x - badge.rect.midX, world.y - badge.rect.midY)
                if let current = best {
                    if id == current.topicID {
                        if distance >= current.distance { continue }
                    } else if !paintedAbove(id, current.topicID) { continue }
                }
                best = (id, badge, distance)
            }
        }
        return best.map { (topicID: $0.topicID, badge: $0.badge) }
    }

    private func collapseHit(_ world: CGPoint) -> UUID? {
        let r = CGRect(x: world.x - 2, y: world.y - 2, width: 4, height: 4)
        return nodeIndex.query(r).sorted(by: paintedAbove).first { id in
            guard let n = nodes[id], !n.topic.children.isEmpty,
                  n.topic.collapsed || store?.selection.contains(id) == true || hoverID == id else { return false }
            return collapseRect(n).insetBy(dx: -3, dy: -3).contains(world)
        }
    }

    private func currentPointerScreenPoint() -> CGPoint? {
        guard let window else { return nil }
        let screenPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(screenPoint) ? screenPoint : nil
    }

    func overflowPillHit(_ worldPoint: CGPoint) -> UUID? {
        guard !overflowPillRects.isEmpty else { return nil }
        let expand = CanvasTokens.Overflow.hitExpansion / max(0.5, camera.scale)
        var bestID: UUID?
        for (id, rect) in overflowPillRects {
            guard nodes[id] != nil, editingNode != id else { continue }
            if rect.insetBy(dx: -expand, dy: -expand).contains(worldPoint) {
                if let current = bestID {
                    if paintedAbove(id, current) { bestID = id }
                } else {
                    bestID = id
                }
            }
        }
        return bestID
    }

    func updateCursorForCurrentState(at explicitPoint: CGPoint? = nil, modifierFlags: NSEvent.ModifierFlags? = nil) {
        guard ownsCamera, !isHiddenOrHasHiddenAncestor, window != nil else { return }
        if panning || rightMousePanning {
            NSCursor.closedHand.set()
            return
        }
        if store?.pendingRelationshipSourceID != nil {
            NSCursor.crosshair.set()
            return
        }
        if widthResize != nil {
            NSCursor.resizeLeftRight.set()
            return
        }
        guard let screenPoint = explicitPoint ?? currentPointerScreenPoint(),
              bounds.contains(screenPoint) else {
            return
        }
        let flags = modifierFlags ?? NSEvent.modifierFlags
        if editor == nil, spaceDown || flags.contains(.option) {
            NSCursor.openHand.set()
            return
        }
        let overMinimap = store?.showMinimap == true && minimapRect.contains(screenPoint) && !worldBounds.isNull
        guard !overMinimap else {
            NSCursor.arrow.set()
            return
        }
        let p = camera.world(screenPoint)
        if widthResizeHit(p) != nil {
            NSCursor.resizeLeftRight.set()
        } else if detailsBadgeHit(p) != nil || taskCheckboxHit(p) != nil || quickAddHit(p) != nil
                    || collapseHit(p) != nil || labelBadgeHit(p) != nil || overflowPillHit(p) != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    func handleFlagsChanged(with event: NSEvent) {
        updateCursorForCurrentState(modifierFlags: event.modifierFlags)
    }

    func handleMouseMoved(with event: NSEvent) {
        let screenPoint = point(event)
        let p = camera.world(screenPoint)
        if store?.pendingRelationshipSourceID != nil {
            pendingRelationMouseWorld = p
            let hovered = hit(p)
            pendingRelationHoverTarget = (hovered != store?.pendingRelationshipSourceID) ? hovered : nil
            NSCursor.crosshair.set()
            needsDisplay = true
            return
        }
        let overMinimap = store?.showMinimap == true && minimapRect.contains(screenPoint) && !worldBounds.isNull
        let panModifier = spaceDown || event.modifierFlags.contains(.option)
        let canInteract = ownsCamera && !isHiddenOrHasHiddenAncestor && !panModifier && !overMinimap
        let details = canInteract ? detailsBadgeHit(p) : nil
        let checkbox = canInteract ? taskCheckboxHit(p) : nil
        let quickAdd = canInteract ? quickAddHit(p) : nil
        let collapse = canInteract ? collapseHit(p) : nil
        let labelBadge = canInteract ? labelBadgeHit(p) : nil
        let overflowPill = canInteract ? overflowPillHit(p) : nil
        let widthHandle = canInteract ? widthResizeHit(p) : nil
        let next = overMinimap ? nil : (details?.topicID ?? overflowPill ?? quickAdd ?? hit(p) ?? collapse)
        if !panning && !rightMousePanning {
            if panModifier && editor == nil { NSCursor.openHand.set() }
            else if widthHandle != nil { NSCursor.resizeLeftRight.set() }
            else if details != nil || checkbox != nil || quickAdd != nil || collapse != nil || labelBadge != nil || overflowPill != nil {
                NSCursor.pointingHand.set()
            } else { NSCursor.arrow.set() }
        }
        let nextDetailsBadge: (topicID: UUID, kind: CanvasDetailsBadge.Kind)? = details.map { ($0.topicID, $0.badge.kind) }
        let detailsBadgeChanged = hoverDetailsBadge?.topicID != nextDetailsBadge?.topicID
            || hoverDetailsBadge?.kind != nextDetailsBadge?.kind
        let overflowChanged = hoverOverflowTopicID != overflowPill
        let hoverChanged = next != hoverID || collapse != hoverCollapseID || quickAdd != hoverQuickAddID
            || detailsBadgeChanged || overflowChanged
        if hoverChanged {
            let affected = Set([hoverID, next, hoverCollapseID, collapse, hoverQuickAddID, quickAdd,
                                hoverDetailsBadge?.topicID, nextDetailsBadge?.topicID,
                                hoverOverflowTopicID, overflowPill].compactMap { $0 })
            hoverID = next
            hoverCollapseID = collapse
            hoverQuickAddID = quickAdd
            hoverDetailsBadge = nextDetailsBadge
            hoverOverflowTopicID = overflowPill
            if allowsAnimation {
                if let next, hoverProgress[next] == nil { hoverProgress[next] = 0 }
                if let collapse, collapseHoverProgress[collapse] == nil { collapseHoverProgress[collapse] = 0 }
                if let quickAdd, quickAddHoverProgress[quickAdd] == nil { quickAddHoverProgress[quickAdd] = 0 }
                lastHoverTimestamp = motionTime
                startAnimationLink()
            } else {
                settleHoverAnimation()
            }
            invalidateHoverTopics(Array(affected), recordDiagnostics: true)
        }
    }
    func handleMouseExited(with event: NSEvent) {
        if !panning && !rightMousePanning { NSCursor.arrow.set() }
        let affected = Set([hoverID, hoverCollapseID, hoverQuickAddID, hoverDetailsBadge?.topicID, hoverOverflowTopicID].compactMap { $0 })
        guard !affected.isEmpty else { return }
        hoverID = nil
        hoverCollapseID = nil
        hoverQuickAddID = nil
        hoverDetailsBadge = nil
        hoverOverflowTopicID = nil
        if allowsAnimation {
            lastHoverTimestamp = motionTime
            startAnimationLink()
        } else {
            settleHoverAnimation()
        }
        invalidateHoverTopics(Array(affected), recordDiagnostics: true)
    }

    func invalidateHoverTopics(_ topicIDs: [UUID], recordDiagnostics: Bool) {
        if recordDiagnostics {
            hoverInvalidationSequence &+= 1
            hoverInvalidationFullView = false
            hoverInvalidationRectCount = 0
            hoverInvalidationArea = 0
        }
        guard cameraMotion == nil, sceneMotion == nil, imageResize == nil,
              dragID == nil, !panning, !minimapPanning, marquee == nil,
              relationHandle == nil else {
            if recordDiagnostics {
                hoverInvalidationFullView = true
                hoverInvalidationRectCount = 1
                hoverInvalidationArea = max(0, bounds.width) * max(0, bounds.height)
            }
            needsDisplay = true
            return
        }
        // The cached paint bounds include callouts, collapse badges and text.
        // Add screen-space padding for selection rings, hover scale and antialiasing.
        let pad = CanvasTokens.Hover.damagePadding
        for id in topicIDs {
            guard let world = presentedPaintBounds(id) else { continue }
            let damage = backingAlignedRect(camera.screen(world).insetBy(dx: -pad, dy: -pad),
                                            options: .alignAllEdgesOutward).intersection(bounds)
            if !damage.isEmpty {
                if recordDiagnostics {
                    hoverInvalidationRectCount += 1
                    hoverInvalidationArea += damage.width * damage.height
                }
                setNeedsDisplay(damage)
            }
        }
    }
    private func postTopicPopover(topicID: UUID, kind: String) {
        NotificationCenter.default.post(
            name: Notification.Name("AexusOpenTopicPopover"),
            object: self,
            userInfo: ["topicID": topicID.uuidString, "kind": kind]
        )
    }

    private func openTopicHyperlink(topicID: UUID, store: MindStore) -> Bool {
        guard let raw = store.sheet.find(topicID)?.link?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return false }
        if raw.lowercased().hasPrefix("xmind:#") {
            let encoded = String(raw.dropFirst(7))
            let reference = encoded.removingPercentEncoding ?? encoded
            if store.navigateToTopic(reference: reference) {
                refresh()
                if let targetID = store.selectedID {
                    reveal(targetID, center: true)
                }
                return true
            }
            return false
        }
        let urlString = raw.contains("://") ? raw : "https://" + raw
        if let url = URL(string: urlString), ["http", "https", "mailto", "file"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
            return true
        }
        return false
    }

    func handleMouseDown(with event: NSEvent) {
        guard let store, editor?.hasMarkedText() != true else { return }
        if event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command) {
            guard finishEditor(commit: true) else { return }
            window?.makeFirstResponder(self)
            if let menu = makeContextMenu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        resetKeyboardNavigation()
        interruptCameraMotion()
        sampleReflow(at: motionTime)
        let p = point(event)
        let w = camera.world(p)

        // Interactive Relationship picking mode
        if store.pendingRelationshipSourceID != nil {
            if let targetID = hit(w) {
                store.completeInteractiveRelationship(to: targetID)
            } else {
                store.cancelInteractiveRelationship()
            }
            pendingRelationMouseWorld = nil
            pendingRelationHoverTarget = nil
            NSCursor.arrow.set()
            refresh()
            return
        }

        let isMinimapClick = store.showMinimap && minimapRect.contains(p) && !worldBounds.isNull
        // A second fold click targets the currently painted affordance.
        if !spaceDown, !event.modifierFlags.contains(.option), !isMinimapClick,
           let id = collapseHit(w) {
            guard finishEditor(commit: true) else { return }
            window?.makeFirstResponder(self)
            cancelPointerInteraction()
            activeRelation = nil
            store.selectAnnotation(nil)
            store.modifyTopic(id) { $0.collapsed.toggle() }
            refresh()
            return
        }
        settleReflow()
        let overMinimap = store.showMinimap && minimapRect.contains(p) && !worldBounds.isNull

        // Interactive overflow affordance pill ("More · +N lines" <-> "Show less")
        if ownsCamera, !isHiddenOrHasHiddenAncestor, !spaceDown,
           !event.modifierFlags.contains(.option), !overMinimap,
           let pillTopicID = overflowPillHit(w) {
            guard finishEditor(commit: true) else { return }
            window?.makeFirstResponder(self)
            cancelPointerInteraction()
            pressedOverflowPillTopicID = pillTopicID
            needsDisplay = true
            return
        }

        // Details badges (Notes / Web Link / Topic Link / Attachment)
        if ownsCamera, !isHiddenOrHasHiddenAncestor, !spaceDown,
           !event.modifierFlags.contains(.option), !overMinimap,
           window != nil, let details = detailsBadgeHit(w) {
            guard finishEditor(commit: true) else { return }
            cancelPointerInteraction()
            if details.badge.kind == .topicLink {
                if !event.modifierFlags.contains(.shift),
                   openTopicHyperlink(topicID: details.topicID, store: store) { return }
            } else if details.badge.kind == .hyperlink {
                if !event.modifierFlags.contains(.shift),
                   openTopicHyperlink(topicID: details.topicID, store: store) {
                    return
                }
            }
            let kindStr: String
            switch details.badge.kind {
            case .notes: kindStr = "notes"
            case .hyperlink, .topicLink: kindStr = "link"
            case .attachment: kindStr = "media"
            }
            postTopicPopover(topicID: details.topicID, kind: kindStr)
            return
        }

        // Interactive Task Checkbox click
        if !spaceDown, !event.modifierFlags.contains(.option), !overMinimap,
           let taskID = taskCheckboxHit(w) {
            guard finishEditor(commit: true) else { return }
            window?.makeFirstResponder(self)
            cancelPointerInteraction()
            store.toggleTaskCompletion(id: taskID)
            refresh()
            return
        }

        // Hover '+' Quick-Add Subtopic button click
        if !spaceDown, !event.modifierFlags.contains(.option), !overMinimap,
           let addParentID = quickAddHit(w) {
            guard finishEditor(commit: true) else { return }
            window?.makeFirstResponder(self)
            cancelPointerInteraction()
            store.addChild(to: addParentID)
            refresh()
            return
        }

        guard finishEditor(commit: true) else { return }
        window?.makeFirstResponder(self)
        cancelPointerInteraction()
        if store.showMinimap, minimapRect.contains(p), !worldBounds.isNull {
            minimapPanning = true
            mouseStart = p
            moveMinimapViewport(to: p, animated: true)
            return
        }
        mouseStart = p; panStart = camera.translation
        didDrag = false; dragID = nil; dragTarget = nil; dragWorldPoint = nil; marquee = nil
        dragForbidden.removeAll(keepingCapacity: true); dragGroup.removeAll(keepingCapacity: true); dragGroupSet.removeAll(keepingCapacity: true); dragInsertion = nil; dragOffset = .zero
        if spaceDown || event.modifierFlags.contains(.option) {
            if spaceDown { spaceUsedForPan = true }
            panning = true; NSCursor.closedHand.push(); return
        }
        if let resize = imageResizeHit(w) {
            imageResize = resize
            activeRelation = nil
            store.selectAnnotation(nil)
            needsDisplay = true
            return
        }
        // Single-selected topic width resize handles
        if let wResize = widthResizeHit(w) {
            if event.clickCount >= 2 {
                store.setTopicFixedWidth(nil, on: wResize.topic)
                refresh()
                mouseStart = nil
                return
            }
            widthResize = wResize
            needsDisplay = true
            return
        }
        // Active relationship control points AND draggable endpoints
        let selectedRelID: UUID? = {
            if case .relationship(let id)? = store.selectedAnnotation { return id }
            return activeRelation
        }()
        if let selected = selectedRelID, let curve = relationCurves[selected] {
            let handleTol = 10 / camera.scale
            let isStraight = store.sheet.relationships
                .first(where: { $0.id == selected })?.lineShape?.lowercased() == "straight"
            if !isStraight {
                for (index, handle) in [curve.c1, curve.c2].enumerated() where hypot(handle.x - w.x, handle.y - w.y) < handleTol {
                    activeRelation = selected
                    relationHandle = index + 1; relationPreview = handle; needsDisplay = true; return
                }
            }
            if hypot(curve.a.x - w.x, curve.a.y - w.y) < handleTol {
                activeRelation = selected
                relationEndpointDrag = (id: selected, isStart: true, currentWorld: curve.a, targetTopic: nil)
                needsDisplay = true; return
            }
            if hypot(curve.b.x - w.x, curve.b.y - w.y) < handleTol {
                activeRelation = selected
                relationEndpointDrag = (id: selected, isStart: false, currentWorld: curve.b, targetTopic: nil)
                needsDisplay = true; return
            }
        }
        // Direct Callout interaction (select, double-click inline edit, drag to offset)
        if let calloutOwnerID = calloutHit(w) {
            activeRelation = nil
            store.selection = []
            store.selectAnnotation(.callout(calloutOwnerID))
            if event.clickCount >= 2 {
                beginAnnotationEditor(.callout(calloutOwnerID))
                mouseStart = nil
                return
            }
            dragCalloutTopicID = calloutOwnerID
            dragCalloutStartOffset = store.sheet.find(calloutOwnerID)?.calloutOffset ?? .zero
            dragCalloutPreviewOffset = .zero
            needsDisplay = true
            return
        }
        // Direct Relationship interaction (select, double-click inline edit)
        if hit(w) == nil, let relID = relationshipHit(w) {
            activeRelation = relID
            store.selection = []
            store.selectAnnotation(.relationship(relID))
            mouseStart = nil
            needsDisplay = true
            if event.clickCount >= 2 {
                beginAnnotationEditor(.relationship(relID))
            }
            return
        }
        // Direct Summary interaction (select, double-click inline edit)
        if hit(w) == nil, let sumID = summaryHit(w) {
            activeRelation = nil
            store.selection = []
            store.selectAnnotation(.summary(sumID))
            mouseStart = nil
            needsDisplay = true
            if event.clickCount >= 2 {
                beginAnnotationEditor(.summary(sumID))
            }
            return
        }
        // Direct Boundary interaction (select, double-click inline edit)
        if hit(w) == nil, let bndID = boundaryHit(w) {
            activeRelation = nil
            store.selection = []
            store.selectAnnotation(.boundary(bndID))
            mouseStart = nil
            needsDisplay = true
            if event.clickCount >= 2 {
                beginAnnotationEditor(.boundary(bndID))
            }
            return
        }

        activeRelation = nil
        store.selectAnnotation(nil)
        if let id = collapseHit(w) {
            store.modifyTopic(id) { $0.collapsed.toggle() }; refresh(); mouseStart = nil; return
        }
        if let id = hit(w) {
            // Clicking a label badge selects the topic and opens the labels popover in 1 click
            if event.clickCount == 1, let labelTopicID = labelBadgeHit(w), labelTopicID == id {
                if !store.selection.contains(id) { store.select(id) }
                postTopicPopover(topicID: id, kind: "labels")
                mouseStart = nil
                needsDisplay = true
                return
            }
            let extend = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
            if extend || !store.selection.contains(id) { store.select(id, extend: extend) }
            if event.clickCount >= 2 {
                store.selection = [id]; store.editingID = id; refresh(); mouseStart = nil; return
            }
            if id != store.sheet.root.id, store.selection.contains(id), let node = nodes[id] {
                dragID = id
                dragOffset = CGPoint(x: node.frame.midX - w.x, y: node.frame.midY - w.y)
            }
            panning = false
        } else {
            if event.clickCount >= 2 {
                store.addFloating(at: w); refresh(); mouseStart = nil; return
            }
            marqueeOriginal = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command) ? store.selection : []
            store.selection = marqueeOriginal
            panning = false
        }
        needsDisplay = true
    }

    func handleMouseDragged(with event: NSEvent) {
        guard let store, let start = mouseStart else { return }
        let p = point(event), dx = p.x - start.x, dy = p.y - start.y
        guard didDrag || hypot(dx, dy) > CanvasTokens.Interaction.dragThreshold else { return }
        didDrag = true
        if minimapPanning {
            moveMinimapViewport(to: p)
        } else if imageResize != nil {
            updateImageResize(at: camera.world(p))
        } else if var wResize = widthResize {
            let w = camera.world(p)
            let deltaW = (w.x - wResize.startWorldX) * wResize.side * 2
            wResize.currentWidth = max(64, min(900, wResize.initialWidth + deltaW))
            widthResize = wResize
        } else if dragCalloutTopicID != nil {
            let deltaWorld = CGPoint(x: dx / camera.scale, y: dy / camera.scale)
            dragCalloutPreviewOffset = deltaWorld
            updateAutoPan(for: p)
        } else if var ep = relationEndpointDrag {
            let w = camera.world(p)
            ep.currentWorld = w
            ep.targetTopic = hit(w)
            relationEndpointDrag = ep
            pendingRelationHoverTarget = ep.targetTopic
            updateAutoPan(for: p)
        } else if relationHandle != nil {
            relationPreview = camera.world(p)
            updateAutoPan(for: p)
        } else if panning {
            camera.translation = CGPoint(x: panStart.x + dx, y: panStart.y + dy)
        } else if let id = dragID {
            if dragGroup.isEmpty { prepareDragGroup(anchor: id, store: store); beginDragFeedback() }
            let w = camera.world(p)
            dragWorldPoint = CGPoint(x: w.x + dragOffset.x, y: w.y + dragOffset.y)
            let radius = 32 / camera.scale
            let candidates = nodeIndex.query(CGRect(x: w.x - radius, y: w.y - radius, width: 2 * radius, height: 2 * radius))
            var best = CGFloat.greatestFiniteMagnitude
            var target: UUID?
            for candidate in candidates where !dragForbidden.contains(candidate) {
                guard let rect = nodes[candidate]?.frame else { continue }
                let distX = max(0, max(rect.minX - w.x, w.x - rect.maxX))
                let distY = max(0, max(rect.minY - w.y, w.y - rect.maxY))
                let d = hypot(distX, distY) + 0.001 * hypot(rect.midX - w.x, rect.midY - w.y)
                if d < best || (d == best && candidate.uuidString < (target?.uuidString ?? "~")) { best = d; target = candidate }
            }
            if let previous = dragTarget, !dragForbidden.contains(previous),
               let previousFrame = nodes[previous]?.frame {
                let dx = max(0, max(previousFrame.minX - w.x, w.x - previousFrame.maxX))
                let dy = max(0, max(previousFrame.minY - w.y, w.y - previousFrame.maxY))
                let distance = hypot(dx, dy)
                if distance <= radius && distance <= best + 5 / camera.scale { target = previous; best = distance }
            }
            dragTarget = best <= radius ? target : nil
            dragInsertion = dragTarget.flatMap { insertion(for: $0, at: w) }
            scheduleHoverDwellIfNeeded(target: dragTarget)
            updateAutoPan(for: p)
            updateDragFeedback()
        } else {
            let r = CGRect(x: min(p.x, start.x), y: min(p.y, start.y), width: abs(dx), height: abs(dy))
            marquee = r
            let world = camera.world(r)
            let selection = marqueeOriginal.union(nodeIndex.query(world).filter { nodes[$0]?.frame.intersects(world) == true })
            if selection != store.selection { store.selection = selection }
            updateAutoPan(for: p)
        }
        positionEditor(); needsDisplay = true
    }
    private func prepareDragGroup(anchor:UUID,store:MindStore) {
        let selected = store.selection.subtracting([store.sheet.root.id])
        // A selected ancestor already carries its descendants. Walk in document
        // order and move only maximal selected subtrees, never duplicate nodes.
        var stack = [store.sheet.root] + store.sheet.floating
        stack.reverse()
        while let topic=stack.popLast() {
            if selected.contains(topic.id),nodes[topic.id] != nil {
                dragGroup.append(topic.id)
                dragForbidden.formUnion(topic.flattened.map(\.id))
            } else if !topic.collapsed {stack.append(contentsOf:topic.children.reversed())}
        }
        if dragGroup.isEmpty,let node=nodes[anchor] {
            dragGroup=[anchor];dragForbidden=Set(node.topic.flattened.map(\.id))
        }
        dragGroupSet=Set(dragGroup)
    }
    /// Sibling insertion follows each structure's ordering axis instead of
    /// always using y. The line drawn during drag is the exact drop intent.
    func insertion(for target: UUID, at point: CGPoint) -> CanvasDropInsertion? {
        guard let node = nodes[target], let parentID = node.parent,
              !dragForbidden.contains(parentID), let parent = nodes[parentID], dragID != nil else {return nil}
        let siblings = parent.topic.children.map(\.id).filter {!dragGroupSet.contains($0)}
        guard let index = siblings.firstIndex(of:target) else {return nil}
        let horizontal: Bool
        switch parent.skeleton {
        case .organization, .organizationUp, .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .fishboneLeft, .fishboneRight, .matrix, .treeTableVertical: horizontal = true
        default: horizontal = false
        }
        let reverse = parent.skeleton == .fishboneRight || reversedSiblingOrder.contains(target)
        let r = node.frame
        let major = horizontal ? point.x-r.midX : point.y-r.midY
        let half = horizontal ? r.width/2 : r.height/2
        // Middle is always reparent-to-child; the outer edge is reorder.
        guard abs(major) > half*0.72 else {return nil}
        let before = reverse ? major > 0 : major < 0
        let gap = 5/camera.scale
        let extensionLength = 5/camera.scale
        let a: CGPoint, b: CGPoint
        if horizontal {
            let x = major < 0 ? r.minX-gap : r.maxX+gap
            a = CGPoint(x:x,y:r.minY-extensionLength); b = CGPoint(x:x,y:r.maxY+extensionLength)
        } else {
            let y = major < 0 ? r.minY-gap : r.maxY+gap
            a = CGPoint(x:r.minX-extensionLength,y:y); b = CGPoint(x:r.maxX+extensionLength,y:y)
        }
        return CanvasDropInsertion(parent:parentID,index:index+(before ? 0:1),a:a,b:b)
    }
    private func relocatedTopic(_ original: Topic, attaching: Bool, center: CGPoint, delta: CGPoint) -> Topic {
        var topics: [Topic] = []
        var parents: [Int?] = []
        var pending: [(Topic, Int?)] = [(original, nil)]
        while let (source, parent) = pending.popLast() {
            var topic = source
            topic.children = []
            if attaching { topic.position = nil }
            else if let position = source.position {
                topic.position = CGPoint(x: position.x + delta.x, y: position.y + delta.y)
            }
            let index = topics.count
            topics.append(topic)
            parents.append(parent)
            for child in source.children.reversed() { pending.append((child, index)) }
        }
        for index in topics.indices.reversed() {
            topics[index].children.reverse()
            if let parent = parents[index] {
                let child = topics[index]
                topics[parent].children.append(child)
            }
        }
        guard var result = topics.first else { return original }
        if !attaching { result.position = CGPoint(x: center.x + delta.x, y: center.y + delta.y) }
        return result
    }

    func handleMouseUp(with event: NSEvent) {
        defer {
            pendingRelationHoverTarget = nil
            cancelPointerInteraction()
            needsDisplay = true
        }
        if minimapPanning { return }
        if let pressedPillID = pressedOverflowPillTopicID {
            pressedOverflowPillTopicID = nil
            let releaseWorld = camera.world(point(event))
            if overflowPillHit(releaseWorld) == pressedPillID, let store {
                store.toggleOverflowExpansion(pressedPillID)
                refresh()
            }
            return
        }
        if let resize = imageResize {
            imageResize = nil
            if didDrag, let store, store.sheet.id == resize.sheet, store.revision == resize.revision,
               store.sheet.find(resize.topic)?.image == resize.image,
               (abs(resize.preview.width - resize.originalSize.width) > 0.01 ||
                abs(resize.preview.height - resize.originalSize.height) > 0.01) {
                store.modifyTopic(resize.topic) {
                    $0.setImageDisplaySize(resize.preview.size, preservingAspectRatio: false)
                }
                store.selection = [resize.topic]
                refresh()
            }
            return
        }
        if let wResize = widthResize {
            widthResize = nil
            if didDrag, let store, abs(wResize.currentWidth - wResize.initialWidth) > 2 {
                store.setTopicFixedWidth(Double(wResize.currentWidth), on: wResize.topic)
                refresh()
            }
            return
        }
        if let calloutOwnerID = dragCalloutTopicID {
            let preview = dragCalloutPreviewOffset
            let startOffset = dragCalloutStartOffset
            dragCalloutTopicID = nil
            dragCalloutPreviewOffset = nil
            if didDrag, let preview, let store, hypot(preview.x, preview.y) > 1 {
                let nextOffset = CGPoint(x: startOffset.x + preview.x, y: startOffset.y + preview.y)
                store.updateCalloutOffset(nextOffset, on: calloutOwnerID)
                refresh()
            }
            return
        }
        if let ep = relationEndpointDrag {
            relationEndpointDrag = nil
            if didDrag, let target = ep.targetTopic, let store {
                if ep.isStart {
                    store.retargetRelationship(ep.id, from: target)
                } else {
                    store.retargetRelationship(ep.id, to: target)
                }
                refresh()
            }
            return
        }
        if let handle = relationHandle, let id = activeRelation, let curve = relationCurves[id] {
            let preview = relationPreview; relationHandle = nil; relationPreview = nil
            if didDrag, let preview, let store {
                store.modifySheet { sheet in
                    if let i = sheet.relationships.firstIndex(where: { $0.id == id }) {
                        sheet.relationships[i].control1 = handle == 1 ? preview : curve.c1
                        sheet.relationships[i].control2 = handle == 2 ? preview : curve.c2
                    }
                }
                refresh()
            }
            return
        }
        guard let store, didDrag, let id = dragID, let w = dragWorldPoint,
              let anchor = nodes[id], !dragGroup.isEmpty else {return}
        let parent = dragInsertion?.parent ?? dragTarget
        guard parent != nil || store.sheet.options.freePosition else {return}
        let destinationIndex = dragInsertion?.index
        let delta = CGPoint(x:w.x-anchor.frame.midX,y:w.y-anchor.frame.midY)
        let group = dragGroup
        let movedIDs = dragForbidden
        let originalCenters = Dictionary(uniqueKeysWithValues:group.compactMap { id in
            nodes[id].map{(id,CGPoint(x:$0.frame.midX,y:$0.frame.midY))}
        })
        var changed = false
        // Detach all selected roots first. Inserting one-by-one while other
        // selected siblings remain would shift the intended insertion index.
        // Use one transaction to preserve undo, relationships and boundaries.
        store.modifySheet { sheet in
            var next = sheet
            var topics: [Topic] = []
            for id in group {
                guard let topic = next.remove(id), let center = originalCenters[id] else { return }
                topics.append(relocatedTopic(topic, attaching: parent != nil, center: center, delta: delta))
            }
            if let parent {
                guard next.update(parent,{ topic in
                    let index = max(0,min(destinationIndex ?? topic.children.count,topic.children.count))
                    topic.children.insert(contentsOf:topics,at:index);topic.collapsed=false
                }) else{return}
            } else {next.floating.append(contentsOf:topics)}
            for index in next.relationships.indices {
                if movedIDs.contains(next.relationships[index].source) {
                    next.relationships[index].control1 = parent == nil
                        ? next.relationships[index].control1.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
                        : nil
                }
                if movedIDs.contains(next.relationships[index].target) {
                    next.relationships[index].control2 = parent == nil
                        ? next.relationships[index].control2.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
                        : nil
                }
            }
            sheet = next;changed=true
        }
        if changed {
            store.selection = Set(group)
            if allowsAnimation {
                pendingDropOrigins = Dictionary(uniqueKeysWithValues: movedIDs.compactMap { id in
                    nodes[id].map { (id, CGPoint(x: $0.frame.midX + delta.x, y: $0.frame.midY + delta.y)) }
                })
            }
        }
        refresh()
    }
    // MARK: Right-Click-Drag Pan (stationary right-click < 4pt opens context menu)

    func handleRightMouseDown(with event: NSEvent) {
        guard editor?.hasMarkedText() != true else { return }
        interruptCameraMotion()
        rightMouseStart = point(event)
        panStart = camera.translation
        rightMousePanning = false
    }

    func handleRightMouseDragged(with event: NSEvent) {
        guard let start = rightMouseStart else { return }
        let p = point(event)
        let dx = p.x - start.x, dy = p.y - start.y
        if !rightMousePanning {
            guard hypot(dx, dy) > CanvasTokens.Interaction.rightMousePanThreshold else { return }
            rightMousePanning = true
            NSCursor.closedHand.push()
        }
        camera.translation = CGPoint(x: panStart.x + dx, y: panStart.y + dy)
        positionEditor()
        needsDisplay = true
    }

    func handleRightMouseUp(with event: NSEvent) {
        let wasPanning = rightMousePanning
        if rightMousePanning { NSCursor.pop() }
        rightMousePanning = false
        rightMouseStart = nil
        guard !wasPanning else { return }
        guard finishEditor(commit: true) else { return }
        if let menu = makeContextMenu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    func handleOtherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            guard finishEditor(commit: true) else { return }
            interruptCameraMotion()
            settleReflow()
            window?.makeFirstResponder(self)
            cancelPointerInteraction()
            mouseStart = point(event); panStart = camera.translation; panning = true; NSCursor.closedHand.push()
        } else { super.otherMouseDown(with: event) }
    }
    func handleOtherMouseDragged(with event: NSEvent) {
        if panning { mouseDragged(with: event) } else { super.otherMouseDragged(with: event) }
    }
    func handleOtherMouseUp(with event: NSEvent) {
        if panning { mouseUp(with: event) } else { super.otherMouseUp(with: event) }
    }
    func handleScrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaX.isFinite, event.scrollingDeltaY.isFinite else { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            // Momentum Guard: ignore trackpad inertia so pressing Cmd after a flick never violently zooms!
            guard event.momentumPhase.isEmpty else { return }
            if event.hasPreciseScrollingDeltas {
                let exponent = event.scrollingDeltaY * CanvasTokens.Interaction.preciseWheelZoomSensitivity
                let factor = exp(min(4, max(-4, exponent)))
                let settled = event.phase == .ended || event.phase == .cancelled
                zoom(by: factor, anchor: point(event), publishImmediately: settled)
            } else {
                let exponent = event.scrollingDeltaY * CanvasTokens.Interaction.discreteWheelZoomSensitivity
                let factor = exp(min(4, max(-4, exponent)))
                animateWheelZoom(by: factor, anchor: point(event))
            }
        } else if event.hasPreciseScrollingDeltas {
            interruptCameraMotion()
            camera.translation.x += event.scrollingDeltaX
            camera.translation.y += event.scrollingDeltaY
            positionEditor()
            needsDisplay = true
        } else {
            let step = CanvasTokens.Interaction.discreteWheelPanStep
            animateWheelPan(dx: event.scrollingDeltaX * step, dy: event.scrollingDeltaY * step)
        }
    }
    func handleMagnify(with event: NSEvent) {
        guard event.magnification.isFinite else { return }
        let settled = event.phase == .ended || event.phase == .cancelled
        zoom(by: max(0.1, 1 + event.magnification), anchor: point(event), publishImmediately: settled)
    }
    func handleSmartMagnify(with event: NSEvent) {
        sampleCamera(at: motionTime)
        if (cameraMotion?.target.scale ?? camera.scale) > 0.95 { fitWholeMap() }
        else { setZoom(1, anchor: point(event)) }
    }
    func zoom(by factor: CGFloat, anchor: CGPoint, publishImmediately: Bool = true) {
        guard factor.isFinite, factor > 0 else { return }
        interruptCameraMotion(publishImmediately: false)
        camera.zoom(to: camera.scale * factor, anchor: anchor)
        publishCameraZoom(force: publishImmediately || !allowsAnimation)
        showZoomHUD()
        positionEditor()
        needsDisplay = true
    }

    /// Shared by the native responder and the presentation Escape route. A
    /// deeper canvas gesture/focus consumes Escape before Zen itself exits.
    @discardableResult public func cancelTransientInteraction() -> Bool {
        guard let store, ownsCamera, window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        if store.pendingRelationshipSourceID != nil {
            store.cancelInteractiveRelationship()
            pendingRelationMouseWorld = nil
            pendingRelationHoverTarget = nil
            NSCursor.arrow.set()
            needsDisplay = true
            return true
        }
        if imageResize != nil || widthResize != nil || dragID != nil || dragCalloutTopicID != nil
            || relationEndpointDrag != nil || panning || rightMousePanning || minimapPanning || marquee != nil {
            cancelPointerInteraction()
            needsDisplay = true
            return true
        }
        if activeRelation != nil || store.selectedAnnotation != nil {
            cancelPointerInteraction()
            activeRelation = nil
            store.selectAnnotation(nil)
            needsDisplay = true
            return true
        }
        if store.focusID != nil {
            cancelPointerInteraction()
            store.focusID = nil
            refresh()
            return true
        }
        return false
    }

    private func toggleCollapseAllDescendants(in store: MindStore) {
        guard let id = store.selectedID, let topic = store.sheet.find(id) else { return }
        let anyExpanded = topic.flattened.contains { !$0.children.isEmpty && !$0.collapsed }
        store.modifyTopic(id) { target in
            func setAll(_ t: inout Topic, collapsed: Bool) {
                if !t.children.isEmpty { t.collapsed = collapsed }
                for i in t.children.indices { setAll(&t.children[i], collapsed: collapsed) }
            }
            setAll(&target, collapsed: anyExpanded)
        }
    }

    private func handleZoomShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers.contains(.command) else { return false }
        let key = event.charactersIgnoringModifiers ?? ""
        if key == "0" || event.keyCode == 29 || event.keyCode == 82 {
            if modifiers == [.command, .shift] { setZoom(1) }
            else if modifiers == .command || modifiers == [.command, .option] { fitWholeMap() }
            else { return false }
            return true
        }
        if modifiers == .command || modifiers == [.command, .shift] {
            if key == "+" || key == "=" || event.keyCode == 69 || event.keyCode == 81 {
                stepZoom(1)
                return true
            }
        }
        if modifiers == .command, key == "-" || event.keyCode == 78 {
            stepZoom(-1)
            return true
        }
        return false
    }

    func handleKeyDown(with event: NSEvent) {
        guard let store else { super.keyDown(with: event); return }
        if handleZoomShortcut(event) { return }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let shift = modifiers.contains(.shift)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let isReturn = event.keyCode == 36 || event.keyCode == 76

        // Option+Up / Option+Down -> Reorder sibling among siblings
        if modifiers == .option, (event.keyCode == 126 || event.keyCode == 125) {
            if store.reorderSibling(direction: event.keyCode == 126 ? -1 : 1) {
                refresh()
                if let id = store.selectedID { reveal(id) }
            }
            return
        }

        if modifiers.contains(.command) {
            if isReturn, modifiers == .command {
                store.addParent()
                refresh()
                if let id = store.selectedID { reveal(id) }
                return
            }
            if key == "/" || event.keyCode == 44 {
                if modifiers == .command {
                    store.toggleCollapse()
                    refresh()
                    return
                } else if modifiers == [.command, .shift] {
                    toggleCollapseAllDescendants(in: store)
                    refresh()
                    return
                }
            }
            switch key {
            case "d" where modifiers == .command:
                store.duplicateSelection()
            case "c" where modifiers == [.command, .option]:
                store.copyStyle()
            case "v" where modifiers == [.command, .option]:
                store.pasteStyle()
            case ";" where modifiers == .command:
                if let id = store.selectedID {
                    store.focusID = (store.focusID == id) ? nil : id
                } else {
                    store.focusID = nil
                }
            case "r" where modifiers == [.command, .shift]:
                store.beginInteractiveRelationship()
            case "l" where modifiers == .command:
                store.beginInteractiveRelationship()
            case "b" where modifiers == .command:
                if !store.selection.isEmpty {
                    let ids = store.selection
                    let allBold = ids.allSatisfy { store.sheet.find($0)?.style.bold == true }
                    store.modifySheet { sheet in
                        for id in ids { sheet.update(id) { $0.style.bold = !allBold } }
                    }
                }
            case "b" where modifiers == [.command, .shift]:
                store.addBoundary()
            case "]" where modifiers == .command:
                store.addSummary()
            case "a" where modifiers == .command:
                store.selection = Set(nodes.keys)
            case "z" where modifiers == .command:
                store.undo()
            case "z" where modifiers == [.command, .shift]:
                store.redo()
            case "c" where modifiers == .command:
                copy(nil)
            case "x" where modifiers == .command:
                cut(nil)
            case "v" where modifiers == .command:
                paste(nil)
            default:
                super.keyDown(with: event); return
            }
            refresh()
            if let id = store.selectedID { reveal(id) }
            return
        }
        if key == "f", modifiers == .control { fitWholeMap(); return }
        guard modifiers.isEmpty || modifiers == .shift || (isReturn && modifiers == .option) else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 48: // Tab: child, Shift-Tab: insert parent
            guard store.selectedAnnotation == nil else { return }
            if shift { store.addParent() } else { store.addChild() }
        case 36, 76:
            if let ann = store.selectedAnnotation {
                switch ann {
                case .boundary(let id): beginAnnotationEditor(.boundary(id))
                case .summary(let id): beginAnnotationEditor(.summary(id))
                case .relationship(let id): beginAnnotationEditor(.relationship(id))
                case .callout(let id): beginAnnotationEditor(.callout(id))
                }
                return
            }
            if modifiers == .shift { store.addSibling(before: true) }
            else { store.addSibling(before: modifiers == .option) }
        case 51, 117:
            guard modifiers.isEmpty else { super.keyDown(with: event); return }
            deleteSelectedItem()
        case 53:
            guard modifiers.isEmpty else { super.keyDown(with: event); return }
            if cancelTransientInteraction() { return }
            cancelPointerInteraction(); store.selection = [store.sheet.root.id]
        case 49:
            guard modifiers.isEmpty else { super.keyDown(with: event); return }
            if !spaceDown { spaceUsedForPan = false }
            spaceDown = true
            updateCursorForCurrentState(modifierFlags: event.modifierFlags)
            return
        case 123, 124, 125, 126: navigate(event.keyCode, extend: shift); return
        case 120:
            guard modifiers.isEmpty else { super.keyDown(with: event); return }
            if let id = store.selectedID { store.editingID = id } // F2
        default:
            // Bare '/' is NO LONGER hijacked: typing '/' on a selected topic enters inline editing with '/'!
            // Exclude control characters and macOS Private Use Area function keys (0xF700...0xF8FF: Home/End/PgUp/PgDn/F1-F12).
            let isPrintable = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
                !CharacterSet.controlCharacters.contains(scalar)
                    && !(0xF700...0xF8FF).contains(scalar.value)
            }
            if let id = store.selectedID, isPrintable {
                store.editingID = id; beginEditor(id)
                editor?.keyDown(with: event)
            } else { super.keyDown(with: event); return }
        }
        refresh()
        if let id = store.selectedID { reveal(id) }
    }
    func handleKeyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            let tap = spaceDown && !spaceUsedForPan
            spaceDown = false; spaceUsedForPan = false
            updateCursorForCurrentState(modifierFlags: event.modifierFlags)
            if tap, let id = store?.selectedID { store?.editingID = id; refresh() }
        } else { super.keyUp(with: event) }
    }
    func resetKeyboardNavigation() {
        keyboardNavigationID = nil
        keyboardNavigationSelection.removeAll(keepingCapacity: true)
    }

    private func navigate(_ key: UInt16, extend: Bool) {
        guard let store else { return }
        let remembered = keyboardNavigationSelection == store.selection ? keyboardNavigationID : nil
        let lead = remembered.flatMap { store.selection.contains($0) && nodes[$0] != nil ? $0 : nil }
            ?? store.selectedID
        guard let id = lead, let currentNode = nodes[id] else { return }

        // Topology-Aware Arrow-Key Navigation (Parent <-> Child remembering last visited child, and Sibling Up/Down)
        var target: UUID?
        let isLeft = key == 123, isRight = key == 124, isDown = key == 125, isUp = key == 126
        let parentNode = currentNode.parent.flatMap { nodes[$0] }
        let visibleChildren = currentNode.topic.collapsed ? [] : currentNode.topic.children.map(\.id).filter { nodes[$0] != nil }

        let isVerticalTree: Bool = {
            let sk = parentNode?.skeleton ?? currentNode.skeleton
            switch sk {
            case .organization, .organizationUp, .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .matrix, .treeTableVertical:
                return true
            default:
                return false
            }
        }()

        func preferredChild(of parentID: UUID, from children: [UUID], sideFilter: CGFloat? = nil) -> UUID? {
            let filtered: [UUID]
            if let sideFilter {
                let pMidX = nodes[parentID]?.frame.midX ?? 0
                let onSide = children.filter { cid in
                    guard let f = nodes[cid]?.frame else { return false }
                    return sideFilter > 0 ? f.midX >= pMidX : f.midX < pMidX
                }
                filtered = onSide.isEmpty ? [] : onSide
            } else {
                filtered = children
            }
            guard !filtered.isEmpty else { return nil }
            if let last = lastVisitedChild[parentID], filtered.contains(last) { return last }
            return filtered[filtered.count / 2]
        }

        if isVerticalTree {
            let upTree = (parentNode?.skeleton ?? currentNode.skeleton) == .organizationUp
            let toParent = upTree ? isDown : isUp
            let toChild = upTree ? isUp : isDown
            if toParent, let pid = currentNode.parent, nodes[pid] != nil {
                lastVisitedChild[pid] = id
                target = pid
            } else if toChild, let child = preferredChild(of: id, from: visibleChildren) {
                target = child
            } else if (isLeft || isRight), let parent = parentNode {
                let siblings = parent.topic.children.map(\.id).filter { nodes[$0] != nil }
                if let idx = siblings.firstIndex(of: id) {
                    let step = isRight ? 1 : -1
                    let nextIdx = idx + step
                    if siblings.indices.contains(nextIdx) { target = siblings[nextIdx] }
                }
            }
        } else {
            // Horizontal mind map / logic / brace / tree / fishbone
            if id == store.sheet.root.id, (isLeft || isRight) {
                target = preferredChild(of: id, from: visibleChildren, sideFilter: isRight ? 1 : -1)
            } else if let parent = parentNode {
                let onRightSide = currentNode.frame.midX >= parent.frame.midX
                let toParent = onRightSide ? isLeft : isRight
                let toChild = onRightSide ? isRight : isLeft
                if toParent {
                    lastVisitedChild[parent.topic.id] = id
                    target = parent.topic.id
                } else if toChild, let child = preferredChild(of: id, from: visibleChildren) {
                    target = child
                } else if isUp || isDown {
                    // Siblings on the same side of parent, ordered visually top-to-bottom
                    let siblings = parent.topic.children.map(\.id).compactMap { nodes[$0] }
                        .filter { sib in
                            parent.topic.id != store.sheet.root.id || (sib.frame.midX >= parent.frame.midX) == onRightSide
                        }
                        .sorted { $0.frame.midY < $1.frame.midY }
                    if let idx = siblings.firstIndex(where: { $0.topic.id == id }) {
                        let nextIdx = idx + (isDown ? 1 : -1)
                        if siblings.indices.contains(nextIdx) { target = siblings[nextIdx].topic.id }
                    }
                }
            } else if (isLeft || isRight), let child = preferredChild(of: id, from: visibleChildren, sideFilter: isRight ? 1 : -1) {
                target = child
            }
        }

        // Geometric fallback (for floating topics or stepping across top-level branch boundaries)
        if target == nil {
            let origin = currentNode.frame
            let horizontal = isLeft || isRight
            let sign: CGFloat = (isLeft || isUp) ? -1 : 1
            var best = CGFloat.greatestFiniteMagnitude
            for (candidate, node) in nodes where candidate != id {
                let dx = node.frame.midX - origin.midX, dy = node.frame.midY - origin.midY
                let major = (horizontal ? dx : dy) * sign, minor = abs(horizontal ? dy : dx)
                guard major > 1 else { continue }
                let score = major + minor * 2.4 + minor * minor / max(1, major) * 0.3
                if score < best { best = score; target = candidate }
            }
        }

        if let target {
            if extend { store.selection.insert(target) }
            else { store.select(target) }
            keyboardNavigationID = target
            keyboardNavigationSelection = store.selection
            reveal(target)
            needsDisplay = true
        }
    }

    // MARK: Full Context-Aware Right-Click Menus

    func makeContextMenu(for event: NSEvent) -> NSMenu? {
        guard let store else { return nil }
        guard finishEditor(commit: true) else { return nil }
        resetKeyboardNavigation()
        let worldPt = camera.world(point(event))
        contextMenuWorldPoint = worldPt
        let zh = hostSurface?.localizedChinese == true
        func t(_ en: String, _ cn: String) -> String { zh ? cn : en }

        func localizedSortTitle(_ order: TopicSortOrder) -> String {
            guard zh else { return order.title }
            switch order {
            case .titleAsc: return "按标题升序 (A–Z)"
            case .titleDesc: return "按标题降序 (Z–A)"
            case .priority: return "按优先级"
            case .dueDate: return "按截止日期"
            case .progress: return "按任务进度"
            }
        }

        func localizedSkeletonTitle(_ skeleton: Skeleton) -> String {
            guard zh else { return skeleton.title }
            switch skeleton {
            case .mindmap: return "思维导图"
            case .clockwise: return "顺时针导图"
            case .counterclockwise: return "逆时针导图"
            case .right: return "向右导图"
            case .left: return "向左导图"
            case .logic: return "向右逻辑图"
            case .logicLeft: return "向左逻辑图"
            case .bracket: return "向右括号图"
            case .bracketLeft: return "向左括号图"
            case .organization: return "组织结构图（向下）"
            case .organizationUp: return "组织结构图（向上）"
            case .tree: return "向右树形图"
            case .treeLeft: return "向左树形图"
            case .timelineHorizontal: return "水平时间轴"
            case .timelineHorizontalUp: return "向上时间轴"
            case .timelineHorizontalDown: return "向下时间轴"
            case .timelineVertical: return "垂直时间轴"
            case .fishboneRight: return "向右鱼骨图"
            case .fishboneLeft: return "向左鱼骨图"
            case .matrix: return "矩阵（行优先）"
            case .matrixColumn: return "矩阵（列优先）"
            case .treeTable: return "水平树形表格"
            case .treeTableVertical: return "垂直树形表格"
            }
        }

        func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = [], obj: Any? = nil, state: NSControl.StateValue = .off) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.representedObject = obj
            item.state = state
            menu.addItem(item)
        }

        // 1. Callout Context Menu
        if let calloutOwnerID = calloutHit(worldPt) {
            store.selection = []
            store.selectAnnotation(.callout(calloutOwnerID))
            needsDisplay = true
            let menu = NSMenu()
            addItem(menu, t("Edit Callout", "编辑标注"), #selector(menuEditAnnotation))
            addItem(menu, t("Reset Position", "重置位置"), #selector(menuResetCalloutPosition))
            menu.addItem(.separator())
            addItem(menu, t("Delete Callout", "删除标注"), #selector(menuDelete))
            return menu
        }

        // 2. Topic / Multi-Selection Context Menu
        if let id = hit(worldPt) {
            activeRelation = nil
            store.selectAnnotation(nil)
            if !store.selection.contains(id) { store.select(id) }
            needsDisplay = true

            if store.selection.count > 1 {
                let menu = NSMenu()
                addItem(menu, t("Insert Boundary", "插入外框"), #selector(menuBoundary), key: "b", mods: [.command, .shift])
                addItem(menu, t("Insert Summary", "插入概要"), #selector(menuSummary), key: "]", mods: [.command])
                if store.selection.count == 2 {
                    addItem(menu, t("Insert Relationship", "插入联系"), #selector(menuRelationship), key: "r", mods: [.command, .shift])
                }
                menu.addItem(.separator())
                addItem(menu, t("Cut", "剪切"), #selector(cut(_:)), key: "x", mods: [.command])
                addItem(menu, t("Copy", "复制"), #selector(copy(_:)), key: "c", mods: [.command])
                addItem(menu, t("Delete \(store.selection.count) Topics", "删除 \(store.selection.count) 个主题"), #selector(menuDelete))
                menu.addItem(.separator())
                if store.copiedStyle != nil {
                    addItem(menu, t("Paste Style", "粘贴样式"), #selector(menuPasteStyle), key: "v", mods: [.command, .option])
                }
                addItem(menu, t("Reset Style", "重置样式"), #selector(menuResetStyle))
                return menu
            }

            // Single Topic Menu
            let menu = NSMenu()
            let isRoot = (id == store.sheet.root.id)
            let insertMenu = NSMenu(title: t("Insert", "插入"))
            addItem(insertMenu, t("Subtopic", "子主题"), #selector(menuChild), key: "\t")
            if !isRoot {
                addItem(insertMenu, t("Topic After", "下方主题"), #selector(menuSibling), key: "\r")
                addItem(insertMenu, t("Topic Before", "上方主题"), #selector(menuSiblingBefore), key: "\r", mods: [.shift])
                addItem(insertMenu, t("Parent Topic", "父主题"), #selector(menuParent), key: "\r", mods: [.command])
            }
            insertMenu.addItem(.separator())
            addItem(insertMenu, t("Callout", "标注"), #selector(menuCallout))
            addItem(insertMenu, t("Boundary", "外框"), #selector(menuBoundary), key: "b", mods: [.command, .shift])
            addItem(insertMenu, t("Summary", "概要"), #selector(menuSummary), key: "]", mods: [.command])
            addItem(insertMenu, t("Relationship", "联系"), #selector(menuInteractiveRelationship), key: "r", mods: [.command, .shift])
            insertMenu.addItem(.separator())
            addItem(insertMenu, t("Note", "笔记"), #selector(menuOpenPopover(_:)), obj: "notes")
            addItem(insertMenu, t("Label", "标签"), #selector(menuOpenPopover(_:)), obj: "labels")
            addItem(insertMenu, t("Hyperlink", "超链接"), #selector(menuOpenPopover(_:)), obj: "link")
            addItem(insertMenu, t("Task", "任务"), #selector(menuAddTask))
            let insertItem = NSMenuItem(title: t("Insert", "插入"), action: nil, keyEquivalent: "")
            insertItem.submenu = insertMenu
            menu.addItem(insertItem)

            menu.addItem(.separator())
            addItem(menu, t("Cut", "剪切"), #selector(cut(_:)), key: "x", mods: [.command])
            addItem(menu, t("Copy", "复制"), #selector(copy(_:)), key: "c", mods: [.command])
            let copyAsMenu = NSMenu(title: t("Copy As", "复制为"))
            addItem(copyAsMenu, t("Copy Branch as Markdown", "复制分支为 Markdown"), #selector(menuCopyBranchAs(_:)), obj: TopicClipboard.CopyFormat.markdown.rawValue)
            addItem(copyAsMenu, t("Copy Branch as Mermaid", "复制分支为 Mermaid"), #selector(menuCopyBranchAs(_:)), obj: TopicClipboard.CopyFormat.mermaid.rawValue)
            copyAsMenu.addItem(.separator())
            addItem(copyAsMenu, t("Copy Branch as PNG Image (2×)", "复制分支为 PNG 图片 (2×)"), #selector(menuCopyBranchAs(_:)), obj: TopicClipboard.CopyFormat.png.rawValue)
            addItem(copyAsMenu, t("Copy Branch as SVG", "复制分支为 SVG"), #selector(menuCopyBranchAs(_:)), obj: TopicClipboard.CopyFormat.svg.rawValue)
            let copyAsItem = NSMenuItem(title: t("Copy As", "复制为"), action: nil, keyEquivalent: "")
            copyAsItem.submenu = copyAsMenu
            menu.addItem(copyAsItem)
            addItem(menu, t("Paste", "粘贴"), #selector(paste(_:)), key: "v", mods: [.command])
            if !isRoot {
                addItem(menu, t("Duplicate", "创建副本"), #selector(menuDuplicate), key: "d", mods: [.command])
                addItem(menu, t("Delete", "删除"), #selector(menuDelete))
            }

            menu.addItem(.separator())
            addItem(menu, t("Copy Style", "复制样式"), #selector(menuCopyStyle), key: "c", mods: [.command, .option])
            if store.copiedStyle != nil {
                addItem(menu, t("Paste Style", "粘贴样式"), #selector(menuPasteStyle), key: "v", mods: [.command, .option])
            }
            addItem(menu, t("Reset Style", "重置样式"), #selector(menuResetStyle))

            menu.addItem(.separator())
            addItem(menu, store.focusID == id ? t("Show Full Map", "显示完整导图") : t("Show Branch Only", "仅显示此分支"), #selector(menuToggleFocus), key: ";", mods: [.command])
            if let topic = store.sheet.find(id), !topic.children.isEmpty {
                addItem(menu, topic.collapsed ? t("Unfold Branch", "展开分支") : t("Fold Branch", "折叠分支"), #selector(menuCollapse), key: "/", mods: [.command])
                addItem(menu, t("Expand All Subtopics", "展开全部子主题"), #selector(menuExpandSubtree))
                addItem(menu, t("Collapse All Subtopics", "折叠全部子主题"), #selector(menuCollapseSubtree))
                let sortMenu = NSMenu(title: t("Sort Subtopics", "排序子主题"))
                for order in TopicSortOrder.allCases {
                    addItem(sortMenu, localizedSortTitle(order), #selector(menuSortSubtopics(_:)), obj: order.rawValue)
                }
                let sortItem = NSMenuItem(title: t("Sort Subtopics", "排序子主题"), action: nil, keyEquivalent: "")
                sortItem.submenu = sortMenu
                menu.addItem(sortItem)
            }

            if !isRoot {
                menu.addItem(.separator())
                addItem(menu, t("Detach to Floating Topic", "转为自由主题"), #selector(menuDetachFloating))
                addItem(menu, t("New Sheet from Branch", "从分支新建工作表"), #selector(menuNewSheetFromBranch))
            }

            menu.addItem(.separator())
            let branchStructure = NSMenuItem(title: isRoot ? t("Map Structure", "导图结构") : t("Branch Structure", "分支结构"), action: nil, keyEquivalent: "")
            let branchMenu = NSMenu(title: branchStructure.title)
            if !isRoot {
                addItem(branchMenu, t("Inherit Parent Structure", "继承父级结构"), #selector(menuBranchStructure(_:)),
                        state: store.selectedTopic?.skeleton == nil ? .on : .off)
                branchMenu.addItem(.separator())
            }
            for skeleton in Skeleton.allCases {
                let sel = isRoot ? #selector(menuMapStructure(_:)) : #selector(menuBranchStructure(_:))
                let isCurrent = isRoot ? (skeleton == store.sheet.skeleton) : (store.selectedTopic?.skeleton == skeleton)
                addItem(branchMenu, localizedSkeletonTitle(skeleton), sel, obj: skeleton.rawValue, state: isCurrent ? .on : .off)
            }
            branchStructure.submenu = branchMenu
            menu.addItem(branchStructure)
            return menu
        }

        // 3. Relationship Context Menu
        if let relID = relationshipHit(worldPt) {
            activeRelation = relID
            store.selection = []
            store.selectAnnotation(.relationship(relID))
            needsDisplay = true
            let menu = NSMenu()
            addItem(menu, t("Edit Label", "编辑联系文字"), #selector(menuEditAnnotation))
            addItem(menu, t("Reverse Direction", "反转方向"), #selector(menuReverseRelationship))
            addItem(menu, t("Reset Control Points", "重置控制点"), #selector(menuResetRelationshipControlPoints))
            menu.addItem(.separator())
            addItem(menu, t("Delete Relationship", "删除联系"), #selector(menuDelete))
            return menu
        }

        // 4. Summary Context Menu
        if let sumID = summaryHit(worldPt) {
            activeRelation = nil
            store.selection = []
            store.selectAnnotation(.summary(sumID))
            needsDisplay = true
            let menu = NSMenu()
            addItem(menu, t("Edit Summary", "编辑概要"), #selector(menuEditAnnotation))
            menu.addItem(.separator())
            addItem(menu, t("Delete Summary", "删除概要"), #selector(menuDelete))
            return menu
        }

        // 5. Boundary Context Menu
        if let bndID = boundaryHit(worldPt) {
            activeRelation = nil
            store.selection = []
            store.selectAnnotation(.boundary(bndID))
            needsDisplay = true
            let menu = NSMenu()
            addItem(menu, t("Edit Title", "编辑标题"), #selector(menuEditAnnotation))
            menu.addItem(.separator())
            addItem(menu, t("Delete Boundary", "删除外框"), #selector(menuDelete))
            return menu
        }

        // 6. Empty Canvas Context Menu
        let menu = NSMenu()
        addItem(menu, t("Insert Floating Topic", "插入自由主题"), #selector(menuFloatingHere))
        addItem(menu, t("Paste", "粘贴"), #selector(paste(_:)), key: "v", mods: [.command])
        let copyMapMenu = NSMenu(title: t("Copy Map As", "复制整图为"))
        addItem(copyMapMenu, t("Copy as Markdown", "复制为 Markdown"), #selector(menuCopyMapAs(_:)), obj: TopicClipboard.CopyFormat.markdown.rawValue)
        addItem(copyMapMenu, t("Copy as Mermaid", "复制为 Mermaid"), #selector(menuCopyMapAs(_:)), obj: TopicClipboard.CopyFormat.mermaid.rawValue)
        copyMapMenu.addItem(.separator())
        addItem(copyMapMenu, t("Copy as PNG Image (2×)", "复制为 PNG 图片 (2×)"), #selector(menuCopyMapAs(_:)), obj: TopicClipboard.CopyFormat.png.rawValue)
        addItem(copyMapMenu, t("Copy as SVG", "复制为 SVG"), #selector(menuCopyMapAs(_:)), obj: TopicClipboard.CopyFormat.svg.rawValue)
        let copyMapItem = NSMenuItem(title: t("Copy Map As", "复制整图为"), action: nil, keyEquivalent: "")
        copyMapItem.submenu = copyMapMenu
        menu.addItem(copyMapItem)
        menu.addItem(.separator())
        addItem(menu, t("Fit Map", "适应窗口"), #selector(menuFit), key: "0", mods: [.command])
        addItem(menu, t("Center Map", "居中导图"), #selector(menuCenterMap))
        addItem(menu, t("Actual Size (100%)", "实际大小 (100%)"), #selector(menuActualSize), key: "0", mods: [.command, .shift])
        menu.addItem(.separator())
        addItem(menu, t("Expand All", "展开全部"), #selector(menuExpandAll))
        addItem(menu, t("Collapse All", "折叠全部"), #selector(menuCollapseAll))
        if store.focusID != nil {
            menu.addItem(.separator())
            addItem(menu, t("Show Full Map", "显示完整导图"), #selector(menuShowFullMap))
        }
        return menu
    }

    @objc private func menuMapStructure(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = Skeleton(rawValue: raw) else { return }
        store?.setMapSkeleton(kind); refresh()
    }
    @objc private func menuBranchStructure(_ sender: NSMenuItem) {
        let kind = (sender.representedObject as? String).flatMap(Skeleton.init(rawValue:))
        store?.setBranchSkeleton(kind); refresh()
    }
    @objc private func menuChild() { store?.addChild(); refresh() }
    @objc private func menuSibling() { store?.addSibling(); refresh() }
    @objc private func menuSiblingBefore() { store?.addSibling(before: true); refresh() }
    @objc private func menuParent() { store?.addParent(); refresh() }
    @objc private func menuEdit() { store?.editingID = store?.selectedID; refresh() }
    @objc private func menuCollapse() { store?.toggleCollapse(); refresh() }
    @objc private func menuExpandAll() { store?.expandAll(); refresh() }
    @objc private func menuCollapseAll() { store?.collapseAll(); refresh() }
    @objc private func menuExpandSubtree() { store?.expandSubtree(of: store?.selectedID); refresh() }
    @objc private func menuCollapseSubtree() { store?.collapseSubtree(of: store?.selectedID); refresh() }
    @objc private func menuRelationship() { store?.addRelationship(); refresh() }
    @objc private func menuInteractiveRelationship() { store?.beginInteractiveRelationship(); refresh() }
    @objc private func menuBoundary() { store?.addBoundary(); refresh() }
    @objc private func menuSummary() { store?.addSummary(); refresh() }
    @objc private func menuCallout() { store?.addCallout(); refresh() }
    @objc private func menuDuplicate() { store?.duplicateSelection(); refresh() }
    @objc private func menuCopyStyle() { store?.copyStyle() }
    @objc private func menuPasteStyle() { store?.pasteStyle(); refresh() }
    @objc private func menuResetStyle() { store?.resetStyle(); refresh() }
    @objc private func menuAddTask() {
        _ = store?.addTask()
        refresh()
    }
    @objc private func menuToggleTask() {
        guard let id = store?.selectedID else { return }
        store?.toggleTaskCompletion(id: id)
        refresh()
    }
    @objc private func menuToggleFocus() {
        guard let store else { return }
        if let id = store.selectedID {
            store.focusID = (store.focusID == id) ? nil : id
        } else {
            store.focusID = nil
        }
        refresh()
    }
    @objc private func menuShowFullMap() { store?.focusID = nil; refresh() }
    @objc private func menuSortSubtopics(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let order = TopicSortOrder(rawValue: raw) else { return }
        store?.sortSubtopics(by: order)
        refresh()
    }
    @objc private func menuDetachFloating() {
        guard let store, let id = store.selectedID, id != store.sheet.root.id, let frame = nodes[id]?.frame else { return }
        store.move(id, to: nil, position: CGPoint(x: frame.midX + 24, y: frame.midY + 24))
        refresh()
    }
    @objc private func menuNewSheetFromBranch() { store?.newSheetFromSelectedBranch(); refresh() }
    @objc private func menuFloatingHere() {
        let pt = contextMenuWorldPoint ?? camera.world(CGPoint(x: bounds.midX, y: bounds.midY))
        store?.addFloating(at: pt)
        refresh()
    }
    @objc private func menuOpenPopover(_ sender: NSMenuItem) {
        guard let id = store?.selectedID, let kind = sender.representedObject as? String else { return }
        postTopicPopover(topicID: id, kind: kind)
    }
    @objc private func menuEditAnnotation() {
        guard let ann = store?.selectedAnnotation else { return }
        switch ann {
        case .boundary(let id): beginAnnotationEditor(.boundary(id))
        case .summary(let id): beginAnnotationEditor(.summary(id))
        case .relationship(let id): beginAnnotationEditor(.relationship(id))
        case .callout(let id): beginAnnotationEditor(.callout(id))
        }
    }
    @objc private func menuResetCalloutPosition() {
        guard case .callout(let id)? = store?.selectedAnnotation else { return }
        store?.updateCalloutOffset(nil, on: id)
        refresh()
    }
    @objc private func menuReverseRelationship() {
        guard case .relationship(let id)? = store?.selectedAnnotation,
              let rel = store?.sheet.relationships.first(where: { $0.id == id }) else { return }
        store?.retargetRelationship(id, from: rel.target, to: rel.source)
        refresh()
    }
    @objc private func menuResetRelationshipControlPoints() {
        guard case .relationship(let id)? = store?.selectedAnnotation else { return }
        store?.resetRelationshipControlPoints(id)
        refresh()
    }
    @objc private func menuDelete() { deleteSelectedItem(); refresh() }
    @objc private func menuFit() { fitWholeMap() }
    @objc private func menuCenterMap() {
        if let rootID = store?.sheet.root.id { reveal(rootID, center: true) }
    }
    @objc private func menuActualSize() { setZoom(1) }

    @objc public func copy(_ sender: Any?) {
        if let store { TopicClipboard.copy(from: store) }
    }
    @objc public func cut(_ sender: Any?) {
        guard let store, TopicClipboard.cut(from: store) else { return }
        refresh()
    }
    @objc public func paste(_ sender: Any?) {
        guard let store else { return }
        TopicClipboard.paste(into: store)
        refresh()
        if let id = store.selectedID { reveal(id) }
    }

    private func postToast(_ message: String) {
        NotificationCenter.default.post(
            name: Notification.Name("AexusShowToast"),
            object: store,
            userInfo: ["message": message]
        )
    }

    @objc private func menuCopyBranchAs(_ sender: NSMenuItem) {
        guard let store,
              let id = store.selectedID,
              let raw = sender.representedObject as? String,
              let format = TopicClipboard.CopyFormat(rawValue: raw) else { return }
        guard TopicClipboard.copyBranch(id, from: store, as: format) else { return }
        switch format {
        case .markdown: postToast("Copied Branch as Markdown")
        case .mermaid: postToast("Copied Branch as Mermaid")
        case .png: postToast("Copied Branch as PNG (2×)")
        case .svg: postToast("Copied Branch as SVG")
        }
    }

    @objc private func menuCopyMapAs(_ sender: NSMenuItem) {
        guard let store,
              let raw = sender.representedObject as? String,
              let format = TopicClipboard.CopyFormat(rawValue: raw) else { return }
        guard TopicClipboard.copyMap(from: store, as: format) else { return }
        switch format {
        case .markdown: postToast("Copied Map as Markdown")
        case .mermaid: postToast("Copied Map as Mermaid")
        case .png: postToast("Copied Map as PNG (2×)")
        case .svg: postToast("Copied Map as SVG")
        }
    }
    func handleKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if editor == nil, window?.firstResponder === self {
            if handleZoomShortcut(event) { return true }
            if isReturn, modifiers == .command || modifiers == .shift || modifiers == .option {
                if modifiers == .option || modifiers == .shift { store?.addSibling(before: true) }
                else { store?.addParent() }
                refresh()
                if let id = store?.selectedID { reveal(id) }
                return true
            }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": copy(nil); return true
                case "x": cut(nil); return true
                case "v": paste(nil); return true
                case "d": store?.duplicateSelection(); refresh(); return true
                case "l": store?.beginInteractiveRelationship(); refresh(); return true
                case "/": store?.toggleCollapse(); refresh(); return true
                case ";":
                    if let store {
                        if let id = store.selectedID {
                            store.focusID = (store.focusID == id) ? nil : id
                        } else if store.focusID != nil {
                            store.focusID = nil
                        }
                        refresh()
                    }
                    return true
                default: break
                }
            }
            if modifiers == [.command, .option] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": store?.copyStyle(); return true
                case "v": store?.pasteStyle(); refresh(); return true
                default: break
                }
            }
            if modifiers == [.command, .shift],
               (event.charactersIgnoringModifiers == "/" || event.keyCode == 44), let store {
                toggleCollapseAllDescendants(in: store)
                refresh()
                return true
            }
        }
        if let editor, window?.firstResponder === editor, !editor.hasMarkedText(), isReturn,
           modifiers == .command || modifiers == .shift || modifiers == .option || modifiers == .control {
            return editor.performKeyEquivalent(with: event)
        }
        return super.performKeyEquivalent(with: event)
    }
}
