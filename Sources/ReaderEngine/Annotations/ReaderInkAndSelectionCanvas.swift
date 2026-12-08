import SwiftUI
import AppKit
import PDFKit
import AexusCore

/// Shared pixel geometry for rich-text excerpt captures, independent of a window or renderer.
enum ReaderCanvasCaptureGeometry {
    static func pixelDimensions(
        for rect: CGRect,
        preferredScale: CGFloat = 2.6,
        maximumDimension: Int = 4096
    ) -> (width: Int, height: Int)? {
        guard rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0,
              preferredScale.isFinite, preferredScale > 0,
              maximumDimension > 0 else { return nil }
        let scale = min(preferredScale, CGFloat(maximumDimension) / max(rect.width, rect.height))
        let width = max(1, min(maximumDimension, Int(ceil(rect.width * scale))))
        let height = max(1, min(maximumDimension, Int(ceil(rect.height * scale))))
        return (width, height)
    }

    /// Convert a page-space stroke width using the observed PDF-to-overlay basis.
    /// PDFKit's page mapping is uniform apart from rotation/reflection; view bounds
    /// may add another scale, so the stored zoom preference is not the full transform.
    static func pageStrokeScale(origin: CGPoint, xUnit: CGPoint, yUnit: CGPoint) -> CGFloat? {
        guard [origin.x, origin.y, xUnit.x, xUnit.y, yUnit.x, yUnit.y].allSatisfy(\.isFinite) else { return nil }
        let dx = CGPoint(x: xUnit.x - origin.x, y: xUnit.y - origin.y)
        let dy = CGPoint(x: yUnit.x - origin.x, y: yUnit.y - origin.y)
        let determinant = dx.x * dy.y - dx.y * dy.x
        guard determinant.isFinite, determinant != 0 else { return nil }
        let scale = sqrt(abs(determinant))
        return scale.isFinite && scale > 0 ? scale : nil
    }

    /// Input coordinates are top-left text coordinates; output uses the bitmap's bottom-left origin.
    /// Points outside the crop remain outside so clipping preserves the original lasso polygon.
    static func pixelPoint(
        for textPoint: CGPoint,
        in cropRect: CGRect,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> CGPoint? {
        guard textPoint.x.isFinite, textPoint.y.isFinite,
              cropRect.origin.x.isFinite, cropRect.origin.y.isFinite,
              cropRect.width.isFinite, cropRect.height.isFinite,
              cropRect.width > 0, cropRect.height > 0,
              pixelWidth > 0, pixelHeight > 0 else { return nil }
        return CGPoint(
            x: (textPoint.x - cropRect.minX) * CGFloat(pixelWidth) / cropRect.width,
            y: CGFloat(pixelHeight) - (textPoint.y - cropRect.minY) * CGFloat(pixelHeight) / cropRect.height
        )
    }
}

// MARK: - Paired GPU Blend Layer Link & Highlight Canvas (Zero-Stall `.multiply`/`.screen` Over Live PDFView)

@MainActor
public final class ReaderOverlayLayerLink: ObservableObject {
    public weak var interactiveView: ReaderInteractiveOverlayNSView?
    public weak var highlightBlendView: ReaderHighlightBlendNSView?

    public init() {}
}

@MainActor
public final class ReaderHighlightBlendNSView: NSView {
    public weak var layerLink: ReaderOverlayLayerLink?

    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { false }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.clear.cgColor
        self.layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let interactive = layerLink?.interactiveView else { return }
        interactive.drawInkPreservingHighlights(in: ctx, dirtyRect: dirtyRect)
    }
}

public struct ReaderHighlightBlendBridge: NSViewRepresentable {
    public let link: ReaderOverlayLayerLink
    public let theme: ThemePreset
    public let documentID: String?

    public init(
        link: ReaderOverlayLayerLink,
        theme: ThemePreset,
        documentID: String? = nil
    ) {
        self.link = link
        self.theme = theme
        self.documentID = documentID
    }

    public func makeNSView(context: Context) -> ReaderHighlightBlendNSView {
        let view = ReaderHighlightBlendNSView()
        view.layerLink = link
        link.highlightBlendView = view
        return view
    }

    public func updateNSView(_ nsView: ReaderHighlightBlendNSView, context: Context) {
        nsView.layerLink = link
        link.highlightBlendView = nsView
        nsView.needsDisplay = true
    }

    public static func dismantleNSView(_ nsView: ReaderHighlightBlendNSView, coordinator: ()) {
        if nsView.layerLink?.highlightBlendView === nsView {
            nsView.layerLink?.highlightBlendView = nil
        }
        nsView.layerLink = nil
    }
}

// MARK: - SwiftUI Representable Bridge for Native Reader Ink, Excerpt Highlights & Selection Overlay

public struct ReaderInteractiveOverlayBridge: NSViewRepresentable {
    @ObservedObject public var store: AexusWorkspaceStore
    @ObservedObject public var session: ReaderAnnotationSessionController
    public var explicitPDFView: PDFView?
    public var targetDocument: AexusDocument?
    public var layerLink: ReaderOverlayLayerLink?

    public init(
        store: AexusWorkspaceStore,
        session: ReaderAnnotationSessionController,
        explicitPDFView: PDFView? = nil,
        targetDocument: AexusDocument? = nil,
        layerLink: ReaderOverlayLayerLink? = nil
    ) {
        self.store = store
        self.session = session
        self.explicitPDFView = explicitPDFView
        self.targetDocument = targetDocument
        self.layerLink = layerLink
    }

    public func makeNSView(context: Context) -> ReaderInteractiveOverlayNSView {
        let view = ReaderInteractiveOverlayNSView()
        view.store = store
        view.session = session
        view.explicitPDFView = explicitPDFView
        view.targetDocument = targetDocument
        view.layerLink = layerLink
        layerLink?.interactiveView = view
        view.synchronizeSelectionRequestContext(
            store: store,
            session: session,
            targetDocument: targetDocument
        )
        return view
    }

    public func updateNSView(_ nsView: ReaderInteractiveOverlayNSView, context: Context) {
        let modeChanged = nsView.lastKnownToolMode != store.readerToolMode
        nsView.synchronizeSelectionRequestContext(
            store: store,
            session: session,
            targetDocument: targetDocument
        )
        nsView.lastKnownToolMode = store.readerToolMode
        nsView.store = store
        nsView.session = session
        nsView.explicitPDFView = explicitPDFView
        nsView.targetDocument = targetDocument
        nsView.layerLink = layerLink
        layerLink?.interactiveView = nsView
        nsView.rebindSiblingPDFViewIfNeeded()
        if modeChanged {
            if store.readerToolMode != .selectText {
                session.pendingSelection = nil
                nsView.clearAttachedSelection()
            }
            nsView.window?.invalidateCursorRects(for: nsView)
        }
        nsView.needsDisplay = true
    }

    public static func dismantleNSView(_ nsView: ReaderInteractiveOverlayNSView, coordinator: ()) {
        if nsView.layerLink?.interactiveView === nsView {
            nsView.layerLink?.interactiveView = nil
        }
        nsView.layerLink = nil
        nsView.detachAllObservers()
    }
}

// MARK: - Pure Native AppKit 120Hz Interactive Overlay (`ReaderInteractiveOverlayNSView`)

@MainActor
public final class ReaderInteractiveOverlayNSView: NSView, NSDraggingSource, NSTextFieldDelegate {
    public weak var store: AexusWorkspaceStore?
    public weak var session: ReaderAnnotationSessionController?
    public weak var explicitPDFView: PDFView?
    public weak var layerLink: ReaderOverlayLayerLink?
    public var targetDocument: AexusDocument?
    public var lastKnownToolMode: ReaderToolMode = .selectText
    public private(set) var activeTextboxEditor: NSTextField?
    private var editingTextboxAnnotation: PageAnnotation?
    private var editingTextboxIsNew: Bool = false
    private var isCommittingTextboxEditor: Bool = false
    private var contextMenuTargetTextboxID: String?
    private var pendingDragExcerpt: Excerpt?
    private var pendingDragOrigin: CGPoint?
    private var contextMenuTargetStrokeID: String?

    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    private struct SelectionRequestContext: Equatable {
        let storeID: ObjectIdentifier
        let sessionID: ObjectIdentifier
        let documentID: String?
        let filePath: String?
        let fileSize: Int64?
        let format: DocumentFormat?
        let pageCount: Int?
        let sectionIndex: Int?
        let route: ActiveWorkspaceRoute
        let toolMode: ReaderToolMode
    }

    /// View-space samples are valid only while their source and projection remain unchanged.
    private struct GestureContext: Equatable {
        let selection: SelectionRequestContext
        let requestID: UUID
        let pageIndex: Int
        let readerPageIndex: Int
        let pdfViewID: ObjectIdentifier?
        let pdfDocumentID: ObjectIdentifier?
        let textViewID: ObjectIdentifier?
        let textLayoutRevision: UUID?
        let textSourceIdentity: String?
        let textSourceDigest: String?
        let pageRotation: Int?
        let cropBox: CGRect?
        let contentFrame: CGRect
        let overlayBounds: CGRect
        let zoomScale: Double
    }

    private var ownedSelectionRequestID: UUID? = nil
    private var selectionRequestContext: SelectionRequestContext? = nil
    private var activeGestureContext: GestureContext?
    private weak var activeGesturePDFPage: PDFPage?
    private var pendingErasedAnnotationIDs: Set<String> = []

    private func makeSelectionRequestContext(
        store: AexusWorkspaceStore,
        session: ReaderAnnotationSessionController,
        document: AexusDocument?
    ) -> SelectionRequestContext {
        let sectionIndex: Int?
        if let document, document.format != .pdf {
            sectionIndex = document.id == store.activeDocument?.id
                ? store.activePageIndex
                : (store.readerPageIndex(for: document.id) ?? document.currentPage)
        } else {
            sectionIndex = nil
        }
        return SelectionRequestContext(
            storeID: ObjectIdentifier(store),
            sessionID: ObjectIdentifier(session),
            documentID: document?.id,
            filePath: document?.filePath,
            fileSize: document?.fileSize,
            format: document?.format,
            pageCount: document?.pageCount,
            sectionIndex: sectionIndex,
            route: store.activeRoute,
            toolMode: store.readerToolMode
        )
    }

    fileprivate func synchronizeSelectionRequestContext(
        store nextStore: AexusWorkspaceStore,
        session nextSession: ReaderAnnotationSessionController,
        targetDocument nextDocument: AexusDocument?
    ) {
        let nextContext = makeSelectionRequestContext(
            store: nextStore,
            session: nextSession,
            document: nextDocument ?? nextStore.activeDocument
        )
        if let previousContext = selectionRequestContext, previousContext != nextContext {
            cancelActiveGesture()
            invalidateSelectionUIRequest()
            contextMenuTargetExcerptID = nil
        }
        selectionRequestContext = nextContext
    }

