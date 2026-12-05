import SwiftUI
import AppKit
import QuartzCore
import MarginCore

/// A real two-page TextKit spread. Only the two visible text views exist; page containers
/// share one attributed storage, including attachments and source selection coordinates.
struct NativeEPUBTextSheet: View {
    let sheet: NativeRichTextSelectableSheet

    var body: some View {
        if sheet.readerDisplayMode == .twoPage {
            NativeEPUBSpreadSheet(configuration: sheet)
        } else if sheet.readerDisplayMode == .singlePage && sheet.bottomReadingInset > 0 {
            // A paged viewport must not advance past lines hidden by the floating rail.
            // Keep the paper full-height while measuring/stepping only its readable area.
            GeometryReader { geometry in
                let width = geometry.size.width
                let side: CGFloat = width >= 640 ? 18 : 10
                let paperWidth = !sheet.isSmartCropped && width > 420
                    ? min(max(360, width - side * 2), max(500, sheet.preferredMaxPaperWidth)) : width
                let paperX = max(0, floor((width - paperWidth) * 0.5))
                let brightness = sheet.readerBrightness.isFinite ? min(1, max(0.25, sheet.readerBrightness)) : 1
                ZStack(alignment: .topLeading) {
                    Color(nsColor: sheet.backdropColor)
                    Color(nsColor: sheet.paperColor)
                        .overlay(Color.black.opacity(1 - brightness))
                        .overlay {
                            if paperX >= 1 {
                                HStack(spacing: 0) {
                                    Color(nsColor: sheet.paperBorderColor).frame(width: MarginTokens.Stroke.hairline)
                                    Spacer(minLength: 0)
                                    Color(nsColor: sheet.paperBorderColor).frame(width: MarginTokens.Stroke.hairline)
                                }
                            }
                        }
                        .frame(width: paperWidth, height: geometry.size.height)
                        .offset(x: paperX)
                    sheet.padding(.bottom, min(sheet.bottomReadingInset, max(0, geometry.size.height - 1)))
                }
            }
        } else {
            sheet
        }
    }
}

@MainActor
final class EPUBSpreadTextLayout {
    let storage: NSTextStorage
    let manager: NSLayoutManager
    let containers: [NSTextContainer]
    let characterRanges: [NSRange]

    init(content: NSAttributedString, pageSize: NSSize) {
        let storage = NSTextStorage(attributedString: content)
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = false
        storage.addLayoutManager(manager)
        var containers: [NSTextContainer] = []
        var ranges: [NSRange] = []
        var previousEnd = -1
        repeat {
            let container = NSTextContainer(size: NSSize(width: max(60, pageSize.width), height: max(80, pageSize.height)))
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)
            let glyphs = manager.glyphRange(for: container)
            let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            containers.append(container)
            ranges.append(characters)
            let end = NSMaxRange(glyphs)
            // A non-advancing layout is an oversized attachment or an empty final container.
            // It must not spin forever on a malformed publication.
            if end >= manager.numberOfGlyphs || end <= previousEnd || characters.length == 0 { break }
            previousEnd = end
        } while true
        self.storage = storage
        self.manager = manager
        self.containers = containers
        self.characterRanges = ranges
    }

    func page(containing characterOffset: Int) -> Int {
        guard characterOffset > 0 else { return 0 }
        return characterRanges.firstIndex(where: { NSMaxRange($0) > characterOffset }) ?? max(0, characterRanges.count - 1)
    }
}

private final class EPUBSpreadScrollView: MarginReaderScrollView {
    var onSpreadStep: ((Int) -> Void)?
    override func pageViewport(_ direction: Int) { onSpreadStep?(direction) }
}

