import SwiftUI
import AppKit
import QuartzCore
import MarginCore
import ReaderEngine
import MindMapEngine

// MARK: - Visibility Mode for Zero-Teardown Persistent AppKit Split Stage

public enum WorkspaceSplitVisibilityMode: Equatable, Sendable {
    case bothVisible
    case docOnly
    case synthOnly
}

// MARK: - Window Drag Helper for Collapsed Traffic-Lights Header Band

private struct WorkspaceCollapsedHeaderDragView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DragNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.zoom(nil)
                return
            }
            window?.performDrag(with: event)
        }
    }
}

// MARK: - Native AppKit NSSplitView Bridge (120Hz Live Drag + 1px Hairline Seam + Soft Hover Grabber)

public struct WorkspaceNativeSplitView<DocPane: View, SynthPane: View>: NSViewRepresentable {
    public let orientation: SplitOrientation
    public let visibilityMode: WorkspaceSplitVisibilityMode
    @Binding public var ratio: Double
    /// Temporary minimum width requested for the synthesis (mind-map) pane while an
    /// embedded side panel (Format Inspector / Marker drawer) is open. Borrows space
    /// from the document pane without overwriting the user's persisted `ratio`, and
    /// restores the exact `ratio` when returned to `0`.
    public let borrowedMinSynthWidth: CGFloat
    public let minFraction: Double
    public let maxFraction: Double
    public let dividerColor: NSColor
    public let grabberIdleColor: NSColor
    public let grabberPillSurfaceColor: NSColor
    public let grabberActiveColor: NSColor
    public let docBackgroundColor: NSColor
    public let synthBackgroundColor: NSColor
    public let subToolbarBackgroundColor: NSColor
    /// Supply only when both hosted panes observe their own content changes.
    /// A nil identity preserves normal root-view updates for general callers.
    public let observedContentIdentity: ObjectIdentifier?
    public let docPane: DocPane
    public let synthPane: SynthPane

    public var isVerticalDivider: Bool {
        orientation.isHorizontalSplit
    }

    public var isDocFirst: Bool {
        orientation == .leftDocRightMap || orientation == .topDocBottomMap
    }

    public var goldenResetRatio: Double {
        MarginTokens.SplitStage.goldenResetRatio
    }

