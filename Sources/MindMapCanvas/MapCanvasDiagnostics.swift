import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Read-only offscreen observations and explicit CPU sampling. No alternate renderer.
extension MapCanvas {
    public func canvasPoint(for topic:UUID) -> CGPoint? { nodes[topic].map { camera.screen(CGPoint(x:$0.frame.midX,y:$0.frame.midY)) } }

    /// Actual view-local node geometry, using the same camera as rendering and hit-testing.
    public func snapshotTopicFrames() -> [UUID: CGRect] {
        nodes.mapValues { camera.screen($0.frame) }
    }

    /// Actual cached annotation rectangles in canvas-local logical points.
    /// Callouts are bubble bodies; group entries are their text rectangles.
    /// This observes the render scene without recomputing placement or layout.
    public func snapshotAnnotationFrames() -> [String: [UUID: CGRect]] {
        [
            "callouts": callouts.mapValues { camera.screen($0.body) },
            "boundaryLabels": boundaryLabels.mapValues { camera.screen($0.rect) },
            "summaryLabels": summaryLabels.mapValues { camera.screen($0.rect) }
        ]
    }

    /// Image geometry uses the same native media row as painting and handle
    /// hit-testing. An active resize exposes its temporary preview rectangle.
    public func snapshotImageFrames() -> [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        for (id, node) in nodes {
            if let rect = imageRect(for: node) { frames[id] = camera.screen(rect) }
        }
        return frames
    }