    private func makeGestureContext(pageIndex: Int) -> GestureContext? {
        guard let store, let session, let document = resolvedDocument,
              let requestID = ownedSelectionRequestID,
              session.selectionUIRequestID == requestID,
              pageIndex >= 0, pageIndex < max(1, document.pageCount) else { return nil }
        let contentFrame: CGRect
        let page: PDFPage?
        if let pdfView = attachedPDFView {
            guard let attachedPage = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex),
                  attachedPage.document === pdfView.document else { return nil }
            page = attachedPage
            let media = pdfView.readerMediaBox(for: attachedPage)
            contentFrame = convert(pdfView.convert(media, from: attachedPage), from: pdfView)
        } else if let textView = attachedTextView {
            page = nil
            contentFrame = convert(textView.bounds, from: textView)
        } else if document.format == .image {
            page = nil
            contentFrame = effectiveNonPDFCanvasFrame()
        } else {
            return nil
        }
        return GestureContext(
            selection: makeSelectionRequestContext(store: store, session: session, document: document),
            requestID: requestID,
            pageIndex: pageIndex,
            readerPageIndex: activeOverlayPageIndex(),
            pdfViewID: attachedPDFView.map { ObjectIdentifier($0) },
            pdfDocumentID: (attachedPDFView?.document).map { ObjectIdentifier($0) },
            textViewID: attachedTextView.map { ObjectIdentifier($0) },
            textLayoutRevision: (attachedScrollView as? AexusReaderScrollView)?.readerTextLayoutRevision,
            textSourceIdentity: (attachedTextView as? AexusReaderSelectableTextView)?.readerSourceIdentity,
            textSourceDigest: (attachedScrollView as? AexusReaderScrollView)?.readerTextSourceDigest,
            pageRotation: page?.rotation,
            cropBox: page?.bounds(for: .cropBox),
            contentFrame: contentFrame,
            overlayBounds: bounds,
            zoomScale: store.readerZoomScale
        )
    }

    private var hasCurrentGestureContext: Bool {
        guard let activeGestureContext else { return false }
        return makeGestureContext(pageIndex: activeGestureContext.pageIndex) == activeGestureContext
    }

    private func cancelActiveGesture() {
        guard isDraggingGesture else { return }
        invalidateSelectionUIRequest()
        resetGesture()
        needsDisplay = true
    }

    private func beginSelectionUIRequest(
        store: AexusWorkspaceStore,
        session: ReaderAnnotationSessionController
    ) {
        synchronizeSelectionRequestContext(
            store: store,
            session: session,
            targetDocument: targetDocument
        )
        ownedSelectionRequestID = session.beginSelectionUIRequest()
    }

    private func invalidateSelectionUIRequest() {
        guard let requestID = ownedSelectionRequestID else { return }
        ownedSelectionRequestID = nil
        if let session, session.selectionUIRequestID == requestID,
           let documentID = selectionRequestContext?.documentID,
           session.pendingSelection?.documentID == documentID {
            session.pendingSelection = nil
        }
        session?.invalidateSelectionUIRequest(matching: requestID)
    }

    public func clearAttachedSelection() {
        attachedPDFView?.clearSelection()
        let textViews = attachedTextSurfaces.isEmpty
            ? [attachedTextView].compactMap { $0 } : attachedTextSurfaces.map(\.textView)
        for textView in textViews {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.needsDisplay = true
        }
    }

    public func detachAllObservers() {
        cancelActiveGesture()
        invalidateSelectionUIRequest()
        resetGesture()
        selectionRequestContext = nil
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        attachedPDFView = nil
        attachedPDFDocumentID = nil
        attachedScrollView = nil
        attachedTextView = nil
        attachedTextSurfaces.removeAll()
        attachedTextLayoutRevision = nil
        activeTextSurface = nil
    }

    private weak var attachedPDFView: PDFView?
    private var attachedPDFDocumentID: ObjectIdentifier?
    private weak var attachedScrollView: NSScrollView?
    private weak var attachedTextView: NSTextView?
    private var attachedTextSurfaces: [EPUBRichTextSurface] = []
    private var attachedTextLayoutRevision: UUID?
    private var activeTextSurface: EPUBRichTextSurface?
    private var notificationTokens: [NSObjectProtocol] = []

    private var resolvedDocument: AexusDocument? {
        targetDocument ?? store?.activeDocument
    }

    // Live Gesture State
    private var dragStartInView: CGPoint?
    private var dragCurrentInView: CGPoint?
    private var activeStrokeViewPoints: [CGPoint] = []
    private var activePageForDrag: Int?
    private var isDraggingGesture: Bool = false
    /// Supports Aexus Reader Option-Drag (`⌥` = rectExcerpt, `⌥⇧` = ocrBox) while staying in `.selectText`!
    private var transientOptionToolOverride: ReaderToolMode? = nil
    private var contextMenuTargetExcerptID: String? = nil

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.clear.cgColor
        self.layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        let tokens = notificationTokens
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            detachAllObservers()
        } else {
            rebindSiblingPDFViewIfNeeded()
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            detachAllObservers()
        } else {
            rebindSiblingPDFViewIfNeeded()
        }
    }

    private var hasStaleOrMissingAttachment: Bool {
        if resolvedDocument?.format == .image { return false }
        if let pdf = attachedPDFView {
            return pdf.window == nil
                || (self.window != nil && pdf.window !== self.window)
                || pdf.document.map { ObjectIdentifier($0) } != attachedPDFDocumentID
        }
        if let scroll = attachedScrollView as? AexusReaderScrollView,
           scroll.readerTextLayoutRevision != attachedTextLayoutRevision { return true }
        if let tv = attachedTextView {
            return tv.window == nil || (self.window != nil && tv.window !== self.window)
        }
        return true
    }

    public override var needsDisplay: Bool {
        didSet {
            if needsDisplay {
                layerLink?.highlightBlendView?.needsDisplay = true
            }
        }
    }

    public override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        layerLink?.highlightBlendView?.setNeedsDisplay(invalidRect)
    }

    public override func layout() {
        super.layout()
        if hasStaleOrMissingAttachment {
            rebindSiblingPDFViewIfNeeded()
        }
        layerLink?.highlightBlendView?.needsDisplay = true
    }

    public override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize { cancelActiveGesture() }
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    // MARK: - Automatic Sibling PDFView / NSScrollView Discovery Across AppKitPlatformViewHost

    private static func isSplitBoundaryView(_ view: NSView) -> Bool {
        if view is NSSplitView { return true }
        let cls = NSStringFromClass(type(of: view))
        return cls.contains("SplitView") && !cls.contains("SplitViewItem")
    }

    private static func countOverlayInstances(in view: NSView) -> Int {
        var count = 0
        func walk(_ v: NSView) {
            if v is ReaderInteractiveOverlayNSView {
                count += 1
                return
            }
            for sub in v.subviews {
                walk(sub)
            }
        }
        walk(view)
        return count
    }

    private static func countReaderInstances(in view: NSView, excluding: NSView) -> Int {
        var count = 0
        func walk(_ v: NSView) {
            if v === excluding { return }
            if v is PDFView {
                count += 1
                return
            }
            if v is AexusReaderScrollView {
                count += 1
                return
            }
            if let sv = v as? NSScrollView, sv.documentView is NSTextView {
                count += 1
                return
            }
            for sub in v.subviews {
                walk(sub)
            }
        }
        walk(view)
        return count
    }

    private func discoverSiblingInLocalPane<T: NSView>(finder: (NSView, NSView) -> T?) -> T? {
        var cur = self.superview
        while let candidate = cur {
            if Self.isSplitBoundaryView(candidate) {
                break
            }
            if Self.countOverlayInstances(in: candidate) > 1 || Self.countReaderInstances(in: candidate, excluding: self) > 1 {
                break
            }
            if let found = finder(candidate, self) {
                return found
            }
            cur = candidate.superview
        }
        return nil
    }

    public func rebindSiblingPDFViewIfNeeded() {
        guard let myWindow = window else {
            detachAllObservers()
            return
        }
        let docFormat = resolvedDocument?.format
        let discovered: PDFView?
        if docFormat == nil || docFormat == .pdf {
            if let explicit = explicitPDFView, explicit.window === myWindow {
                discovered = explicit
            } else {
                discovered = discoverSiblingInLocalPane(finder: Self.findPDFView)
            }
        } else {
            discovered = nil
        }

        let discoveredScroll: NSScrollView?
        if discovered == nil, docFormat != .image {
            discoveredScroll = discoverSiblingInLocalPane(finder: Self.findRichTextScrollView)
        } else {
            discoveredScroll = nil
        }
        let richScroll = discoveredScroll as? AexusReaderScrollView
        let discoveredSurfaces = richScroll?.readerTextSurfaces.filter {
            $0.documentID == resolvedDocument?.id
                && $0.sectionIndex == activeOverlayPageIndex()
                && $0.textView.window === myWindow
        } ?? []
        let discoveredText = discoveredSurfaces.first(where: { $0.textView === attachedTextView })?.textView
            ?? discoveredSurfaces.first?.textView
            ?? (richScroll == nil ? discoveredScroll?.documentView as? NSTextView : nil)
        let discoveredRevision = richScroll?.readerTextLayoutRevision
        let surfacesChanged = discoveredSurfaces.count != attachedTextSurfaces.count
            || zip(discoveredSurfaces, attachedTextSurfaces).contains { next, previous in
                next.textView !== previous.textView
                    || next.sourceIdentity != previous.sourceIdentity
                    || next.sourceTextDigest != previous.sourceTextDigest
                    || next.utf16Length != previous.utf16Length
                    || next.sectionIndex != previous.sectionIndex
                    || next.sourceRange != previous.sourceRange
                    || next.pageOrdinal != previous.pageOrdinal
                    || next.chapterFrame != previous.chapterFrame
                    || next.chapterSize != previous.chapterSize
            }
        let discoveredPDFDocumentID = (discovered?.document).map { ObjectIdentifier($0) }
        guard discovered !== attachedPDFView
                || discoveredPDFDocumentID != attachedPDFDocumentID
                || discoveredScroll !== attachedScrollView
                || discoveredText !== attachedTextView
                || discoveredRevision != attachedTextLayoutRevision
                || surfacesChanged else { return }

        // Completed anchored selections may follow reflow. In-flight captures and
        // gestures still lose their request token when their projection changes.
        let pendingToRestore = !isDraggingGesture
            && ownedSelectionRequestID != nil
            && ownedSelectionRequestID == session?.selectionUIRequestID
            && discoveredScroll === attachedScrollView
            && session?.pendingSelection?.documentID == resolvedDocument?.id
            && session?.pendingSelection?.textGeometryAnchor != nil
                ? session?.pendingSelection : nil
        cancelActiveGesture()
        invalidateSelectionUIRequest()
        for token in notificationTokens { NotificationCenter.default.removeObserver(token) }
        notificationTokens.removeAll()
        attachedPDFView = discovered
        attachedPDFDocumentID = discoveredPDFDocumentID
        attachedScrollView = discoveredScroll
        attachedTextView = discoveredText
        attachedTextSurfaces = discoveredSurfaces
        attachedTextLayoutRevision = discoveredRevision

        let nc = NotificationCenter.default
        if let store {
            notificationTokens.append(nc.addObserver(forName: .marginFlushNotebookVersion, object: store, queue: .main) { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self, let request = message.userInfo?["request"] as? NotebookVersionEditFlush,
                          let ann = self.editingTextboxAnnotation,
                          request.owner == (ann.studySetID.isEmpty ? NotebookVersionOwner(kind: .document, id: ann.documentID)
                                            : NotebookVersionOwner(kind: .study, id: ann.studySetID)) else { return }
                    if !self.persistInlineTextbox(ending: false) { request.decline("文本框的编辑尚未提交。") }
                }
            })
        }
        let redrawHandler: @Sendable (Notification) -> Void = { [weak self] _ in
            let handle: @MainActor () -> Void = {
                guard let self else { return }
                self.cancelActiveGesture()
                if self.session?.pendingSelection != nil {
                    self.syncPendingSelectionAnchorAfterViewportChange()
                }
                if self.hasDrawableOverlayContent {
                    self.needsDisplay = true
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { handle() }
            } else {
                Task { @MainActor in handle() }
            }
        }
        let surfacesHandler: @Sendable (Notification) -> Void = { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.rebindSiblingPDFViewIfNeeded()
                }
            } else {
                Task { @MainActor in self?.rebindSiblingPDFViewIfNeeded() }
            }
        }

        if let pdfView = discovered {
            notificationTokens.append(
                nc.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.handleNativePDFTextSelectionChanged() }
                }
            )
            notificationTokens.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main, using: redrawHandler))
            notificationTokens.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main, using: redrawHandler))
            notificationTokens.append(nc.addObserver(forName: .PDFViewDisplayModeChanged, object: pdfView, queue: .main, using: redrawHandler))
            if let scrollView = Self.findScrollView(in: pdfView) {
                scrollView.contentView.postsBoundsChangedNotifications = true
                notificationTokens.append(nc.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: scrollView.contentView,
                    queue: .main, using: redrawHandler
                ))
            }
        } else if let scrollView = discoveredScroll {
            scrollView.contentView.postsBoundsChangedNotifications = true
            notificationTokens.append(nc.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scrollView.contentView,
                queue: .main, using: redrawHandler
            ))
            if richScroll != nil {
                notificationTokens.append(nc.addObserver(
                    forName: .readerRichTextSurfacesDidChange, object: scrollView,
                    queue: .main, using: surfacesHandler
                ))
            }
            let textViews = discoveredSurfaces.isEmpty
                ? [discoveredText].compactMap { $0 } : discoveredSurfaces.map(\.textView)
            for textView in textViews {
                textView.postsFrameChangedNotifications = true
                notificationTokens.append(nc.addObserver(
                    forName: NSView.frameDidChangeNotification, object: textView,
                    queue: .main, using: redrawHandler
                ))
            }
        }
        if let pendingToRestore, let anchor = pendingToRestore.textGeometryAnchor,
           projectTextGeometry(anchor, pageIndex: pendingToRestore.pageIndex) != nil,
           let store, let session {
            beginSelectionUIRequest(store: store, session: session)
            session.pendingSelection = pendingToRestore
        }
        syncPendingSelectionAnchorAfterViewportChange()
        needsDisplay = true
    }

    private var hasDrawableOverlayContent: Bool {
        if session?.pendingSelection != nil { return true }
        if !activeStrokeViewPoints.isEmpty || dragStartInView != nil || activeGestureContext != nil { return true }
        guard let store, let doc = resolvedDocument else { return true }
        if store.excerpts.contains(where: { $0.documentID == doc.id }) { return true }
        if store.annotations.contains(where: { $0.documentID == doc.id }) { return true }
        if session?.marginExpansion(for: doc.id).isActive == true { return true }
        return false
    }

    private static func findRichTextScrollView(in view: NSView, excluding: NSView) -> NSScrollView? {
        if view === excluding { return nil }
        if let scroll = view as? AexusReaderScrollView { return scroll }
        if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
        for sub in view.subviews {
            if let found = findRichTextScrollView(in: sub, excluding: excluding) { return found }
        }
        return nil
    }

    private static func findPDFView(in view: NSView, excluding: NSView) -> PDFView? {
        if view === excluding { return nil }
        if let pdf = view as? PDFView { return pdf }
        for sub in view.subviews {
            if let found = findPDFView(in: sub, excluding: excluding) {
                return found
            }
        }
        return nil
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let sv = view as? NSScrollView { return sv }
        for sub in view.subviews {
            if let found = findScrollView(in: sub) {
                return found
            }
        }
        return nil
    }

    // MARK: - Zero-Leak Cursor Hygiene & Smart Pass-Through Hit Testing

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard let mode = store?.readerToolMode else { return }
        switch mode {
        case .rectExcerpt, .lassoExcerpt, .ocrBox, .pen, .highlighter, .shapeRect, .shapeArrow:
            addCursorRect(bounds, cursor: .crosshair)
        case .textbox:
            addCursorRect(bounds, cursor: .iBeam)
        case .eraser:
            addCursorRect(bounds, cursor: .disappearingItem)
        case .hand:
            addCursorRect(bounds, cursor: .openHand)
        case .selectText, .extendNote:
            break
        }
    }

    private var effectiveToolMode: ReaderToolMode {
        transientOptionToolOverride ?? store?.readerToolMode ?? .selectText
    }

    public override func cursorUpdate(with event: NSEvent) {
        if let window, let shieldCursor = ReaderCursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        if let window, let shieldCursor = ReaderCursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard let store else { return nil }
        let localPt = convert(point, from: superview)
        guard bounds.contains(localPt) else { return nil }
        if let editor = activeTextboxEditor, editor.frame.contains(localPt) {
            return editor.hitTest(localPt) ?? editor
        }
        if let pdfView = attachedPDFView as? AexusInteractivePDFView,
           (pdfView.isFoldControl(at: convert(localPt, to: pdfView)) || pdfView.readerIsNotePaper(at: convert(localPt, to: pdfView))) { return nil }

        // A gesture that begins over an ink canvas still belongs to the native
        // reader. Directly delivered in-progress gestures also have forwarding below.
        switch NSApp.currentEvent?.type {
        case .scrollWheel, .magnify, .smartMagnify, .swipe, .beginGesture, .endGesture, .rotate:
            return nil
        default:
            break
        }
        if (attachedPDFView as? AexusInteractivePDFView)?.isHandPanActive == true { return nil }
        let scroll = attachedPDFView.flatMap { Self.findScrollView(in: $0) } ?? attachedScrollView
        for scroller in [scroll?.verticalScroller, scroll?.horizontalScroller].compactMap({ $0 }) {
            if !scroller.isHidden, scroller.bounds.contains(scroller.convert(localPt, from: self)) {
                return nil
            }
        }

        switch store.readerToolMode {
        case .hand, .extendNote:
            return nil
        case .selectText:
            // Aexus Reader Option-Drag (`⌥`) instant rectangular excerpt / `⌥⇧` instant Vision OCR!
            if store.readerToolMode == .selectText && NSEvent.modifierFlags.contains(.option) {
                return self
            }
            // Pass all scroll/zoom/text-selection events straight to PDFView/Reader,
            // EXCEPT direct clicks/right-clicks on Recall study curtains, existing excerpt highlights, textboxes, or highlighter ink strokes!
            if hitTestExistingExcerpt(at: localPt) != nil
                || hitTestTextboxAnnotation(at: localPt) != nil
                || hitTestHighlighterStroke(at: localPt) != nil
                || hitTestAttachedNotebookAnnotation(at: localPt) != nil {
                return self
            }
            return nil

        case .rectExcerpt, .lassoExcerpt, .ocrBox, .pen, .highlighter, .eraser, .shapeRect, .shapeArrow, .textbox:
            return self
        }
    }

    // Custom Popover Context Menu (Zero Stock NSMenu!) on Existing PDF Excerpt Highlights / Textboxes
    public override func menu(for event: NSEvent) -> NSMenu? { nil }

    public override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hitTB = hitTestTextboxAnnotation(at: pt) {
            presentTextboxPopover(for: hitTB, at: pt)
            return
        }
        if let hitEx = hitTestExistingExcerpt(at: pt) {
            presentExcerptPopover(for: hitEx, at: pt)
            return
        }
        if let hitStroke = hitTestHighlighterStroke(at: pt) {
            presentHighlighterStrokeMenu(for: hitStroke, event: event)
            return
        }
        if let reader = attachedPDFView as? AexusInteractivePDFView,
           let menu = reader.extendedNoteMenu(at: convert(pt, to: reader)) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    private func presentExcerptPopover(for hitEx: Excerpt, at pt: CGPoint) {
        activeStrokePopover?.close()
        contextMenuTargetExcerptID = hitEx.id
        guard let store else { return }
        let palette = store.palette
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        var primaryItems: [ReaderPopoverMenuItem] = []
        if store.canFollowAttachedNotebook(notebookID: hitEx.documentID) {
            primaryItems.append(ReaderPopoverMenuItem(
                id: "ex-attached-source", title: "回到原文", systemImage: "arrow.turn.up.left",
                action: { [weak store, weak popover] in
                    popover?.close()
                    store?.followAttachedNotebookSource(of: hitEx)
                }
            ))
        }
        if !store.isDocumentReaderVisible, hitEx.linkedNodeID != nil {
            primaryItems.append(ReaderPopoverMenuItem(
                id: "ex-locate",
                title: "定位到脑图卡片",
                iconKind: .mindMapFocusTarget,
                action: { [weak self, weak popover] in
                    popover?.close()
                    self?.ctxLocateMindMapNode(NSMenuItem())
                }
            ))
        }
        primaryItems.append(ReaderPopoverMenuItem(
            id: "ex-cloze",
            title: "设为重点挖空 {{c1::…}}",
            systemImage: "highlighter",
            action: { [weak self, weak popover] in
                popover?.close()
                self?.ctxApplyCloze(NSMenuItem())
            }
        ))

        let hasSnapshot = hitEx.imagePath.map { ReaderDocumentSourceRevision.read(filePath: $0) != .missing } ?? false
        let canRasterizeSource = resolvedDocument.map { $0.format == .pdf || $0.format == .image } ?? false
        let hasValidRects = !hitEx.rects.isEmpty && hitEx.rects.allSatisfy {
            $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite
                && $0.width > 0 && $0.height > 0 && $0.isNormalized == hitEx.rects.first?.isNormalized
        }
        primaryItems.append(ReaderPopoverMenuItem(
            id: "ex-ocr",
            title: "Apple Vision 离线 OCR 识别",
            iconKind: .excerptVisionOCR,
            isDisabled: !(hasSnapshot || (canRasterizeSource && hasValidRects)),
            action: { [weak self, weak popover] in
                popover?.close()
                self?.ctxRunVisionOCR(NSMenuItem())
            }
        ))

        let colorChildren: [ReaderPopoverMenuItem] = AexusTokens.highlightPalette.map { swatch in
            ReaderPopoverMenuItem(
                id: "ex-color-\(swatch.index)",
                title: swatch.name,
                swatchHex: swatch.base.hexString,
                isSelected: hitEx.colorIndex == swatch.index,
                action: { [weak self, weak popover] in
                    popover?.close()
                    let dummy = NSMenuItem()
                    dummy.tag = swatch.index
                    self?.ctxChangeExcerptColor(dummy)
                }
            )
        }
        primaryItems.append(ReaderPopoverMenuItem(
            id: "ex-color-menu",
            title: "切换高亮颜色 (16色)",
            swatchHex: AexusTokens.swatch(hitEx.colorIndex).base.hexString,
            children: [ReaderPopoverMenuSection(id: "ex-colors", items: colorChildren)]
        ))
        primaryItems.append(ReaderPopoverMenuItem(
            id: "ex-copy",
            title: "复制摘录文本",
            iconKind: .copyClip,
            action: { [weak self, weak popover] in
                popover?.close()
                self?.ctxCopyExcerpt(NSMenuItem())
            }
        ))

        let sections: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(id: "ex-main", items: primaryItems),
            ReaderPopoverMenuSection(id: "ex-danger", items: [
                ReaderPopoverMenuItem(
                    id: "ex-delete",
                    title: "删除摘录",
                    systemImage: "trash",
                    isDestructive: true,
                    action: { [weak self, weak popover] in
                        popover?.close()
                        self?.ctxDeleteExcerpt(NSMenuItem())
                    }
                )
            ])
        ]
        let panel = ReaderCustomPopoverMenuPanel(
            sections: sections,
            palette: palette,
            minWidth: 210,
            maxWidth: 250,
            maxHeight: 380,
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.contentViewController = NSHostingController(rootView: panel)
        popover.show(relativeTo: CGRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2), of: self, preferredEdge: .maxY)
        activeStrokePopover = popover
    }

    private func presentTextboxPopover(for textbox: PageAnnotation, at pt: CGPoint) {
        activeStrokePopover?.close()
        contextMenuTargetTextboxID = textbox.id
        guard let store else { return }
        let palette = store.palette
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let colorChildren: [ReaderPopoverMenuItem] = AexusTokens.highlightPalette.map { swatch in
            ReaderPopoverMenuItem(
                id: "tb-color-\(swatch.index)",
                title: swatch.name,
                swatchHex: swatch.base.hexString,
                isSelected: textbox.colorIndex == swatch.index,
                action: { [weak self, weak popover] in
                    popover?.close()
                    let dummy = NSMenuItem()
                    dummy.tag = swatch.index
                    self?.ctxRecolorTextbox(dummy)
                }
            )
        }
        let sections: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(id: "tb-main", items: [
                ReaderPopoverMenuItem(
                    id: "tb-edit",
                    title: "编辑文本框内容",
                    iconKind: .textCursor,
                    action: { [weak self, weak popover] in
                        popover?.close()
                        self?.ctxEditTextbox(NSMenuItem())
                    }
                ),
                ReaderPopoverMenuItem(
                    id: "tb-colors",
                    title: "切换颜色 (16色)",
                    swatchHex: AexusTokens.swatch(textbox.colorIndex).base.hexString,
                    children: [ReaderPopoverMenuSection(id: "tb-color-list", items: colorChildren)]
                )
            ]),
            ReaderPopoverMenuSection(id: "tb-danger", items: [
                ReaderPopoverMenuItem(
                    id: "tb-delete",
                    title: "删除文本框",
                    systemImage: "trash",
                    isDestructive: true,
                    action: { [weak self, weak popover] in
                        popover?.close()
                        self?.ctxDeleteTextbox(NSMenuItem())
                    }
                )
            ])
        ]
        let panel = ReaderCustomPopoverMenuPanel(
            sections: sections,
            palette: palette,
            minWidth: 204,
            maxWidth: 244,
            maxHeight: 360,
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.contentViewController = NSHostingController(rootView: panel)
        popover.show(relativeTo: CGRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2), of: self, preferredEdge: .maxY)
        activeStrokePopover = popover
    }

    @objc private func ctxLocateMindMapNode(_ sender: Any?) {
        guard let store, !store.isDocumentReaderVisible,
              let exID = contextMenuTargetExcerptID,
              let ex = store.excerpts.first(where: { $0.id == exID }),
              let nid = ex.linkedNodeID else { return }
        store.jumpToMindMapNode(nid)
    }

    @objc private func ctxApplyCloze(_ sender: Any?) {
        guard let store, let exID = contextMenuTargetExcerptID else { return }
        AexusUndoManager.shared.recordSnapshot(in: store, actionName: "设为重点挖空")
        _ = try? ClozeMarkupEngine.applyCloze(excerptID: exID, database: store.database)
        if store.isDocumentReaderVisible {
            store.reloadActiveDocumentContents()
        } else if let ss = store.activeStudySet {
            store.reloadActiveStudySetContents(for: ss)
        }
        needsDisplay = true
        store.showToast("已设为重点挖空")
    }

    @objc private func ctxRunVisionOCR(_ sender: Any?) {
        guard let store, let exID = contextMenuTargetExcerptID,
              let ex = store.excerpts.first(where: { $0.id == exID }),
              let doc = store.documents.first(where: { $0.id == ex.documentID }) ?? resolvedDocument,
              doc.id == ex.documentID else { return }
        let sourceRoute = store.activeRoute
        let sourceNodeBody = ex.linkedNodeID.flatMap { store.database.getNode(id: $0)?.bodyText }
        let filePath = doc.filePath
        let pageIdx = ex.pageIndex
        let existingImg = ex.imagePath
        let sourceRevision = ReaderDocumentSourceRevision.read(filePath: filePath)
        let snapshotRevision = existingImg.map { ReaderDocumentSourceRevision.read(filePath: $0) }
        let snapshotAvailable = snapshotRevision.map { $0 != .missing } ?? false
        guard snapshotAvailable || doc.format == .pdf || doc.format == .image else {
            store.showToast("选区图片已失效，请重新框选后识别")
            return
        }
        let crop: CodableRect?
        if snapshotAvailable {
            crop = nil
        } else {
            guard let first = ex.rects.first,
                  ex.rects.allSatisfy({
                    $0.isNormalized == first.isNormalized
                        && $0.x.isFinite && $0.y.isFinite
                        && $0.width.isFinite && $0.height.isFinite
                        && $0.width > 0 && $0.height > 0
                  }) else {
                store.showToast("这个摘录没有可识别的图像选区")
                return
            }
            let union = ex.rects.reduce(CGRect.null) { $0.union($1.cgRect) }
            crop = CodableRect(union, isNormalized: first.isNormalized)
        }
        let mediaDir = store.database.mediaDirectoryURL
        Task.detached(priority: .userInitiated) {
            guard sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath),
                  snapshotRevision == existingImg.map({ ReaderDocumentSourceRevision.read(filePath: $0) }) else { return }
            let res: OCRPageResult?
            if snapshotAvailable, let existingImg {
                res = try? VisionOCREngine.recognizeImage(
                    at: existingImg,
                    cropRect: nil,
                    accurate: true,
                    saveSnapshot: false,
                    mediaDirectoryURL: mediaDir
                )
            } else {
                res = try? VisionOCREngine.recognizePage(
                    filePath: filePath,
                    pageIndex: pageIdx,
                    cropRect: crop,
                    scale: 3.0,
                    accurate: true,
                    saveSnapshot: !snapshotAvailable,
                    mediaDirectoryURL: mediaDir
                )
            }
            guard let res, !res.fullText.isEmpty,
                  sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath),
                  snapshotRevision == existingImg.map({ ReaderDocumentSourceRevision.read(filePath: $0) }) else { return }
            await MainActor.run { [weak self] in
                guard sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath),
                      snapshotRevision == existingImg.map({ ReaderDocumentSourceRevision.read(filePath: $0) }),
                      store.activeRoute == sourceRoute,
                      store.readerAnnotationStudySetID == ex.studySetID,
                      let currentDocument = store.database.getDocument(id: doc.id),
                      !currentDocument.isTrashed,
                      currentDocument.filePath == doc.filePath,
                      currentDocument.format == doc.format,
                      currentDocument.fileSize == doc.fileSize else { return }
                let undoSnapshot = AexusUndoManager.shared.makeSnapshot(from: store, actionName: "离线 Vision OCR 更新")
                var didApplyResult = false
                do {
                    try store.database.inTransaction {
                        guard var updated = store.database.getExcerpt(id: exID),
                              updated.studySetID == ex.studySetID,
                              updated.documentID == ex.documentID,
                              updated.pageIndex == ex.pageIndex,
                              updated.rects == ex.rects,
                              updated.textGeometryAnchor == ex.textGeometryAnchor,
                              updated.imagePath == existingImg,
                              updated.text == ex.text,
                              updated.ocrText == ex.ocrText else { return }

                        updated.ocrText = res.fullText
                        updated.text = res.fullText
                        if !snapshotAvailable, let imagePath = res.croppedImagePath { updated.imagePath = imagePath }
                        updated.updatedAt = Date()
                        try store.database.upsertExcerpt(updated)

                        if let nid = updated.linkedNodeID,
                           let sourceNodeID = ex.linkedNodeID,
                           nid == sourceNodeID,
                           let sourceNodeBody,
                           var node = store.database.getNode(id: nid),
                           node.studySetID == updated.studySetID,
                           node.bodyText == sourceNodeBody {
                            node.bodyText = res.fullText
                            node.updatedAt = Date()
                            try store.database.upsertNode(node)
                        }
                        didApplyResult = true
                    }
                } catch {
                    store.showToast("离线 Vision OCR 更新失败")
                    return
                }
                guard didApplyResult else { return }
                if let undoSnapshot { AexusUndoManager.shared.pushSnapshot(undoSnapshot) }
                if store.isDocumentReaderVisible {
                    store.reloadActiveDocumentContents()
                } else if let ss = store.activeStudySet {
                    store.reloadActiveStudySetContents(for: ss)
                }
                self?.needsDisplay = true
                store.showToast("离线 Vision OCR 已更新摘录文本")
            }
        }
    }

    @objc private func ctxChangeExcerptColor(_ sender: NSMenuItem) {
        guard let store, let session, let excerptID = contextMenuTargetExcerptID else { return }
        if session.updateExcerptColor(id: excerptID, colorIndex: max(0, min(15, sender.tag)), store: store) {
            needsDisplay = true
        }
    }

    @objc private func ctxCopyExcerpt(_ sender: Any?) {
        guard let store, let exID = contextMenuTargetExcerptID,
              let ex = store.excerpts.first(where: { $0.id == exID }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ex.ocrText ?? ex.text, forType: .string)
        store.showToast("已复制摘录文本")
    }

    @objc private func ctxDeleteExcerpt(_ sender: Any?) {
        guard let store, let session, let exID = contextMenuTargetExcerptID else { return }
        session.deleteExcerpt(id: exID, store: store)
        needsDisplay = true
    }

    // Forward two-finger trackpad scroll & pinch-zoom to underlying PDFView even when Pen/Rect/Lasso tool is active!
    public override func scrollWheel(with event: NSEvent) {
        if hasStaleOrMissingAttachment {
            rebindSiblingPDFViewIfNeeded()
        }
        if let pdfView = attachedPDFView {
            if let interactive = pdfView as? AexusInteractivePDFView {
                interactive.scrollWheel(with: event)
            } else {
                Self.findScrollView(in: pdfView)?.scrollWheel(with: event)
            }
            needsDisplay = true
        } else if let scrollView = attachedScrollView {
            scrollView.scrollWheel(with: event)
            needsDisplay = true
        } else {
            super.scrollWheel(with: event)
        }
    }

    public override func magnify(with event: NSEvent) {
        if hasStaleOrMissingAttachment { rebindSiblingPDFViewIfNeeded() }
        if let pdfView = attachedPDFView {
            pdfView.magnify(with: event)
            needsDisplay = true
        } else if let store {
            let next = ReaderZoomLimits.clamp(store.readerZoomScale * Double(1.0 + event.magnification))
            store.readerZoomScale = next
            needsDisplay = true
        } else {
            super.magnify(with: event)
        }
    }

    public override func smartMagnify(with event: NSEvent) {
        if hasStaleOrMissingAttachment { rebindSiblingPDFViewIfNeeded() }
        if let pdfView = attachedPDFView {
            pdfView.smartMagnify(with: event)
        } else if let scroll = attachedScrollView {
            scroll.smartMagnify(with: event)
        }
    }

    public override func swipe(with event: NSEvent) {
        if hasStaleOrMissingAttachment { rebindSiblingPDFViewIfNeeded() }
        if let pdfView = attachedPDFView {
            pdfView.swipe(with: event)
        } else if let scroll = attachedScrollView {
            scroll.swipe(with: event)
        }
    }

    // MARK: - Native PDFView Text Selection Hook

    private func handleNativePDFTextSelectionChanged() {
        guard let store, let session, let pdfView = attachedPDFView,
              store.readerToolMode == .selectText,
              let doc = resolvedDocument else { return }

        let pieces = pdfView.currentSelection.map { ReaderPDFSelectionContent.sourceContents(of: $0, in: pdfView) } ?? []
        guard let firstPage = pieces.first?.0, let pageIdx = pdfView.readerPageIndex(for: firstPage) else {
            if session.pendingSelection?.sourceKind == .textSelection,
               (session.pendingSelection?.documentID == nil || session.pendingSelection?.documentID == doc.id) {
                session.pendingSelection = nil
            }
            return
        }

        ReaderAnnotationShortcutHotkeysView.clearOtherWindowPDFSelections(excluding: pdfView)
        ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)

        let pdfRects = pieces.flatMap { $0.1.rects }
        let rectInPDFView = pieces.reduce(CGRect.null) { result, pair in
            let union = pair.1.rects.reduce(CGRect.null) { $0.union($1.cgRect) }
            return result.union(pdfView.convert(union, from: pair.0))
        }
        let rectInOverlay = self.convert(rectInPDFView, from: pdfView)

        beginSelectionUIRequest(store: store, session: session)
        session.pendingSelection = PendingReaderSelection(
            sourceKind: .textSelection,
            documentID: doc.id,
            pageIndex: pageIdx,
            selectedText: pieces.map { $0.1.text }.joined(separator: "\n"),
            pageRects: pdfRects,
            overlayAnchorRect: rectInOverlay
        )
    }

    // MARK: - Mouse / Stylus Event Handling (120Hz Capture)

    public override func mouseDown(with event: NSEvent) {
        guard let store, let session else { return }
        if activeTextboxEditor != nil {
            commitAndDismissInlineTextboxEditor()
        }
        cancelActiveGesture()
        if hasStaleOrMissingAttachment {
            rebindSiblingPDFViewIfNeeded()
        }
        beginSelectionUIRequest(store: store, session: session)
        let pt = convert(event.locationInWindow, from: nil)

        // Check Option-Drag (`⌥`) power-user rectangular excerpt / `⌥⇧` Vision OCR in `.selectText` mode!
        if store.readerToolMode == .selectText && event.modifierFlags.contains(.option) {
            transientOptionToolOverride = event.modifierFlags.contains(.shift) ? .ocrBox : .rectExcerpt
        } else {
            transientOptionToolOverride = nil
        }

        let activeMode = effectiveToolMode

        // Check click on existing excerpt / recall mask / highlighter ink stroke first when in selectText / hand mode
        if activeMode == .selectText || activeMode == .hand {
            pendingDragExcerpt = nil
            pendingDragOrigin = nil
            if let hitEx = hitTestExistingExcerpt(at: pt) {
                session.clearCrossPaneTextSelections(exceptDocumentID: nil)
                if store.recallMaskEnabled {
                    session.pendingSelection = nil
                    if session.revealedRecallExcerptIDs.contains(hitEx.id) {
                        session.revealedRecallExcerptIDs.remove(hitEx.id)
                    } else {
                        session.revealedRecallExcerptIDs.insert(hitEx.id)
                    }
                    needsDisplay = true
                    return
                }
                pendingDragExcerpt = hitEx
                pendingDragOrigin = pt
                let anchor = viewRectForExcerpt(hitEx) ?? CGRect(x: pt.x - 20, y: pt.y - 10, width: 40, height: 20)
                session.pendingSelection = PendingReaderSelection(
                    sourceKind: .existingExcerpt,
                    documentID: hitEx.documentID,
                    pageIndex: hitEx.pageIndex,
                    selectedText: hitEx.text,
                    ocrText: hitEx.ocrText,
                    croppedImagePath: hitEx.imagePath,
                    pageRects: hitEx.rects,
                    overlayAnchorRect: anchor,
                    existingExcerptID: hitEx.id,
                    textGeometryAnchor: hitEx.textGeometryAnchor
                )
                if !store.isDocumentReaderVisible, store.studyLinkMode.linksDocumentToMap,
                   let nodeID = hitEx.linkedNodeID, store.nodes.contains(where: { $0.id == nodeID }) {
                    _ = store.focusLinkedMindMapNodeGently(nodeID)
                }
            } else if let annotation = hitTestAttachedNotebookAnnotation(at: pt),
                      store.followAttachedNotebookSource(of: annotation) {
                session.clearCrossPaneTextSelections(exceptDocumentID: nil)
                session.pendingSelection = nil
            } else if let hitTB = hitTestTextboxAnnotation(at: pt) {
                let docID = (targetDocument ?? store.activeDocument)?.id
                session.clearCrossPaneTextSelections(exceptDocumentID: docID)
                session.pendingSelection = nil
                let rect = projectedAnnotationGeometry(hitTB)?.rects.first ?? CGRect(x: pt.x, y: max(0, pt.y - 16), width: 168, height: 34)
                beginInlineTextboxEditing(for: hitTB, viewRect: rect, isNew: false)
            } else if let hitStroke = hitTestHighlighterStroke(at: pt) {
                let docID = (targetDocument ?? store.activeDocument)?.id
                session.clearCrossPaneTextSelections(exceptDocumentID: docID)
                session.pendingSelection = nil
                presentHighlighterStrokeMenu(for: hitStroke, event: event)
            } else {
                let docID = (targetDocument ?? store.activeDocument)?.id
                session.clearCrossPaneTextSelections(exceptDocumentID: docID)
                session.pendingSelection = nil
            }
            return
        }

        if activeMode == .textbox, let hitTB = hitTestTextboxAnnotation(at: pt) {
            let rect = projectedAnnotationGeometry(hitTB)?.rects.first ?? CGRect(x: pt.x, y: max(0, pt.y - 16), width: 168, height: 34)
            beginInlineTextboxEditing(for: hitTB, viewRect: rect, isNew: false)
            return
        }

        if attachedScrollView is AexusReaderScrollView {
            // A blank trailing page and the gutter have no source surface.
            guard let hitSurface = attachedTextSurfaces.first(where: {
                $0.sourceRange.length > 0 && visibleTextFrame(for: $0).contains(pt)
            }) else {
                invalidateSelectionUIRequest()
                resetGesture()
                return
            }
            activeTextSurface = hitSurface
            attachedTextView = hitSurface.textView
        }

        // Dismiss open floating bar & native text selections if starting a new stroke/marquee
        session.pendingSelection = nil
        ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
        ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
        dragStartInView = pt
        dragCurrentInView = pt
        activeStrokeViewPoints = [pt]
        activePageForDrag = resolvePageIndex(atViewPoint: pt)
        if let pdfView = attachedPDFView, let index = activePageForDrag {
            activeGesturePDFPage = pdfView.readerContentPage(at: index, near: convert(pt, to: pdfView))
        }
        activeGestureContext = activePageForDrag.flatMap { makeGestureContext(pageIndex: $0) }
        guard activeGestureContext != nil else {
            invalidateSelectionUIRequest()
            resetGesture()
            return
        }
        isDraggingGesture = true

        if activeMode == .eraser {
            eraseStrokesNear(viewPoint: pt)
        }
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        if !isDraggingGesture, let dragEx = pendingDragExcerpt, let origin = pendingDragOrigin {
            let pt = convert(event.locationInWindow, from: nil)
            if hypot(pt.x - origin.x, pt.y - origin.y) >= 6 {
                pendingDragExcerpt = nil
                pendingDragOrigin = nil
                let pbItem = NSPasteboardItem()
                pbItem.setString(dragEx.id, forType: NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id"))
                if let doc = resolvedDocument, doc.format == .pdf {
                    let choice = ReaderPDFPageChoice(id: dragEx.id, title: dragEx.text, page: dragEx.pageIndex,
                                                     rects: dragEx.rects, excerptIDs: [dragEx.id])
                    if let scoped = ReaderPDFPageSelections.payload([choice], document: doc).first,
                       let data = try? JSONEncoder().encode(scoped) {
                        pbItem.setData(data, forType: NSPasteboard.PasteboardType(VirtualPDFSelection.dragType.identifier))
                    }
                }
                if !dragEx.text.isEmpty {
                    pbItem.setString(dragEx.text, forType: .string)
                }
                let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                let dragRect = viewRectForExcerpt(dragEx) ?? CGRect(x: pt.x - 40, y: pt.y - 14, width: 80, height: 28)
                dragItem.setDraggingFrame(dragRect, contents: nil)
                beginDraggingSession(with: [dragItem], event: event, source: self)
            }
            return
        }
        guard isDraggingGesture else { return }
        guard hasCurrentGestureContext else {
            cancelActiveGesture()
            return
        }
        let pt = clampToActiveTextSurface(convert(event.locationInWindow, from: nil))
        let previousPoint = dragCurrentInView ?? pt
        dragCurrentInView = pt

        switch effectiveToolMode {
        case .pen, .highlighter, .lassoExcerpt:
            if let last = activeStrokeViewPoints.last {
                let dist = hypot(pt.x - last.x, pt.y - last.y)
                if dist >= 1.5 {
                    activeStrokeViewPoints.append(pt)
                }
            } else {
                activeStrokeViewPoints.append(pt)
            }
        case .eraser:
            eraseStrokesNear(viewPoint: pt, from: previousPoint)
        default:
            break
        }
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        let clickedExcerpt = pendingDragExcerpt
        pendingDragExcerpt = nil
        pendingDragOrigin = nil
        if let clickedExcerpt, let store, store.followAttachedNotebookSource(of: clickedExcerpt) {
            session?.pendingSelection = nil
            resetGesture()
            return
        }
        guard isDraggingGesture, let store, session != nil, let startPt = dragStartInView else {
            resetGesture()
            return
        }
        guard hasCurrentGestureContext else {
            cancelActiveGesture()
            return
        }
        let endPt = clampToActiveTextSurface(convert(event.locationInWindow, from: nil))
        let previousPoint = dragCurrentInView ?? endPt
        dragCurrentInView = endPt
        let activeMode = effectiveToolMode
        if activeMode == .pen || activeMode == .highlighter || activeMode == .lassoExcerpt {
            if let last = activeStrokeViewPoints.last,
               hypot(endPt.x - last.x, endPt.y - last.y) > 0.001 {
                activeStrokeViewPoints.append(endPt)
            }
        }
        defer {
            resetGesture()
            needsDisplay = true
        }

        guard let doc = resolvedDocument else { return }
        let fallbackPage = (doc.id == store.activeDocument?.id) ? store.activePageIndex : doc.currentPage
        let pageIdx = activePageForDrag ?? fallbackPage

        switch activeMode {
        case .rectExcerpt, .ocrBox:
            let viewRect = normalizedViewRect(from: startPt, to: endPt)
            guard viewRect.width >= 8, viewRect.height >= 8 else { return }
            finalizeRectOrOCRSelection(
                viewRect: viewRect,
                pageIndex: pageIdx,
                document: doc,
                forceOCR: activeMode == .ocrBox || (store.activeStudySet?.autoOCR ?? false)
            )

        case .lassoExcerpt:
            guard activeStrokeViewPoints.count >= 5 else { return }
            finalizeLassoSelection(
                viewPoints: activeStrokeViewPoints,
                pageIndex: pageIdx,
                document: doc,
                autoOCR: store.activeStudySet?.autoOCR ?? false
            )

        case .pen, .highlighter:
            guard !activeStrokeViewPoints.isEmpty else { return }
            commitFreehandStroke(
                viewPoints: activeStrokeViewPoints,
                pageIndex: pageIdx,
                document: doc,
                isHighlighter: activeMode == .highlighter
            )

        case .shapeRect, .shapeArrow:
            let dist = hypot(endPt.x - startPt.x, endPt.y - startPt.y)
            guard dist >= 8 else { return }
            commitGeometricShape(
                startViewPt: startPt,
                endViewPt: endPt,
                pageIndex: pageIdx,
                document: doc,
                isArrow: activeMode == .shapeArrow
            )

        case .textbox:
            commitTextboxAnnotation(
                startViewPt: startPt,
                endViewPt: endPt,
                pageIndex: pageIdx,
                document: doc
            )

        case .eraser:
            eraseStrokesNear(viewPoint: endPt, from: previousPoint)
            if !pendingErasedAnnotationIDs.isEmpty {
                session?.eraseAnnotations(ids: pendingErasedAnnotationIDs.sorted(), store: store)
            }

        case .selectText, .hand, .extendNote:
            break
        }
    }

    private func commitTextboxAnnotation(
        startViewPt: CGPoint,
        endViewPt: CGPoint,
        pageIndex: Int,
        document: AexusDocument
    ) {
        guard let store, let ownerID = store.readerAnnotationStudySetID else { return }
        let draggedW = abs(endViewPt.x - startViewPt.x)
        let draggedH = abs(endViewPt.y - startViewPt.y)
        let viewRect: CGRect = (draggedW >= 24 && draggedH >= 18)
            ? CGRect(x: min(startViewPt.x, endViewPt.x), y: min(startViewPt.y, endViewPt.y), width: draggedW, height: draggedH)
            : CGRect(x: startViewPt.x, y: max(0, startViewPt.y - 16), width: 168, height: 34)
        let pageRect: CodableRect
        let textAnchor: ReaderTextGeometryAnchor?
        if let pdfView = attachedPDFView, let pdfPage = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex) {
            let pInPDF = convert(viewRect, to: pdfView)
            pageRect = CodableRect(pdfView.convert(pInPDF, to: pdfPage), isNormalized: false)
            textAnchor = nil
        } else {
            textAnchor = makeTextGeometryAnchor(
                viewPoints: [CGPoint(x: viewRect.minX, y: viewRect.minY), CGPoint(x: viewRect.maxX, y: viewRect.maxY)],
                viewRects: [viewRect],
                pageIndex: pageIndex
            )
            let p0 = convertViewPointToNormalizedPagePoint(CGPoint(x: viewRect.minX, y: viewRect.minY), pageIndex: pageIndex)
            let p1 = convertViewPointToNormalizedPagePoint(CGPoint(x: viewRect.maxX, y: viewRect.maxY), pageIndex: pageIndex)
            pageRect = CodableRect(
                x: min(p0.x, p1.x),
                y: min(p0.y, p1.y),
                width: max(0.005, abs(p1.x - p0.x)),
                height: max(0.002, abs(p1.y - p0.y)),
                isNormalized: true
            )
        }
        let ann = PageAnnotation(
            studySetID: ownerID,
            documentID: document.id,
            pageIndex: pageIndex,
            kind: .textbox,
            points: [],
            rect: pageRect,
            colorIndex: store.activeColorIndex,
            lineWidth: 1.5,
            opacity: 1.0,
            textGeometryAnchor: textAnchor,
            textContent: ""
        )
        beginInlineTextboxEditing(for: ann, viewRect: viewRect, isNew: true)
    }

    public func beginInlineTextboxEditing(for ann: PageAnnotation, viewRect: CGRect, isNew: Bool) {
        if activeTextboxEditor != nil {
            commitAndDismissInlineTextboxEditor()
        }
        let clampedRect = CGRect(
            x: max(4, min(viewRect.minX, max(4, bounds.width - max(120, viewRect.width) - 4))),
            y: max(4, min(viewRect.minY, max(4, bounds.height - max(30, viewRect.height) - 4))),
            width: max(120, viewRect.width),
            height: max(30, viewRect.height)
        )
        let swatch = AexusTokens.swatch(ann.colorIndex)
        let field = NSTextField(frame: clampedRect)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.focusRingType = .none
        field.drawsBackground = true
        field.backgroundColor = swatch.base.withOpacity(0.18).nsColor
        field.textColor = swatch.cardHeader.nsColor
        field.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        field.placeholderString = "输入批注文本…"
        field.stringValue = ann.textContent ?? ""
        field.lineBreakMode = .byWordWrapping
        field.delegate = self
        field.target = self
        field.action = #selector(inlineTextboxFieldAction(_:))
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.borderWidth = 1.25
        field.layer?.borderColor = swatch.cardHeader.cgColor
        field.setAccessibilityIdentifier("reader.textbox.inlineEditor")

        addSubview(field)
        activeTextboxEditor = field
        editingTextboxAnnotation = ann
        editingTextboxIsNew = isNew
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    @objc private func inlineTextboxFieldAction(_ sender: NSTextField) {
        commitAndDismissInlineTextboxEditor()
    }

    public func commitAndDismissInlineTextboxEditor() {
        _ = persistInlineTextbox(ending: true)
    }

    private func persistInlineTextbox(ending: Bool) -> Bool {
        guard let field = activeTextboxEditor, var ann = editingTextboxAnnotation else { return true }
        guard !isCommittingTextboxEditor, let store, let session else { return false }
        let editor = field.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return false }
        isCommittingTextboxEditor = true
        defer { isCommittingTextboxEditor = false }
        let isNew = editingTextboxIsNew
        let trimmed = (editor?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if !isNew {
            guard let latest = store.database.getAnnotation(id: ann.id), latest.textContent == ann.textContent || latest.textContent == trimmed else { return false }
            ann = latest
        }

        if trimmed.isEmpty {
            if !isNew {
                session.eraseAnnotations(ids: [ann.id], store: store)
                guard store.database.getAnnotation(id: ann.id) == nil else { return false }
            }
            editingTextboxIsNew = true
        } else if isNew || ann.textContent != trimmed {
            ann.textContent = trimmed
            session.recordAndPersistAnnotation(ann, store: store, editing: !isNew)
            guard let written = store.database.getAnnotation(id: ann.id), written.textContent == trimmed else { return false }
            editingTextboxAnnotation = written
            editingTextboxIsNew = false
        }
        if ending { cancelInlineTextboxEditor() }
        needsDisplay = true
        return true
    }

    public func cancelInlineTextboxEditor() {
        guard let field = activeTextboxEditor else { return }
        activeTextboxEditor = nil
        editingTextboxAnnotation = nil
        editingTextboxIsNew = false
        field.delegate = nil
        field.removeFromSuperview()
        needsDisplay = true
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        commitAndDismissInlineTextboxEditor()
    }

    public func controlTextDidChange(_ obj: Notification) {
        if let a = editingTextboxAnnotation {
            store?.notebookVersionDraftChanged(for: a.studySetID.isEmpty ? .init(kind: .document, id: a.documentID) : .init(kind: .study, id: a.studySetID))
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitAndDismissInlineTextboxEditor()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineTextboxEditor()
            return true
        }
        return false
    }

    private func resetGesture() {
        dragStartInView = nil
        dragCurrentInView = nil
        activeStrokeViewPoints.removeAll(keepingCapacity: true)
        activePageForDrag = nil
        activeTextSurface = nil
        activeGestureContext = nil
        activeGesturePDFPage = nil
        pendingErasedAnnotationIDs.removeAll(keepingCapacity: true)
        isDraggingGesture = false
        transientOptionToolOverride = nil
    }

    // MARK: - Selection & Stroke Commit Logic

    private struct SelectionCompletionContext: Sendable {
        let requestID: UUID
        let document: AexusDocument
        let route: ActiveWorkspaceRoute
        let toolMode: ReaderToolMode
        let annotationOwnerID: String?
        let continuous: Bool
        let colorIndex: Int
        let autoAddNode: Bool
        let insertAsChild: Bool
        let pdfDocumentID: ObjectIdentifier?
        let textViewID: ObjectIdentifier?
        let textViewSize: CGSize?
        let textLayoutRevision: UUID?
    }

    private func canPublishSelectionResult(
        context: SelectionCompletionContext,
        pageIndex: Int,
        store: AexusWorkspaceStore,
        session: ReaderAnnotationSessionController
    ) -> Bool {
        ownedSelectionRequestID == context.requestID
            && session.selectionUIRequestID == context.requestID
            && self.store === store
            && self.session === session
            && window != nil
            && !isHiddenOrHasHiddenAncestor
            && resolvedDocument?.id == context.document.id
            && resolvedDocument?.filePath == context.document.filePath
            && resolvedDocument?.format == context.document.format
            && store.activeRoute == context.route
            && store.readerToolMode == context.toolMode
            && (attachedPDFView?.document).map { ObjectIdentifier($0) } == context.pdfDocumentID
            && attachedTextView.map { ObjectIdentifier($0) } == context.textViewID
            && attachedTextView?.bounds.size == context.textViewSize
            && (attachedScrollView as? AexusReaderScrollView)?.readerTextLayoutRevision == context.textLayoutRevision
            && (context.document.format == .pdf || activeOverlayPageIndex() == pageIndex)
    }

    private static func finishCapturedSelection(
        _ selection: PendingReaderSelection,
        context: SelectionCompletionContext,
        store: AexusWorkspaceStore,
        session: ReaderAnnotationSessionController,
        overlay: ReaderInteractiveOverlayNSView?
    ) {
        // A completed capture may outlive the next selection, but never its source or owner.
        let hasText = !selection.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSnapshot = selection.croppedImagePath.map {
            ReaderDocumentSourceRevision.read(filePath: $0) != .missing
        } ?? false
        guard hasText || hasSnapshot else {
            if overlay?.canPublishSelectionResult(
                context: context, pageIndex: selection.pageIndex, store: store, session: session
            ) == true {
                session.pendingSelection = nil
                store.showToast("未能读取选区内容，请重新框选")
            }
            return
        }
        guard store.activeRoute == context.route,
              store.readerAnnotationStudySetID == context.annotationOwnerID,
              let currentDocument = store.database.getDocument(id: context.document.id),
              !currentDocument.isTrashed,
              currentDocument.filePath == context.document.filePath,
              currentDocument.format == context.document.format,
              currentDocument.fileSize == context.document.fileSize,
              selection.pageIndex >= 0,
              selection.pageIndex < max(1, currentDocument.pageCount) else { return }

        if context.continuous {
            _ = session.commitSelectionAsExcerpt(
                selection: selection,
                colorIndex: context.colorIndex,
                autoAddNode: context.autoAddNode,
                insertAsChild: context.insertAsChild,
                store: store,
                preserveSelectionUI: true
            )
            return
        }
        guard let overlay,
              overlay.canPublishSelectionResult(
                context: context,
                pageIndex: selection.pageIndex,
                store: store,
                session: session
              ) else { return }
        session.pendingSelection = selection
        overlay.syncPendingSelectionAnchorAfterViewportChange()
    }

    private func processCapturedSelection(
        _ selection: PendingReaderSelection,
        document: AexusDocument,
        sourceRevision: ReaderDocumentSourceRevision,
        liveImage: CGImage?,
        performOCR: Bool,
        cropPrefix: String
    ) {
        guard let store, let session,
              let requestID = ownedSelectionRequestID,
              session.selectionUIRequestID == requestID,
              let cropRect = selection.pageRects.first else { return }
        let context = SelectionCompletionContext(
            requestID: requestID,
            document: document,
            route: store.activeRoute,
            toolMode: store.readerToolMode,
            annotationOwnerID: store.readerAnnotationStudySetID,
            continuous: session.continuousExcerptMode,
            colorIndex: store.activeColorIndex,
            autoAddNode: !store.isDocumentReaderVisible,
            insertAsChild: store.activeStudySet?.autoInsertAsChild ?? true,
            pdfDocumentID: (attachedPDFView?.document).map { ObjectIdentifier($0) },
            textViewID: attachedTextView.map { ObjectIdentifier($0) },
            textViewSize: attachedTextView?.bounds.size,
            textLayoutRevision: (attachedScrollView as? AexusReaderScrollView)?.readerTextLayoutRevision
        )
        let filePath = document.filePath
        let canRasterizeSource = document.format == .pdf || document.format == .image
        let mediaDirectory = store.database.mediaDirectoryURL

        Task.detached(priority: .userInitiated) {
            guard sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath) else { return }
            var result = selection
            if performOCR {
                let recognized: OCRPageResult?
                if let liveImage {
                    recognized = try? VisionOCREngine.recognizeCGImage(
                        liveImage,
                        pageIndex: selection.pageIndex,
                        accurate: true,
                        saveSnapshot: true,
                        mediaDirectoryURL: mediaDirectory
                    )
                } else if canRasterizeSource {
                    // Only PDF/image files share the captured page coordinate space.
                    recognized = try? VisionOCREngine.recognizePage(
                        filePath: filePath,
                        pageIndex: selection.pageIndex,
                        cropRect: cropRect,
                        lassoNormalizedPoints: selection.lassoNormalizedPoints,
                        scale: 3.0,
                        accurate: true,
                        saveSnapshot: true,
                        mediaDirectoryURL: mediaDirectory
                    )
                } else {
                    recognized = nil
                }
                let recognizedText = recognized?.fullText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !recognizedText.isEmpty { result.selectedText = recognizedText }
                result.ocrText = recognizedText.isEmpty ? nil : recognizedText
                result.croppedImagePath = recognized?.croppedImagePath
                if result.croppedImagePath == nil, let liveImage {
                    result.croppedImagePath = VisionOCREngine.saveCroppedCGImage(
                        liveImage, prefix: cropPrefix, mediaDirectoryURL: mediaDirectory
                    )
                }
            } else if let liveImage {
                result.croppedImagePath = VisionOCREngine.saveCroppedCGImage(
                    liveImage,
                    prefix: cropPrefix,
                    mediaDirectoryURL: mediaDirectory
                )
            } else if canRasterizeSource {
                result.croppedImagePath = VisionOCREngine.captureHighDPICrop(
                    filePath: filePath,
                    pageIndex: selection.pageIndex,
                    cropRect: cropRect,
                    lassoNormalizedPoints: selection.lassoNormalizedPoints,
                    scale: 3.0,
                    mediaDirectoryURL: mediaDirectory
                )
            }
            guard sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath) else { return }
            let completedSelection = result
            await MainActor.run { [weak self] in
                guard sourceRevision == ReaderDocumentSourceRevision.read(filePath: filePath) else { return }
                Self.finishCapturedSelection(
                    completedSelection,
                    context: context,
                    store: store,
                    session: session,
                    overlay: self
                )
            }
        }
    }

    private func finalizeRectOrOCRSelection(
        viewRect: CGRect,
        pageIndex: Int,
        document: AexusDocument,
        forceOCR: Bool
    ) {
        guard let session else { return }
        let sourceRevision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
        var codeRect = convertViewRectToDocumentRect(viewRect, pageIndex: pageIndex)
        var anchorViewRect = viewRect

        if session.autoHorizontalExpandRect,
           !codeRect.isNormalized,
           let pdfView = attachedPDFView,
           let page = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex, containing: codeRect.cgRect) {
            let expanded = VisionOCREngine.smartHorizontalExpand(rectInPDF: codeRect.cgRect, on: page)
            let expandedPDF = pdfView.readerFolds == nil ? expanded : expanded.intersection(pdfView.readerSourceCrop(for: page))
            codeRect = CodableRect(expandedPDF, isNormalized: false)
            anchorViewRect = convert(pdfView.convert(expandedPDF, from: page), from: pdfView)
        }

        var embeddedText = ""
        if let pdfView = attachedPDFView,
           let page = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex, containing: codeRect.cgRect),
           !codeRect.isNormalized,
           let selection = page.selection(for: codeRect.cgRect) {
            embeddedText = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } else if let textView = attachedTextView {
            embeddedText = extractTextInTextView(textView, viewRect: anchorViewRect)
        }
        let liveImage = attachedTextView != nil
            ? rasterizeAttachedTextViewRegion(viewRect: anchorViewRect, lassoViewPoints: nil) : nil
        let textAnchor = makeTextGeometryAnchor(viewPoints: [], viewRects: [anchorViewRect], pageIndex: pageIndex)
        guard document.format != .epub || textAnchor != nil else { return }
        let selection = PendingReaderSelection(
            sourceKind: forceOCR ? .ocrSelection : .rectSelection,
            documentID: document.id,
            pageIndex: pageIndex,
            selectedText: embeddedText,
            pageRects: [codeRect],
            overlayAnchorRect: anchorViewRect,
            textGeometryAnchor: textAnchor
        )
        processCapturedSelection(
            selection,
            document: document,
            sourceRevision: sourceRevision,
            liveImage: liveImage,
            performOCR: forceOCR,
            cropPrefix: "rect_excerpt"
        )
    }

    private func finalizeLassoSelection(
        viewPoints: [CGPoint],
        pageIndex: Int,
        document: AexusDocument,
        autoOCR: Bool
    ) {
        let xs = viewPoints.map(\.x)
        let ys = viewPoints.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max(),
              (maxX - minX) >= 12, (maxY - minY) >= 12 else { return }

        let sourceRevision = ReaderDocumentSourceRevision.read(filePath: document.filePath)
        let boundingViewRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let documentRect = convertViewRectToDocumentRect(boundingViewRect, pageIndex: pageIndex)
        let normalizedPoints = viewPoints.map { convertViewPointToNormalizedPagePoint($0, pageIndex: pageIndex) }
        let liveImage = attachedTextView != nil
            ? rasterizeAttachedTextViewRegion(viewRect: boundingViewRect, lassoViewPoints: viewPoints) : nil
        let embeddedText = attachedTextView.map {
            extractTextInTextView($0, viewRect: boundingViewRect, lassoViewPoints: viewPoints)
        } ?? ""
        let textAnchor = makeTextGeometryAnchor(
            viewPoints: viewPoints, viewRects: [boundingViewRect], pageIndex: pageIndex
        )
        guard document.format != .epub || textAnchor != nil else { return }
        let selection = PendingReaderSelection(
            sourceKind: .lassoSelection,
            documentID: document.id,
            pageIndex: pageIndex,
            selectedText: embeddedText,
            pageRects: [documentRect],
            lassoNormalizedPoints: normalizedPoints,
            overlayAnchorRect: boundingViewRect,
            textGeometryAnchor: textAnchor
        )
        processCapturedSelection(
            selection,
            document: document,
            sourceRevision: sourceRevision,
            liveImage: liveImage,
            performOCR: autoOCR,
            cropPrefix: "lasso_excerpt"
        )
    }

    private func extractTextInTextView(
        _ textView: NSTextView,
        viewRect: CGRect,
        lassoViewPoints: [CGPoint]? = nil
    ) -> String {
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return "" }
        let docRect = textView.convert(viewRect, from: self).intersection(textView.bounds)
        guard !docRect.isNull, !docRect.isEmpty,
              docRect.minX.isFinite, docRect.minY.isFinite,
              docRect.width.isFinite, docRect.height.isFinite else { return "" }
        let origin = textView.textContainerOrigin
        let containerRect = docRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        guard glyphRange.location != NSNotFound, glyphRange.length > 0 else { return "" }
        let text = textView.string as NSString

        let lassoPath: CGPath?
        if let points = lassoViewPoints, points.count >= 3 {
            let path = CGMutablePath()
            for (index, point) in points.enumerated() {
                let textPoint = textView.convert(point, from: self)
                let containerPoint = CGPoint(x: textPoint.x - origin.x, y: textPoint.y - origin.y)
                if index == 0 { path.move(to: containerPoint) }
                else { path.addLine(to: containerPoint) }
            }
            path.closeSubpath()
            lassoPath = path
        } else {
            lassoPath = nil
        }

        // A bounding glyph range spans unselected characters between wrapped lines.
        // Keep only intersecting glyphs and merge adjacent source ranges on each visual line.
        var selectedRuns: [(range: NSRange, lineY: CGFloat)] = []
        for glyphIndex in glyphRange.location..<NSMaxRange(glyphRange) {
            let glyph = NSRange(location: glyphIndex, length: 1)
            let glyphRect = layoutManager.boundingRect(forGlyphRange: glyph, in: textContainer)
            guard glyphRect.intersects(containerRect) else { continue }
            if let lassoPath,
               !lassoPath.contains(CGPoint(x: glyphRect.midX, y: glyphRect.midY), using: .evenOdd) {
                continue
            }
            let characterRange = layoutManager.characterRange(forGlyphRange: glyph, actualGlyphRange: nil)
            guard characterRange.location != NSNotFound,
                  characterRange.location >= 0, characterRange.length > 0,
                  characterRange.location < text.length,
                  characterRange.length <= text.length - characterRange.location else { continue }
            let completeRange = text.rangeOfComposedCharacterSequences(for: characterRange)
            let lineY = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil).minY
            if let last = selectedRuns.last,
               abs(last.lineY - lineY) < 0.5,
               completeRange.location <= NSMaxRange(last.range) {
                selectedRuns[selectedRuns.count - 1].range = NSUnionRange(last.range, completeRange)
            } else {
                selectedRuns.append((completeRange, lineY))
            }
        }

        var result = ""
        var lastLineY: CGFloat?
        for run in selectedRuns {
            let fragment = text.substring(with: run.range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty else { continue }
            if let lastLineY, !result.isEmpty {
                result += abs(lastLineY - run.lineY) < 0.5 ? " " : "\n"
            }
            result += fragment
            lastLineY = run.lineY
        }
        return result
    }

    private func rasterizeAttachedTextViewRegion(viewRect: CGRect, lassoViewPoints: [CGPoint]?) -> CGImage? {
        guard let textView = attachedTextView else { return nil }
        let docRect = textView.convert(viewRect, from: self).intersection(textView.bounds).integral
        guard docRect.width >= 6, docRect.height >= 6 else { return nil }

        var renderedCG: CGImage? = nil
        guard let pixelSize = ReaderCanvasCaptureGeometry.pixelDimensions(for: docRect) else { return nil }
        let hiW = pixelSize.width
        let hiH = pixelSize.height
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer,
           let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let hiCtx = CGContext(
               data: nil,
               width: hiW,
               height: hiH,
               bitsPerComponent: 8,
               bytesPerRow: 0,
               space: cs,
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           ) {
            layoutManager.ensureLayout(for: textContainer)
            let origin = textView.textContainerOrigin
            let containerRect = docRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
            if glyphRange.length > 0 {
                let effScaleX = CGFloat(hiW) / max(1, docRect.width)
                let effScaleY = CGFloat(hiH) / max(1, docRect.height)
                NSGraphicsContext.saveGraphicsState()
                let flippedNS = NSGraphicsContext(cgContext: hiCtx, flipped: true)
                NSGraphicsContext.current = flippedNS
                hiCtx.translateBy(x: 0, y: CGFloat(hiH))
                hiCtx.scaleBy(x: effScaleX, y: -effScaleY)
                (textView.backgroundColor).setFill()
                CGRect(origin: .zero, size: docRect.size).fill()
                hiCtx.translateBy(x: -docRect.minX, y: -docRect.minY)
                let drawOrigin = CGPoint(x: origin.x, y: origin.y)
                layoutManager.drawBackground(forGlyphRange: glyphRange, at: drawOrigin)
                layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: drawOrigin)
                NSGraphicsContext.restoreGraphicsState()
                renderedCG = hiCtx.makeImage()
            }
        }

        if renderedCG == nil, let rep = textView.bitmapImageRepForCachingDisplay(in: docRect) {
            textView.cacheDisplay(in: docRect, to: rep)
            renderedCG = rep.cgImage
        }
        guard let rawCG = renderedCG else { return nil }
        guard let lasso = lassoViewPoints, lasso.count >= 3 else { return rawCG }

        let pxW = rawCG.width
        let pxH = rawCG.height
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pxW,
                  height: pxH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return rawCG }

        ctx.setFillColor(PDFThemeFilterPipeline.paperBackgroundRGBA(for: store?.theme ?? .lightWhite).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        let clip = CGMutablePath()
        for (index, point) in lasso.enumerated() {
            let textPoint = textView.convert(point, from: self)
            guard let pixelPoint = ReaderCanvasCaptureGeometry.pixelPoint(
                for: textPoint,
                in: docRect,
                pixelWidth: pxW,
                pixelHeight: pxH
            ) else { return nil }
            if index == 0 { clip.move(to: pixelPoint) }
            else { clip.addLine(to: pixelPoint) }
        }
        clip.closeSubpath()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
        return ctx.makeImage() ?? rawCG
    }

    private func commitFreehandStroke(
        viewPoints: [CGPoint],
        pageIndex: Int,
        document: AexusDocument,
        isHighlighter: Bool
    ) {
        guard let store, let session,
              let ssID = store.readerAnnotationStudySetID,
              !store.isDocumentReaderVisible || store.activeDocument?.id == document.id else { return }

        let textAnchor = makeTextGeometryAnchor(
            viewPoints: viewPoints, viewRects: Self.boundingRect(of: viewPoints).map { [$0] } ?? [], pageIndex: pageIndex
        )
        guard document.format != .epub || textAnchor != nil else { return }
        let normalizedPts = viewPoints.map { convertViewPointToNormalizedPagePoint($0, pageIndex: pageIndex) }
        let xs = normalizedPts.map(\.x), ys = normalizedPts.map(\.y)
        let bbox = CodableRect(
            x: xs.min() ?? 0,
            y: ys.min() ?? 0,
            width: max(0.002, (xs.max() ?? 0) - (xs.min() ?? 0)),
            height: max(0.002, (ys.max() ?? 0) - (ys.min() ?? 0)),
            isNormalized: true
        )

        let ann = PageAnnotation(
            studySetID: ssID,
            documentID: document.id,
            pageIndex: pageIndex,
            kind: isHighlighter ? .highlighterStroke : .inkPen,
            points: normalizedPts,
            rect: bbox,
            colorIndex: store.activeColorIndex,
            lineWidth: isHighlighter ? session.highlighterLineWidth : session.strokeLineWidth,
            opacity: isHighlighter ? 0.36 : session.strokeOpacity,
            textGeometryAnchor: textAnchor
        )
        session.recordAndPersistAnnotation(ann, store: store)
    }

    private func commitGeometricShape(
        startViewPt: CGPoint,
        endViewPt: CGPoint,
        pageIndex: Int,
        document: AexusDocument,
        isArrow: Bool
    ) {
        guard let store, let session,
              let ssID = store.readerAnnotationStudySetID,
              !store.isDocumentReaderVisible || store.activeDocument?.id == document.id else { return }

        let textAnchor = makeTextGeometryAnchor(
            viewPoints: [startViewPt, endViewPt],
            viewRects: [normalizedViewRect(from: startViewPt, to: endViewPt)], pageIndex: pageIndex
        )
        guard document.format != .epub || textAnchor != nil else { return }
        let p0 = convertViewPointToNormalizedPagePoint(startViewPt, pageIndex: pageIndex)
        let p1 = convertViewPointToNormalizedPagePoint(endViewPt, pageIndex: pageIndex)
        let bbox = CodableRect(
            x: min(p0.x, p1.x),
            y: min(p0.y, p1.y),
            width: max(0.004, abs(p1.x - p0.x)),
            height: max(0.004, abs(p1.y - p0.y)),
            isNormalized: true
        )

        let ann = PageAnnotation(
            studySetID: ssID,
            documentID: document.id,
            pageIndex: pageIndex,
            kind: isArrow ? .arrow : .rect,
            points: [p0, p1],
            rect: bbox,
            colorIndex: store.activeColorIndex,
            lineWidth: max(2.0, session.strokeLineWidth),
            opacity: session.strokeOpacity,
            textGeometryAnchor: textAnchor
        )
        session.recordAndPersistAnnotation(ann, store: store)
    }

    private func eraseStrokesNear(viewPoint: CGPoint, from previousPoint: CGPoint? = nil) {
        guard let store, store.readerShowsAnnotations, let doc = resolvedDocument else { return }
        let layers = store.readerInkLayers(for: doc.id)
        let sweepStart = previousPoint ?? viewPoint
        let visibleSet = currentVisiblePageIndexSet()
        let strokeScales = Dictionary(uniqueKeysWithValues: visibleSet.map {
            ($0, projectedPageStrokeScale(pageIndex: $0))
        })
        var idsToDelete: [String] = []

        for ann in store.annotations where ann.documentID == doc.id
            && visibleSet.contains(ann.pageIndex)
            && layers.isEditable(ann)
            && !pendingErasedAnnotationIDs.contains(ann.id) {
            guard let geometry = projectedAnnotationGeometry(ann, near: viewPoint) else { continue }
            if let origin = activeTextSurface,
               geometry.textViewID != ObjectIdentifier(origin.textView) { continue }
            let strokeScale = strokeScales[ann.pageIndex] ?? 1
            let tol = max(14.0, CGFloat(ann.lineWidth) * strokeScale * 0.5 + 8.0)
            if let clip = geometry.clipRect {
                let pointBounds = Self.boundingRect(of: geometry.points) ?? .null
                let geometryBounds = geometry.rects.reduce(pointBounds) { $0.union($1) }
                guard geometryBounds.insetBy(dx: -CGFloat(ann.lineWidth) * 0.5, dy: -CGFloat(ann.lineWidth) * 0.5).intersects(clip) else { continue }
            }

            switch ann.kind {
            case .rect, .textbox:
                if let vRect = geometry.rects.first,
                   (ann.kind == .textbox ? vRect.insetBy(dx: -tol, dy: -tol).contains(viewPoint)
                    : Self.isSegmentNearRectBorder(from: sweepStart, to: viewPoint, rect: vRect, tolerance: tol)) {
                    idsToDelete.append(ann.id)
                } else {
                    let vPts = geometry.points
                    if vPts.count >= 2 {
                        let fallbackRect = CGRect(
                            x: min(vPts[0].x, vPts[1].x),
                            y: min(vPts[0].y, vPts[1].y),
                            width: abs(vPts[1].x - vPts[0].x),
                            height: abs(vPts[1].y - vPts[0].y)
                        )
                        if Self.isSegmentNearRectBorder(from: sweepStart, to: viewPoint, rect: fallbackRect, tolerance: tol) {
                            idsToDelete.append(ann.id)
                        }
                    }
                }

            case .ellipse:
                if let vRect = geometry.rects.first,
                   Self.isSegmentNearEllipseBorder(from: sweepStart, to: viewPoint, rect: vRect, tolerance: tol) {
                    idsToDelete.append(ann.id)
                }

            case .inkPen, .highlighterStroke, .arrow, .line:
                let vPts = geometry.points
                if !vPts.isEmpty {
                    if Self.isSegmentNearPolyline(from: sweepStart, to: viewPoint, points: vPts, tolerance: tol) {
                        idsToDelete.append(ann.id)
                    }
                } else if let vRect = geometry.rects.first,
                          Self.isSegmentNearRectBorder(from: sweepStart, to: viewPoint, rect: vRect, tolerance: tol) {
                    idsToDelete.append(ann.id)
                }
            }
        }
        // Preview erasure immediately, then persist one batch at mouseUp.
        pendingErasedAnnotationIDs.formUnion(idsToDelete)
    }

    private func projectedPageStrokeScale(pageIndex: Int) -> CGFloat {
        guard let pdfView = attachedPDFView,
              let page = pdfView.readerPages(at: pageIndex).first else { return 1 }
        let origin = convert(pdfView.convert(CGPoint.zero, from: page), from: pdfView)
        let xUnit = convert(pdfView.convert(CGPoint(x: 1, y: 0), from: page), from: pdfView)
        let yUnit = convert(pdfView.convert(CGPoint(x: 0, y: 1), from: page), from: pdfView)
        return ReaderCanvasCaptureGeometry.pageStrokeScale(origin: origin, xUnit: xUnit, yUnit: yUnit) ?? 1
    }

    private func projectAnnotationPointToView(_ pt: CodablePoint, isNormalized: Bool, pageIndex: Int) -> CGPoint? {
        if isNormalized {
            return convertNormalizedPagePointToViewPoint(pt, pageIndex: pageIndex, preverifiedVisible: true)
        }
        if let pdfView = attachedPDFView, let page = pdfView.readerPage(at: pageIndex) {
            let inPDFView = pdfView.convert(pt.cgPoint, from: page)
            return self.convert(inPDFView, from: pdfView)
        }
        return convertNormalizedPagePointToViewPoint(pt, pageIndex: pageIndex, preverifiedVisible: true)
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-6 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    private static func distanceBetweenSegments(
        from start: CGPoint, to end: CGPoint,
        and first: CGPoint, to last: CGPoint
    ) -> CGFloat {
        let rx = end.x - start.x, ry = end.y - start.y
        let sx = last.x - first.x, sy = last.y - first.y
        let qx = first.x - start.x, qy = first.y - start.y
        let determinant = rx * sy - ry * sx
        if abs(determinant) > 1e-9 {
            let t = (qx * sy - qy * sx) / determinant
            let u = (qx * ry - qy * rx) / determinant
            if (0...1).contains(t), (0...1).contains(u) { return 0 }
        }
        return min(
            distanceFromPoint(start, toSegmentFrom: first, to: last),
            distanceFromPoint(end, toSegmentFrom: first, to: last),
            distanceFromPoint(first, toSegmentFrom: start, to: end),
            distanceFromPoint(last, toSegmentFrom: start, to: end)
        )
    }

    private static func isSegmentNearPolyline(
        from start: CGPoint, to end: CGPoint,
        points: [CGPoint], tolerance: CGFloat
    ) -> Bool {
        guard let first = points.first else { return false }
        if points.count == 1 {
            return distanceFromPoint(first, toSegmentFrom: start, to: end) <= tolerance
        }
        for index in 0..<(points.count - 1) {
            if distanceBetweenSegments(
                from: start, to: end, and: points[index], to: points[index + 1]
            ) <= tolerance { return true }
        }
        return false
    }

    private static func isSegmentNearRectBorder(
        from start: CGPoint, to end: CGPoint,
        rect: CGRect, tolerance: CGFloat
    ) -> Bool {
        var border = rect.standardized
        let smallShape = border.width < 20 || border.height < 20
        if smallShape {
            border = border.insetBy(dx: -tolerance, dy: -tolerance)
            if border.contains(start) || border.contains(end) { return true }
        }
        let topLeft = CGPoint(x: border.minX, y: border.minY)
        let points = [
            topLeft, CGPoint(x: border.maxX, y: border.minY),
            CGPoint(x: border.maxX, y: border.maxY),
            CGPoint(x: border.minX, y: border.maxY), topLeft
        ]
        return isSegmentNearPolyline(
            from: start, to: end, points: points, tolerance: smallShape ? 0 : tolerance
        )
    }

    private static func isSegmentNearEllipseBorder(
        from start: CGPoint, to end: CGPoint,
        rect: CGRect, tolerance: CGFloat
    ) -> Bool {
        let rect = rect.standardized
        if rect.width < 20 || rect.height < 20 {
            return isSegmentNearRectBorder(from: start, to: end, rect: rect, tolerance: tolerance)
        }
        let points: [CGPoint] = (0...64).map { index in
            let angle = CGFloat(index) * 2 * .pi / 64
            return CGPoint(
                x: rect.midX + cos(angle) * rect.width * 0.5,
                y: rect.midY + sin(angle) * rect.height * 0.5
            )
        }
        return isSegmentNearPolyline(from: start, to: end, points: points, tolerance: tolerance)
    }

    // MARK: - Rich-text surface ownership and source-anchored geometry

    private var selectedTextSurface: EPUBRichTextSurface? {
        activeTextSurface ?? attachedTextSurfaces.first(where: { $0.textView === attachedTextView })
    }

    private func visibleTextFrame(for surface: EPUBRichTextSurface) -> CGRect {
        guard !surface.textView.isHiddenOrHasHiddenAncestor else { return .null }
        // visibleRect is constrained by ancestors, not necessarily by this view's
        // own bounds when AppKit clipping is disabled. Each paper owns only its bounds.
        let localPaper = surface.textView.visibleRect.intersection(surface.textView.bounds)
        guard !localPaper.isNull, !localPaper.isEmpty else { return .null }
        var frame = convert(localPaper, from: surface.textView).intersection(bounds)
        if let scroll = attachedScrollView {
            frame = frame.intersection(convert(scroll.contentView.bounds, from: scroll.contentView))
        }
        return frame
    }

    private func clampToActiveTextSurface(_ point: CGPoint) -> CGPoint {
        let frame: CGRect
        if let surface = activeTextSurface {
            frame = visibleTextFrame(for: surface)
        } else if let pdfView = attachedPDFView, pdfView.readerFolds != nil, let page = activeGesturePDFPage {
            frame = convert(pdfView.convert(pdfView.readerSourceCrop(for: page), from: page), from: pdfView)
        } else {
            return point
        }
        guard !frame.isNull, frame.width > 0, frame.height > 0 else { return point }
        // CGRect's upper boundary belongs to the next unrolled page.
        let insetX = min(0.001, frame.width * 0.5)
        let insetY = min(0.001, frame.height * 0.5)
        return CGPoint(x: min(frame.maxX - insetX, max(frame.minX, point.x)),
                       y: min(frame.maxY - insetY, max(frame.minY, point.y)))
    }

    private struct ProjectedReaderGeometry {
        let points: [CGPoint]
        let rects: [CGRect]
        let clipRect: CGRect?
        let textViewID: ObjectIdentifier?
    }

    private static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    private static func boundingRect(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first, first.x.isFinite, first.y.isFinite else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            guard point.x.isFinite, point.y.isFinite else { return nil }
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func makeTextGeometryAnchor(
        viewPoints: [CGPoint], viewRects: [CGRect], pageIndex: Int
    ) -> ReaderTextGeometryAnchor? {
        guard let surface = selectedTextSurface,
              surface.documentID == resolvedDocument?.id, surface.sectionIndex == pageIndex,
              surface.utf16Length > 0, !surface.sourceTextDigest.isEmpty,
              let referencePoint = dragStartInView ?? viewPoints.first
                ?? viewRects.first.map({ CGPoint(x: $0.midX, y: $0.midY) }),
              let source = surface.sourceAnchor(at: referencePoint, in: self) else { return nil }
        let character = source.characterOffset
        func basisPoint(_ x: Double, _ y: Double) -> CGPoint? {
            surface.viewPoint(for: EPUBRichTextSourceAnchor(
                characterOffset: character, horizontalOffset: x, verticalOffset: y
            ), in: self)
        }
        guard let origin = basisPoint(0, 0), let xUnit = basisPoint(1, 0),
              let yUnit = basisPoint(0, 1) else { return nil }
        let dx = CGPoint(x: xUnit.x - origin.x, y: xUnit.y - origin.y)
        let dy = CGPoint(x: yUnit.x - origin.x, y: yUnit.y - origin.y)
        let determinant = dx.x * dy.y - dx.y * dy.x
        guard determinant.isFinite, abs(determinant) > 1e-9 else { return nil }
        func anchorPoint(_ point: CGPoint) -> ReaderTextAnchorPoint? {
            let vx = point.x - origin.x, vy = point.y - origin.y
            let x = (vx * dy.y - vy * dy.x) / determinant
            let y = (dx.x * vy - dx.y * vx) / determinant
            guard x.isFinite, y.isFinite else { return nil }
            return ReaderTextAnchorPoint(
                utf16Offset: character, dxInLineHeights: Double(x), dyInLineHeights: Double(y)
            )
        }
        // A single source character moves the entire drawing coherently through
        // reflow; independently anchoring every sample would distort the stroke.
        let points = viewPoints.compactMap(anchorPoint)
        guard points.count == viewPoints.count else { return nil }
        var rectCorners: [[ReaderTextAnchorPoint]] = []
        for rect in viewRects {
            let corners = Self.corners(of: rect).compactMap(anchorPoint)
            guard corners.count == 4 else { return nil }
            rectCorners.append(corners)
        }
        guard !points.isEmpty || !rectCorners.isEmpty else { return nil }
        return ReaderTextGeometryAnchor(
            sectionIndex: pageIndex, utf16Length: surface.utf16Length,
            sourceTextDigest: surface.sourceTextDigest, points: points, rectCorners: rectCorners
        )
    }

    private func projectTextGeometry(
        _ anchor: ReaderTextGeometryAnchor, pageIndex: Int
    ) -> ProjectedReaderGeometry? {
        guard anchor.schemaVersion == 1, anchor.sectionIndex == pageIndex,
              pageIndex == activeOverlayPageIndex(), anchor.utf16Length > 0,
              !anchor.sourceTextDigest.isEmpty,
              let reference = anchor.points.first ?? anchor.rectCorners.first?.first,
              let surface = attachedTextSurfaces.first(where: {
                  $0.documentID == resolvedDocument?.id && $0.sectionIndex == pageIndex
                      && $0.utf16Length == anchor.utf16Length
                      && $0.sourceTextDigest == anchor.sourceTextDigest
                      && NSLocationInRange(reference.utf16Offset, $0.sourceRange)
              }) else { return nil }
        let clip = visibleTextFrame(for: surface)
        guard !clip.isNull, !clip.isEmpty else { return nil }
        var bases: [Int: (origin: CGPoint, x: CGPoint, y: CGPoint)] = [:]
        func project(_ point: ReaderTextAnchorPoint) -> CGPoint? {
            guard point.utf16Offset >= 0, point.utf16Offset < anchor.utf16Length,
                  point.dxInLineHeights.isFinite, point.dyInLineHeights.isFinite,
                  NSLocationInRange(point.utf16Offset, surface.sourceRange) else { return nil }
            let basis: (origin: CGPoint, x: CGPoint, y: CGPoint)
            if let cached = bases[point.utf16Offset] {
                basis = cached
            } else {
                func position(_ x: Double, _ y: Double) -> CGPoint? {
                    surface.viewPoint(for: EPUBRichTextSourceAnchor(
                        characterOffset: point.utf16Offset, horizontalOffset: x, verticalOffset: y
                    ), in: self)
                }
                guard let origin = position(0, 0), let xUnit = position(1, 0),
                      let yUnit = position(0, 1) else { return nil }
                basis = (origin, CGPoint(x: xUnit.x - origin.x, y: xUnit.y - origin.y),
                         CGPoint(x: yUnit.x - origin.x, y: yUnit.y - origin.y))
                bases[point.utf16Offset] = basis
            }
            // One TextKit basis per source character, not a glyph lookup per
            // sample of a long freehand stroke.
            let x = CGFloat(point.dxInLineHeights), y = CGFloat(point.dyInLineHeights)
            let projected = CGPoint(x: basis.origin.x + x * basis.x.x + y * basis.y.x,
                                    y: basis.origin.y + x * basis.x.y + y * basis.y.y)
            return projected.x.isFinite && projected.y.isFinite ? projected : nil
        }
        let points = anchor.points.compactMap(project)
        guard points.count == anchor.points.count else { return nil }
        var rects: [CGRect] = []
        for corners in anchor.rectCorners {
            guard corners.count == 4 else { return nil }
            let projected = corners.compactMap(project)
            guard projected.count == 4, let rect = Self.boundingRect(of: projected) else { return nil }
            rects.append(rect)
        }
        return ProjectedReaderGeometry(
            points: points, rects: rects, clipRect: clip, textViewID: ObjectIdentifier(surface.textView)
        )
    }

    private func projectedAnnotationGeometry(_ annotation: PageAnnotation, near viewPoint: CGPoint? = nil) -> ProjectedReaderGeometry? {
        if let pdfView = attachedPDFView, pdfView.readerFolds != nil {
            let pages = pdfView.readerPages(at: annotation.pageIndex)
            let page = viewPoint.flatMap { point in
                pages.first { segment in
                    let clip = pdfView.convert(segment.bounds(for: pdfView.displayBox), from: segment)
                    return self.convert(clip, from: pdfView).contains(point)
                }
            } ?? (viewPoint == nil ? pages.first : nil)
            return page.map { foldedAnnotationGeometry(annotation, on: $0, in: pdfView) }
        }
        if let anchor = annotation.textGeometryAnchor {
            // Source mismatch or a nonvisible source range must never use stale
            // normalized geometry as a substitute for a different piece of text.
            return projectTextGeometry(anchor, pageIndex: annotation.pageIndex)
        }
        let points = annotation.points.compactMap {
            projectAnnotationPointToView($0, isNormalized: annotation.rect.isNormalized, pageIndex: annotation.pageIndex)
        }
        guard points.count == annotation.points.count else { return nil }
        let rect = convertDocumentRectToViewRect(
            annotation.rect, pageIndex: annotation.pageIndex, preverifiedVisible: true
        )
        guard !points.isEmpty || rect != nil else { return nil }
        let surface = points.first.flatMap { point in
            attachedTextSurfaces.first(where: { visibleTextFrame(for: $0).contains(point) })
        } ?? rect.flatMap { rect in
            attachedTextSurfaces.first(where: { visibleTextFrame(for: $0).intersects(rect) })
        }
        return ProjectedReaderGeometry(
            points: points, rects: rect.map { [$0] } ?? [],
            clipRect: surface.map { visibleTextFrame(for: $0) },
            textViewID: surface.map { ObjectIdentifier($0.textView) }
        )
    }

    private func foldedAnnotationGeometry(_ annotation: PageAnnotation, on page: PDFPage, in pdfView: PDFView)
        -> ProjectedReaderGeometry {
        let media = pdfView.readerMediaBox(for: page)
        let crop = pdfView.readerSourceCrop(for: page)
        let points = annotation.points.map { point in
            let pdfPoint = annotation.rect.isNormalized
                ? CGPoint(x: media.minX + point.x * media.width, y: media.minY + point.y * media.height)
                : point.cgPoint
            return convert(pdfView.convert(pdfPoint, from: page), from: pdfView)
        }
        let rects = ReaderPDFGeometry.resolvedHighlight(annotation.rect, mediaBounds: media).map {
            [convert(pdfView.convert($0, from: page), from: pdfView)]
        } ?? []
        return ProjectedReaderGeometry(points: points, rects: rects,
            clipRect: convert(pdfView.convert(crop, from: page), from: pdfView), textViewID: nil)
    }

    private func projectedSelectionGeometry(
        rects: [CodableRect], anchor: ReaderTextGeometryAnchor?, pageIndex: Int, kind: ExcerptKind = .text
    ) -> ProjectedReaderGeometry? {
        if let anchor { return projectTextGeometry(anchor, pageIndex: pageIndex) }
        let projected: [CGRect]
        if let pdfView = attachedPDFView, pdfView.readerFolds != nil {
            let visiblePages = pdfView.visiblePages
            projected = pdfView.readerPages(at: pageIndex).filter { visiblePages.isEmpty || visiblePages.contains($0) }.flatMap { page in
                let media = pdfView.readerMediaBox(for: page)
                let crop = pdfView.readerSourceCrop(for: page)
                let lineRects = ReaderPDFGeometry.tightPerLineRects(
                    for: rects,
                    on: page,
                    kind: kind,
                    mediaBounds: media
                )
                return lineRects.compactMap { resolved -> CGRect? in
                    let visible = resolved.intersection(crop)
                    guard !visible.isEmpty && !visible.isNull else { return nil }
                    return convert(pdfView.convert(visible, from: page), from: pdfView)
                }
            }
        } else if let pdfView = attachedPDFView,
                  let pdfDoc = pdfView.document,
                  pageIndex >= 0, pageIndex < pdfDoc.pageCount,
                  let page = pdfDoc.page(at: pageIndex) {
            let media = page.bounds(for: .mediaBox)
            let lineRects = ReaderPDFGeometry.tightPerLineRects(
                for: rects,
                on: page,
                kind: kind,
                mediaBounds: media
            )
            projected = lineRects.compactMap { pdfRect -> CGRect? in
                let inPDFView = pdfView.convert(pdfRect, from: page)
                let inOverlay = convert(inPDFView, from: pdfView)
                guard !inOverlay.isNull && !inOverlay.isEmpty else { return nil }
                return inOverlay
            }
        } else {
            projected = rects.compactMap { convertDocumentRectToViewRect($0, pageIndex: pageIndex) }
        }
        guard !projected.isEmpty else { return nil }
        return ProjectedReaderGeometry(points: [], rects: projected, clipRect: nil, textViewID: nil)
    }

    // MARK: - Coordinate Transformations (PDFPage Points <-> Normalized [0,1] <-> Flipped Overlay NSView)

    /// Computes currently visible page indices ONCE per frame/hit-test (`<0.02ms`),
    /// avoiding O(N) Objective-C `PDFView.visiblePages` array bridging on 500-page / 2,000-node workloads.
    private func activeOverlayPageIndex() -> Int {
        guard let doc = resolvedDocument else { return store?.activePageIndex ?? 0 }
        if doc.id == store?.activeDocument?.id {
            return store?.activePageIndex ?? 0
        }
        return store?.readerPageIndex(for: doc.id) ?? doc.currentPage
    }

    private func currentVisiblePageIndexSet() -> Set<Int> {
        if let pdfView = attachedPDFView, pdfView.document != nil {
            let pages = pdfView.visiblePages
            if !pages.isEmpty {
                var set = Set<Int>(minimumCapacity: pages.count)
                for p in pages {
                    if pdfView.readerFolds?.slot(for: p)?.isSource == false { continue }
                    if let index = pdfView.readerPageIndex(for: p) { set.insert(index) }
                }
                return set
            }
        }
        return [activeOverlayPageIndex()]
    }

    private func resolvePageIndex(atViewPoint pt: CGPoint) -> Int {
        if let pdfView = attachedPDFView, pdfView.document != nil {
            let ptInPDFView = pdfView.convert(pt, from: self)
            if let page = pdfView.page(for: ptInPDFView, nearest: true), let index = pdfView.readerPageIndex(for: page) {
                return index
            }
        }
        return activeOverlayPageIndex()
    }

    private func effectiveNonPDFCanvasFrame() -> CGRect {
        if let doc = resolvedDocument, doc.format == .image {
            if let perDocFrame = session?.activeImageViewportFrames[doc.id],
               perDocFrame.width > 2, perDocFrame.height > 2 {
                return perDocFrame
            }
            if doc.id == store?.activeDocument?.id,
               let imgFrame = session?.activeImageViewportFrame,
               imgFrame.width > 2, imgFrame.height > 2 {
                return imgFrame
            }
        }
        return bounds
    }

    private func convertViewRectToDocumentRect(_ viewRect: CGRect, pageIndex: Int) -> CodableRect {
        if let pdfView = attachedPDFView,
           let page = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex) {
            let rectInPDFView = pdfView.convert(viewRect, from: self)
            let pdfRect = pdfView.convert(rectInPDFView, to: page)
            return CodableRect(pdfRect, isNormalized: false)
        }
        if let surface = selectedTextSurface {
            let rect = surface.chapterRect(from: viewRect, in: self)
            let width = max(1, surface.chapterSize.width), height = max(1, surface.chapterSize.height)
            return CodableRect(
                x: Double(rect.minX / width), y: Double((height - rect.maxY) / height),
                width: Double(rect.width / width), height: Double(rect.height / height), isNormalized: true
            )
        }
        if let textView = attachedTextView {
            let docRect = textView.convert(viewRect, from: self)
            let w = max(1.0, textView.bounds.width)
            let h = max(1.0, textView.bounds.height)
            return CodableRect(
                x: Double(docRect.minX / w),
                y: Double((h - docRect.maxY) / h),
                width: Double(docRect.width / w),
                height: Double(docRect.height / h),
                isNormalized: true
            )
        }
        let ref = effectiveNonPDFCanvasFrame()
        let w = max(1.0, ref.width)
        let h = max(1.0, ref.height)
        return CodableRect(
            x: Double((viewRect.minX - ref.minX) / w),
            y: Double((ref.maxY - viewRect.maxY) / h),
            width: Double(viewRect.width / w),
            height: Double(viewRect.height / h),
            isNormalized: true
        )
    }

    private func syncPendingSelectionAnchorAfterViewportChange() {
        guard self.window != nil, self.bounds.width > 1, self.bounds.height > 1 else { return }
        if let pv = attachedPDFView, pv.currentSelection != nil, !pv.hasVisibleCurrentSelection {
            pv.clearSelection()
        }
        guard let session,
              var pending = session.pendingSelection,
              let targetDocID = (targetDocument ?? store?.activeDocument)?.id,
              pending.documentID == targetDocID else { return }
        guard !pending.pageRects.isEmpty else { return }

        if let pv = attachedPDFView {
            if !pv.isSelectionVisibleInViewport(pageIndex: pending.pageIndex, rects: pending.pageRects) {
                session.pendingSelection = nil
                if !pv.hasVisibleCurrentSelection {
                    pv.clearSelection()
                }
                return
            }
        }

        let geometry = projectedSelectionGeometry(
            rects: pending.pageRects, anchor: pending.textGeometryAnchor, pageIndex: pending.pageIndex
        )
        var unionRect: CGRect = .null
        for rect in geometry?.rects ?? [] {
            let visible = geometry?.clipRect.map { rect.intersection($0) } ?? rect
            if !visible.isNull, !visible.isEmpty { unionRect = unionRect.union(visible) }
        }
        if unionRect.isNull || !bounds.intersects(unionRect) {
            session.pendingSelection = nil
            if let pv = attachedPDFView, !pv.hasVisibleCurrentSelection {
                pv.clearSelection()
            }
        } else if abs(unionRect.minX - pending.overlayAnchorRect.minX) > 1.0
                    || abs(unionRect.minY - pending.overlayAnchorRect.minY) > 1.0
                    || abs(unionRect.width - pending.overlayAnchorRect.width) > 1.0
                    || abs(unionRect.height - pending.overlayAnchorRect.height) > 1.0 {
            pending.overlayAnchorRect = unionRect
            session.pendingSelection = pending
        }
    }

    private func convertDocumentRectToViewRect(_ docRect: CodableRect, pageIndex: Int, preverifiedVisible: Bool = false) -> CGRect? {
        if let pdfView = attachedPDFView {
            guard let page = pdfView.readerPages(at: pageIndex).first else { return nil }
            if !preverifiedVisible {
                let visiblePages = pdfView.visiblePages
                if !visiblePages.isEmpty && !visiblePages.contains(page) {
                    return nil
                }
            }
            let media = pdfView.readerMediaBox(for: page)
            let looksNormalized = docRect.isNormalized || (
                docRect.x >= 0 && docRect.y >= 0 &&
                docRect.x <= 1.0 && docRect.y <= 1.0 &&
                docRect.width > 0 && docRect.width <= 1.0 &&
                docRect.height > 0 && docRect.height <= 1.0
            )
            let pdfRect: CGRect
            if looksNormalized {
                pdfRect = CGRect(
                    x: media.minX + CGFloat(docRect.x) * media.width,
                    y: media.minY + CGFloat(docRect.y) * media.height,
                    width: CGFloat(docRect.width) * media.width,
                    height: CGFloat(docRect.height) * media.height
                )
            } else {
                pdfRect = docRect.cgRect
            }
            let rectInPDFView = pdfView.convert(pdfRect, from: page)
            return self.convert(rectInPDFView, from: pdfView)
        }
        guard pageIndex == activeOverlayPageIndex() else { return nil }
        if let firstSurface = attachedTextSurfaces.first {
            let size = firstSurface.chapterSize
            let chapterRect = docRect.isNormalized ? CGRect(
                x: CGFloat(docRect.x) * size.width,
                y: (1 - CGFloat(docRect.y + docRect.height)) * size.height,
                width: CGFloat(docRect.width) * size.width, height: CGFloat(docRect.height) * size.height
            ) : docRect.cgRect
            for surface in attachedTextSurfaces {
                if let rect = surface.viewRect(fromChapter: chapterRect, in: self) { return rect }
            }
            return nil
        }
        if attachedScrollView is AexusReaderScrollView { return nil }
        if let textView = attachedTextView {
            let w = max(1.0, textView.bounds.width)
            let h = max(1.0, textView.bounds.height)
            let inDoc: CGRect
            if docRect.isNormalized {
                inDoc = CGRect(
                    x: CGFloat(docRect.x) * w,
                    y: h - CGFloat(docRect.y + docRect.height) * h,
                    width: CGFloat(docRect.width) * w,
                    height: CGFloat(docRect.height) * h
                )
            } else {
                inDoc = docRect.cgRect
            }
            return self.convert(inDoc, from: textView)
        }
        let ref = effectiveNonPDFCanvasFrame()
        let w = max(1.0, ref.width)
        let h = max(1.0, ref.height)
        if docRect.isNormalized {
            return CGRect(
                x: ref.minX + CGFloat(docRect.x) * w,
                y: ref.minY + h - CGFloat(docRect.y + docRect.height) * h,
                width: CGFloat(docRect.width) * w,
                height: CGFloat(docRect.height) * h
            )
        }
        return docRect.cgRect
    }

    private func convertViewPointToNormalizedPagePoint(_ viewPt: CGPoint, pageIndex: Int) -> CodablePoint {
        if let pdfView = attachedPDFView,
           let page = activeGesturePDFPage ?? pdfView.readerPage(at: pageIndex) {
            let media = pdfView.readerMediaBox(for: page)
            let ptInPDFView = pdfView.convert(viewPt, from: self)
            let pdfPt = pdfView.convert(ptInPDFView, to: page)
            return CodablePoint(
                x: Double((pdfPt.x - media.minX) / max(1, media.width)),
                y: Double((pdfPt.y - media.minY) / max(1, media.height))
            )
        }
        if let surface = selectedTextSurface {
            let point = surface.chapterPoint(from: viewPt, in: self)
            let width = max(1, surface.chapterSize.width), height = max(1, surface.chapterSize.height)
            return CodablePoint(x: Double(point.x / width), y: Double((height - point.y) / height))
        }
        if let textView = attachedTextView {
            let docPt = textView.convert(viewPt, from: self)
            let w = max(1.0, textView.bounds.width)
            let h = max(1.0, textView.bounds.height)
            return CodablePoint(x: Double(docPt.x / w), y: Double((h - docPt.y) / h))
        }
        let ref = effectiveNonPDFCanvasFrame()
        let w = max(1.0, ref.width)
        let h = max(1.0, ref.height)
        return CodablePoint(
            x: Double((viewPt.x - ref.minX) / w),
            y: Double((ref.maxY - viewPt.y) / h)
        )
    }

    private func convertNormalizedPagePointToViewPoint(_ normPt: CodablePoint, pageIndex: Int, preverifiedVisible: Bool = false) -> CGPoint? {
        if let pdfView = attachedPDFView {
            guard let page = pdfView.readerPages(at: pageIndex).first else { return nil }
            if !preverifiedVisible {
                if !pdfView.visiblePages.isEmpty && !pdfView.visiblePages.contains(page) {
                    return nil
                }
            }
            let media = pdfView.readerMediaBox(for: page)
            let pdfPt = CGPoint(
                x: media.minX + CGFloat(normPt.x) * media.width,
                y: media.minY + CGFloat(normPt.y) * media.height
            )
            let inPDFView = pdfView.convert(pdfPt, from: page)
            return self.convert(inPDFView, from: pdfView)
        }
        guard pageIndex == activeOverlayPageIndex() else { return nil }
        if let firstSurface = attachedTextSurfaces.first {
            let size = firstSurface.chapterSize
            let chapterPoint = CGPoint(x: CGFloat(normPt.x) * size.width, y: (1 - CGFloat(normPt.y)) * size.height)
            for surface in attachedTextSurfaces {
                if let point = surface.viewPoint(fromChapter: chapterPoint, in: self) { return point }
            }
            return nil
        }
        if attachedScrollView is AexusReaderScrollView { return nil }
        if let textView = attachedTextView {
            let w = max(1.0, textView.bounds.width)
            let h = max(1.0, textView.bounds.height)
            let docPt = CGPoint(x: CGFloat(normPt.x) * w, y: h - CGFloat(normPt.y) * h)
            return self.convert(docPt, from: textView)
        }
        let ref = effectiveNonPDFCanvasFrame()
        let w = max(1.0, ref.width)
        let h = max(1.0, ref.height)
        return CGPoint(
            x: ref.minX + CGFloat(normPt.x) * w,
            y: ref.minY + h - CGFloat(normPt.y) * h
        )
    }

    private func hitTestExistingExcerpt(at viewPoint: CGPoint) -> Excerpt? {
        guard let store, store.readerShowsAnnotations, let doc = resolvedDocument else { return nil }
        let visibleSet = currentVisiblePageIndexSet()
        let skipInlineTextExcerpts = (attachedTextView != nil)
        for ex in store.excerpts.reversed() where ex.documentID == doc.id && visibleSet.contains(ex.pageIndex) {
            if skipInlineTextExcerpts && ex.kind == .text { continue }
            guard let geometry = projectedSelectionGeometry(
                rects: ex.rects, anchor: ex.textGeometryAnchor, pageIndex: ex.pageIndex
            ) else { continue }
            if let clip = geometry.clipRect, !clip.contains(viewPoint) { continue }
            if geometry.rects.contains(where: { $0.insetBy(dx: -3, dy: -3).contains(viewPoint) }) { return ex }
        }
        return nil
    }

    private func hitTestTextboxAnnotation(at viewPoint: CGPoint) -> PageAnnotation? {
        guard let store, store.readerShowsAnnotations, let doc = resolvedDocument else { return nil }
        let layers = store.readerInkLayers(for: doc.id)
        let visibleSet = currentVisiblePageIndexSet()
        for ann in store.annotations.reversed()
        where ann.documentID == doc.id && ann.kind == .textbox
            && layers.isEditable(ann) && visibleSet.contains(ann.pageIndex) {
            guard let geometry = projectedAnnotationGeometry(ann, near: viewPoint) else { continue }
            if let clip = geometry.clipRect, !clip.contains(viewPoint) { continue }
            if let vRect = geometry.rects.first, vRect.insetBy(dx: -4, dy: -4).contains(viewPoint) {
                return ann
            }
        }
        return nil
    }

    @objc private func ctxEditTextbox(_ sender: NSMenuItem) {
        guard let store, let tbID = contextMenuTargetTextboxID,
              let ann = store.annotations.first(where: { $0.id == tbID }) else { return }
        let rect = projectedAnnotationGeometry(ann)?.rects.first ?? CGRect(x: 40, y: 40, width: 168, height: 34)
        beginInlineTextboxEditing(for: ann, viewRect: rect, isNew: false)
    }

    @objc private func ctxRecolorTextbox(_ sender: NSMenuItem) {
        guard let store, let session, let tbID = contextMenuTargetTextboxID,
              var ann = store.annotations.first(where: { $0.id == tbID }) else { return }
        let colorIndex = sender.tag
        guard ann.colorIndex != colorIndex else { return }
        ann.colorIndex = colorIndex
        session.recordAndPersistAnnotation(ann, store: store, editing: true)
        store.activeColorIndex = colorIndex
        needsDisplay = true
    }

    @objc private func ctxDeleteTextbox(_ sender: NSMenuItem) {
        guard let store, let session, let tbID = contextMenuTargetTextboxID,
              store.annotations.contains(where: { $0.id == tbID }) else { return }
        session.eraseAnnotations(ids: [tbID], store: store)
        needsDisplay = true
    }

    private func hitTestHighlighterStroke(at viewPoint: CGPoint) -> PageAnnotation? {
        guard let store, store.readerShowsAnnotations, let doc = resolvedDocument else { return nil }
        let layers = store.readerInkLayers(for: doc.id)
        let visibleSet = currentVisiblePageIndexSet()
        for ann in store.annotations.reversed()
        where ann.documentID == doc.id && ann.kind == .highlighterStroke
            && layers.isEditable(ann) && visibleSet.contains(ann.pageIndex) {
            guard let geometry = projectedAnnotationGeometry(ann, near: viewPoint) else { continue }
            if let clip = geometry.clipRect, !clip.contains(viewPoint) { continue }
            let strokeScale = projectedPageStrokeScale(pageIndex: ann.pageIndex)
            let tol = max(10.0, CGFloat(ann.lineWidth) * strokeScale * 0.5 + 4.0)
            if !geometry.points.isEmpty {
                if Self.isSegmentNearPolyline(from: viewPoint, to: viewPoint, points: geometry.points, tolerance: tol) {
                    return ann
                }
            } else if let vRect = geometry.rects.first, vRect.insetBy(dx: -tol, dy: -tol).contains(viewPoint) {
                return ann
            }
        }
        return nil
    }

    private var activeStrokePopover: NSPopover?

    private func hitTestAttachedNotebookAnnotation(at point: CGPoint) -> PageAnnotation? {
        guard let store, store.readerShowsAnnotations, !store.recallMaskEnabled, let document = resolvedDocument,
              store.canFollowAttachedNotebook(notebookID: document.id) else { return nil }
        let layers = store.readerInkLayers(for: document.id)
        let visiblePages = currentVisiblePageIndexSet()
        for annotation in store.annotations.reversed()
        where annotation.documentID == document.id && visiblePages.contains(annotation.pageIndex)
            && layers.displayOpacity(of: annotation, recalling: false) != nil {
            guard let geometry = projectedAnnotationGeometry(annotation, near: point) else { continue }
            if let clip = geometry.clipRect, !clip.contains(point) { continue }
            let tolerance = max(8, CGFloat(annotation.lineWidth) * projectedPageStrokeScale(pageIndex: annotation.pageIndex) * 0.5 + 4)
            let isHit = geometry.points.isEmpty
                ? geometry.rects.contains { $0.insetBy(dx: -4, dy: -4).contains(point) }
                : Self.isSegmentNearPolyline(from: point, to: point, points: geometry.points, tolerance: tolerance)
            if isHit { return annotation }
        }
        return nil
    }

    private func presentHighlighterStrokeMenu(for stroke: PageAnnotation, event: NSEvent) {
        activeStrokePopover?.close()
        contextMenuTargetStrokeID = stroke.id
        guard let store else { return }
        let palette = store.palette
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let colorItems: [ReaderPopoverMenuItem] = (0..<AexusTokens.highlightPalette.count).map { colorIdx in
            let sw = AexusTokens.swatch(colorIdx)
            return ReaderPopoverMenuItem(
                id: "hl-color-\(colorIdx)",
                title: sw.name,
                swatchHex: sw.base.hexString,
                isSelected: stroke.colorIndex == colorIdx,
                action: { [weak self, weak popover] in
                    popover?.close()
                    self?.applyHighlighterStrokeRecolor(strokeID: stroke.id, colorIndex: colorIdx)
                }
            )
        }
        let sections: [ReaderPopoverMenuSection] = [
            ReaderPopoverMenuSection(id: "colors", title: "荧光笔颜色 (16色)", items: colorItems),
            ReaderPopoverMenuSection(id: "danger", items: [
                ReaderPopoverMenuItem(
                    id: "hl-delete",
                    title: "删除荧光笔笔迹",
                    systemImage: "trash",
                    isDestructive: true,
                    action: { [weak self, weak popover] in
                        popover?.close()
                        self?.applyHighlighterStrokeDelete(strokeID: stroke.id)
                    }
                )
            ])
        ]
        let panel = ReaderCustomPopoverMenuPanel(
            sections: sections,
            palette: palette,
            minWidth: 196,
            maxWidth: 230,
            maxHeight: 360,
            onDismiss: { [weak popover] in popover?.close() }
        )
        let hosting = NSHostingController(rootView: panel)
        popover.contentViewController = hosting
        let pt = convert(event.locationInWindow, from: nil)
        let anchorRect = CGRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2)
        popover.show(relativeTo: anchorRect, of: self, preferredEdge: .maxY)
        activeStrokePopover = popover
    }

    private func applyHighlighterStrokeRecolor(strokeID: String, colorIndex: Int) {
        guard let store, let session,
              var ann = store.annotations.first(where: { $0.id == strokeID }) else { return }
        guard ann.colorIndex != colorIndex else { return }
        ann.colorIndex = colorIndex
        session.recordAndPersistAnnotation(ann, store: store, editing: true)
        store.activeColorIndex = colorIndex
        needsDisplay = true
    }

    private func applyHighlighterStrokeDelete(strokeID: String) {
        guard let store, let session,
              store.annotations.contains(where: { $0.id == strokeID }) else { return }
        session.eraseAnnotations(ids: [strokeID], store: store)
        needsDisplay = true
    }

    @objc private func ctxRecolorHighlighterStroke(_ sender: NSMenuItem) {
        guard let strokeID = contextMenuTargetStrokeID else { return }
        applyHighlighterStrokeRecolor(strokeID: strokeID, colorIndex: sender.tag)
    }

    @objc private func ctxDeleteHighlighterStroke(_ sender: NSMenuItem) {
        guard let strokeID = contextMenuTargetStrokeID else { return }
        applyHighlighterStrokeDelete(strokeID: strokeID)
    }

    private func viewRectForExcerpt(_ ex: Excerpt) -> CGRect? {
        guard let geometry = projectedSelectionGeometry(
            rects: ex.rects, anchor: ex.textGeometryAnchor, pageIndex: ex.pageIndex
        ) else { return nil }
        let visible = geometry.rects.map { rect in geometry.clipRect.map { rect.intersection($0) } ?? rect }
            .filter { !$0.isNull && !$0.isEmpty }
        guard let first = visible.first else { return nil }
        return visible.dropFirst().reduce(first) { $0.union($1) }
    }

    private func normalizedViewRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    // MARK: - 120Hz CoreGraphics Vector Rendering (Highlights + Cloze Badges + Recall Masks + Catmull-Rom Ink)

    public override func draw(_ dirtyRect: NSRect) {
        if hasStaleOrMissingAttachment {
            rebindSiblingPDFViewIfNeeded()
        }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Standalone fallback when no paired `ReaderHighlightBlendNSView` sibling is mounted.
        // When paired, `ReaderHighlightBlendNSView` draws highlights into its own GPU-blended layer
        // (`.multiply` on light themes, `.screen` on dark themes) so they are never double-drawn.
        if layerLink?.highlightBlendView == nil {
            drawInkPreservingHighlights(in: ctx, dirtyRect: dirtyRect)
        }
        drawForegroundAnnotations(in: ctx, dirtyRect: dirtyRect)
    }

    /// Draws ONLY ink-preserving highlights (unmasked excerpt interior fills, persisted `.highlighterStroke`
    /// ink, and live `.highlighter` drag preview). Invoked by `ReaderHighlightBlendNSView` (composited over
    /// `PDFView` with GPU `.multiply`/`.screen`) or directly as fallback when unpaired.
    public func drawInkPreservingHighlights(in ctx: CGContext, dirtyRect: NSRect) {
        if hasStaleOrMissingAttachment {
            rebindSiblingPDFViewIfNeeded()
        }
        guard let store,
              let doc = resolvedDocument else { return }

        let recallMaskOn = store.recallMaskEnabled
        let revealedSet = session?.revealedRecallExcerptIDs ?? []
        let selectedExID = session?.pendingSelection?.existingExcerptID
        let fillStyle = session?.excerptFillStyle ?? .borderAndFill
        let visibleSet = currentVisiblePageIndexSet()
        let strokeScales = Dictionary(uniqueKeysWithValues: visibleSet.map {
            ($0, projectedPageStrokeScale(pageIndex: $0))
        })
        let skipInlineTextExcerpts = (attachedTextView != nil)

        // 1. Unmasked excerpt interior fills (per-line rounded rects)
        if store.readerShowsAnnotations && fillStyle != .borderOnly {
            for ex in store.excerpts where ex.documentID == doc.id && visibleSet.contains(ex.pageIndex) {
                if skipInlineTextExcerpts && ex.kind == .text { continue }
                let isMasked = recallMaskOn && !revealedSet.contains(ex.id)
                if isMasked { continue }

                guard let geometry = projectedSelectionGeometry(
                    rects: ex.rects, anchor: ex.textGeometryAnchor, pageIndex: ex.pageIndex, kind: ex.kind
                ) else { continue }
                ctx.saveGState()
                if let clip = geometry.clipRect { ctx.clip(to: clip) }
                defer { ctx.restoreGState() }

                let isSelected = (selectedExID == ex.id)
                let calibratedFill = AexusTokens.readerHighlightFill(
                    colorIndex: ex.colorIndex,
                    theme: store.theme,
                    selected: isSelected || fillStyle == .fillOnly
                )
                let effectiveFill: AexusRGBA = ex.kind == .text
                    ? calibratedFill
                    : calibratedFill.withOpacity(min(calibratedFill.a, fillStyle == .fillOnly ? 0.24 : 0.16))
                ctx.setFillColor(effectiveFill.cgColor)

                for vRect in geometry.rects {
                    guard vRect.intersects(dirtyRect.insetBy(dx: -24, dy: -24)) else { continue }
                    let radius = min(3.0, min(vRect.width, vRect.height) * 0.45)
                    let rounded = CGPath(roundedRect: vRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    ctx.addPath(rounded)
                    ctx.fillPath()
                }
            }
        }

        // 2. Persisted `.highlighterStroke` annotations (reference + editable ink layers)
        if store.readerShowsAnnotations {
            let layers = store.readerInkLayers(for: doc.id)
            let onPage = store.annotations.lazy.filter {
                $0.documentID == doc.id && $0.kind == .highlighterStroke && visibleSet.contains($0.pageIndex)
                    && !self.pendingErasedAnnotationIDs.contains($0.id) && self.editingTextboxAnnotation?.id != $0.id
            }
            if layers.referenceID != nil && !store.recallMaskEnabled {
                for ann in onPage where !layers.isEditable(ann) {
                    if let opacity = layers.displayOpacity(of: ann, recalling: false) {
                        drawPersistedAnnotation(ann, in: ctx, theme: store.theme, isDark: store.palette.isDark,
                                                strokeScale: strokeScales[ann.pageIndex] ?? 1, layerOpacity: opacity)
                    }
                }
            }
            for ann in onPage where layers.isEditable(ann) {
                drawPersistedAnnotation(ann, in: ctx, theme: store.theme, isDark: store.palette.isDark,
                                        strokeScale: strokeScales[ann.pageIndex] ?? 1)
            }
        }

        // 3. Active live `.highlighter` drag preview
        if isDraggingGesture && effectiveToolMode == .highlighter {
            drawActiveHighlighterPreview(in: ctx, store: store)
        }
    }

    /// Draws ONLY normal-blended foreground elements (opaque Recall Mask curtains, selected borders,
    /// `.borderOnly` underlines, non-highlighter persisted ink/shapes/textboxes, and non-highlighter previews).
    private func drawForegroundAnnotations(in ctx: CGContext, dirtyRect: NSRect) {
        guard let store,
              let doc = resolvedDocument else { return }

        let palette = store.palette
        let isDark = palette.isDark
        let recallMaskOn = store.recallMaskEnabled
        let revealedSet = session?.revealedRecallExcerptIDs ?? []
        let selectedExID = session?.pendingSelection?.existingExcerptID
        let fillStyle = session?.excerptFillStyle ?? .borderAndFill
        let visibleSet = currentVisiblePageIndexSet()
        let strokeScales = Dictionary(uniqueKeysWithValues: visibleSet.map {
            ($0, projectedPageStrokeScale(pageIndex: $0))
        })
        let skipInlineTextExcerpts = (attachedTextView != nil)

        // 1. Opaque Recall Mask curtains & selected / border-only excerpt strokes
        for ex in store.excerpts where store.readerShowsAnnotations && ex.documentID == doc.id && visibleSet.contains(ex.pageIndex) {
            if skipInlineTextExcerpts && ex.kind == .text { continue }
            let isMasked = recallMaskOn && !revealedSet.contains(ex.id)
            let isSelected = (selectedExID == ex.id)
            guard isMasked || isSelected || fillStyle == .borderOnly else { continue }

            let swatch = AexusTokens.swatch(ex.colorIndex)
            guard let geometry = projectedSelectionGeometry(
                rects: ex.rects, anchor: ex.textGeometryAnchor, pageIndex: ex.pageIndex, kind: ex.kind
            ) else { continue }
            ctx.saveGState()
            if let clip = geometry.clipRect { ctx.clip(to: clip) }
            defer { ctx.restoreGState() }

            for vRect in geometry.rects {
                guard vRect.intersects(dirtyRect.insetBy(dx: -24, dy: -24)) else { continue }
                ctx.saveGState()
                if isMasked {
                    // Opaque Recall Mask Curtain (click to peek!)
                    let maskColor = isDark
                        ? palette.cardElevatedBackground.withOpacity(0.96).cgColor
                        : swatch.cardHeader.withOpacity(0.92).cgColor
                    let path = CGPath(roundedRect: vRect.insetBy(dx: -1.5, dy: -1.0), cornerWidth: 4, cornerHeight: 4, transform: nil)
                    ctx.setFillColor(maskColor)
                    ctx.addPath(path)
                    ctx.fillPath()
                } else if isSelected || fillStyle == .borderOnly {
                    let radius = min(3.0, min(vRect.width, vRect.height) * 0.45)
                    let rounded = CGPath(roundedRect: vRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    if ex.kind == .text && !isSelected {
                        ctx.setStrokeColor(swatch.cardHeader.withOpacity(0.88).cgColor)
                        ctx.setLineWidth(1.35)
                        ctx.move(to: CGPoint(x: vRect.minX, y: vRect.maxY - 0.5))
                        ctx.addLine(to: CGPoint(x: vRect.maxX, y: vRect.maxY - 0.5))
                        ctx.strokePath()
                    } else {
                        ctx.setStrokeColor(swatch.cardHeader.withOpacity(isSelected ? 0.96 : 0.88).cgColor)
                        ctx.setLineWidth(isSelected ? 1.85 : 1.35)
                        if ex.kind == .lassoImage {
                            ctx.setLineDash(phase: 0, lengths: [5, 3])
                        }
                        ctx.addPath(rounded)
                        ctx.strokePath()
                    }
                }
                ctx.restoreGState()
            }
        }

        // 2. Non-highlighter persisted annotations (reference below editable)
        if store.readerShowsAnnotations {
            let layers = store.readerInkLayers(for: doc.id)
            let onPage = store.annotations.lazy.filter {
                $0.documentID == doc.id && $0.kind != .highlighterStroke && visibleSet.contains($0.pageIndex)
                    && !self.pendingErasedAnnotationIDs.contains($0.id) && self.editingTextboxAnnotation?.id != $0.id
            }
            if layers.referenceID != nil && !store.recallMaskEnabled {
                for ann in onPage where !layers.isEditable(ann) {
                    if let opacity = layers.displayOpacity(of: ann, recalling: false) {
                        drawPersistedAnnotation(ann, in: ctx, theme: store.theme, isDark: isDark,
                                                strokeScale: strokeScales[ann.pageIndex] ?? 1, layerOpacity: opacity)
                    }
                }
            }
            for ann in onPage where layers.isEditable(ann) {
                drawPersistedAnnotation(ann, in: ctx, theme: store.theme, isDark: isDark,
                                        strokeScale: strokeScales[ann.pageIndex] ?? 1)
            }
        }

        // 3. Non-highlighter live active gesture preview
        if isDraggingGesture && effectiveToolMode != .highlighter {
            drawActiveGesturePreview(in: ctx, store: store, palette: palette)
        }
    }

    private func drawActiveHighlighterPreview(in ctx: CGContext, store: AexusWorkspaceStore) {
        guard let firstPoint = activeStrokeViewPoints.first else { return }
        let strokeScale = projectedPageStrokeScale(pageIndex: activePageForDrag ?? activeOverlayPageIndex())
        let calibrated = AexusTokens.readerHighlightFill(
            colorIndex: store.activeColorIndex,
            theme: store.theme,
            selected: false
        )

        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let surface = activeTextSurface { ctx.clip(to: visibleTextFrame(for: surface)) }

        let lineWidth = CGFloat(session?.highlighterLineWidth ?? 14) * strokeScale
        if activeStrokeViewPoints.count == 1 {
            let diameter = max(1, lineWidth)
            ctx.setFillColor(calibrated.cgColor)
            ctx.fillEllipse(in: CGRect(
                x: firstPoint.x - diameter * 0.5, y: firstPoint.y - diameter * 0.5,
                width: diameter, height: diameter
            ))
            return
        }
        let path = Self.makeSmoothCatmullRomPath(points: activeStrokeViewPoints)
        ctx.setStrokeColor(calibrated.cgColor)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private func drawPersistedAnnotation(
        _ ann: PageAnnotation, in ctx: CGContext, theme: ThemePreset, isDark: Bool, strokeScale: CGFloat = 1, layerOpacity: Double = 1
    ) {
        if let pdfView = attachedPDFView, pdfView.readerFolds != nil {
            let visible = pdfView.visiblePages
            for page in pdfView.readerPages(at: ann.pageIndex) where visible.isEmpty || visible.contains(page) {
                drawPersistedAnnotation(ann, geometry: foldedAnnotationGeometry(ann, on: page, in: pdfView),
                                        in: ctx, theme: theme, isDark: isDark, strokeScale: strokeScale, layerOpacity: layerOpacity)
            }
        } else if let geometry = projectedAnnotationGeometry(ann) {
            drawPersistedAnnotation(ann, geometry: geometry, in: ctx, theme: theme, isDark: isDark,
                                    strokeScale: strokeScale, layerOpacity: layerOpacity)
        }
    }

    private func drawPersistedAnnotation(_ ann: PageAnnotation, geometry: ProjectedReaderGeometry,
                                         in ctx: CGContext, theme: ThemePreset, isDark: Bool, strokeScale: CGFloat, layerOpacity: Double) {
        let swatch = AexusTokens.swatch(ann.colorIndex)
        let strokeCG = swatch.cardHeader.withOpacity(ann.opacity).cgColor
        let calibratedHighlight = AexusTokens.readerHighlightFill(colorIndex: ann.colorIndex, theme: theme, selected: false)
        let opacityScale = min(1.0, max(0.25, ann.opacity / 0.36))
        let highlightCG = calibratedHighlight.withOpacity(calibratedHighlight.a * opacityScale).cgColor

        ctx.saveGState()
        defer { ctx.restoreGState() }

        if layerOpacity < 1 { ctx.setAlpha(layerOpacity) }
        if let clip = geometry.clipRect { ctx.clip(to: clip) }
        switch ann.kind {
        case .inkPen, .highlighterStroke:
            let viewPts = geometry.points
            guard let firstPoint = viewPts.first else { return }
            if viewPts.count == 1 {
                let diameter = max(1, CGFloat(ann.lineWidth)) * strokeScale
                ctx.setFillColor(ann.kind == .highlighterStroke ? highlightCG : strokeCG)
                ctx.fillEllipse(in: CGRect(
                    x: firstPoint.x - diameter * 0.5, y: firstPoint.y - diameter * 0.5,
                    width: diameter, height: diameter
                ))
                return
            }
            let path = Self.makeSmoothCatmullRomPath(points: viewPts)
            if ann.kind == .highlighterStroke {
                ctx.setStrokeColor(highlightCG)
                ctx.setLineCap(.butt)
            } else {
                ctx.setStrokeColor(strokeCG)
                ctx.setLineCap(.round)
            }
            ctx.setLineJoin(.round)
            ctx.setLineWidth(CGFloat(ann.lineWidth) * strokeScale)
            ctx.addPath(path)
            ctx.strokePath()

        case .rect:
            guard let vRect = geometry.rects.first else { return }
            ctx.setStrokeColor(strokeCG)
            ctx.setLineWidth(CGFloat(ann.lineWidth) * strokeScale)
            ctx.stroke(vRect)

        case .ellipse:
            guard let vRect = geometry.rects.first else { return }
            ctx.setStrokeColor(strokeCG)
            ctx.setLineWidth(CGFloat(ann.lineWidth) * strokeScale)
            ctx.strokeEllipse(in: vRect)

        case .line, .arrow:
            guard geometry.points.count >= 2 else { return }
            let p0 = geometry.points[0], p1 = geometry.points[1]
            ctx.setStrokeColor(strokeCG)
            ctx.setFillColor(strokeCG)
            ctx.setLineWidth(CGFloat(ann.lineWidth) * strokeScale)
            ctx.setLineCap(.round)
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.strokePath()
            if ann.kind == .arrow {
                Self.drawArrowHead(in: ctx, from: p0, to: p1, size: max(9, CGFloat(ann.lineWidth) * 3.4) * strokeScale)
            }

        case .textbox:
            guard let vRect = geometry.rects.first, !vRect.isNull, !vRect.isEmpty else { return }
            let boxPath = CGPath(roundedRect: vRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.setFillColor((isDark ? NSColor(white: 0.16, alpha: 0.90) : NSColor(white: 1.0, alpha: 0.92)).cgColor)
            ctx.addPath(boxPath)
            ctx.fillPath()
            ctx.setStrokeColor(strokeCG)
            ctx.setLineWidth(1.2)
            ctx.addPath(boxPath)
            ctx.strokePath()
            let text = (ann.textContent?.isEmpty == false ? ann.textContent! : "批注文本") as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: max(11, 13 * strokeScale), weight: .regular),
                .foregroundColor: isDark ? NSColor.white : NSColor.labelColor
            ]
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            text.draw(in: vRect.insetBy(dx: 6, dy: 4), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func drawActiveGesturePreview(in ctx: CGContext, store: AexusWorkspaceStore, palette: AexusThemePalette) {
        let swatch = AexusTokens.swatch(store.activeColorIndex)
        guard let startPt = dragStartInView, let curPt = dragCurrentInView else { return }
        let mode = effectiveToolMode
        let strokeScale = projectedPageStrokeScale(pageIndex: activePageForDrag ?? activeOverlayPageIndex())

        ctx.saveGState()
        defer { ctx.restoreGState() }

        if let surface = activeTextSurface { ctx.clip(to: visibleTextFrame(for: surface)) }
        switch mode {
        case .rectExcerpt, .ocrBox:
            let rect = normalizedViewRect(from: startPt, to: curPt)
            let isOCR = mode == .ocrBox
            let accentCG = isOCR ? palette.accent.cgColor : swatch.cardHeader.cgColor
            ctx.setFillColor((isOCR ? palette.accent : swatch.base).withOpacity(0.14).cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(accentCG)
            ctx.setLineWidth(1.6)
            ctx.setLineDash(phase: 0, lengths: [6, 3])
            ctx.stroke(rect)

            // Corner viewfinder ticks
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setLineWidth(2.4)
            let tick: CGFloat = min(10, rect.width * 0.25, rect.height * 0.25)
            if tick >= 3 {
                for (cx, cy, dx, dy) in [
                    (rect.minX, rect.minY, tick, tick),
                    (rect.maxX, rect.minY, -tick, tick),
                    (rect.minX, rect.maxY, tick, -tick),
                    (rect.maxX, rect.maxY, -tick, -tick)
                ] {
                    ctx.move(to: CGPoint(x: cx + dx, y: cy))
                    ctx.addLine(to: CGPoint(x: cx, y: cy))
                    ctx.addLine(to: CGPoint(x: cx, y: cy + dy))
                }
                ctx.strokePath()
            }

        case .lassoExcerpt:
            guard activeStrokeViewPoints.count >= 2 else { return }
            let path = Self.makeSmoothCatmullRomPath(points: activeStrokeViewPoints, closed: true)
            ctx.setFillColor(swatch.base.withOpacity(0.16).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(swatch.cardHeader.cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineDash(phase: 0, lengths: [5, 3])
            ctx.addPath(path)
            ctx.strokePath()

        case .pen, .highlighter:
            guard let firstPoint = activeStrokeViewPoints.first else { return }
            let isHL = mode == .highlighter
            if activeStrokeViewPoints.count == 1 {
                let diameter = max(1, CGFloat(isHL
                    ? (session?.highlighterLineWidth ?? 14)
                    : (session?.strokeLineWidth ?? 2.6))) * strokeScale
                if isHL { ctx.setBlendMode(palette.isDark ? .screen : .multiply) }
                ctx.setFillColor(isHL
                    ? swatch.base.withOpacity(0.38).cgColor
                    : swatch.cardHeader.withOpacity(session?.strokeOpacity ?? 0.92).cgColor)
                ctx.fillEllipse(in: CGRect(
                    x: firstPoint.x - diameter * 0.5, y: firstPoint.y - diameter * 0.5,
                    width: diameter, height: diameter
                ))
                return
            }
            let path = Self.makeSmoothCatmullRomPath(points: activeStrokeViewPoints)
            if isHL {
                ctx.setBlendMode(palette.isDark ? .screen : .multiply)
                ctx.setStrokeColor(swatch.base.withOpacity(0.38).cgColor)
                ctx.setLineCap(.butt)
                ctx.setLineWidth(CGFloat(session?.highlighterLineWidth ?? 14) * strokeScale)
            } else {
                ctx.setStrokeColor(swatch.cardHeader.withOpacity(session?.strokeOpacity ?? 0.92).cgColor)
                ctx.setLineCap(.round)
                ctx.setLineWidth(CGFloat(session?.strokeLineWidth ?? 2.6) * strokeScale)
            }
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()

        case .shapeRect:
            let rect = normalizedViewRect(from: startPt, to: curPt)
            ctx.setStrokeColor(swatch.cardHeader.cgColor)
            ctx.setLineWidth(max(2, CGFloat(session?.strokeLineWidth ?? 2.6)) * strokeScale)
            ctx.stroke(rect)

        case .shapeArrow:
            let width = max(2.0, CGFloat(session?.strokeLineWidth ?? 2.6)) * strokeScale
            ctx.setStrokeColor(swatch.cardHeader.cgColor)
            ctx.setFillColor(swatch.cardHeader.cgColor)
            ctx.setLineWidth(width)
            ctx.move(to: startPt)
            ctx.addLine(to: curPt)
            ctx.strokePath()
            Self.drawArrowHead(in: ctx, from: startPt, to: curPt, size: max(9 * strokeScale, width * 3.4))

        case .eraser:
            let r = CGRect(x: curPt.x - 14, y: curPt.y - 14, width: 28, height: 28)
            ctx.setFillColor(palette.statusDanger.withOpacity(0.12).cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(palette.statusDanger.withOpacity(0.75).cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: r)

        case .textbox:
            let r = CGRect(
                x: min(startPt.x, curPt.x),
                y: min(startPt.y, curPt.y),
                width: max(48, abs(curPt.x - startPt.x)),
                height: max(28, abs(curPt.y - startPt.y))
            )
            ctx.setFillColor(swatch.base.withOpacity(0.14).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(swatch.cardHeader.cgColor)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.setLineWidth(1.4)
            ctx.stroke(r)

        case .selectText, .hand, .extendNote:
            break
        }
    }

    // MARK: - Smooth Catmull-Rom Spline & Arrowhead Geometry

    private static func makeSmoothCatmullRomPath(points: [CGPoint], closed: Bool = false) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            if closed { path.closeSubpath() }
            return path
        }

        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[i]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = (i + 2 < points.count) ? points[i + 2] : p2

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6.0,
                y: p1.y + (p2.y - p0.y) / 6.0
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6.0,
                y: p2.y - (p3.y - p1.y) / 6.0
            )
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        if closed {
            path.closeSubpath()
        }
        return path
    }

    private static func drawArrowHead(in ctx: CGContext, from start: CGPoint, to end: CGPoint, size: CGFloat) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let spread: CGFloat = .pi / 6.2
        let pLeft = CGPoint(
            x: end.x - size * cos(angle - spread),
            y: end.y - size * sin(angle - spread)
        )
        let pRight = CGPoint(
            x: end.x - size * cos(angle + spread),
            y: end.y - size * sin(angle + spread)
        )
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: pLeft)
        ctx.addLine(to: pRight)
        ctx.closePath()
        ctx.fillPath()
    }
}