private final class EPUBSpreadCanvas: NSView {
    override var isFlipped: Bool { true }
    var onLayout: (() -> Void)?
    var seamColor: NSColor = NSColor.separatorColor
    var seamX: CGFloat? = nil
    var sheetFrames: [NSRect] = []
    var paperColor: NSColor = .textBackgroundColor
    var paperBorderColor: NSColor = .separatorColor
    var paperBrightness: CGFloat = 1.0
    var isDarkPaper: Bool = false
    var rightPageIsBlankVerso: Bool = false

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Draw crisp paper elevation + subtle hairline on BOTH pages (including a calm
        // styled blank verso sheet when a chapter ends on an odd left page).
        for (idx, frame) in sheetFrames.enumerated() where frame.width > 4 && frame.height > 4 {
            let cornerRadius: CGFloat = 3.0
            let path = CGPath(roundedRect: frame, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

            // Soft paper elevation shadow
            ctx.saveGState()
            let shadowAlpha: CGFloat = isDarkPaper ? 0.34 : 0.10
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1.5),
                blur: isDarkPaper ? 8.0 : 6.0,
                color: NSColor.black.withAlphaComponent(shadowAlpha).cgColor
            )
            ctx.setFillColor(paperColor.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()

            // Brightness dimming parity on blank verso sheet
            if idx == 1 && rightPageIsBlankVerso && paperBrightness < 0.999 {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                ctx.setFillColor(NSColor.black.withAlphaComponent(max(0, min(0.75, 1.0 - paperBrightness))).cgColor)
                ctx.fill(frame)
                ctx.restoreGState()
            }

            // Subtle book-spine inner shadow along the center gutter edge
            if sheetFrames.count == 2 {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                let spineWidth = min(22.0, frame.width * 0.08)
                let spineAlpha: CGFloat = isDarkPaper ? 0.28 : 0.09
                let colors = [
                    NSColor.black.withAlphaComponent(spineAlpha).cgColor,
                    NSColor.black.withAlphaComponent(0.0).cgColor
                ] as CFArray
                if let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: colors,
                    locations: [0.0, 1.0]
                ) {
                    if idx == 0 {
                        // Left page: shadow along right (inner) edge
                        ctx.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: frame.maxX, y: frame.midY),
                            end: CGPoint(x: frame.maxX - spineWidth, y: frame.midY),
                            options: []
                        )
                    } else {
                        // Right page: shadow along left (inner) edge
                        ctx.drawLinearGradient(
                            gradient,
                            start: CGPoint(x: frame.minX, y: frame.midY),
                            end: CGPoint(x: frame.minX + spineWidth, y: frame.midY),
                            options: []
                        )
                    }
                }
                ctx.restoreGState()
            }

            // Crisp hairline border around each paper page
            ctx.saveGState()
            ctx.setStrokeColor(paperBorderColor.withAlphaComponent(isDarkPaper ? 0.65 : 0.72).cgColor)
            ctx.setLineWidth(MarginTokens.Stroke.hairline)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Subtle center spine hairline between the two pages
        if let seamX, seamX > 1, seamX < bounds.width - 1 {
            seamColor.withAlphaComponent(isDarkPaper ? 0.55 : 0.45).setFill()
            NSRect(x: floor(seamX), y: 6, width: MarginTokens.Stroke.hairline, height: max(0, bounds.height - 12)).fill()
        }
    }
}

struct NativeEPUBSpreadSheet: NSViewRepresentable {
    let configuration: NativeRichTextSelectableSheet

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = EPUBSpreadScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.borderType = .noBorder
        let canvas = EPUBSpreadCanvas(frame: .zero)
        canvas.autoresizingMask = [.width, .height]
        scroll.documentView = canvas
        context.coordinator.attach(scroll: scroll, canvas: canvas)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.configuration = configuration
        context.coordinator.scheduleLayout()
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var configuration: NativeRichTextSelectableSheet?
        private weak var scroll: EPUBSpreadScrollView?
        private weak var canvas: EPUBSpreadCanvas?
        private var views: [MarginReaderSelectableTextView] = []
        private var layout: EPUBSpreadTextLayout?
        private var layoutCache: [String: EPUBSpreadTextLayout] = [:]
        private var layoutCacheOrder: [String] = []
        private static let maxCachedLayouts = 8
        private var currentPage = 0
        private var currentIdentity = ""
        private var currentContentKey = ""
        private var currentPageSize = NSSize.zero
        private var pendingTurnDirection = 0
        private var pageFrames: [NSRect] = []
        private var pageInsets = NSSize.zero
        private var lastFractionTrigger: UUID?
        private var lastStepTrigger: UUID?
        private var lastStartTrigger: UUID?
        private var lastEndTrigger: UUID?
        private var lastSubstringTrigger: UUID?
        private var lastClearTrigger: UUID?
        private var observer: NSObjectProtocol?
        private var scheduled = false
        private var updatingSelection = false
        private var hasRestoredInitialPosition = false
        private var lastMetrics: EPUBViewportMetrics?

