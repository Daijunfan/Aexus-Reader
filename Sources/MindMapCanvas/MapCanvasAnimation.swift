import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// One presentation clock for layout, camera, filtering and pointer feedback.
extension MapCanvas {
    // MARK: Layout presentation

    private func mixedPoint(_ start: CGPoint, _ end: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: start.x * (1 - t) + end.x * t, y: start.y * (1 - t) + end.y * t)
    }

    private func mixedRects(_ start: [UUID: CGRect], _ end: [UUID: CGRect], _ t: CGFloat) -> [UUID: CGRect] {
        var result: [UUID: CGRect] = [:]
        result.reserveCapacity(end.count)
        for (id, target) in end {
            guard let source = start[id], !source.isNull, !source.isInfinite else {
                result[id] = target
                continue
            }
            result[id] = CGRect(
                x: source.minX * (1 - t) + target.minX * t,
                y: source.minY * (1 - t) + target.minY * t,
                width: source.width * (1 - t) + target.width * t,
                height: source.height * (1 - t) + target.height * t
            )
        }
        return result
    }

    private func clampPointOutsideFrame(_ point: CGPoint, frame: CGRect?) -> CGPoint {
        guard let frame, !frame.isNull, !frame.isEmpty else { return point }
        let inner = frame.insetBy(dx: 2, dy: 2)
        guard !inner.isEmpty, inner.contains(point) else { return point }
        let dLeft = abs(point.x - frame.minX)
        let dRight = abs(frame.maxX - point.x)
        let dTop = abs(point.y - frame.minY)
        let dBottom = abs(frame.maxY - point.y)
        let m = min(dLeft, dRight, dTop, dBottom)
        if m == dLeft { return CGPoint(x: frame.minX, y: point.y) }
        if m == dRight { return CGPoint(x: frame.maxX, y: point.y) }
        if m == dTop { return CGPoint(x: point.x, y: frame.minY) }
        return CGPoint(x: point.x, y: frame.maxY)
    }

    private func presentedSummaryLabelRects(for motion: SceneMotion,
                                            presentedBounds: [UUID: CGRect],
                                            rootMidX: CGFloat,
                                            t: CGFloat) -> [UUID: CGRect] {
        var result = mixedRects(motion.startAnnotations.summaryLabels, motion.targetAnnotations.summaryLabels, t)
        for (id, rect) in result {
            guard let presentedGroup = presentedBounds[id], !presentedGroup.isNull,
                  let targetGroup = motion.targetSummaryBounds[id], !targetGroup.isNull,
                  let targetLabel = motion.targetAnnotations.summaryLabels[id] else { continue }
            let presentedLeft = presentedGroup.midX < rootMidX
            let presentedSign: CGFloat = presentedLeft ? -1 : 1
            let presentedTipX = (presentedLeft ? presentedGroup.minX : presentedGroup.maxX) + 39 * presentedSign
            let presentedTipY = presentedGroup.midY
            let targetLeft = targetGroup.midX < rootMidX
            let targetSign: CGFloat = targetLeft ? -1 : 1
            let targetTipX = (targetLeft ? targetGroup.minX : targetGroup.maxX) + 39 * targetSign
            let targetTipY = targetGroup.midY
            let targetDX = targetLabel.minX - targetTipX
            let targetDY = targetLabel.midY - targetTipY
            if let startGroup = motion.startSummaryBounds[id], !startGroup.isNull,
               let startLabel = motion.startAnnotations.summaryLabels[id],
               (startGroup.midX < rootMidX) == presentedLeft,
               targetLeft == presentedLeft {
                let startTipX = (presentedLeft ? startGroup.minX : startGroup.maxX) + 39 * presentedSign
                let startTipY = startGroup.midY
                let startDX = startLabel.minX - startTipX
                let startDY = startLabel.midY - startTipY
                let dx = startDX * (1 - t) + targetDX * t
                let dy = startDY * (1 - t) + targetDY * t
                result[id] = CGRect(x: presentedTipX + dx, y: presentedTipY + dy - rect.height * 0.5,
                                    width: rect.width, height: rect.height)
            } else {
                result[id] = CGRect(x: presentedTipX + targetDX, y: presentedTipY + targetDY - rect.height * 0.5,
                                    width: rect.width, height: rect.height)
            }
        }
        return result
    }

    private func presentedBoundaryLabelRects(for motion: SceneMotion,
                                             presentedBounds: [UUID: CGRect],
                                             t: CGFloat) -> [UUID: CGRect] {
        var result = mixedRects(motion.startAnnotations.boundaryLabels, motion.targetAnnotations.boundaryLabels, t)
        for (id, rect) in result {
            guard let presentedRaw = presentedBounds[id], !presentedRaw.isNull,
                  let targetRaw = motion.targetBoundaryBounds[id], !targetRaw.isNull,
                  let targetLabel = motion.targetAnnotations.boundaryLabels[id] else { continue }
            let presentedBox = AnnotationLayout.boundaryBox(for: presentedRaw)
            let targetBox = AnnotationLayout.boundaryBox(for: targetRaw)
            let targetDX = targetLabel.minX - targetBox.minX
            let targetDY = targetLabel.minY - targetBox.minY
            if let startRaw = motion.startBoundaryBounds[id], !startRaw.isNull,
               let startLabel = motion.startAnnotations.boundaryLabels[id] {
                let startBox = AnnotationLayout.boundaryBox(for: startRaw)
                let startDX = startLabel.minX - startBox.minX
                let startDY = startLabel.minY - startBox.minY
                let dx = startDX * (1 - t) + targetDX * t
                let dy = startDY * (1 - t) + targetDY * t
                result[id] = CGRect(x: presentedBox.minX + dx, y: presentedBox.minY + dy,
                                    width: rect.width, height: rect.height)
            } else {
                result[id] = CGRect(x: presentedBox.minX + targetDX, y: presentedBox.minY + targetDY,
                                    width: rect.width, height: rect.height)
            }
        }
        return result
    }

    func sampleReflow(at timestamp: CFTimeInterval) {
        guard let motion = sceneMotion else { return }
        let sampleTime = max(timestamp, sceneSampleTime)
        sceneSampleTime = sampleTime
        guard sampleTime < motion.began + motion.duration else {
            settleReflow()
            return
        }
        let progress = min(1, max(0, (sampleTime - motion.began) / motion.duration))
        let t = CanvasMotionCurve.reflow(progress)
        let profilesMotion = snapshotMotionTime != nil
        let updateStarted = profilesMotion ? CACurrentMediaTime() : 0
        if profilesMotion { reflowPhaseMilliseconds.removeAll(keepingCapacity: true) }
        let layout = motion.tween.value(at: t)
        if profilesMotion { reflowPhaseMilliseconds["layoutTween"] = (CACurrentMediaTime() - updateStarted) * 1_000 }
        let presentedBoundaryBounds = mixedRects(motion.startBoundaryBounds, motion.targetBoundaryBounds, t)
        let presentedSummaryBounds = mixedRects(motion.startSummaryBounds, motion.targetSummaryBounds, t)
        let rootMidX = layout.frames[motion.sheet.root.id]?.midX ?? 0
        let annotations = AnnotationPlacements(
            callouts: mixedRects(motion.startAnnotations.callouts, motion.targetAnnotations.callouts, t),
            boundaryLabels: presentedBoundaryLabelRects(for: motion, presentedBounds: presentedBoundaryBounds, t: t),
            summaryLabels: presentedSummaryLabelRects(for: motion, presentedBounds: presentedSummaryBounds, rootMidX: rootMidX, t: t)
        )
        var relations: [UUID: CanvasCurve] = [:]
        for relation in motion.sheet.relationships {
            guard let target = motion.targetRelations[relation.id] else { continue }
            let sourceFrame = layout.frames[relation.source]
            let targetFrame = layout.frames[relation.target]
            if let start = motion.startRelations[relation.id] {
                let a = clampPointOutsideFrame(mixedPoint(start.a, target.a, t), frame: sourceFrame)
                let b = clampPointOutsideFrame(mixedPoint(start.b, target.b, t), frame: targetFrame)
                relations[relation.id] = CanvasCurve(
                    a: a,
                    b: b,
                    c1: mixedPoint(start.c1, target.c1, t),
                    c2: mixedPoint(start.c2, target.c2, t)
                )
            } else if let sf = sourceFrame, let tf = targetFrame {
                // Newly appearing relationship (endpoint just expanded): anchor to presented frames.
                let base = CanvasCurve(from: sf, to: tf, horizontal: nil)
                relations[relation.id] = CanvasCurve(
                    a: mixedPoint(base.a, target.a, t),
                    b: mixedPoint(base.b, target.b, t),
                    c1: mixedPoint(base.c1, target.c1, t),
                    c2: mixedPoint(base.c2, target.c2, t)
                )
            } else {
                relations[relation.id] = target
            }
        }
        collapseBadgeFractions = motion.startBadgeFractions.mapValues { $0 }
        for (id, start) in motion.startBadgeFractions {
            collapseBadgeFractions[id] = start * (1 - t) + (motion.targetBadgeFractions[id] ?? start) * t
        }
        collapseBadgePulse = motion.startBadgeFractions.isEmpty ? 0 : CGFloat(sin(progress * .pi))
        let structureStarted = profilesMotion ? CACurrentMediaTime() : 0
        let structure = motion.structureTween.value(at: t)
        if profilesMotion { reflowPhaseMilliseconds["structureTween"] = (CACurrentMediaTime() - structureStarted) * 1_000 }
        applyScene(motion.sheet, layout: layout, placements: annotations, moving: true, relations: relations,
                   structure: structure, boundaryBoundsOverride: presentedBoundaryBounds,
                   summaryBoundsOverride: presentedSummaryBounds)
        let retirementStarted = profilesMotion ? CACurrentMediaTime() : 0
        // A stable envelope prevents the minimap and fit target from breathing
        // as individual nodes pass through their intermediate positions.
        worldBounds = motion.fixedBounds
        enteringOpacity = motion.startNodeOpacity.mapValues { $0 * (1 - t) + t }
        enteringEdgeOpacity = motion.startEdgeOpacity.mapValues { $0 * (1 - t) + t }
        enteringDecorationOpacity = motion.startDecorationOpacity.mapValues { $0 * (1 - t) + t }
        retiringAlphas = Dictionary(motion.retiring.map { ($0.node.topic.id, $0.opacity * (1 - t)) },
                                   uniquingKeysWith: { _, last in last })
        for item in motion.retiringEdges {
            let source = item.edge
            let path = CanvasMotionGeometry.retreat(presentedEdgePath(source),
                fromParent: item.fromParent, fromChild: item.fromChild,
                toParent: item.toParent, toChild: item.toChild, progress: t)
            let padding = max(12, min(32, CGFloat(source.style.lineWidth) * 2))
            item.presented.path = path
            item.presented.bounds = path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
            item.presented.parentAnchor = mixedPoint(item.fromParent, item.toParent, t)
            item.presented.childAnchor = mixedPoint(item.fromChild, item.toChild, t)
        }
        retiringEdgeAlphas = Dictionary(motion.retiringEdges.map { ($0.edge.identity, $0.opacity * (1 - t)) },
                                       uniquingKeysWith: { _, last in last })
        for item in motion.retiring {
            let source = item.node
            let center = mixedPoint(CGPoint(x: source.frame.midX, y: source.frame.midY), item.destination, t)
            let frame = CGRect(x: center.x - source.frame.width / 2, y: center.y - source.frame.height / 2,
                               width: source.frame.width, height: source.frame.height)
            let offset = CGPoint(x: source.outlineOffset.x + frame.minX - source.frame.minX,
                                 y: source.outlineOffset.y + frame.minY - source.frame.minY)
            let finite = offset.x.isFinite && offset.y.isFinite
            let outline = finite ? source.outline : nodePath(frame, shape: source.topic.style.shape)
            item.presented.frame = frame
            item.presented.outline = outline
            item.presented.outlineOffset = finite ? offset : .zero
        }
        retiringDecorations = motion.retiringDecorations.compactMap { item in
            let source = item.decoration
            let geometry = source.geometry
            let ownerDestination = nodes[geometry.owner].map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? item.destination
            let rect = geometry.rect.map { rect in
                CGRect(x: rect.minX * (1 - t) + ownerDestination.x * t,
                       y: rect.minY * (1 - t) + ownerDestination.y * t,
                       width: rect.width * (1 - t), height: rect.height * (1 - t))
            }
            let presented = StructureDecoration(owner: geometry.owner, kind: geometry.kind,
                points: geometry.points.map { mixedPoint($0, ownerDestination, t) }, rect: rect, title: geometry.title)
            return canvasDecoration(presented, identity: source.identity, color: source.color, label: source.label)
        }
        retiringDecorationAlphas = Dictionary(motion.retiringDecorations.map {
            ($0.decoration.identity, $0.opacity * (1 - t) * (1 - t))
        }, uniquingKeysWith: { _, last in last })
        if profilesMotion {
            reflowPhaseMilliseconds["retirement"] = (CACurrentMediaTime() - retirementStarted) * 1_000
            reflowPhaseMilliseconds["total"] = (CACurrentMediaTime() - updateStarted) * 1_000
        }
    }

    func settleReflow() {
        guard let motion = sceneMotion else { return }
        let profilesMotion = snapshotMotionTime != nil
        let began = profilesMotion ? CACurrentMediaTime() : 0
        var phaseStarted = began
        if profilesMotion { reflowPhaseMilliseconds.removeAll(keepingCapacity: true) }
        func recordTerminal(_ name: String) {
            guard profilesMotion else { return }
            let now = CACurrentMediaTime()
            reflowPhaseMilliseconds[name] = (now - phaseStarted) * 1_000
            phaseStarted = now
        }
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
        recordTerminal("terminalCleanup")

        // Membership and authored metadata stay fixed during a reflow. Restore
        // exact captured values, never a nearly-one interpolated rectangle/path.
        for template in motion.nodeTemplates {
            template.node.frame = template.targetFrame
            template.node.outline = template.targetOutline
            template.node.outlineOffset = .zero
        }
        for id in motion.widthChangingNodeIDs { textMeasureCache.removeValue(forKey: id) }
        recordTerminal("terminalNodeRestore")

        let target = motion.terminal
        for (edge, state) in zip(motion.edgeTemplates, target.edges) {
            edge.path = state.path; edge.geometry = state.geometry; edge.bounds = state.bounds
            edge.currentBoundsPending = false
            edge.strokeBounds = state.strokeBounds
            edge.parentAnchor = state.parentAnchor; edge.childAnchor = state.childAnchor
        }
        // A transient invalid path may have been omitted by the moving pass;
        // target index ordinals always refer to the complete exact target order.
        edges = motion.edgeTemplates
        recordTerminal("terminalEdgeRestore")

        nodeIndex = target.nodeIndex; nodePaintIndex = target.nodePaintIndex
        nodePaintBounds = target.nodePaintBounds; edgeIndex = target.edgeIndex
        decorations = target.decorations; decorationIndex = target.decorationIndex
        structureScene = motion.targetStructure
        structurePath = target.structurePath; overviewEdgePath = target.overviewEdgePath
        overviewCellPath = target.overviewCellPath; overviewPathBounds = target.overviewPathBounds
        minimapPath = target.minimapPath; overviewNodeRects = target.overviewNodeRects
        overviewNodeRectsValid = target.overviewNodeRectsValid
        overviewNodeRectsSorted = target.overviewNodeRectsSorted
        labelBadges = target.labelBadges; callouts = target.callouts
        boundaryLabels = target.boundaryLabels; summaryLabels = target.summaryLabels
        summaryConnectors = target.summaryConnectors
        boundaryBounds = target.boundaryBounds; summaryBounds = target.summaryBounds
        boundaryPaintBounds = target.boundaryPaintBounds; summaryPaintBounds = target.summaryPaintBounds
        relationshipPaintBounds = target.relationshipPaintBounds
        relationCurves = motion.targetRelations
        worldBounds = motion.targetBounds; presentationLayout = motion.targetLayout
        overviewGeneration &+= 1
        invalidateOverviewRaster()
        recordTerminal("terminalCacheRestore")
        if cameraMotion == nil, zoomHUDDeadline == 0, !hasTransientAnimation, !hasHoverAnimation { stopAnimationLink() }
        if profilesMotion {
            reflowPhaseMilliseconds["terminalSample"] = 1
            reflowPhaseMilliseconds["terminalTotal"] = (CACurrentMediaTime() - began) * 1_000
            reflowPhaseMilliseconds["total"] = reflowPhaseMilliseconds["terminalTotal"]
        }
    }

    // MARK: Display-synchronized camera motion

    var allowsAnimation: Bool {
        guard ownsCamera, !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        if snapshotMotionTime != nil { return window != nil && window?.isVisible == false }
        return window?.isVisible == true && window?.occlusionState.contains(.visible) == true &&
            window?.screen != nil
    }

    /// Snapshot callers can request an exact terminal scene without advancing a
    /// run loop. Hidden windows already use this immediate path automatically.
    public func settleAnimations() {
        if let motion = cameraMotion { camera = motion.target }
        cameraMotion = nil
        settleReflow()
        if let motion = filterMotion {
            filteredOpacity = motion.target
            overviewFilterOpacity = motion.targetOverview
        }
        filterMotion = nil
        editorFrameMotion = nil
        settleDragFeedback()
        stopAutoPan()
        settleHoverAnimation()
        zoomHUDDeadline = 0
        zoomHUDOpacity = 0
        stopAnimationLink()
        publishCameraZoom(force: true)
        positionEditor()
        needsDisplay = true
    }

    func discardAnimations() {
        snapshotRenderTarget = nil
        cameraMotion = nil
        sceneMotion = nil
        editorFrameMotion = nil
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
        filterMotion = nil
        filteredOpacity.removeAll(keepingCapacity: true)
        overviewFilterOpacity = CanvasTokens.Filter.overviewActiveOpacity
        dragCueMotion = nil
        presentedDragCue = nil
        dragCueIdentity = nil
        dragTargetGlow.removeAll(keepingCapacity: true)
        dragLiftBegan = nil
        dragLiftFraction = 1
        pendingDropOrigins.removeAll(keepingCapacity: true)
        stopAutoPan()
        hoverProgress.removeAll(keepingCapacity: true)
        collapseHoverProgress.removeAll(keepingCapacity: true)
        quickAddHoverProgress.removeAll(keepingCapacity: true)
        hoverCollapseID = nil
        hoverQuickAddID = nil
        hoverDetailsBadge = nil
        hoverOverflowTopicID = nil
        lastHoverTimestamp = 0
        zoomHUDDeadline = 0
        zoomHUDOpacity = 0
        stopAnimationLink()
    }

    func startAnimationLink() {
        guard snapshotMotionTime == nil, animationLink == nil, allowsAnimation else { return }
        let link = displayLink(target: animationTarget, selector: #selector(DisplayLinkTarget.tick(_:)))
        let maximum = Float(max(30, min(120, window?.screen?.maximumFramesPerSecond ?? 60)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, maximum), maximum: maximum, preferred: maximum
        )
        link.add(to: .main, forMode: .common)
        animationLink = link
    }

    func stopAnimationLink() {
        animationLink?.invalidate()
        animationLink = nil
    }

    func sampleCamera(at timestamp: CFTimeInterval) {
        guard let motion = cameraMotion else { return }
        let sampleTime = max(timestamp, cameraSampleTime)
        cameraSampleTime = sampleTime
        guard sampleTime < motion.began + motion.duration else {
            camera = motion.target
            cameraMotion = nil
            return
        }
        let fraction = min(1, max(0, (sampleTime - motion.began) / motion.duration))
        let t = CanvasMotionCurve.camera(fraction)
        // Using the SAME interpolation for scale and translation preserves a
        // zoom anchor on every frame, not merely at the two endpoints.
        camera.scale = motion.start.scale + (motion.target.scale - motion.start.scale) * t
        camera.translation = CGPoint(
            x: motion.start.translation.x + (motion.target.translation.x - motion.start.translation.x) * t,
            y: motion.start.translation.y + (motion.target.translation.y - motion.start.translation.y) * t
        )
    }

    func advanceAnimations(at timestamp: CFTimeInterval) {
        guard timestamp.isFinite else { settleAnimations(); return }
        guard allowsAnimation else { settleAnimations(); return }
        let cameraWasAnimating = cameraMotion != nil
        let sceneWasAnimating = sceneMotion != nil
        let transientWasAnimating = hasTransientAnimation
        let previousHUDOpacity = zoomHUDOpacity
        sampleCamera(at: timestamp)
        sampleReflow(at: timestamp)
        sampleFilter(at: timestamp)
        sampleDragFeedback(at: timestamp)
        sampleEditorFrame(at: timestamp)
        let autoPanned = stepAutoPan(at: timestamp)
        let changedHoverIDs = sampleHover(at: timestamp)
        if zoomHUDDeadline > 0 {
            let remaining = zoomHUDDeadline - timestamp
            if remaining <= 0 { zoomHUDDeadline = 0; zoomHUDOpacity = 0 }
            else { zoomHUDOpacity = CGFloat(min(1, remaining / CanvasTokens.Motion.zoomHUDFadeDuration)) }
        }
        let finished = cameraMotion == nil && sceneMotion == nil && zoomHUDDeadline == 0
            && !hasTransientAnimation && !hasHoverAnimation
        publishCameraZoom(force: finished || (cameraWasAnimating && cameraMotion == nil), at: timestamp)
        if cameraWasAnimating || sceneWasAnimating || transientWasAnimating || autoPanned {
            positionEditor()
            needsDisplay = true
        } else {
            if !changedHoverIDs.isEmpty {
                invalidateHoverTopics(changedHoverIDs, recordDiagnostics: false)
            }
            if previousHUDOpacity != zoomHUDOpacity {
                // Stable HUD hold frames have no changed pixels. Its fade only
                // damages this conservative strip, including the soft shadow.
                let stripHeight = CanvasTokens.ZoomHUD.damageStripHeight
                let hudRegion = CGRect(x: bounds.minX, y: bounds.maxY - stripHeight,
                                       width: bounds.width, height: stripHeight).intersection(bounds)
                if !hudRegion.isEmpty { setNeedsDisplay(hudRegion) }
            }
        }
        if finished { stopAnimationLink() }
    }

    func settleHoverAnimation() {
        hoverProgress.removeAll(keepingCapacity: true)
        collapseHoverProgress.removeAll(keepingCapacity: true)
        quickAddHoverProgress.removeAll(keepingCapacity: true)
        if let hoverID { hoverProgress[hoverID] = 1 }
        if let hoverCollapseID { collapseHoverProgress[hoverCollapseID] = 1 }
        if let hoverQuickAddID { quickAddHoverProgress[hoverQuickAddID] = 1 }
        lastHoverTimestamp = 0
    }

    private func sampleHover(at timestamp: CFTimeInterval) -> [UUID] {
        guard hasHoverAnimation else {
            lastHoverTimestamp = 0
            return []
        }
        let dt = lastHoverTimestamp > 0 ? min(0.05, max(0, timestamp - lastHoverTimestamp)) : (1.0 / 120.0)
        lastHoverTimestamp = timestamp
        let step = CGFloat(dt / max(0.001, CanvasTokens.Motion.hoverFadeDuration))
        var changed = Set<UUID>()

        func advance(_ map: inout [UUID: CGFloat], active: UUID?) {
            if let active, map[active] == nil { map[active] = 0 }
            for key in Array(map.keys) {
                let current = map[key] ?? 0
                let target: CGFloat = (key == active) ? 1 : 0
                let next: CGFloat
                if target > current {
                    next = min(1, current + step)
                } else {
                    next = max(0, current - step)
                }
                if abs(next - current) > 0.000_1 {
                    changed.insert(key)
                }
                if next <= 0.000_1 && target == 0 {
                    map.removeValue(forKey: key)
                } else {
                    map[key] = next
                }
            }
        }

        advance(&hoverProgress, active: hoverID)
        advance(&collapseHoverProgress, active: hoverCollapseID)
        advance(&quickAddHoverProgress, active: hoverQuickAddID)
        return Array(changed)
    }

    @objc func animationEnvironmentChanged(_ notification: Notification) {
        if notification.name == NSWindow.didChangeOcclusionStateNotification {
            guard snapshotMotionTime == nil else { return }
            guard let changedWindow = notification.object as? NSWindow, changedWindow === window else { return }
            if !changedWindow.occlusionState.contains(.visible) { settleAnimations() }
        } else if !allowsAnimation { settleAnimations() }
    }

    func showZoomHUD() {
        guard allowsAnimation else { return }
        zoomHUDDeadline = max(motionTime, cameraSampleTime) + CanvasTokens.Motion.zoomHUDHoldDuration
        zoomHUDOpacity = 1
        startAnimationLink()
        needsDisplay = true
    }

    func drawZoomHUD(_ ctx: CGContext) {
        guard zoomHUDOpacity > 0, ownsCamera else { return }
        let dark = hostSurface?.isDark ?? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        let fill: NSColor = hostSurface?.hudBackground.nsColor
            ?? (dark ? CanvasTokens.Colors.zoomHUDFillDark : CanvasTokens.Colors.zoomHUDFillLight).nsColor
        let foreground: NSColor = hostSurface?.hudForeground.nsColor
            ?? (dark ? CanvasTokens.Colors.zoomHUDTextDark : CanvasTokens.Colors.zoomHUDTextLight).nsColor
        let borderColor: NSColor = hostSurface?.hudBorder.nsColor
            ?? foreground.withAlphaComponent(CanvasTokens.ZoomHUD.borderAlpha)
        let percentage = camera.scale * 100
        let label = percentage < 10
            ? String(format: "%.1f%%", Double(percentage))
            : String(format: "%.0f%%", Double(percentage))
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: CanvasTokens.ZoomHUD.fontSize, weight: .medium),
            .foregroundColor: foreground
        ])
        let measured = text.size()
        let width = max(CanvasTokens.ZoomHUD.minimumWidth, ceil(measured.width) + CanvasTokens.ZoomHUD.horizontalPadding)
        let rect = CGRect(
            x: bounds.midX - width / 2,
            y: bounds.maxY - CanvasTokens.ZoomHUD.bottomMargin,
            width: width,
            height: CanvasTokens.ZoomHUD.height
        )
        let radius = CanvasTokens.ZoomHUD.cornerRadius
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(zoomHUDOpacity)
        ctx.setShadow(offset: CGSize(width: 0, height: CanvasTokens.ZoomHUD.shadowOffsetY),
                      blur: CanvasTokens.ZoomHUD.shadowBlur,
                      color: NSColor.black.withAlphaComponent(CanvasTokens.ZoomHUD.shadowAlpha).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(CanvasTokens.ZoomHUD.borderWidth)
        ctx.strokePath()
        text.draw(at: CGPoint(x: rect.midX - measured.width / 2, y: rect.midY - measured.height / 2))
    }
    func publishCameraZoom(force: Bool = false, at timestamp: CFTimeInterval? = nil) {
        guard let store, ownsCamera, camera.scale.isFinite else { return }
        let timestamp = timestamp ?? motionTime
        // The canvas renders at display cadence; the surrounding SwiftUI chrome
        // needs at most 60 updates per second, plus the exact final value.
        guard force || timestamp - lastZoomPublication >= CanvasTokens.Motion.zoomPublishInterval else { return }
        lastZoomPublication = timestamp
        let value = Double(camera.scale)
        lastPublishedZoom = value
        if !store.zoom.isFinite || abs(store.zoom - value) > 0.000_001 {
            store.zoom = value
        }
    }

    func interruptCameraMotion(publishImmediately: Bool = true) {
        // Pointer gestures adopt the current viewport even if an occluded host
        // has not painted yet. Subsequent mode-layout proposals are not fits.
        hasEstablishedCamera = true
        sampleCamera(at: motionTime)
        cameraMotion = nil
        if sceneMotion == nil, zoomHUDDeadline == 0, !hasTransientAnimation, !hasHoverAnimation { stopAnimationLink() }
        publishCameraZoom(force: publishImmediately)
    }

    func moveCamera(
        to target: CanvasCamera,
        animated: Bool = true,
        duration: CFTimeInterval = CanvasTokens.Motion.cameraDuration,
        publishImmediately: Bool = true
    ) {
        guard target.scale.isFinite, target.scale > 0,
              target.translation.x.isFinite, target.translation.y.isFinite else { return }
        let changed = abs(camera.scale - target.scale) > 0.000_001 ||
            hypot(camera.translation.x - target.translation.x, camera.translation.y - target.translation.y) > 0.01
        guard changed, animated, allowsAnimation else {
            cameraMotion = nil
            camera = target
            if sceneMotion == nil, zoomHUDDeadline == 0, !hasTransientAnimation, !hasHoverAnimation { stopAnimationLink() }
            publishCameraZoom(force: true)
            positionEditor()
            needsDisplay = true
            return
        }
        let began = max(motionTime, cameraSampleTime)
        cameraSampleTime = began
        cameraMotion = CameraMotion(start: camera, target: target, began: began, duration: duration)
        // A request may arrive via store.zoom. Publish the presentation value
        // before returning so the resulting refresh cannot replay that target.
        publishCameraZoom(force: publishImmediately, at: began)
        startAnimationLink()
        needsDisplay = true
    }

    func animateWheelZoom(by factor: CGFloat, anchor: CGPoint) {
        guard factor.isFinite, factor > 0 else { return }
        hasEstablishedCamera = true
        sampleCamera(at: motionTime)
        var target = cameraMotion?.target ?? camera
        target.zoom(to: target.scale * factor, anchor: anchor)
        moveCamera(to: target, animated: true, duration: CanvasTokens.Motion.wheelCameraDuration, publishImmediately: false)
        showZoomHUD()
    }

    func animateWheelPan(dx: CGFloat, dy: CGFloat) {
        guard dx.isFinite, dy.isFinite else { return }
        hasEstablishedCamera = true
        sampleCamera(at: motionTime)
        var target = cameraMotion?.target ?? camera
        target.translation.x += dx
        target.translation.y += dy
        moveCamera(to: target, animated: true, duration: CanvasTokens.Motion.wheelCameraDuration, publishImmediately: false)
    }

    var commandZoomAnchor: CGPoint {
        if let id = store?.selectedID, let node = nodes[id] {
            let center = camera.screen(CGPoint(x: node.frame.midX, y: node.frame.midY))
            if bounds.insetBy(dx: 20, dy: 20).contains(center) { return center }
        }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func setZoom(_ value: Double, anchor: CGPoint? = nil, animated: Bool = true) {
        guard value.isFinite else { return }
        hasEstablishedCamera = true
        sampleCamera(at: motionTime)
        var target = camera
        target.zoom(to: CGFloat(CanvasZoom.clamped(value)), anchor: anchor ?? commandZoomAnchor)
        moveCamera(to: target, animated: animated)
        showZoomHUD()
    }

    func stepZoom(_ direction: Int) {
        sampleCamera(at: motionTime)
        let destination = Double(cameraMotion?.target.scale ?? camera.scale)
        let next = CanvasZoom.scale(after: destination, direction: direction)
        if abs(next - destination) > 0.000_001 { setZoom(next) }
        else { showZoomHUD() }
    }

    @objc func receiveZoomCommand(_ notification: Notification) {
        guard let request = notification.object as? CanvasZoomRequest,
              !request.handled, request.store === store, ownsCamera,
              window != nil, !isHiddenOrHasHiddenAncestor,
              bounds.width > 1, bounds.height > 1 else { return }
        request.handled = true
        refresh()
        switch request.command {
        case .zoomIn: stepZoom(1)
        case .zoomOut: stepZoom(-1)
        case .actualSize: setZoom(1)
        case .scale(let value): setZoom(value)
        case .scrub(let value): setZoom(value, animated: false)
        case .fit: fitWholeMap()
        }
    }

    func fitWholeMap() {
        hasEstablishedCamera = true
        store?.focusID = nil
        lastFocus = nil
        fitMap()
        showZoomHUD()
    }

    @discardableResult
    func fitMap(animated: Bool = true, initialOpen: Bool = false) -> Bool {
        let padding = CanvasTokens.Interaction.fitPadding
        guard !worldBounds.isNull, bounds.width > padding, bounds.height > padding else { return false }
        sampleCamera(at: motionTime)
        let focus = store?.focusID.map { subtreeBounds([$0], includingAnnotations: true) } ?? .null
        let targetBounds = focus.isNull ? (sceneMotion?.targetBounds ?? worldBounds) : focus
        let rightInset = trailingInspectorInset.isFinite
            ? min(max(0, trailingInspectorInset), max(0, bounds.width - 120)) : 0
        let usableBounds = CGRect(x: bounds.minX, y: bounds.minY,
                                  width: max(1, bounds.width - rightInset), height: bounds.height)
        let fitScale = min(max(1, usableBounds.width - padding) / max(1, targetBounds.width),
                           max(1, usableBounds.height - padding) / max(1, targetBounds.height))
        let maxScale = CanvasTokens.Camera.initialOpenMaxScale
        if initialOpen, fitScale < CanvasTokens.Camera.initialOpenMinScale {
            let z = min(maxScale, max(CanvasCamera.scaleRange.lowerBound, CanvasTokens.Camera.initialOpenMinScale))
            let anchorID = store?.selectedID ?? store?.focusID ?? rootID
            let anchorFrame = anchorID.flatMap { sceneMotion?.targetLayout.frames[$0] ?? nodes[$0]?.frame }
            let tx: CGFloat
            let ty: CGFloat
            if let frame = anchorFrame {
                let margin = CanvasTokens.Camera.initialOpenMargin
                let leftExtent = max(0, frame.minX - targetBounds.minX)
                let rightExtent = max(0, targetBounds.maxX - frame.maxX)
                let topExtent = max(0, frame.minY - targetBounds.minY)
                let bottomExtent = max(0, targetBounds.maxY - frame.maxY)
                if targetBounds.width * z <= usableBounds.width - padding {
                    tx = usableBounds.midX - targetBounds.midX * z
                } else if rightExtent > leftExtent * 2 {
                    tx = usableBounds.minX + margin - frame.minX * z
                } else if leftExtent > rightExtent * 2 {
                    tx = usableBounds.maxX - margin - frame.maxX * z
                } else {
                    tx = usableBounds.midX - frame.midX * z
                }
                if targetBounds.height * z <= usableBounds.height - padding {
                    ty = usableBounds.midY - targetBounds.midY * z
                } else if bottomExtent > topExtent * 2 {
                    ty = usableBounds.minY + margin - frame.minY * z
                } else if topExtent > bottomExtent * 2 {
                    ty = usableBounds.maxY - margin - frame.maxY * z
                } else {
                    ty = usableBounds.midY - frame.midY * z
                }
            } else {
                tx = usableBounds.midX - targetBounds.midX * z
                ty = usableBounds.midY - targetBounds.midY * z
            }
            moveCamera(to: CanvasCamera(scale: z, translation: CGPoint(x: tx, y: ty)), animated: animated)
            return true
        }
        let z = min(maxScale, max(CanvasCamera.scaleRange.lowerBound, fitScale))
        let target = CanvasCamera(scale: z, translation: CGPoint(
            x: usableBounds.midX - targetBounds.midX * z,
            y: usableBounds.midY - targetBounds.midY * z
        ))
        moveCamera(to: target, animated: animated)
        return true
    }

    public func reveal(_ id: UUID, center: Bool = false) {
        guard let frame = sceneMotion?.targetLayout.frames[id] ?? nodes[id]?.frame else { return }
        sampleCamera(at: motionTime)
        let onScreen = camera.screen(frame)
        let bottomInset = overlayBottomInset.isFinite ? max(0, overlayBottomInset) : 0
        let rightInset = trailingInspectorInset.isFinite
            ? min(max(0, trailingInspectorInset), max(0, bounds.width - 120)) : 0
        let safeWidth = max(1, bounds.width - rightInset)
        let safeHeight = max(1, bounds.height - bottomInset - CanvasTokens.Interaction.revealBottomPadding)
        let usableBounds = CGRect(x: bounds.minX, y: bounds.minY, width: safeWidth, height: safeHeight)
        let inset = CanvasTokens.Interaction.revealInset
        let safeRect = usableBounds.insetBy(dx: min(inset, usableBounds.width * 0.25),
                                            dy: min(inset, usableBounds.height * 0.25))
        if center {
            hasEstablishedCamera = true
            var target = camera
            target.translation = CGPoint(x: usableBounds.midX - frame.midX * camera.scale,
                                         y: usableBounds.midY - frame.midY * camera.scale)
            moveCamera(to: target, animated: true)
        } else if !safeRect.contains(onScreen) {
            var shiftX: CGFloat = 0
            if onScreen.width > safeRect.width {
                shiftX = usableBounds.midX - onScreen.midX
            } else if onScreen.maxX > safeRect.maxX {
                shiftX = safeRect.maxX - onScreen.maxX
            } else if onScreen.minX < safeRect.minX {
                shiftX = safeRect.minX - onScreen.minX
            }

            var shiftY: CGFloat = 0
            if onScreen.height > safeRect.height {
                shiftY = usableBounds.midY - onScreen.midY
            } else if onScreen.maxY > safeRect.maxY {
                shiftY = safeRect.maxY - onScreen.maxY
            } else if onScreen.minY < safeRect.minY {
                shiftY = safeRect.minY - onScreen.minY
            }

            if abs(shiftX) > 0.5 || abs(shiftY) > 0.5 {
                hasEstablishedCamera = true
                var target = camera
                target.translation.x += shiftX
                target.translation.y += shiftY
                moveCamera(to: target, animated: true)
            }
        }
        needsDisplay = true
    }

    private func matchesSearchText(_ text: String, query: String) -> Bool {
        guard !text.isEmpty, !query.isEmpty else { return false }
        let options: String.CompareOptions = searchCaseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: query, options: options, range: searchStart..<text.endIndex) {
            if !searchWholeWord { return true }
            let leftOK: Bool = {
                guard range.lowerBound > text.startIndex else { return true }
                let prev = text[text.index(before: range.lowerBound)]
                return !prev.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
            }()
            let rightOK: Bool = {
                guard range.upperBound < text.endIndex else { return true }
                let next = text[range.upperBound]
                return !next.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
            }()
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    func updateSearchMatches() {
        let query = store?.query ?? ""
        guard query != searchQuery || searchRevision != revision else { return }
        // Ordinary edits without an active filter need no per-topic opacity
        // dictionaries. Empty means fully opaque throughout the draw path.
        if query.isEmpty, searchQuery.isEmpty, filterMotion == nil {
            searchRevision = revision
            searchMatches.removeAll(keepingCapacity: true)
            filteredOpacity.removeAll(keepingCapacity: true)
            overviewFilterOpacity = CanvasTokens.Filter.overviewActiveOpacity
            return
        }
        sampleFilter(at: motionTime)
        let starts = nodes.mapValues { node in
            filteredOpacity[node.topic.id] ??
                (!searchQuery.isEmpty && !searchMatches.contains(node.topic.id) ? CanvasTokens.Filter.dimmedTopicOpacity : 1)
        }
        searchQuery = query
        searchRevision = revision
        searchMatches.removeAll(keepingCapacity: true)
        if !query.isEmpty {
            if let external = externalSearchMatches {
                for id in external where nodes[id] != nil {
                    searchMatches.insert(id)
                }
            } else {
                for (id, node) in nodes {
                    let topic = node.topic
                    if matchesSearchText(topic.displayTitle, query: query) ||
                        matchesSearchText(topic.notes, query: query) ||
                        topic.labels.contains(where: { matchesSearchText($0, query: query) }) ||
                        topic.markers.contains(where: { matchesSearchText($0, query: query) }) ||
                        matchesSearchText(topic.callout ?? "", query: query) ||
                        matchesSearchText(topic.link ?? "", query: query) {
                        searchMatches.insert(id)
                    }
                }
            }
        }
        let targets: [UUID: CGFloat] = nodes.mapValues { node in
            !query.isEmpty && !searchMatches.contains(node.topic.id) ? CanvasTokens.Filter.dimmedTopicOpacity : 1
        }
        let overview: CGFloat = query.isEmpty ? CanvasTokens.Filter.overviewActiveOpacity : CanvasTokens.Filter.overviewFilteredOpacity
        guard allowsAnimation, !initialFit, starts != targets || overviewFilterOpacity != overview else {
            filterMotion = nil
            filteredOpacity = targets
            overviewFilterOpacity = overview
            return
        }
        let began = max(motionTime, transientSampleTime)
        filterMotion = FilterMotion(start: starts, target: targets,
            startOverview: overviewFilterOpacity, targetOverview: overview, began: began, duration: CanvasTokens.Motion.filterDuration)
        filteredOpacity = starts
        startAnimationLink()
    }

    private func sampleFilter(at timestamp: CFTimeInterval) {
        guard let motion = filterMotion else { return }
        let now = max(timestamp, transientSampleTime)
        transientSampleTime = now
        let progress = (now - motion.began) / motion.duration
        guard progress < 1 else {
            filteredOpacity = motion.target
            overviewFilterOpacity = motion.targetOverview
            filterMotion = nil
            return
        }
        let t = CanvasMotionCurve.camera(progress)
        for (id, target) in motion.target {
            filteredOpacity[id] = (motion.start[id] ?? target) * (1 - t) + target * t
        }
        overviewFilterOpacity = motion.startOverview * (1 - t) + motion.targetOverview * t
    }
    func beginDragFeedback() {
        guard allowsAnimation else { dragLiftFraction = 1; return }
        dragLiftBegan = max(motionTime, transientSampleTime)
        dragLiftFraction = 0
        startAnimationLink()
    }

    func updateDragFeedback() {
        sampleDragFeedback(at: motionTime)
        guard let id = dragID, nodes[id] != nil, let point = dragWorldPoint else { return }
        let identity: DragCueIdentity?
        let desired: DragCueState?
        if let insertion = dragInsertion {
            identity = .sibling(insertion.parent, insertion.index, dragTarget)
            let curve = CanvasCurve(a: insertion.a, b: insertion.b,
                c1: mixedPoint(insertion.a, insertion.b, 1 / 3),
                c2: mixedPoint(insertion.a, insertion.b, 2 / 3))
            desired = DragCueState(curve: curve, opacity: 1, insertion: 1)
        } else if let targetID = dragTarget, let target = nodes[targetID] {
            identity = .child(targetID)
            let rootMidX = rootID.flatMap { nodes[$0]?.frame.midX } ?? target.frame.midX
            let gap = CanvasTokens.Drag.childSlotGap
            let slotW = CanvasTokens.Drag.childSlotWidth
            let slotH = CanvasTokens.Drag.childSlotHeight
            enum InsertSide { case right, left, down, up }
            let side: InsertSide
            switch target.skeleton {
            case .organization, .matrix, .timelineHorizontal, .timelineHorizontalDown, .treeTableVertical:
                side = .down
            case .organizationUp, .timelineHorizontalUp:
                side = .up
            case .left, .logicLeft, .treeLeft, .fishboneRight, .bracketLeft:
                side = .left
            case .right, .logic, .tree, .bracket, .fishboneLeft:
                side = .right
            default:
                if target.topic.id == rootID {
                    side = point.x < target.frame.midX ? .left : .right
                } else {
                    side = target.frame.midX < rootMidX ? .left : .right
                }
            }
            let a: CGPoint
            let b: CGPoint
            let slot: CGRect
            switch side {
            case .right:
                a = CGPoint(x: target.frame.maxX, y: target.frame.midY)
                b = CGPoint(x: target.frame.maxX + gap, y: target.frame.midY)
                slot = CGRect(x: b.x, y: b.y - slotH * 0.5, width: slotW, height: slotH)
            case .left:
                a = CGPoint(x: target.frame.minX, y: target.frame.midY)
                b = CGPoint(x: target.frame.minX - gap, y: target.frame.midY)
                slot = CGRect(x: b.x - slotW, y: b.y - slotH * 0.5, width: slotW, height: slotH)
            case .down:
                a = CGPoint(x: target.frame.midX, y: target.frame.maxY)
                b = CGPoint(x: target.frame.midX, y: target.frame.maxY + gap)
                slot = CGRect(x: b.x - slotW * 0.5, y: b.y, width: slotW, height: slotH)
            case .up:
                a = CGPoint(x: target.frame.midX, y: target.frame.minY)
                b = CGPoint(x: target.frame.midX, y: target.frame.minY - gap)
                slot = CGRect(x: b.x - slotW * 0.5, y: b.y - slotH, width: slotW, height: slotH)
            }
            let curve = CanvasCurve(a: a, b: b,
                                    c1: mixedPoint(a, b, 1 / 3),
                                    c2: mixedPoint(a, b, 2 / 3))
            desired = DragCueState(curve: curve, opacity: 1, insertion: 0, childSlot: slot)
        } else {
            identity = nil
            desired = nil
        }
        if identity == dragCueIdentity {
            // Follow the pointer directly while both the drop slot and its
            // highlighted topic are unchanged.
            if let desired {
                if var motion = dragCueMotion { motion.target = desired; dragCueMotion = motion }
                else { presentedDragCue = desired }
            }
            return
        }
        dragCueIdentity = identity
        guard let destination = desired ?? presentedDragCue.map({
            DragCueState(curve: $0.curve, opacity: 0, insertion: $0.insertion, childSlot: $0.childSlot)
        }) else { return }
        guard allowsAnimation else {
            presentedDragCue = desired
            dragTargetGlow = dragTarget.map { [$0: CGFloat(1)] } ?? [:]
            dragCueMotion = nil
            return
        }
        let source = presentedDragCue ?? DragCueState(curve: destination.curve, opacity: 0,
                                                      insertion: destination.insertion, childSlot: destination.childSlot)
        let began = max(motionTime, transientSampleTime)
        dragCueMotion = DragCueMotion(start: source, target: destination,
            highlightStart: dragTargetGlow, highlightTarget: dragTarget, began: began, duration: CanvasTokens.Motion.dragCueDuration)
        presentedDragCue = source
        startAnimationLink()
    }

    private func settleDragFeedback() {
        if let motion = dragCueMotion {
            presentedDragCue = motion.target.opacity > 0 ? motion.target : nil
            dragTargetGlow = motion.highlightTarget.map { [$0: CGFloat(1)] } ?? [:]
        }
        dragCueMotion = nil
        dragLiftBegan = nil
        dragLiftFraction = 1
    }

    private func sampleDragFeedback(at timestamp: CFTimeInterval) {
        guard dragCueMotion != nil || dragLiftBegan != nil else { return }
        let now = max(timestamp, transientSampleTime)
        transientSampleTime = now
        if let began = dragLiftBegan {
            let progress = (now - began) / CanvasTokens.Motion.dragLiftDuration
            dragLiftFraction = CanvasMotionCurve.camera(progress)
            if progress >= 1 { dragLiftBegan = nil; dragLiftFraction = 1 }
        }
        guard let motion = dragCueMotion else { return }
        let progress = (now - motion.began) / motion.duration
        guard progress < 1 else {
            presentedDragCue = motion.target.opacity > 0 ? motion.target : nil
            dragTargetGlow = motion.highlightTarget.map { [$0: CGFloat(1)] } ?? [:]
            dragCueMotion = nil
            return
        }
        let t = CanvasMotionCurve.reflow(progress)
        let a = motion.start.curve, b = motion.target.curve
        let slot: CGRect?
        if let sa = motion.start.childSlot, let sb = motion.target.childSlot {
            slot = CGRect(
                x: sa.minX * (1 - t) + sb.minX * t,
                y: sa.minY * (1 - t) + sb.minY * t,
                width: sa.width * (1 - t) + sb.width * t,
                height: sa.height * (1 - t) + sb.height * t
            )
        } else {
            slot = motion.target.childSlot ?? motion.start.childSlot
        }
        presentedDragCue = DragCueState(
            curve: CanvasCurve(a: mixedPoint(a.a, b.a, t), b: mixedPoint(a.b, b.b, t),
                               c1: mixedPoint(a.c1, b.c1, t), c2: mixedPoint(a.c2, b.c2, t)),
            opacity: motion.start.opacity * (1 - t) + motion.target.opacity * t,
            insertion: motion.start.insertion * (1 - t) + motion.target.insertion * t,
            childSlot: slot)
        var highlights = motion.highlightStart.mapValues { $0 * (1 - t) }
        if let target = motion.highlightTarget { highlights[target] = (motion.highlightStart[target] ?? 0) * (1 - t) + t }
        dragTargetGlow = highlights
    }
}
