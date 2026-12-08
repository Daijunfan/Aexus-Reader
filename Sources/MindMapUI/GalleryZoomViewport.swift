import SwiftUI
import AppKit
import QuartzCore

/// Shared fit geometry in the hosting Canvas's unscaled, top-left coordinates.
/// Keeping its projection here lets a resized preview retain the same map point.
struct GalleryPreviewGeometry {
    let bounds: CGRect
    let padding: CGFloat

    func scale(in size: CGSize) -> CGFloat? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              padding.isFinite, padding >= 0,
              !bounds.isNull, !bounds.isInfinite,
              bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.maxX.isFinite, bounds.maxY.isFinite else { return nil }
        let value = min(max(1, size.width - padding * 2) / max(1, bounds.width),
                        max(1, size.height - padding * 2) / max(1, bounds.height))
        return value.isFinite && value > 0 ? value : nil
    }

    func mapPoint(from point: CGPoint, in size: CGSize) -> CGPoint? {
        guard let scale = scale(in: size) else { return nil }
        let result = CGPoint(x: bounds.midX + (point.x - size.width / 2) / scale,
                             y: bounds.midY + (point.y - size.height / 2) / scale)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }

    func viewportPoint(from point: CGPoint, in size: CGSize) -> CGPoint? {
        guard let scale = scale(in: size) else { return nil }
        let result = CGPoint(x: size.width / 2 + (point.x - bounds.midX) * scale,
                             y: size.height / 2 + (point.y - bounds.midY) * scale)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }
}

/// A fit-relative preview viewport. The document always has the unmagnified
/// viewport size, so 1 means Fit and larger values reveal the same live map.
@MainActor
struct GalleryZoomViewport<Content: View>: NSViewRepresentable {
    @Binding private var zoom: Double
    private let reduceMotion: Bool
    private let continuous: Bool
    private let geometry: GalleryPreviewGeometry?
    private let content: Content

    init(zoom: Binding<Double>, reduceMotion: Bool, continuous: Bool = false,
         geometry: GalleryPreviewGeometry? = nil,
         @ViewBuilder content: () -> Content) {
        self._zoom = zoom
        self.reduceMotion = reduceMotion
        self.continuous = continuous
        self.geometry = geometry
        self.content = content()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(zoom: $zoom)
    }

    func makeNSView(context: Context) -> GalleryPreviewScrollView {
        let view = GalleryPreviewScrollView(frame: .zero)
        let host = GalleryPreviewHostingView(rootView: content)
        // AppKit owns this document's fit size. SwiftUI's intrinsic ideal size
        // must not resize its surrounding scroll view while magnifying.
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.previewGeometry = geometry
        view.documentView = host
        view.onZoomChange = { [weak coordinator = context.coordinator] value in
            coordinator?.receive(value)
        }
        view.applyRequestedZoom(zoom, reduceMotion: reduceMotion, continuous: continuous)
        return view
    }

    func updateNSView(_ nsView: GalleryPreviewScrollView, context: Context) {
        context.coordinator.zoom = $zoom
        nsView.previewGeometry = geometry
        if let host = nsView.documentView as? GalleryPreviewHostingView<Content> {
            host.rootView = content
        }
        nsView.resizeDocumentToViewport()
        // This path never writes the Binding. Only native input callbacks do.
        nsView.applyRequestedZoom(zoom, reduceMotion: reduceMotion, continuous: continuous)
    }

    static func dismantleNSView(_ nsView: GalleryPreviewScrollView, coordinator: Coordinator) {
        nsView.onZoomChange = nil
    }

    @MainActor
    final class Coordinator {
        var zoom: Binding<Double>

        init(zoom: Binding<Double>) {
            self.zoom = zoom
        }

        func receive(_ value: Double) {
            guard value.isFinite else { return }
            let clamped = min(4, max(1, value))
            guard abs(zoom.wrappedValue - clamped) > 0.0001 else { return }
            zoom.wrappedValue = clamped
        }
    }
}

/// Native events establish preview focus without changing the active window.
@MainActor
final class GalleryPreviewHostingView<Content: View>: NSHostingView<Content> {
    override func mouseDown(with event: NSEvent) {
        if let scroll = enclosingScrollView {
            window?.makeFirstResponder(scroll)
        }
        super.mouseDown(with: event)
    }
}

