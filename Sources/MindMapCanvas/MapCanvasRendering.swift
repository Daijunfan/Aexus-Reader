import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Viewport drawing and bounded overview raster caching.
extension MapCanvas {
    func invalidateOverviewRaster() {
        overviewRaster = nil
        overviewAttempt = nil
        overviewCacheUsedLastFrame = false
    }

    @discardableResult private func recordSnapshotDrawPhase(_ name: String, since started: CFTimeInterval) -> CFTimeInterval {
        guard profilesSnapshotDraw else { return 0 }
        let now = CACurrentMediaTime()
        snapshotDrawPhaseMilliseconds[name, default: 0] += (now - started) * 1_000
        return now
    }

    /// The same three ordered strokes serve both the live vector fallback and
    /// the transparent overview raster. No annotation or interaction is cached.
    private func drawOverviewPaths(_ ctx: CGContext) {
        var phaseStarted = profilesSnapshotDraw ? CACurrentMediaTime() : 0
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.addPath(overviewCellPath)
        ctx.setStrokeColor(ink.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.55 / camera.scale); ctx.strokePath()
        phaseStarted = recordSnapshotDrawPhase("overviewCells", since: phaseStarted)
        ctx.addPath(overviewEdgePath)
        ctx.setStrokeColor(ink.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.48 / camera.scale); ctx.strokePath()
        phaseStarted = recordSnapshotDrawPhase("overviewEdges", since: phaseStarted)
        ctx.addPath(structurePath)
        ctx.setStrokeColor(ink.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(0.8 / camera.scale); ctx.strokePath()
        recordSnapshotDrawPhase("overviewStructure", since: phaseStarted)
    }

    private func makeOverviewRaster(_ key: CanvasOverviewKey) -> CanvasOverviewRaster? {
        let started = ContinuousClock.now
        let raw = overviewPathBounds
        guard !raw.isNull, !raw.isInfinite,
              raw.minX.isFinite, raw.minY.isFinite,
              raw.maxX.isFinite, raw.maxY.isFinite else { return nil }
        // Cover round stroke caps/joins plus four device pixels for filtering.
        let padding = 0.4 / key.zoom + 4 / key.density
        let minX = floor((raw.minX - padding) * key.density)
        let minY = floor((raw.minY - padding) * key.density)
        let maxX = ceil((raw.maxX + padding) * key.density)
        let maxY = ceil((raw.maxY + padding) * key.density)
        let widthValue = maxX - minX, heightValue = maxY - minY
        let pixelLimit = 4_000_000, byteLimit = 16_000_000
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite,
              widthValue.isFinite, heightValue.isFinite,
              widthValue >= 1, heightValue >= 1,
              widthValue <= 16_384, heightValue <= 16_384,
              let width = Int(exactly: widthValue), let height = Int(exactly: heightValue),
              width <= pixelLimit / height else { return nil }
        let rowBytes = width * 4
        guard rowBytes <= byteLimit / height else { return nil }
        let worldRect = CGRect(x: minX / key.density, y: minY / key.density,
                               width: CGFloat(width) / key.density,
                               height: CGFloat(height) / key.density)
        guard worldRect.minX.isFinite, worldRect.minY.isFinite,
              worldRect.maxX.isFinite, worldRect.maxY.isFinite,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let raster = CGContext(data: nil, width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: rowBytes,
                                     space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              raster.bitsPerComponent == 8, raster.bitsPerPixel == 32,
              raster.bytesPerRow > 0, raster.bytesPerRow <= byteLimit / height else { return nil }
        raster.clear(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        raster.translateBy(x: 0, y: CGFloat(height))
        raster.scaleBy(x: key.density, y: -key.density)
        raster.translateBy(x: -worldRect.minX, y: -worldRect.minY)
        drawOverviewPaths(raster)
        raster.flush()
        guard let image = raster.makeImage(),
              image.width == width, image.height == height,
              image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.bytesPerRow > 0, image.bytesPerRow <= byteLimit / height else { return nil }
        let duration = started.duration(to: .now)
        let milliseconds = Double(duration.components.seconds) * 1_000 +
            Double(duration.components.attoseconds) / 1e15
        // Keep only the immutable image, never its construction context/buffer.
        return CanvasOverviewRaster(image: image, worldRect: worldRect,
                                    bytes: image.bytesPerRow * height,
                                    firstBuildMilliseconds: milliseconds)
    }

    private func drawOverview(_ ctx: CGContext) {
        if sceneMotion != nil {
            overviewVectorDrawCount &+= 1
            drawOverviewPaths(ctx)
            return
        }
        if cameraMotion != nil {
            if let raster = overviewRaster,
               let attempt = overviewAttempt,
               attempt.generation == overviewGeneration,
               attempt.color == ink.cgColor {
                ctx.saveGState()
                ctx.translateBy(x: raster.worldRect.minX, y: raster.worldRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .low
                ctx.draw(raster.image, in: CGRect(origin: .zero, size: raster.worldRect.size))
                ctx.restoreGState()
                overviewCacheUsedLastFrame = true
                overviewCacheDrawCount &+= 1
                return
            }
            overviewVectorDrawCount &+= 1
            drawOverviewPaths(ctx)
            return
        }
        // This CTM already includes both camera zoom and the actual target's
        // backing transform; offscreen snapshots may differ from the window.
        let transform = ctx.ctm
        let density = hypot(transform.a, transform.b)
        let verticalDensity = hypot(transform.c, transform.d)
        guard camera.scale.isFinite, camera.scale > 0,
              density.isFinite, verticalDensity.isFinite,
              density > 0, verticalDensity > 0,
              transform.a > 0, transform.d < 0,
              abs(transform.b) < 1e-8, abs(transform.c) < 1e-8,
              abs(density - verticalDensity) <= density * 1e-9 else {
            invalidateOverviewRaster()
            overviewVectorDrawCount &+= 1
            drawOverviewPaths(ctx)
            return
        }
        let key = CanvasOverviewKey(generation: overviewGeneration, zoom: camera.scale,
                                    density: density, color: ink.cgColor)
        if overviewAttempt?.matches(key) != true {
            // Drop the old image before allocating a different scale/theme.
            invalidateOverviewRaster()
            overviewAttempt = key
            overviewRaster = makeOverviewRaster(key)
            if overviewRaster != nil { overviewCacheBuildCount &+= 1 }
        }
        guard let raster = overviewRaster else {
            // A failed/budget-exceeded key is remembered until it changes.
            overviewVectorDrawCount &+= 1
            drawOverviewPaths(ctx)
            return
        }
        ctx.saveGState()
        // The bitmap was built top-down. Reflect only its local image draw so
        // image top maps to world minY inside this already-flipped canvas.
        ctx.translateBy(x: raster.worldRect.minX, y: raster.worldRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(raster.image, in: CGRect(origin: .zero, size: raster.worldRect.size))
        ctx.restoreGState()
        overviewCacheUsedLastFrame = true
        overviewCacheDrawCount &+= 1
    }

    /// Retiring content sits behind the active topic silhouettes and their
    /// collapse badges, even when an authored topic fill is translucent. Clip
    /// each hole separately: intersecting complements avoids an even-odd
    /// overlap revealing ghosts between two nodes.
    func clipRetiringContent(in visible: CGRect, ctx: CGContext, nonEnteringOnly: Bool = false) {
        for id in nodeIndex.query(visible) {
            guard let node = nodes[id] else { continue }
            if nonEnteringOnly {
                guard enteringOpacity[id] == nil else { continue }
            } else {
                guard (enteringOpacity[id] ?? 1) > 0 else { continue }
            }
            ctx.beginPath()
            ctx.addRect(visible)
            let shape = effectiveShape(for: node.topic, depth: node.depth)
            if shape.contains("underline") || shape.contains("none") || shape == "bracket" {
                // Open bracket strokes have no filled interior; protect the
                // same rectangular title area used by plain-topic hit testing.
                ctx.addRect(node.frame)
            } else {
                ctx.addPath(presentedOutline(node))
            }
            ctx.clip(using: .evenOdd)
            if !node.topic.children.isEmpty {
                let badge = collapseRect(node)
                if badge.intersects(visible) {
                    ctx.beginPath()
                    ctx.addRect(visible)
                    ctx.addPath(CGPath(roundedRect: badge, cornerWidth: badge.height / 2,
                                       cornerHeight: badge.height / 2, transform: nil))
                    ctx.clip(using: .evenOdd)
                }
            }
        }
    }

    @discardableResult private func drawEdge(_ edge: CanvasEdge, opacity: CGFloat, visible: CGRect, ctx: CGContext) -> Bool {
        guard opacity > 0 else { return false }
        if edge.geometry?.suppressesStroke == true { return false }
        let path = presentedEdgePath(edge)
        guard !path.isEmpty, edge.isVisible(in: visible) else { return false }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let searchOpacity: CGFloat = store?.selection.contains(edge.identity.child) == true ? 1 :
            (filteredOpacity[edge.identity.child] ?? 1)
        ctx.setAlpha(min(1, opacity) * searchOpacity)
        let color = NSColor.canvasHex(edge.style.branchColor) ?? NSColor.canvasHex(edge.style.border) ?? branchColor(edge.branch)
        ctx.addPath(path)
        if edge.isTapered {
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        } else {
            ctx.setStrokeColor(color.cgColor)
            let lw = max(0.85 / camera.scale, min(16, CGFloat(edge.style.lineWidth)))
            ctx.setLineWidth(lw)
            let pattern = (edge.style.branchDash ?? edge.style.lineStyle).lowercased()
            if pattern.contains("dash") {
                ctx.setLineDash(phase: 0, lengths: [max(5, lw * 2.6), max(4, lw * 2.0)])
            } else if pattern.contains("dot") {
                ctx.setLineDash(phase: 0, lengths: [max(0.6, lw * 0.4), max(4, lw * 2.2)])
            }
            ctx.strokePath()
        }
        return true
    }

    func drawCanvas(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let drawStarted = profilesSnapshotDraw ? CACurrentMediaTime() : 0
        defer {
            if profilesSnapshotDraw {
                let total = (CACurrentMediaTime() - drawStarted) * 1_000
                let attributed = ["overviewCells", "overviewEdges", "overviewStructure", "batchedNodes", "minimap"]
                    .reduce(0.0) { $0 + (snapshotDrawPhaseMilliseconds[$1] ?? 0) }
                snapshotDrawPhaseMilliseconds["remaining"] = max(0, total - attributed)
                snapshotDrawPhaseMilliseconds["total"] = total
            }
        }
        overviewCacheUsedLastFrame = false
        overviewRectanglePrimitiveUsedLastFrame = false
        activeEdgeDrawCount = 0
        paper.setFill()
        dirtyRect.fill()
        guard let store else { return }
        if !initialFit, !nodes.isEmpty { hasEstablishedCamera = true }
        ctx.saveGState()
        ctx.translateBy(x: camera.translation.x, y: camera.translation.y)
        ctx.scaleBy(x: camera.scale, y: camera.scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let paintMargin = max(32, 12 / camera.scale)
        let visible = camera.world(dirtyRect).insetBy(dx: -paintMargin, dy: -paintMargin)
        let overview = camera.scale < CanvasTokens.Interaction.overviewScaleThreshold
        if !overview {
            if overviewAttempt != nil { invalidateOverviewRaster() }
            drawStructure(ctx, visible:visible, cellsOnly:true)
        } else if sceneMotion != nil {
            drawStructure(ctx, visible:visible, cellsOnly:true, transitionsOnly:true)
        }
        drawBoundaries(store.sheet, ctx: ctx, visible: visible)
        if overview {
            drawOverview(ctx)
            if sceneMotion != nil { drawStructure(ctx, visible:visible, cellsOnly:false, transitionsOnly:true) }
        } else { drawStructure(ctx, visible:visible, cellsOnly:false) }
        // Removed branches keep their original styled path for the same short
        // exit as their topics. Retained identities are never drawn twice.
        if !retiringEdges.isEmpty {
            ctx.saveGState()
            clipRetiringContent(in: visible, ctx: ctx)
            for edge in retiringEdges where edge.bounds.intersects(visible) && edge.isVisible(in: visible) {
                drawEdge(edge, opacity: retiringEdgeAlphas[edge.identity] ?? 0, visible: visible, ctx: ctx)
            }
            ctx.restoreGState()
        }
        for i in overview ? [] : edgeIndex.query(visible).sorted() {
            let edge = edges[i]
            resolveCurrentEdgeBoundsForDrawing(edge)
            guard edge.isVisible(in: visible) else { continue }
            if drawEdge(edge, opacity: enteringEdgeOpacity[edge.identity] ?? 1, visible: visible, ctx: ctx) {
                activeEdgeDrawCount += 1
            }
        }
        drawRelationships(store.sheet, ctx: ctx, visible: visible)
        drawSummaries(store.sheet, ctx: ctx, visible: visible)
        let selected = store.selection
        let simplifiedScale = CanvasTokens.Interaction.simplifiedNodesScaleThreshold
        if !retiringNodes.isEmpty, camera.scale >= simplifiedScale {
            ctx.saveGState()
            clipRetiringContent(in: visible, ctx: ctx)
            for node in retiringNodes where node.frame.insetBy(dx: -24, dy: -24).intersects(visible) {
                drawNode(node, selected: false, opacity: retiringAlphas[node.topic.id] ?? 0, ctx: ctx)
            }
            ctx.restoreGState()
        }
        // Stable scene order is shared by full and partial paints, including
        // overlapping translucent nodes. R-tree query order is intentionally free.
        let visibleIDs = renderCandidates(in: visible, selection: selected).sorted { a, b in
            let priorityA = selected.contains(a) ? 2 : (a == hoverID || hoverProgress[a] != nil) ? 1 : 0
            let priorityB = selected.contains(b) ? 2 : (b == hoverID || hoverProgress[b] != nil) ? 1 : 0
            if priorityA != priorityB { return priorityA < priorityB }
            let depthA = nodes[a]?.depth ?? 0, depthB = nodes[b]?.depth ?? 0
            if depthA != depthB { return depthA < depthB }
            return (nodePaintRanks[a] ?? 0) < (nodePaintRanks[b] ?? 0)
        }
        // Draw selected/hovered nodes last, to preserve interaction outlines.
        if camera.scale < simplifiedScale {
            // At overview scale, individual strokes and shadows cost more than
            // they contribute visually. Draw a combined path in one call.
            let batchStarted = profilesSnapshotDraw ? CACurrentMediaTime() : 0
            ctx.setFillColor(ink.withAlphaComponent(overviewFilterOpacity).cgColor)
            let transform = ctx.ctm
            let backingX = transform.a / camera.scale, backingY = transform.d / camera.scale
            let backingTolerance = CGFloat.ulpOfOne * 16
            // Descending minY / ascending minX matched the original winding
            // pixels in all 60 overlap/subpixel tests and the real 5k frame at
            // 2x. The 1x/3x probes found 1-LSB differences, so only actual 2x
            // backing (within floating-point roundoff) may use this order.
            if filterMotion == nil,
               overviewFilterOpacity == CanvasTokens.Filter.overviewActiveOpacity || overviewFilterOpacity == CanvasTokens.Filter.overviewFilteredOpacity,
               overviewNodeRectsValid, overviewNodeRects.count == nodes.count,
               backingX.isFinite, backingY.isFinite,
               abs(backingX - 2) <= backingTolerance, abs(backingY + 2) <= backingTolerance,
               transform.tx.isFinite, transform.ty.isFinite,
               transform.a > 0, transform.d < 0, transform.b == 0, transform.c == 0 {
                ctx.fill(overviewNodeRects)
                overviewRectanglePrimitiveUsedLastFrame = true
            } else {
                ctx.addPath(minimapPath)
                ctx.fillPath()
            }
            recordSnapshotDrawPhase("batchedNodes", since: batchStarted)
            if let rootID, let node = nodes[rootID], !selected.contains(rootID),
               rootID != hoverID, hoverProgress[rootID] == nil, !searchMatches.contains(rootID) {
                drawNode(node, selected: false, ctx: ctx)
            }
        } else {
            // Paint emerging child topics behind their non-entering parent topic & collapse badge
            // (deepest-first so grandchildren also slide out from underneath their parent).
            if !enteringOpacity.isEmpty {
                let enteringIDs = visibleIDs.filter { enteringOpacity[$0] != nil }.sorted { a, b in
                    let depthA = nodes[a]?.depth ?? 0, depthB = nodes[b]?.depth ?? 0
                    if depthA != depthB { return depthA > depthB }
                    return (nodePaintRanks[a] ?? 0) < (nodePaintRanks[b] ?? 0)
                }
                if !enteringIDs.isEmpty {
                    ctx.saveGState()
                    clipRetiringContent(in: visible, ctx: ctx, nonEnteringOnly: true)
                    for id in enteringIDs {
                        if let node = nodes[id] { drawNode(node, selected: selected.contains(id), ctx: ctx) }
                    }
                    ctx.restoreGState()
                }
            }
            for id in visibleIDs where enteringOpacity[id] == nil && !selected.contains(id) && id != hoverID && hoverProgress[id] == nil {
                if let node = nodes[id] { drawNode(node, selected: false, ctx: ctx) }
            }
        }
        for id in visibleIDs where enteringOpacity[id] == nil && (selected.contains(id) || id == hoverID || hoverProgress[id] != nil || (camera.scale < simplifiedScale && searchMatches.contains(id))) {
            if let node = nodes[id] { drawNode(node, selected: selected.contains(id), ctx: ctx) }
        }
        if let resize = imageResize, let node = nodes[resize.topic], let image = nodeImage(node) {
            ctx.saveGState()
            ctx.setFillColor(paper.withAlphaComponent(0.94).cgColor)
            ctx.fill(resize.preview)
            image.draw(in: resize.preview, from: .zero, operation: .sourceOver, fraction: 0.92,
                       respectFlipped: true, hints: nil)
            drawImageHandles(resize.preview, ctx: ctx)
            ctx.restoreGState()
        }
        if let id = dragID, let p = dragWorldPoint, didDrag, let anchor = nodes[id] {
            let ghostOffset = CGPoint(
                x: CanvasTokens.Drag.ghostCursorOffset.x / camera.scale,
                y: CanvasTokens.Drag.ghostCursorOffset.y / camera.scale
            )
            let delta = CGPoint(x: p.x - anchor.frame.midX + ghostOffset.x,
                                y: p.y - anchor.frame.midY + ghostOffset.y)
            let leadID = dragGroupSet.contains(id) ? id : (dragGroup.first ?? id)
            if let lead = nodes[leadID] {
                // Paint the additional selected roots with a shared outline.
                let ghosts = CGMutablePath()
                for other in dragGroup where other != leadID {
                    guard let frame = nodes[other]?.frame else {continue}
                    let moved = frame.offsetBy(dx:delta.x,dy:delta.y)
                    if moved.intersects(visible) {ghosts.addRoundedRect(in:moved,cornerWidth:5,cornerHeight:5)}
                }
                ctx.addPath(ghosts);ctx.setFillColor(chromeAccent.withAlphaComponent(0.10).cgColor);ctx.fillPath()
                ctx.addPath(ghosts);ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(1.2/camera.scale);ctx.strokePath()
                let center=CGPoint(x:lead.frame.midX+delta.x,y:lead.frame.midY+delta.y)
                drawDragGhost(lead,at:center,ctx:ctx)
            }
        }
        if store.pendingRelationshipSourceID != nil {
            drawPendingRelationshipPreview(ctx)
        }
        if let resize = widthResize, let node = nodes[resize.topic] {
            let cx = node.frame.midX
            let preview = CGRect(x: cx - resize.currentWidth / 2, y: node.frame.minY,
                                 width: resize.currentWidth, height: node.frame.height)
            let p = CGPath(roundedRect: preview, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.saveGState()
            ctx.addPath(p)
            ctx.setStrokeColor(chromeAccent.cgColor)
            ctx.setLineWidth(1.5 / camera.scale)
            ctx.setLineDash(phase: 0, lengths: [4 / camera.scale, 3 / camera.scale])
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.restoreGState()
        if let marquee {
            ctx.setFillColor(chromeAccent.withAlphaComponent(0.12).cgColor)
            ctx.fill(marquee)
            ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(marquee)
        }
        if store.sheet.showLegend, !usedSheetMarkers.isEmpty {
            drawMarkerLegend(ctx)
        }
        if store.showMinimap {
            let minimapStarted = profilesSnapshotDraw ? CACurrentMediaTime() : 0
            drawMinimap(ctx)
            recordSnapshotDrawPhase("minimap", since: minimapStarted)
        }
        drawZoomHUD(ctx)
    }

    /// Share candidate selection with diagnostics so reported counts follow the
    /// real draw path. Overview needs only interaction/search highlights.
    func renderCandidates(in visible: CGRect, selection: Set<UUID>) -> Set<UUID> {
        if camera.scale >= CanvasTokens.Interaction.simplifiedNodesScaleThreshold {
            let candidates = nodePaintIndex.query(visible)
            guard sceneMotion != nil else { return candidates }
            // Motion indexes cover the whole trip; only current painted
            // rectangles decide what is actually submitted to the renderer.
            return Set(candidates.filter { presentedPaintBounds($0)?.intersects(visible) == true })
        }
        var candidates = selection
        if let hoverID { candidates.insert(hoverID) }
        candidates.formUnion(hoverProgress.keys)
        candidates.formUnion(searchMatches)
        return Set(candidates.filter { presentedPaintBounds($0)?.intersects(visible) == true })
    }

    func presentedPaintBounds(_ id: UUID) -> CGRect? {
        if sceneMotion != nil { return nodes[id].map { paintBounds(for: $0) } }
        return nodePaintBounds[id]
    }
}