    public init(
        orientation: SplitOrientation,
        visibilityMode: WorkspaceSplitVisibilityMode = .bothVisible,
        ratio: Binding<Double>,
        borrowedMinSynthWidth: CGFloat = 0,
        minFraction: Double = 0.16,
        maxFraction: Double = 0.84,
        dividerColor: NSColor,
        grabberIdleColor: NSColor = MarginTokens.palette(for: .lightWhite).splitHandleIdle.nsColor,
        grabberPillSurfaceColor: NSColor = MarginTokens.palette(for: .lightWhite).cardElevatedBackground.nsColor,
        grabberActiveColor: NSColor = MarginTokens.palette(for: .lightWhite).accent.nsColor,
        docBackgroundColor: NSColor,
        synthBackgroundColor: NSColor,
        subToolbarBackgroundColor: NSColor = MarginTokens.palette(for: .lightWhite).docTabStripBackground.nsColor,
        observedContentIdentity: ObjectIdentifier? = nil,
        @ViewBuilder docPane: () -> DocPane,
        @ViewBuilder synthPane: () -> SynthPane
    ) {
        self.orientation = orientation
        self.visibilityMode = visibilityMode
        self._ratio = ratio
        self.borrowedMinSynthWidth = borrowedMinSynthWidth
        self.minFraction = minFraction
        self.maxFraction = maxFraction
        self.dividerColor = dividerColor
        self.grabberIdleColor = grabberIdleColor
        self.grabberPillSurfaceColor = grabberPillSurfaceColor
        self.grabberActiveColor = grabberActiveColor
        self.docBackgroundColor = docBackgroundColor
        self.synthBackgroundColor = synthBackgroundColor
        self.subToolbarBackgroundColor = subToolbarBackgroundColor
        self.observedContentIdentity = observedContentIdentity
        self.docPane = docPane()
        self.synthPane = synthPane()
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> WorkspaceInteractiveSplitNSView {
        let splitView = WorkspaceInteractiveSplitNSView()
        splitView.identifier = NSUserInterfaceItemIdentifier("study.splitContainer")
        splitView.isVertical = isVerticalDivider
        splitView.dividerStyle = .thin
        applyColors(to: splitView)
        splitView.delegate = context.coordinator
        splitView.onDoubleClickDivider = { [weak coordinator = context.coordinator] in
            coordinator?.resetToGoldenRatio()
        }
        splitView.onEndDividerDrag = { [weak coordinator = context.coordinator] in
            coordinator?.flushPendingDragRatio()
        }
        splitView.onDidLayoutSubviews = { [weak coordinator = context.coordinator] in
            guard let coordinator,
                  !coordinator.isUserDraggingDivider,
                  coordinator.splitView?.isDraggingDivider != true else { return }
            coordinator.applyRatioIfNeeded(force: false)
        }

        let hostDoc = NSHostingView(rootView: docPane)
        let hostSynth = NSHostingView(rootView: synthPane)
        hostDoc.identifier = NSUserInterfaceItemIdentifier("study.documentPane")
        hostSynth.identifier = NSUserInterfaceItemIdentifier("study.synthesisPane")
        hostDoc.safeAreaRegions = []
        hostSynth.safeAreaRegions = []
        hostDoc.sizingOptions = []
        hostSynth.sizingOptions = []
        hostDoc.translatesAutoresizingMaskIntoConstraints = true
        hostSynth.translatesAutoresizingMaskIntoConstraints = true
        hostDoc.autoresizingMask = [.width, .height]
        hostSynth.autoresizingMask = [.width, .height]

        if isDocFirst {
            splitView.addArrangedSubview(hostDoc)
            splitView.addArrangedSubview(hostSynth)
        } else {
            splitView.addArrangedSubview(hostSynth)
            splitView.addArrangedSubview(hostDoc)
        }
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        context.coordinator.hostDoc = hostDoc
        context.coordinator.hostSynth = hostSynth
        context.coordinator.splitView = splitView
        context.coordinator.currentIsDocFirst = isDocFirst
        context.coordinator.currentVisibilityMode = visibilityMode
        context.coordinator.currentObservedContentIdentity = observedContentIdentity
        context.coordinator.lastAppliedRatio = ratio
        context.coordinator.lastBorrowedMinSynthWidth = borrowedMinSynthWidth

        hostDoc.isHidden = (visibilityMode == .synthOnly)
        hostSynth.isHidden = (visibilityMode == .docOnly)
        splitView.refreshGrabberOverlay()

        DispatchQueue.main.async {
            splitView.adjustSubviews()
            if visibilityMode == .bothVisible {
                context.coordinator.applyRatioIfNeeded(force: true)
            }
            splitView.refreshGrabberOverlay()
            splitView.window?.invalidateCursorRects(for: splitView)
        }
        return splitView
    }

    public func updateNSView(_ splitView: WorkspaceInteractiveSplitNSView, context: Context) {
        context.coordinator.parent = self
        // The workspace panes already observe the same store. Replacing both
        // roots for every page/zoom/selection publication schedules a second
        // SwiftUI update and can disturb the native reader during interaction.
        if observedContentIdentity == nil || context.coordinator.currentObservedContentIdentity != observedContentIdentity {
            context.coordinator.hostDoc?.rootView = docPane
            context.coordinator.hostSynth?.rootView = synthPane
            context.coordinator.currentObservedContentIdentity = observedContentIdentity
        }
        applyColors(to: splitView)

        var layoutChanged = false

        if context.coordinator.currentIsDocFirst != isDocFirst,
           let hostDoc = context.coordinator.hostDoc,
           let hostSynth = context.coordinator.hostSynth {
            context.coordinator.isProgrammaticAdjustment = true
            splitView.subviews = isDocFirst ? [hostDoc, hostSynth] : [hostSynth, hostDoc]
            context.coordinator.currentIsDocFirst = isDocFirst
            context.coordinator.isProgrammaticAdjustment = false
            layoutChanged = true
        }

        if context.coordinator.currentVisibilityMode != visibilityMode,
           let hostDoc = context.coordinator.hostDoc,
           let hostSynth = context.coordinator.hostSynth {
            context.coordinator.isProgrammaticAdjustment = true
            hostDoc.isHidden = (visibilityMode == .synthOnly)
            hostSynth.isHidden = (visibilityMode == .docOnly)
            context.coordinator.currentVisibilityMode = visibilityMode
            context.coordinator.isProgrammaticAdjustment = false
            layoutChanged = true
        }

        if splitView.isVertical != isVerticalDivider {
            context.coordinator.isProgrammaticAdjustment = true
            splitView.isVertical = isVerticalDivider
            context.coordinator.isProgrammaticAdjustment = false
            layoutChanged = true
        }

        let borrowChanged = abs(context.coordinator.lastBorrowedMinSynthWidth - borrowedMinSynthWidth) > 0.5
        if borrowChanged {
            if borrowedMinSynthWidth <= 0.5 {
                context.coordinator.didManuallyAdjustDuringBorrow = false
            }
            context.coordinator.lastBorrowedMinSynthWidth = borrowedMinSynthWidth
        }

        if layoutChanged {
            context.coordinator.isProgrammaticAdjustment = true
            splitView.adjustSubviews()
            context.coordinator.isProgrammaticAdjustment = false
            if visibilityMode == .bothVisible {
                context.coordinator.applyRatioIfNeeded(force: true, animated: false)
            }
            splitView.refreshGrabberOverlay()
            splitView.window?.invalidateCursorRects(for: splitView)
        } else if visibilityMode == .bothVisible && !context.coordinator.isUserDraggingDivider {
            context.coordinator.applyRatioIfNeeded(force: borrowChanged, animated: borrowChanged)
            splitView.refreshGrabberOverlay()
        } else {
            splitView.refreshGrabberOverlay()
        }
    }

    private func applyColors(to splitView: WorkspaceInteractiveSplitNSView) {
        splitView.customDividerColor = dividerColor
        splitView.grabberIdleColor = grabberIdleColor
        splitView.grabberPillSurfaceColor = grabberPillSurfaceColor
        splitView.grabberActiveColor = grabberActiveColor
        splitView.subToolbarBackgroundColor = subToolbarBackgroundColor
        splitView.leadingPaneBackground = isDocFirst ? docBackgroundColor : synthBackgroundColor
        splitView.trailingPaneBackground = isDocFirst ? synthBackgroundColor : docBackgroundColor
    }

    @MainActor
    public final class Coordinator: NSObject, NSSplitViewDelegate {
        var parent: WorkspaceNativeSplitView
        weak var splitView: WorkspaceInteractiveSplitNSView?
        var hostDoc: NSHostingView<DocPane>?
        var hostSynth: NSHostingView<SynthPane>?
        var currentIsDocFirst: Bool = false
        var currentVisibilityMode: WorkspaceSplitVisibilityMode = .bothVisible
        var currentObservedContentIdentity: ObjectIdentifier?
        var isUserDraggingDivider = false
        var isProgrammaticAdjustment = false
        var lastAppliedRatio: Double = 0.54
        var lastBorrowedMinSynthWidth: CGFloat = 0
        var didManuallyAdjustDuringBorrow = false
        var pendingDraggedRatio: Double? = nil

        init(parent: WorkspaceNativeSplitView) {
            self.parent = parent
        }

        private func availableSplitLength(in splitView: NSSplitView) -> CGFloat {
            let axisLength = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
            guard axisLength.isFinite else { return 0 }
            return max(0, axisLength - splitView.dividerThickness)
        }

        private func dividerPositionRange(in splitView: NSSplitView) -> ClosedRange<CGFloat> {
            let available = availableSplitLength(in: splitView)
            let lowerFraction = parent.minFraction.isFinite ? min(1, max(0, parent.minFraction)) : 0
            let upperFraction = parent.maxFraction.isFinite ? min(1, max(lowerFraction, parent.maxFraction)) : 1
            let minimumPaneLength = min(MarginTokens.SplitStage.minimumPaneLength, available * 0.5)
            let lower = max(minimumPaneLength, available * CGFloat(lowerFraction))
            let upper = min(available - minimumPaneLength, available * CGFloat(upperFraction))
            guard lower <= upper else {
                let fallback = available * CGFloat(min(upperFraction, max(lowerFraction, 0.5)))
                return fallback...fallback
            }
            return lower...upper
        }

        private func constrainedDividerPosition(_ proposedPosition: CGFloat, in splitView: NSSplitView) -> CGFloat {
            let range = dividerPositionRange(in: splitView)
            let candidate = proposedPosition.isFinite ? proposedPosition : (range.lowerBound + range.upperBound) * 0.5
            return min(range.upperBound, max(range.lowerBound, candidate))
        }

        @MainActor final class DisplayLinkProxy: NSObject {
            weak var coordinator: Coordinator?
            init(coordinator: Coordinator) { self.coordinator = coordinator; super.init() }
            @objc func tick(_ link: CADisplayLink) {
                guard let coordinator else { link.invalidate(); return }
                coordinator.stepDividerAnimation(at: link.targetTimestamp)
            }
        }

        private lazy var displayLinkProxy = DisplayLinkProxy(coordinator: self)
        private var dividerDisplayLink: CADisplayLink?
        private var dividerAnimationStartTime: CFTimeInterval = 0
        private var dividerAnimationDuration: CFTimeInterval = 0
        private var dividerAnimationStartPosition: CGFloat = 0
        private var dividerAnimationTargetPosition: CGFloat = 0
        private var dividerAnimationCommitUserRatio = false

        func cancelResetAnimation() {
            dividerDisplayLink?.invalidate()
            dividerDisplayLink = nil
        }

        /// Computes the target divider position combining the user's persisted `parent.ratio`
        /// with any temporary horizontal width borrowed for the embedded side panel.
        func effectiveDividerPosition(in splitView: NSSplitView) -> CGFloat {
            let available = availableSplitLength(in: splitView)
            let userPosition = constrainedDividerPosition(available * CGFloat(parent.ratio), in: splitView)
            guard splitView.isVertical,
                  parent.visibilityMode == .bothVisible,
                  !didManuallyAdjustDuringBorrow,
                  parent.borrowedMinSynthWidth > 0 else {
                return userPosition
            }
            let minDocWidth = min(MarginTokens.SplitStage.minimumDocumentPaneWhileBorrowing, available * 0.45)
            let maxBorrowableSynth = max(0, available - minDocWidth)
            let targetSynthWidth = min(parent.borrowedMinSynthWidth, maxBorrowableSynth)
            let proposed: CGFloat
            if parent.isDocFirst {
                // Subview 0 = Document, Subview 1 = Synthesis (width = available - pos)
                let currentSynthWidth = available - userPosition
                proposed = currentSynthWidth < targetSynthWidth
                    ? (available - targetSynthWidth)
                    : userPosition
            } else {
                // Subview 0 = Synthesis (width = pos), Subview 1 = Document
                proposed = userPosition < targetSynthWidth ? targetSynthWidth : userPosition
            }
            return constrainedDividerPosition(proposed, in: splitView)
        }

        private func animateDivider(to targetPosition: CGFloat, in splitView: WorkspaceInteractiveSplitNSView, commitUserRatio: Bool) {
            cancelResetAnimation()
            let available = availableSplitLength(in: splitView)
            guard available > 40 else { return }
            let clampedTarget = constrainedDividerPosition(targetPosition, in: splitView)
            let targetRatio = Double(clampedTarget / available)
            let startPosition = splitView.isVertical ? splitView.subviews[0].frame.width : splitView.subviews[0].frame.height

            let shouldAnimate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                && NSApp?.activationPolicy() != .prohibited
                && (splitView.window?.isVisible ?? false)
                && abs(clampedTarget - startPosition) > 1.5

            if !shouldAnimate {
                isProgrammaticAdjustment = true
                splitView.setPosition(clampedTarget, ofDividerAt: 0)
                isProgrammaticAdjustment = false
                lastAppliedRatio = targetRatio
                if commitUserRatio {
                    parent.ratio = targetRatio
                }
                splitView.refreshGrabberOverlay()
                splitView.invalidateDividerCursorRectsIfNeeded()
                return
            }

            dividerAnimationStartTime = CACurrentMediaTime()
            dividerAnimationDuration = max(0.06, MarginTokens.Motion.splitResetDuration)
            dividerAnimationStartPosition = startPosition
            dividerAnimationTargetPosition = clampedTarget
            dividerAnimationCommitUserRatio = commitUserRatio
            let link = splitView.displayLink(target: displayLinkProxy, selector: #selector(DisplayLinkProxy.tick(_:)))
            let maximum = Float(max(30, min(120, splitView.window?.screen?.maximumFramesPerSecond ?? 60)))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(60, maximum),
                maximum: maximum,
                preferred: maximum
            )
            link.add(to: .main, forMode: .common)
            dividerDisplayLink = link
        }

        private func stepDividerAnimation(at timestamp: CFTimeInterval) {
            guard let splitView,
                  parent.visibilityMode == .bothVisible,
                  splitView.subviews.count == 2,
                  !isUserDraggingDivider else {
                cancelResetAnimation()
                return
            }
            let now = max(CACurrentMediaTime(), timestamp)
            let elapsed = max(0, now - dividerAnimationStartTime)
            let progress = min(1.0, max(0.0, elapsed / dividerAnimationDuration))
            let eased = 1.0 - pow(1.0 - progress, 3.0)
            let pos = dividerAnimationStartPosition
                + (dividerAnimationTargetPosition - dividerAnimationStartPosition) * CGFloat(eased)
            isProgrammaticAdjustment = true
            splitView.setPosition(pos, ofDividerAt: 0)
            isProgrammaticAdjustment = false
            splitView.refreshGrabberOverlay()

            if progress >= 1.0 {
                let commitUserRatio = dividerAnimationCommitUserRatio
                let targetPosition = dividerAnimationTargetPosition
                cancelResetAnimation()
                let finalAvailable = availableSplitLength(in: splitView)
                if finalAvailable > 40 {
                    let finalRatio = Double(targetPosition / finalAvailable)
                    lastAppliedRatio = finalRatio
                    if commitUserRatio {
                        parent.ratio = finalRatio
                    }
                }
                splitView.invalidateDividerCursorRectsIfNeeded()
            }
        }

        func resetToGoldenRatio() {
            didManuallyAdjustDuringBorrow = false
            guard let splitView,
                  parent.visibilityMode == .bothVisible,
                  splitView.subviews.count == 2 else { return }
            let available = availableSplitLength(in: splitView)
            guard available > 40 else { return }
            let targetPosition = constrainedDividerPosition(available * CGFloat(parent.goldenResetRatio), in: splitView)
            animateDivider(to: targetPosition, in: splitView, commitUserRatio: true)
        }

        func applyRatioIfNeeded(force: Bool, animated: Bool = false) {
            guard !isProgrammaticAdjustment,
                  !isUserDraggingDivider,
                  parent.visibilityMode == .bothVisible,
                  let splitView,
                  !splitView.isDraggingDivider,
                  splitView.subviews.count == 2 else { return }
            let available = availableSplitLength(in: splitView)
            guard available > 60 else { return }
            let targetPosition = effectiveDividerPosition(in: splitView)
            let currentSize = splitView.isVertical ? splitView.subviews[0].frame.width : splitView.subviews[0].frame.height
            if force || abs(currentSize - targetPosition) > 1.0 {
                if animated {
                    animateDivider(to: targetPosition, in: splitView, commitUserRatio: false)
                } else {
                    cancelResetAnimation()
                    isProgrammaticAdjustment = true
                    splitView.setPosition(targetPosition, ofDividerAt: 0)
                    isProgrammaticAdjustment = false
                    lastAppliedRatio = Double(targetPosition / available)
                }
            }
        }

        public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
            true
        }

        public func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
            parent.visibilityMode != .bothVisible
        }