    /// CPU raster timing of the real canvas paint path, separate from window
    /// capture and compositor/display cadence. Invoked only by explicit snapshot
    /// diagnostics; bitmap allocation, layout, warm-up and subviews are excluded.
    /// currentFrameOnly performs no warm-up or pan and never changes motion time,
    /// allowing the first actual draw to be paired with a sampled animation update.
    public func snapshotRenderBenchmark(frames: Int, scale: Int, currentFrameOnly: Bool = false) -> [String: Double] {
        let viewport = bounds
        guard let store, frames > 0, (1...3).contains(scale), !nodes.isEmpty,
              viewport.minX.isFinite, viewport.minY.isFinite,
              viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else {
            return ["framesPerScenario": 0, "failureCode": 1]
        }
        let count = min(240, frames), warmups = currentFrameOnly ? 0 : 3
        let backing = CGFloat(scale)
        let pixelWidthValue = ceil(viewport.width * backing)
        let pixelHeightValue = ceil(viewport.height * backing)
        guard pixelWidthValue > 0, pixelHeightValue > 0,
              pixelWidthValue <= 16_384, pixelHeightValue <= 16_384,
              pixelWidthValue * pixelHeightValue <= 60_000_000 else {
            return ["framesPerScenario": 0, "failureCode": 2]
        }
        let pixelWidth = Int(pixelWidthValue), pixelHeight = Int(pixelHeightValue)
        let sessionTarget = currentFrameOnly && snapshotMotionTime != nil
        let target: SnapshotRenderTarget
        let targetReused: Bool
        if sessionTarget, let cached = snapshotRenderTarget, cached.viewport == viewport, cached.scale == scale {
            target = cached
            targetReused = true
        } else {
            if sessionTarget { snapshotRenderTarget = nil }
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bitmapFormat: [], bytesPerRow: 0, bitsPerPixel: 32),
                let pixels = bitmap.bitmapData,
                let context = CGContext(
                    data: UnsafeMutableRawPointer(pixels), width: pixelWidth, height: pixelHeight,
                    bitsPerComponent: 8, bytesPerRow: bitmap.bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return ["framesPerScenario": 0, "failureCode": 3]
            }
            bitmap.size = viewport.size
            if sessionTarget {
                snapshotRenderTargetGeneration &+= 1
                snapshotRenderTargetAllocationsInSession += 1
            }
            target = SnapshotRenderTarget(viewport: viewport, scale: scale, bitmap: bitmap, context: context,
                graphics: NSGraphicsContext(cgContext: context, flipped: true),
                generation: sessionTarget ? snapshotRenderTargetGeneration : 0)
            targetReused = false
            if sessionTarget { snapshotRenderTarget = target }
        }
        // Reuse storage, never rendered pixels: every sample executes the same
        // complete production draw/flush and its opaque paper fill below.
        let bitmap = target.bitmap, context = target.context, graphics = target.graphics
        let previousGraphics = NSGraphicsContext.current
        let previousDrawProfiling = profilesSnapshotDraw
        profilesSnapshotDraw = currentFrameOnly
        let originalCamera = camera
        context.saveGState()
        defer {
            camera = originalCamera
            profilesSnapshotDraw = previousDrawProfiling
            NSGraphicsContext.current = previousGraphics
            context.restoreGState()
            withExtendedLifetime(bitmap) {}
        }
        // Build the top-down backing transform explicitly. NSGraphicsContext's
        // flipped flag also keeps AppKit text and images correctly oriented.
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: backing, y: -backing)
        context.translateBy(x: -viewport.minX, y: -viewport.minY)
        context.clip(to: viewport)
        NSGraphicsContext.current = graphics

        let worldViewport = originalCamera.world(viewport)
        let paintViewport = worldViewport.insetBy(dx: -32, dy: -32)
        let selection = store.selection
        let candidates = renderCandidates(in: paintViewport, selection: selection)
        let edgeCandidates: Set<Int> = originalCamera.scale < 0.12 ? [] : edgeIndex.query(paintViewport)
        // currentFrameOnly reports the real draw count below. Other modes keep
        // their legacy diagnostic without resolving or caching any render state.
        let drawnEdges = currentFrameOnly ? 0 : edgeCandidates.reduce(0) { count, index in
            let edge = edges[index]
            if edge.currentBoundsPending, let geometry = edge.geometry {
                let currentBounds = geometry.bounds.insetBy(dx: -64, dy: -64)
                let visible = currentBounds.intersects(paintViewport) &&
                    (edge.strokeBounds.isEmpty || edge.strokeBounds.contains { $0.intersects(paintViewport) })
                return count + (visible ? 1 : 0)
            }
            return count + (edge.isVisible(in: paintViewport) ? 1 : 0)
        }
        let refinedEdges = edges.reduce(0) { $0 + ($1.strokeBounds.isEmpty ? 0 : 1) }
        let cullRectangles = edges.reduce(0) { $0 + $1.strokeBounds.count }
        let visibleNodes = nodeIndex.query(worldViewport).reduce(0) { count, id in
            count + (nodes[id]?.frame.intersects(worldViewport) == true ? 1 : 0)
        }
        var detailedNodes = candidates.count
        if originalCamera.scale < 0.14, let rootID, nodes[rootID] != nil,
           !selection.contains(rootID), rootID != hoverID, !searchMatches.contains(rootID) {
            detailedNodes += 1
        }

        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000 +
                Double(duration.components.attoseconds) / 1e15
        }
        func paintFrame() {
            context.saveGState()
            defer { context.restoreGState() }
            autoreleasepool {
                if currentFrameOnly { snapshotDrawPhaseMilliseconds.removeAll(keepingCapacity: true) }
                draw(viewport)
                let flushStarted = currentFrameOnly ? CACurrentMediaTime() : 0
                context.flush()
                if currentFrameOnly {
                    snapshotDrawPhaseMilliseconds["flush"] = (CACurrentMediaTime() - flushStarted) * 1_000
                }
            }
        }
        func pan(_ index: Int) {
            let phase = CGFloat((index % 32) + 1) * (2 * CGFloat.pi / 32)
            camera = originalCamera
            camera.translation.x += sin(phase) * 12
            camera.translation.y += sin(phase * 2) * 8
        }
        let outlineCopiesBefore = outlineMaterializationCount
        let edgePathsBefore = edgeMaterializationCount
        let cacheBuildsBefore = overviewCacheBuildCount
        let cacheDrawsBefore = overviewCacheDrawCount
        let vectorDrawsBefore = overviewVectorDrawCount
        var firstWarmupMilliseconds: Double = 0
        var stationary: [Double] = [], panning: [Double] = []
        stationary.reserveCapacity(count)
        panning.reserveCapacity(count)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            camera = originalCamera
            for index in 0..<warmups {
                let started = ContinuousClock.now
                paintFrame()
                if index == 0 { firstWarmupMilliseconds = milliseconds(started.duration(to: .now)) }
            }
            for _ in 0..<count {
                let started = ContinuousClock.now
                paintFrame()
                stationary.append(milliseconds(started.duration(to: .now)))
            }
            if !currentFrameOnly {
                for index in 0..<warmups { pan(index); paintFrame() }
                for index in 0..<count {
                    pan(index)
                    let started = ContinuousClock.now
                    paintFrame()
                    panning.append(milliseconds(started.duration(to: .now)))
                }
            }
        }
        var result: [String: Double] = [
            "failureCode": 0,
            "framesPerScenario": Double(count),
            "totalMeasuredFrames": Double(count * (currentFrameOnly ? 1 : 2)),
            "currentFrameOnly": currentFrameOnly ? 1 : 0,
            "renderTargetReused": targetReused ? 1 : 0,
            "renderTargetGeneration": Double(target.generation),
            "renderTargetAllocationsInSession": sessionTarget ? Double(snapshotRenderTargetAllocationsInSession) : 0,
            "outlineMaterializationsDuringBenchmark": Double(outlineMaterializationCount &- outlineCopiesBefore),
            "edgeMaterializationsDuringBenchmark": Double(edgeMaterializationCount &- edgePathsBefore),
            "warmupFramesPerScenario": Double(warmups),
            "backingScale": Double(scale),
            "viewportWidthPoints": Double(viewport.width),
            "viewportHeightPoints": Double(viewport.height),
            "pixelWidth": Double(pixelWidth),
            "pixelHeight": Double(pixelHeight),
            "framebufferBytes": Double(bitmap.bytesPerRow) * Double(pixelHeight),
            "firstWarmupFrameMilliseconds": firstWarmupMilliseconds,
            "overviewCacheActive": overviewCacheUsedLastFrame ? 1 : 0,
            "overviewRectanglePrimitiveActive": overviewRectanglePrimitiveUsedLastFrame ? 1 : 0,
            "overviewRectangleCount": Double(overviewNodeRects.count),
            "overviewRectangleArraySorted": overviewNodeRectsSorted ? 1 : 0,
            "overviewCacheBytes": Double(overviewRaster?.bytes ?? 0),
            "overviewCachePixelWidth": Double(overviewRaster?.image.width ?? 0),
            "overviewCachePixelHeight": Double(overviewRaster?.image.height ?? 0),
            "overviewCacheBackingScale": overviewCacheUsedLastFrame
                ? Double((overviewAttempt?.density ?? 0) / originalCamera.scale) : 0,
            "overviewCacheFirstBuildMilliseconds": overviewRaster?.firstBuildMilliseconds ?? 0,
            "overviewCacheBuildsDuringBenchmark": Double(overviewCacheBuildCount &- cacheBuildsBefore),
            "overviewCacheDrawsDuringBenchmark": Double(overviewCacheDrawCount &- cacheDrawsBefore),
            "overviewVectorDrawsDuringBenchmark": Double(overviewVectorDrawCount &- vectorDrawsBefore),
            "zoom": Double(originalCamera.scale),
            "totalTopicCount": Double(store.sheet.allTopics.count),
            "layoutNodeCount": Double(nodes.count),
            "totalEdgeCount": Double(edges.count),
            "coarseEdgeCandidateCount": Double(edgeCandidates.count),
            "drawnEdgeCount": currentFrameOnly ? Double(activeEdgeDrawCount) : Double(drawnEdges),
            "refinedEdgeCount": Double(refinedEdges),
            "edgeCullRectangleCount": Double(cullRectangles),
            "visibleNodeCount": Double(visibleNodes),
            "renderCandidateCount": Double(candidates.count),
            "detailedNodeDrawCount": Double(detailedNodes),
            "batchedNodeCount": originalCamera.scale < 0.14 ? Double(nodes.count) : 0,
            "panAmplitudeXPoints": currentFrameOnly ? 0 : 12, "panAmplitudeYPoints": currentFrameOnly ? 0 : 8,
            "activeEditor": editor == nil ? 0 : 1,
            "includesLayout": 0, "includesSubviewDrawing": 0, "includesCompositor": 0
        ]
        func statistics(_ samples: [Double], prefix: String) {
            let sorted = samples.sorted()
            guard let first = sorted.first, let last = sorted.last else { return }
            result[prefix + "P50Milliseconds"] = sorted[(sorted.count - 1) / 2]
            result[prefix + "P95Milliseconds"] = sorted[Int(Double(sorted.count - 1) * 0.95)]
            result[prefix + "MinMilliseconds"] = first
            result[prefix + "MaxMilliseconds"] = last
        }
        statistics(stationary, prefix: "stationary")
        statistics(panning, prefix: "panning")
        if currentFrameOnly {
            for name in ["overviewCells", "overviewEdges", "overviewStructure", "batchedNodes", "minimap", "remaining", "total", "flush"] {
                result["drawPhase" + name.prefix(1).uppercased() + String(name.dropFirst()) + "Milliseconds"] = snapshotDrawPhaseMilliseconds[name] ?? 0
            }
        }
        return result
    }
    /// Explicit hidden-window diagnostics use the same production interpolators
    /// with a manual clock. No display link, run loop, document edit or window
    /// activation is started. Normal hidden snapshots remain immediate.
    @discardableResult public func setSnapshotMotionSampling(_ enabled: Bool) -> Bool {
        if enabled {
            guard let window, !window.isVisible, ownsCamera,
                  bounds.width > 1, bounds.height > 1, !isHiddenOrHasHiddenAncestor,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
            if snapshotMotionTime != nil { return true }
            refresh()
            settleAnimations()
            snapshotMotionTime = 0
            snapshotRenderTarget = nil
            snapshotRenderTargetAllocationsInSession = 0
            cameraSampleTime = 0
            sceneSampleTime = 0
            transientSampleTime = 0
            lastZoomPublication = 0
        } else {
            snapshotRenderTarget = nil
            snapshotRenderTargetAllocationsInSession = 0
            guard snapshotMotionTime != nil else { return true }
            settleAnimations()
            snapshotMotionTime = nil
            cameraSampleTime = 0
            sceneSampleTime = 0
            transientSampleTime = 0
            lastZoomPublication = 0
        }
        return true
    }

    /// Absolute elapsed seconds since enabling diagnostics, never a frame count.
    /// Consume pending model changes at the OLD clock before advancing, so the
    /// first requested midpoint cannot accidentally become the animation start.
    @discardableResult public func sampleSnapshotMotion(at elapsed: CFTimeInterval) -> Bool {
        guard let current = snapshotMotionTime, elapsed.isFinite, elapsed >= current,
              let window, !window.isVisible else { return false }
        refresh()
        snapshotMotionTime = elapsed
        advanceAnimations(at: elapsed)
        return true
    }

    /// Observable diagnostics for Manager's time-based checks. This does not
    /// start an animation or claim any physical display refresh measurement.
    /// Actual presented structure, in canvas-local logical coordinates. No
    /// alternate renderer or terminal geometry is used by motion validation.
    public func snapshotMotionDecorations() -> [[String: Any]] {
        func record(_ decoration: CanvasDecoration, phase: String, opacity: CGFloat) -> [String: Any] {
            let geometry = decoration.geometry
            var result: [String: Any] = [
                "owner": geometry.owner.uuidString, "kind": geometry.kind.rawValue,
                "phase": phase, "opacity": Double(opacity),
                "points": geometry.points.map { point -> [Double] in
                    let local = camera.screen(point)
                    return [Double(local.x), Double(local.y)]
                }
            ]
            if let rect = geometry.rect {
                let local = camera.screen(rect)
                result["rect"] = [Double(local.minX), Double(local.minY), Double(local.width), Double(local.height)]
            }
            return result
        }
        return decorations.map { record($0, phase: "active", opacity: enteringDecorationOpacity[$0.identity] ?? 1) } +
            retiringDecorations.map { record($0, phase: "retiring", opacity: retiringDecorationAlphas[$0.identity] ?? 0) }
    }

    public func snapshotMotionState() -> [String: Double] {
        let activeEdges = Set(edges.map(\.identity))
        let exitingEdges = Set(retiringEdges.map(\.identity))
        let finiteExits = retiringEdges.allSatisfy {
            !$0.bounds.isNull && !$0.bounds.isInfinite &&
                $0.bounds.minX.isFinite && $0.bounds.minY.isFinite &&
                $0.bounds.width.isFinite && $0.bounds.height.isFinite
        }
        return [
            "cameraAnimating": cameraMotion == nil ? 0 : 1,
            "layoutAnimating": sceneMotion == nil ? 0 : 1,
            "displayLinkRunning": animationLink == nil ? 0 : 1,
            "presentationScale": Double(camera.scale),
            "targetScale": Double(cameraMotion?.target.scale ?? camera.scale),
            "cameraDuration": cameraMotion?.duration ?? 0,
            "layoutDuration": sceneMotion?.duration ?? 0,
            "ownsCamera": ownsCamera ? 1 : 0,
            "windowVisible": window?.isVisible == true ? 1 : 0,
            "hudOpacity": Double(zoomHUDOpacity),
            "manualSampling": snapshotMotionTime == nil ? 0 : 1,
            "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0,
            "sampleTime": snapshotMotionTime ?? motionTime,
            "cameraTranslationX": Double(camera.translation.x),
            "cameraTranslationY": Double(camera.translation.y),
            "retiringNodeCount": Double(retiringNodes.count),
            "retiringNodeMinimumOpacity": Double(retiringAlphas.values.min() ?? 0),
            "retiringEdgeCount": Double(retiringEdges.count),
            "retiringEdgeMinimumOpacity": Double(retiringEdgeAlphas.values.min() ?? 0),
            "retiringEdgeMaximumOpacity": Double(retiringEdgeAlphas.values.max() ?? 0),
            "retiringEdgeBoundsFinite": finiteExits ? 1 : 0,
            "activeRetiringEdgeOverlap": Double(activeEdges.intersection(exitingEdges).count),
            "enteringNodeCount": Double(enteringOpacity.count),
            "enteringNodeMinimumOpacity": Double(enteringOpacity.values.min() ?? 1),
            "enteringEdgeCount": Double(enteringEdgeOpacity.count),
            "enteringEdgeMinimumOpacity": Double(enteringEdgeOpacity.values.min() ?? 1),
            "filterAnimating": filterMotion == nil ? 0 : 1,
            "filterMinimumOpacity": Double(filteredOpacity.values.min() ?? 1),
            "dragCueAnimating": dragCueMotion != nil || dragLiftBegan != nil ? 1 : 0,
            "dragCueOpacity": Double(presentedDragCue?.opacity ?? 0),
            "dragGhostOpacity": didDrag && dragID != nil ? Double(0.45 + 0.47 * dragLiftFraction) : 0,
            "dragInsertionFraction": Double(presentedDragCue?.insertion ?? 0),
            "collapsedBadgeCount": Double(nodes.values.filter { $0.topic.collapsed && !$0.topic.children.isEmpty }.count),
            "commandAnchorX": Double(commandZoomAnchor.x),
            "commandAnchorY": Double(commandZoomAnchor.y),
            "minimapX": Double(minimapRect.minX),
            "minimapY": Double(minimapRect.minY),
            "minimapWidth": Double(minimapRect.width),
            "minimapHeight": Double(minimapRect.height),
            "editorAnimating": editorFrameMotion == nil ? 0 : 1,
            "editorFrameX": Double(editor?.frame.minX ?? 0),
            "editorFrameY": Double(editor?.frame.minY ?? 0),
            "editorFrameWidth": Double(editor?.frame.width ?? 0),
            "editorFrameHeight": Double(editor?.frame.height ?? 0),
            "editorTargetWidth": Double(editorFrameMotion?.target.width ?? editor?.frame.width ?? 0),
            "editorTargetHeight": Double(editorFrameMotion?.target.height ?? editor?.frame.height ?? 0),
            "editorHasMarkedText": editor?.hasMarkedText() == true ? 1 : 0,
            "editorSelectionLocation": Double(editor?.selectedRange().location ?? 0),
            "editorSelectionLength": Double(editor?.selectedRange().length ?? 0),
            "editorTextUTF16Count": Double(editor?.string.utf16.count ?? 0),
            "reflowTranslatedNodeCount": reflowPhaseMilliseconds["translatedNodes"] ?? 0,
            "reflowReusedNodeCount": reflowPhaseMilliseconds["reusedNodes"] ?? 0,
            "reflowRebuiltNodeCount": reflowPhaseMilliseconds["rebuiltNodes"] ?? 0,
            "reflowSceneResetMilliseconds": reflowPhaseMilliseconds["sceneReset"] ?? 0,
            "reflowNodeGeometryMilliseconds": reflowPhaseMilliseconds["nodeGeometry"] ?? 0,
            "reflowOverviewSortMilliseconds": reflowPhaseMilliseconds["overviewSort"] ?? 0,
            "reflowAccessoriesMilliseconds": reflowPhaseMilliseconds["accessories"] ?? 0,
            "reflowNodeIndexesMilliseconds": reflowPhaseMilliseconds["nodeIndexes"] ?? 0,
            "reflowRelationshipsMilliseconds": reflowPhaseMilliseconds["relationships"] ?? 0,
            "reflowStructureGeometryMilliseconds": reflowPhaseMilliseconds["structureGeometry"] ?? 0,
            "reflowEdgePathsMilliseconds": reflowPhaseMilliseconds["edgePaths"] ?? 0,
            "reflowEdgeDescriptorsMilliseconds": reflowPhaseMilliseconds["edgeDescriptors"] ?? 0,
            "reflowEdgeOverviewGeometryMilliseconds": reflowPhaseMilliseconds["edgeOverviewGeometry"] ?? 0,
            "reflowEdgeIndexMilliseconds": reflowPhaseMilliseconds["edgeIndex"] ?? 0,
            "reflowDecorationPathsMilliseconds": reflowPhaseMilliseconds["decorationPaths"] ?? 0,
            "reflowDecorationIndexMilliseconds": reflowPhaseMilliseconds["decorationIndex"] ?? 0,
            "reflowAnnotationBoundsMilliseconds": reflowPhaseMilliseconds["annotationBounds"] ?? 0,
            "reflowLayoutTweenMilliseconds": reflowPhaseMilliseconds["layoutTween"] ?? 0,
            "reflowStructureTweenMilliseconds": reflowPhaseMilliseconds["structureTween"] ?? 0,
            "enteringDecorationCount": Double(enteringDecorationOpacity.count),
            "enteringDecorationMinimumOpacity": Double(enteringDecorationOpacity.values.min() ?? 1),
            "retiringDecorationCount": Double(retiringDecorations.count),
            "retiringDecorationMinimumOpacity": Double(retiringDecorationAlphas.values.min() ?? 0),
            "retiringDecorationMaximumOpacity": Double(retiringDecorationAlphas.values.max() ?? 0),
            "retiringDecorationBoundsFinite": retiringDecorations.allSatisfy { !$0.bounds.isNull && !$0.bounds.isInfinite && $0.bounds.minX.isFinite && $0.bounds.maxX.isFinite && $0.bounds.minY.isFinite && $0.bounds.maxY.isFinite } ? 1 : 0,
            "activeRetiringDecorationOverlap": Double(Set(decorations.map(\.identity)).intersection(retiringDecorations.map(\.identity)).count),
            "reflowRetirementMilliseconds": reflowPhaseMilliseconds["retirement"] ?? 0,
            "reflowTotalMilliseconds": reflowPhaseMilliseconds["total"] ?? 0,
            "reflowTerminalSample": reflowPhaseMilliseconds["terminalSample"] ?? 0,
            "reflowTerminalCleanupMilliseconds": reflowPhaseMilliseconds["terminalCleanup"] ?? 0,
            "reflowTerminalNodeRestoreMilliseconds": reflowPhaseMilliseconds["terminalNodeRestore"] ?? 0,
            "reflowTerminalEdgeRestoreMilliseconds": reflowPhaseMilliseconds["terminalEdgeRestore"] ?? 0,
            "reflowTerminalCacheRestoreMilliseconds": reflowPhaseMilliseconds["terminalCacheRestore"] ?? 0,
            "reflowTerminalTotalMilliseconds": reflowPhaseMilliseconds["terminalTotal"] ?? 0
        ]
    }
    /// Observes native dirty-rectangle requests, not compositor/frame timings.
    public func snapshotHoverInvalidationState() -> [String: Double] {
        ["sequence": Double(hoverInvalidationSequence),
         "fullView": hoverInvalidationFullView ? 1 : 0,
         "rectCount": Double(hoverInvalidationRectCount),
         "totalArea": Double(hoverInvalidationArea),
         "canvasArea": Double(max(0, bounds.width) * max(0, bounds.height))]
    }
}