@MainActor
final class GalleryPreviewScrollView: NSScrollView {
    var onZoomChange: (@MainActor (Double) -> Void)?
    var previewGeometry: GalleryPreviewGeometry?
    private var requestedZoom: CGFloat = 1
    private var reduceMotion = false
    private var continuousZoom = false
    private var resizingDocument = false
    private struct ViewportAnchor {
        let unitPoint: CGPoint
        let mapPoint: CGPoint?
        let wasFit: Bool
    }
    private var pendingFrameAnchor: ViewportAnchor?
    private static let stops: [CGFloat] = [1, 1.25, 1.5, 2, 3, 4]

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        borderType = .noBorder
        drawsBackground = false
        contentView.drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        usesPredominantAxisScrolling = false
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
        minMagnification = 1
        maxMagnification = 4
        allowsMagnification = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    private func captureViewportAnchor() -> ViewportAnchor {
        // Superclass initialization can resize before the document is attached.
        let fallback = ViewportAnchor(unitPoint: CGPoint(x: 0.5, y: 0.5),
                                      mapPoint: nil, wasFit: true)
        guard let documentView else { return fallback }
        let bounds = documentView.bounds
        guard bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 1, bounds.height > 1 else { return fallback }
        let local = documentView.convert(viewportCenter, from: contentView)
        // Canvas uses a top-left origin; native hosts need not be flipped.
        let point = CGPoint(x: local.x - bounds.minX,
                            y: documentView.isFlipped ? local.y - bounds.minY : bounds.maxY - local.y)
        guard point.x.isFinite, point.y.isFinite else { return fallback }
        let unit = CGPoint(x: min(1, max(0, point.x / bounds.width)),
                           y: min(1, max(0, point.y / bounds.height)))
        return ViewportAnchor(
            unitPoint: unit,
            mapPoint: previewGeometry?.mapPoint(from: point, in: bounds.size),
            wasFit: clamped(magnification) <= minMagnification + 0.0001
        )
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Keep the center from before AppKit changes the clip view's bounds.
        // A nested tile must use this same anchor, not a partly resized view.
        let ownsAnchor = pendingFrameAnchor == nil && !resizingDocument
        if ownsAnchor { pendingFrameAnchor = captureViewportAnchor() }
        defer { if ownsAnchor { pendingFrameAnchor = nil } }
        super.setFrameSize(newSize)
        if ownsAnchor { resizeDocumentToViewport() }
    }

    override func tile() {
        guard !resizingDocument else { super.tile(); return }
        let anchor = pendingFrameAnchor ?? captureViewportAnchor()
        super.tile()
        resizeDocumentToViewport(preserving: anchor)
    }

    func resizeDocumentToViewport() {
        resizeDocumentToViewport(preserving: pendingFrameAnchor ?? captureViewportAnchor())
    }

    private func resizeDocumentToViewport(preserving anchor: ViewportAnchor) {
        guard !resizingDocument, let documentView else { return }
        let size = contentView.frame.size
        guard size.width.isFinite, size.height.isFinite,
              size.width > 1, size.height > 1 else { return }
        let oldSize = documentView.frame.size
        guard abs(oldSize.width - size.width) > 0.25 ||
                abs(oldSize.height - size.height) > 0.25 else { return }

        resizingDocument = true
        defer { resizingDocument = false }
        // A native zoom in progress still has an anchor in the old document.
        // Retarget only for a real resize; ordinary SwiftUI updates leave it alone.
        let displayedZoom = clamped(magnification)
        let destinationZoom = requestedZoom
        let retarget = abs(displayedZoom - destinationZoom) > 0.0001
        if retarget {
            applyMagnification(displayedZoom, anchor: viewportCenter, animated: false)
        }
        documentView.setFrameSize(size)
        let bounds = documentView.bounds
        let point: CGPoint
        if anchor.wasFit {
            point = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        } else if let mapPoint = anchor.mapPoint,
                  let projected = previewGeometry?.viewportPoint(from: mapPoint, in: bounds.size) {
            point = projected
        } else {
            point = CGPoint(x: anchor.unitPoint.x * bounds.width,
                            y: anchor.unitPoint.y * bounds.height)
        }
        let local = CGPoint(x: bounds.minX + point.x,
                            y: documentView.isFlipped ? bounds.minY + point.y : bounds.maxY - point.y)
        let clipCenter = contentView.convert(local, from: documentView)
        let visible = contentView.bounds
        let nextBounds = CGRect(x: clipCenter.x - visible.width / 2,
                                y: clipCenter.y - visible.height / 2,
                                width: visible.width, height: visible.height)
        // AppKit owns edge clamping, including the exact centered Fit state.
        contentView.scroll(to: contentView.constrainBoundsRect(nextBounds).origin)
        reflectScrolledClipView(contentView)
        if retarget {
            applyMagnification(destinationZoom, anchor: viewportCenter,
                               animated: !reduceMotion && !continuousZoom)
        }
    }