        public func splitView(
            _ splitView: NSSplitView,
            effectiveRect proposedEffectiveRect: NSRect,
            forDrawnRect drawnRect: NSRect,
            ofDividerAt dividerIndex: Int
        ) -> NSRect {
            guard parent.visibilityMode == .bothVisible else { return .zero }
            let slop = MarginTokens.SplitStage.dividerHitSlop
            return splitView.isVertical
                ? drawnRect.insetBy(dx: -slop, dy: 0)
                : drawnRect.insetBy(dx: 0, dy: -slop)
        }

        public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            dividerPositionRange(in: splitView).lowerBound
        }

        public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            dividerPositionRange(in: splitView).upperBound
        }

        public func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
            let available = availableSplitLength(in: splitView)
            guard available > 0 else { return 0 }
            var fraction = Double(constrainedDividerPosition(proposedPosition, in: splitView) / available)
            if !isProgrammaticAdjustment && !NSEvent.modifierFlags.contains(.option) {
                for snap in MarginTokens.SplitStage.snapRatios where abs(fraction - snap) < MarginTokens.SplitStage.snapTolerance {
                    fraction = snap
                    break
                }
            }
            return constrainedDividerPosition(CGFloat(fraction) * available, in: splitView)
        }

        public func splitViewWillResizeSubviews(_ notification: Notification) {
            if !isProgrammaticAdjustment, splitView?.isDraggingDivider == true {
                cancelResetAnimation()
                isUserDraggingDivider = true
            }
        }

        public func splitViewDidResizeSubviews(_ notification: Notification) {
            guard let splitView else { return }
            splitView.refreshGrabberOverlay()
            splitView.invalidateDividerCursorRectsIfNeeded()
            guard !isProgrammaticAdjustment,
                  parent.visibilityMode == .bothVisible,
                  splitView.subviews.count == 2 else { return }
            let available = availableSplitLength(in: splitView)
            guard available > 60 else { return }
            if !isUserDraggingDivider {
                applyRatioIfNeeded(force: false)
                splitView.refreshGrabberOverlay()
                return
            }
            let firstLength = splitView.isVertical ? splitView.subviews[0].frame.width : splitView.subviews[0].frame.height
            let position = constrainedDividerPosition(firstLength, in: splitView)
            let newRatio = Double(position / available)
            lastAppliedRatio = newRatio
            pendingDraggedRatio = newRatio
        }

        func flushPendingDragRatio() {
            if let finalRatio = pendingDraggedRatio {
                pendingDraggedRatio = nil
                if parent.borrowedMinSynthWidth > 0.5 {
                    didManuallyAdjustDuringBorrow = true
                }
                if abs(parent.ratio - finalRatio) > 0.000_001 {
                    parent.ratio = finalRatio
                }
            }
            isUserDraggingDivider = false
            splitView?.isDraggingDivider = false
            splitView?.refreshGrabberOverlay()
        }
    }
}