        fileprivate func attach(scroll: EPUBSpreadScrollView, canvas: EPUBSpreadCanvas) {
            self.scroll = scroll
            self.canvas = canvas
            canvas.wantsLayer = true
            canvas.onLayout = { [weak self] in self?.scheduleLayout() }
            scroll.onSpreadStep = { [weak self] direction in self?.step(direction) }
            scroll.readerTextSurfacesProvider = { [weak self] in self?.visibleTextSurfaces() ?? [] }
            scroll.contentView.postsFrameChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                object: scroll.contentView, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.scheduleLayout() }
                }
        }

        func detach() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            for text in views { text.delegate = nil }
            canvas?.onLayout = nil
            scroll?.onSpreadStep = nil
            scroll?.readerTextSurfacesProvider = nil
            scroll?.markReaderTextSurfacesChanged()
            layoutCache.removeAll()
            layoutCacheOrder.removeAll()
            configuration = nil
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        func scheduleLayout() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.updateLayout()
            }
        }

        private func updateLayout() {
            guard let config = configuration, let scroll, let canvas else { return }
            let viewport = scroll.contentView.bounds.size
            guard viewport.width > 2, viewport.height > 2 else { return }
            let outer: CGFloat = viewport.width > 600 ? 16 : 6
            let gutter: CGFloat = viewport.width > 600 ? 16 : 10
            let verticalMargin: CGFloat = viewport.height > 400 ? 12 : 4
            let sheetHeight = max(80, viewport.height - verticalMargin * 2)
            let pageWidth = max(100, (viewport.width - outer * 2 - gutter) * 0.5)
            let inset = min(config.horizontalInset, max(16, pageWidth * 0.16))
            let vertical = min(config.verticalInset, max(16, sheetHeight * 0.12))
            // NSTextView still fills the entire paper. Only its fixed TextKit page ends
            // above the progress rail/badge, so the remaining source flows to the next page.
            let bottom = max(vertical, config.bottomReadingInset.isFinite ? max(0, config.bottomReadingInset) : 0)
            let size = NSSize(width: max(60, pageWidth - inset * 2), height: max(80, sheetHeight - vertical - bottom))
            let identityChanged = currentIdentity != config.sectionIdentity
            let contentKey = config.contentCacheKey.isEmpty ? "\(config.sectionIdentity)|\(config.attributedContent.length)" : config.contentCacheKey
            let needsReflow = identityChanged || currentContentKey != contentKey || currentPageSize != size
            let anchor = layout?.characterRanges[epubPageAt: currentPage]?.location ?? 0
            if needsReflow {
                let sourceKey = config.readerSourceIdentity.isEmpty ? contentKey : "\(config.sectionIdentity)|\(config.readerSourceIdentity)"
                scroll.updateReaderTextFingerprint(plainText: config.attributedContent.string, identity: sourceKey)
                let length = scroll.readerTextUTF16Length
                let digest = scroll.readerTextSourceDigest
                DispatchQueue.main.async { config.onTextSourceFingerprintChanged?(length, digest) }
                currentIdentity = config.sectionIdentity
                currentContentKey = contentKey
                currentPageSize = size
                let layoutKey = "\(contentKey)|\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
                if let cached = layoutCache[layoutKey] {
                    layout = cached
                } else {
                    let built = EPUBSpreadTextLayout(content: config.attributedContent, pageSize: size)
                    layout = built
                    layoutCache[layoutKey] = built
                    layoutCacheOrder.append(layoutKey)
                    if layoutCacheOrder.count > Self.maxCachedLayouts {
                        let evicted = layoutCacheOrder.removeFirst()
                        if evicted != layoutKey {
                            layoutCache.removeValue(forKey: evicted)
                        }
                    }
                }
                if identityChanged {
                    currentPage = 0
                    lastMetrics = nil
                    if !hasRestoredInitialPosition, let initial = config.initialCharacterOffset {
                        currentPage = spreadStart(for: layout?.page(containing: initial) ?? 0)
                    }
                    hasRestoredInitialPosition = true
                } else {
                    currentPage = spreadStart(for: layout?.page(containing: anchor) ?? 0)
                }
            }
            scroll.readerDocumentID = config.documentID
            scroll.readerDisplayMode = .twoPage
            scroll.backgroundColor = config.backdropColor
            if canvas.frame.size != viewport { canvas.frame = NSRect(origin: .zero, size: viewport) }
            // Always preserve two side-by-side paper sheets (left recto + right verso).
            // When a chapter legitimately ends on an odd left page (or is a 1-page section),
            // the right sheet renders as a calm, styled blank verso paper sheet instead of an empty void.
            pageFrames = (0..<2).map { column in
                NSRect(
                    x: outer + CGFloat(column) * (pageWidth + gutter),
                    y: verticalMargin,
                    width: pageWidth,
                    height: sheetHeight
                )
            }
            let visiblePagesInSpread = min(2, max(0, (layout?.containers.count ?? 0) - spreadStart(for: currentPage)))
            let isDarkPaper: Bool = {
                guard let rgb = config.paperColor.usingColorSpace(.sRGB) else { return false }
                return (0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent) < 0.45
            }()
            canvas.sheetFrames = pageFrames
            canvas.paperColor = config.paperColor
            canvas.paperBorderColor = config.paperBorderColor
            canvas.paperBrightness = CGFloat(config.readerBrightness.isFinite ? min(1, max(0.25, config.readerBrightness)) : 1)
            canvas.isDarkPaper = isDarkPaper
            canvas.rightPageIsBlankVerso = visiblePagesInSpread < 2
            canvas.seamColor = config.paperBorderColor
            canvas.seamX = outer + pageWidth + gutter * 0.5
            canvas.needsDisplay = true
            pageInsets = NSSize(width: inset, height: vertical)
            if let trigger = config.scrollToStartTrigger, trigger != lastStartTrigger {
                lastStartTrigger = trigger
                if currentPage != 0 { pendingTurnDirection = -1 }
                currentPage = 0
            }
            if let trigger = config.scrollToEndTrigger, trigger != lastEndTrigger {
                lastEndTrigger = trigger
                if currentPage != lastSpreadStart { pendingTurnDirection = 1 }
                currentPage = lastSpreadStart
            }
            if let trigger = config.scrollToFractionTrigger, trigger != lastFractionTrigger, let fraction = config.scrollToFraction {
                lastFractionTrigger = trigger
                let value = fraction.isFinite ? min(1, max(0, fraction)) : 0
                let target = spreadStart(for: Int((Double(lastSpreadStart) * value).rounded()))
                if target != currentPage {
                    pendingTurnDirection = target > currentPage ? 1 : -1
                }
                currentPage = target
            }
            if let trigger = config.viewportStepTrigger, trigger != lastStepTrigger, config.viewportStepDirection != 0 {
                lastStepTrigger = trigger
                step(config.viewportStepDirection)
            }
            var revealRange: NSRange?
            if lastSubstringTrigger != config.scrollTrigger {
                lastSubstringTrigger = config.scrollTrigger
                let needle = config.scrollToSubstring.trimmingCharacters(in: .whitespacesAndNewlines)
                if (!needle.isEmpty || config.scrollToCharacterRange != nil), let layout {
                    let text = layout.storage.string as NSString
                    let requested = config.scrollToCharacterRange
                    var range = requested.flatMap { range in
                        range.location >= 0 && range.length > 0 && range.location <= text.length && range.length <= text.length - range.location ? range : nil
                    } ?? (needle.isEmpty ? NSRange(location: NSNotFound, length: 0)
                        : text.range(of: needle, options: .caseInsensitive))
                    if range.location == NSNotFound, needle.count > 36 { range = text.range(of: String(needle.prefix(36)), options: .caseInsensitive) }
                    if range.location != NSNotFound {
                        currentPage = spreadStart(for: layout.page(containing: range.location))
                        revealRange = range
                    }
                }
            }
            let turnDirection = pendingTurnDirection
            pendingTurnDirection = 0
            displaySpread(turnDirection: turnDirection)
            if lastClearTrigger != config.clearSelectionToken {
                lastClearTrigger = config.clearSelectionToken
                updatingSelection = true
                for text in views { text.setSelectedRange(NSRange(location: 0, length: 0)) }
                updatingSelection = false
            }
            if let range = revealRange, let view = view(containing: range.location) {
                view.showFindIndicator(for: range)
                let geometryRect = config.scrollToGeometryAnchor.flatMap { geometry in
                    visibleTextSurfaces().first(where: { $0.textView === view })?.projectedRect(for: geometry, in: canvas)
                }
                if let rect = geometryRect ?? visibleRect(for: range, in: view) {
                    config.onResolvedPulseRectInSheet?(rect, config.scrollTrigger)
                }
            }
            publishMetrics()
        }

        private var lastSpreadStart: Int { max(0, ((layout?.containers.count ?? 1) - 1) / 2 * 2) }
        private func spreadStart(for page: Int) -> Int { min(lastSpreadStart, max(0, page / 2 * 2)) }

        private var shouldAnimatePageTurn: Bool {
            guard NSApp?.activationPolicy() != .prohibited else { return false }
            return !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        private func applySpreadTurnTransition(to canvas: EPUBSpreadCanvas, direction: Int) {
            guard direction != 0, shouldAnimatePageTurn else { return }
            canvas.wantsLayer = true
            guard let layer = canvas.layer else { return }
            let transition = CATransition()
            transition.type = .push
            transition.subtype = direction > 0 ? .fromRight : .fromLeft
            transition.duration = MarginTokens.Motion.pageTurnDuration
            transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            transition.isRemovedOnCompletion = true
            layer.removeAnimation(forKey: "epubSpreadPageTurn")
            layer.add(transition, forKey: "epubSpreadPageTurn")
        }

        private func displaySpread(turnDirection: Int = 0) {
            guard let layout, let config = configuration, let canvas, pageFrames.count == 2 else { return }
            currentPage = spreadStart(for: currentPage)
            let visibleCount = min(2, layout.containers.count - currentPage)
            let hadPriorViews = !views.isEmpty
            let needsViews = views.count != visibleCount || views.enumerated().contains { column, text in
                text.textContainer !== layout.containers[currentPage + column]
            }
            let geometryChanged = needsViews || views.enumerated().contains { column, text in
                text.frame != pageFrames[column]
            }
            if needsViews {
                if hadPriorViews && turnDirection != 0 {
                    applySpreadTurnTransition(to: canvas, direction: turnDirection)
                }
                updatingSelection = true
                for old in views {
                    old.delegate = nil
                    old.textContainer?.textView = nil
                    old.removeFromSuperview()
                }
                views.removeAll(keepingCapacity: true)
                for column in 0..<visibleCount {
                    let container = layout.containers[currentPage + column]
                    // Initializing with an existing container connects to its shared
                    // manager; replaceTextContainer would retain an unrelated manager.
                    let text = MarginReaderSelectableTextView(frame: pageFrames[column], textContainer: container)
                    text.isEditable = false
                    text.isSelectable = true
                    text.isRichText = true
                    text.importsGraphics = true
                    text.drawsBackground = true
                    text.isVerticallyResizable = false
                    text.isHorizontallyResizable = false
                    text.delegate = self
                    canvas.addSubview(text)
                    views.append(text)
                }
                updatingSelection = false
            }
            for (column, text) in views.enumerated() {
                let index = currentPage + column
                let container = layout.containers[index]
                container.widthTracksTextView = false
                container.heightTracksTextView = false
                text.frame = pageFrames[column]
                text.drawsBackground = false
                text.readerDocumentID = config.documentID
                text.readerSourceIdentity = config.readerSourceIdentity
                text.readerPageIndex = config.pageIndex
                text.readerToolMode = config.readerToolMode
                text.readerBrightness = CGFloat(config.readerBrightness)
                text.paperSheetColor = .clear
                text.sheetBackdropColor = .clear
                text.paperBorderColor = .clear
                text.backgroundColor = .clear
                text.baseHorizontalPadding = pageInsets.width
                text.baseVerticalPadding = pageInsets.height
                text.isSmartCropped = true
                text.textContainerInset = pageInsets
                text.onCommitExcerptClearSelection = config.onClearSelectionState
                text.identifier = NSUserInterfaceItemIdentifier("reader.epub.page.\(index)")
                text.setAccessibilityIdentifier("reader.epub.page.\(index)")
                text.setAccessibilityLabel("EPUB 第 \(index + 1) 页")
                text.needsDisplay = true
            }
            canvas.rightPageIsBlankVerso = visibleCount < 2
            canvas.needsDisplay = true
            if geometryChanged { scroll?.markReaderTextSurfacesChanged() }
        }

        private func visibleTextSurfaces() -> [EPUBRichTextSurface] {
            guard let config = configuration, let layout, let scroll,
                  let pageSize = pageFrames.first?.size else { return [] }
            let chapterSize = CGSize(width: pageSize.width, height: pageSize.height * CGFloat(layout.containers.count))
            return views.enumerated().compactMap { column, text in
                let index = currentPage + column
                guard !text.isHidden, let range = layout.characterRanges[epubPageAt: index] else { return nil }
                return EPUBRichTextSurface(textView: text, documentID: config.documentID,
                    sourceIdentity: config.readerSourceIdentity, utf16Length: scroll.readerTextUTF16Length,
                    sourceTextDigest: scroll.readerTextSourceDigest, sectionIndex: config.pageIndex, sourceRange: range, pageOrdinal: index,
                    layoutRevision: scroll.readerTextLayoutRevision, chapterSize: chapterSize,
                    chapterFrame: CGRect(x: 0, y: CGFloat(index) * pageSize.height,
                                         width: pageSize.width, height: pageSize.height))
            }
        }

        private func step(_ direction: Int) {
            guard let config = configuration, layout != nil else { return }
            let next = spreadStart(for: currentPage + (direction < 0 ? -2 : 2))
            guard next != currentPage else { config.onViewportBoundary?(direction < 0 ? -1 : 1); return }
            currentPage = next
            updatingSelection = true
            for text in views { text.setSelectedRange(NSRange(location: 0, length: 0)) }
            updatingSelection = false
            config.onClearSelectionState?()
            displaySpread(turnDirection: direction < 0 ? -1 : 1)
            publishMetrics()
        }

        private func publishMetrics() {
            guard let layout, let config = configuration else { return }
            let start = layout.characterRanges[epubPageAt: currentPage]?.location ?? 0
            let text = layout.storage.string as NSString
            let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(180, text.length - start)))
            let metrics = EPUBViewportMetrics(characterOffset: start,
                characterCount: layout.storage.length, pageIndex: currentPage, pageCount: layout.containers.count,
                fraction: lastSpreadStart > 0 ? Double(currentPage) / Double(lastSpreadStart) : 0,
                viewportHeight: Double(canvas?.bounds.height ?? 0), visibleTextPreview: text.substring(with: range))
            guard metrics != lastMetrics else { return }
            lastMetrics = metrics
            config.onViewportChanged?(metrics)
        }

        private func view(containing character: Int) -> MarginReaderSelectableTextView? {
            guard let layout else { return nil }
            return views.enumerated().first(where: { column, text in
                guard !text.isHidden, let range = layout.characterRanges[epubPageAt: currentPage + column] else { return false }
                return character >= range.location && character < NSMaxRange(range)
            })?.element
        }

        private func visibleRect(for range: NSRange, in text: NSTextView) -> CGRect? {
            guard let manager = text.layoutManager, let container = text.textContainer, let canvas else { return nil }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let visible = NSIntersectionRange(glyphs, manager.glyphRange(for: container))
            guard visible.length > 0 else { return nil }
            var rect = manager.boundingRect(forGlyphRange: visible, in: container)
            rect.origin.x += text.textContainerOrigin.x
            rect.origin.y += text.textContainerOrigin.y
            return canvas.convert(rect, from: text)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let href = (link as? URL)?.relativeString ?? (link as? String) else { return false }
            return configuration?.onOpenLink?(href, charIndex) ?? false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updatingSelection, let text = notification.object as? NSTextView,
                  let config = configuration, let layout,
                  text.layoutManager === layout.manager,
                  views.contains(where: { $0 === text }) else { return }
            // A shared TextKit network notifies through its first text view, even
            // when the global selected range belongs to the right-hand container.
            let range = text.selectedRange()
            let source = layout.storage.string as NSString
            guard range.location != NSNotFound, range.location >= 0, range.length > 0,
                  range.location <= source.length, range.length <= source.length - range.location else {
                config.onSelectionChanged("", .zero)
                return
            }
            let rectangles = views.compactMap { candidate -> CGRect? in
                guard !candidate.isHidden, candidate.layoutManager === layout.manager,
                      let rect = visibleRect(for: range, in: candidate), !rect.isNull, !rect.isEmpty else { return nil }
                return rect
            }
            guard let first = rectangles.first else {
                // A stale/offscreen selection must not produce nonempty text at a fake origin.
                config.onSelectionChanged("", .zero)
                return
            }
            let anchor = rectangles.dropFirst().reduce(first) { $0.union($1) }
            config.onSelectionRangeChanged?(range)
            config.onSelectionChanged(source.substring(with: range), anchor)
        }
    }
}

private extension Array {
    subscript(epubPageAt index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
