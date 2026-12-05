import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import MarginCore

// MARK: - MarginNote 4 Four-Action Drag & Drop Snap Zone (`MindMapDropSnapZone`)

public enum MindMapDropSnapZone: Equatable, Sendable {
    /// Dragged onto LEFT 42% of target card -> Signature MarginNote Merge into target card
    case mergeInto(targetID: String)
    /// Dragged onto RIGHT 58% of target card -> Attach as Child of target card
    case attachAsChild(parentID: String)
    /// Dragged near TOP/LEADING edge of target card -> Insert as Sibling BEFORE target card
    case insertSiblingBefore(targetID: String, parentID: String?, insertIndex: Int)
    /// Dragged near BOTTOM/TRAILING edge of target card -> Insert as Sibling AFTER target card
    case insertSiblingAfter(targetID: String, parentID: String?, insertIndex: Int)
    /// Command-dragged onto target card -> Create CrossLink (`#link`) between source/dropped card and target card
    case linkTo(targetID: String)
}

// MARK: - Observable Viewport & Telemetry Controller (`MindMapCanvasController`)

@MainActor
public final class MindMapMinimapViewportTracker: ObservableObject {
    @Published public var revision: UInt64 = 0
    public init() {}
}

@MainActor
public final class MindMapTelemetryState: ObservableObject {
    @Published public var visibleNodeCount: Int = 0
    @Published public var lastFrameRenderMs: Double = 0
    public init() {}
}

@MainActor
public final class MindMapCanvasController: ObservableObject {
    @Published public var zoomScale: CGFloat = 1.0
    public var panOffset: CGPoint = CGPoint(x: 48, y: 48)
    public let minimapTracker = MindMapMinimapViewportTracker()
    public let telemetry = MindMapTelemetryState()
    @Published public var currentLOD: CanvasLODLevel = .highDetail
    @Published public var totalVisibleTreeCount: Int = 0
    public var visibleNodeCount: Int {
        get { telemetry.visibleNodeCount }
        set { telemetry.visibleNodeCount = newValue }
    }
    public var lastFrameRenderMs: Double {
        get { telemetry.lastFrameRenderMs }
        set { telemetry.lastFrameRenderMs = newValue }
    }
    @Published public var selectedCrossLinkID: String? = nil
    @Published public var selectedFrameID: String? = nil
    @Published public var selectionViewportRect: CGRect? = nil
    @Published public var inlineEditingViewportRect: CGRect? = nil
    @Published public var inlineEditingCrossLinkViewportRect: CGRect? = nil
    @Published public var canvasViewportSize: CGSize = .zero
    @Published public var isDraggingCanvasSelection: Bool = false
    @Published public var hasExplicitCanvasSelection: Bool = false

    // Inline editor modal triggers for Canvas quick-edit popovers
    @Published public var inlineEditingNodeID: String? = nil {
        didSet {
            if oldValue != nil && inlineEditingNodeID == nil {
                restoreCanvasFirstResponderIfAppropriate()
            }
        }
    }
    @Published public var inlineEditingCrossLinkID: String? = nil {
        didSet {
            if oldValue != nil && inlineEditingCrossLinkID == nil {
                restoreCanvasFirstResponderIfAppropriate()
            }
        }
    }
    @Published public var inlineEditingFrameID: String? = nil {
        didSet {
            if oldValue != nil && inlineEditingFrameID == nil {
                restoreCanvasFirstResponderIfAppropriate()
            }
        }
    }

    public weak var canvasNSView: NSView?
    weak var attachedNSView: MindMapInfiniteCanvasNSView? {
        didSet { canvasNSView = attachedNSView }
    }

    public init() {}

    public func restoreCanvasFirstResponderIfAppropriate() {
        let attemptRestore: @MainActor () -> Void = { [weak self] in
            guard let self,
                  self.inlineEditingNodeID == nil,
                  self.inlineEditingCrossLinkID == nil,
                  self.inlineEditingFrameID == nil,
                  let canvas = (self.canvasNSView as? MindMapInfiniteCanvasNSView) ?? self.attachedNSView,
                  canvas.isCanvasActiveForInput,
                  let win = canvas.window else { return }
            let fr = win.firstResponder
            if fr === canvas { return }
            let isDetachedTextEditor: Bool = {
                if let tv = fr as? NSTextView {
                    if tv.window == nil { return true }
                    if let delegateView = tv.delegate as? NSView {
                        return delegateView.window == nil || delegateView.isHiddenOrHasHiddenAncestor
                    }
                }
                if let respView = fr as? NSView {
                    return respView.window == nil || respView.isHiddenOrHasHiddenAncestor
                }
                return false
            }()
            if fr == nil || fr === win || fr === win.contentView || isDetachedTextEditor {
                _ = win.makeFirstResponder(canvas)
            }
        }
        attemptRestore()
        DispatchQueue.main.async {
            attemptRestore()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                attemptRestore()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                attemptRestore()
            }
        }
    }

    public func zoomIn() {
        attachedNSView?.zoomAroundViewportCenter(factor: 1.22)
    }

    public func zoomOut() {
        attachedNSView?.zoomAroundViewportCenter(factor: 1.0 / 1.22)
    }

    public func resetZoom100() {
        attachedNSView?.setZoomAroundViewportCenter(targetScale: 1.0)
    }

    public func fitAllInView() {
        attachedNSView?.fitWorldBoundsInViewport(animated: true)
    }

    public func centerOnNode(_ nodeID: String, triggerPulse: Bool = true) {
        attachedNSView?.flyToNode(nodeID, triggerPulse: triggerPulse)
    }

    public func panToWorldCenter(_ worldPt: CGPoint) {
        attachedNSView?.panViewportCenter(toWorldPoint: worldPt)
    }

    public func beginInlineEditingNode(_ nodeID: String) {
        if let nsView = attachedNSView {
            nsView.ensureNodeVisibleForInlineEdit(nodeID)
            if let sr = nsView.viewportRectForNode(nodeID) {
                inlineEditingViewportRect = sr
            }
        }
        inlineEditingNodeID = nodeID
    }

    public func beginInlineEditingCrossLink(_ linkID: String) {
        selectedCrossLinkID = linkID
        if let nsView = attachedNSView {
            inlineEditingCrossLinkViewportRect = nsView.viewportRectForCrossLink(linkID)
        }
        inlineEditingCrossLinkID = linkID
    }
}