// MARK: - 1:1 MarginNote 4 Interactive Split Divider (`1px` Hairline Seam + Hover-Only Soft Capsule Grabber)

public final class WorkspaceInteractiveSplitNSView: NSSplitView {
    public var customDividerColor: NSColor = MarginTokens.palette(for: .lightWhite).divider.nsColor {
        didSet { if oldValue != customDividerColor { needsDisplay = true; refreshGrabberOverlay() } }
    }
    public var grabberIdleColor: NSColor = MarginTokens.palette(for: .lightWhite).splitHandleIdle.nsColor {
        didSet { if oldValue != grabberIdleColor { needsDisplay = true; refreshGrabberOverlay() } }
    }
    public var grabberPillSurfaceColor: NSColor = MarginTokens.palette(for: .lightWhite).cardElevatedBackground.nsColor {
        didSet { if oldValue != grabberPillSurfaceColor { needsDisplay = true; refreshGrabberOverlay() } }
    }
    public var grabberActiveColor: NSColor = MarginTokens.palette(for: .lightWhite).accent.nsColor {
        didSet { if oldValue != grabberActiveColor { needsDisplay = true; refreshGrabberOverlay() } }
    }
    public var leadingPaneBackground: NSColor = .clear {
        didSet { if oldValue != leadingPaneBackground { needsDisplay = true } }
    }
    public var trailingPaneBackground: NSColor = .clear {
        didSet { if oldValue != trailingPaneBackground { needsDisplay = true } }
    }
    public var subToolbarBackgroundColor: NSColor = MarginTokens.palette(for: .lightWhite).docTabStripBackground.nsColor {
        didSet { if oldValue != subToolbarBackgroundColor { needsDisplay = true } }
    }
    public var isDraggingDivider: Bool = false {
        didSet {
            if oldValue != isDraggingDivider {
                needsDisplay = true
                refreshGrabberOverlay()
            }
        }
    }
    private var isHoveringDivider: Bool = false {
        didSet {
            if oldValue != isHoveringDivider {
                needsDisplay = true
                refreshGrabberOverlay()
            }
        }
    }

    public var onDoubleClickDivider: (() -> Void)?
    public var onEndDividerDrag: (() -> Void)?
    public var onDidLayoutSubviews: (() -> Void)?
    private var dividerTrackingArea: NSTrackingArea?

    private let grabberPillLayer = CALayer()
    private let grabberCoreLayer = CALayer()
    private var didSetupGrabberLayers = false
    private var lastCursorHitRect: NSRect = .null

    func invalidateDividerCursorRectsIfNeeded() {
        let current = currentDividerHitRect ?? .null
        if current.isNull != lastCursorHitRect.isNull
            || abs(current.origin.x - lastCursorHitRect.origin.x) > 0.5
            || abs(current.origin.y - lastCursorHitRect.origin.y) > 0.5
            || abs(current.size.width - lastCursorHitRect.size.width) > 0.5
            || abs(current.size.height - lastCursorHitRect.size.height) > 0.5 {
            lastCursorHitRect = current
            window?.invalidateCursorRects(for: self)
        }
    }

    public override var dividerColor: NSColor {
        customDividerColor
    }

    public override var dividerThickness: CGFloat {
        1.0
    }

    public override func layout() {
        super.layout()
        onDidLayoutSubviews?()
        refreshGrabberOverlay()
    }

    private func ensureGrabberLayersIfNeeded() {
        if !wantsLayer {
            wantsLayer = true
        }
        guard let hostLayer = layer else { return }
        if !didSetupGrabberLayers {
            didSetupGrabberLayers = true
            let noAnim: [String: CAAction] = [
                "bounds": NSNull(),
                "position": NSNull(),
                "frame": NSNull(),
                "hidden": NSNull(),
                "backgroundColor": NSNull(),
                "borderColor": NSNull(),
                "cornerRadius": NSNull()
            ]
            grabberPillLayer.actions = noAnim
            grabberCoreLayer.actions = noAnim
            grabberPillLayer.zPosition = 200
            grabberPillLayer.opacity = 0
            grabberPillLayer.isHidden = false
            grabberPillLayer.addSublayer(grabberCoreLayer)
        }
        if grabberPillLayer.superlayer !== hostLayer {
            hostLayer.addSublayer(grabberPillLayer)
        }
    }