    func applyRequestedZoom(_ value: Double, reduceMotion: Bool, continuous: Bool = false) {
        let target = clamped(value.isFinite ? CGFloat(value) : 1)
        let shouldSettle = (reduceMotion && !self.reduceMotion) || (continuous && !continuousZoom)
        self.reduceMotion = reduceMotion
        continuousZoom = continuous
        guard abs(target - requestedZoom) > 0.0001 || shouldSettle else { return }
        requestedZoom = target
        applyMagnification(target, anchor: viewportCenter, animated: !reduceMotion && !continuous)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.phase == .began {
            applyMagnification(clamped(magnification),
                               anchor: contentView.convert(event.locationInWindow, from: nil),
                               animated: false)
        }
        super.magnify(with: event)
        // Native pinch keeps its pointer anchor and elastic limit behavior.
        requestedZoom = clamped(magnification)
        onZoomChange?(Double(requestedZoom))
    }

    override func smartMagnify(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let target: CGFloat = requestedZoom > 1.001 ? 1 : 2
        zoomFromInput(to: target, anchor: contentView.convert(event.locationInWindow, from: nil),
                      animated: !reduceMotion)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else {
            if event.phase == .began || event.phase.isEmpty {
                requestedZoom = clamped(magnification)
                applyMagnification(requestedZoom, anchor: viewportCenter, animated: false)
                onZoomChange?(Double(requestedZoom))
            }
            super.scrollWheel(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let delta = event.scrollingDeltaY
        guard delta.isFinite, abs(delta) > 0.0001 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.08
        let exponent = min(0.5, max(-0.5, delta * sensitivity))
        let target = clamped(magnification * CGFloat(exp(Double(exponent))))
        zoomFromInput(to: target, anchor: contentView.convert(event.locationInWindow, from: nil),
                      animated: false)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleZoomShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if handleZoomShortcut(event) { return }
        super.keyDown(with: event)
    }

    private var viewportCenter: CGPoint {
        CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
    }

    private func handleZoomShortcut(_ event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow,
              superview != nil, !isHiddenOrHasHiddenAncestor,
              let responder = window.firstResponder,
              !(responder is NSTextView),
              event.modifierFlags.contains(.command),
              !event.modifierFlags.contains(.control) else { return false }
        let focusedInside = (responder as? NSView).map {
            $0 === self || $0.isDescendant(of: self)
        } ?? false
        // In the attached preview sheet, keyboard focus may be on its slider,
        // sheet tabs or footer. Zoom still belongs to this visible viewport.
        // An ordinary embedded viewport retains descendant-only ownership.
        guard focusedInside || window.sheetParent != nil else { return false }
        let key = event.charactersIgnoringModifiers ?? ""
        let reset = key == "0" || event.keyCode == 29 || event.keyCode == 82
        // Option-Command-0 is also Fit in a fit-relative preview.
        guard reset || !event.modifierFlags.contains(.option) else { return false }
        let target: CGFloat
        if reset {
            target = 1
        } else if key == "=" || key == "+" || event.keyCode == 69 {
            target = Self.stops.first { $0 > requestedZoom + 0.0001 } ?? maxMagnification
        } else if key == "-" || event.keyCode == 78 {
            target = Self.stops.last { $0 < requestedZoom - 0.0001 } ?? minMagnification
        } else {
            return false
        }
        zoomFromInput(to: target, anchor: viewportCenter, animated: !reduceMotion)
        return true
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(maxMagnification, max(minMagnification, value))
    }

    private func zoomFromInput(to value: CGFloat, anchor: CGPoint, animated: Bool) {
        requestedZoom = clamped(value)
        applyMagnification(requestedZoom, anchor: anchor, animated: animated)
        onZoomChange?(Double(requestedZoom))
    }

    private func applyMagnification(_ value: CGFloat, anchor: CGPoint, animated: Bool) {
        // Native AppKit animation owns frame pacing and leaves no idle driver.
        // Hidden snapshot windows take the exact final geometry immediately.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated && window?.isVisible == true ? 0.28 : 0
            context.timingFunction = CAMediaTimingFunction(controlPoints: 1.0 / 3.0, 1.0, 2.0 / 3.0, 1.0)
            // A zero-duration retarget also replaces any earlier discrete zoom
            // when live input begins; it cannot later pull the gesture back.
            animator().setMagnification(value, centeredAt: anchor)
        }
    }
}
