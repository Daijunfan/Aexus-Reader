import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import QuartzCore
import AexusCore

private final class MindMapLayoutRegistryObservation {
    private let token: NSObjectProtocol

    init(token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

// MARK: - AppKit + CoreGraphics Infinite MindMap Canvas (`MindMapInfiniteCanvasNSView`)

@MainActor
public final class MindMapInfiniteCanvasNSView: NSView {

    public static let minZoom: CGFloat = 0.15
    public static let maxZoom: CGFloat = 4.00
    static let maxNewBitmapsPerFrameInteractive: Int = 10
    static let maxNewBitmapsPerFrameIdle: Int = 48

    public weak var store: AexusWorkspaceStore?
    /// Offscreen consumers can keep camera changes local to this view.
    var publishesZoomToStore = true
    public weak var controller: MindMapCanvasController? {
        didSet { controller?.attachedNSView = self }
    }

    public let bitmapCache = MindMapCardBitmapCache()
    public private(set) var snapshot: MindMapCanvasSnapshot = .empty

    // Viewport Transform: screenPt = worldPt * zoomScale + panOffset
    public private(set) var zoomScale: CGFloat = 1.0
    public private(set) var panOffset: CGPoint = CGPoint(x: 56, y: 56)
    private var didPerformInitialAutoFit = false
    private var hasUserManipulatedCamera = false
    private var lastAutoFitViewportSize: CGSize = .zero
    private var lastStudySetID: String?
    private var lastChildMapOwnerID: String? = nil
    private var lastFocusedBranchID: String? = nil
    private var lastKnownVisibleNodeIDs: Set<String> = []

    // Interactive State Machine
    enum InteractionState {
        case idle
        case panning(startMouse: CGPoint, startOffset: CGPoint, lastMouse: CGPoint, lastTimestamp: CFTimeInterval)
        case marqueeSelecting(startWorld: CGPoint, currentWorld: CGPoint, initialSelection: Set<String>, additive: Bool)
        case lassoSelecting(pointsWorld: [CGPoint], initialSelection: Set<String>, additive: Bool)
        case creatingFrame(startWorld: CGPoint, currentWorld: CGPoint)
        case creatingCrossLink(sourceNodeID: String, currentWorld: CGPoint, hoveredTargetID: String?)
        case draggingCrossLinkCurve(linkID: String, startWorld: CGPoint, initialOffset: CGPoint, didRecordUndo: Bool)
        case draggingFrame(
            frameID: String,
            startWorld: CGPoint,
            initialFrameRect: CGRect,
            initialMemberOrigins: [String: CGPoint],
            currentDelta: CGSize
        )
        case draggingNodes(
            primaryNodeID: String,
            movingNodeIDs: [String],
            startWorld: CGPoint,
            initialOrigins: [String: CGPoint],
            currentDelta: CGSize,
            snapZone: MindMapDropSnapZone?,
            forceFreeform: Bool
        )
    }

    enum QuickAddHandleEdge: String, Equatable, CaseIterable {
        case top
        case bottom
        case left
        case right
    }

    enum QuickAddHandleKind: Equatable {
        case child
        case siblingBefore
        case siblingAfter
        case parentOrReverseChild
    }

    struct SelectedQuickAddHandle: Equatable {
        let nodeID: String
        let edge: QuickAddHandleEdge
        let kind: QuickAddHandleKind
        let visualRect: CGRect
        let hitRect: CGRect
    }

    private(set) var interaction: InteractionState = .idle
    private var isSpacebarPressed: Bool = false
    private var spacebarTapTimestamp: TimeInterval?
    private var lastNodeMouseDownID: String?
    private var lastInteractionTool: MindMapToolMode?
    private var lastCameraInputTime: CFTimeInterval = 0
    private(set) var hoveredNodeID: String? = nil
    private var hoveredCardPart: MindMapCardHitPart = .body
    private(set) var hoveredQuickAddHandle: (nodeID: String, edge: QuickAddHandleEdge)? = nil
    private(set) var hoveredCrossLinkID: String? = nil
    private(set) var externalDragWorldPoint: CGPoint? = nil
    private(set) var externalDragSnapZone: MindMapDropSnapZone? = nil
    private var externalFileDropTask: Task<Void, Never>?
    private var externalFileDropRequestID: UUID?
    private var externalDropNavigationRevision: UInt64 = 0
    private var lastExternalDropNavigationIdentity: CanvasDropNavigationIdentity?

    /// A deferred image drop must keep the reader source and child-map scope that
    /// were visible when it was accepted. A navigation away and back also invalidates it.
    private struct CanvasDropNavigationIdentity: Equatable {
        let route: ActiveWorkspaceRoute
        let documentID: String?
        let pageIndex: Int
        let childMindMapOwnerID: String?
        let focusedBranchNodeID: String?

        @MainActor
        init(store: AexusWorkspaceStore) {
            route = store.activeRoute
            documentID = store.activeDocument?.id
            pageIndex = store.activePageIndex
            childMindMapOwnerID = store.activeChildMindMapOwnerID
            focusedBranchNodeID = store.focusedBranchNodeID
        }
    }

    private enum ExternalImageReadResult: Sendable {
        case image(Data)
        case failure(String)
        case cancelled
    }

    // Camera inertia, smooth flight, and arrival pulse timer
    private var displayTimer: Timer?
    private var inertiaVelocity: CGPoint = .zero

    var isCameraInMotion: Bool {
        if activeFlight != nil || hypot(inertiaVelocity.x, inertiaVelocity.y) > 0.5
            || CACurrentMediaTime() - lastCameraInputTime < 0.12 {
            return true
        }
        if case .panning = interaction { return true }
        if case let .draggingNodes(_, _, _, _, delta, _, _) = interaction {
            return MindMapNodeActivationPolicy.isDrag(worldDelta: delta, zoomScale: zoomScale)
        }
        return false
    }

    private struct FlightAnimation {
        let startOffset: CGPoint
        let targetOffset: CGPoint
        let startScale: CGFloat
        let targetScale: CGFloat
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
    }
    private var activeFlight: FlightAnimation?

    private(set) var pulseNodeID: String?
    private(set) var pulseStartTime: CFTimeInterval = 0
    var needsContinuationRasterPass: Bool = false
    var lastTelemetryPublishTime: CFTimeInterval = 0
    private var lastViewportPublishTime: CFTimeInterval = 0
    private var trailingViewportPublishWorkItem: DispatchWorkItem?
    private var cameraQualityRestoreWorkItem: DispatchWorkItem?
    private(set) var staticQualityRedrawRequestCount: UInt64 = 0
    private var trackingAreaRef: NSTrackingArea?
    private var activeContextPopover: NSPopover?
    private var layoutRegistryObservation: MindMapLayoutRegistryObservation?

    // Cached filter matches and structural layout digest for theme and selection updates.
    private(set) var activeFilterMatchedIDs: Set<String>? = nil
    private(set) var lastLayoutStructuralHash: Int? = nil
    private var lastCanvasDisplaySignature: Int? = nil
    private var lastFilterSignature: Int? = nil
    var lastRenderedLOD: CanvasLODLevel?
    var interactionLOD: CanvasLODLevel {
        min(CanvasLODLevel.resolve(for: zoomScale), lastRenderedLOD ?? .highDetail)
    }
    var cachedGridLayer: (key: String, image: CGImage, step: CGFloat, size: CGSize)? = nil
    var cachedMinimapBackdrop: (key: String, image: CGImage)? = nil
    let branchStrokeCache = MindMapBranchStrokeCache()
    private(set) var cachedValidNodeIDs: Set<String> = []
    private(set) var cachedCardContentSignatures: [String: Int] = [:]
    private var lastCardContentSignature: Int?

    var showsSelectedNodeControls: Bool {
        !isSpacebarPressed && store?.mindMapToolMode == .select
            && controller?.hasExplicitCanvasSelection == true
    }

    // MARK: - Lifecycle & Active Input Visibility Gate

    /// True strictly when the MindMap canvas is visible, non-transparent across its ancestor chain,
    /// in an active MindMap view mode (`.splitDocAndMindMap` or `.mindMapOnly`), and not occluded by global modals.
    public var isCanvasActiveForInput: Bool {
        guard window != nil,
              !isHiddenOrHasHiddenAncestor,
              bounds.width > 1,
              bounds.height > 1 else {
            return false
        }
        var anc: NSView? = self
        while let cur = anc {
            if cur.alphaValue <= 0.01 { return false }
            if let layer = cur.layer, layer.opacity <= 0.01 { return false }
            anc = cur.superview
        }
        guard let store,
              store.isMindMapVisible,
              let ss = store.activeStudySet,
              (ss.viewMode == .splitDocAndMindMap || ss.viewMode == .mindMapOnly),
              !store.isOmniSearchPresented,
              !store.isShortcutHUDPresented else {
            return false
        }
        return true
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { isCanvasActiveForInput }
    public override var isOpaque: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        guard isCanvasActiveForInput else { return false }
        return super.becomeFirstResponder()
    }

    public override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            isSpacebarPressed = false
            spacebarTapTimestamp = nil
            needsDisplay = true
        }
        return didResign
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cameraQualityRestoreWorkItem?.cancel()
        cameraQualityRestoreWorkItem = nil
    }

    public override func viewDidHide() {
        super.viewDidHide()
        dismissContextPopover()
        cameraQualityRestoreWorkItem?.cancel()
        cameraQualityRestoreWorkItem = nil
        lastNodeMouseDownID = nil
        isSpacebarPressed = false
        if window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonSetup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonSetup()
    }

    private static let excerptIDPasteboardType = NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id")