    func refreshGrabberOverlay() {
        ensureGrabberLayersIfNeeded()
        let active = isHoveringDivider || isDraggingDivider
        let canDisplay = subviews.count == 2
            && !subviews[0].isHidden
            && !subviews[1].isHidden
            && bounds.width > 40
            && bounds.height > 40
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || NSApp?.activationPolicy() == .prohibited

        guard active && canDisplay else {
            CATransaction.begin()
            CATransaction.setDisableActions(reduceMotion)
            CATransaction.setAnimationDuration(MarginTokens.Motion.microHoverDuration)
            grabberPillLayer.opacity = 0
            CATransaction.commit()
            return
        }

        let scale = window?.backingScaleFactor ?? 2.0
        grabberPillLayer.contentsScale = scale
        grabberCoreLayer.contentsScale = scale

        if isVertical {
            let seamCenterX = subviews[0].frame.maxX + dividerThickness * 0.5
            let subbarOffset = min(MarginTokens.mindMapSubToolbarHeight, bounds.height * 0.25)
            let bodyMidY = isFlipped
                ? (subbarOffset + (bounds.height - subbarOffset) * 0.5)
                : ((bounds.height - subbarOffset) * 0.5)
            let barW: CGFloat = isDraggingDivider ? 3.5 : 3.0
            let barH: CGFloat = isDraggingDivider ? 42.0 : 32.0
            let pillFrame = NSRect(
                x: round((seamCenterX - barW * 0.5) * scale) / scale,
                y: round((bodyMidY - barH * 0.5) * scale) / scale,
                width: barW,
                height: barH
            )
            grabberPillLayer.frame = pillFrame
            grabberPillLayer.cornerRadius = barW * 0.5
            grabberPillLayer.borderWidth = 0
            grabberPillLayer.backgroundColor = (isDraggingDivider ? grabberActiveColor : grabberIdleColor.withAlphaComponent(0.88)).cgColor
            grabberCoreLayer.isHidden = true
        } else {
            let seamCenterY = subviews[0].frame.maxY + dividerThickness * 0.5
            let barW: CGFloat = isDraggingDivider ? 42.0 : 32.0
            let barH: CGFloat = isDraggingDivider ? 3.5 : 3.0
            let pillFrame = NSRect(
                x: round((bounds.midX - barW * 0.5) * scale) / scale,
                y: round((seamCenterY - barH * 0.5) * scale) / scale,
                width: barW,
                height: barH
            )
            grabberPillLayer.frame = pillFrame
            grabberPillLayer.cornerRadius = barH * 0.5
            grabberPillLayer.borderWidth = 0
            grabberPillLayer.backgroundColor = (isDraggingDivider ? grabberActiveColor : grabberIdleColor.withAlphaComponent(0.88)).cgColor
            grabberCoreLayer.isHidden = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(reduceMotion)
        CATransaction.setAnimationDuration(MarginTokens.Motion.microHoverDuration)
        grabberPillLayer.opacity = 1
        CATransaction.commit()
    }

    private var currentDividerHitRect: NSRect? {
        guard subviews.count == 2, !subviews[0].isHidden, !subviews[1].isHidden else { return nil }
        let slop = MarginTokens.SplitStage.dividerHitSlop
        if isVertical {
            let x = subviews[0].frame.maxX
            return NSRect(x: x - slop, y: bounds.minY, width: dividerThickness + slop * 2, height: bounds.height)
        } else {
            let y = subviews[0].frame.maxY
            return NSRect(x: bounds.minX, y: y - slop, width: bounds.width, height: dividerThickness + slop * 2)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = dividerTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        dividerTrackingArea = area
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if let hitRect = currentDividerHitRect {
            addCursorRect(hitRect, cursor: isVertical ? .resizeLeftRight : .resizeUpDown)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let pt = convert(event.locationInWindow, from: nil)
        if let hitRect = currentDividerHitRect {
            isHoveringDivider = hitRect.contains(pt)
        } else {
            isHoveringDivider = false
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHoveringDivider = false
    }

    public override func drawDivider(in rect: NSRect) {
        let active = isHoveringDivider || isDraggingDivider
        let lineWidth = 1.0 / max(1.0, window?.backingScaleFactor ?? 2.0)

        if isVertical {
            // Fill the unused divider band, keeping the seam one backing pixel wide.
            let remX = rect.minX + lineWidth
            let remW = max(0, rect.maxX - remX)
            if remW > 0 {
                trailingPaneBackground.setFill()
                NSRect(x: remX, y: rect.minY, width: remW, height: rect.height).fill()

                let subbarHeight = min(MarginTokens.mindMapSubToolbarHeight, max(0, rect.height))
                if subbarHeight > 0 {
                    let bandY = isFlipped ? rect.minY : rect.maxY - subbarHeight
                    subToolbarBackgroundColor.setFill()
                    NSRect(x: remX, y: bandY, width: remW, height: subbarHeight).fill()
                    let borderHeight = min(lineWidth, subbarHeight)
                    let borderY = isFlipped ? (bandY + subbarHeight - borderHeight) : bandY
                    customDividerColor.setFill()
                    NSRect(x: remX, y: borderY, width: remW, height: borderHeight).fill()
                }
            }

            (active ? grabberActiveColor.withAlphaComponent(0.75) : customDividerColor).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: min(lineWidth, rect.width), height: rect.height).fill()
        } else {
            let remY = rect.minY + lineWidth
            let remH = max(0, rect.maxY - remY)
            if remH > 0 {
                trailingPaneBackground.setFill()
                NSRect(x: rect.minX, y: remY, width: rect.width, height: remH).fill()
            }

            (active ? grabberActiveColor.withAlphaComponent(0.75) : customDividerColor).setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(lineWidth, rect.height)).fill()
        }
    }

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hitRect = currentDividerHitRect, hitRect.contains(point) else {
            super.mouseDown(with: event)
            return
        }
        if event.clickCount == 2 {
            onDoubleClickDivider?()
            return
        }
        isDraggingDivider = true
        defer {
            isDraggingDivider = false
            onEndDividerDrag?()
        }
        super.mouseDown(with: event)
    }
}

// MARK: - Hosted Document Reader Stage with Adaptive Trailing Page Finder

private struct WorkspaceHostedDocStage: View {
    @ObservedObject var store: MarginWorkspaceStore

    private var hasReadableMountedDocument: Bool {
        guard let document = store.activeDocument,
              !document.isTrashed,
              store.activeStudySet?.documentIDs.contains(document.id) == true else {
            return false
        }
        return store.mountedDocuments.contains {
            $0.id == document.id && !$0.isTrashed
        }
    }

    private var minimumReaderPaneWidth: CGFloat {
        guard let referenceID = store.secondaryReferenceDocumentID,
              referenceID != store.activeDocument?.id,
              store.mountedDocuments.contains(where: { $0.id == referenceID && !$0.isTrashed })
                || store.documents.contains(where: { $0.id == referenceID && !$0.isTrashed }) else {
            return 260
        }
        // ReaderCore uses 260 pt for the primary and 240 pt for the reference.
        return 260 + 240 + 8
    }

