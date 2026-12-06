import SwiftUI
import AppKit
import Combine
import PDFKit
import MarginCore

/// Native AppKit `PDFView` subclass that renders 16-color Excerpts, Recall Mode masks,
/// MarginNote page-margin card link badges, and vector `PageAnnotation` strokes at 120Hz,
/// and handles interactive Rect/Lasso/Vision-OCR excerpting & Pen/Highlighter/Shape/Eraser drawing.
@MainActor
final class MarginInteractivePDFView: PDFView, NSDraggingSource {
    var foldPresentation: ReaderPDFFoldPresentation?
    let foldEdges = ReaderPDFFoldEdges()
    let extendTool = ReaderExtendedNoteTool()
    weak var extendedNoteOverlay: ReaderPDFExtendedNoteOverlay?
    private var pressedNote: (draft: PDFExtendedNote, point: CGPoint)?
    private var handPageDrag: (point: CGPoint, selection: VirtualPDFSelection)?
    weak var coordinator: NativeHighPerformancePDFContainer.Coordinator?
    var pendingInitialPageIndex: Int?
    private var lastLayoutSize: CGSize = .zero
    private var applyingWidthFit = false
    var fitsDocumentWidth = true

    // Interruptible 120Hz display-synchronized zoom ease state (discrete shortcuts & smartMagnify)
    private var zoomAnimationTimer: Timer?
    private var zoomAnimationStartTime: CFTimeInterval = 0
    private var zoomAnimationStartScale: CGFloat = 1.0
    private var zoomAnimationTargetScale: CGFloat?
    private var zoomAnimationAnchor: CGPoint = .zero
    private var zoomAnimationEndsInWidthFit = false

    private static let comfortableDefaultFitMaxScale: CGFloat = 1.32
    private static let comfortableDefaultFitMinPaperWidth: CGFloat = 420

