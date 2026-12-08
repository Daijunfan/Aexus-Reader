import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import AexusCore

extension MindMapInfiniteCanvasNSView {
    func renderCanvas(_ dirtyRect: NSRect) {
        let frameStart = CACurrentMediaTime()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = store?.palette ?? AexusTokens.palette(for: .lightWhite)
        let theme = store?.theme ?? .lightWhite
        let recallMasked = store?.recallMaskEnabled ?? false

        // 1. Canvas Background + Optional Dot Grid (Aexus Reader smooth #EAEBF3 in Light mode; dot grid off by default per M-01.1)
        ctx.setFillColor(palette.mindMapBackground.cgColor)
        ctx.fill(bounds)
        if UserDefaults.standard.bool(forKey: "com.aexus.reader.mindmap.showGrid") {
            drawAdaptiveDotGrid(in: ctx, palette: palette)
        }

        // 2. World-Space Frustum Culling via STR 2D R-Tree
        let cullRect = visibleWorldRect(marginScreenPts: 80)
        let visibleEntries = snapshot.nodeSpatialIndex.queryEntries(intersecting: cullRect)
        let visibleConnEntries = snapshot.connectorSpatialIndex.queryEntries(intersecting: cullRect)
        let isOffscreenRendering = NSApplication.shared.activationPolicy() == .prohibited
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let preferredRasterScale = CanvasLODLevel.quantizedRasterScale(zoomScale: zoomScale, backingScale: backingScale)
        var rasterScaleTenths = max(1, Int(round(preferredRasterScale * 10.0)))
        var lod = CanvasLODLevel.resolve(for: zoomScale)
        if !isOffscreenRendering, lod != .micro {
            let cardSizes = visibleEntries.compactMap { entry -> CGSize? in
                guard snapshot.nodeByID[entry.id] != nil else { return nil }
                return snapshot.nodeRects[entry.id]?.size
            }
            if let fittingScale = Self.rasterScaleFittingBudget(
                cardSizes: cardSizes,
                requestedScaleTenths: rasterScaleTenths,
                maxByteCost: bitmapCache.maxByteCost,
                maxCardCount: bitmapCache.maxCardCount
            ) {
                rasterScaleTenths = fittingScale
            } else {
                // A working set larger than the LRU cannot converge by repeatedly
                // evicting itself. Dense overviews use the existing vector micro LOD.
                lod = .micro
            }
        }
        lastRenderedLOD = lod
        var hadRasterFailure = false

        ctx.saveGState()
        ctx.translateBy(x: panOffset.x, y: panOffset.y)
        ctx.scaleBy(x: zoomScale, y: zoomScale)

        // 3. MindMapFrames (`脑图框 / 分组` container box behind nodes)
        for rf in snapshot.resolvedFrames where rf.worldRect.intersects(cullRect) {
            ReaderNodeCardRenderer.drawMindMapFrameBody(rf, in: ctx, palette: palette, isSelected: controller?.selectedFrameID == rf.id)
        }

        // 4. Framework Mode Curly Braces & Translucent Chapter Containers (`framework` layout)
        if snapshot.layoutStyle == .framework {
            for group in snapshot.frameworkGroups where group.containerRect.insetBy(dx: -40, dy: -20).intersects(cullRect) {
                ReaderNodeCardRenderer.drawFrameworkGroup(group, in: ctx, palette: palette)
            }
        }

        // 5. Ancestor focus and routed tree connectors, batched by color at micro LOD.
        let ancestorFocusSet = activeAncestorChain()
        if lod == .micro && visibleConnEntries.count > 64 {
            var pathsByColor = [Int: CGMutablePath]()
            var highlightedPath: CGMutablePath?
            for entry in visibleConnEntries {
                guard let conn = snapshot.connectorByID[entry.id] else { continue }
                if ancestorFocusSet.contains(conn.childID) {
                    let hp = highlightedPath ?? {
                        let p = CGMutablePath()
                        highlightedPath = p
                        return p
                    }()
                    hp.move(to: conn.start)
                    hp.addCurve(to: conn.end, control1: conn.control1, control2: conn.control2)
                } else {
                    let p = pathsByColor[conn.colorIndex] ?? {
                        let np = CGMutablePath()
                        pathsByColor[conn.colorIndex] = np
                        return np
                    }()
                    p.move(to: conn.start)
                    p.addCurve(to: conn.end, control1: conn.control1, control2: conn.control2)
                }
            }
            ctx.saveGState()
            ctx.setLineWidth(1.35)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let connAlpha: CGFloat = palette.isDark ? 0.80 : 0.76
            for (cIdx, path) in pathsByColor {
                let baseWire = ReaderNodeCardRenderer.branchWireCGColor(colorIndex: cIdx, palette: palette)
                ctx.setStrokeColor(baseWire.copy(alpha: connAlpha) ?? baseWire)
                ctx.addPath(path)
                ctx.strokePath()
            }
            if let hp = highlightedPath {
                ctx.setStrokeColor(palette.accent.cgColor)
                ctx.setLineWidth(1.9)
                ctx.addPath(hp)
                ctx.strokePath()
            }
            ctx.restoreGState()
        } else {
            for entry in visibleConnEntries {
                if let conn = snapshot.connectorByID[entry.id] {
                    let isHighlighted = ancestorFocusSet.contains(conn.childID)
                    ReaderNodeCardRenderer.drawBranchConnector(
                        conn, in: ctx, palette: palette, isHighlighted: isHighlighted,
                        strokedOutline: branchStrokeCache.path(for: conn, highlighted: isHighlighted)
                    )
                }
            }
        }

        // 6. Visible MindMapNode Cards (3-Tier LOD + Quantized Retina Bitmap LRU Cache)
        let selectedSet = store?.selectedNodeIDs ?? []
        let focusedID = store?.focusedNodeID
        let validStudySetNodeIDs: Set<String> = !cachedValidNodeIDs.isEmpty
            ? cachedValidNodeIDs
            : (store.map { Set($0.nodes.map(\.id)) } ?? Set(snapshot.nodeByID.keys))
        let draggingSet: Set<String> = {
            if case let .draggingNodes(_, movingIDs, _, _, delta, _, _) = interaction,
               MindMapNodeActivationPolicy.isDrag(worldDelta: delta, zoomScale: zoomScale) {
                return Set(movingIDs)
            }
            return []
        }()

        let isActivelyMovingCamera = isCameraInMotion
        // Pixel sampling avoids per-pixel resampling work during camera motion.
        // A trailing draw restores high-quality filtering as soon as input settles;
        // both GUI interaction and diagnostics use this same production path.
        ctx.interpolationQuality = isActivelyMovingCamera ? .none : .high
        if isActivelyMovingCamera { scheduleCameraQualityRestoration() }

        let perFrameRasterBudget = isActivelyMovingCamera ? Self.maxNewBitmapsPerFrameInteractive : Self.maxNewBitmapsPerFrameIdle
        let permitsCardRasterization = isOffscreenRendering || !isActivelyMovingCamera
        bitmapCache.synchronousDecodeThumbnails = isOffscreenRendering
        // Moving cameras reuse retained textures or the micro fallback. The existing
        // trailing quality draw fills missing cards after input settles.
        // Idle draws retain a time budget; offscreen exports decode deterministically.
        let rasterTimeBudget: CFTimeInterval = isActivelyMovingCamera ? 0.002 : 0.004
        let rasterStart = CACurrentMediaTime()

        if lod == .micro && activeFilterMatchedIDs == nil && draggingSet.isEmpty {
            bitmapCache.drawMicroCardsBatch(
                in: ctx,
                entries: visibleEntries,
                snapshot: snapshot,
                palette: palette,
                selectedSet: selectedSet,
                focusedID: focusedID
            )
        } else {
            var newRastersThisFrame = 0
            for entry in visibleEntries {
                guard let node = snapshot.nodeByID[entry.id],
                      let cardRect = snapshot.nodeRects[entry.id],
                      cardRect.width.isFinite, cardRect.width > 0,
                      cardRect.height.isFinite, cardRect.height > 0 else { continue }

                let isDimmedByFilter = (activeFilterMatchedIDs != nil) && !(activeFilterMatchedIDs!.contains(node.id))
                let isDraggingThis = draggingSet.contains(node.id)
                let isRoot = (snapshot.nodeDepths[node.id] ?? 0) == 0
                let hiddenCount = snapshot.hiddenDescendantCounts[node.id] ?? 0

                ctx.saveGState()
                if isDimmedByFilter {
                    ctx.setAlpha(0.24)
                } else if isDraggingThis {
                    ctx.setAlpha(0.84)
                }

                // Normal paper shadow is retained in the bounded card texture.
                // Only the actively lifted card needs an extra elevation layer.
                if lod != .micro && !isDimmedByFilter && isDraggingThis {
                    ReaderNodeCardRenderer.drawCardAmbientShadow(
                        for: cardRect.insetBy(dx: 0.6, dy: 0.6),
                        in: ctx,
                        palette: palette,
                        isElevated: isDraggingThis
                    )
                }

                if lod == .micro {
                    ctx.saveGState()
                    ctx.translateBy(x: cardRect.minX, y: cardRect.minY)
                    bitmapCache.drawCardVectorContent(
                        in: ctx,
                        bounds: CGRect(origin: .zero, size: cardRect.size),
                        node: node,
                        palette: palette,
                        lod: .micro,
                        hiddenDescendantCount: hiddenCount,
                        isRoot: isRoot,
                        recallMasked: recallMasked,
                        validNodeIDs: validStudySetNodeIDs
                    )
                    ctx.restoreGState()
                } else {
                    let sig = cachedCardContentSignatures[node.id] ?? MindMapCardBitmapCache.signature(
                        for: node,
                        hiddenDescendantCount: hiddenCount,
                        isRoot: isRoot,
                        validNodeIDs: validStudySetNodeIDs
                    )
                    let key = MindMapCardBitmapCache.CacheKey(
                        nodeID: node.id,
                        contentSignature: sig,
                        theme: theme,
                        lod: lod,
                        rasterScaleTenths: rasterScaleTenths,
                        widthInt: Int(cardRect.width),
                        heightInt: Int(cardRect.height),
                        recallMasked: recallMasked && !selectedSet.contains(node.id),
                        isDark: palette.isDark
                    )

                    var cardImage = bitmapCache.cachedImage(for: key)
                    if cardImage == nil {
                        let hasRasterAllowance = permitsCardRasterization
                            && newRastersThisFrame < perFrameRasterBudget
                            && (isOffscreenRendering || newRastersThisFrame == 0
                                || CACurrentMediaTime() - rasterStart < rasterTimeBudget)
                        if hasRasterAllowance {
                            newRastersThisFrame += 1
                            cardImage = bitmapCache.renderAndCache(
                                key: key,
                                node: node,
                                cardSize: cardRect.size,
                                palette: palette,
                                hiddenDescendantCount: hiddenCount,
                                isRoot: isRoot,
                                validNodeIDs: validStudySetNodeIDs
                            )
                            hadRasterFailure = hadRasterFailure || cardImage == nil
                        } else if permitsCardRasterization {
                            needsContinuationRasterPass = true
                        }
                    }
                    if let cardImage {
                        drawTopDownCGImage(
                            cardImage, in: ctx,
                            worldRect: cardRect.insetBy(dx: -MindMapCardBitmapCache.imagePadding,
                                                      dy: -MindMapCardBitmapCache.imagePadding)
                        )
                    } else {
                        ctx.saveGState()
                        ctx.translateBy(x: cardRect.minX, y: cardRect.minY)
                        bitmapCache.drawCardVectorContent(
                            in: ctx,
                            bounds: CGRect(origin: .zero, size: cardRect.size),
                            node: node,
                            palette: palette,
                            lod: .micro,
                            hiddenDescendantCount: hiddenCount,
                            isRoot: isRoot,
                            recallMasked: recallMasked,
                            validNodeIDs: validStudySetNodeIDs
                        )
                        ctx.restoreGState()
                    }
                }

                // Aexus Reader Parent Departure Port & Collapsed Circular Count Badge (`M-01.3`)
                let visibleChildCount = snapshot.childIDsByParent[node.id]?.count ?? 0
                if (hiddenCount > 0 || visibleChildCount > 0) && !isDraggingThis {
                    ReaderNodeCardRenderer.drawParentBranchPortBadge(
                        for: node,
                        cardRect: cardRect,
                        visibleChildCount: visibleChildCount,
                        hiddenDescendantCount: hiddenCount,
                        layoutStyle: snapshot.layoutStyle,
                        in: ctx,
                        palette: palette,
                        cache: bitmapCache,
                        drawText: lod != .micro
                    )
                }

                // Selection, Focus & Inline-Edit Highlight Ring (Zero Flowchart 3-Color Handle Collision!)
                let isInlineEditingThisNode = controller?.inlineEditingNodeID == node.id
                if selectedSet.contains(node.id) || focusedID == node.id || isInlineEditingThisNode {
                    let ringRect = cardRect.insetBy(dx: isInlineEditingThisNode ? -1.4 : -0.6, dy: isInlineEditingThisNode ? -1.4 : -0.6)
                    let ringPath = CGPath(
                        roundedRect: ringRect,
                        cornerWidth: AexusTokens.cardCornerRadius + (isInlineEditingThisNode ? 1.4 : 0.6),
                        cornerHeight: AexusTokens.cardCornerRadius + (isInlineEditingThisNode ? 1.4 : 0.6),
                        transform: nil
                    )
                    let screenScale = max(0.55, zoomScale)
                    if isInlineEditingThisNode {
                        ctx.setStrokeColor(palette.accent.withOpacity(0.24).cgColor)
                        ctx.setLineWidth(5.0 / screenScale)
                        ctx.addPath(ringPath)
                        ctx.strokePath()
                        ctx.setStrokeColor(palette.accent.cgColor)
                        ctx.setLineWidth(2.0 / screenScale)
                        ctx.addPath(ringPath)
                        ctx.strokePath()
                    } else {
                        ctx.setStrokeColor(palette.accent.cgColor)
                        ctx.setLineWidth((selectedSet.contains(node.id) ? 1.35 : 1.0) / screenScale)
                        ctx.setLineDash(phase: 0, lengths: [5.5 / screenScale, 3.2 / screenScale])
                        ctx.addPath(ringPath)
                        ctx.strokePath()
                        ctx.setLineDash(phase: 0, lengths: [])
                    }
                }

                let isSingleSelected = (selectedSet.count == 1 && selectedSet.contains(node.id))
                if isSingleSelected && lod != .micro && draggingSet.isEmpty && showsSelectedNodeControls {
                    drawSelectedFooterActions(for: node, cardRect: cardRect, in: ctx, palette: palette)
                    if NSEvent.modifierFlags.contains(.option) {
                        drawSelectedQuickAddHandles(for: node, cardRect: cardRect, in: ctx, palette: palette)
                    }
                } else if hoveredNodeID == node.id && lod != .micro && draggingSet.isEmpty {
                    drawHoverPorts(for: node, cardRect: cardRect, in: ctx, palette: palette)
                }

                ctx.restoreGState()
            }
        }

        // 6.5 MindMapFrame Foreground Header Pills (rendered above cards so group titles are never occluded)
        for rf in snapshot.resolvedFrames where rf.worldRect.intersects(cullRect) {
            ReaderNodeCardRenderer.drawMindMapFrameHeaderPill(
                rf,
                in: ctx,
                palette: palette,
                cache: bitmapCache,
                isSelected: controller?.selectedFrameID == rf.id
            )
        }

        // 7. Arrival Pulse Ring (`jumpToMindMapNode` / CrossLink bidirectional jump)
        if let pID = pulseNodeID, let pRect = snapshot.nodeRects[pID] {
            let elapsed = CACurrentMediaTime() - pulseStartTime
            let progress = min(1.0, max(0.0, elapsed / 1.15))
            drawArrivalPulseRings(around: pRect, progress: CGFloat(progress), in: ctx, palette: palette)
        }

        // 8. CrossLinks (`跨节点自由贝塞尔关联线` + Start Anchor + Vector Arrowheads + Midpoint Chain/Label Pill)
        for rl in snapshot.resolvedCrossLinks where rl.boundingBox.intersects(cullRect) {
            ReaderNodeCardRenderer.drawCrossLink(
                rl,
                in: ctx,
                palette: palette,
                cache: bitmapCache,
                showLabelPill: lod != .micro,
                isSelected: controller?.selectedCrossLinkID == rl.id || controller?.inlineEditingCrossLinkID == rl.id,
                isHovered: hoveredCrossLinkID == rl.id
            )
        }

        // 9. Live Interactive Overlays (3-Zone Snap Preview, Lasso, New Link, New Frame)
        drawInteractiveOverlay(in: ctx, palette: palette)

        ctx.restoreGState()

        // Allocation failure must not create an idle retry timer. A later input,
        // thumbnail completion or content change can request another live draw.
        // Headless diagnostics retain the incomplete flag so failure cannot look warm.
        if hadRasterFailure { needsContinuationRasterPass = isOffscreenRendering }
        if needsContinuationRasterPass && !hadRasterFailure && permitsCardRasterization {
            ensureDisplayTimerRunning()
        }

        let now = CACurrentMediaTime()
        let elapsedMs = (now - frameStart) * 1000.0
        let vCount = visibleEntries.count
        if now - lastTelemetryPublishTime >= 0.15,
           (controller?.visibleNodeCount != vCount || abs((controller?.lastFrameRenderMs ?? 0) - elapsedMs) > 0.15) {
            lastTelemetryPublishTime = now
            DispatchQueue.main.async { [weak self] in
                self?.controller?.visibleNodeCount = vCount
                self?.controller?.lastFrameRenderMs = elapsedMs
            }
        }
    }