    var body: some View {
        let palette = store.palette
        let hasReadableDocument = hasReadableMountedDocument
        let showsPageFinder = store.activeDocument?.format != .media
            && store.isLeftDrawerOpen && hasReadableDocument && !store.isReaderImmersive

        VStack(spacing: 0) {
            if store.isPDFPageOrganizerExpanded || (store.readerShowsDocumentTabs && !store.isReaderImmersive) {
                DocumentTabStripView(store: store)
                    .frame(height: MarginTokens.mindMapSubToolbarHeight)
            }

            if store.isPDFPageOrganizerExpanded, store.activeDocument?.format == .pdf {
                ReaderSideDrawerView(store: store, expandedOrganizer: true)
            } else {
                GeometryReader { geometry in
                    let stageWidth = max(0, geometry.size.width)
                    let stageHeight = max(0, geometry.size.height)
                    let finderWidth = min(MarginTokens.sideDrawerWidth, stageWidth)
                    let docksFinder = stageWidth >= MarginTokens.sideDrawerWidth + minimumReaderPaneWidth
                    let reservedWidth = showsPageFinder && docksFinder ? MarginTokens.sideDrawerWidth : 0
                    let headerHeight: CGFloat = docksFinder ? 0 : 28

                    ZStack(alignment: .trailing) {
                        // Keep the reader at the same identity when the finder docks or floats.
                        Group {
                            if hasReadableDocument {
                                ReaderEngineHostView(store: store)
                            } else {
                                emptyDocumentPrompt(palette: palette)
                            }
                        }
                        .frame(width: max(0, stageWidth - reservedWidth), height: stageHeight)
                        .clipped()
                        .frame(width: stageWidth, height: stageHeight, alignment: .leading)

                        // The legacy state name remains compatible with CLI preferences.
                        if showsPageFinder {
                            Button {
                                store.isLeftDrawerOpen = false
                            } label: {
                                Color.black.opacity(palette.isDark ? 0.18 : 0.08)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .opacity(docksFinder ? 0 : 1)
                            .allowsHitTesting(!docksFinder)
                            .accessibilityHidden(docksFinder)
                            .accessibilityLabel("关闭书页查找")
                            .accessibilityIdentifier("study.pageFinder.dismissBackdrop")

                            VStack(spacing: 0) {
                                HStack(spacing: 8) {
                                    Text("书页查找")
                                        .font(MarginTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(palette.primaryText.color)
                                    Spacer(minLength: 0)
                                    Button {
                                        store.isLeftDrawerOpen = false
                                    } label: {
                                        MarginMN4Icon(.closeCross, size: 11)
                                            .frame(width: 24, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(palette.secondaryText.color)
                                    .accessibilityLabel("关闭书页查找")
                                    .accessibilityIdentifier("study.pageFinder.close")
                                }
                                .padding(.horizontal, 8)
                                .frame(height: headerHeight)
                                .opacity(docksFinder ? 0 : 1)
                                .allowsHitTesting(!docksFinder)
                                .accessibilityHidden(docksFinder)
                                .clipped()

                                // The real finder has a fixed internal width. A narrow floating
                                // viewport keeps every tab and control reachable without scaling.
                                ScrollView(.horizontal, showsIndicators: finderWidth < MarginTokens.sideDrawerWidth) {
                                    ReaderSideDrawerHostView(store: store)
                                        .frame(
                                            width: MarginTokens.sideDrawerWidth,
                                            height: max(0, stageHeight - headerHeight)
                                        )
                                }
                                .frame(width: finderWidth, height: max(0, stageHeight - headerHeight))
                            }
                            .frame(width: finderWidth, height: stageHeight)
                            .background(palette.sidebarBackground.color)
                            .overlay(alignment: .leading) {
                                WorkspaceHairline(.vertical, palette: palette)
                                    .allowsHitTesting(false)
                            }
                            .shadow(
                                color: Color.black.opacity(docksFinder ? 0 : (palette.isDark ? 0.28 : 0.14)),
                                radius: docksFinder ? 0 : 8,
                                x: docksFinder ? 0 : -3,
                                y: 0
                            )
                        }
                    }
                    .frame(width: stageWidth, height: stageHeight)
                    .clipped()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.readerBackdrop.color)
        .environment(\.workspacePalette, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func emptyDocumentPrompt(palette: MarginThemePalette) -> some View {
        let hasAttachedDocuments = !(store.activeStudySet?.documentIDs.isEmpty ?? true)
        let availableDocuments = store.documents.filter { !$0.isTrashed }
        return VStack(spacing: MarginTokens.Spacing.lg) {
            MarginMN4Icon(.studySegmentReader, size: 32, lineWidth: 1.50)
                .foregroundStyle(palette.mutedText.color)

            Text(hasAttachedDocuments ? "当前未选择可用文档" : "当前学习集尚未关联文档")
                .font(MarginTokens.Typography.cardTitle)
                .foregroundStyle(palette.primaryText.color)

            Text(hasAttachedDocuments
                 ? "从上方标签选择文档，或关联、导入其他可用文档"
                 : "添加 PDF、EPUB、Markdown 或图片开始阅读摘录")
                .font(MarginTokens.Typography.cardBody)
                .foregroundStyle(palette.secondaryText.color)

            HStack(spacing: MarginTokens.Spacing.md) {
                if !availableDocuments.isEmpty, let studySetID = store.activeStudySet?.id {
                    MN4CustomPopoverButton(
                        palette: palette,
                        arrowEdge: .bottom,
                        minWidth: MarginTokens.SplitStage.minimumPaneLength,
                        items: {
                            availableDocuments.map { document in
                                MN4PopoverMenuItem(
                                    id: document.id,
                                    title: document.title,
                                    iconKind: .singleDocument
                                ) {
                                    guard case .studySet(let routeStudySetID) = store.activeRoute,
                                          routeStudySetID == studySetID,
                                          store.activeStudySet?.id == studySetID,
                                          let freshDocument = store.database.getDocument(id: document.id),
                                          !freshDocument.isTrashed else { return }
                                    store.addDocumentToStudySet(
                                        documentID: freshDocument.id,
                                        studySetID: studySetID,
                                        openStudySet: false
                                    )
                                    mn4SelectPrimaryDocument(freshDocument, in: store)
                                }
                            }
                        }
                    ) {
                        HStack(spacing: MarginTokens.Spacing.xs) {
                            MarginMN4Icon(.plus, size: 14, lineWidth: 1.52)
                            Text("添加文档到本学习集")
                                .font(MarginTokens.Typography.toolbarItem(selected: true))
                                .lineLimit(1)
                            MarginMN4Icon(.chevronDown, size: 9, lineWidth: 1.42)
                        }
                        .foregroundStyle(palette.accent.color)
                        .padding(.horizontal, MarginTokens.Spacing.xl)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.selectionFill.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .strokeBorder(palette.accent.withOpacity(0.35).color, lineWidth: MarginTokens.Stroke.hairline)
                        )
                    }
                    .accessibilityIdentifier("study.empty.addDocument")
                }

                Button {
                    guard case .studySet(let studySetID) = store.activeRoute,
                          store.activeStudySet?.id == studySetID else { return }
                    LibraryImportExportCoordinator.presentImportPanel(
                        store: store,
                        intoFolderID: store.selectedFolderID,
                        attachToStudySetID: studySetID
                    )
                } label: {
                    HStack(spacing: MarginTokens.Spacing.xs) {
                        MarginMN4Icon(.importDocument, size: 14, lineWidth: 1.52)
                        Text("导入文档…")
                            .font(MarginTokens.Typography.toolbarItem())
                    }
                    .foregroundStyle(palette.primaryText.color)
                    .padding(.horizontal, MarginTokens.Spacing.xl)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .fill(palette.cardBackground.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                            .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
                    )
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
            }
            .padding(.top, MarginTokens.Spacing.xxs)
        }
        .padding(MarginTokens.Spacing.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.readerBackdrop.color)
    }
}

// MARK: - Self-Contained Hosted MindMap & Outline Synthesis Stage

@MainActor
private struct WorkspaceHostedSynthStage: View {
    @ObservedObject var store: MarginWorkspaceStore

    @ViewBuilder
    var body: some View {
        if let study = store.activeStudySet {
            StudyXmindWorkspace(store: store, study: study)
                .id(study.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .preferredColorScheme(store.palette.isDark ? .dark : .light)
        }
    }
}

// MARK: - Study Split Stage Container (Study Layouts + 4 Orientations + Inspector + Research)

public struct StudySplitStageContainerView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    public var topTrafficLightsInsetWhenCollapsed: CGFloat
    @State private var floatingEditorFrame: CGRect?
    @State private var editorMoveStartFrame: CGRect?
    @State private var editorResizeStartFrame: CGRect?

    private let floatingEditorMargin: CGFloat = MarginTokens.Spacing.lg
    private let floatingEditorShadowPadding: CGFloat = MarginTokens.Spacing.lg

    @MainActor
    public init(store: MarginWorkspaceStore, topTrafficLightsInsetWhenCollapsed: CGFloat = 0) {
        self.store = store
        self.topTrafficLightsInsetWhenCollapsed = topTrafficLightsInsetWhenCollapsed
        MindMapEditorOutlineBootstrap.registerIfNeeded()
    }

    private var isActiveStudyRoute: Bool {
        guard case .studySet(let studySetID) = store.activeRoute else { return false }
        return store.activeStudySet?.id == studySetID
    }

    private var viewMode: StudyViewMode {
        if store.isPDFPageOrganizerExpanded, store.activeDocument?.format == .pdf { return .docOnly }
        let mode = store.activeStudySet?.viewMode ?? .splitDocAndMindMap
        return mode == .reviewMode ? .splitDocAndMindMap : mode
    }

    private var splitOrientation: SplitOrientation {
        store.activeStudySet?.splitOrientation ?? .leftMapRightDoc
    }

    private var currentVisibilityMode: WorkspaceSplitVisibilityMode {
        switch viewMode {
        case .docOnly:
            return .docOnly
        case .mindMapOnly, .outlineOnly:
            return .synthOnly
        case .splitDocAndMindMap, .splitDocAndOutline, .reviewMode:
            return .bothVisible
        }
    }

    private var splitRatioBinding: Binding<Double> {
        let sourceStudySetID = store.activeStudySet?.id
        let sourceRatio = store.activeStudySet?.splitRatio ?? 0.54
        return Binding(
            get: {
                guard store.activeStudySet?.id == sourceStudySetID else { return sourceRatio }
                return store.activeStudySet?.splitRatio ?? sourceRatio
            },
            set: { newVal in
                guard newVal.isFinite,
                      let sourceStudySetID,
                      case .studySet(let currentStudySetID) = store.activeRoute,
                      currentStudySetID == sourceStudySetID,
                      store.activeStudySet?.id == sourceStudySetID else { return }
                let clamped = min(0.84, max(0.16, newVal))
                if abs((store.activeStudySet?.splitRatio ?? sourceRatio) - clamped) > 0.000_001 {
                    store.updateActiveStudySet { $0.splitRatio = clamped }
                }
            }
        )
    }

    @ViewBuilder
    public var body: some View {
        if isActiveStudyRoute {
            splitContent
        }
    }

    @ViewBuilder
    private var splitContent: some View {
        let palette = store.palette
        let effectiveDocEdgeColor: NSColor = (store.isLeftDrawerOpen && !store.isReaderImmersive && splitOrientation == .leftDocRightMap)
            ? palette.sidebarBackground.nsColor
            : palette.readerBackdrop.nsColor

        VStack(spacing: 0) {
            if topTrafficLightsInsetWhenCollapsed > 0 {
                ZStack(alignment: .bottom) {
                    palette.toolbarBackground.color
                        .overlay { WorkspaceCollapsedHeaderDragView() }
                    WorkspaceHairline(.horizontal, palette: palette)
                        .allowsHitTesting(false)
                }
                .frame(height: topTrafficLightsInsetWhenCollapsed)
            }

            HStack(spacing: 0) {
                WorkspaceNativeSplitView(
                    orientation: splitOrientation,
                    visibilityMode: currentVisibilityMode,
                    ratio: splitRatioBinding,
                    borrowedMinSynthWidth: store.activeStudySidePanelMinSynthWidth,
                    dividerColor: palette.divider.nsColor,
                    grabberIdleColor: palette.splitHandleIdle.nsColor,
                    grabberPillSurfaceColor: palette.cardElevatedBackground.nsColor,
                    grabberActiveColor: palette.accent.nsColor,
                    docBackgroundColor: effectiveDocEdgeColor,
                    synthBackgroundColor: (viewMode == .outlineOnly || viewMode == .splitDocAndOutline) ? palette.windowBackground.nsColor : palette.mindMapBackground.nsColor,
                    subToolbarBackgroundColor: palette.docTabStripBackground.nsColor,
                    observedContentIdentity: ObjectIdentifier(store),
                    docPane: { WorkspaceHostedDocStage(store: store) },
                    synthPane: { WorkspaceHostedSynthStage(store: store) }
                )
                // A divider drag belongs to the study that created its coordinator.
                // Reuse native panes for layout changes, but not across study identities.
                .id(store.activeStudySet?.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if store.isResearchDrawerOpen && !store.isReaderImmersive {
                    WorkspaceHairline(.vertical, palette: palette)
                    ResearchReferenceDrawerView(store: store)
                        .frame(width: 316)
                }

            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { geometry in
                    if store.isCardInspectorOpen && !store.isReaderImmersive,
                       let targetNode = store.nodes.first(where: { $0.id == store.editingNodeID })
                        ?? store.nodes.first(where: { $0.id == store.focusedNodeID }) {
                        let panelFrame = resolvedFloatingEditorFrame(in: geometry.size)
                        ZStack(alignment: .topLeading) {
                            WorkspaceFloatingEditorScrimHost(
                                color: MarginTokens.Elevation.modalScrim(isDark: palette.isDark)
                                    .withOpacity(palette.isDark ? 0.20 : 0.06)
                                    .nsColor
                            )
                            .padding(.top, MarginTokens.mindMapSubToolbarHeight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)

                            WorkspaceFloatingCardEditorHost(
                                store: store,
                                nodeID: targetNode.id,
                                panelSize: panelFrame.size,
                                shadowPadding: floatingEditorShadowPadding,
                                onMove: { translation in
                                    moveFloatingEditor(by: translation, from: panelFrame, in: geometry.size)
                                },
                                onMoveEnded: { editorMoveStartFrame = nil },
                                onResize: { translation in
                                    resizeFloatingEditor(by: translation, from: panelFrame, in: geometry.size)
                                },
                                onResizeEnded: { editorResizeStartFrame = nil }
                            )
                            .frame(
                                width: panelFrame.width + floatingEditorShadowPadding * 2,
                                height: panelFrame.height + floatingEditorShadowPadding * 2
                            )
                            .position(x: panelFrame.midX, y: panelFrame.midY)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
        }
        .onChange(of: store.activeStudySet?.id) { _, _ in
            store.isStudyXmindInspectorOpen = false
            store.activeStudySidePanelMinSynthWidth = 0
            floatingEditorFrame = nil
            editorMoveStartFrame = nil
            editorResizeStartFrame = nil
        }
        .onChange(of: store.isCardInspectorOpen) { _, isOpen in
            if !isOpen {
                editorMoveStartFrame = nil
                editorResizeStartFrame = nil
            }
        }
    }

    /// Default docked frame for the floating card editor: cleanly aligned below the document tab strip
    /// (`MarginTokens.mindMapSubToolbarHeight` + top/trailing inset) and clearing the bottom status bar.
    public static func defaultFloatingEditorFrame(in stageSize: CGSize) -> CGRect {
        let inset = MarginTokens.Spacing.lg
        let topInset = MarginTokens.mindMapSubToolbarHeight + inset
        let bottomReserve = MarginTokens.mindMapSubToolbarHeight + inset
        let defaultWidth: CGFloat = 412
        let defaultHeight = min(640, max(420, stageSize.height - topInset - bottomReserve))
        let proposed = CGRect(
            x: stageSize.width - inset - defaultWidth,
            y: topInset,
            width: defaultWidth,
            height: defaultHeight
        )
        return clampFloatingEditorFrame(proposed, in: stageSize, margin: inset)
    }

    public static func clampFloatingEditorFrame(_ proposed: CGRect, in stageSize: CGSize, margin: CGFloat = MarginTokens.Spacing.lg) -> CGRect {
        let minTop = min(max(margin, MarginTokens.mindMapSubToolbarHeight + MarginTokens.Spacing.sm), max(margin, stageSize.height - margin - 320))
        let availableWidth = max(1, stageSize.width - margin * 2)
        let availableHeight = max(1, stageSize.height - minTop - margin)
        let width = min(availableWidth, max(min(320, availableWidth), proposed.width))
        let height = min(availableHeight, max(min(320, availableHeight), proposed.height))
        let x = min(max(margin, proposed.minX), max(margin, stageSize.width - margin - width))
        let y = min(max(minTop, proposed.minY), max(minTop, stageSize.height - margin - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func resolvedFloatingEditorFrame(in stageSize: CGSize) -> CGRect {
        guard let customFrame = floatingEditorFrame else {
            return Self.defaultFloatingEditorFrame(in: stageSize)
        }
        return Self.clampFloatingEditorFrame(customFrame, in: stageSize, margin: floatingEditorMargin)
    }

    private func clampedFloatingEditorFrame(_ proposed: CGRect, in stageSize: CGSize) -> CGRect {
        Self.clampFloatingEditorFrame(proposed, in: stageSize, margin: floatingEditorMargin)
    }

    private func moveFloatingEditor(by translation: CGSize, from frame: CGRect, in stageSize: CGSize) {
        let start = editorMoveStartFrame ?? frame
        if editorMoveStartFrame == nil { editorMoveStartFrame = start }
        floatingEditorFrame = clampedFloatingEditorFrame(
            start.offsetBy(dx: translation.width, dy: translation.height),
            in: stageSize
        )
    }

    private func resizeFloatingEditor(by translation: CGSize, from frame: CGRect, in stageSize: CGSize) {
        let start = editorResizeStartFrame ?? frame
        if editorResizeStartFrame == nil { editorResizeStartFrame = start }
        let maxWidth = max(1, stageSize.width - floatingEditorMargin - start.minX)
        let maxHeight = max(1, stageSize.height - floatingEditorMargin - start.minY)
        let width = min(maxWidth, max(min(320, maxWidth), start.width + translation.width))
        let height = min(maxHeight, max(min(320, maxHeight), start.height + translation.height))
        floatingEditorFrame = clampedFloatingEditorFrame(
            CGRect(origin: start.origin, size: CGSize(width: width, height: height)),
            in: stageSize
        )
    }
}

// MARK: - Native Click-Through Backdrop Scrim for Floating Card Editor

private struct WorkspaceFloatingEditorScrimHost: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> WorkspaceFloatingEditorScrimNSView {
        let view = WorkspaceFloatingEditorScrimNSView()
        view.identifier = NSUserInterfaceItemIdentifier("study.floatingCardEditor.scrim")
        view.wantsLayer = true
        view.scrimColor = color
        return view
    }

    func updateNSView(_ nsView: WorkspaceFloatingEditorScrimNSView, context: Context) {
        nsView.wantsLayer = true
        nsView.scrimColor = color
    }
}

private final class WorkspaceFloatingEditorScrimNSView: NSView {
    var scrimColor: NSColor = .clear {
        didSet {
            layer?.backgroundColor = scrimColor.cgColor
            needsDisplay = true
        }
    }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        scrimColor.setFill()
        dirtyRect.fill()
    }
}

// MARK: - Movable Card Editor with Measurable Native Capture Bounds

private struct WorkspaceFloatingCardEditorHost: NSViewRepresentable {
    let store: MarginWorkspaceStore
    let nodeID: String
    let panelSize: CGSize
    let shadowPadding: CGFloat
    let onMove: (CGSize) -> Void
    let onMoveEnded: () -> Void
    let onResize: (CGSize) -> Void
    let onResizeEnded: () -> Void

    private var panel: WorkspaceFloatingCardEditorPanel {
        WorkspaceFloatingCardEditorPanel(
            store: store,
            nodeID: nodeID,
            panelSize: panelSize,
            shadowPadding: shadowPadding,
            onMove: onMove,
            onMoveEnded: onMoveEnded,
            onResize: onResize,
            onResizeEnded: onResizeEnded
        )
    }

    func makeNSView(context: Context) -> WorkspaceFloatingCardEditorHostingView {
        let view = WorkspaceFloatingCardEditorHostingView(rootView: panel)
        view.identifier = NSUserInterfaceItemIdentifier("study.floatingCardEditor")
        view.setAccessibilityIdentifier("study.floatingCardEditor")
        view.safeAreaRegions = []
        view.sizingOptions = []
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.shadowPadding = shadowPadding
        view.appearance = NSAppearance(named: store.palette.isDark ? .darkAqua : .aqua)
        return view
    }

    func updateNSView(_ nsView: WorkspaceFloatingCardEditorHostingView, context: Context) {
        nsView.rootView = panel
        nsView.shadowPadding = shadowPadding
        nsView.appearance = NSAppearance(named: store.palette.isDark ? .darkAqua : .aqua)
    }
}

private final class WorkspaceFloatingCardEditorHostingView: NSHostingView<WorkspaceFloatingCardEditorPanel> {
    var shadowPadding: CGFloat = 12

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard bounds.insetBy(dx: shadowPadding, dy: shadowPadding).contains(localPoint) else { return nil }
        return super.hitTest(point)
    }
}

private struct WorkspaceFloatingCardEditorPanel: View {
    @ObservedObject var store: MarginWorkspaceStore
    let nodeID: String
    let panelSize: CGSize
    let shadowPadding: CGFloat
    let onMove: (CGSize) -> Void
    let onMoveEnded: () -> Void
    let onResize: (CGSize) -> Void
    let onResizeEnded: () -> Void
    @State private var moveStartPointer: CGPoint?
    @State private var resizeStartPointer: CGPoint?

    private var palette: MarginThemePalette { store.palette }

    var body: some View {
        RichCardInspectorHostView(store: store, nodeID: nodeID)
            .frame(width: panelSize.width, height: panelSize.height)
            .background(palette.cardBackground.color)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.divider.withOpacity(0.65).color, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(palette.secondaryText.color.opacity(0.5))
                    .frame(width: min(104, max(48, panelSize.width - 224)), height: 4)
                    .frame(width: min(144, max(48, panelSize.width - 224)), height: MarginTokens.mindMapSubToolbarHeight)
                    .contentShape(Rectangle())
                    .gesture(moveGesture)
                    .mn4AppKitCursorShield(.openHand, priority: 10)
                    .accessibilityLabel("移动卡片编辑器")
                    .accessibilityIdentifier("study.floatingCardEditor.move")
                    .help("拖动以移动卡片编辑器")
            }
            .overlay(alignment: .bottomTrailing) {
                Path { path in
                    for inset in [CGFloat(3), CGFloat(7), CGFloat(11)] {
                        path.move(to: CGPoint(x: 14 - inset, y: 14))
                        path.addLine(to: CGPoint(x: 14, y: 14 - inset))
                    }
                }
                .stroke(palette.secondaryText.color.opacity(0.75), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
                .gesture(resizeGesture)
                .padding(2)
                .accessibilityLabel("调整卡片编辑器大小")
                .accessibilityIdentifier("study.floatingCardEditor.resize")
                .help("拖动以调整编辑器大小")
            }
            .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
            .padding(shadowPadding)
            .environment(\.workspacePalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    // Screen-space pointer deltas stay stable while the hosting view itself moves.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                let pointer = NSEvent.mouseLocation
                let start = moveStartPointer ?? pointer
                if moveStartPointer == nil { moveStartPointer = start }
                NSCursor.closedHand.set()
                onMove(CGSize(width: pointer.x - start.x, height: start.y - pointer.y))
            }
            .onEnded { _ in
                moveStartPointer = nil
                onMoveEnded()
                NSCursor.openHand.set()
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                let pointer = NSEvent.mouseLocation
                let start = resizeStartPointer ?? pointer
                if resizeStartPointer == nil { resizeStartPointer = start }
                onResize(CGSize(width: pointer.x - start.x, height: start.y - pointer.y))
            }
            .onEnded { _ in
                resizeStartPointer = nil
                onResizeEnded()
            }
    }
}