    override var document: PDFDocument? {
        get { super.document }
        set {
            // Cancel any pending PDFKit delayed performs (e.g. `-[PDFView _axPostPageChangeNotification:]`)
            // before replacing or clearing the document so a queued accessibility timer cannot index
            // into a stale or replaced page array with `NSNotFound` (`NSRangeException`).
            NSObject.cancelPreviousPerformRequests(withTarget: self)
            super.document = newValue
            if newValue == nil {
                NSObject.cancelPreviousPerformRequests(withTarget: self)
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            NSObject.cancelPreviousPerformRequests(withTarget: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private var shouldAnimateZoom: Bool {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return false }
        guard NSApp?.activationPolicy() != .prohibited, (window?.isVisible ?? false) else { return false }
        return true
    }

    func cancelAnimatedZoom() {
        zoomAnimationTimer?.invalidate()
        zoomAnimationTimer = nil
        zoomAnimationTargetScale = nil
        zoomAnimationEndsInWidthFit = false
    }

    /// Discrete zoom commands (`⌘+`, `⌘-`, `⌘9`, toolbar buttons, `smartMagnify`) ease smoothly
    /// over `MarginTokens.Motion.zoomEaseDuration` around the anchor point; settles immediately in
    /// Reduce Motion or headless/prohibited mode.
    func animateAnchoredZoom(_ requestedScale: CGFloat, at proposedAnchor: CGPoint, endsInWidthFit: Bool = false) {
        let target = CGFloat(ReaderZoomLimits.clamp(Double(requestedScale)))
        guard target.isFinite else { return }
        if !shouldAnimateZoom {
            cancelAnimatedZoom()
            applyAnchoredZoom(target, at: proposedAnchor)
            if endsInWidthFit { fitsDocumentWidth = true }
            return
        }
        guard abs(target - scaleFactor) > 0.0005 else {
            cancelAnimatedZoom()
            if endsInWidthFit { fitsDocumentWidth = true }
            return
        }
        zoomAnimationTimer?.invalidate()
        zoomAnimationStartTime = CACurrentMediaTime()
        zoomAnimationStartScale = scaleFactor
        zoomAnimationTargetScale = target
        zoomAnimationAnchor = bounds.contains(proposedAnchor)
            ? proposedAnchor : CGPoint(x: bounds.midX, y: bounds.midY)
        zoomAnimationEndsInWidthFit = endsInWidthFit

        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepAnimatedZoom()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        zoomAnimationTimer = timer
    }

    private func stepAnimatedZoom() {
        guard let target = zoomAnimationTargetScale else {
            cancelAnimatedZoom()
            return
        }
        let duration = max(0.05, MarginTokens.Motion.zoomEaseDuration)
        let elapsed = CACurrentMediaTime() - zoomAnimationStartTime
        let progress = min(1.0, max(0.0, elapsed / duration))
        // Cubic ease-out for Apple-native deceleration
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let interpolated = zoomAnimationStartScale + (target - zoomAnimationStartScale) * CGFloat(eased)
        let finishInWidthFit = zoomAnimationEndsInWidthFit

        if progress >= 1.0 || abs(target - interpolated) <= 0.0005 {
            cancelAnimatedZoom()
            applyAnchoredZoom(target, at: zoomAnimationAnchor)
            if finishInWidthFit { fitsDocumentWidth = true }
        } else {
            applyAnchoredZoom(interpolated, at: zoomAnimationAnchor)
        }
    }

    /// Base scale for relative discrete zoom steps (accumulates cleanly on rapid `⌘+`/`⌘-` taps).
    var effectiveDiscreteZoomBaseScale: CGFloat {
        zoomAnimationTargetScale ?? scaleFactor
    }

    struct NoteReflowAnchor {
        let note: PDFExtendedNote
        let source: CGPoint
        let viewport: CGPoint
    }

    func noteReflowAnchor(from old: [PDFExtendedNote], to new: [PDFExtendedNote]) -> NoteReflowAnchor? {
        let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let removed = Set(old.map(\.id)).subtracting(new.map(\.id))
        let changes = new.filter { previous[$0.id] != $0 } + old.filter { removed.contains($0.id) }
        for note in changes {
            guard let page = readerSourceDocument?.page(at: note.pageIndex) else { continue }
            let media = page.bounds(for: .mediaBox)
            let source = CGPoint(x: media.minX + note.anchor.x * media.width, y: media.minY + note.anchor.y * media.height)
            let viewport: CGPoint
            if let paper = readerFolds?.paperPosition(note, in: self), paper.frame.intersects(bounds) {
                viewport = CGPoint(x: max(bounds.minX, min(bounds.maxX, paper.frame.midX)),
                                   y: max(bounds.minY, min(bounds.maxY, paper.frame.midY)))
            } else if let fragment = readerPage(at: note.pageIndex, containing: CGRect(origin: source, size: CGSize(width: 1, height: 1))) {
                viewport = convert(source, from: fragment)
                if !bounds.contains(viewport) { continue }
            } else { continue }
            return .init(note: note, source: source, viewport: viewport)
        }
        return nil
    }

    func restoreNoteReflow(_ anchor: NoteReflowAnchor) -> Bool {
        let paper = readerFolds?.paperPosition(anchor.note, in: self)
        guard let page = paper?.page ?? readerPage(at: anchor.note.pageIndex, containing: CGRect(origin: anchor.source, size: CGSize(width: 1, height: 1))),
              let scroll = nativeContentScrollView else { return false }
        if !visiblePages.contains(page) { super.go(to: page) }
        layoutDocumentView()
        let actual: CGPoint
        if let rect = readerFolds?.paperPosition(anchor.note, in: self)?.frame { actual = CGPoint(x: rect.midX, y: rect.midY) }
        else { actual = convert(anchor.source, from: page) }
        let clip = scroll.contentView
        let from = clip.convert(actual, from: self), to = clip.convert(anchor.viewport, from: self)
        var target = clip.bounds
        target.origin.y += from.y - to.y
        if abs(target.origin.y - clip.bounds.origin.y) > 0.5 {
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        extendedNoteOverlay?.scheduleFrameUpdate()
        return true
    }

    func beginManualZoom() {
        fitsDocumentWidth = false
        autoScales = false
    }

    func fitDocumentToWidth(animated: Bool = false) {
        if animated, let target = computeWidthFitTargetScale() {
            animateAnchoredZoom(target, at: CGPoint(x: bounds.midX, y: bounds.midY), endsInWidthFit: true)
            return
        }
        cancelAnimatedZoom()
        let saved = currentDestination.flatMap { destination -> PDFDestination? in
            guard let page = destination.page,
                  destination.point.x.isFinite, destination.point.y.isFinite else { return nil }
            return PDFDestination(page: page, at: destination.point)
        }
        fitsDocumentWidth = true
        applyWidthFitIfNeeded()
        if let saved { go(to: saved) }
    }

    /// Default page entry follows the displayed top-left, including CropBox origins
    /// and page rotation. Explicit saved viewport destinations deliberately bypass this.
    func goToVisualPageStart(_ page: PDFPage) {
        guard page.document === document else { return }
        // Paginated layouts may not have mounted the target page yet.
        super.go(to: page)
        layoutDocumentView()
        let pageBounds = page.bounds(for: displayBox)
        guard ReaderPDFGeometry.isUsable(pageBounds) else { return }
        let displayedBounds = convert(pageBounds, from: page)
        guard ReaderPDFGeometry.isUsable(displayedBounds) else { return }
        let displayedStart = CGPoint(
            x: displayedBounds.minX,
            y: isFlipped ? displayedBounds.minY : displayedBounds.maxY)
        let pageStart = convert(displayedStart, to: page)
        guard pageStart.x.isFinite, pageStart.y.isFinite else { return }
        super.go(to: PDFDestination(page: page, at: pageStart))
    }

    /// View history is a transient value; scrolling never writes a PDF or a database row here.
    func recordViewportLocation() {
        syncPrimaryProgressAndTelemetry(force: false)
    }

    func syncPrimaryProgressAndTelemetry(force: Bool, updateProgress: Bool = true) {
        guard let coordinator, coordinator.isCurrentMount(self),
              force || (!coordinator.isProgrammaticPageSync && !coordinator.isProgrammaticZoomSync),
              force || pendingInitialPageIndex == nil,
              bounds.width > 10, bounds.height > 10,
              let document,
              scaleFactor.isFinite else { return }

        let destination = currentDestination
        let centerPage = page(for: CGPoint(x: bounds.midX, y: bounds.midY), nearest: true)
        guard let page = centerPage ?? destination?.page ?? currentPage ?? document.page(at: 0),
              page.document === document,
              let index = readerPageIndex(for: page) else { return }
        let count = readerPageCount

        if let destination, destination.point.x.isFinite, destination.point.y.isFinite,
           foldPresentation?.slot(for: page)?.isSource ?? true {
            coordinator.store.recordReaderViewport(documentID: coordinator.document.id, pageIndex: index,
                anchor: ReaderViewportAnchor(kind: "pdf", x: destination.point.x, y: destination.point.y, zoom: scaleFactor))
        }

        if coordinator.isPrimary {
            let docID = coordinator.document.id
            if updateProgress && coordinator.store.activePageIndex != index {
                if force {
                    let prevSync = coordinator.isProgrammaticPageSync
                    coordinator.isProgrammaticPageSync = true
                    coordinator.store.activePageIndex = index
                    coordinator.store.recordReaderProgress(documentID: docID, pageIndex: index)
                    coordinator.isProgrammaticPageSync = prevSync
                } else {
                    let openID = coordinator.store.explicitReaderOpenID
                    let observedStorePage = coordinator.store.activePageIndex
                    DispatchQueue.main.async { [weak self, weak coordinator] in
                        guard let self, let coordinator, coordinator.isCurrentMount(self),
                              self.document === document, coordinator.document.id == docID,
                              coordinator.store.explicitReaderOpenID == openID,
                              coordinator.store.activePageIndex != index else { return }
                        if openID != nil {
                            guard coordinator.store.activePageIndex == observedStorePage,
                                  let visible = self.page(for: CGPoint(x: self.bounds.midX, y: self.bounds.midY), nearest: true),
                                  self.readerPageIndex(for: visible) == index else { return }
                        }
                        let prevSync = coordinator.isProgrammaticPageSync
                        coordinator.isProgrammaticPageSync = true
                        coordinator.store.activePageIndex = index
                        coordinator.store.recordReaderProgress(documentID: docID, pageIndex: index)
                        coordinator.isProgrammaticPageSync = prevSync
                    }
                }
            }
            if let scroll = documentView?.enclosingScrollView, let content = scroll.documentView {
                let height = scroll.contentView.bounds.height
                let minY = content.bounds.minY
                let maximum = max(0, content.bounds.height - height)
                let rawY = scroll.contentView.bounds.origin.y - minY
                let y = min(maximum, max(0, content.isFlipped ? rawY : maximum - rawY))
                MarginLiveTelemetryBridge.shared.updateViewport(LiveViewportTelemetry(
                    documentID: coordinator.document.id, format: "pdf", pageIndex: index, pageCount: count,
                    scrollY: Double(y), scrollableHeight: Double(maximum), viewportHeight: Double(height),
                    scrollFraction: maximum > 0 ? Double(y / maximum) : 0,
                    isAtCover: index == 0 && y < 1, canScrollUp: index > 0 || y > 1,
                    canScrollDown: index + 1 < count || y < maximum - 1,
                    zoomScale: Double(scaleFactor), displayMode: coordinator.store.readerDisplayMode.rawValue, source: "renderer"
                ))
            }
        }
    }

    func restoreViewportLocation(_ anchor: ReaderViewportAnchor, on page: PDFPage) {
        guard anchor.kind == "pdf", page.document === document else { return }
        let previousPageSync = coordinator?.isProgrammaticPageSync ?? false
        let previousZoomSync = coordinator?.isProgrammaticZoomSync ?? false
        coordinator?.isProgrammaticPageSync = true
        coordinator?.isProgrammaticZoomSync = true
        beginManualZoom()
        scaleFactor = CGFloat(ReaderZoomLimits.clamp(anchor.zoom))
        layoutDocumentView()
        go(to: PDFDestination(page: page, at: CGPoint(x: anchor.x, y: anchor.y)))
        if let coordinator, coordinator.isPrimary {
            coordinator.lastSyncedStoreZoom = Double(scaleFactor)
            if abs(coordinator.store.readerZoomScale - Double(scaleFactor)) > 0.001 {
                coordinator.store.readerZoomScale = Double(scaleFactor)
            }
        }
        coordinator?.isProgrammaticPageSync = previousPageSync
        coordinator?.isProgrammaticZoomSync = previousZoomSync
        recordViewportLocation()
    }

    private func computeWidthFitTargetScale() -> CGFloat? {
        guard bounds.width > 10,
              let document, let page = currentPage ?? document.page(at: 0) else { return nil }
        func displayedWidth(of page: PDFPage) -> CGFloat {
            let box = page.bounds(for: displayBox)
            return abs(page.rotation % 180) == 90 ? box.height : box.width
        }
        var paperWidth = displayedWidth(of: page)
        let isTwoUp = (displayMode == .twoUp || displayMode == .twoUpContinuous)
        if isTwoUp {
            let index = document.index(for: page)
            let companion = displaysAsBook
                ? (index.isMultiple(of: 2) ? index - 1 : index + 1)
                : (index.isMultiple(of: 2) ? index + 1 : index - 1)
            if companion >= 0, companion < document.pageCount,
               let other = document.page(at: companion) {
                paperWidth += displayedWidth(of: other)
            }
        }
        guard paperWidth > 1 else { return nil }
        let horizontalPadding: CGFloat = bounds.width >= 980 ? 32 : 0
        let available = max(1, bounds.width - pageBreakMargins.left - pageBreakMargins.right - horizontalPadding)
        var rawScale = available / paperWidth
        // On wide standalone windows, cap comfortable default single-page fit so standard US Letter / A4
        // pages never stretch into a 235% billboard; narrow/split panes still fit edge-to-edge cleanly.
        if !isTwoUp && paperWidth >= Self.comfortableDefaultFitMinPaperWidth {
            rawScale = min(rawScale, Self.comfortableDefaultFitMaxScale)
        }
        return CGFloat(ReaderZoomLimits.clamp(Double(rawScale)))
    }

    /// PDFKit's autoScales fits a complete page inside the viewport. The reader
    /// instead starts with comfortable bounded width fit and keeps that width while
    /// its split changes. A user zoom immediately leaves this fitting mode.
    func applyWidthFitIfNeeded() {
        guard fitsDocumentWidth, !applyingWidthFit,
              let target = computeWidthFitTargetScale() else { return }
        autoScales = false
        guard abs(scaleFactor - target) > 0.001 else { return }

        applyingWidthFit = true
        let previousZoomSync = coordinator?.isProgrammaticZoomSync ?? false
        let previousPageSync = coordinator?.isProgrammaticPageSync ?? false
        coordinator?.isProgrammaticZoomSync = true
        coordinator?.isProgrammaticPageSync = true
        scaleFactor = target
        layoutDocumentView()
        coordinator?.isProgrammaticZoomSync = previousZoomSync
        coordinator?.isProgrammaticPageSync = previousPageSync
        applyingWidthFit = false
    }

    private var pendingWidthFitWorkItem: DispatchWorkItem?
    private var lastBoundsResizeTimestamp: CFTimeInterval = 0
    private var coalescedResizeDestination: PDFDestination?

    private func scheduleCoalescedWidthFit(preserving destination: PDFDestination?) {
        if coalescedResizeDestination == nil, let destination {
            coalescedResizeDestination = destination
        }
        pendingWidthFitWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window != nil else { return }
                self.pendingWidthFitWorkItem = nil
                let restored = self.coalescedResizeDestination
                self.coalescedResizeDestination = nil
                let prevPageSync = self.coordinator?.isProgrammaticPageSync ?? false
                if restored != nil {
                    self.coordinator?.isProgrammaticPageSync = true
                }
                self.applyWidthFitIfNeeded()
                if let restored {
                    self.layoutDocumentView()
                    self.go(to: restored)
                }
                if restored != nil {
                    self.coordinator?.isProgrammaticPageSync = prevPageSync
                }
            }
        }
        pendingWidthFitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(55), execute: work)
    }

    override func layout() {
        let widthDelta = abs(bounds.width - lastLayoutSize.width)
        let heightDelta = abs(bounds.height - lastLayoutSize.height)
        let sizeChanged = widthDelta > 0.5 || heightDelta > 0.5
        let initialPage = pendingInitialPageIndex
        let savedDestination: PDFDestination? = {
            guard initialPage == nil, sizeChanged,
                  lastLayoutSize.width > 10, lastLayoutSize.height > 10,
                  let destination = currentDestination, let page = destination.page,
                  page.document === document,
                  destination.point.x.isFinite, destination.point.y.isFinite else { return nil }
            return PDFDestination(page: page, at: destination.point)
        }()
        let preservesPosition = initialPage != nil || savedDestination != nil
        let prevPageSync = coordinator?.isProgrammaticPageSync ?? false
        if preservesPosition {
            coordinator?.isProgrammaticPageSync = true
        }
        super.layout()

        if bounds.width > 10, bounds.height > 10 {
            let hadPriorLayout = lastLayoutSize.width > 10 && lastLayoutSize.height > 10
            lastLayoutSize = bounds.size
            if initialPage != nil {
                pendingWidthFitWorkItem?.cancel()
                pendingWidthFitWorkItem = nil
                coalescedResizeDestination = nil
                applyWidthFitIfNeeded()
            } else if sizeChanged {
                let now = CACurrentMediaTime()
                let isAnimatingWidthStep = hadPriorLayout
                    && widthDelta > 0.5
                    && (inLiveResize || (now - lastBoundsResizeTimestamp) < 0.09 || widthDelta < 60.0)
                lastBoundsResizeTimestamp = now
                if isAnimatingWidthStep && fitsDocumentWidth {
                    // Coalesce width-fit tile invalidations while TOC drawer / split animations run.
                    scheduleCoalescedWidthFit(preserving: savedDestination)
                } else {
                    pendingWidthFitWorkItem?.cancel()
                    pendingWidthFitWorkItem = nil
                    coalescedResizeDestination = nil
                    applyWidthFitIfNeeded()
                    if let savedDestination {
                        self.layoutDocumentView()
                        self.go(to: savedDestination)
                    }
                }
            }
            if let targetIdx = initialPage, let doc = self.document {
                pendingInitialPageIndex = nil
                self.layoutDocumentView()
                if targetIdx >= 0, targetIdx < doc.pageCount, let page = doc.page(at: targetIdx) {
                    self.goToVisualPageStart(page)
                }
            }
            if let coord = coordinator, coord.isPrimary, self.window != nil {
                coord.schedulePendingPulseReplay(for: self)
            }
            if let coord = coordinator, coord.isPrimary, self.autoScales {
                let s = Double(self.scaleFactor)
                coord.lastSyncedStoreZoom = s
                if abs(coord.store.readerZoomScale - s) > 0.01 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self,
                              self.autoScales,
                              let currentCoordinator = self.coordinator,
                              currentCoordinator.isPrimary,
                              currentCoordinator.controller?.primaryPDFView === self,
                              currentCoordinator.document.id == currentCoordinator.store.activeDocument?.id else { return }
                        let currentScale = Double(self.scaleFactor)
                        guard currentScale.isFinite else { return }
                        currentCoordinator.lastSyncedStoreZoom = currentScale
                        if abs(currentCoordinator.store.readerZoomScale - currentScale) > 0.01 {
                            currentCoordinator.store.readerZoomScale = currentScale
                        }
                    }
                }
            }
        }
        if preservesPosition {
            coordinator?.isProgrammaticPageSync = prevPageSync
        }
    }

    private var overlayDocumentID: String?
    private var sourceExcerpts: [Excerpt] = []
    private var sourceAnnotations: [PageAnnotation] = []
    private var excerptsByPage: [Int: [Excerpt]] = [:]
    private var annotationsByPage: [Int: [PageAnnotation]] = [:]
    private var inkLayers = ReaderInkLayerState()
    private var recallMaskEnabled: Bool = false
    private var revealedMaskIDs: Set<String> = []
    private var toolMode: ReaderToolMode = .selectText
    private var activeColorIndex: Int = 0
    private var currentTheme: ThemePreset = .lightWhite
    private var preserveImageColors: Bool = true
    private var excerptFillStyle: MN4ExcerptFillStyle = .borderAndFill
    private var activeMarginExpansion: PageMarginExpansion = .none
    private var externalOverlayActive: Bool = false

    var offscreenTheme: ThemePreset { currentTheme }
    var offscreenPreserveImageColors: Bool { preserveImageColors }
    var offscreenMarginExpansion: PageMarginExpansion { activeMarginExpansion }

    // Active drag state in PDF page coordinates
    private var activeDragPage: PDFPage?
    private var activeDragPageIndex: Int = 0
    private var dragStartPDFPoint: CGPoint?
    private var dragCurrentPDFPoint: CGPoint?
    private var dragPDFPoints: [CGPoint] = []
    private var panStartViewPoint: CGPoint?

    func syncOverlayData(
        documentID: String? = nil,
        excerpts: [Excerpt],
        annotations: [PageAnnotation],
        inkLayers: ReaderInkLayerState = .init(),
        recallMaskEnabled: Bool,
        revealedMaskIDs: Set<String>,
        toolMode: ReaderToolMode,
        activeColorIndex: Int,
        theme: ThemePreset,
        preserveImageColors: Bool,
        excerptFillStyle: MN4ExcerptFillStyle,
        activeMarginExpansion: PageMarginExpansion,
        externalOverlayActive: Bool
    ) {
        // Swift arrays share storage until mutation. Page/zoom publications can reuse both indexes.
        let changedDocument = overlayDocumentID != documentID
        if changedDocument || sourceExcerpts != excerpts {
            sourceExcerpts = excerpts
            excerptsByPage = Dictionary(grouping: excerpts.lazy.filter { documentID == nil || $0.documentID == documentID },
                                        by: \.pageIndex)
        }
        if changedDocument || sourceAnnotations != annotations {
            sourceAnnotations = annotations
            annotationsByPage = Dictionary(grouping: annotations.lazy.filter { documentID == nil || $0.documentID == documentID },
                                           by: \.pageIndex)
        }
        overlayDocumentID = documentID
        self.inkLayers = inkLayers
        self.recallMaskEnabled = recallMaskEnabled
        self.revealedMaskIDs = revealedMaskIDs
        self.toolMode = toolMode
        self.activeColorIndex = activeColorIndex
        self.currentTheme = theme
        self.preserveImageColors = preserveImageColors
        self.excerptFillStyle = excerptFillStyle
        self.activeMarginExpansion = activeMarginExpansion
        self.externalOverlayActive = externalOverlayActive
        self.needsDisplay = true
        self.documentView?.needsDisplay = true
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        // Paper theming is rendered directly inside `MarginThemedPDFPage.draw(with:to:)`,
        // which runs inside macOS 14+ PDFKit Metal tile backing stores as well as offscreen snapshots.
        super.draw(page, to: context)
    }

    override func drawPagePost(_ page: PDFPage, to context: CGContext) {
        super.drawPagePost(page, to: context)

        // PDFKit explicitly supplies VIEW-space here (PDFView.h), unlike drawPage.
        // Every custom rect/stroke below is stored in unrotated PDF page coordinates.
        // Three observed points include live crop, rotation, zoom and scroll offsets.
        let origin = convert(CGPoint.zero, from: page)
        let xAxis = convert(CGPoint(x: 1, y: 0), from: page)
        let yAxis = convert(CGPoint(x: 0, y: 1), from: page)
        let pageTransform = CGAffineTransform(
            a: xAxis.x - origin.x, b: xAxis.y - origin.y,
            c: yAxis.x - origin.x, d: yAxis.y - origin.y,
            tx: origin.x, ty: origin.y)
        guard [pageTransform.a, pageTransform.b, pageTransform.c, pageTransform.d,
               pageTransform.tx, pageTransform.ty].allSatisfy(\.isFinite),
              abs(pageTransform.a * pageTransform.d - pageTransform.b * pageTransform.c) > 0.000001 else { return }
        context.saveGState()
        context.concatenate(pageTransform)
        defer { context.restoreGState() }

        if foldPresentation?.slot(for: page)?.isSource == false { return }

        // Subtle Retina hairline around each PDF page so paper edges separate cleanly from the canvas across all 5 themes.
        do {
            let cropBox = page.bounds(for: self.displayBox)
            let palette = MarginTokens.palette(for: currentTheme)
            context.saveGState()
            context.setStrokeColor(palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.45).cgColor)
            context.setLineWidth(MarginTokens.Stroke.hairline / max(0.01, scaleFactor))
            context.stroke(cropBox)
            context.restoreGState()
        }

        // Draw authentic MarginNote 4 `Extend` (`页边留白`) dashed margin separator & subtle note-zone tint
        if activeMarginExpansion.isActive {
            let cropBox = page.bounds(for: self.displayBox)
            let palette = MarginTokens.palette(for: currentTheme)
            let sepCG = palette.divider.cgColor
            let zoneTintCG = palette.primaryText.withOpacity(0.02).cgColor

            context.saveGState()
            context.setStrokeColor(sepCG)
            context.setLineWidth(MarginTokens.Stroke.hairline / max(0.01, scaleFactor))
            context.setLineDash(phase: 0, lengths: [4.5, 3.2])

            let margins = SmartCropEngine.pageSpaceMargins(activeMarginExpansion, rotation: page.rotation)
            for zone in ReaderPDFGeometry.marginZones(in: cropBox, margins: margins) {
                context.setFillColor(zoneTintCG)
                context.fill(zone.rect)
                context.move(to: zone.separatorStart)
                context.addLine(to: zone.separatorEnd)
                context.strokePath()
            }
            context.restoreGState()
        }

        // When M4's 120Hz `ReaderPDFAnnotationSlotOverlayView` is mounted on the primary pane,
        // let the overlay draw excerpts/ink once to avoid double-opacity blending; keep drawing when standalone.
        guard !externalOverlayActive, let pageIdx = readerPageIndex(for: page) else { return }
        if foldPresentation != nil { context.clip(to: readerSourceCrop(for: page)) }
        let mediaBounds = readerMediaBox(for: page)

        context.saveGState()

        // Visibility changes only painting; saved records and live editing remain intact.
        let showsPersistedAnnotations = coordinator?.store.readerShowsAnnotations ?? true

        // 1. Render persisted Excerpt highlights, Recall Masks & Margin Card Badges
        if showsPersistedAnnotations, let pageExcerpts = excerptsByPage[pageIdx] {
            let isDarkTheme = MarginTokens.palette(for: currentTheme).isDark
            for ex in pageExcerpts {
                let swatch = MarginTokens.swatch(ex.colorIndex)
                let isMasked = recallMaskEnabled && !revealedMaskIDs.contains(ex.id)
                let calibratedFill = MarginTokens.readerHighlightFill(
                    colorIndex: ex.colorIndex,
                    theme: currentTheme,
                    selected: excerptFillStyle == .fillOnly
                )
                let lineRects = ReaderPDFGeometry.tightPerLineRects(
                    for: ex.rects,
                    on: page,
                    kind: ex.kind,
                    mediaBounds: mediaBounds
                )

                var unionRect: CGRect = .null
                for pdfRect in lineRects {
                    guard pdfRect.width > 1 && pdfRect.height > 1 else { continue }
                    unionRect = unionRect.isNull ? pdfRect : unionRect.union(pdfRect)
                    let radius = min(3.0, min(pdfRect.width, pdfRect.height) * 0.45)

                    if isMasked {
                        context.setFillColor(swatch.cardHeader.withOpacity(0.97).cgColor)
                        let path = CGPath(roundedRect: pdfRect.insetBy(dx: -1.5, dy: -1.0), cornerWidth: 3, cornerHeight: 3, transform: nil)
                        context.addPath(path)
                        context.fillPath()
                    } else {
                        let rounded = CGPath(roundedRect: pdfRect.insetBy(dx: -0.5, dy: -0.25), cornerWidth: radius, cornerHeight: radius, transform: nil)
                        if excerptFillStyle != .borderOnly {
                            context.saveGState()
                            context.setBlendMode(isDarkTheme ? .screen : .multiply)
                            let effectiveFill: MarginRGBA = ex.kind == .text
                                ? calibratedFill
                                : calibratedFill.withOpacity(min(calibratedFill.a, excerptFillStyle == .fillOnly ? 0.24 : 0.16))
                            context.setFillColor(effectiveFill.cgColor)
                            context.addPath(rounded)
                            context.fillPath()
                            context.restoreGState()
                        }

                        if excerptFillStyle == .borderOnly {
                            context.setStrokeColor(swatch.cardHeader.withOpacity(0.85).cgColor)
                            context.setLineWidth(1.35)
                            if ex.kind == .text {
                                context.move(to: CGPoint(x: pdfRect.minX, y: pdfRect.minY))
                                context.addLine(to: CGPoint(x: pdfRect.maxX, y: pdfRect.minY))
                                context.strokePath()
                            } else {
                                context.addPath(rounded)
                                context.strokePath()
                            }
                        }
                    }
                }
            }
        }

        // 2. Render persisted PageAnnotations (Ink, Highlighter, Rect, Ellipse, Arrow, Line)
        if showsPersistedAnnotations, let pageAnns = annotationsByPage[pageIdx] {
            if inkLayers.referenceID != nil && !recallMaskEnabled {
                for ann in pageAnns where !inkLayers.isEditable(ann) {
                    if let opacity = inkLayers.displayOpacity(of: ann, recalling: false) {
                        drawAnnotation(ann, mediaBounds: mediaBounds, in: context, layerOpacity: opacity)
                    }
                }
            }
            for ann in pageAnns where inkLayers.isEditable(ann) {
                drawAnnotation(ann, mediaBounds: mediaBounds, in: context)
            }
        }

        // 3. Render live interactive preview stroke/marquee on the active drag page
        if activeDragPage === page, let start = dragStartPDFPoint, let current = dragCurrentPDFPoint {
            let swatch = MarginTokens.swatch(activeColorIndex)
            let dragRect = CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )

            switch toolMode {
            case .rectExcerpt, .ocrBox, .shapeRect:
                context.setFillColor(swatch.base.withOpacity(0.16).cgColor)
                context.fill(dragRect)
                context.setStrokeColor(swatch.cardHeader.cgColor)
                context.setLineWidth(1.6)
                if toolMode != .shapeRect {
                    context.setLineDash(phase: 0, lengths: [5, 3])
                }
                context.stroke(dragRect)
                context.setLineDash(phase: 0, lengths: [])

            case .lassoExcerpt, .pen, .highlighter:
                if dragPDFPoints.count >= 2 {
                    context.beginPath()
                    context.move(to: dragPDFPoints[0])
                    for pt in dragPDFPoints.dropFirst() {
                        context.addLine(to: pt)
                    }
                    if toolMode == .lassoExcerpt {
                        context.closePath()
                        context.setFillColor(swatch.base.withOpacity(0.15).cgColor)
                        context.fillPath()
                        context.beginPath()
                        context.move(to: dragPDFPoints[0])
                        for pt in dragPDFPoints.dropFirst() { context.addLine(to: pt) }
                        context.closePath()
                        context.setStrokeColor(swatch.cardHeader.cgColor)
                        context.setLineDash(phase: 0, lengths: [4, 3])
                        context.setLineWidth(1.5)
                        context.strokePath()
                        context.setLineDash(phase: 0, lengths: [])
                    } else {
                        context.setStrokeColor(swatch.cardHeader.withOpacity(toolMode == .highlighter ? 0.38 : 0.92).cgColor)
                        context.setLineWidth(toolMode == .highlighter ? 12.0 : 2.4)
                        context.setLineCap(.round)
                        context.setLineJoin(.round)
                        context.strokePath()
                    }
                }

            case .shapeArrow:
                drawArrowSegment(from: start, to: current, color: swatch.cardHeader.cgColor, lineWidth: 2.2, in: context)

            default:
                break
            }
        }

        context.restoreGState()
    }

    // MARK: - Interactive Mouse Handling for Custom Tools & Click-to-Jump

    var readerDocumentID: String? { coordinator?.document.id }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// PDFKit owns the document/clip/scroller responder chain. Only direct custom-tool
    /// mouse gestures belong to this outer view; capturing all hits here starves scrolling.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var ancestor: NSView? = hit
        while let view = ancestor, view !== self {
            if view is NSScroller { return hit }
            ancestor = view.superview
        }
        switch NSApp.currentEvent?.type {
        case .scrollWheel, .magnify, .smartMagnify, .swipe, .beginGesture, .endGesture, .rotate:
            return hit
        default:
            break
        }
        if isFoldControl(at: convert(point, from: superview)) { return self }
        let local = convert(point, from: superview)
        if readerIsNotePaper(at: local) || NSApp.currentEvent?.type == .rightMouseDown { return self }
        let activeTool = interactionToolMode
        if activeTool == .selectText { return hit }
        if activeTool == .hand || activeTool == .extendNote { return self }
        return externalOverlayActive ? hit : self
    }

    private weak var cachedContentScrollView: NSScrollView?
    private var isForwardingWheel = false
    private var isSpacePanning = false
    private var readerKeyMonitor: Any?
    private var readerFocusObservers: [NSObjectProtocol] = []

    var nativeContentScrollView: NSScrollView? {
        if let cachedContentScrollView, cachedContentScrollView.isDescendant(of: self) {
            return cachedContentScrollView
        }
        func find(in view: NSView) -> NSScrollView? {
            for child in view.subviews {
                if let scroll = child as? NSScrollView { return scroll }
                if let scroll = find(in: child) { return scroll }
            }
            return nil
        }
        let scroll = find(in: self)
        cachedContentScrollView = scroll
        return scroll
    }

    var isHandPanActive: Bool { interactionToolMode == .hand }

    func handPageSelection(at point: CGPoint) -> VirtualPDFSelection? {
        guard let coordinator, let selection = ReaderAnnotationSessionController.shared.pendingSelection,
              selection.documentID == coordinator.document.id, let page = page(for: point, nearest: false),
              readerPageIndex(for: page) == selection.pageIndex, !readerIsNotePaper(at: point),
              readerFolds?.slot(for: page)?.isSource != false else { return nil }
        let media = readerMediaBox(for: page), location = convert(point, to: page)
        guard selection.pageRects.contains(where: { ReaderPDFGeometry.resolvedHighlight($0, mediaBounds: media)?.contains(location) == true }) else { return nil }
        return ReaderPDFPageSelections.pending(selection, in: coordinator.store)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    func isFoldControl(at point: CGPoint) -> Bool {
        guard !isSpacePanning else { return false }
        if foldEdges.contains(point, in: self) { return true }
        guard let foldPresentation, let page = page(for: point, nearest: false) else { return false }
        return foldPresentation.slot(for: page)?.foldIDs.isEmpty == false
    }

    func installExtendedNotePress() {
        let press = NSPressGestureRecognizer(target: self, action: #selector(pressForExtendedNote(_:)))
        press.minimumPressDuration = 0.6
        press.allowableMovement = 4
        press.delaysPrimaryMouseButtonEvents = false
        addGestureRecognizer(press)
    }

    @objc private func pressForExtendedNote(_ press: NSPressGestureRecognizer) {
        handleExtendedNotePress(press.state, at: press.location(in: self))
    }

    func handleExtendedNotePress(_ state: NSGestureRecognizer.State, at point: CGPoint) {
        switch state {
        case .began:
            guard !isSpacePanning, !extendTool.isTracking, handPageDrag == nil, interactionToolMode == .hand || interactionToolMode == .selectText,
                  let note = extendedNote(at: point) else { return }
            pressedNote = (note, point)
            if interactionToolMode == .hand { panStartViewPoint = nil }
        case .changed:
            if interactionToolMode == .hand, let hold = pressedNote, let coordinator,
               hypot(point.x - hold.point.x, point.y - hold.point.y) > 6 {
                pressedNote = nil
                panStartViewPoint = nil
                extendTool.begin(at: hold.point, in: self, document: coordinator.document, store: coordinator.store, selectingSource: true)
            }
            if extendTool.isSelectingHandSource { extendTool.move(to: point, in: self) }
        case .ended:
            defer { pressedNote = nil }
            if extendTool.isSelectingHandSource, let coordinator {
                extendTool.finish(at: point, in: self, document: coordinator.document, store: coordinator.store)
                return
            }
            guard let pressedNote, hypot(point.x - pressedNote.point.x, point.y - pressedNote.point.y) <= 6 else { return }
            saveExtendedNote(pressedNote.draft)
        case .cancelled, .failed: pressedNote = nil
        default: break
        }
    }

    private func extendedNote(at point: CGPoint) -> PDFExtendedNote? {
        guard let coordinator, coordinator.isCurrentMount(self),
              !isFoldControl(at: point), let hit = readerNoteInsertion(at: point) else { return nil }
        let media = readerMediaBox(for: hit.page), source = hit.source
        guard media.width > 0, media.height > 0 else { return nil }
        let anchor = CodablePoint(x: min(1, max(0, (source.x - media.minX) / media.width)),
                                  y: min(1, max(0, (source.y - media.minY) / media.height)))
        let store = coordinator.store
        let owner = store.isDocumentReaderVisible ? "" : (store.activeStudySet?.id ?? "")
        return PDFExtendedNote(documentID: coordinator.document.id, studySetID: owner, pageIndex: hit.index,
                               anchor: anchor, mode: hit.gutter ? .margin : store.pdfExtendedDefaultMode)
    }

    func representsPaperDocument(_ id: String) -> Bool {
        coordinator?.document.id == id && coordinator?.isCurrentMount(self) == true
    }

    func revealExtendedPaper(_ note: PDFExtendedNote) {
        guard representsPaperDocument(note.documentID), coordinator?.store.readerAnnotationStudySetID == note.studySetID else { return }
        if let paper = readerFolds?.paperPosition(note, in: self), !bounds.intersects(paper.frame),
           let destination = readerFolds?.destination(for: .init(sourcePage: note.pageIndex, noteID: note.id, offset: .zero)) {
            go(to: destination)
        }
        extendedNoteOverlay?.edit(noteID: note.id)
    }

    func extendedNoteMenu(at point: CGPoint, appending original: NSMenu? = nil) -> NSMenu? {
        guard var note = extendedNote(at: point) else { return original }
        let menu = original ?? NSMenu()
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let modes: [PDFExtendedNote.Mode] = readerIsNotePaper(at: point) ? [.margin] : [.embedded, .margin]
        for mode in modes {
            let item = NSMenuItem(title: mode == .embedded ? "在此插入笔记空间" : "在此添加页边笔记",
                                  action: #selector(insertExtendedNote(_:)), keyEquivalent: "")
            item.target = self
            note.mode = mode
            item.representedObject = note
            menu.addItem(item)
        }
        return menu
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        extendedNoteMenu(at: convert(event.locationInWindow, from: nil), appending: super.menu(for: event)?.copy() as? NSMenu)
    }

    @objc private func insertExtendedNote(_ sender: NSMenuItem) {
        if let note = sender.representedObject as? PDFExtendedNote { saveExtendedNote(note) }
    }

    private func saveExtendedNote(_ note: PDFExtendedNote) {
        guard let coordinator,
              coordinator.isCurrentMount(self), note.documentID == coordinator.document.id,
              note.studySetID == (coordinator.store.isDocumentReaderVisible ? "" : (coordinator.store.activeStudySet?.id ?? "")) else { return }
        do {
            let saved = try coordinator.store.savePDFExtendedNote(note, actionName: "插入扩展笔记")
            extendedNoteOverlay?.edit(noteID: saved.id)
        } catch { coordinator.store.showToast(error.localizedDescription) }
    }

    private var interactionToolMode: ReaderToolMode {
        if isSpacePanning || panStartViewPoint != nil { return .hand }
        return coordinator?.store.readerToolMode ?? toolMode
    }

    override func scrollWheel(with event: NSEvent) {
        // Preserve the original precise delta, phase, momentum and horizontal components.
        // A boundary handoff from NSScrollView must not recurse back into itself.
        guard !isForwardingWheel else { return }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            // Trackpad momentum guard: holding Cmd right after a flick must never violently zoom.
            guard event.momentumPhase.isEmpty else { return }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 6.0
            guard dy.isFinite, abs(dy) > 0.001 else { return }
            let factor = CGFloat(exp(Double(dy) * 0.0045))
            let anchor = convert(event.locationInWindow, from: nil)
            cancelAnimatedZoom()
            applyAnchoredZoom(scaleFactor * factor, at: anchor)
            return
        }
        if let doc = document {
            PDFThemeFilterPipeline.noteInteractiveScroll(for: doc)
        }
        guard let scroll = nativeContentScrollView else {
            super.scrollWheel(with: event)
            return
        }
        isForwardingWheel = true
        defer { isForwardingWheel = false }
        scroll.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification.isFinite else { return }
        if event.phase == .cancelled || event.phase == .ended { return }
        cancelAnimatedZoom()
        let anchor = convert(event.locationInWindow, from: nil)
        applyAnchoredZoom(scaleFactor * max(0.1, 1 + event.magnification), at: anchor)
    }

    override func smartMagnify(with event: NSEvent) {
        if fitsDocumentWidth {
            animateAnchoredZoom(effectiveDiscreteZoomBaseScale * 1.8, at: convert(event.locationInWindow, from: nil))
        } else {
            fitDocumentToWidth(animated: true)
        }
    }

    override func swipe(with event: NSEvent) {
        if event.deltaX > 0 || event.deltaY > 0 {
            goToPreviousPage(nil)
        } else if event.deltaX < 0 || event.deltaY < 0 {
            goToNextPage(nil)
        }
    }

    /// Keep the same PDF page point under the fingers instead of jumping to its centre.
    func applyAnchoredZoom(_ requestedScale: CGFloat, at proposedAnchor: CGPoint) {
        let target = CGFloat(ReaderZoomLimits.clamp(Double(requestedScale)))
        guard target.isFinite, abs(target - scaleFactor) > 0.0001 else { return }
        let anchor = bounds.contains(proposedAnchor)
            ? proposedAnchor : CGPoint(x: bounds.midX, y: bounds.midY)
        let anchorPage = page(for: anchor, nearest: true)
        let pagePoint = anchorPage.map { convert(anchor, to: $0) }
        beginManualZoom()
        scaleFactor = target
        layoutDocumentView()
        guard let anchorPage, let pagePoint,
              let destination = currentDestination, let destinationPage = destination.page else { return }

        // PDFKit can transform its document view's bounds while scaling, so raw
        // NSClipView offsets are not necessarily in rendered viewport pixels.
        // Express both the native destination and the observed anchor error in
        // the same page coordinate system, then let PDFKit perform the scroll.
        let destinationInAnchorPage = convert(convert(destination.point, from: destinationPage), to: anchorPage)
        let observedPagePoint = convert(anchor, to: anchorPage)
        let correctedDestination = CGPoint(
            x: destinationInAnchorPage.x + pagePoint.x - observedPagePoint.x,
            y: destinationInAnchorPage.y + pagePoint.y - observedPagePoint.y)
        guard correctedDestination.x.isFinite, correctedDestination.y.isFinite else { return }
        go(to: PDFDestination(page: anchorPage, at: correctedDestination))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelAnimatedZoom()
        if let readerKeyMonitor { NSEvent.removeMonitor(readerKeyMonitor) }
        readerKeyMonitor = nil
        for token in readerFocusObservers { NotificationCenter.default.removeObserver(token) }
        readerFocusObservers.removeAll()
        isSpacePanning = false
        panStartViewPoint = nil
        foldEdges.cancel()
        guard let window else { return }
        let center = NotificationCenter.default
        readerFocusObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelPointerGestures() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApplication.shared, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelPointerGestures() }
            }
        ]
        // PDFDocumentView can be first responder while selecting text; intercept only
        // reader navigation keys in this exact pane, never a text editor elsewhere.
        readerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyUp, event.keyCode == 49, self.isSpacePanning {
                let belongsToReaderWindow = event.window === self.window
                self.finishSpacePan()
                return belongsToReaderWindow ? nil : event
            }
            guard let window = self.window, event.window === window,
                  event.type == .keyDown, self.ownsReaderKeyboardFocus(in: window) else { return event }
            return self.handleReaderKey(event) ? nil : event
        }
    }

    deinit {
        if let readerKeyMonitor { NSEvent.removeMonitor(readerKeyMonitor) }
        for token in readerFocusObservers { NotificationCenter.default.removeObserver(token) }
    }

    private func ownsReaderKeyboardFocus(in window: NSWindow) -> Bool {
        guard let focusedView = window.firstResponder as? NSView,
              focusedView === self || focusedView.isDescendant(of: self) else { return false }
        // PDF form widgets and annotation editors may also live inside this PDFView.
        // Their editable text responder owns its shortcuts until editing ends.
        if let textView = focusedView as? NSTextView, textView.isEditable { return false }
        if let textField = focusedView as? NSTextField, textField.isEditable { return false }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        // AppKit visits views outside the focused pane during key-equivalent traversal.
        // Do not consume another document's shortcut or intercept an active text editor.
        guard let window, event.window === window, ownsReaderKeyboardFocus(in: window) else { return false }
        if handleReaderKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !handleReaderKey(event) { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, isSpacePanning {
            finishSpacePan()
        } else {
            super.keyUp(with: event)
        }
    }

    private func finishSpacePan() {
        isSpacePanning = false
        panStartViewPoint = nil
        window?.invalidateCursorRects(for: self)
    }

    private func cancelPointerGestures() {
        extendTool.cancel(in: self)
        foldEdges.cancel()
        finishSpacePan()
    }

    @discardableResult
    private func handleReaderKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        if flags.contains(.command), !flags.contains(.control), !flags.contains(.option) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": animateAnchoredZoom(effectiveDiscreteZoomBaseScale * 1.2, at: centre); return true
            case "-", "_": animateAnchoredZoom(effectiveDiscreteZoomBaseScale / 1.2, at: centre); return true
            case "0": fitDocumentToWidth(animated: true); return true
            case "9": animateAnchoredZoom(1, at: centre); return true
            case "g":
                guard !flags.contains(.shift), let coordinator, let controller = coordinator.controller,
                      !controller.isFindBarVisible, document != nil else { return false }
                let index = currentPage.flatMap { readerPageIndex(for: $0) } ?? 0
                coordinator.store.isReaderImmersive = false
                if coordinator.isPrimary {
                    controller.pageJumpInputText = "\(max(0, index) + 1)"
                    controller.isPageJumpPopoverPresented = true
                } else {
                    controller.secondaryPageJumpInputText = "\(max(0, index) + 1)"
                    controller.isSecondaryPageJumpPopoverPresented = true
                }
                return true
            default: return false
            }
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 53:
            if extendTool.isTracking { extendTool.cancel(in: self); return true }
            return foldEdges.cancel()
        case 49:
            isSpacePanning = true
            window?.invalidateCursorRects(for: self)
            return true
        case 116, 123, 126: goToPreviousPage(nil); return true
        case 121, 124, 125: goToNextPage(nil); return true
        case 115: goToFirstPage(nil); return true
        case 119: goToLastPage(nil); return true
        default: return false
        }
    }

    private func paperCursor(at windowPoint: CGPoint) -> NSCursor? {
        let point = convert(windowPoint, from: nil)
        if foldEdges.contains(point, in: self) { return .resizeUpDown }
        return interactionToolMode == .extendNote ? extendTool.cursor(at: point, in: self) : nil
    }

    override func setCursorFor(_ areaOfInterest: PDFAreaOfInterest) {
        if let window {
            let eventPoint = (NSApp.currentEvent?.window === window)
                ? NSApp.currentEvent!.locationInWindow
                : window.mouseLocationOutsideOfEventStream
            if let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(eventPoint, in: window)
                ?? MarginCursorShieldRegistry.shared.cursorForWindowPoint(window.mouseLocationOutsideOfEventStream, in: window) {
                shieldCursor.set()
                return
            }
            if let cursor = paperCursor(at: eventPoint) {
                cursor.set()
                return
            }
        }
        super.setCursorFor(areaOfInterest)
    }

    override func areaOfInterest(forMouse event: NSEvent) -> PDFAreaOfInterest {
        if let window,
           MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) != nil {
            return []
        }
        return super.areaOfInterest(forMouse: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if let window, let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        if let cursor = paperCursor(at: event.locationInWindow) {
            cursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if let window, let shieldCursor = MarginCursorShieldRegistry.shared.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        if let cursor = paperCursor(at: event.locationInWindow) {
            cursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        let myDocID = coordinator?.document.id
        let activeTool = interactionToolMode
        session.clearCrossPaneTextSelections(exceptDocumentID: myDocID, excludingPDFView: self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        if readerIsNotePaper(at: viewPoint) {
            let noteClick = activeTool == .extendNote || (activeTool == .hand && !isSpacePanning && event.clickCount == 2
                && coordinator?.store.readerHandDoubleClickNote == true)
            guard noteClick, readerNoteInsertion(at: viewPoint)?.gutter == true else { return }
        }
        if !isSpacePanning, foldEdges.begin(at: viewPoint, in: self) {
            window?.makeFirstResponder(self)
            return
        }
        if !isSpacePanning, let page = page(for: viewPoint, nearest: false), let slot = foldPresentation?.slot(for: page),
           !slot.foldIDs.isEmpty, let coordinator {
            coordinator.store.previewedPDFReadingFolds.formUnion(slot.foldIDs)
            return
        }

        if activeTool == .extendNote, let coordinator {
            window?.makeFirstResponder(self)
            extendTool.begin(at: viewPoint, in: self, document: coordinator.document, store: coordinator.store)
            return
        }

        if externalOverlayActive && activeTool != .selectText && activeTool != .hand {
            super.mouseDown(with: event)
            return
        }

        if activeTool == .hand {
            if !isSpacePanning, event.modifierFlags.contains(.shift), let coordinator {
                window?.makeFirstResponder(self)
                extendTool.begin(at: viewPoint, in: self, document: coordinator.document, store: coordinator.store, selectingSource: true)
                return
            }
            if !isSpacePanning, event.clickCount == 1, let selection = handPageSelection(at: viewPoint) {
                handPageDrag = (viewPoint, selection)
                return
            }
            if !isSpacePanning, event.clickCount == 2, coordinator?.store.readerHandDoubleClickNote == true,
               let draft = extendedNote(at: viewPoint) {
                saveExtendedNote(draft)
                return
            }
            self.clearSelection()
            session.pendingSelection = nil
            window?.makeFirstResponder(self)
            panStartViewPoint = viewPoint
            if window?.isVisible == true { NSCursor.closedHand.set() }
            return
        }

        guard let page = self.page(for: viewPoint, nearest: true),
              let pageIdx = readerPageIndex(for: page) else {
            if activeTool == .selectText {
                session.pendingSelection = nil
            }
            super.mouseDown(with: event)
            if activeTool == .selectText {
                let selStr = self.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if selStr.isEmpty {
                    session.pendingSelection = nil
                }
            }
            return
        }
        let pdfPoint = convert(viewPoint, to: page)
        let mediaBounds = readerMediaBox(for: page)

        // Check click on existing Excerpt when M2 overlay is not intercepting: reveal Recall Mask or jump to linked MindMap Card!
        if activeTool == .selectText {
            if !externalOverlayActive, coordinator?.store.readerShowsAnnotations != false,
               let hitExcerpt = hitTestExcerpt(at: pdfPoint, pageIndex: pageIdx, mediaBounds: mediaBounds) {
                if recallMaskEnabled {
                    if let ctrl = coordinator?.controller {
                        if ctrl.revealedRecallExcerptIDs.contains(hitExcerpt.id) {
                            ctrl.revealedRecallExcerptIDs.remove(hitExcerpt.id)
                        } else {
                            ctrl.revealedRecallExcerptIDs.insert(hitExcerpt.id)
                        }
                        self.needsDisplay = true
                    }
                    return
                } else if event.clickCount == 1 && (event.modifierFlags.contains(.option) || hitExcerpt.kind != .text),
                          coordinator?.store.isDocumentReaderVisible == false,
                          coordinator?.store.studyLinkMode.linksDocumentToMap == true,
                          let nodeID = hitExcerpt.linkedNodeID {
                    if coordinator?.store.focusLinkedMindMapNodeGently(nodeID) == true { return }
                } else if event.clickCount == 2,
                          coordinator?.store.isDocumentReaderVisible == false,
                          coordinator?.store.studyLinkMode.linksDocumentToMap == true,
                          let nodeID = hitExcerpt.linkedNodeID {
                    if coordinator?.store.focusLinkedMindMapNodeGently(nodeID) == true { return }
                }
            }
            session.pendingSelection = nil
            super.mouseDown(with: event)
            let selStr = self.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if selStr.isEmpty {
                session.pendingSelection = nil
            }
            return
        }

        if activeTool == .eraser {
            eraseAnnotationsNear(pdfPoint: pdfPoint, pageIndex: pageIdx, mediaBounds: mediaBounds)
            return
        }

        activeDragPage = page
        activeDragPageIndex = pageIdx
        dragStartPDFPoint = pdfPoint
        dragCurrentPDFPoint = pdfPoint
        dragPDFPoints = [pdfPoint]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if foldEdges.move(with: event, in: self) { return }
        if let handPageDrag {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - handPageDrag.point.x, point.y - handPageDrag.point.y) >= 5 {
                self.handPageDrag = nil
                if window?.isVisible == true, let writer = VirtualPDFSelection.pasteboardItem(for: [handPageDrag.selection]) {
                    let item = NSDraggingItem(pasteboardWriter: writer)
                    item.setDraggingFrame(CGRect(x: point.x - 22, y: point.y - 12, width: 44, height: 24), contents: nil)
                    beginDraggingSession(with: [item], event: event, source: self)
                }
            }
            return
        }
        if extendTool.isTracking {
            if interactionToolMode == .extendNote || (interactionToolMode == .hand && extendTool.isSelectingHandSource) { extendTool.move(to: convert(event.locationInWindow, from: nil), in: self) }
            else { extendTool.cancel(in: self) }
            return
        }
        let toolMode = interactionToolMode
        if externalOverlayActive && toolMode != .selectText && toolMode != .hand {
            super.mouseDragged(with: event)
            return
        }

        if toolMode == .selectText {
            super.mouseDragged(with: event)
            return
        }

        let viewPoint = convert(event.locationInWindow, from: nil)
        if toolMode == .hand {
            if let prev = panStartViewPoint,
               let scrollView = nativeContentScrollView {
                let clip = scrollView.contentView
                let previousClipPoint = clip.convert(prev, from: self)
                let currentClipPoint = clip.convert(viewPoint, from: self)
                let dx = currentClipPoint.x - previousClipPoint.x
                let dy = currentClipPoint.y - previousClipPoint.y
                var newOrigin = clip.bounds.origin
                newOrigin.x -= dx
                newOrigin.y -= dy
                var targetBounds = clip.bounds
                targetBounds.origin = newOrigin
                clip.scroll(to: clip.constrainBoundsRect(targetBounds).origin)
                scrollView.reflectScrolledClipView(clip)
                panStartViewPoint = viewPoint
            }
            return
        }

        if toolMode == .eraser {
            if let page = self.page(for: viewPoint, nearest: true) {
                let pt = convert(viewPoint, to: page)
                if let index = readerPageIndex(for: page) {
                    eraseAnnotationsNear(pdfPoint: pt, pageIndex: index, mediaBounds: readerMediaBox(for: page))
                }
            }
            return
        }

        guard let page = activeDragPage else { return }
        let pdfPoint = convert(viewPoint, to: page)
        dragCurrentPDFPoint = pdfPoint
        if let last = dragPDFPoints.last, hypot(pdfPoint.x - last.x, pdfPoint.y - last.y) >= 1.5 {
            dragPDFPoints.append(pdfPoint)
        }
        needsDisplay = true
        documentView?.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if handPageDrag != nil { handPageDrag = nil; return }
        if foldEdges.end(with: event, in: self, commit: { [weak coordinator] previous, bands in
            guard let coordinator, coordinator.representsRequestedDocument else { return }
            coordinator.store.resizePDFReadingFold(previous, to: bands, for: coordinator.document)
        }) { return }
        if extendTool.isTracking, let coordinator {
            if interactionToolMode == .extendNote || (interactionToolMode == .hand && extendTool.isSelectingHandSource) {
                extendTool.finish(at: convert(event.locationInWindow, from: nil), in: self, document: coordinator.document, store: coordinator.store)
            } else { extendTool.cancel(in: self) }
            return
        }
        let toolMode = interactionToolMode
        if externalOverlayActive && toolMode != .selectText && toolMode != .hand {
            super.mouseUp(with: event)
            return
        }

        if toolMode == .selectText {
            super.mouseUp(with: event)
            return
        }

        if toolMode == .hand {
            if panStartViewPoint != nil {
                panStartViewPoint = nil
                if window?.isVisible == true { NSCursor.arrow.set() }
                window?.invalidateCursorRects(for: self)
            }
            return
        }

        defer {
            activeDragPage = nil
            dragStartPDFPoint = nil
            dragCurrentPDFPoint = nil
            dragPDFPoints.removeAll()
            needsDisplay = true
            documentView?.needsDisplay = true
        }

        guard let coordinator,
              let start = dragStartPDFPoint,
              let end = dragCurrentPDFPoint else { return }

        let store = coordinator.store
        let doc = coordinator.document
        let pageIdx = activeDragPageIndex
        guard let annotationStudySetID = store.readerAnnotationStudySetID else { return }
        let sourceRoute = store.activeRoute
        let sourceStudySetID = store.activeStudySet?.id

        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )

        switch toolMode {
        case .rectExcerpt, .ocrBox:
            guard rect.width >= 8 && rect.height >= 8 else { return }
            let codableRect = CodableRect(rect, isNormalized: false)
            let runOCR = (toolMode == .ocrBox) || (store.activeStudySet?.autoOCR == true)
            let filePath = doc.filePath
            let docID = doc.id
            let colorIdx = store.activeColorIndex

            Task.detached(priority: .userInitiated) {
                let result = try? ReaderEngineServices.performOfflineOCR(
                    filePath: filePath,
                    pageIndex: pageIdx,
                    cropRect: codableRect,
                    scale: 2.8
                )
                await MainActor.run {
                    guard store.activeRoute == sourceRoute,
                          store.activeStudySet?.id == sourceStudySetID else { return }
                    guard let result else {
                        store.showToast("截图摘录失败，请重试")
                        return
                    }
                    let ocrStr = result.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let imgPath = result.croppedImagePath
                    guard !ocrStr.isEmpty || imgPath != nil else {
                        store.showToast("未能读取选中的页面区域")
                        return
                    }
                    let finalText: String
                    let kind: ExcerptKind
                    if runOCR && !ocrStr.isEmpty {
                        finalText = ocrStr
                        kind = .ocrText
                    } else {
                        finalText = ocrStr.isEmpty ? "截图摘录 · P.\(pageIdx + 1)" : ocrStr
                        kind = .rectImage
                    }
                    let (excerpt, node) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: pageIdx,
                        kind: kind,
                        text: finalText,
                        ocrText: ocrStr.isEmpty ? nil : ocrStr,
                        imagePath: imgPath,
                        rects: [codableRect],
                        colorIndex: colorIdx,
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
                    let savedMessage = runOCR && !ocrStr.isEmpty ? "已保存 OCR 摘录" : "已保存截图摘录"
                    store.showToast(node == nil ? savedMessage : savedMessage + "并加入脑图")
                }
            }

        case .lassoExcerpt:
            guard dragPDFPoints.count >= 4 else { return }
            let xs = dragPDFPoints.map(\.x)
            let ys = dragPDFPoints.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return }
            let lassoBounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            guard lassoBounds.width >= 10 && lassoBounds.height >= 10 else { return }
            let codableRect = CodableRect(lassoBounds, isNormalized: false)
            let filePath = doc.filePath
            let docID = doc.id
            let colorIdx = store.activeColorIndex

            Task.detached(priority: .userInitiated) {
                let result = try? ReaderEngineServices.performOfflineOCR(
                    filePath: filePath,
                    pageIndex: pageIdx,
                    cropRect: codableRect,
                    scale: 2.5
                )
                await MainActor.run {
                    guard store.activeRoute == sourceRoute,
                          store.activeStudySet?.id == sourceStudySetID else { return }
                    guard let result else {
                        store.showToast("套索摘录失败，请重试")
                        return
                    }
                    let ocrStr = result.recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !ocrStr.isEmpty || result.croppedImagePath != nil else {
                        store.showToast("未能读取套索选区")
                        return
                    }
                    let (excerpt, _) = store.createExcerpt(
                        documentID: docID,
                        pageIndex: pageIdx,
                        kind: .lassoImage,
                        text: ocrStr.isEmpty ? "套索摘录 · P.\(pageIdx + 1)" : ocrStr,
                        ocrText: ocrStr.isEmpty ? nil : ocrStr,
                        imagePath: result.croppedImagePath,
                        rects: [codableRect],
                        colorIndex: colorIdx,
                        autoAddNode: store.isDocumentReaderVisible ? false : nil
                    )
                    guard store.database.getExcerpt(id: excerpt.id) != nil else { return }
                    store.showToast("已完成自由套索摘录")
                }
            }

        case .pen, .highlighter:
            guard dragPDFPoints.count >= 2 else { return }
            let xs = dragPDFPoints.map(\.x)
            let ys = dragPDFPoints.map(\.y)
            let bounding = CGRect(
                x: xs.min() ?? 0,
                y: ys.min() ?? 0,
                width: max(2, (xs.max() ?? 0) - (xs.min() ?? 0)),
                height: max(2, (ys.max() ?? 0) - (ys.min() ?? 0))
            )
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: toolMode == .highlighter ? .highlighterStroke : .inkPen,
                points: dragPDFPoints.map { CodablePoint($0) },
                rect: CodableRect(bounding, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: toolMode == .highlighter ? 12.0 : 2.4,
                opacity: toolMode == .highlighter ? 0.36 : 0.94,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        case .shapeRect:
            guard rect.width >= 6 && rect.height >= 6 else { return }
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: .rect,
                rect: CodableRect(rect, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: 2.0,
                opacity: 0.92,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        case .shapeArrow:
            guard hypot(end.x - start.x, end.y - start.y) >= 8 else { return }
            let ann = PageAnnotation(
                studySetID: annotationStudySetID,
                documentID: doc.id,
                pageIndex: pageIdx,
                kind: .arrow,
                points: [CodablePoint(start), CodablePoint(end)],
                rect: CodableRect(rect, isNormalized: false),
                colorIndex: store.activeColorIndex,
                lineWidth: 2.2,
                opacity: 0.95,
                linkedNodeID: store.isDocumentReaderVisible ? nil : store.focusedNodeID
            )
            ReaderAnnotationSessionController.shared.recordAndPersistAnnotation(ann, store: store)

        default:
            break
        }
    }

    // MARK: - Drawing & Geometry Helpers

    private func resolveRect(_ r: CodableRect, mediaBounds: CGRect) -> CGRect {
        if r.isNormalized {
            return CGRect(
                x: mediaBounds.minX + CGFloat(r.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(r.y) * mediaBounds.height,
                width: CGFloat(r.width) * mediaBounds.width,
                height: CGFloat(r.height) * mediaBounds.height
            )
        }
        return r.cgRect
    }

    private func resolvePoint(_ p: CodablePoint, isNormalized: Bool, mediaBounds: CGRect) -> CGPoint {
        if isNormalized {
            return CGPoint(
                x: mediaBounds.minX + CGFloat(p.x) * mediaBounds.width,
                y: mediaBounds.minY + CGFloat(p.y) * mediaBounds.height
            )
        }
        return p.cgPoint
    }

    func hitTestExcerpt(at pdfPoint: CGPoint, pageIndex: Int, mediaBounds: CGRect) -> Excerpt? {
        guard let list = excerptsByPage[pageIndex] else { return nil }
        for ex in list.reversed() {
            for r in ex.rects {
                let rect = resolveRect(r, mediaBounds: mediaBounds).insetBy(dx: -4, dy: -3)
                if rect.contains(pdfPoint) {
                    return ex
                }
            }
        }
        return nil
    }

    private func eraseAnnotationsNear(pdfPoint: CGPoint, pageIndex: Int, mediaBounds: CGRect) {
        guard let coordinator, let list = annotationsByPage[pageIndex] else { return }

        func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let lenSq = dx * dx + dy * dy
            guard lenSq > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        var toDelete: [String] = []
        for ann in list where inkLayers.isEditable(ann) {
            let tol = max(14.0, CGFloat(ann.lineWidth) * 0.5 + 8.0)
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds).standardized
            let isNorm = ann.rect.isNormalized

            switch ann.kind {
            case .rect, .textbox:
                if r.width < 20 || r.height < 20 {
                    if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) { toDelete.append(ann.id) }
                } else if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) {
                    let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY)
                    let br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
                    let minEdge = min(segDist(pdfPoint, tl, tr), segDist(pdfPoint, tr, br), segDist(pdfPoint, br, bl), segDist(pdfPoint, bl, tl))
                    if minEdge <= tol { toDelete.append(ann.id) }
                }

            case .ellipse:
                if r.width < 20 || r.height < 20 {
                    if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) { toDelete.append(ann.id) }
                } else {
                    let rx = max(1.0, r.width * 0.5), ry = max(1.0, r.height * 0.5)
                    let dx = pdfPoint.x - r.midX, dy = pdfPoint.y - r.midY
                    let outRx = rx + tol, outRy = ry + tol
                    if (dx * dx) / (outRx * outRx) + (dy * dy) / (outRy * outRy) <= 1.0 {
                        let inRx = rx - tol, inRy = ry - tol
                        if inRx <= 2.0 || inRy <= 2.0 || (dx * dx) / (inRx * inRx) + (dy * dy) / (inRy * inRy) >= 1.0 {
                            toDelete.append(ann.id)
                        }
                    }
                }

            case .inkPen, .highlighterStroke, .arrow, .line:
                let pts = ann.points.map { resolvePoint($0, isNormalized: isNorm, mediaBounds: mediaBounds) }
                if pts.count == 1 {
                    if hypot(pts[0].x - pdfPoint.x, pts[0].y - pdfPoint.y) <= tol { toDelete.append(ann.id) }
                } else if pts.count >= 2 {
                    for i in 0..<(pts.count - 1) {
                        if segDist(pdfPoint, pts[i], pts[i + 1]) <= tol {
                            toDelete.append(ann.id)
                            break
                        }
                    }
                } else if r.insetBy(dx: -tol, dy: -tol).contains(pdfPoint) {
                    toDelete.append(ann.id)
                }
            }
        }

        guard !toDelete.isEmpty else { return }
        ReaderAnnotationSessionController.shared.eraseAnnotations(ids: toDelete, store: coordinator.store)
    }

    private func drawAnnotation(
        _ ann: PageAnnotation, mediaBounds: CGRect, in ctx: CGContext, layerOpacity: Double = 1
    ) {
        let swatch = MarginTokens.swatch(ann.colorIndex)
        let color = swatch.cardHeader.withOpacity(ann.opacity).cgColor
        let isNorm = ann.rect.isNormalized

        ctx.saveGState()
        if layerOpacity < 1 { ctx.setAlpha(layerOpacity) }
        if ann.kind == .highlighterStroke {
            ctx.setBlendMode(.multiply)
        }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(CGFloat(max(1.0, ann.lineWidth)))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch ann.kind {
        case .inkPen, .highlighterStroke:
            let pts = ann.points.map { resolvePoint($0, isNormalized: isNorm, mediaBounds: mediaBounds) }
            guard let firstPoint = pts.first else { break }
            if pts.count == 1 {
                let diameter = CGFloat(max(1.0, ann.lineWidth))
                ctx.setFillColor(color)
                ctx.fillEllipse(in: CGRect(
                    x: firstPoint.x - diameter * 0.5, y: firstPoint.y - diameter * 0.5,
                    width: diameter, height: diameter))
                break
            }
            ctx.beginPath()
            ctx.move(to: pts[0])
            if pts.count == 2 {
                ctx.addLine(to: pts[1])
            } else {
                for i in 1..<(pts.count - 1) {
                    let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                    ctx.addQuadCurve(to: mid, control: pts[i])
                }
                if let last = pts.last {
                    ctx.addLine(to: last)
                }
            }
            ctx.strokePath()

        case .rect:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.stroke(r)

        case .ellipse:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.strokeEllipse(in: r)

        case .textbox:
            let r = resolveRect(ann.rect, mediaBounds: mediaBounds)
            ctx.setFillColor(NSColor(white: 1.0, alpha: 0.90).cgColor)
            ctx.fill(r)
            ctx.stroke(r)

        case .line:
            if ann.points.count >= 2 {
                let p0 = resolvePoint(ann.points[0], isNormalized: isNorm, mediaBounds: mediaBounds)
                let p1 = resolvePoint(ann.points[1], isNormalized: isNorm, mediaBounds: mediaBounds)
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.strokePath()
            }

        case .arrow:
            if ann.points.count >= 2 {
                let p0 = resolvePoint(ann.points[0], isNormalized: isNorm, mediaBounds: mediaBounds)
                let p1 = resolvePoint(ann.points[1], isNormalized: isNorm, mediaBounds: mediaBounds)
                drawArrowSegment(from: p0, to: p1, color: color, lineWidth: CGFloat(ann.lineWidth), in: ctx)
            }
        }
        ctx.restoreGState()
    }

    private func drawArrowSegment(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.move(to: start)
        ctx.addLine(to: end)
        ctx.strokePath()

        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLen: CGFloat = max(9.0, lineWidth * 4.2)
        let wing1 = CGPoint(
            x: end.x - headLen * cos(angle - .pi / 6),
            y: end.y - headLen * sin(angle - .pi / 6)
        )
        let wing2 = CGPoint(
            x: end.x - headLen * cos(angle + .pi / 6),
            y: end.y - headLen * sin(angle + .pi / 6)
        )
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: wing1)
        ctx.addLine(to: wing2)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }
}