    /// Returns the highest quantized scale whose complete visible working set can
    /// coexist in the cache. nil selects the bounded-cost vector overview path.
    nonisolated static func rasterScaleFittingBudget(
        cardSizes: [CGSize],
        requestedScaleTenths: Int,
        maxByteCost: Int,
        maxCardCount: Int
    ) -> Int? {
        guard requestedScaleTenths > 0, maxByteCost > 0, maxCardCount > 0 else { return nil }
        let validSizes = cardSizes.filter {
            $0.width.isFinite && $0.width > 0 && $0.height.isFinite && $0.height > 0
        }
        guard validSizes.count <= maxCardCount else { return nil }
        let workingSetBudget = maxByteCost - maxByteCost / 4
        func fits(_ scaleTenths: Int) -> Bool {
            var remaining = workingSetBudget
            for size in validSizes {
                guard let cost = MindMapCardBitmapCache.rasterByteCost(
                    cardSize: size, rasterScaleTenths: scaleTenths
                ), cost <= remaining else { return false }
                remaining -= cost
            }
            return true
        }
        if fits(requestedScaleTenths) { return requestedScaleTenths }
        guard fits(1) else { return nil }
        var lower = 1
        var upper = requestedScaleTenths
        while lower < upper {
            let difference = upper - lower
            let middle = lower + difference / 2 + difference % 2
            if fits(middle) {
                lower = middle
            } else {
                upper = middle - 1
            }
        }
        return lower
    }