    private func commonSetup() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        registerForDraggedTypes([Self.excerptIDPasteboardType, .string, .fileURL, .tiff, .png])
        bitmapCache.onAsyncThumbnailDecoded = { [weak self] in
            // The cache invalidates only cards that depend on the decoded images.
            self?.needsDisplay = true
        }
        let token = NotificationCenter.default.addObserver(
            forName: .aexusProviderRegistryDidChange,
            object: AexusProviders.mindMapLayouts,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let store = self.store else { return }
                self.syncWithStore(store)
            }
        }
        layoutRegistryObservation = MindMapLayoutRegistryObservation(token: token)
    }

    deinit {
        displayTimer?.invalidate()
        trailingViewportPublishWorkItem?.cancel()
        cameraQualityRestoreWorkItem?.cancel()
    }

    /// One coalesced trailing draw restores static sampling after wheel, drag,
    /// inertia, or camera flight stops. No idle display loop is kept alive.
    func scheduleCameraQualityRestoration() {
        guard window != nil, !isHidden, cameraQualityRestoreWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cameraQualityRestoreWorkItem = nil
            guard self.window != nil, !self.isHidden else { return }
            if self.isCameraInMotion {
                self.scheduleCameraQualityRestoration()
            } else {
                self.staticQualityRedrawRequestCount &+= 1
                self.needsDisplay = true
            }
        }
        cameraQualityRestoreWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - Snapshot Rebuild & Sync from Store

    public func syncWithStore(_ store: AexusWorkspaceStore, forceRebuildLayout: Bool = false) {
        self.store = store
        refreshExternalDropNavigation(in: store)
        let studySetID = store.activeStudySet?.id
        let style = store.activeStudySet?.layoutStyle ?? .treeRight
        if lastInteractionTool != store.mindMapToolMode {
            lastInteractionTool = store.mindMapToolMode
            lastNodeMouseDownID = nil
        }

        if studySetID != lastStudySetID {
            lastStudySetID = studySetID
            didPerformInitialAutoFit = false
            hasUserManipulatedCamera = false
            lastAutoFitViewportSize = .zero
            lastKnownVisibleNodeIDs = []
            selectedClearTransient()
        }

        // Compute active filter match set whenever filterCriteria or contentMutationRevision changes
        if store.filterCriteria.isActive {
            var fHash = Hasher()
            fHash.combine(store.filterCriteria)
            fHash.combine(store.layoutRefreshTrigger)
            fHash.combine(store.contentMutationRevision)
            fHash.combine(store.nodes.count)
            let fSig = fHash.finalize()
            if lastFilterSignature != fSig {
                lastFilterSignature = fSig
                let excerptMap = Dictionary(uniqueKeysWithValues: store.excerpts.map { ($0.id, $0) })
                var matched = Set<String>()
                for n in store.nodes {
                    let exc = n.excerptID.flatMap { excerptMap[$0] }
                    if store.filterCriteria.matches(node: n, excerpt: exc, additionalExcerpts: n.mergedExcerptIDs.compactMap { excerptMap[$0] }) {
                        matched.insert(n.id)
                    }
                }
                activeFilterMatchedIDs = matched
            }
        } else {
            lastFilterSignature = nil
            activeFilterMatchedIDs = nil
        }

        var dragOverrides: [String: CGPoint] = [:]
        var frameRectOverrides: [String: CGRect] = [:]
        if case let .draggingNodes(_, _, _, initialOrigins, delta, _, _) = interaction {
            for (nid, orig) in initialOrigins {
                dragOverrides[nid] = CGPoint(x: orig.x + delta.width, y: orig.y + delta.height)
            }
        } else if case let .draggingFrame(fid, _, initialFrameRect, initialMemberOrigins, delta) = interaction {
            for (nid, orig) in initialMemberOrigins {
                dragOverrides[nid] = CGPoint(x: orig.x + delta.width, y: orig.y + delta.height)
            }
            if initialMemberOrigins.isEmpty {
                frameRectOverrides[fid] = initialFrameRect.offsetBy(dx: delta.width, dy: delta.height)
            }
        }

        // Include content mutation revision when validating the cached layout digest.
        var layoutHasher = Hasher()
        layoutHasher.combine(studySetID)
        layoutHasher.combine(style)
        layoutHasher.combine(AexusProviders.mindMapLayouts.revision)
        layoutHasher.combine(store.activeChildMindMapOwnerID)
        layoutHasher.combine(store.focusedBranchNodeID)
        layoutHasher.combine(store.layoutRefreshTrigger)
        layoutHasher.combine(store.contentMutationRevision)
        layoutHasher.combine(store.nodes.count)
        // Preserve the content/scope invalidation contract while excluding pointer
        // geometry. Drag previews must not rehash every handwritten comment point.
        let cardContentHasher = layoutHasher
        let cardContentSignature = cardContentHasher.finalize()
        layoutHasher.combine(store.frames.count)
        layoutHasher.combine(store.crossLinks.count)
        if case let .draggingCrossLinkCurve(linkID, _, _, _) = interaction,
           let activeLink = store.crossLinks.first(where: { $0.id == linkID }) {
            layoutHasher.combine(linkID)
            layoutHasher.combine(Int(activeLink.controlOffset.x * 2))
            layoutHasher.combine(Int(activeLink.controlOffset.y * 2))
        }
        layoutHasher.combine(dragOverrides.count)
        if let firstDrag = dragOverrides.first {
            layoutHasher.combine(firstDrag.key)
            layoutHasher.combine(Int(firstDrag.value.x * 2))
            layoutHasher.combine(Int(firstDrag.value.y * 2))
        }
        layoutHasher.combine(frameRectOverrides.count)
        if let firstFrameOverride = frameRectOverrides.first {
            layoutHasher.combine(firstFrameOverride.key)
            layoutHasher.combine(Int(firstFrameOverride.value.minX * 2))
            layoutHasher.combine(Int(firstFrameOverride.value.minY * 2))
        }
        let currentHash = layoutHasher.finalize()

        let childMapChanged = (store.activeChildMindMapOwnerID != lastChildMapOwnerID)
        let focusBranchChanged = (store.focusedBranchNodeID != lastFocusedBranchID)
        if childMapChanged || focusBranchChanged { lastNodeMouseDownID = nil }

        if forceRebuildLayout || lastLayoutStructuralHash != currentHash {
            lastLayoutStructuralHash = currentHash
            branchStrokeCache.removeAll()
            snapshot = AdvancedMindMapLayoutEngine.buildSnapshot(
                nodes: store.nodes,
                frames: store.frames,
                crossLinks: store.crossLinks,
                layoutStyle: style,
                activeChildMindMapOwnerID: store.activeChildMindMapOwnerID,
                focusedRootNodeID: store.focusedBranchNodeID,
                dragOverrides: dragOverrides,
                frameRectOverrides: frameRectOverrides
            )
            if controller?.totalVisibleTreeCount != snapshot.visibleNodes.count {
                controller?.totalVisibleTreeCount = snapshot.visibleNodes.count
            }
            cachedMinimapBackdrop = nil
            cachedValidNodeIDs = Set(store.nodes.map(\.id))
            if forceRebuildLayout || lastCardContentSignature != cardContentSignature {
                var signatures: [String: Int] = [:]
                signatures.reserveCapacity(snapshot.visibleNodes.count)
                for node in snapshot.visibleNodes {
                    signatures[node.id] = MindMapCardBitmapCache.signature(
                        for: node,
                        hiddenDescendantCount: snapshot.hiddenDescendantCounts[node.id] ?? 0,
                        isRoot: (snapshot.nodeDepths[node.id] ?? 0) == 0,
                        validNodeIDs: cachedValidNodeIDs
                    )
                }
                cachedCardContentSignatures = signatures
                lastCardContentSignature = cardContentSignature
            }
        }

        let previousVisibleNodeIDs = lastKnownVisibleNodeIDs
        let currentVisibleNodeIDs = Set(snapshot.visibleNodes.map(\.id))
        lastKnownVisibleNodeIDs = currentVisibleNodeIDs

        if bounds.width > 120, bounds.height > 120, !snapshot.visibleNodes.isEmpty {
            let viewportChangedBeforeUserPan = !hasUserManipulatedCamera
                && (abs(bounds.width - lastAutoFitViewportSize.width) > 4 || abs(bounds.height - lastAutoFitViewportSize.height) > 4)
            if !didPerformInitialAutoFit || viewportChangedBeforeUserPan {
                didPerformInitialAutoFit = true
                lastAutoFitViewportSize = bounds.size
                lastChildMapOwnerID = store.activeChildMindMapOwnerID
                lastFocusedBranchID = store.focusedBranchNodeID
                performInitialReadableFraming(animated: false)
            } else if childMapChanged || focusBranchChanged {
                hasUserManipulatedCamera = false
                lastAutoFitViewportSize = bounds.size
                lastChildMapOwnerID = store.activeChildMindMapOwnerID
                lastFocusedBranchID = store.focusedBranchNodeID
                performInitialReadableFraming(animated: true)
            } else if case .idle = interaction,
                      !previousVisibleNodeIDs.isEmpty,
                      let focusID = store.focusedNodeID,
                      currentVisibleNodeIDs.contains(focusID),
                      !previousVisibleNodeIDs.contains(focusID) {
                revealNewlyCreatedNodeSmoothly(focusID)
            }
        }
        syncSelectionViewportOverlays()

        if !isCanvasActiveForInput {
            isSpacebarPressed = false
            if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }

        // Reader page/zoom notifications also update this representable. They do not
        // change the canvas pixels and must not schedule another full canvas draw.
        var displayHasher = Hasher()
        displayHasher.combine(currentHash)
        displayHasher.combine(store.theme)
        displayHasher.combine(store.recallMaskEnabled)
        displayHasher.combine(store.selectedNodeIDs)
        displayHasher.combine(store.focusedNodeID)
        displayHasher.combine(store.mindMapToolMode)
        displayHasher.combine(store.activeColorIndex)
        displayHasher.combine(store.filterCriteria)
        displayHasher.combine(controller?.selectedFrameID)
        displayHasher.combine(controller?.selectedCrossLinkID)
        displayHasher.combine(controller?.inlineEditingNodeID)
        displayHasher.combine(controller?.inlineEditingCrossLinkID)
        displayHasher.combine(showsSelectedNodeControls)
        let displaySignature = displayHasher.finalize()
        if forceRebuildLayout || lastCanvasDisplaySignature != displaySignature {
            lastCanvasDisplaySignature = displaySignature
            needsDisplay = true
        }
    }

    private func selectedClearTransient() {
        // A new study set owns a new camera. Stop the old flight and pending
        // publications before its initial framing can be overwritten by a timer tick.
        displayTimer?.invalidate()
        displayTimer = nil
        activeFlight = nil
        inertiaVelocity = .zero
        pulseNodeID = nil
        pulseStartTime = 0
        needsContinuationRasterPass = false
        lastCameraInputTime = 0
        lastRenderedLOD = nil
        trailingViewportPublishWorkItem?.cancel()
        trailingViewportPublishWorkItem = nil
        cameraQualityRestoreWorkItem?.cancel()
        cameraQualityRestoreWorkItem = nil
        lastNodeMouseDownID = nil
        isSpacebarPressed = false
        spacebarTapTimestamp = nil
        lastCanvasDisplaySignature = nil
        interaction = .idle
        hoveredNodeID = nil
        hoveredCrossLinkID = nil
        controller?.selectedCrossLinkID = nil
        controller?.selectedFrameID = nil
        controller?.hasExplicitCanvasSelection = false
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 120, newSize.height > 120, !snapshot.visibleNodes.isEmpty {
            let viewportChangedBeforeUserPan = !hasUserManipulatedCamera
                && (abs(newSize.width - lastAutoFitViewportSize.width) > 4 || abs(newSize.height - lastAutoFitViewportSize.height) > 4)
            if !didPerformInitialAutoFit || viewportChangedBeforeUserPan {
                didPerformInitialAutoFit = true
                lastAutoFitViewportSize = newSize
                performInitialReadableFraming(animated: false)
            }
        }
        syncSelectionViewportOverlays()
        if !isCanvasActiveForInput {
            isSpacebarPressed = false
            if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
        }

        needsDisplay = true
    }

    // MARK: - Coordinate Space Conversions

    @inlinable
    public func viewToWorld(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: (pt.x - panOffset.x) / max(0.01, zoomScale),
            y: (pt.y - panOffset.y) / max(0.01, zoomScale)
        )
    }

    @inlinable
    public func worldToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: pt.x * zoomScale + panOffset.x,
            y: pt.y * zoomScale + panOffset.y
        )
    }

    public func viewportRectForNode(_ nodeID: String) -> CGRect? {
        guard let wr = snapshot.nodeRects[nodeID] else { return nil }
        return CGRect(
            x: wr.minX * zoomScale + panOffset.x,
            y: wr.minY * zoomScale + panOffset.y,
            width: wr.width * zoomScale,
            height: wr.height * zoomScale
        )
    }

    public func viewportRectForCrossLink(_ linkID: String) -> CGRect? {
        guard let rl = snapshot.resolvedCrossLinks.first(where: { $0.id == linkID }) else { return nil }
        let worldAnchor: CGRect
        if !rl.labelPillRect.isEmpty && rl.labelPillRect.width > 4 && rl.labelPillRect.height > 4 {
            worldAnchor = rl.labelPillRect
        } else {
            worldAnchor = CGRect(x: rl.midPoint.x - 18, y: rl.midPoint.y - 12, width: 36, height: 24)
        }
        return CGRect(
            x: worldAnchor.minX * zoomScale + panOffset.x,
            y: worldAnchor.minY * zoomScale + panOffset.y,
            width: max(16, worldAnchor.width * zoomScale),
            height: max(16, worldAnchor.height * zoomScale)
        )
    }

    public func visibleWorldRect(marginScreenPts: CGFloat = 96) -> CGRect {
        let topLeft = viewToWorld(CGPoint(x: -marginScreenPts, y: -marginScreenPts))
        let botRight = viewToWorld(CGPoint(x: bounds.width + marginScreenPts, y: bounds.height + marginScreenPts))
        return CGRect(
            x: min(topLeft.x, botRight.x),
            y: min(topLeft.y, botRight.y),
            width: max(1, abs(botRight.x - topLeft.x)),
            height: max(1, abs(botRight.y - topLeft.y))
        )
    }

    // MARK: - Viewport Camera Controls

    public func zoomAround(screenPoint: CGPoint, factor: CGFloat) {
        let newScale = min(Self.maxZoom, max(Self.minZoom, zoomScale * factor))
        setZoom(newScale, anchorScreenPoint: screenPoint)
    }

    public func setZoom(_ newScale: CGFloat, anchorScreenPoint: CGPoint) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, newScale))
        guard abs(clamped - zoomScale) > 0.0002 else { return }
        let worldAnchor = viewToWorld(anchorScreenPoint)
        zoomScale = clamped
        panOffset = CGPoint(
            x: anchorScreenPoint.x - worldAnchor.x * clamped,
            y: anchorScreenPoint.y - worldAnchor.y * clamped
        )
        publishViewportState()
        needsDisplay = true
    }

    public func zoomAroundViewportCenter(factor: CGFloat) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        animateViewport(
            toScale: min(Self.maxZoom, max(Self.minZoom, zoomScale * factor)),
            anchoringWorldPoint: viewToWorld(center),
            atScreenPoint: center
        )
    }

    public func setZoomAroundViewportCenter(targetScale: CGFloat) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        animateViewport(
            toScale: min(Self.maxZoom, max(Self.minZoom, targetScale)),
            anchoringWorldPoint: viewToWorld(center),
            atScreenPoint: center
        )
    }

    public func panViewportCenter(toWorldPoint worldPt: CGPoint) {
        activeFlight = nil
        inertiaVelocity = .zero
        panOffset = CGPoint(
            x: bounds.width * 0.5 - worldPt.x * zoomScale,
            y: bounds.height * 0.5 - worldPt.y * zoomScale
        )
        publishViewportState(force: true)
        needsDisplay = true
    }

    /// Computes tight world bounding box of visible cards, frames, cross-links & collapsed badges (without artificial -120pt world margin).
    public func tightContentBounds() -> CGRect {
        var box: CGRect = .null
        for node in snapshot.visibleNodes {
            if let r = snapshot.nodeRects[node.id] {
                box = box.isNull ? r : box.union(r)
                if let hidden = snapshot.hiddenDescendantCounts[node.id], hidden > 0 {
                    let badge = ReaderNodeCardRenderer.collapsedPortBadgeWorldRect(
                        for: r,
                        count: hidden,
                        layoutStyle: snapshot.layoutStyle
                    )
                    box = box.union(badge)
                }
            }
        }
        for rf in snapshot.resolvedFrames {
            box = box.isNull ? rf.worldRect : box.union(rf.worldRect).union(rf.headerRect)
        }
        for rl in snapshot.resolvedCrossLinks {
            let midArcRect = CGRect(x: rl.midPoint.x - 8, y: rl.midPoint.y - 8, width: 16, height: 16)
            let linkCore = CGRect(
                x: min(rl.start.x, rl.end.x),
                y: min(rl.start.y, rl.end.y),
                width: abs(rl.end.x - rl.start.x),
                height: abs(rl.end.y - rl.start.y)
            ).union(midArcRect).union(rl.labelPillRect)
            box = box.isNull ? linkCore : box.union(linkCore)
        }
        if box.isNull {
            return snapshot.worldBounds.insetBy(dx: 100, dy: 100)
        }
        return box
    }

    public func fitWorldBoundsInViewport(animated: Bool = true) {
        guard bounds.width > 80, bounds.height > 80 else { return }
        let cb = tightContentBounds()
        guard cb.width > 1, cb.height > 1 else { return }

        // Keep fitted cards clear of the 42pt side rail at x=10 and its breathing room.
        let leftMargin: CGFloat = 70
        let rightMargin: CGFloat = 36
        let topMargin: CGFloat = 32
        let bottomMargin: CGFloat = 58
        let availW = max(120, bounds.width - leftMargin - rightMargin)
        let availH = max(120, bounds.height - topMargin - bottomMargin)
        let scaleX = availW / cb.width
        let scaleY = availH / cb.height
        let fitScale = min(1.0, max(Self.minZoom, min(scaleX, scaleY)))
        let targetCenter = CGPoint(x: cb.midX, y: cb.midY)
        let screenCenter = CGPoint(
            x: leftMargin + availW * 0.5,
            y: topMargin + availH * 0.5
        )

        if animated {
            animateViewport(toScale: fitScale, anchoringWorldPoint: targetCenter, atScreenPoint: screenCenter)
        } else {
            zoomScale = fitScale
            panOffset = CGPoint(
                x: round(screenCenter.x - targetCenter.x * fitScale),
                y: round(screenCenter.y - targetCenter.y * fitScale)
            )
            publishViewportState(force: true)
            needsDisplay = true
        }
    }

    public func ensureNodeVisibleForInlineEdit(_ nodeID: String) {
        guard let wr = snapshot.nodeRects[nodeID], bounds.width > 80, bounds.height > 80 else { return }
        let sr = CGRect(
            x: wr.minX * zoomScale + panOffset.x,
            y: wr.minY * zoomScale + panOffset.y,
            width: wr.width * zoomScale,
            height: wr.height * zoomScale
        )
        let pad: CGFloat = 28
        let leftPad: CGFloat = 70
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if sr.maxX > bounds.width - pad {
            dx = (bounds.width - pad) - sr.maxX
        } else if sr.minX < leftPad {
            dx = leftPad - sr.minX
        }
        if sr.maxY > bounds.height - 54 {
            dy = (bounds.height - 54) - sr.maxY
        } else if sr.minY < pad {
            dy = pad - sr.minY
        }
        if abs(dx) > 1 || abs(dy) > 1 {
            panOffset.x += dx
            panOffset.y += dy
            publishViewportState(force: true)
            needsDisplay = true
        }
    }

    /// Gently reveals a newly auto-added card without disorienting viewport jumps:
    /// - If already comfortably inside the visible viewport, preserves camera position and only triggers a subtle pulse.
    /// - If outside the visible safe area, smoothly pans (keeping current zoomScale) just enough to bring it into view.
    public func revealNewlyCreatedNodeSmoothly(_ nodeID: String) {
        guard let wr = snapshot.nodeRects[nodeID], bounds.width > 120, bounds.height > 120 else { return }
        let sr = CGRect(
            x: wr.minX * zoomScale + panOffset.x,
            y: wr.minY * zoomScale + panOffset.y,
            width: wr.width * zoomScale,
            height: wr.height * zoomScale
        )
        let leftMargin: CGFloat = 68
        let rightMargin: CGFloat = 32
        let topMargin: CGFloat = 32
        let bottomMargin: CGFloat = 60

        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if sr.maxX > bounds.width - rightMargin {
            dx = (bounds.width - rightMargin) - sr.maxX
        } else if sr.minX < leftMargin {
            dx = leftMargin - sr.minX
        }
        if sr.maxY > bounds.height - bottomMargin {
            dy = (bounds.height - bottomMargin) - sr.maxY
        } else if sr.minY < topMargin {
            dy = topMargin - sr.minY
        }

        if abs(dx) > 4 || abs(dy) > 4 {
            let targetOffset = CGPoint(x: panOffset.x + dx, y: panOffset.y + dy)
            inertiaVelocity = .zero
            activeFlight = FlightAnimation(
                startOffset: panOffset,
                targetOffset: targetOffset,
                startScale: zoomScale,
                targetScale: zoomScale,
                startTime: CACurrentMediaTime(),
                duration: 0.20
            )
            ensureDisplayTimerRunning()
        }
        pulseNodeID = nodeID
        pulseStartTime = CACurrentMediaTime()
        ensureDisplayTimerRunning()
    }

    public func flyToNode(_ nodeID: String, triggerPulse: Bool = true) {
        guard let rect = snapshot.nodeRects[nodeID] else { return }
        let targetScale = max(zoomScale, 0.95)
        let screenCenter = CGPoint(x: bounds.width * 0.5, y: bounds.height * 0.5 - 10)
        animateViewport(
            toScale: min(1.35, targetScale),
            anchoringWorldPoint: CGPoint(x: rect.midX, y: rect.midY),
            atScreenPoint: screenCenter,
            duration: 0.24
        )
        syncSelectionViewportOverlays()
        if triggerPulse {
            pulseNodeID = nodeID
            pulseStartTime = CACurrentMediaTime()
            ensureDisplayTimerRunning()
        }
    }

    private func animateViewport(
        toScale targetScale: CGFloat,
        anchoringWorldPoint worldPt: CGPoint,
        atScreenPoint screenPt: CGPoint,
        duration: CFTimeInterval = 0.20
    ) {
        let clamped = min(Self.maxZoom, max(Self.minZoom, targetScale))
        let dstOffset = CGPoint(
            x: screenPt.x - worldPt.x * clamped,
            y: screenPt.y - worldPt.y * clamped
        )
        inertiaVelocity = .zero
        activeFlight = FlightAnimation(
            startOffset: panOffset,
            targetOffset: dstOffset,
            startScale: zoomScale,
            targetScale: clamped,
            startTime: CACurrentMediaTime(),
            duration: duration
        )
        ensureDisplayTimerRunning()
    }

    private func publishViewportState(force: Bool = false) {
        let lod = interactionLOD
        let now = CACurrentMediaTime()
        let lodChanged = (controller?.currentLOD != lod)
        guard force || lodChanged || (now - lastViewportPublishTime >= 0.033) else {
            if trailingViewportPublishWorkItem == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.trailingViewportPublishWorkItem = nil
                    self.publishViewportState(force: true)
                }
                trailingViewportPublishWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work)
            }
            return
        }
        trailingViewportPublishWorkItem?.cancel()
        trailingViewportPublishWorkItem = nil
        lastViewportPublishTime = now

        if let ctrl = controller {
            if ctrl.currentLOD != lod {
                ctrl.currentLOD = lod
            }
            let zoomChanged = abs(ctrl.zoomScale - zoomScale) > 0.0005
            if zoomChanged {
                ctrl.zoomScale = zoomScale
            }
            let panDelta = hypot(ctrl.panOffset.x - panOffset.x, ctrl.panOffset.y - panOffset.y)
            let panThreshold: CGFloat = force ? 0.01 : 0.25
            let panChanged = panDelta > panThreshold
            if panChanged {
                ctrl.panOffset = panOffset
            }
            if panChanged || zoomChanged {
                ctrl.minimapTracker.revision &+= 1
            }
        }
        if publishesZoomToStore, let store, abs(store.mindMapZoomScale - Double(zoomScale)) > 0.0005 {
            store.mindMapZoomScale = Double(zoomScale)
        }
        syncSelectionViewportOverlays()
    }

    public func performInitialReadableFraming(animated: Bool = false) {
        guard bounds.width > 120, bounds.height > 120 else { return }
        let cb = tightContentBounds()
        guard cb.width > 1, cb.height > 1 else { return }

        let isFullMindMapMode = (store?.activeStudySet?.viewMode == .mindMapOnly)
        let leftMargin: CGFloat = 70
        let rightMargin: CGFloat = 36
        let topMargin: CGFloat = isFullMindMapMode ? 52 : 32
        let bottomMargin: CGFloat = 58
        let availW = max(120, bounds.width - leftMargin - rightMargin)
        let availH = max(120, bounds.height - topMargin - bottomMargin)
        let rawFit = min(availW / cb.width, availH / cb.height)
        let targetScale = min(1.0, max(0.72, rawFit))

        let screenCenter = CGPoint(x: leftMargin + availW * 0.5, y: topMargin + availH * 0.5)
        let targetOffset: CGPoint
        if cb.width * targetScale <= availW + 2 && cb.height * targetScale <= availH + 2 {
            // Center inside the usable viewport, clear of the side rail.
            targetOffset = CGPoint(
                x: round(screenCenter.x - cb.midX * targetScale),
                y: round(screenCenter.y - cb.midY * targetScale)
            )
        } else {
            // Preserve readable scale for large graphs and anchor their left edge beyond the side rail.
            let ox = cb.width * targetScale <= availW + 2
                ? round(screenCenter.x - cb.midX * targetScale)
                : round(leftMargin - cb.minX * targetScale)
            let oy = cb.height * targetScale <= availH + 2
                ? round(screenCenter.y - cb.midY * targetScale)
                : round(topMargin - cb.minY * targetScale)
            targetOffset = CGPoint(x: ox, y: oy)
        }

        if animated {
            inertiaVelocity = .zero
            activeFlight = FlightAnimation(
                startOffset: panOffset,
                targetOffset: targetOffset,
                startScale: zoomScale,
                targetScale: targetScale,
                startTime: CACurrentMediaTime(),
                duration: 0.22
            )
            ensureDisplayTimerRunning()
        } else {
            zoomScale = targetScale
            panOffset = targetOffset
            publishViewportState(force: true)
            needsDisplay = true
        }
    }

    func syncSelectionViewportOverlays() {
        guard let ctrl = controller else { return }
        if ctrl.canvasViewportSize != bounds.size {
            ctrl.canvasViewportSize = bounds.size
        }

        let isDraggingNow: Bool = {
            if case let .draggingNodes(_, _, _, _, delta, _, _) = interaction {
                return MindMapNodeActivationPolicy.isDrag(worldDelta: delta, zoomScale: zoomScale)
            }
            return false
        }()
        if ctrl.isDraggingCanvasSelection != isDraggingNow {
            ctrl.isDraggingCanvasSelection = isDraggingNow
        }

        var unionWorld: CGRect = .null
        if let selIDs = store?.selectedNodeIDs, !selIDs.isEmpty {
            for nid in selIDs {
                if let r = snapshot.nodeRects[nid] {
                    unionWorld = unionWorld.isNull ? r : unionWorld.union(r)
                }
            }
        }
        let nextSelRect: CGRect? = unionWorld.isNull ? nil : CGRect(
            x: unionWorld.minX * zoomScale + panOffset.x,
            y: unionWorld.minY * zoomScale + panOffset.y,
            width: unionWorld.width * zoomScale,
            height: unionWorld.height * zoomScale
        )
        if ctrl.selectionViewportRect != nextSelRect {
            ctrl.selectionViewportRect = nextSelRect
        }

        let nextEditRect: CGRect? = {
            guard let eid = ctrl.inlineEditingNodeID else { return nil }
            return viewportRectForNode(eid)
        }()
        if ctrl.inlineEditingViewportRect != nextEditRect {
            ctrl.inlineEditingViewportRect = nextEditRect
        }

        let nextCrossLinkEditRect: CGRect? = {
            guard let lid = ctrl.inlineEditingCrossLinkID else { return nil }
            return viewportRectForCrossLink(lid)
        }()
        if ctrl.inlineEditingCrossLinkViewportRect != nextCrossLinkEditRect {
            ctrl.inlineEditingCrossLinkViewportRect = nextCrossLinkEditRect
        }
    }

    // MARK: - Animation Timer (Inertia, Flight, Pulse, Raster Continuation)

    func ensureDisplayTimerRunning() {
        guard displayTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepDisplayTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func stepDisplayTick() {
        let now = CACurrentMediaTime()
        var keepAlive = false

        // 1. Smooth Cubic-Out Camera Flight
        if let flight = activeFlight {
            let t = min(1.0, max(0.0, (now - flight.startTime) / max(0.01, flight.duration)))
            let eased = 1.0 - pow(1.0 - t, 3.0)
            zoomScale = flight.startScale + (flight.targetScale - flight.startScale) * CGFloat(eased)
            panOffset = CGPoint(
                x: flight.startOffset.x + (flight.targetOffset.x - flight.startOffset.x) * CGFloat(eased),
                y: flight.startOffset.y + (flight.targetOffset.y - flight.startOffset.y) * CGFloat(eased)
            )
            if t >= 1.0 {
                activeFlight = nil
                publishViewportState(force: true)
            } else {
                publishViewportState()
                keepAlive = true
            }
        }

        // 2. Inertial panning decay
        if hypot(inertiaVelocity.x, inertiaVelocity.y) > 0.35 {
            panOffset.x += inertiaVelocity.x
            panOffset.y += inertiaVelocity.y
            inertiaVelocity.x *= 0.915
            inertiaVelocity.y *= 0.915
            publishViewportState()
            keepAlive = true
        } else if inertiaVelocity != .zero {
            inertiaVelocity = .zero
            publishViewportState(force: true)
        }

        // 3. Arrival Pulse Halo Ring (`1.15s` dual-ring breathing animation)
        if pulseNodeID != nil {
            if now - pulseStartTime <= 1.15 {
                keepAlive = true
            } else {
                pulseNodeID = nil
            }
        }

        // 4. Budgeted Bitmap Continuation Pass
        if needsContinuationRasterPass {
            needsContinuationRasterPass = false
            keepAlive = true
        }

        needsDisplay = true

        if !keepAlive {
            displayTimer?.invalidate()
            displayTimer = nil
        }
    }

    // MARK: - CoreGraphics Render Pipeline (`draw(_:)`)

    public override func draw(_ dirtyRect: NSRect) {
        renderCanvas(dirtyRect)
    }

    // MARK: - Trackpad Scroll, Pinch-to-Zoom & Momentum Events

    public override func scrollWheel(with event: NSEvent) {
        lastNodeMouseDownID = nil
        spacebarTapTimestamp = nil
        lastCameraInputTime = CACurrentMediaTime()
        hasUserManipulatedCamera = true
        activeFlight = nil
        let localPt = convert(event.locationInWindow, from: nil)

        // Command + Scroll / Control + Scroll => Smooth Cursor-Anchored Zoom
        let isGestureEnd = (event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended || event.momentumPhase == .cancelled)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.06
            let factor = exp(delta)
            zoomAround(screenPoint: localPt, factor: factor)
            if isGestureEnd { publishViewportState(force: true) }
            return
        }

        // Trackpad panning uses native macOS momentum events for inertial coasting.
        inertiaVelocity = .zero
        let mul: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
        if event.modifierFlags.contains(.shift) {
            // AppKit already rotates some mouse-wheel events into deltaX. Keep
            // those horizontal; otherwise use deltaY without moving vertically.
            let horizontalDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX : event.scrollingDeltaY
            panOffset.x += horizontalDelta * mul
        } else {
            panOffset.x += event.scrollingDeltaX * mul
            panOffset.y += event.scrollingDeltaY * mul
        }
        publishViewportState(force: isGestureEnd)
        needsDisplay = true
    }

    public override func magnify(with event: NSEvent) {
        lastNodeMouseDownID = nil
        spacebarTapTimestamp = nil
        lastCameraInputTime = CACurrentMediaTime()
        hasUserManipulatedCamera = true
        activeFlight = nil
        inertiaVelocity = .zero
        let localPt = convert(event.locationInWindow, from: nil)
        let factor = max(0.5, 1.0 + event.magnification)
        zoomAround(screenPoint: localPt, factor: factor)
        if event.phase == .ended || event.phase == .cancelled {
            publishViewportState(force: true)
        }
    }

    public override func smartMagnify(with event: NSEvent) {
        let localPt = convert(event.locationInWindow, from: nil)
        let worldPt = viewToWorld(localPt)
        if let hitID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4),
           let rect = snapshot.nodeRects[hitID] {
            if zoomScale < 1.25 {
                animateViewport(
                    toScale: 1.40,
                    anchoringWorldPoint: CGPoint(x: rect.midX, y: rect.midY),
                    atScreenPoint: CGPoint(x: bounds.midX, y: bounds.midY),
                    duration: 0.22
                )
            } else {
                fitWorldBoundsInViewport(animated: true)
            }
        } else {
            fitWorldBoundsInViewport(animated: true)
        }
    }

    // MARK: - Mouse Hover, Hit-Testing, Drag & Drop, Lasso, CrossLink & Frame Interactions

    public override func mouseEntered(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        updateHoverAndCursor(atWorldPoint: viewToWorld(viewPt))
    }

    public override func cursorUpdate(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(viewPt) else {
            super.cursorUpdate(with: event)
            return
        }
        updateHoverAndCursor(atWorldPoint: viewToWorld(viewPt))
    }

    public override func mouseMoved(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = viewToWorld(viewPt)
        updateHoverAndCursor(atWorldPoint: worldPt)
    }

    public override func mouseExited(with event: NSEvent) {
        if hoveredNodeID != nil || hoveredCrossLinkID != nil {
            hoveredNodeID = nil
            hoveredCrossLinkID = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    private func updateHoverAndCursor(atWorldPoint worldPt: CGPoint) {
        let tool = store?.mindMapToolMode ?? .select
        if isSpacebarPressed || tool == .pan {
            NSCursor.openHand.set()
            return
        }
        if tool == .lasso || tool == .createFrame || tool == .connectLink {
            NSCursor.crosshair.set()
        }

        // Check CrossLink midpoint pill first
        let prevHoverLink = hoveredCrossLinkID
        hoveredCrossLinkID = hitTestCrossLink(at: worldPt)?.id

        let lod = interactionLOD
        let prevHoverNode = hoveredNodeID
        let prevQuickAdd = hoveredQuickAddHandle

        toolTip = nil
        if MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: tool, modifiers: NSEvent.modifierFlags, isSpacePanning: isSpacebarPressed
        ), lod != .micro, let footer = hitTestSelectedFooterAction(at: worldPt) {
            toolTip = footerActionTitle(footer.action)
            NSCursor.pointingHand.set()
            return
        }

        // Hold Option for the directional create controls.
        if lod != .micro, let hitHandle = hitTestSelectedQuickAddHandle(at: worldPt) {
            hoveredQuickAddHandle = (hitHandle.nodeID, hitHandle.edge)
            hoveredNodeID = hitHandle.nodeID
            hoveredCardPart = .quickAddChildPort
            NSCursor.pointingHand.set()
            if prevQuickAdd?.nodeID != hitHandle.nodeID || prevQuickAdd?.edge != hitHandle.edge || prevHoverLink != hoveredCrossLinkID {
                needsDisplay = true
            }
            return
        } else if hoveredQuickAddHandle != nil {
            hoveredQuickAddHandle = nil
            needsDisplay = true
        }

        // Priority 0.4: Outer Collapsed Circular Number Badge (`1, 2, 3...`) or Expanded Parent Branch Port
        if lod != .micro, hitTestOuterCollapseOrPortNode(at: worldPt) != nil {
            NSCursor.pointingHand.set()
            return
        }

        // Priority 1: Keep active leaf card's outer quick-add `+` port stable across its bridge hit zone
        if lod != .micro,
           let curHoverID = hoveredNodeID,
           isEligibleForLeafQuickAddPort(curHoverID),
           let curRect = snapshot.nodeRects[curHoverID],
           snapshot.nodeByID[curHoverID] != nil,
           quickAddPlusPortRect(for: curRect).contains(worldPt) {
            hoveredNodeID = curHoverID
            hoveredCardPart = .quickAddChildPort
            NSCursor.pointingHand.set()
            if prevHoverLink != hoveredCrossLinkID {
                needsDisplay = true
            }
            return
        }

        // Priority 2: Foreground MindMapFrame header pill hover feedback
        if hitTestFrameHeaderPill(at: worldPt) != nil {
            hoveredNodeID = nil
            hoveredCardPart = .body
            NSCursor.pointingHand.set()
            if prevHoverNode != hoveredNodeID || prevHoverLink != hoveredCrossLinkID {
                needsDisplay = true
            }
            return
        }

        if let hitID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4),
           let rect = snapshot.nodeRects[hitID],
           let node = snapshot.nodeByID[hitID] {
            hoveredNodeID = hitID
            let hiddenCount = snapshot.hiddenDescendantCounts[hitID] ?? 0
            let local = CGPoint(x: worldPt.x - rect.minX, y: worldPt.y - rect.minY)
            hoveredCardPart = (lod == .micro)
                ? .body
                : MindMapCardBitmapCache.hitTestPart(
                    localPoint: local,
                    cardSize: rect.size,
                    node: node,
                    hiddenDescendantCount: hiddenCount
                )
            let hoverPlusPort = quickAddPlusPortRect(for: rect)
            let overQuickAddPort = (lod != .micro && isEligibleForLeafQuickAddPort(hitID) && hoverPlusPort.contains(worldPt))
            if hoveredCardPart != .body || hoveredCrossLinkID != nil || overQuickAddPort {
                NSCursor.pointingHand.set()
            } else if tool == .select {
                NSCursor.arrow.set()
            }
        } else {
            hoveredNodeID = nil
            hoveredCardPart = .body
            if hoveredCrossLinkID != nil {
                NSCursor.pointingHand.set()
            } else if tool == .select {
                NSCursor.arrow.set()
            }
        }

        if prevHoverNode != hoveredNodeID || prevHoverLink != hoveredCrossLinkID {
            needsDisplay = true
        }
    }

    public override func mouseDown(with event: NSEvent) {
        dismissContextPopover()
        guard isCanvasActiveForInput, let store else { return }
        spacebarTapTimestamp = nil
        window?.makeFirstResponder(self)
        activeFlight = nil
        inertiaVelocity = .zero

        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = viewToWorld(viewPt)
        let tool = store.mindMapToolMode
        let isAdditive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        let previousNodeID = lastNodeMouseDownID
        // Only an ordinary node-body click below can begin a new double-click sequence.
        lastNodeMouseDownID = nil

        let lod = interactionLOD

        // Explicit controls must not steal pan, lasso, linking or additive selection input.
        if MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: tool, modifiers: event.modifierFlags, isSpacePanning: isSpacebarPressed
        ), lod != .micro, let footer = hitTestSelectedFooterAction(at: worldPt) {
            switch footer.action {
            case .edit:
                store.editingNodeID = footer.nodeID
                store.focusedNodeID = footer.nodeID
                store.isCardInspectorOpen = true
            case .link:
                store.mindMapToolMode = .connectLink
                interaction = .creatingCrossLink(sourceNodeID: footer.nodeID, currentWorld: worldPt, hoveredTargetID: nil)
            case .review:
                store.toggleNodesInReviewDeck([footer.nodeID])
            case .source:
                store.jumpToPDFSource(ofNodeID: footer.nodeID)
            }
            needsDisplay = true
            return
        }

        // 1. Spacebar or Pan Tool => Start Hand Panning
        if isSpacebarPressed || tool == .pan {
            spacebarTapTimestamp = nil
            if !isSpacebarPressed, event.clickCount == 2,
               event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
               let focusID = store.focusedBranchNodeID {
                let hitID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4)
                let isEmptyCanvas = hitID == nil
                    && hitTestCrossLink(at: worldPt) == nil
                    && hitTestFrameHeader(at: worldPt) == nil
                if hitID == focusID || isEmptyCanvas {
                    leaveFocusedBranch(in: store)
                    return
                }
            }
            NSCursor.closedHand.set()
            interaction = .panning(
                startMouse: viewPt,
                startOffset: panOffset,
                lastMouse: viewPt,
                lastTimestamp: CACurrentMediaTime()
            )
            return
        }

        // 2. Selected CrossLink Curvature Handle Hit
        if MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: tool, modifiers: event.modifierFlags, isSpacePanning: isSpacebarPressed
        ), let selLinkID = controller?.selectedCrossLinkID,
           let rl = snapshot.resolvedCrossLinks.first(where: { $0.id == selLinkID }) {
            let handleRect = CGRect(x: rl.midPoint.x - 10, y: rl.midPoint.y - 24, width: 20, height: 20)
            if handleRect.contains(worldPt) {
                interaction = .draggingCrossLinkCurve(
                    linkID: selLinkID,
                    startWorld: worldPt,
                    initialOffset: rl.link.controlOffset.cgPoint,
                    didRecordUndo: false
                )
                return
            }
        }

        // 3. A link-line click opens its label/direction controls. Source and
        // destination navigation remain explicit actions in that editor/menu.
        if MindMapNodeActivationPolicy.permitsSelectedNodeAction(
            tool: tool, modifiers: event.modifierFlags, isSpacePanning: isSpacebarPressed
        ), let hitLink = hitTestCrossLink(at: worldPt) {
            controller?.selectedCrossLinkID = hitLink.id
            controller?.selectedFrameID = nil
            controller?.inlineEditingNodeID = nil
            controller?.inlineEditingFrameID = nil
            controller?.inlineEditingCrossLinkID = hitLink.id
            needsDisplay = true
            return
        }

        // 4. Explicit Create-Frame Tool
        if tool == .createFrame {
            interaction = .creatingFrame(startWorld: worldPt, currentWorld: worldPt)
            return
        }

        // 5. Selection tool: click cards to accumulate a non-contiguous
        // selection, or drag empty canvas to draw a lasso.
        if tool == .lasso {
            if let hitNodeID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4) {
                controller?.selectedCrossLinkID = nil
                controller?.selectedFrameID = nil
                if store.selectedNodeIDs.contains(hitNodeID) {
                    store.selectedNodeIDs.remove(hitNodeID)
                    if store.focusedNodeID == hitNodeID {
                        store.focusedNodeID = orderedSelectedNodeIDs(in: store).first
                    }
                } else {
                    store.selectedNodeIDs.insert(hitNodeID)
                    store.focusedNodeID = hitNodeID
                }
                controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty
                interaction = .idle
                syncSelectionViewportOverlays()
                needsDisplay = true
                return
            }
            let initialSelection = isAdditive ? store.selectedNodeIDs : []
            if !isAdditive {
                if !store.selectedNodeIDs.isEmpty { store.selectedNodeIDs.removeAll() }
                if store.focusedNodeID != nil { store.focusedNodeID = nil }
            }
            controller?.hasExplicitCanvasSelection = !initialSelection.isEmpty
            interaction = .lassoSelecting(
                pointsWorld: [worldPt], initialSelection: initialSelection, additive: isAdditive
            )
            syncSelectionViewportOverlays()
            needsDisplay = true
            return
        }



        // Hold Option to expose the four directional create handles.
        if lod != .micro, let hitHandle = hitTestSelectedQuickAddHandle(at: worldPt),
           snapshot.nodeByID[hitHandle.nodeID] != nil {
            controller?.selectedCrossLinkID = nil
            controller?.selectedFrameID = nil
            hoveredQuickAddHandle = nil
            if tool == .connectLink || event.modifierFlags.contains(.control) {
                interaction = .creatingCrossLink(sourceNodeID: hitHandle.nodeID, currentWorld: worldPt, hoveredTargetID: nil)
                return
            }
            _ = executeQuickAddHandle(hitHandle, in: store)
            return
        }

        // 5.3 Outer Collapsed Circular Number Badge (`1, 2, 3...`) / Expanded Parent Port Click => Toggle Collapse
        if lod != .micro, let toggleNodeID = hitTestOuterCollapseOrPortNode(at: worldPt) {
            AexusUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
            store.toggleNodeCollapse(toggleNodeID)
            needsDisplay = true
            return
        }

        // 5.5 Priority Active Leaf Outer `+` Port Hit-Testing (leaf cards only; parent cards use branch collapse port)
        if lod != .micro,
           let curHoverID = hoveredNodeID,
           isEligibleForLeafQuickAddPort(curHoverID),
           let curRect = snapshot.nodeRects[curHoverID],
           snapshot.nodeByID[curHoverID] != nil,
           quickAddPlusPortRect(for: curRect).contains(worldPt) {
            controller?.selectedCrossLinkID = nil
            controller?.selectedFrameID = nil
            if tool == .connectLink || event.modifierFlags.contains(.control) {
                interaction = .creatingCrossLink(sourceNodeID: curHoverID, currentWorld: worldPt, hoveredTargetID: nil)
                return
            }
            if let created = store.createNodeInteractive(title: "新建子卡片", parentID: curHoverID, undoActionName: "新建子卡片") {
                syncWithStore(store, forceRebuildLayout: true)
                controller?.beginInlineEditingNode(created.id)
                syncSelectionViewportOverlays()
            }
            return
        }

        // 5.6 Priority Foreground MindMapFrame Header Pill Hit-Testing (never hijacked by neighboring card slop)
        if let hitFrame = hitTestFrameHeaderPill(at: worldPt) {
            beginFrameSelectionOrDrag(hitFrame, atWorldPoint: worldPt, clickCount: event.clickCount, in: store)
            return
        }

        // 6. Card Hit-Testing
        if let hitNodeID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4),
           let cardRect = snapshot.nodeRects[hitNodeID],
           let node = snapshot.nodeByID[hitNodeID] {

            controller?.selectedCrossLinkID = nil
            controller?.selectedFrameID = nil

            let local = CGPoint(x: worldPt.x - cardRect.minX, y: worldPt.y - cardRect.minY)
            let hiddenCount = snapshot.hiddenDescendantCounts[hitNodeID] ?? 0
            let part: MindMapCardHitPart = (lod == .micro)
                ? .body
                : MindMapCardBitmapCache.hitTestPart(
                    localPoint: local,
                    cardSize: cardRect.size,
                    node: node,
                    hiddenDescendantCount: hiddenCount
                )

            // Quick Sub-Badge Clicks: Source Jump `P.X ↗`, Child MindMap, Collapse `+N`, Hover `+` Port
            if part == .sourcePageBadge {
                store.focusedNodeID = hitNodeID
                store.selectedNodeIDs = [hitNodeID]
                store.jumpToPDFSource(ofNodeID: hitNodeID)
                needsDisplay = true
                return
            }
            if part == .childMindMapBadge {
                store.enterChildMindMap(ownerNodeID: hitNodeID)
                return
            }
            if part == .collapseToggle {
                AexusUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
                store.toggleNodeCollapse(hitNodeID)
                return
            }
            let hoverPlusPort = quickAddPlusPortRect(for: cardRect)
            if tool == .connectLink || event.modifierFlags.contains(.control) {
                interaction = .creatingCrossLink(sourceNodeID: hitNodeID, currentWorld: worldPt, hoveredTargetID: nil)
                return
            }
            if lod != .micro && hoverPlusPort.contains(worldPt) && hoveredNodeID == hitNodeID && isEligibleForLeafQuickAddPort(hitNodeID) {
                if let created = store.createNodeInteractive(title: "新建子卡片", parentID: hitNodeID, undoActionName: "新建子卡片") {
                    syncWithStore(store, forceRebuildLayout: true)
                    controller?.beginInlineEditingNode(created.id)
                }
                return
            }

            // AppKit counts clicks for this NSView, not for individual cards within it.
            // A rapid click on a neighboring node still selects instead of opening its editor.
            if MindMapNodeActivationPolicy.shouldBeginInlineEdit(
                nodeID: hitNodeID, previousNodeID: previousNodeID, clickCount: event.clickCount,
                tool: tool, modifiers: event.modifierFlags
            ) {
                if store.focusedBranchNodeID == hitNodeID {
                    leaveFocusedBranch(in: store)
                    return
                }
                store.focusedNodeID = hitNodeID
                store.selectedNodeIDs = [hitNodeID]
                store.editingNodeID = hitNodeID
                syncSelectionViewportOverlays()
                controller?.beginInlineEditingNode(hitNodeID)
                needsDisplay = true
                return
            }
            if event.clickCount == 1,
               MindMapNodeActivationPolicy.permitsSelectedNodeAction(
                tool: tool, modifiers: event.modifierFlags, isSpacePanning: false
               ) {
                lastNodeMouseDownID = hitNodeID
            }

            // Selection Update
            if isAdditive {
                if store.selectedNodeIDs.contains(hitNodeID) {
                    store.selectedNodeIDs.remove(hitNodeID)
                    if store.focusedNodeID == hitNodeID {
                        store.focusedNodeID = orderedSelectedNodeIDs(in: store).first
                    }
                    controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty
                    needsDisplay = true
                    return
                } else {
                    store.selectedNodeIDs.insert(hitNodeID)
                    store.focusedNodeID = hitNodeID
                }
            } else if !store.selectedNodeIDs.contains(hitNodeID) {
                store.selectedNodeIDs = [hitNodeID]
                store.focusedNodeID = hitNodeID
            } else {
                store.focusedNodeID = hitNodeID
            }
            controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty

            // Prepare Dragging Selected Node(s) in Deterministic Visible / Sort Order
            let orderedSelected = orderedSelectedNodeIDs(in: store)
            let movingIDs = orderedSelected.isEmpty ? [hitNodeID] : orderedSelected
            var origins: [String: CGPoint] = [:]
            for id in movingIDs {
                if let r = snapshot.nodeRects[id] {
                    origins[id] = r.origin
                }
            }
            let forceFreeform = event.modifierFlags.contains(.option)
            interaction = .draggingNodes(
                primaryNodeID: hitNodeID,
                movingNodeIDs: movingIDs,
                startWorld: worldPt,
                initialOrigins: origins,
                currentDelta: .zero,
                snapZone: nil,
                forceFreeform: forceFreeform
            )
            syncSelectionViewportOverlays()
            needsDisplay = true
            return
        }

        // 7. MindMapFrame Top Band Fallback Hit-Testing
        if let hitFrame = hitTestFrameHeader(at: worldPt) {
            beginFrameSelectionOrDrag(hitFrame, atWorldPoint: worldPt, clickCount: event.clickCount, in: store)
            return
        }

        // 8. Empty Canvas Click / Double-Click / Shift-Drag Lasso / Drag Pan
        controller?.selectedCrossLinkID = nil
        controller?.selectedFrameID = nil
        if event.clickCount >= 2,
           event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty {
            if store.focusedBranchNodeID != nil {
                leaveFocusedBranch(in: store)
                return
            }
            // Outside a focused branch, double-clicking blank canvas creates a card.
            if let created = store.createNodeInteractive(
                title: "自由卡片",
                parentID: nil,
                x: Double(worldPt.x - 118),
                y: Double(worldPt.y - 42),
                undoActionName: "新建自由卡片"
            ) {
                syncWithStore(store, forceRebuildLayout: true)
                controller?.inlineEditingNodeID = created.id
            }
            return
        }

        if event.modifierFlags.contains(.option) {
            // Option + Blank Drag => Quick Hand Panning (in addition to Space+Drag and 2-finger Trackpad Scroll)
            NSCursor.closedHand.set()
            interaction = .panning(
                startMouse: viewPt,
                startOffset: panOffset,
                lastMouse: viewPt,
                lastTimestamp: CACurrentMediaTime()
            )
        } else {
            // Standard Blank-Canvas Drag => Crisp Blue Marquee Multi-Selection Rectangle!
            let baseSel = isAdditive ? store.selectedNodeIDs : []
            if !isAdditive {
                store.selectedNodeIDs.removeAll()
                store.focusedNodeID = nil
                controller?.hasExplicitCanvasSelection = false
            }
            interaction = .marqueeSelecting(
                startWorld: worldPt,
                currentWorld: worldPt,
                initialSelection: baseSel,
                additive: isAdditive
            )
        }
        syncSelectionViewportOverlays()
        needsDisplay = true
    }

    public override func otherMouseDown(with event: NSEvent) {
        spacebarTapTimestamp = nil
        lastNodeMouseDownID = nil
        guard isCanvasActiveForInput else { return }
        window?.makeFirstResponder(self)
        activeFlight = nil
        inertiaVelocity = .zero
        let viewPt = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
        interaction = .panning(
            startMouse: viewPt,
            startOffset: panOffset,
            lastMouse: viewPt,
            lastTimestamp: CACurrentMediaTime()
        )
    }

    public override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    public override func otherMouseUp(with event: NSEvent) {
        mouseUp(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        spacebarTapTimestamp = nil
        guard let store else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = viewToWorld(viewPt)
        let now = CACurrentMediaTime()

        switch interaction {
        case let .panning(startMouse, startOffset, lastMouse, lastTS):
            NSCursor.closedHand.set()
            let dx = viewPt.x - startMouse.x
            let dy = viewPt.y - startMouse.y
            let dt = max(0.002, now - lastTS)
            let vx = (viewPt.x - lastMouse.x) / CGFloat(dt * 120.0)
            let vy = (viewPt.y - lastMouse.y) / CGFloat(dt * 120.0)
            inertiaVelocity = CGPoint(x: max(-48, min(48, vx)), y: max(-48, min(48, vy)))
            panOffset = CGPoint(x: startOffset.x + dx, y: startOffset.y + dy)
            interaction = .panning(startMouse: startMouse, startOffset: startOffset, lastMouse: viewPt, lastTimestamp: now)
            publishViewportState()
            needsDisplay = true

        case let .marqueeSelecting(startW, _, initialSelection, additive):
            interaction = .marqueeSelecting(
                startWorld: startW,
                currentWorld: worldPt,
                initialSelection: initialSelection,
                additive: additive
            )
            let rect = CGRect(
                x: min(startW.x, worldPt.x),
                y: min(startW.y, worldPt.y),
                width: abs(worldPt.x - startW.x),
                height: abs(worldPt.y - startW.y)
            )
            if rect.width > 2 || rect.height > 2 {
                let hits = snapshot.nodeSpatialIndex.query(marqueeRect: rect)
                let nextSelection = additive ? initialSelection.union(hits) : hits
                if store.selectedNodeIDs != nextSelection {
                    store.selectedNodeIDs = nextSelection
                }
                let nextFocusedID = snapshot.visibleNodes.first { nextSelection.contains($0.id) }?.id
                if store.focusedNodeID != nextFocusedID { store.focusedNodeID = nextFocusedID }
                if controller?.hasExplicitCanvasSelection != !nextSelection.isEmpty {
                    controller?.hasExplicitCanvasSelection = !nextSelection.isEmpty
                }
                syncSelectionViewportOverlays()
            }
            needsDisplay = true

        case .lassoSelecting(var points, let initialSelection, let additive):
            if let last = points.last, hypot(worldPt.x - last.x, worldPt.y - last.y) >= 3.0 / max(0.3, zoomScale) {
                points.append(worldPt)
                interaction = .lassoSelecting(
                    pointsWorld: points, initialSelection: initialSelection, additive: additive
                )
                if points.count >= 3 {
                    let hits = snapshot.nodeSpatialIndex.query(lassoPolygon: points)
                    // Each preview belongs to the current closed polygon. Preserve only
                    // the selection from before the gesture, never intermediate hits.
                    let nextSelection = additive ? initialSelection.union(hits) : hits
                    if store.selectedNodeIDs != nextSelection {
                        store.selectedNodeIDs = nextSelection
                    }
                    let nextFocusedID = snapshot.visibleNodes.first { nextSelection.contains($0.id) }?.id
                    if store.focusedNodeID != nextFocusedID { store.focusedNodeID = nextFocusedID }
                    if controller?.hasExplicitCanvasSelection != !nextSelection.isEmpty {
                        controller?.hasExplicitCanvasSelection = !nextSelection.isEmpty
                    }
                    syncSelectionViewportOverlays()
                }
                needsDisplay = true
            }

        case let .creatingFrame(startW, _):
            interaction = .creatingFrame(startWorld: startW, currentWorld: worldPt)
            needsDisplay = true

        case let .creatingCrossLink(sourceID, _, _):
            let cand = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 8)
            let validTarget = (cand != nil && cand != sourceID) ? cand : nil
            interaction = .creatingCrossLink(sourceNodeID: sourceID, currentWorld: worldPt, hoveredTargetID: validTarget)
            needsDisplay = true

        case let .draggingCrossLinkCurve(linkID, startW, initialOffset, didRecordUndo):
            guard hypot(worldPt.x - startW.x, worldPt.y - startW.y) > 0.5,
                  var link = store.crossLinks.first(where: { $0.id == linkID }) else { break }
            var recorded = didRecordUndo
            if !recorded {
                AexusUndoManager.shared.recordSnapshot(in: store, actionName: "调整关联线曲率")
                recorded = true
                interaction = .draggingCrossLinkCurve(
                    linkID: linkID,
                    startWorld: startW,
                    initialOffset: initialOffset,
                    didRecordUndo: true
                )
            }
            let dx = (worldPt.x - startW.x) * 1.35
            let dy = (worldPt.y - startW.y) * 1.35
            link.controlOffset = CodablePoint(x: Double(initialOffset.x + dx), y: Double(initialOffset.y + dy))
            if let idx = store.crossLinks.firstIndex(where: { $0.id == linkID }) {
                store.crossLinks[idx] = link
            }
            syncWithStore(store)

        case let .draggingFrame(frameID, startW, initialFrameRect, initialMemberOrigins, _):
            let delta = CGSize(width: worldPt.x - startW.x, height: worldPt.y - startW.y)
            interaction = .draggingFrame(
                frameID: frameID,
                startWorld: startW,
                initialFrameRect: initialFrameRect,
                initialMemberOrigins: initialMemberOrigins,
                currentDelta: delta
            )
            syncWithStore(store)

        case let .draggingNodes(primaryID, movingIDs, startW, origins, previousDelta, _, forceFreeform):
            let delta = CGSize(width: worldPt.x - startW.x, height: worldPt.y - startW.y)
            if previousDelta == .zero,
               !MindMapNodeActivationPolicy.isDrag(worldDelta: delta, zoomScale: zoomScale) {
                return
            }
            lastNodeMouseDownID = nil
            let optionHeld = forceFreeform || event.modifierFlags.contains(.option)
            let snap: MindMapDropSnapZone? = optionHeld
                ? nil
                : resolveDropSnapZone(atWorldPoint: worldPt, excluding: Set(movingIDs))
            interaction = .draggingNodes(
                primaryNodeID: primaryID,
                movingNodeIDs: movingIDs,
                startWorld: startW,
                initialOrigins: origins,
                currentDelta: delta,
                snapZone: snap,
                forceFreeform: optionHeld
            )
            syncWithStore(store)

        case .idle:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        defer {
            interaction = .idle
            let viewPt = convert(event.locationInWindow, from: nil)
            updateHoverAndCursor(atWorldPoint: viewToWorld(viewPt))
            if let store { syncWithStore(store) }
        }
        guard let store else { return }

        switch interaction {
        case .panning:
            if hypot(inertiaVelocity.x, inertiaVelocity.y) > 1.2 {
                ensureDisplayTimerRunning()
            } else {
                inertiaVelocity = .zero
                publishViewportState(force: true)
            }

        case .marqueeSelecting:
            syncSelectionViewportOverlays()

        case .lassoSelecting:
            if store.mindMapToolMode == .lasso && !store.selectedNodeIDs.isEmpty {
                store.showToast("套索已选中 \(store.selectedNodeIDs.count) 张卡片")
            }

        case let .creatingFrame(startW, curW):
            let rect = CGRect(
                x: min(startW.x, curW.x),
                y: min(startW.y, curW.y),
                width: abs(curW.x - startW.x),
                height: abs(curW.y - startW.y)
            )
            if rect.width > 36 && rect.height > 36 {
                let enclosed = Array(snapshot.nodeSpatialIndex.query(marqueeRect: rect))
                if enclosed.isEmpty && store.focusedBranchNodeID != nil {
                    store.showToast("分支聚焦模式下请框选至少一张分支内卡片建立分组框")
                    store.mindMapToolMode = .select
                } else {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图分组框")
                    store.createFrame(title: "知识分组", nodeIDs: enclosed, colorIndex: store.activeColorIndex, explicitRect: rect)
                    store.mindMapToolMode = .select
                }
            }

        case let .creatingCrossLink(sourceID, _, hoveredTargetID):
            if let targetID = hoveredTargetID, targetID != sourceID {
                AexusUndoManager.shared.recordSnapshot(in: store, actionName: "新建跨节点关联线")
                store.createCrossLink(sourceNodeID: sourceID, targetNodeID: targetID, label: "", style: .dashed)
                if store.mindMapToolMode == .connectLink {
                    store.mindMapToolMode = .select
                }
            }

        case let .draggingCrossLinkCurve(linkID, _, initialOffset, didRecordUndo):
            if didRecordUndo, let updated = store.crossLinks.first(where: { $0.id == linkID }) {
                if let ss = store.activeStudySet {
                    try? store.database.upsertCrossLink(updated)
                    store.crossLinks = store.database.listCrossLinks(studySetID: ss.id)
                    store.contentMutationRevision &+= 1
                    store.layoutRefreshTrigger = UUID()
                }
            } else if let idx = store.crossLinks.firstIndex(where: { $0.id == linkID }) {
                store.crossLinks[idx].controlOffset = CodablePoint(initialOffset)
            }

        case let .draggingFrame(frameID, _, _, _, delta):
            if hypot(delta.width, delta.height) > 2 {
                store.translateFrameAndMembers(frameID: frameID, delta: delta)
            }

        case let .draggingNodes(primaryID, movingIDs, _, initialOrigins, delta, snapZone, forceFreeform):
            if !MindMapNodeActivationPolicy.isDrag(worldDelta: delta, zoomScale: zoomScale) {
                // A completed plain single-card click follows its source only
                // through the shared direction-aware automatic linkage path.
                if store.selectedNodeIDs.count == 1,
                   event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty {
                    store.syncReaderToNodeSourceGently(primaryID)
                }
                syncSelectionViewportOverlays()
                break
            }
            if let snap = snapZone {
                switch snap {
                case let .mergeInto(targetID):
                    let safeSources = movingIDs.filter {
                        $0 != targetID && !AdvancedMindMapLayoutEngine.isDescendant(targetID, of: $0, in: store.nodes)
                    }
                    guard !safeSources.isEmpty else { break }
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "合并卡片")
                    store.mergeNodes(sourceIDs: safeSources, intoTargetID: targetID)

                case let .attachAsChild(parentID):
                    let movingRoots = MindMapNodeActivationPolicy.hierarchyMovingRoots(
                        orderedNodeIDs: movingIDs, nodes: store.nodes
                    )
                    guard !movingRoots.isEmpty else { break }
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "挂载为子卡片")
                    for nid in movingRoots where nid != parentID {
                        store.reparentNode(nodeID: nid, newParentID: parentID)
                    }
                    store.showToast("已挂为子卡片")

                case let .insertSiblingBefore(targetID, parentID, fallbackIndex):
                    let orderedMoving = MindMapNodeActivationPolicy.hierarchyMovingRoots(
                        orderedNodeIDs: movingIDs.contains(primaryID) ? movingIDs : [primaryID],
                        nodes: store.nodes
                    )
                    guard !orderedMoving.isEmpty else { break }
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "调整同级卡片顺序")
                    for nid in orderedMoving where nid != targetID && nid != parentID {
                        let liveTargetIndex = currentSiblingIndex(of: targetID, parentID: parentID, in: store) ?? fallbackIndex
                        store.reparentNode(nodeID: nid, newParentID: parentID, insertIndex: liveTargetIndex)
                    }

                case let .insertSiblingAfter(targetID, parentID, fallbackIndex):
                    let orderedMoving = MindMapNodeActivationPolicy.hierarchyMovingRoots(
                        orderedNodeIDs: movingIDs.contains(primaryID) ? movingIDs : [primaryID],
                        nodes: store.nodes
                    )
                    guard !orderedMoving.isEmpty else { break }
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "调整同级卡片顺序")
                    var anchorID = targetID
                    for nid in orderedMoving where nid != targetID && nid != parentID {
                        let liveInsertIndex = currentSiblingIndex(of: anchorID, parentID: parentID, in: store).map { $0 + 1 } ?? fallbackIndex
                        store.reparentNode(nodeID: nid, newParentID: parentID, insertIndex: liveInsertIndex)
                        if currentSiblingIndex(of: nid, parentID: parentID, in: store) != nil {
                            anchorID = nid
                        }
                    }

                case let .linkTo(targetID):
                    let sources = movingIDs.filter { $0 != targetID }
                    guard !sources.isEmpty else { break }
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "建立卡片关联")
                    for nid in sources {
                        store.createCrossLink(sourceNodeID: nid, targetNodeID: targetID, label: "", style: .dashed)
                    }
                    store.showToast("已建立卡片关联")
                }
            } else if forceFreeform || snapshot.layoutStyle == .freeform {
                var newPositions: [String: CGPoint] = [:]
                for (nid, orig) in initialOrigins {
                    newPositions[nid] = CGPoint(x: orig.x + delta.width, y: orig.y + delta.height)
                }
                store.commitNodePositions(newPositions, switchToFreeformIfNeeded: forceFreeform)
            } else if hypot(delta.width, delta.height) > 26 {
                // Aexus Reader: Dragging card onto blank canvas detaches child to independent root card (or reorders root)!
                let baseOrigin = initialOrigins[primaryID] ?? snapshot.nodeRects[primaryID]?.origin ?? .zero
                let dropPt = CGPoint(x: baseOrigin.x + delta.width, y: baseOrigin.y + delta.height)
                store.detachNodesToBlankCanvas(
                    movingIDs,
                    dropWorldPoint: dropPt,
                    currentNodeRects: snapshot.nodeRects
                )
            }

        case .idle:
            break
        }
    }

    // MARK: - 3-Zone Drag & Drop Snap Resolver

    private func resolveDropSnapZone(atWorldPoint pt: CGPoint, excluding movingSet: Set<String>) -> MindMapDropSnapZone? {
        // Prevent dropping onto any descendant of a moving node
        var forbidden = movingSet
        func collectDesc(_ id: String) {
            for c in snapshot.childIDsByParent[id] ?? [] where !forbidden.contains(c) {
                forbidden.insert(c)
                collectDesc(c)
            }
        }
        for m in movingSet { collectDesc(m) }

        let candidates = snapshot.nodeSpatialIndex.hitTest(point: pt, slop: 18)
        guard let hit = candidates.first(where: { !forbidden.contains($0.id) }),
              let rect = snapshot.nodeRects[hit.id],
              let targetNode = snapshot.nodeByID[hit.id] else {
            return nil
        }

        // Command-drag onto a target card resolves to Link (`#link` CrossLink).
        if NSEvent.modifierFlags.contains(.command) {
            return .linkTo(targetID: targetNode.id)
        }

        // Sibling order follows the layout's cross axis: top/bottom for a
        // rightward tree, left/right for a downward tree.
        // Scoped roots cannot gain siblings outside the current child map or focused branch.
        let isScopedSubtreeRoot = ((store?.activeChildMindMapOwnerID != nil) && (targetNode.id == store?.activeChildMindMapOwnerID))
            || ((store?.focusedBranchNodeID != nil) && (targetNode.id == store?.focusedBranchNodeID))
        let isDownwardTree = snapshot.layoutStyle == .treeDown
        let siblingBand: CGFloat = 15
        let isBefore = isDownwardTree ? pt.x < rect.minX + siblingBand : pt.y < rect.minY + siblingBand
        let isAfter = isDownwardTree ? pt.x > rect.maxX - siblingBand : pt.y > rect.maxY - siblingBand
        if !isScopedSubtreeRoot && isBefore {
            let siblings = (targetNode.parentID.flatMap { snapshot.childIDsByParent[$0] })
                ?? snapshot.visibleNodes.filter { $0.parentID == nil }.map(\.id)
            let idx = siblings.firstIndex(of: targetNode.id) ?? 0
            return .insertSiblingBefore(targetID: targetNode.id, parentID: targetNode.parentID, insertIndex: idx)
        }
        if !isScopedSubtreeRoot && isAfter {
            let siblings = (targetNode.parentID.flatMap { snapshot.childIDsByParent[$0] })
                ?? snapshot.visibleNodes.filter { $0.parentID == nil }.map(\.id)
            let idx = (siblings.firstIndex(of: targetNode.id) ?? 0) + 1
            return .insertSiblingAfter(targetID: targetNode.id, parentID: targetNode.parentID, insertIndex: idx)
        }

        // Merge occupies the leading 42% along the growth axis; child attachment
        // occupies the remaining 58%, matching the layout-aware drop preview.
        let relativeGrowthPosition = isDownwardTree
            ? (pt.y - rect.minY) / max(1, rect.height)
            : (pt.x - rect.minX) / max(1, rect.width)
        if relativeGrowthPosition <= 0.42 {
            return .mergeInto(targetID: targetNode.id)
        } else {
            return .attachAsChild(parentID: targetNode.id)
        }
    }

    // MARK: - CrossLink & Frame Hit-Testing + Bidirectional Jump

    private func hitTestCrossLink(at worldPt: CGPoint) -> MindMapResolvedCrossLink? {
        let tolerance = 8.0 / max(0.4, zoomScale)
        for rl in snapshot.resolvedCrossLinks.reversed() {
            if rl.labelPillRect.insetBy(dx: -6, dy: -6).contains(worldPt) {
                return rl
            }
            guard rl.boundingBox.insetBy(dx: -tolerance, dy: -tolerance).contains(worldPt) else { continue }
            // Match the rendered cubic continuously; sparse point samples leave
            // long visible stretches of a link impossible to select.
            let curve = CGMutablePath()
            curve.move(to: rl.start)
            curve.addCurve(to: rl.end, control1: rl.control1, control2: rl.control2)
            let hitRegion = curve.copy(
                strokingWithWidth: tolerance * 2,
                lineCap: .round, lineJoin: .round, miterLimit: 2
            )
            if hitRegion.contains(worldPt) { return rl }
        }
        return nil
    }

    private func hitTestFrameHeaderPill(at worldPt: CGPoint) -> MindMapResolvedFrame? {
        for rf in snapshot.resolvedFrames.reversed() {
            if rf.headerRect.insetBy(dx: -3, dy: -3).contains(worldPt) {
                return rf
            }
        }
        return nil
    }

    private func hitTestFrameHeader(at worldPt: CGPoint) -> MindMapResolvedFrame? {
        for rf in snapshot.resolvedFrames.reversed() {
            let band = CGRect(x: rf.worldRect.minX, y: rf.worldRect.minY, width: rf.worldRect.width, height: 34)
            if band.contains(worldPt) {
                return rf
            }
        }
        return nil
    }

    private func beginFrameSelectionOrDrag(
        _ hitFrame: MindMapResolvedFrame,
        atWorldPoint worldPt: CGPoint,
        clickCount: Int,
        in store: AexusWorkspaceStore
    ) {
        controller?.selectedFrameID = hitFrame.id
        controller?.selectedCrossLinkID = nil
        store.selectedNodeIDs.removeAll()
        if clickCount >= 2 {
            controller?.inlineEditingFrameID = hitFrame.id
        } else {
            var memberOrigins: [String: CGPoint] = [:]
            for nid in hitFrame.frame.nodeIDs {
                if let r = snapshot.nodeRects[nid] {
                    memberOrigins[nid] = r.origin
                }
            }
            interaction = .draggingFrame(
                frameID: hitFrame.id,
                startWorld: worldPt,
                initialFrameRect: hitFrame.worldRect,
                initialMemberOrigins: memberOrigins,
                currentDelta: .zero
            )
        }
        needsDisplay = true
    }

    private func performBidirectionalCrossLinkJump(_ rl: MindMapResolvedCrossLink) {
        guard let store else { return }
        let viewportCenterWorld = viewToWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        let srcRect = snapshot.nodeRects[rl.link.sourceNodeID] ?? .zero
        let dstRect = snapshot.nodeRects[rl.link.targetNodeID] ?? .zero
        let distToSrc = hypot(viewportCenterWorld.x - srcRect.midX, viewportCenterWorld.y - srcRect.midY)
        let distToDst = hypot(viewportCenterWorld.x - dstRect.midX, viewportCenterWorld.y - dstRect.midY)

        // Jump to whichever endpoint is farther from current focus/viewport center!
        let destinationID: String
        if store.focusedNodeID == rl.link.targetNodeID {
            destinationID = rl.link.sourceNodeID
        } else if store.focusedNodeID == rl.link.sourceNodeID {
            destinationID = rl.link.targetNodeID
        } else {
            destinationID = distToDst >= distToSrc ? rl.link.targetNodeID : rl.link.sourceNodeID
        }

        let validNodeIDs = Set(store.nodes.map(\.id))
        guard validNodeIDs.contains(destinationID) else { return }
        store.focusedNodeID = destinationID
        store.selectedNodeIDs = [destinationID]
        store.syncReaderToNodeSourceGently(destinationID)
        flyToNode(destinationID, triggerPulse: true)
    }

    private func orderedSelectedNodeIDs(in store: AexusWorkspaceStore) -> [String] {
        guard !store.selectedNodeIDs.isEmpty else { return [] }
        var ordered = snapshot.visibleNodes.map(\.id).filter { store.selectedNodeIDs.contains($0) }
        let seen = Set(ordered)
        if seen.count < store.selectedNodeIDs.count {
            let remaining = store.nodes
                .filter { store.selectedNodeIDs.contains($0.id) && !seen.contains($0.id) }
                .sorted {
                    if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.id < $1.id
                }
                .map(\.id)
            ordered.append(contentsOf: remaining)
        }
        return ordered
    }

    // Shared by keyboard, context-menu and floating/rail sibling creation.
    func currentSiblingIndex(of nodeID: String, parentID: String?, in store: AexusWorkspaceStore) -> Int? {
        let parentNode = parentID.flatMap { pid in store.nodes.first(where: { $0.id == pid }) }
        let targetOwnerID: String?
        if let p = parentNode {
            targetOwnerID = p.hasChildMindMap ? p.id : p.childMindMapOwnerID
        } else {
            targetOwnerID = store.activeChildMindMapOwnerID
        }
        let siblings = store.nodes
            .filter { $0.parentID == parentID && $0.childMindMapOwnerID == targetOwnerID }
            .sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id < $1.id
            }
        return siblings.firstIndex(where: { $0.id == nodeID })
    }

    private func leaveFocusedBranch(in store: AexusWorkspaceStore) {
        guard let focusID = store.focusedBranchNodeID else { return }
        store.focusedBranchNodeID = nil
        store.focusedNodeID = focusID
        store.selectedNodeIDs = [focusID]
        controller?.hasExplicitCanvasSelection = true
        controller?.inlineEditingNodeID = nil
        interaction = .idle
        lastNodeMouseDownID = nil
        syncWithStore(store)
    }

    // MARK: - Keyboard Shortcuts (`Tab`, `Return`, `Space`, `⌘M`, `⌥⌘G`, `⇧⌘J`, `⌘.`, `⌥⌘I`, `⌘0`, Arrows)

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        lastNodeMouseDownID = nil
        spacebarTapTimestamp = nil
        needsDisplay = true
        let viewPt = convert(event.locationInWindow, from: nil)
        updateHoverAndCursor(atWorldPoint: viewToWorld(viewPt))
    }

    public override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, isSpacebarPressed {
            let tapTimestamp = spacebarTapTimestamp
            isSpacebarPressed = false
            spacebarTapTimestamp = nil
            // A short, unused Space tap folds a branch. Starting a pan, scrolling,
            // repeating the key or adding a modifier cancels this pending action.
            if let tapTimestamp,
               event.timestamp >= tapTimestamp, event.timestamp - tapTimestamp <= 0.35,
               event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
               isCanvasActiveForInput, let store {
                let candidates: [String] = !store.selectedNodeIDs.isEmpty
                    ? snapshot.visibleNodes.map(\.id).filter { store.selectedNodeIDs.contains($0) }
                    : (store.focusedNodeID.map { [$0] } ?? [])
                let foldable = candidates.filter { id in
                    snapshot.nodeByID[id] != nil
                        && (!(snapshot.childIDsByParent[id] ?? []).isEmpty
                            || (snapshot.hiddenDescendantCounts[id] ?? 0) > 0)
                }
                if !foldable.isEmpty {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
                    for id in foldable {
                        store.toggleNodeCollapse(id)
                    }
                }
            }
            needsDisplay = true
            let viewPt = convert(event.locationInWindow, from: nil)
            updateHoverAndCursor(atWorldPoint: viewToWorld(viewPt))
            return
        }
        super.keyUp(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        guard isCanvasActiveForInput, let store else {
            isSpacebarPressed = false
            if window?.firstResponder === self {
                window?.makeFirstResponder(nil)
            }
            super.keyDown(with: event)
            return
        }
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let opt = event.modifierFlags.contains(.option)
        let ctrl = event.modifierFlags.contains(.control)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode != 49 { spacebarTapTimestamp = nil }

        // Space begins hand panning immediately; folding is deferred until an
        // unmodified short tap is released without any pointer interaction.
        if event.keyCode == 49 && !cmd && !shift && !opt && !ctrl {
            lastNodeMouseDownID = nil
            if event.isARepeat {
                spacebarTapTimestamp = nil
            } else if !isSpacebarPressed {
                if case .idle = interaction {
                    spacebarTapTimestamp = event.timestamp
                } else {
                    spacebarTapTimestamp = nil
                }
            }
            isSpacebarPressed = true
            needsDisplay = true
            NSCursor.openHand.set()
            return
        }

        // Escape: Exit tool mode / clear selection / exit focus
        if event.keyCode == 53 && !cmd && !shift && !opt && !ctrl {
            if store.mindMapToolMode != .select {
                store.mindMapToolMode = .select
            } else if store.focusedBranchNodeID != nil {
                store.focusedBranchNodeID = nil
            } else {
                store.selectedNodeIDs.removeAll()
                controller?.selectedCrossLinkID = nil
                controller?.selectedFrameID = nil
            }
            needsDisplay = true
            return
        }

        // Tab / Shift+Tab: Create Child Card or Outdent
        if event.keyCode == 48 && !cmd && !opt && !ctrl {
            let visibleNodeIDs = Set(snapshot.visibleNodes.map(\.id))
            let validFocusedID = store.focusedNodeID.flatMap { visibleNodeIDs.contains($0) ? $0 : nil }
            if shift {
                if let fid = validFocusedID,
                   let cur = store.nodes.first(where: { $0.id == fid }),
                   let pid = cur.parentID,
                   pid != store.activeChildMindMapOwnerID,
                   pid != store.focusedBranchNodeID,
                   let parent = store.nodes.first(where: { $0.id == pid }) {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "提升卡片层级")
                    let insertIdx = currentSiblingIndex(of: parent.id, parentID: parent.parentID, in: store).map { $0 + 1 }
                    store.reparentNode(nodeID: fid, newParentID: parent.parentID, insertIndex: insertIdx)
                }
            } else if let fid = validFocusedID {
                if let created = store.createNodeInteractive(title: "新建子卡片", parentID: fid, undoActionName: "新建子卡片") {
                    syncWithStore(store, forceRebuildLayout: true)
                    controller?.beginInlineEditingNode(created.id)
                }
            } else {
                store.sanitizeSelectionToVisibleScope()
            }
            return
        }

        // Return / Enter: Create Sibling Card (⌘Return or Sub-MindMap Root => Child Card)
        if (event.keyCode == 36 || event.keyCode == 76) && !shift && !opt && !ctrl {
            if let fid = store.focusedNodeID, let current = snapshot.nodeByID[fid] {
                let isScopedSubtreeRoot = (current.id == store.activeChildMindMapOwnerID) || (current.id == store.focusedBranchNodeID)
                let createAsChild = cmd || isScopedSubtreeRoot
                let targetParent = createAsChild ? fid : current.parentID
                let siblingInsertIndex: Int? = createAsChild ? nil
                    : currentSiblingIndex(of: fid, parentID: current.parentID, in: store).map { $0 + 1 }
                if let created = store.createNodeInteractive(
                    title: createAsChild ? "新建子卡片" : "新建同级卡片",
                    parentID: targetParent,
                    undoActionName: "新建卡片"
                ) {
                    if let siblingInsertIndex {
                        store.reparentNode(nodeID: created.id, newParentID: targetParent, insertIndex: siblingInsertIndex)
                    }
                    syncWithStore(store, forceRebuildLayout: true)
                    controller?.beginInlineEditingNode(created.id)
                }
            } else {
                let centerW = viewToWorld(CGPoint(x: bounds.midX - 118, y: bounds.midY - 42))
                if let created = store.createNodeInteractive(
                    title: "核心卡片",
                    parentID: nil,
                    x: Double(centerW.x),
                    y: Double(centerW.y),
                    undoActionName: "新建卡片"
                ) {
                    syncWithStore(store, forceRebuildLayout: true)
                    controller?.beginInlineEditingNode(created.id)
                }
            }
            return
        }

        // Delete / Backspace (keyCode 51 / 117)
        if (event.keyCode == 51 || event.keyCode == 117) && !opt && !ctrl {
            if let linkID = controller?.selectedCrossLinkID {
                store.deleteCrossLink(id: linkID)
                controller?.selectedCrossLinkID = nil
                return
            }
            if let frameID = controller?.selectedFrameID {
                store.deleteFrame(id: frameID)
                controller?.selectedFrameID = nil
                return
            }
            let visibleSelected = store.selectedNodeIDs.intersection(Set(snapshot.visibleNodes.map(\.id)))
            if !visibleSelected.isEmpty {
                AexusUndoManager.shared.recordSnapshot(in: store, actionName: "删除卡片")
                store.deleteNodes(ids: visibleSelected)
                return
            } else if !store.selectedNodeIDs.isEmpty {
                store.sanitizeSelectionToVisibleScope()
                return
            }
        }

        // Command Shortcuts (strict modifier disambiguation: never hijack plain `⌘F` / `⌘G` / `⌘I`)
        if cmd && !ctrl {
            switch chars {
            case "c" where !shift && !opt:
                copy(nil)
                return
            case "x" where !shift && !opt:
                cut(nil)
                return
            case "v" where !shift && !opt:
                if window?.firstResponder === self {
                    paste(nil)
                    return
                }
            case "z" where !opt:
                if shift {
                    AexusUndoManager.shared.redo(in: store)
                } else {
                    AexusUndoManager.shared.undo(in: store)
                }
                syncWithStore(store)
                return
            case "0" where !shift && !opt:
                fitWorldBoundsInViewport(animated: true)
                return
            case "=" where !opt, "+" where !opt:
                zoomAroundViewportCenter(factor: 1.22)
                return
            case "-" where !opt:
                zoomAroundViewportCenter(factor: 1.0 / 1.22)
                return
            case "a" where !shift && !opt:
                let allIDs = Set(snapshot.visibleNodes.map(\.id))
                store.selectedNodeIDs = allIDs
                needsDisplay = true
                return
            case "m" where !shift && !opt:
                let ordered = orderedSelectedNodeIDs(in: store)
                if ordered.count >= 2,
                   let plan = AdvancedMindMapLayoutEngine.resolveSafeMergePlan(
                       selectedIDs: ordered,
                       preferredTargetID: store.focusedNodeID,
                       in: store.nodes
                   ),
                   !plan.sourceIDs.isEmpty {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "合并卡片")
                    store.mergeNodes(sourceIDs: plan.sourceIDs, intoTargetID: plan.targetID)
                } else {
                    store.showToast("请按住 ⌘/⇧ 选中至少 2 张卡片再合并")
                }
                return
            case "g" where opt && !shift:
                let memberIDs = !store.selectedNodeIDs.isEmpty
                    ? Array(store.selectedNodeIDs)
                    : (store.focusedNodeID.map { [$0] } ?? [])
                if !memberIDs.isEmpty {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图分组框")
                    store.createFrame(title: "知识分组", nodeIDs: memberIDs, colorIndex: store.activeColorIndex)
                }
                return
            case "j" where shift && !opt:
                if let fid = store.focusedNodeID {
                    store.focusedBranchNodeID = (store.focusedBranchNodeID == fid) ? nil : fid
                    fitWorldBoundsInViewport(animated: true)
                }
                return
            case "." where !shift && !opt:
                if let fid = store.focusedNodeID {
                    AexusUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
                    store.toggleNodeCollapse(fid)
                }
                return
            case "l" where !shift && !opt:
                if let fid = store.focusedNodeID {
                    store.jumpToPDFSource(ofNodeID: fid)
                }
                return
            case "i" where opt && !shift:
                if let fid = store.focusedNodeID {
                    if store.isCardInspectorOpen {
                        store.isCardInspectorOpen = false
                    } else {
                        store.editingNodeID = fid
                        store.isCardInspectorOpen = true
                    }
                }
                return
            default:
                break
            }
        }

        // Only plain arrows navigate the tree; modified arrows belong to
        // structural commands or the surrounding macOS responder chain.
        if !cmd && !shift && !opt && !ctrl,
           let fid = store.focusedNodeID, let node = snapshot.nodeByID[fid] {
            switch event.keyCode {
            case 123: // Left -> Parent
                if let pid = node.parentID, snapshot.nodeByID[pid] != nil {
                    store.focusedNodeID = pid
                    store.selectedNodeIDs = [pid]
                    store.syncReaderToNodeSourceGently(pid)
                    flyToNode(pid, triggerPulse: false)
                    return
                }
            case 124: // Right -> First Child
                if let firstKid = snapshot.childIDsByParent[fid]?.first {
                    store.focusedNodeID = firstKid
                    store.selectedNodeIDs = [firstKid]
                    store.syncReaderToNodeSourceGently(firstKid)
                    flyToNode(firstKid, triggerPulse: false)
                    return
                }
            case 126, 125: // Up (126) / Down (125) -> Sibling
                let sibs = (node.parentID.flatMap { snapshot.childIDsByParent[$0] })
                    ?? snapshot.visibleNodes.filter { $0.parentID == nil }.map(\.id)
                if let idx = sibs.firstIndex(of: fid) {
                    let nextIdx = event.keyCode == 126 ? max(0, idx - 1) : min(sibs.count - 1, idx + 1)
                    let nextID = sibs[nextIdx]
                    store.focusedNodeID = nextID
                    store.selectedNodeIDs = [nextID]
                    if nextID != fid { store.syncReaderToNodeSourceGently(nextID) }
                    flyToNode(nextID, triggerPulse: false)
                    return
                }
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Aexus Reader Custom Right-Click Context Popover (Zero Native NSMenu)

    private func dismissContextPopover() {
        if let existing = activeContextPopover {
            existing.performClose(nil)
            activeContextPopover = nil
        }
    }

    private func presentContextPopover(sections: [ReaderPopoverMenuSection], at viewPt: CGPoint, palette: AexusThemePalette) {
        dismissContextPopover()
        guard !sections.isEmpty, window != nil else { return }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let panel = ReaderCustomPopoverMenuPanel(
            sections: sections,
            palette: palette,
            minWidth: 210,
            maxWidth: 280,
            maxHeight: 460,
            onDismiss: { [weak self, weak popover] in
                popover?.performClose(nil)
                if self?.activeContextPopover === popover {
                    self?.activeContextPopover = nil
                }
            }
        )
        let hostingController = NSHostingController(rootView: panel)
        popover.contentViewController = hostingController
        activeContextPopover = popover

        let anchorRect = NSRect(x: viewPt.x, y: viewPt.y, width: 1, height: 1)
        popover.show(relativeTo: anchorRect, of: self, preferredEdge: .maxY)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard isCanvasActiveForInput, let store else {
            dismissContextPopover()
            return
        }
        let viewPt = convert(event.locationInWindow, from: nil)
        let worldPt = viewToWorld(viewPt)
        let palette = AexusTokens.palette(for: store.theme)

        if let hitLink = hitTestCrossLink(at: worldPt) {
            controller?.selectedCrossLinkID = hitLink.id
            needsDisplay = true
            let linkID = hitLink.id
            let sections: [ReaderPopoverMenuSection] = [
                ReaderPopoverMenuSection(items: [
                    ReaderPopoverMenuItem(
                        title: "编辑关联线标签与样式…",
                        iconKind: .renamePencil,
                        action: { [weak self] in
                            self?.controller?.inlineEditingCrossLinkID = linkID
                        }
                    ),
                    ReaderPopoverMenuItem(
                        title: "双向跳转至对端卡片",
                        iconKind: .mindMapCrossLinkArc,
                        action: { [weak self] in
                            guard let self,
                                  let rl = self.snapshot.resolvedCrossLinks.first(where: { $0.id == linkID }) else { return }
                            self.performBidirectionalCrossLinkJump(rl)
                        }
                    ),
                ]),
                ReaderPopoverMenuSection(items: [
                    ReaderPopoverMenuItem(
                        title: "删除关联线",
                        iconKind: .libraryTrash,
                        isDestructive: true,
                        action: { [weak self] in
                            self?.store?.deleteCrossLink(id: linkID)
                            self?.controller?.selectedCrossLinkID = nil
                        }
                    ),
                ]),
            ]
            presentContextPopover(sections: sections, at: viewPt, palette: palette)
            return
        }

        if let hitFrame = hitTestFrameHeaderPill(at: worldPt) {
            controller?.selectedFrameID = hitFrame.id
            needsDisplay = true
            presentContextPopover(
                sections: makeFrameContextSections(frameID: hitFrame.id),
                at: viewPt,
                palette: palette
            )
            return
        }

        if let hitNodeID = snapshot.nodeSpatialIndex.topmostHit(at: worldPt, slop: 4) {
            let didChangeSelection = !store.selectedNodeIDs.contains(hitNodeID)
            if didChangeSelection {
                store.selectedNodeIDs = [hitNodeID]
            }
            store.focusedNodeID = hitNodeID
            if didChangeSelection, store.selectedNodeIDs.count == 1 {
                store.syncReaderToNodeSourceGently(hitNodeID)
            }
            window?.makeFirstResponder(self)
            needsDisplay = true

            var clipboardItems: [ReaderPopoverMenuItem] = [
                ReaderPopoverMenuItem(
                    title: "复制卡片及分支",
                    shortcut: "⌘C",
                    iconKind: .copyClip,
                    action: { [weak self] in self?.copy(nil) }
                ),
                ReaderPopoverMenuItem(
                    title: "剪切卡片及分支",
                    shortcut: "⌘X",
                    systemImage: "scissors",
                    action: { [weak self] in self?.cut(nil) }
                ),
            ]
            if MindMapCanvasClipboard.canPaste {
                clipboardItems.append(
                    ReaderPopoverMenuItem(
                        title: "粘贴为子卡片",
                        shortcut: "⌘V",
                        iconKind: .plus,
                        action: { [weak self] in self?.paste(nil) }
                    )
                )
            }

            var editItems: [ReaderPopoverMenuItem] = [
                ReaderPopoverMenuItem(
                    title: "新建子卡片",
                    shortcut: "Tab",
                    iconKind: .mindMapAddChild,
                    action: { [weak self] in self?.addChildNode(parentID: hitNodeID) }
                ),
                ReaderPopoverMenuItem(
                    title: "新建同级卡片",
                    shortcut: "Return",
                    iconKind: .mindMapAddSibling,
                    action: { [weak self] in self?.addSiblingNode(relativeTo: hitNodeID) }
                ),
                ReaderPopoverMenuItem(
                    title: "编辑卡片内容 / 打开检查器…",
                    iconKind: .renamePencil,
                    action: { [weak self] in self?.openCardInspector(nodeID: hitNodeID) }
                ),
            ]
            if let node = snapshot.nodeByID[hitNodeID],
               node.documentID != nil || node.excerptID != nil || !node.mergedExcerptIDs.isEmpty {
                editItems.append(
                    ReaderPopoverMenuItem(
                        title: "回到原文",
                        shortcut: "⌘L",
                        iconKind: .excerptJumpSource,
                        action: { [weak self] in self?.store?.jumpToPDFSource(ofNodeID: hitNodeID) }
                    )
                )
            }

            var organizeItems: [ReaderPopoverMenuItem] = []
            if store.selectedNodeIDs.count >= 2 {
                let count = store.selectedNodeIDs.count
                organizeItems.append(
                    ReaderPopoverMenuItem(
                        title: "合并选中的 \(count) 张卡片到此卡",
                        shortcut: "⌘M",
                        iconKind: .excerptMergeIntoCard,
                        action: { [weak self] in self?.mergeSelectedNodes(into: hitNodeID) }
                    )
                )
            }
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: "用选中卡片建立脑图框",
                    shortcut: "⌥⌘G",
                    iconKind: .mindMapSummaryFrame,
                    action: { [weak self] in self?.createFrameFromSelection() }
                )
            )
            let focusTitle = (store.focusedBranchNodeID == hitNodeID) ? "退出当前分支聚焦" : "设为焦点分支"
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: focusTitle,
                    shortcut: "⇧⌘J",
                    iconKind: .mindMapFocusTarget,
                    action: { [weak self] in
                        guard let self, let store = self.store else { return }
                        store.focusedBranchNodeID = (store.focusedBranchNodeID == hitNodeID) ? nil : hitNodeID
                        self.fitWorldBoundsInViewport(animated: true)
                    }
                )
            )
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: "下钻 / 转为独立子脑图",
                    iconKind: .mindMapChildMapPortal,
                    action: { [weak self] in self?.store?.enterChildMindMap(ownerNodeID: hitNodeID) }
                )
            )
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: "折叠 / 展开子分支",
                    shortcut: "Space",
                    iconKind: .chevronRight,
                    action: { [weak self] in
                        guard let self, let store = self.store else { return }
                        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "折叠/展开分支")
                        store.toggleNodeCollapse(hitNodeID)
                    }
                )
            )

            let activeColorIndex = snapshot.nodeByID[hitNodeID]?.colorIndex
            let colorChildren: [ReaderPopoverMenuSection] = [
                ReaderPopoverMenuSection(
                    items: AexusTokens.highlightPalette.map { swatch in
                        ReaderPopoverMenuItem(
                            title: "\(swatch.index + 1). \(swatch.name)",
                            swatchHex: swatch.hex,
                            isSelected: activeColorIndex == swatch.index,
                            action: { [weak self] in
                                guard let self, let store = self.store else { return }
                                store.batchColorNodes(store.selectedNodeIDs, colorIndex: swatch.index)
                                self.syncWithStore(store)
                            }
                        )
                    }
                )
            ]
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: "设置 16 色高亮标签",
                    iconKind: .colorPalette,
                    children: colorChildren
                )
            )

            let inDeck = store.areNodesInReviewDeck(Array(store.selectedNodeIDs))
            let reviewTitle = inDeck ? "从复习卡片组移出" : ReaderStrings.MindMap.addToReview
            organizeItems.append(
                ReaderPopoverMenuItem(
                    title: reviewTitle,
                    iconKind: .libraryReview,
                    action: { [weak self] in
                        guard let self, let store = self.store else { return }
                        store.toggleNodesInReviewDeck(Array(store.selectedNodeIDs))
                    }
                )
            )

            let sections: [ReaderPopoverMenuSection] = [
                ReaderPopoverMenuSection(items: clipboardItems),
                ReaderPopoverMenuSection(items: editItems),
                ReaderPopoverMenuSection(items: organizeItems),
                ReaderPopoverMenuSection(items: [
                    ReaderPopoverMenuItem(
                        title: ReaderStrings.MindMap.deleteCard,
                        iconKind: .libraryTrash,
                        isDestructive: true,
                        action: { [weak self] in self?.deleteSelectedVisibleNodes() }
                    ),
                ]),
            ]
            presentContextPopover(sections: sections, at: viewPt, palette: palette)
            return
        }

        if let hitFrame = hitTestFrameHeader(at: worldPt) {
            controller?.selectedFrameID = hitFrame.id
            presentContextPopover(
                sections: makeFrameContextSections(frameID: hitFrame.id),
                at: viewPt,
                palette: palette
            )
            return
        }

        // Empty Canvas Menu
        var sections: [ReaderPopoverMenuSection] = []
        if MindMapCanvasClipboard.canPaste {
            sections.append(
                ReaderPopoverMenuSection(items: [
                    ReaderPopoverMenuItem(
                        title: "粘贴卡片 / 文本",
                        shortcut: "⌘V",
                        iconKind: .copyClip,
                        action: { [weak self] in
                            guard let self, let store = self.store else { return }
                            MindMapCanvasClipboard.paste(in: store, at: worldPt)
                            self.syncWithStore(store, forceRebuildLayout: true)
                            self.controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty
                            self.window?.makeFirstResponder(self)
                            self.needsDisplay = true
                        }
                    ),
                ])
            )
        }

        let layoutChildren: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(
                items: MindMapLayoutStyle.allCases.map { style in
                    ReaderPopoverMenuItem(
                        title: style.displayTitle,
                        isSelected: snapshot.layoutStyle == style,
                        action: { [weak self] in
                            self?.store?.applyCanvasLayoutStyle(style)
                            self?.fitWorldBoundsInViewport(animated: true)
                        }
                    )
                }
            )
        ]

        sections.append(
            ReaderPopoverMenuSection(items: [
                ReaderPopoverMenuItem(
                    title: "在此处新建自由卡片",
                    iconKind: .plus,
                    action: { [weak self] in
                        guard let self, let store = self.store else { return }
                        if let created = store.createNodeInteractive(
                            title: "自由卡片",
                            parentID: nil,
                            x: Double(worldPt.x),
                            y: Double(worldPt.y),
                            undoActionName: "新建自由卡片"
                        ) {
                            self.syncWithStore(store, forceRebuildLayout: true)
                            self.controller?.inlineEditingNodeID = created.id
                        }
                    }
                ),
                ReaderPopoverMenuItem(
                    title: "脑图自动排版引擎",
                    iconKind: .autoLayout,
                    children: layoutChildren
                ),
                ReaderPopoverMenuItem(
                    title: "缩放适应全图",
                    shortcut: "⌘0",
                    iconKind: .collapseDiagonalArrows,
                    action: { [weak self] in self?.fitWorldBoundsInViewport(animated: true) }
                ),
            ])
        )
        presentContextPopover(sections: sections, at: viewPt, palette: palette)
    }

    private func makeFrameContextSections(frameID: String) -> [ReaderPopoverMenuSection] {
        [
            ReaderPopoverMenuSection(items: [
                ReaderPopoverMenuItem(
                    title: "重命名脑图框…",
                    iconKind: .renamePencil,
                    action: { [weak self] in
                        self?.controller?.inlineEditingFrameID = frameID
                    }
                ),
                ReaderPopoverMenuItem(
                    title: "删除脑图框（保留内部卡片）",
                    iconKind: .libraryTrash,
                    isDestructive: true,
                    action: { [weak self] in
                        self?.store?.deleteFrame(id: frameID)
                        self?.controller?.selectedFrameID = nil
                    }
                ),
            ]),
        ]
    }

    // MARK: - Context Menu & Responder Actions

    // Shared frontend clipboard path; text editors remain earlier in the responder chain.
    @objc func copy(_ sender: Any?) {
        guard isCanvasActiveForInput, window?.firstResponder === self, let store else { return }
        let selected = orderedSelectedNodeIDs(in: store)
        guard !selected.isEmpty else { return }
        MindMapCanvasClipboard.copy(nodeIDs: selected, in: store)
    }

    @objc func cut(_ sender: Any?) {
        guard isCanvasActiveForInput, window?.firstResponder === self, let store else { return }
        let selected = orderedSelectedNodeIDs(in: store)
        guard !selected.isEmpty, MindMapCanvasClipboard.copy(nodeIDs: selected, in: store) else { return }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "剪切卡片及分支")
        store.deleteNodes(ids: Set(selected))
        syncWithStore(store, forceRebuildLayout: true)
        controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty
        needsDisplay = true
    }

    @objc func paste(_ sender: Any?) {
        guard isCanvasActiveForInput, window?.firstResponder === self, let store else { return }
        let parent = store.focusedNodeID.flatMap { snapshot.nodeByID[$0] == nil ? nil : $0 }
        let origin = parent == nil ? viewToWorld(CGPoint(x: bounds.midX, y: bounds.midY)) : nil
        MindMapCanvasClipboard.paste(in: store, targetParent: parent, at: origin)
        syncWithStore(store, forceRebuildLayout: true)
        controller?.hasExplicitCanvasSelection = !store.selectedNodeIDs.isEmpty
        needsDisplay = true
    }

    private func addChildNode(parentID id: String) {
        guard let store else { return }
        if let created = store.createNodeInteractive(title: "新建子卡片", parentID: id, undoActionName: "新建子卡片") {
            syncWithStore(store, forceRebuildLayout: true)
            controller?.inlineEditingNodeID = created.id
        }
    }

    private func addSiblingNode(relativeTo id: String) {
        guard let store, let node = snapshot.nodeByID[id] else { return }
        let isScopedRoot = (node.id == store.activeChildMindMapOwnerID) || (node.id == store.focusedBranchNodeID)
        let targetParent = isScopedRoot ? node.id : node.parentID
        let siblingInsertIndex: Int? = isScopedRoot ? nil
            : currentSiblingIndex(of: id, parentID: node.parentID, in: store).map { $0 + 1 }
        if let created = store.createNodeInteractive(
            title: isScopedRoot ? "新建子卡片" : "新建同级卡片",
            parentID: targetParent,
            undoActionName: isScopedRoot ? "新建子卡片" : "新建同级卡片"
        ) {
            if let siblingInsertIndex {
                store.reparentNode(nodeID: created.id, newParentID: targetParent, insertIndex: siblingInsertIndex)
            }
            syncWithStore(store, forceRebuildLayout: true)
            controller?.inlineEditingNodeID = created.id
        }
    }

    private func openCardInspector(nodeID id: String) {
        guard let store else { return }
        store.focusedNodeID = id
        store.editingNodeID = id
        store.isCardInspectorOpen = true
        controller?.inlineEditingNodeID = nil
        controller?.inlineEditingCrossLinkID = nil
        controller?.inlineEditingFrameID = nil
    }

    private func mergeSelectedNodes(into targetID: String) {
        guard let store else { return }
        let ordered = orderedSelectedNodeIDs(in: store)
        let safeSources = ordered.filter {
            $0 != targetID && !AdvancedMindMapLayoutEngine.isDescendant(targetID, of: $0, in: store.nodes)
        }
        guard !safeSources.isEmpty else {
            store.showToast("无法将上级父卡片合并入其子孙卡片")
            return
        }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "合并卡片")
        store.mergeNodes(sourceIDs: safeSources, intoTargetID: targetID)
    }

    private func createFrameFromSelection() {
        guard let store, !store.selectedNodeIDs.isEmpty else { return }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "新建脑图分组框")
        store.createFrame(title: "知识分组", nodeIDs: Array(store.selectedNodeIDs), colorIndex: store.activeColorIndex)
    }

    private func deleteSelectedVisibleNodes() {
        guard let store else { return }
        let visibleSelected = store.selectedNodeIDs.intersection(Set(snapshot.visibleNodes.map(\.id)))
        guard !visibleSelected.isEmpty else {
            store.sanitizeSelectionToVisibleScope()
            return
        }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "删除卡片")
        store.deleteNodes(ids: visibleSelected)
    }

    // MARK: - AppKit NSDraggingDestination (Cross-Split Reader Text / Image / Document Drop)

    private var acceptsExternalCanvasDrop: Bool {
        guard externalFileDropTask == nil, isCanvasActiveForInput,
              let store, case .studySet(let routeStudySetID) = store.activeRoute,
              let studySet = store.activeStudySet,
              studySet.id == routeStudySetID, !studySet.isTrashed else { return false }
        return true
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateExternalDragFeedback(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateExternalDragFeedback(sender)
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        clearExternalDragFeedback()
    }

    public override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        clearExternalDragFeedback()
    }

    private func clearExternalDragFeedback() {
        if externalDragWorldPoint != nil || externalDragSnapZone != nil {
            externalDragWorldPoint = nil
            externalDragSnapZone = nil
            needsDisplay = true
        }
    }

    private func externalFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return [] }
        var seen = Set<URL>()
        return urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL).inserted }
    }

    private func containsSupportedExternalContent(_ pasteboard: NSPasteboard) -> Bool {
        if let exID = pasteboard.string(forType: Self.excerptIDPasteboardType),
           !exID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        let urls = externalFileURLs(from: pasteboard)
        if !urls.isEmpty { return urls.contains(where: DocumentFormat.isSupported) }
        if pasteboard.availableType(from: [.png, .tiff]) != nil { return true }
        return pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private func updateExternalDragFeedback(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsExternalCanvasDrop,
              containsSupportedExternalContent(sender.draggingPasteboard) else {
            clearExternalDragFeedback()
            return []
        }
        let viewPt = convert(sender.draggingLocation, from: nil)
        let worldPt = viewToWorld(viewPt)
        externalDragWorldPoint = worldPt
        externalDragSnapZone = resolveDropSnapZone(atWorldPoint: worldPt, excluding: [])
        needsDisplay = true
        return .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearExternalDragFeedback() }
        guard acceptsExternalCanvasDrop, let store else { return false }
        let viewPt = convert(sender.draggingLocation, from: nil)
        let worldPt = viewToWorld(viewPt)
        let snap = resolveDropSnapZone(atWorldPoint: worldPt, excluding: [])
        let pb = sender.draggingPasteboard

        let disposition: AexusWorkspaceStore.CanvasExternalDropDisposition = {
            guard let snap else { return .floatingRoot(worldPt) }
            switch snap {
            case .mergeInto(let tid): return .mergeInto(tid)
            case .attachAsChild(let pid): return .attachChild(pid)
            case .insertSiblingBefore(let tid, _, _): return .siblingBefore(tid)
            case .insertSiblingAfter(let tid, _, _): return .siblingAfter(tid)
            case .linkTo(let tid): return .linkTo(tid)
            }
        }()

        if let droppedExcerptID = pb.string(forType: Self.excerptIDPasteboardType)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !droppedExcerptID.isEmpty {
            let previousToast = store.toastMessage
            let ok = store.handleCanvasExternalDrop(
                droppedText: pb.string(forType: .string),
                droppedImageData: nil,
                disposition: disposition,
                existingExcerptID: droppedExcerptID
            )
            if ok {
                syncWithStore(store, forceRebuildLayout: true)
            } else if store.toastMessage == previousToast {
                store.showToast("摘录未能加入脑图")
            }
            return ok
        }

        // Use the import catalog for every file family. File URLs take precedence
        // over their pasteboard string representation, including unsupported files.
        let urls = externalFileURLs(from: pb)
        if !urls.isEmpty {
            let supported = urls.filter(DocumentFormat.isSupported)
            guard !supported.isEmpty else {
                store.showToast("拖入的文件格式暂不支持")
                return false
            }
            beginExternalFileDrop(
                urls: supported, unsupportedCount: urls.count - supported.count,
                disposition: disposition, in: store
            )
            // AppKit acknowledges acceptance now; the task reports actual completion.
            return true
        }

        if let imageData = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            let previousToast = store.toastMessage
            let ok = autoreleasepool {
                store.handleCanvasExternalDrop(
                    droppedText: pb.string(forType: .string),
                    droppedImageData: imageData, disposition: disposition
                )
            }
            if ok {
                syncWithStore(store, forceRebuildLayout: true)
            } else if store.toastMessage == previousToast {
                store.showToast("图片未能加入脑图")
            }
            return ok
        }

        if let text = pb.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let previousToast = store.toastMessage
            let ok = store.handleCanvasExternalDrop(
                droppedText: text, droppedImageData: nil, disposition: disposition
            )
            if ok {
                syncWithStore(store, forceRebuildLayout: true)
            } else if store.toastMessage == previousToast {
                store.showToast("文字未能加入脑图")
            }
            return ok
        }
        return false
    }

    @discardableResult
    private func refreshExternalDropNavigation(in store: AexusWorkspaceStore) -> UInt64 {
        let identity = CanvasDropNavigationIdentity(store: store)
        if lastExternalDropNavigationIdentity != identity {
            lastExternalDropNavigationIdentity = identity
            externalDropNavigationRevision &+= 1
        }
        return externalDropNavigationRevision
    }

    private func externalDropStillOwnsNavigation(
        _ identity: CanvasDropNavigationIdentity,
        revision: UInt64,
        requestID: UUID,
        in store: AexusWorkspaceStore
    ) -> Bool {
        refreshExternalDropNavigation(in: store)
        return self.store === store
            && externalFileDropRequestID == requestID
            && externalDropNavigationRevision == revision
            && lastExternalDropNavigationIdentity == identity
            && store.activeStudySet?.isTrashed == false
    }

    private func beginExternalFileDrop(
        urls: [URL],
        unsupportedCount: Int,
        disposition: AexusWorkspaceStore.CanvasExternalDropDisposition,
        in store: AexusWorkspaceStore
    ) {
        guard let owner = store.activeStudySet else { return }
        let requestID = UUID()
        let origin = CanvasDropNavigationIdentity(store: store)
        let originRevision = refreshExternalDropNavigation(in: store)
        let folderID = store.selectedFolderID
        let imageURLs = urls.filter { DocumentFormat.detect(from: $0) == .image }
        let documentURLs = urls.filter { DocumentFormat.detect(from: $0) != .image }
        externalFileDropRequestID = requestID
        store.showToast("正在处理 \(urls.count) 个拖入文件…")

        // The task only weakly retains the view. A document import can finish and
        // attach to its original study set after that view has been replaced.
        externalFileDropTask = Task { @MainActor [weak self, store] in
            let accessedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer {
                for url in accessedURLs { url.stopAccessingSecurityScopedResource() }
                if self?.externalFileDropRequestID == requestID {
                    self?.externalFileDropTask = nil
                    self?.externalFileDropRequestID = nil
                }
            }

            var expectedNavigation = origin
            var expectedRevision = originRevision
            var nextDisposition = disposition
            var imageSuccesses = 0
            var imageFailures = 0
            var firstImageFailure: String?

            imageLoop: for (index, url) in imageURLs.enumerated() {
                guard !Task.isCancelled,
                      self?.externalDropStillOwnsNavigation(
                        expectedNavigation, revision: expectedRevision,
                        requestID: requestID, in: store
                      ) == true else {
                    imageFailures += imageURLs.count - index
                    firstImageFailure = firstImageFailure
                        ?? (Task.isCancelled ? "拖入任务已取消" : "阅读位置或脑图已切换")
                    break
                }

                // At most one file payload is retained at a time. Only immutable
                // Data crosses the worker boundary; AppKit/store work stays here.
                let reader = Task.detached(priority: .userInitiated) {
                    Self.readExternalImage(at: url)
                }
                let imageResult = await withTaskCancellationHandler {
                    await reader.value
                } onCancel: {
                    reader.cancel()
                }
                guard !Task.isCancelled,
                      self?.externalDropStillOwnsNavigation(
                        expectedNavigation, revision: expectedRevision,
                        requestID: requestID, in: store
                      ) == true else {
                    imageFailures += imageURLs.count - index
                    firstImageFailure = firstImageFailure
                        ?? (Task.isCancelled ? "拖入任务已取消" : "阅读位置或脑图已切换")
                    break
                }

                switch imageResult {
                case .image(let data):
                    let previousToast = store.toastMessage
                    let saved = autoreleasepool {
                        store.handleCanvasExternalDrop(
                            droppedText: nil, droppedImageData: data,
                            disposition: nextDisposition
                        )
                    }
                    guard saved else {
                        imageFailures += 1
                        let message = store.toastMessage != previousToast ? store.toastMessage : nil
                        firstImageFailure = firstImageFailure
                            ?? "\(url.lastPathComponent)：\(message ?? "无法保存图片卡片")"
                        continue
                    }
                    imageSuccesses += 1
                    // Preserve input order when inserting after a card, and keep
                    // independently dropped images from sharing one freeform origin.
                    if let createdID = store.focusedNodeID {
                        if case .siblingAfter = nextDisposition {
                            nextDisposition = .siblingAfter(createdID)
                        } else if case .floatingRoot(let point) = nextDisposition,
                                  let node = store.nodes.first(where: { $0.id == createdID }) {
                            let size = AdvancedMindMapLayoutEngine.measureCardSize(
                                for: node, isRoot: node.parentID == nil
                            )
                            nextDisposition = .floatingRoot(CGPoint(
                                x: point.x, y: point.y + size.height + 24
                            ))
                        }
                    }
                    // Attaching into a child map may intentionally enter that map.
                    expectedNavigation = CanvasDropNavigationIdentity(store: store)
                    expectedRevision = self?.refreshExternalDropNavigation(in: store) ?? expectedRevision
                case .failure(let message):
                    imageFailures += 1
                    firstImageFailure = firstImageFailure ?? "\(url.lastPathComponent)：\(message)"
                case .cancelled:
                    imageFailures += imageURLs.count - index
                    firstImageFailure = firstImageFailure ?? "拖入任务已取消"
                    break imageLoop
                }
            }

            if imageSuccesses > 0, self?.store === store,
               store.activeRoute == origin.route {
                self?.syncWithStore(store)
            }

            var messages: [String] = []
            if imageSuccesses > 0 { messages.append("已将 \(imageSuccesses) 张图片加入脑图") }
            if imageFailures > 0 {
                messages.append("\(imageFailures) 张图片未添加：\(firstImageFailure ?? "无法读取图片")")
            }

            if !documentURLs.isEmpty, !Task.isCancelled {
                let imported = await store.importDocumentsInBackground(
                    urls: documentURLs, intoFolderID: folderID
                )
                let importFailureMessage = imported.count < documentURLs.count ? store.toastMessage : nil
                let maySelectImportedDocument = !Task.isCancelled
                    && self?.externalDropStillOwnsNavigation(
                        expectedNavigation, revision: expectedRevision,
                        requestID: requestID, in: store
                    ) == true
                var attached: [AexusDocument] = []
                if let currentOwner = store.database.getStudySet(id: owner.id), !currentOwner.isTrashed {
                    for document in imported {
                        store.attachDocumentToStudySet(documentID: document.id, studySetID: owner.id)
                        if store.database.getStudySet(id: owner.id)?.documentIDs.contains(document.id) == true {
                            attached.append(document)
                        }
                    }
                    if !attached.isEmpty {
                        messages.append("\(attached.count) 份文档已加入「\(currentOwner.title)」")
                    }
                    if attached.count < imported.count {
                        messages.append("\(imported.count - attached.count) 份文档未能加入学习集，已保留在文档库")
                    }
                } else if !imported.isEmpty {
                    messages.append("原学习集已删除，\(imported.count) 份文档已保留在文档库")
                }
                if imported.count < documentURLs.count {
                    messages.append(importFailureMessage ?? "\(documentURLs.count - imported.count) 份文档未能导入")
                }
                // No await occurs between this check and selection; background
                // completion never changes a different workspace's active document.
                if maySelectImportedDocument, store.activeRoute == origin.route,
                   store.activeStudySet?.id == owner.id, let first = attached.first {
                    store.selectActiveDocument(first)
                }
            } else if !documentURLs.isEmpty {
                messages.append("\(documentURLs.count) 份文档未导入：拖入任务已取消")
            }

            if unsupportedCount > 0 {
                messages.append("已跳过 \(unsupportedCount) 个不支持的文件")
            }
            if !messages.isEmpty { store.showToast(messages.joined(separator: "；")) }
        }
    }

    nonisolated private static func readExternalImage(at url: URL) -> ExternalImageReadResult {
        autoreleasepool {
            do {
                try Task.checkCancellation()
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                try Task.checkCancellation()
                guard !data.isEmpty,
                      let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) > 0 else {
                    return .failure("无法读取图片内容")
                }
                return .image(data)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failure(error.localizedDescription)
            }
        }
    }
}
