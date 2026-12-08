import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

import Combine

/// Native view lifecycle and renderer-owned state. Implementation members shared
/// by the adjacent concern-specific extensions are module-internal, never public.
@MainActor
public final class MapCanvas: NSView {
    public enum WorkspaceRole: String, Sendable { case map, zen }
    /// Overlay hosts must identify their role before attaching the store.
    public var workspaceRole: WorkspaceRole = .map
    /// Reserve room for the workspace's floating bottom controls. Native hit
    /// testing and snapshot geometry use this same minimap placement.
    public var overlayBottomInset: CGFloat = 0 {
        didSet { if oldValue != overlayBottomInset { needsDisplay = true } }
    }
    /// Reserve trailing horizontal room when a floating Inspector or Marker panel
    /// overlays the right edge of the canvas in narrow split panes.
    public var trailingInspectorInset: CGFloat = 0 {
        didSet {
            let clamped = trailingInspectorInset.isFinite ? max(0, trailingInspectorInset) : 0
            if clamped != trailingInspectorInset {
                trailingInspectorInset = clamped
                return
            }
            guard abs(oldValue - clamped) > 0.5 else { return }
            if clamped > oldValue, let selectedID = store?.selectedID {
                reveal(selectedID, center: false)
            }
            needsDisplay = true
        }
    }
    var ownsCamera: Bool {
        guard let store else { return false }
        return store.workspaceMode == workspaceRole.rawValue
    }
    public var store: MindStore? {
        didSet {
            if oldValue === store { return }
            observation?.cancel()
            discardAnimations()
            presentationLayout = nil
            lastPublishedZoom = nil
            finishEditor(commit: false, updateStore: false)
            cancelPointerInteraction()
            resetKeyboardNavigation()
            revision = -1
            sheetID = nil
            camera = CanvasCamera()
            initialFit = true
            hasEstablishedCamera = false
            wasCameraOwner = false
            observation = store?.objectWillChange.sink { [weak self] _ in
                guard let self, !self.refreshScheduled else { return }
                self.refreshScheduled = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshScheduled = false
                    self.refresh()
                }
            }
            refresh()
        }
    }

    private var observation: AnyCancellable?
    private var refreshScheduled = false
    var camera = CanvasCamera()
    struct CameraMotion {
        var start: CanvasCamera
        var target: CanvasCamera
        let began: CFTimeInterval
        let duration: CFTimeInterval
    }
    @MainActor final class DisplayLinkTarget: NSObject {
        weak var owner: MapCanvas?
        init(owner: MapCanvas) { self.owner = owner; super.init() }
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.advanceAnimations(at: link.targetTimestamp)
        }
    }
    var cameraMotion: CameraMotion?
    struct NodeMotionTemplate {
        let node: CanvasNode
        let targetFrame: CGRect
        let targetOutline: CGPath
    }
    struct RetiringNode {
        let node: CanvasNode
        let presented: CanvasNode
        let destination: CGPoint
        let opacity: CGFloat
    }
    struct RetiringEdge {
        let edge: CanvasEdge
        let presented: CanvasEdge
        let opacity: CGFloat
        let fromParent: CGPoint
        let fromChild: CGPoint
        let toParent: CGPoint
        let toChild: CGPoint
    }
    struct RetiringDecoration {
        let decoration: CanvasDecoration
        let destination: CGPoint
        let opacity: CGFloat
    }
    struct TerminalEdgeState {
        let path: CGPath?
        let geometry: StructureConnection?
        let bounds: CGRect
        let strokeBounds: [CGRect]
        let parentAnchor: CGPoint?
        let childAnchor: CGPoint?

        init(_ edge: CanvasEdge) {
            path = edge.path; geometry = edge.geometry; bounds = edge.bounds
            strokeBounds = edge.strokeBounds
            parentAnchor = edge.parentAnchor; childAnchor = edge.childAnchor
        }
    }
    /// Exact solver output is already rendered once before a reflow begins.
    /// Freeze value state separately from the mutable presented nodes/edges;
    /// keeping their class references alone would retain intermediate geometry.
    @MainActor final class TerminalRenderState {
        let edges: [TerminalEdgeState]
        let nodeIndex: CanvasSpatialIndex<UUID>
        let nodePaintIndex: CanvasSpatialIndex<UUID>
        let nodePaintBounds: [UUID: CGRect]
        let edgeIndex: CanvasSpatialIndex<Int>
        let decorations: [CanvasDecoration]
        let decorationIndex: CanvasSpatialIndex<Int>
        let structurePath: CGMutablePath
        let overviewEdgePath: CGMutablePath
        let overviewCellPath: CGMutablePath
        let overviewPathBounds: CGRect
        let minimapPath: CGMutablePath
        let overviewNodeRects: [CGRect]
        let overviewNodeRectsValid: Bool
        let overviewNodeRectsSorted: Bool
        let labelBadges: [UUID: [CanvasLabelBadge]]
        let callouts: [UUID: CanvasCallout]
        let boundaryLabels: [UUID: CanvasAnnotationLabel]
        let summaryLabels: [UUID: CanvasAnnotationLabel]
        let summaryConnectors: [UUID: CGPath]
        let boundaryBounds: [UUID: CGRect]
        let summaryBounds: [UUID: CGRect]
        let boundaryPaintBounds: [UUID: CGRect]
        let summaryPaintBounds: [UUID: CGRect]
        let relationshipPaintBounds: [UUID: CGRect]

        init(_ canvas: MapCanvas) {
            edges = canvas.edges.map(TerminalEdgeState.init)
            nodeIndex = canvas.nodeIndex; nodePaintIndex = canvas.nodePaintIndex
            nodePaintBounds = canvas.nodePaintBounds; edgeIndex = canvas.edgeIndex
            decorations = canvas.decorations; decorationIndex = canvas.decorationIndex
            // applyScene replaces these objects before appending any geometry.
            // Captured target paths are therefore never mutated during motion.
            structurePath = canvas.structurePath; overviewEdgePath = canvas.overviewEdgePath
            overviewCellPath = canvas.overviewCellPath; overviewPathBounds = canvas.overviewPathBounds
            minimapPath = canvas.minimapPath; overviewNodeRects = canvas.overviewNodeRects
            overviewNodeRectsValid = canvas.overviewNodeRectsValid
            overviewNodeRectsSorted = canvas.overviewNodeRectsSorted
            labelBadges = canvas.labelBadges; callouts = canvas.callouts
            boundaryLabels = canvas.boundaryLabels; summaryLabels = canvas.summaryLabels
            summaryConnectors = canvas.summaryConnectors
            boundaryBounds = canvas.boundaryBounds; summaryBounds = canvas.summaryBounds
            boundaryPaintBounds = canvas.boundaryPaintBounds; summaryPaintBounds = canvas.summaryPaintBounds
            relationshipPaintBounds = canvas.relationshipPaintBounds
        }
    }
    struct SceneMotion {
        let sheet: Sheet
        let tween: CanvasLayoutTween
        let structureTween: CanvasStructureTween
        let targetStructure: StructureScene
        let terminal: TerminalRenderState
        let decorationIDs: [CanvasDecorationID]
        let nodeTemplates: [NodeMotionTemplate]
        let widthChangingNodeIDs: [UUID]
        let edgeTemplates: [CanvasEdge]
        let edgeEnvelopeIDs: [LayoutEdge]
        let edgeEnvelopeIndex: CanvasSpatialIndex<Int>?
        let retainedEdgeEnvelopes: [CGRect]?
        let decorationEnvelopeIDs: [CanvasDecorationID]
        let decorationEnvelopeIndex: CanvasSpatialIndex<Int>?
        let nodeEnvelopeIndex: CanvasSpatialIndex<UUID>
        let paintEnvelopeIndex: CanvasSpatialIndex<UUID>
        let targetLayout: LayoutResult
        let startAnnotations: AnnotationPlacements
        let targetAnnotations: AnnotationPlacements
        let startBoundaryBounds: [UUID: CGRect]
        let targetBoundaryBounds: [UUID: CGRect]
        let startSummaryBounds: [UUID: CGRect]
        let targetSummaryBounds: [UUID: CGRect]
        let startRelations: [UUID: CanvasCurve]
        let targetRelations: [UUID: CanvasCurve]
        let fixedBounds: CGRect
        let targetBounds: CGRect
        let startNodeOpacity: [UUID: CGFloat]
        let startEdgeOpacity: [LayoutEdge: CGFloat]
        let startDecorationOpacity: [CanvasDecorationID: CGFloat]
        let startBadgeFractions: [UUID: CGFloat]
        let targetBadgeFractions: [UUID: CGFloat]
        let retiring: [RetiringNode]
        let retiringEdges: [RetiringEdge]
        let retiringDecorations: [RetiringDecoration]
        let began: CFTimeInterval
        let duration: CFTimeInterval
    }
    var sceneMotion: SceneMotion?
    var presentationLayout: LayoutResult?
    var sceneSampleTime: CFTimeInterval = 0
    var enteringOpacity: [UUID: CGFloat] = [:]
    var retiringNodes: [CanvasNode] = []
    var retiringAlphas: [UUID: CGFloat] = [:]
    var enteringEdgeOpacity: [LayoutEdge: CGFloat] = [:]
    var retiringEdges: [CanvasEdge] = []
    var retiringEdgeAlphas: [LayoutEdge: CGFloat] = [:]
    var enteringDecorationOpacity: [CanvasDecorationID: CGFloat] = [:]
    var retiringDecorations: [CanvasDecoration] = []
    var retiringDecorationAlphas: [CanvasDecorationID: CGFloat] = [:]
    var collapseBadgeFractions: [UUID: CGFloat] = [:]
    var collapseBadgePulse: CGFloat = 0
    var descendantCounts: [UUID: Int] = [:]
    var pendingDropOrigins: [UUID: CGPoint] = [:]
    struct FilterMotion {
        let start: [UUID: CGFloat]
        let target: [UUID: CGFloat]
        let startOverview: CGFloat
        let targetOverview: CGFloat
        let began: CFTimeInterval
        let duration: CFTimeInterval
    }
    var filterMotion: FilterMotion?
    var filteredOpacity: [UUID: CGFloat] = [:]
    var overviewFilterOpacity: CGFloat = CanvasTokens.Filter.overviewActiveOpacity
    enum DragCueIdentity: Equatable {
        case child(UUID)
        // Adjacent topics share an insertion slot but have distinct highlights.
        case sibling(UUID, Int, UUID?)
    }
    struct DragCueState {
        let curve: CanvasCurve
        let opacity: CGFloat
        let insertion: CGFloat
        let childSlot: CGRect?

        init(curve: CanvasCurve, opacity: CGFloat, insertion: CGFloat, childSlot: CGRect? = nil) {
            self.curve = curve
            self.opacity = opacity
            self.insertion = insertion
            self.childSlot = childSlot
        }
    }
    struct DragCueMotion {
        let start: DragCueState
        var target: DragCueState
        let highlightStart: [UUID: CGFloat]
        let highlightTarget: UUID?
        let began: CFTimeInterval
        let duration: CFTimeInterval
    }
    var presentedDragCue: DragCueState?
    var dragCueMotion: DragCueMotion?
    var dragCueIdentity: DragCueIdentity?
    var dragTargetGlow: [UUID: CGFloat] = [:]
    var dragLiftBegan: CFTimeInterval?
    var dragLiftFraction: CGFloat = 1
    var transientSampleTime: CFTimeInterval = 0
    var reflowPhaseMilliseconds: [String: Double] = [:]
    var profilesSnapshotDraw = false
    var snapshotDrawPhaseMilliseconds: [String: Double] = [:]
    var outlineMaterializationCount: UInt64 = 0
    var edgeMaterializationCount: UInt64 = 0
    var activeEdgeDrawCount = 0
    var hasTransientAnimation: Bool {
        filterMotion != nil || dragCueMotion != nil || dragLiftBegan != nil || editorFrameMotion != nil || autoPanActive
    }
    var hasHoverAnimation: Bool {
        for (id, value) in hoverProgress where (id == hoverID ? value < 1 : value > 0) { return true }
        for (id, value) in collapseHoverProgress where (id == hoverCollapseID ? value < 1 : value > 0) { return true }
        for (id, value) in quickAddHoverProgress where (id == hoverQuickAddID ? value < 1 : value > 0) { return true }
        if let hoverID, (hoverProgress[hoverID] ?? 0) < 1 { return true }
        if let hoverCollapseID, (collapseHoverProgress[hoverCollapseID] ?? 0) < 1 { return true }
        if let hoverQuickAddID, (quickAddHoverProgress[hoverQuickAddID] ?? 0) < 1 { return true }
        return false
    }
    var animationLink: CADisplayLink?
    lazy var animationTarget = DisplayLinkTarget(owner: self)
    var lastPublishedZoom: Double?
    var lastZoomPublication: CFTimeInterval = 0
    var cameraSampleTime: CFTimeInterval = 0
    var zoomHUDDeadline: CFTimeInterval = 0
    var zoomHUDOpacity: CGFloat = 0
    var snapshotMotionTime: CFTimeInterval?
    struct SnapshotRenderTarget {
        let viewport: CGRect
        let scale: Int
        let bitmap: NSBitmapImageRep
        let context: CGContext
        let graphics: NSGraphicsContext
        let generation: UInt64
    }
    var snapshotRenderTarget: SnapshotRenderTarget?
    var snapshotRenderTargetGeneration: UInt64 = 0
    var snapshotRenderTargetAllocationsInSession = 0
    var motionTime: CFTimeInterval { snapshotMotionTime ?? CACurrentMediaTime() }
    var revision = -1
    private var visibleTopicIDs: Set<UUID>?
    private var sheetID: UUID?
    private var fitRequest = -1
    var lastFocus: UUID?
    var initialFit = true
    // First paint or explicit input commits the viewport, even before AppKit
    // has painted an offscreen/occluded host. Later layout cannot refit it.
    var hasEstablishedCamera = false
    private var wasCameraOwner = false
    var nodes: [UUID: CanvasNode] = [:]
    var reversedSiblingOrder: Set<UUID> = []
    var nodePaintRanks: [UUID: Int] = [:]
    var hoverInvalidationSequence: UInt64 = 0
    var hoverInvalidationFullView = false
    var hoverInvalidationRectCount = 0
    var hoverInvalidationArea: CGFloat = 0
    var nodeIndex = CanvasSpatialIndex<UUID>([])
    var nodePaintBounds: [UUID: CGRect] = [:]
    var nodePaintIndex = CanvasSpatialIndex<UUID>([])
    var edges: [CanvasEdge] = []
    var edgeIndex = CanvasSpatialIndex<Int>([])
    var decorations: [CanvasDecoration] = []
    var decorationIndex = CanvasSpatialIndex<Int>([])
    var structureScene = StructureScene()
    var structurePath = CGMutablePath()
    var overviewEdgePath = CGMutablePath()
    var overviewCellPath = CGMutablePath()
    var overviewPathBounds = CGRect.null
    var overviewGeneration: UInt64 = 0
    var overviewAttempt: CanvasOverviewKey?
    var overviewRaster: CanvasOverviewRaster?
    var overviewCacheUsedLastFrame = false
    var overviewCacheBuildCount = 0
    var overviewCacheDrawCount = 0
    var overviewVectorDrawCount = 0
    var worldBounds: CGRect = .null
    var minimapPath = CGMutablePath()
    var overviewNodeRects: [CGRect] = []
    var overviewNodeRectsValid = true
    var overviewNodeRectsSorted = false
    var overviewRectanglePrimitiveUsedLastFrame = false
    let images = NSCache<NSUUID, NSImage>()
    var imageSources: [UUID: Data] = [:]
    var failedImages: Set<UUID> = []
    var textCache: [UUID: NSAttributedString] = [:]
    var textMeasureCache: [UUID: CGFloat] = [:]
    var collapseBadgeTextCache: [String: (text: NSAttributedString, size: CGSize)] = [:]
    var equations: [UUID: CanvasEquation] = [:]
    var labelBadges: [UUID: [CanvasLabelBadge]] = [:]
    var callouts: [UUID: CanvasCallout] = [:]
    var boundaryLabels: [UUID: CanvasAnnotationLabel] = [:]
    var summaryLabels: [UUID: CanvasAnnotationLabel] = [:]
    var summaryConnectors: [UUID: CGPath] = [:]
    var searchQuery = ""
    var searchRevision = -1
    var searchMatches: Set<UUID> = []
    public var searchCaseSensitive = false {
        didSet {
            guard oldValue != searchCaseSensitive else { return }
            searchRevision = -1
            updateSearchMatches()
            needsDisplay = true
        }
    }
    public var searchWholeWord = false {
        didSet {
            guard oldValue != searchWholeWord else { return }
            searchRevision = -1
            updateSearchMatches()
            needsDisplay = true
        }
    }
    public var externalSearchMatches: Set<UUID>? = nil {
        didSet {
            guard oldValue != externalSearchMatches else { return }
            searchRevision = -1
            updateSearchMatches()
            needsDisplay = true
        }
    }
    var sceneFocusID: UUID?
    /// Optional host surface palette when embedded in a multi-theme app (e.g. AexusReader's 5 themes).
    /// Standalone `.xmind` workbooks leave this `nil`.
    public var hostSurface: CanvasHostSurface? = nil {
        didSet {
            guard oldValue != hostSurface else { return }
            updatePalette()
            textCache.removeAll(keepingCapacity: true)
            collapseBadgeTextCache.removeAll(keepingCapacity: true)
            invalidateOverviewRaster()
            needsDisplay = true
        }
    }
    var chromeAccent: NSColor {
        if let host = hostSurface { return host.accent.nsColor }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return (dark ? CanvasTokens.Colors.selectionDark : CanvasTokens.Colors.selectionLight).nsColor
    }
    var currentPalette: ThemePalette = ThemePalette.lookup("aurora")
    var themeDark = false
    var solidMainTopics = false
    private var palette: [NSColor] = []
    var rootFill = NSColor.darkGray
    var rootInk = NSColor.white
    var rootID: UUID?
    private var rainbow = true
    var boundaryBounds: [UUID: CGRect] = [:]
    var summaryBounds: [UUID: CGRect] = [:]
    var boundaryPaintBounds: [UUID: CGRect] = [:]
    var summaryPaintBounds: [UUID: CGRect] = [:]
    var relationshipPaintBounds: [UUID: CGRect] = [:]
    var paper = NSColor.white
    var ink = NSColor.labelColor
    var tracking: NSTrackingArea?
    var hoverID: UUID?
    var hoverCollapseID: UUID?
    var hoverQuickAddID: UUID?
    var hoverDetailsBadge: (topicID: UUID, kind: CanvasDetailsBadge.Kind)?
    var hoverOverflowTopicID: UUID?
    var pressedOverflowPillTopicID: UUID?
    var overflowPillRects: [UUID: CGRect] = [:]
    var expandedOverflowTopicIDs: Set<UUID> = []
    var hoverProgress: [UUID: CGFloat] = [:]
    var collapseHoverProgress: [UUID: CGFloat] = [:]
    var quickAddHoverProgress: [UUID: CGFloat] = [:]
    var lastHoverTimestamp: CFTimeInterval = 0
    // Keyboard extension has a moving lead; pointer selection keeps its toggle semantics.
    var keyboardNavigationID: UUID?
    var keyboardNavigationSelection: Set<UUID> = []
    var lastVisitedChild: [UUID: UUID] = [:]
    var mouseStart: CGPoint?
    var panStart = CGPoint.zero
    var rightMouseStart: CGPoint?
    var rightMousePanning = false
    var contextMenuWorldPoint: CGPoint?
    var dragID: UUID?
    var dragTarget: UUID?
    var dragWorldPoint: CGPoint?
    var dragOffset = CGPoint.zero
    var dragForbidden: Set<UUID> = []
    var dragGroup: [UUID] = []
    var dragGroupSet: Set<UUID> = []
    var dragInsertion: CanvasDropInsertion?
    var dragCalloutTopicID: UUID?
    var dragCalloutStartOffset: CGPoint = .zero
    var dragCalloutPreviewOffset: CGPoint?
    var widthResize: CanvasWidthResize?
    var autoPanActive = false
    var lastAutoPanTimestamp: CFTimeInterval = 0
    var lastDragScreenPoint: CGPoint?
    var hoverDwellTopicID: UUID?
    var hoverDwellTimer: Timer?
    var marquee: CGRect?
    var marqueeOriginal: Set<UUID> = []
    var panning = false
    var minimapPanning = false
    var imageResize: CanvasImageResize?
    var spaceDown = false
    var spaceUsedForPan = false
    var activeRelation: UUID?
    var relationHandle: Int?
    var relationPreview: CGPoint?
    var relationEndpointDrag: (id: UUID, isStart: Bool, currentWorld: CGPoint, targetTopic: UUID?)?
    var pendingRelationMouseWorld: CGPoint?
    var pendingRelationHoverTarget: UUID?
    var relationCurves: [UUID: CanvasCurve] = [:]
    var topicNumbers: [UUID: String] = [:]
    var taskProgress: [UUID: Int] = [:]
    var taskRollupCounts: [UUID: (done: Int, total: Int)] = [:]
    var usedSheetMarkers: [String] = []
    var didDrag = false
    var editor: CanvasTextEditor?
    var editingNode: UUID?
    var editingSheetID: UUID?
    var editingOriginalTitle: String?
    var editingAnnotation: CanvasAnnotationEditTarget?
    var editingAnnotationOriginal: String?
    struct EditorFrameMotion {
        let owner: ObjectIdentifier
        let revision: Int
        let scale: CGFloat
        let translation: CGPoint
        let nodeFrame: CGRect
        let start: CGRect
        let target: CGRect
        let began: CFTimeInterval
    }
    var editorFrameMotion: EditorFrameMotion?
    var editorWidthFloor: CGFloat = 0

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }
    private func configure() {
        images.countLimit = 512
        images.totalCostLimit = 96 * 1024 * 1024
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.drawsAsynchronously = false
        setAccessibilityRole(.group)
        setAccessibilityLabel("Mind map canvas")
        NotificationCenter.default.addObserver(
            self, selector: #selector(receiveZoomCommand(_:)),
            name: CanvasZoom.requestNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(animationEnvironmentChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(adaptiveDarkCanvasChanged(_:)),
            name: Notification.Name("AexusAdaptiveDarkCanvasChanged"), object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSearchMatchesUpdated(_:)),
            name: Notification.Name("AexusSearchMatchesUpdated"), object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRevealTopicRequest(_:)),
            name: Notification.Name("AexusRevealTopic"), object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(animationEnvironmentChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }
    @objc private func adaptiveDarkCanvasChanged(_ notification: Notification) {
        invalidateOverviewRaster()
        updatePalette()
        textCache.removeAll(keepingCapacity: true)
        textMeasureCache.removeAll(keepingCapacity: true)
        collapseBadgeTextCache.removeAll(keepingCapacity: true)
        if let sheet = store?.sheet {
            updateAccessories()
            if !nodes.isEmpty {
                let effective = focusedSheet(from: sheet)
                let layout = presentationLayout ?? MindLayout.compute(
                    sheet,
                    focusID: store?.focusID,
                    expandedTopicIDs: store?.expandedOverflowTopicIDs ?? []
                )
                let placements = AnnotationLayout.compute(effective, layout: layout)
                updateAnnotations(effective, placements: placements, reusingText: false)
            }
        }
        needsDisplay = true
    }
    @objc private func handleSearchMatchesUpdated(_ notification: Notification) {
        guard let store, (notification.object as AnyObject?) === store else { return }
        let info = notification.userInfo
        if let caseSensitive = info?["caseSensitive"] as? Bool {
            searchCaseSensitive = caseSensitive
        }
        if let wholeWord = info?["wholeWord"] as? Bool {
            searchWholeWord = wholeWord
        }
        if let query = info?["query"] as? String, query.isEmpty {
            externalSearchMatches = nil
        } else if let matchIDs = info?["matchIDs"] as? Set<UUID> {
            externalSearchMatches = matchIDs
        } else {
            externalSearchMatches = nil
        }
        searchRevision = -1
        updateSearchMatches()
        needsDisplay = true
    }

    @objc private func handleRevealTopicRequest(_ notification: Notification) {
        guard let store, ownsCamera, (notification.object as AnyObject?) === store,
              let topicID = notification.userInfo?["topicID"] as? UUID else { return }
        let center = (notification.userInfo?["center"] as? Bool) ?? true
        refresh()
        reveal(topicID, center: center)
    }

    public func claimFirstResponderIfAppropriate(forceWhenWindowResponder: Bool = true) {
        guard ownsCamera, let window, !isHiddenOrHasHiddenAncestor, editor == nil else { return }
        let current = window.firstResponder
        if current === self { return }
        if current is NSTextView || current is NSTextField { return }
        if forceWhenWindowResponder || current === window {
            window.makeFirstResponder(self)
        }
    }
    func focusedSheet(from sheet: Sheet) -> Sheet {
        guard let focusID = store?.focusID, focusID != sheet.root.id,
              let isolated = sheet.focused(on: focusID) else { return sheet }
        return isolated
    }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            window?.acceptsMouseMovedEvents = true
            refresh()
            claimFirstResponderIfAppropriate()
        } else {
            snapshotRenderTarget = nil
            settleAnimations()
            wasCameraOwner = false
            cancelPointerInteraction()
            spaceDown = false
            spaceUsedForPan = false
        }
    }
    public override func viewDidHide() {
        super.viewDidHide()
        settleAnimations()
        cancelPointerInteraction()
        spaceDown = false
        spaceUsedForPan = false
        wasCameraOwner = false
    }
    public override func viewDidUnhide() {
        super.viewDidUnhide()
        refresh()
        claimFirstResponderIfAppropriate()
        DispatchQueue.main.async { [weak self] in
            self?.claimFirstResponderIfAppropriate()
        }
    }
    public override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            cancelPointerInteraction()
            spaceDown = false
            spaceUsedForPan = false
        }
        return accepted
    }
    public override func setFrameSize(_ newSize: NSSize) {
        let old = bounds.size
        super.setFrameSize(newSize)
        guard old != newSize else { return }
        snapshotRenderTarget = nil
        if initialFit || !hasEstablishedCamera {
            // Refine provisional launch measurements until the first paint or
            // explicit camera interaction. A retained hidden host can receive
            // new proposals when another mode removes the inspector; those
            // proposals must not overwrite an already chosen zoom and position.
            initialFit = true
            refresh()
        } else if old.width > 0, old.height > 0 {
            sampleCamera(at: motionTime)
            let widthDelta = newSize.width - old.width
            let heightDelta = newSize.height - old.height
            let isVisibleHorizontalShrink = !isHiddenOrHasHiddenAncestor
                && widthDelta < -1.0
                && abs(heightDelta) < 1.0
            if isVisibleHorizontalShrink {
                // Keep topics anchored at their current screen X when an inline
                // side panel slides in, then smoothly glide just enough to keep
                // any trailing-edge selected topic clear of the new right edge.
                if let selectedID = store?.selectedID {
                    reveal(selectedID, center: false)
                }
            } else {
                let dx = widthDelta / 2
                let dy = heightDelta / 2
                camera.translation.x += dx
                camera.translation.y += dy
                if var motion = cameraMotion {
                    motion.start.translation.x += dx
                    motion.start.translation.y += dy
                    motion.target.translation.x += dx
                    motion.target.translation.y += dy
                    cameraMotion = motion
                }
            }
            positionEditor()
            needsDisplay = true
        }
    }
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateOverviewRaster()
        updatePalette()
        textCache.removeAll(keepingCapacity: true)
        textMeasureCache.removeAll(keepingCapacity: true)
        collapseBadgeTextCache.removeAll(keepingCapacity: true)
        updateAccessories()
        if let sheet = store?.sheet, !nodes.isEmpty {
            let effective = focusedSheet(from: sheet)
            let layout = presentationLayout ?? MindLayout.compute(sheet, focusID: store?.focusID)
            let placements = AnnotationLayout.compute(effective, layout: layout)
            updateAnnotations(effective, placements: placements, reusingText: false)
        }
        needsDisplay = true
    }

    /// Called by the SwiftUI bridge after observable store mutations.
    public func refresh() {
        guard let store else { needsDisplay = true; return }
        let cameraIsActive = ownsCamera && window != nil && !isHiddenOrHasHiddenAncestor
        if !cameraIsActive, cameraMotion != nil || sceneMotion != nil || hasTransientAnimation { settleAnimations() }
        let regainedCamera = cameraIsActive && !wasCameraOwner
        wasCameraOwner = cameraIsActive
        guard cameraIsActive else {
            // A retained host can lose its role without a responder resignation.
            // Do not revive a drag or held Space key when returning to the map.
            cancelPointerInteraction()
            spaceDown = false
            spaceUsedForPan = false
            // Detached tabs and the map covered by Zen retain their scene. Do
            // not duplicate layout or create an editor for another active role.
            // Keeping revision stale causes one rebuild when this view returns.
            if editor != nil { finishEditor(commit: false, updateStore: false) }
            return
        }
        let sheet = store.sheet
        let filterChanged = visibleTopicIDs != store.visibleTopicIDs
        let contentChanged = sheet.id != sheetID || revision != store.revision
        if let resize = imageResize,
           resize.sheet != sheet.id || resize.revision != store.revision ||
           !store.selection.contains(resize.topic) {
            cancelPointerInteraction()
        }
        if let id = editingNode,
           sheet.id != editingSheetID || store.editingID == nil ||
           (contentChanged && sheet.find(id)?.title != editingOriginalTitle) {
            // Undo, loading a document and changing sheets must not commit
            // a stale field. Stable pan/zoom refreshes need no tree search.
            finishEditor(commit: false)
        }
        if case .relationship(let relID)? = store.selectedAnnotation {
            activeRelation = relID
        } else if !store.selection.isEmpty || store.selectedAnnotation == nil {
            activeRelation = nil
        }
        let focusChanged = sceneFocusID != store.focusID
        let overflowChanged = expandedOverflowTopicIDs != store.expandedOverflowTopicIDs
        if contentChanged || focusChanged || filterChanged || overflowChanged {
            if sheetID != sheet.id {
                discardAnimations()
                presentationLayout = nil
                lastPublishedZoom = nil
                initialFit = true
                hasEstablishedCamera = false
                lastFocus = nil
                sceneFocusID = nil
                activeRelation = nil
                overflowPillRects.removeAll(keepingCapacity: true)
                hoverOverflowTopicID = nil
                pressedOverflowPillTopicID = nil
                cancelPointerInteraction()
                resetKeyboardNavigation()
            }
            sheetID = sheet.id
            revision = store.revision
            sceneFocusID = store.focusID
            visibleTopicIDs = store.visibleTopicIDs
            expandedOverflowTopicIDs = store.expandedOverflowTopicIDs
            rebuild(store.displayedSheet)
        }
        updateSearchMatches()
        if cameraIsActive, bounds.width > 1, bounds.height > 1 {
            if regainedCamera {
                claimFirstResponderIfAppropriate()
                DispatchQueue.main.async { [weak self] in
                    self?.claimFirstResponderIfAppropriate()
                }
            } else if window?.firstResponder === window, editor == nil {
                claimFirstResponderIfAppropriate(forceWhenWindowResponder: false)
            }
            if regainedCamera, !initialFit {
                // A retained map owns its own camera. Zen/Outline/Tasks may
                // change shared chrome values while it is covered; those are
                // not zoom requests for this view when it becomes active again.
                fitRequest = store.fitRequest
                publishCameraZoom(force: true)
            }
            if initialFit || fitRequest != store.fitRequest {
                let firstFrame = initialFit
                if !firstFrame { hasEstablishedCamera = true }
                // SwiftUI can measure a newly retained canvas with a tiny
                // proposal before assigning its real viewport. Keep the fit
                // request pending until its padded viewport is usable.
                if fitMap(animated: !firstFrame, initialOpen: firstFrame) {
                    initialFit = false
                    fitRequest = store.fitRequest
                    lastFocus = store.focusID
                }
            } else if !store.zoom.isFinite {
                publishCameraZoom(force: true)
            } else if abs(store.zoom - (lastPublishedZoom ?? Double(camera.scale))) > 0.000_001 {
                setZoom(store.zoom)
            }
            if lastFocus != store.focusID {
                lastFocus = store.focusID
                hasEstablishedCamera = true
                // Leaving branch focus should reveal the whole map as smoothly
                // as entering it; nil is an intentional focus destination.
                fitMap()
            }
        }
        if cameraIsActive, let id = store.editingID, id != editingNode, nodes[id] != nil {
            beginEditor(id)
        } else if (!cameraIsActive || (store.editingID == nil && editingAnnotation == nil)), editor != nil {
            finishEditor(commit: false, updateStore: false)
        }
        positionEditor()
        needsDisplay = true
    }

    func updatePalette() {
        let sheet = store?.sheet
        let rawTheme = ThemePalette.lookup(sheet?.theme ?? "aurora")
        let adaptiveEnabled = UserDefaults.standard.object(forKey: "aexus.adaptiveDarkCanvas") as? Bool ?? true
        let systemDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bgTrimmed = sheet?.options.background?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hasCustomNonWhiteBG = bgTrimmed != nil && bgTrimmed != "" && bgTrimmed != "#FFFFFF" && bgTrimmed != "#FFF"
        let useDarkAdapted = adaptiveEnabled && (hostSurface?.isDark ?? systemDark) && !rawTheme.isDark && !hasCustomNonWhiteBG
        let theme = useDarkAdapted ? rawTheme.darkAdapted() : rawTheme
        currentPalette = theme
        let hostPaper = (!hasCustomNonWhiteBG && !rawTheme.isDark) ? hostSurface?.paper.nsColor : nil
        paper = (hasCustomNonWhiteBG ? NSColor.canvasHex(sheet?.options.background) : nil)
            ?? hostPaper
            ?? NSColor.canvasHex(theme.canvas)
            ?? (useDarkAdapted ? CanvasTokens.Colors.darkAdaptivePaper.nsColor : .white)
        rootFill = NSColor.canvasHex(theme.root) ?? .systemIndigo
        rootInk = NSColor.canvasHex(theme.rootText) ?? .white
        ink = (hostPaper != nil ? hostSurface?.primaryInk.nsColor : nil)
            ?? NSColor.canvasHex(theme.topicText)
            ?? .labelColor
        let rgb = paper.usingColorSpace(.deviceRGB)
        themeDark = rgb.map { $0.redComponent * 0.2126 + $0.greenComponent * 0.7152 + $0.blueComponent * 0.0722 < 0.4 } ?? theme.isDark
        palette = theme.branches.compactMap { NSColor.canvasHex($0) }
        solidMainTopics = theme.usesSolidMainTopics
        rainbow = sheet?.options.rainbow ?? true
        rootID = sheet?.root.id
    }
    func effectiveShape(for topic: Topic, depth: Int) -> String {
        let raw = topic.style.shape.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw.lowercased() != "rounded" {
            return canonicalShape(raw)
        }
        if topic.id == rootID { return canonicalShape(currentPalette.rootShape) }
        if depth == 0 && topic.id != store?.focusID { return "rounded" }
        if depth == 1 || topic.id == store?.focusID { return canonicalShape(currentPalette.mainShape) }
        return canonicalShape(currentPalette.subtopicShape)
    }
    func effectiveTapered(for topic: Topic, depth: Int, sheet: Sheet?, skeleton: Skeleton? = nil) -> Bool {
        if let dash = topic.style.branchDash?.lowercased(), dash.contains("dash") || dash.contains("dot") {
            return false
        }
        let resolvedSkeleton = skeleton ?? sheet?.skeleton ?? .mindmap
        guard resolvedSkeleton.supportsTaperedBranches else { return false }
        if topic.style.tapered { return true }
        guard depth == 1 else { return false }
        let sheetDefault = sheet?.taperedDefault ?? true
        return sheetDefault && currentPalette.defaultTapered
    }
    func branchColor(_ branch: Int) -> NSColor {
        guard !palette.isEmpty else { return .systemIndigo }
        return palette[(rainbow ? max(0, branch) : 0) % palette.count]
    }


    // MARK: AppKit entry points
    // Keep overrides on the view; implementation extensions own individual concerns.
    public override func draw(_ dirtyRect: NSRect) { drawCanvas(dirtyRect) }
    public override func updateTrackingAreas() { updateCanvasTrackingAreas() }
    public override func mouseMoved(with event: NSEvent) { handleMouseMoved(with: event) }
    public override func mouseExited(with event: NSEvent) { handleMouseExited(with: event) }
    public override func mouseDown(with event: NSEvent) { handleMouseDown(with: event) }
    public override func mouseDragged(with event: NSEvent) { handleMouseDragged(with: event) }
    public override func mouseUp(with event: NSEvent) { handleMouseUp(with: event) }
    public override func rightMouseDown(with event: NSEvent) { handleRightMouseDown(with: event) }
    public override func rightMouseDragged(with event: NSEvent) { handleRightMouseDragged(with: event) }
    public override func rightMouseUp(with event: NSEvent) { handleRightMouseUp(with: event) }
    public override func otherMouseDown(with event: NSEvent) { handleOtherMouseDown(with: event) }
    public override func otherMouseDragged(with event: NSEvent) { handleOtherMouseDragged(with: event) }
    public override func otherMouseUp(with event: NSEvent) { handleOtherMouseUp(with: event) }
    public override func scrollWheel(with event: NSEvent) { handleScrollWheel(with: event) }
    public override func magnify(with event: NSEvent) { handleMagnify(with: event) }
    public override func smartMagnify(with event: NSEvent) { handleSmartMagnify(with: event) }
    public override func keyDown(with event: NSEvent) { handleKeyDown(with: event) }
    public override func keyUp(with event: NSEvent) { handleKeyUp(with: event) }
    public override func flagsChanged(with event: NSEvent) { handleFlagsChanged(with: event) }
    public override func menu(for event: NSEvent) -> NSMenu? { makeContextMenu(for: event) }
    public override func performKeyEquivalent(with event: NSEvent) -> Bool { handleKeyEquivalent(with: event) }
}