    // MARK: - Vector Drawing Helpers (Grid, Frames, Curly Braces, Connectors, CrossLinks, Overlays)

    private func drawTopDownCGImage(_ image: CGImage, in ctx: CGContext, worldRect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: worldRect.minX, y: worldRect.maxY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: worldRect.width, height: worldRect.height))
        ctx.restoreGState()
    }

    public func minimapBackdropCGImage(canvasSize: CGSize, themeKey: String) -> CGImage? {
        let wb = snapshot.worldBounds
        guard wb.width > 1, wb.height > 1, canvasSize.width > 4, canvasSize.height > 4 else { return nil }
        let palette = store?.palette ?? AexusTokens.palette(for: .lightWhite)
        let key = "\(lastLayoutStructuralHash ?? 0)_\(Int(canvasSize.width.rounded()))x\(Int(canvasSize.height.rounded()))_\(themeKey)_\(palette.isDark ? 1 : 0)_\(palette.cardBackground.hexString)"
        if let hit = cachedMinimapBackdrop, hit.key == key {
            return hit.image
        }
        let backing: CGFloat = 2.0
        let pxW = max(8, Int(ceil(canvasSize.width * backing)))
        let pxH = max(8, Int(ceil(canvasSize.height * backing)))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Flip to top-down logical point coordinates matching SwiftUI Canvas
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: backing, y: -backing)

        let pad: CGFloat = 8
        let availW = max(10, canvasSize.width - pad * 2)
        let availH = max(10, canvasSize.height - pad * 2)
        let scale = min(availW / wb.width, availH / wb.height)
        let ox = pad + (availW - wb.width * scale) * 0.5
        let oy = pad + (availH - wb.height * scale) * 0.5

        for rf in snapshot.resolvedFrames {
            let r = CGRect(
                x: ox + (rf.worldRect.minX - wb.minX) * scale,
                y: oy + (rf.worldRect.minY - wb.minY) * scale,
                width: max(2, rf.worldRect.width * scale),
                height: max(2, rf.worldRect.height * scale)
            )
            let sw = AexusTokens.swatch(rf.frame.colorIndex)
            let frameFill = (palette.isDark ? sw.base : sw.cardHeader).withOpacity(palette.isDark ? 0.22 : 0.16)
            ctx.setFillColor(frameFill.cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }

        let nodes = snapshot.visibleNodes
        let step = max(1, nodes.count / 600)
        var colorCache: [Int: CGColor] = [:]
        var idx = 0
        while idx < nodes.count {
            let n = nodes[idx]
            if let nr = snapshot.nodeRects[n.id] {
                let r = CGRect(
                    x: ox + (nr.minX - wb.minX) * scale,
                    y: oy + (nr.minY - wb.minY) * scale,
                    width: max(2.2, nr.width * scale),
                    height: max(1.6, nr.height * scale)
                )
                let cgColor: CGColor
                if let cached = colorCache[n.colorIndex] {
                    cgColor = cached
                } else {
                    let sw = AexusTokens.swatch(n.colorIndex)
                    let c = (palette.isDark ? sw.base : sw.cardHeader).cgColor
                    colorCache[n.colorIndex] = c
                    cgColor = c
                }
                ctx.setFillColor(cgColor)
                ctx.fill(r)
            }
            idx += step
        }

        guard let img = ctx.makeImage() else { return nil }
        cachedMinimapBackdrop = (key: key, image: img)
        return img
    }

    private func drawAdaptiveDotGrid(in ctx: CGContext, palette: AexusThemePalette) {
        guard zoomScale >= 0.28, bounds.width > 8, bounds.height > 8 else { return }
        let baseStep: CGFloat = zoomScale < 0.60 ? 44 : 24
        let step = max(12, round(baseStep * zoomScale))

        let alphaScale = min(1.0, Double((zoomScale - 0.25) / 0.35))
        let alphaBucket = Int(round(alphaScale * 10))
        // Cache a viewport-sized grid with one-step margins so panning reuses the bitmap.
        let sheetW = ceil(bounds.width) + step * 2
        let sheetH = ceil(bounds.height) + step * 2
        let gridKey = "\(palette.preset.rawValue)_\(palette.mindMapGridDot.hexString)_\(Int(step))_\(alphaBucket)_\(Int(sheetW))x\(Int(sheetH))"

        let gridImage: CGImage
        if let cached = cachedGridLayer, cached.key == gridKey {
            gridImage = cached.image
        } else {
            let backing: CGFloat = 2.0
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            let pxW = max(32, Int(sheetW * backing))
            let pxH = max(32, Int(sheetH * backing))
            guard let gctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: info) else {
                return
            }
            gctx.scaleBy(x: backing, y: backing)
            let dotSize = max(1.4, min(2.2, 1.5 * zoomScale))
            gctx.setFillColor(palette.mindMapGridDot.withOpacity(0.70 * alphaScale).cgColor)
            var y: CGFloat = 0
            while y < sheetH {
                var x: CGFloat = 0
                while x < sheetW {
                    gctx.fillEllipse(in: CGRect(x: x, y: y, width: dotSize, height: dotSize))
                    x += step
                }
                y += step
            }
            guard let img = gctx.makeImage() else { return }
            cachedGridLayer = (gridKey, img, step, CGSize(width: sheetW, height: sheetH))
            gridImage = img
        }

        var ox = panOffset.x.truncatingRemainder(dividingBy: step)
        var oy = panOffset.y.truncatingRemainder(dividingBy: step)
        if ox > 0 { ox -= step }
        if oy > 0 { oy -= step }
        ctx.draw(gridImage, in: CGRect(x: ox, y: oy, width: sheetW, height: sheetH))
    }

    private func activeAncestorChain() -> Set<String> {
        guard let anchor = store?.focusedNodeID else { return [] }
        var set = Set<String>()
        var cursor: String? = anchor
        var guardDepth = 0
        while let cur = cursor, guardDepth < 64 {
            set.insert(cur)
            cursor = snapshot.nodeByID[cur]?.parentID
            guardDepth += 1
        }
        return set
    }

}
