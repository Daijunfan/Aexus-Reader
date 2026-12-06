import SwiftUI
import AppKit
import CoreImage
import MarginCore

public extension NSAttributedString.Key {
    static let aexusExcerptID = NSAttributedString.Key("AexusMarginExcerptID")
}

final class MarginReaderBlockquoteStyle: NSObject {
    let fillColor: NSColor
    let accentColor: NSColor

    init(fillColor: NSColor, accentColor: NSColor) {
        self.fillColor = fillColor
        self.accentColor = accentColor
    }
}

// MARK: - Shared Selectable High-DPI AppKit NSTextView Sheet (Used by EPUB & Markdown Readers)

public final class MarginReaderSelectableTextView: NSTextView {
    public var readerDocumentID: String = ""
    public var readerSourceIdentity: String = ""
    public var readerPageIndex: Int = 0
    public var readerToolMode: ReaderToolMode = .selectText
    public var onCommitExcerptClearSelection: (() -> Void)?
    public var onClickedExistingExcerptID: ((String) -> Void)?
    public var onResolveSelectionSectionAndRange: ((NSRange) -> (sectionIndex: Int, localRange: NSRange, sourceVersion: NativeReaderSourceVersion?))?
    public var paperSheetColor: NSColor = MarginTokens.readerPaperBackground(for: .lightWhite).nsColor
    public var sheetBackdropColor: NSColor = MarginTokens.palette(for: .lightWhite).readerBackdrop.nsColor
    public var paperBorderColor: NSColor = MarginTokens.palette(for: .lightWhite).divider.nsColor
    public var baseHorizontalPadding: CGFloat = 52
    public var baseVerticalPadding: CGFloat = 40
    public var preferredMaxPaperWidth: CGFloat = 820
    public var isSmartCropped: Bool = false
    public var readerBrightness: CGFloat = 1 {
        didSet { if oldValue != readerBrightness { needsDisplay = true } }
    }
    private var handPanStartScreenPoint: CGPoint?

    public override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.writablePasteboardTypes
        let excerptType = NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id")
        if !types.contains(excerptType) {
            types.insert(excerptType, at: 0)
        }
        return types
    }

    public override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let excerptType = NSPasteboard.PasteboardType("app.aexus.marginreader.excerpt-id")
        let range = selectedRange()
        if range.length > 0, let storage = textStorage, range.location < storage.length {
            var foundExcerptID: String?
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            storage.enumerateAttribute(.aexusExcerptID, in: clamped, options: []) { value, _, stop in
                if let id = value as? String, !id.isEmpty {
                    foundExcerptID = id
                    stop.pointee = true
                }
            }
            if let foundExcerptID, types.contains(excerptType) {
                pboard.declareTypes([excerptType, .string], owner: nil)
                pboard.setString(foundExcerptID, forType: excerptType)
                pboard.setString((storage.string as NSString).substring(with: clamped), forType: .string)
                return true
            }
        }
        return super.writeSelection(to: pboard, types: types)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncBookPageInsets()
    }

    public func resolvedPaperSheetRect(for boundsWidth: CGFloat, height: CGFloat) -> CGRect {
        guard !isSmartCropped, boundsWidth > 420 else {
            return CGRect(x: 0, y: 0, width: max(1, boundsWidth), height: max(1, height))
        }
        let sideBackdropMinimum: CGFloat = boundsWidth >= 640 ? 18 : 10
        let availableWidth = max(360, boundsWidth - sideBackdropMinimum * 2)
        let sheetWidth = min(availableWidth, max(500, preferredMaxPaperWidth))
        let originX = floor((boundsWidth - sheetWidth) * 0.5)
        return CGRect(x: max(0, originX), y: 0, width: sheetWidth, height: max(1, height))
    }

    public func syncBookPageInsets() {
        let w = bounds.width > 10 ? bounds.width : (enclosingScrollView?.contentView.bounds.width ?? 680)
        let sheetRect = resolvedPaperSheetRect(for: w, height: max(1, bounds.height))
        let targetWidthInset = max(18, sheetRect.minX + baseHorizontalPadding)
        let targetInset = NSSize(width: targetWidthInset, height: baseVerticalPadding)
        if abs(textContainerInset.width - targetInset.width) > 0.5 || abs(textContainerInset.height - targetInset.height) > 0.5 {
            textContainerInset = targetInset
            needsDisplay = true
        }
    }

    public override func drawBackground(in rect: NSRect) {
        sheetBackdropColor.setFill()
        rect.fill()

        let visibleHeight = max(bounds.height, enclosingScrollView?.contentView.bounds.height ?? bounds.height)
        let sheetRect = resolvedPaperSheetRect(for: bounds.width, height: visibleHeight)

        // Subtle physical paper sheet elevation over the reader backdrop (all 5 themes including Dark Mode).
        if sheetRect.minX >= 1.0, let ctx = NSGraphicsContext.current?.cgContext {
            let isDarkPaper = (paperSheetColor.usingColorSpace(.sRGB)?.brightnessComponent ?? 1.0) < 0.5
            let spec = MarginTokens.Elevation.readerPaper(isDark: isDarkPaper)
            let shadowBand = CGRect(
                x: sheetRect.minX,
                y: rect.minY - spec.radius * 2,
                width: sheetRect.width,
                height: rect.height + spec.radius * 4
            )
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.setShadow(
                offset: CGSize(width: spec.x, height: 0),
                blur: spec.radius,
                color: spec.color.cgColor
            )
            ctx.setFillColor(paperSheetColor.cgColor)
            ctx.fill(shadowBand)
            ctx.restoreGState()
        } else {
            let fillRect = sheetRect.intersection(rect)
            if !fillRect.isNull && !fillRect.isEmpty {
                paperSheetColor.setFill()
                fillRect.fill()
            }
        }

        if sheetRect.minX >= 1.0 {
            paperBorderColor.setFill()
            let leftEdge = CGRect(x: sheetRect.minX, y: rect.minY, width: MarginTokens.Stroke.hairline, height: rect.height)
            if leftEdge.intersects(rect) {
                leftEdge.intersection(rect).fill()
            }
            let rightEdge = CGRect(x: sheetRect.maxX - MarginTokens.Stroke.hairline, y: rect.minY, width: MarginTokens.Stroke.hairline, height: rect.height)
            if rightEdge.intersects(rect) {
                rightEdge.intersection(rect).fill()
            }
        }

        drawBlockquoteBoxes(in: rect)
    }

    static let blockquoteStyleKey = NSAttributedString.Key("com.aexus.margin.epub.blockquoteStyle")

    private func drawBlockquoteBoxes(in dirtyRect: NSRect) {
        guard let storage = textStorage,
              let layoutManager = layoutManager,
              let container = textContainer,
              storage.length > 0 else { return }
        let origin = textContainerOrigin
        let containerRect = NSRect(
            x: dirtyRect.minX - origin.x,
            y: dirtyRect.minY - origin.y,
            width: dirtyRect.width,
            height: dirtyRect.height
        )
        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: container)
        guard visibleGlyphRange.length > 0 else { return }
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
        let columnWidth = container.size.width > 10 ? container.size.width : max(120, bounds.width - textContainerInset.width * 2)
        let boxMinX = origin.x + 8
        let boxWidth = max(40, columnWidth - 16)
        let accentWidth: CGFloat = 3
        let verticalPad: CGFloat = 7
        let cornerRadius = MarginTokens.Radius.control

        storage.enumerateAttribute(Self.blockquoteStyleKey, in: visibleCharRange, options: []) { value, range, _ in
            guard let style = value as? MarginReaderBlockquoteStyle, range.length > 0 else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY: CGFloat = -CGFloat.greatestFiniteMagnitude
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
            }
            guard minY < maxY else { return }
            let boxRect = CGRect(
                x: boxMinX,
                y: origin.y + minY - verticalPad,
                width: boxWidth,
                height: (maxY - minY) + verticalPad * 2
            )
            guard boxRect.intersects(dirtyRect) else { return }

            let cardPath = NSBezierPath(roundedRect: boxRect, xRadius: cornerRadius, yRadius: cornerRadius)
            style.fillColor.setFill()
            cardPath.fill()

            let barRect = CGRect(
                x: boxRect.minX,
                y: boxRect.minY,
                width: accentWidth,
                height: boxRect.height
            )
            let barPath = NSBezierPath(roundedRect: barRect, xRadius: accentWidth * 0.5, yRadius: accentWidth * 0.5)
            style.accentColor.setFill()
            barPath.fill()
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let brightness = readerBrightness.isFinite ? min(1, max(0.25, readerBrightness)) : 1
        guard brightness < 1 else { return }
        let paperRect = resolvedPaperSheetRect(for: bounds.width, height: bounds.height)
        let dimmedRect = paperRect.intersection(dirtyRect)
        guard !dimmedRect.isNull, !dimmedRect.isEmpty else { return }
        NSColor.black.withAlphaComponent(1 - brightness).setFill()
        dimmedRect.fill(using: .sourceOver)
    }

    public override func keyDown(with event: NSEvent) {
        if let readerScroll = enclosingScrollView as? MarginReaderScrollView,
           readerScroll.handleViewportPagingKey(event, hasTextSelection: selectedRange().length > 0) {
            return
        }
        super.keyDown(with: event)
    }

    public override func cursorUpdate(with event: NSEvent) {
        if let window, let shieldCursor = MN4CursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.cursorUpdate(with: event)
    }

    public override func mouseMoved(with event: NSEvent) {
        if let window, let shieldCursor = MN4CursorShieldNSView.cursorForWindowPoint(event.locationInWindow, in: window) {
            shieldCursor.set()
            return
        }
        super.mouseMoved(with: event)
    }

    public override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        session.clearCrossPaneTextSelections(exceptDocumentID: readerDocumentID, excludingTextView: self)

        if readerToolMode == .hand {
            window?.makeFirstResponder(self)
            session.pendingSelection = nil
            if selectedRange().length > 0 {
                setSelectedRange(NSRange(location: 0, length: 0))
            }
            onCommitExcerptClearSelection?()
            handPanStartScreenPoint = NSEvent.mouseLocation
            NSCursor.closedHand.set()
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)
        var hitLink = false
        var hitExcerptRange: NSRange? = nil
        var hitExcerptID: String? = nil
        if let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 {
            let containerPt = CGPoint(x: localPt.x - textContainerOrigin.x, y: localPt.y - textContainerOrigin.y)
            var fraction: CGFloat = 0
            let charIdx = lm.characterIndex(for: containerPt, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
            if charIdx < ts.length {
                if ts.attribute(.link, at: charIdx, effectiveRange: nil) != nil {
                    hitLink = true
                } else {
                    var effRange = NSRange(location: 0, length: 0)
                    if let exID = ts.attribute(.aexusExcerptID, at: charIdx, effectiveRange: &effRange) as? String,
                       effRange.length > 0 {
                        let glyphRange = lm.glyphRange(forCharacterRange: effRange, actualCharacterRange: nil)
                        let bounding = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                        if bounding.insetBy(dx: -4, dy: -4).contains(containerPt) {
                            hitExcerptRange = effRange
                            hitExcerptID = exID
                        }
                    }
                }
            }
        }
        if !hitLink {
            session.pendingSelection = nil
        }

        super.mouseDown(with: event)

        if selectedRange().length == 0 {
            if !hitLink, let hitRange = hitExcerptRange, hitRange.location + hitRange.length <= (string as NSString).length {
                setSelectedRange(hitRange)
                if let hitExcerptID { onClickedExistingExcerptID?(hitExcerptID) }
                return
            }
            if !hitLink {
                session.pendingSelection = nil
            }
            onCommitExcerptClearSelection?()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        if readerToolMode == .hand {
            if let prev = handPanStartScreenPoint, let scrollView = enclosingScrollView {
                let cur = NSEvent.mouseLocation
                let dx = cur.x - prev.x
                let dy = cur.y - prev.y
                let clip = scrollView.contentView
                var newOrigin = clip.bounds.origin
                newOrigin.x -= dx
                newOrigin.y += dy
                let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
                newOrigin.y = max(0, min(maxY, newOrigin.y))
                newOrigin.x = max(0, newOrigin.x)
                clip.scroll(to: newOrigin)
                scrollView.reflectScrolledClipView(clip)
                handPanStartScreenPoint = cur
            }
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if readerToolMode == .hand {
            handPanStartScreenPoint = nil
            NSCursor.openHand.set()
            return
        }
        super.mouseUp(with: event)
    }
}

class MarginReaderScrollView: NSScrollView {
    var readerDocumentID: String = ""
    private(set) var readerTextLayoutRevision = UUID()
    private(set) var readerTextUTF16Length = 0
    private(set) var readerTextSourceDigest = ""
    private var readerTextFingerprintIdentity = ""
    var readerTextSurfacesProvider: (() -> [EPUBRichTextSurface])?

    var readerTextSurfaces: [EPUBRichTextSurface] {
        if let readerTextSurfacesProvider { return readerTextSurfacesProvider() }
        guard let text = documentView as? MarginReaderSelectableTextView,
              !text.isHidden, text.bounds.width > 0, text.bounds.height > 0 else { return [] }
        return [EPUBRichTextSurface(textView: text, documentID: text.readerDocumentID,
            sourceIdentity: text.readerSourceIdentity, utf16Length: readerTextUTF16Length,
            sourceTextDigest: readerTextSourceDigest, sectionIndex: text.readerPageIndex, sourceRange: NSRange(location: 0, length: text.textStorage?.length ?? 0),
            pageOrdinal: 0, layoutRevision: readerTextLayoutRevision,
            chapterSize: text.bounds.size, chapterFrame: CGRect(origin: .zero, size: text.bounds.size))]
    }

    func updateReaderTextFingerprint(plainText: @autoclosure () -> String, identity: String) {
        guard readerTextFingerprintIdentity != identity || readerTextSourceDigest.isEmpty else { return }
        let fingerprint = EPUBRichTextSourceFingerprint(plainText: plainText())
        readerTextFingerprintIdentity = identity
        readerTextUTF16Length = fingerprint.utf16Length
        readerTextSourceDigest = fingerprint.digest
    }

    func markReaderTextSurfacesChanged() {
        readerTextLayoutRevision = UUID()
        NotificationCenter.default.post(name: .readerRichTextSurfacesDidChange, object: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { markReaderTextSurfacesChanged() }
    }
    var readerDisplayMode: ReaderDisplayMode = .continuous {
        didSet {
            if oldValue != readerDisplayMode {
                wheelDistance = 0
                didTurnInGesture = false
            }
        }
    }
    var onViewportBoundary: ((Int) -> Void)?
    private var wheelDistance: CGFloat = 0
    private var continuousBoundaryDelta: CGFloat = 0
    private var didTurnInGesture = false
    private var didCrossContinuousBoundaryInGesture = false
    private var lastWheelTimestamp: TimeInterval = 0
    private var lastWheelTurnTimestamp: TimeInterval = 0

    // Rich text persists chapter/source positions, not layout-dependent page counts.
    // A PDF two-page preference falls back to single viewport paging here.
    private var usesViewportPaging: Bool { readerDisplayMode != .continuous }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        let hasSelection = (documentView as? NSTextView)?.selectedRange().length ?? 0
        if handleViewportPagingKey(event, hasTextSelection: hasSelection > 0) { return }
        super.keyDown(with: event)
    }

    func handleViewportPagingKey(_ event: NSEvent, hasTextSelection: Bool) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let isShift = event.modifierFlags.contains(.shift)
        if !usesViewportPaging {
            if let textView = documentView as? NSTextView, let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let viewport = contentView.bounds
            let maxY = max(0, (documentView?.frame.height ?? 0) - viewport.height)
            let curY = viewport.origin.y
            let lineStep: CGFloat = 56
            switch event.keyCode {
            case 116 where !isShift: // Page Up
                if curY <= 1.5 { onViewportBoundary?(-1) } else { pageViewport(-1) }
                return true
            case 121 where !isShift: // Page Down
                if curY >= maxY - 1.5 { onViewportBoundary?(1) } else { pageViewport(1) }
                return true
            case 49 where !hasTextSelection: // Space / Shift-Space
                if isShift {
                    if curY <= 1.5 { onViewportBoundary?(-1) } else { pageViewport(-1) }
                } else {
                    if curY >= maxY - 1.5 { onViewportBoundary?(1) } else { pageViewport(1) }
                }
                return true
            case 126 where !isShift && !hasTextSelection: // Up Arrow
                if curY <= 1.5 {
                    onViewportBoundary?(-1)
                } else {
                    contentView.scroll(to: NSPoint(x: viewport.origin.x, y: max(0, curY - lineStep)))
                    reflectScrolledClipView(contentView)
                }
                return true
            case 125 where !isShift && !hasTextSelection: // Down Arrow
                if curY >= maxY - 1.5 {
                    onViewportBoundary?(1)
                } else {
                    contentView.scroll(to: NSPoint(x: viewport.origin.x, y: min(maxY, curY + lineStep)))
                    reflectScrolledClipView(contentView)
                }
                return true
            default:
                return false
            }
        }
        switch event.keyCode {
        case 116 where !isShift: // Page Up
            pageViewport(-1)
        case 121 where !isShift: // Page Down
            pageViewport(1)
        case 49 where !hasTextSelection: // Space / Shift-Space
            pageViewport(isShift ? -1 : 1)
        case 123 where !isShift && !hasTextSelection:
            pageViewport(-1)
        case 124 where !isShift && !hasTextSelection:
            pageViewport(1)
        default:
            return false
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        if !usesViewportPaging {
            handleContinuousScrollWheel(with: event)
            return
        }
        // One trackpad gesture advances one viewport; momentum must not skip text.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.began) || event.timestamp - lastWheelTimestamp > 0.25 {
            wheelDistance = 0
            didTurnInGesture = false
        }
        lastWheelTimestamp = event.timestamp
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta.isFinite, abs(delta) > 0.01 else { return }
        if !event.hasPreciseScrollingDeltas {
            guard event.timestamp - lastWheelTurnTimestamp >= 0.12 else { return }
            lastWheelTurnTimestamp = event.timestamp
            pageViewport(delta < 0 ? 1 : -1)
            return
        }
        guard !didTurnInGesture else { return }
        if wheelDistance * delta < 0 { wheelDistance = 0 }
        wheelDistance += delta
        guard abs(wheelDistance) >= 24 else { return }
        didTurnInGesture = true
        lastWheelTurnTimestamp = event.timestamp
        pageViewport(wheelDistance < 0 ? 1 : -1)
    }

    private func handleContinuousScrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) ||
            (event.phase.isEmpty && event.momentumPhase.isEmpty &&
             event.timestamp > 0 && event.timestamp - lastWheelTimestamp > 0.30) {
            continuousBoundaryDelta = 0
            didCrossContinuousBoundaryInGesture = false
        }
        if event.timestamp > 0 {
            lastWheelTimestamp = event.timestamp
        }

        let deltaY = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
        guard deltaY.isFinite, abs(deltaY) > 0.001, let onViewportBoundary else {
            super.scrollWheel(with: event)
            return
        }

        let viewportHeight = contentView.bounds.height
        let contentHeight = documentView?.frame.height ?? 0
        let maxY = max(0, contentHeight - viewportHeight)
        let curY = contentView.bounds.origin.y
        let scrollingDown = deltaY < 0
        let atBottomEdge = curY >= maxY - 1.5
        let atTopEdge = curY <= 1.5

        if (scrollingDown && atBottomEdge) || (!scrollingDown && atTopEdge) {
            // Strictly block momentum inertia after crossing a chapter boundary so a flick
            // NEVER rockets through multiple chapters.
            if !event.momentumPhase.isEmpty {
                if didCrossContinuousBoundaryInGesture || (event.timestamp > 0 && event.timestamp - lastWheelTurnTimestamp < 0.35) {
                    return
                }
            }
            if !event.hasPreciseScrollingDeltas {
                if event.timestamp > lastWheelTurnTimestamp && event.timestamp - lastWheelTurnTimestamp < 0.08 {
                    return
                }
                lastWheelTurnTimestamp = event.timestamp
                continuousBoundaryDelta = 0
                didCrossContinuousBoundaryInGesture = true
                onViewportBoundary(scrollingDown ? 1 : -1)
                return
            }
            // Active finger drags (.changed) glide across short front-matter (Cover->Title->TOC->Ch1)
            // with a clean 0.18s throttle instead of stalling until finger lift.
            if didCrossContinuousBoundaryInGesture && !event.phase.isEmpty {
                if event.timestamp > 0 && event.timestamp - lastWheelTurnTimestamp < 0.18 {
                    return
                }
            }
            if continuousBoundaryDelta * deltaY < 0 {
                continuousBoundaryDelta = 0
            }
            continuousBoundaryDelta += deltaY
            let threshold: CGFloat = event.phase.isEmpty ? 6 : (didCrossContinuousBoundaryInGesture ? 28 : 18)
            if abs(continuousBoundaryDelta) >= threshold {
                continuousBoundaryDelta = 0
                didCrossContinuousBoundaryInGesture = true
                lastWheelTurnTimestamp = event.timestamp
                onViewportBoundary(scrollingDown ? 1 : -1)
            }
            return
        }

        continuousBoundaryDelta = 0
        // Preserve the chapter latch until a genuinely new gesture begins.
        if !event.momentumPhase.isEmpty && didCrossContinuousBoundaryInGesture { return }
        super.scrollWheel(with: event)
    }

    func pageViewport(_ direction: Int) {
        guard let textView = documentView as? NSTextView else { return }
        if let textContainer = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: textContainer)
        }
        let viewport = contentView.bounds
        guard viewport.height > 1, viewport.height.isFinite else { return }
        let maximumY = max(0, textView.frame.height - viewport.height)
        let currentY = max(0, min(maximumY, viewport.origin.y))
        // Share the same measured page map with the bottom rail and CLI inspection.
        let pagination = EPUBViewportPagination(contentHeight: textView.frame.height, viewportHeight: viewport.height)
        let targetPage = pagination.pageIndex(at: currentY) + (direction < 0 ? -1 : 1)
        let targetY = pagination.offset(for: targetPage)
        if abs(targetY - currentY) < 0.5 {
            onViewportBoundary?(direction)
            return
        }
        contentView.scroll(to: NSPoint(x: viewport.origin.x, y: targetY))
        reflectScrolledClipView(contentView)
    }

    override func mouseDown(with event: NSEvent) {
        let session = ReaderAnnotationSessionController.shared
        session.clearCrossPaneTextSelections(exceptDocumentID: readerDocumentID)
        session.pendingSelection = nil
        if let tv = documentView as? MarginReaderSelectableTextView {
            if tv.selectedRange().length > 0 {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
            }
            tv.onCommitExcerptClearSelection?()
        }
        super.mouseDown(with: event)
    }
}

struct NativeRichTextSelectableSheet: NSViewRepresentable {
    let attributedContent: NSAttributedString
    var contentCacheKey: String = ""
    let paperColor: NSColor
    let backdropColor: NSColor
    var paperBorderColor: NSColor = MarginTokens.palette(for: .lightWhite).divider.nsColor
    let horizontalInset: CGFloat
    var verticalInset: CGFloat = 40
    // Total bottom clearance for fixed-page content: 61 pt rail + 4 pt badge overhang + 8 pt reading gap.
    // Continuous readers keep their native overlapping chrome; EPUB page wrappers consume this value.
    var bottomReadingInset: CGFloat = 0
    var preferredMaxPaperWidth: CGFloat = 820
    var isSmartCropped: Bool = false
    var documentID: String = ""
    var readerSourceIdentity: String = ""
    var pageIndex: Int = 0
    var readerToolMode: ReaderToolMode = .selectText
    var readerDisplayMode: ReaderDisplayMode = .continuous
    var readerBrightness: Double = 1
    var nativeIdentifier: String = ""
    var sectionIdentity: String = ""
    var clearSelectionToken: UUID = UUID()
    var scrollToSubstring: String = ""
    var scrollToCharacterRange: NSRange? = nil
    var scrollToGeometryAnchor: ReaderTextGeometryAnchor? = nil
    var scrollTrigger: UUID = UUID()
    var scrollToStartTrigger: UUID? = nil
    var scrollToEndTrigger: UUID? = nil
    var initialCharacterOffset: Int? = nil
    var initialScrollFraction: Double? = nil
    var scrollToFraction: Double? = nil
    var scrollToFractionTrigger: UUID? = nil
    var viewportStepDirection: Int = 0
    var viewportStepTrigger: UUID? = nil
    var onViewportChanged: ((EPUBViewportMetrics) -> Void)? = nil
    var onTextSourceFingerprintChanged: ((Int, String) -> Void)? = nil
    var onViewportBoundary: ((Int) -> Void)? = nil
    var onOpenLink: ((String, Int) -> Bool)? = nil
    var onResolveSelectionSectionAndRange: ((NSRange) -> (sectionIndex: Int, localRange: NSRange, sourceVersion: NativeReaderSourceVersion?))? = nil
    var continuousHighlightKey: String = ""
    var continuousExcerpts: [Excerpt] = []
    var continuousSectionSpans: [EPUBContinuousSectionSpan] = []
    var continuousShowAnnotations: Bool = true
    var continuousRecallMask: Bool = false
    var continuousTheme: ThemePreset = .lightWhite
    var continuousSourceVersion: NativeReaderSourceVersion? = nil
    var continuousDatabase: MarginDatabase? = nil
    var onSelectionRangeChanged: ((NSRange) -> Void)? = nil
    let onSelectionChanged: (String, CGRect) -> Void
    var onClickedExistingExcerptID: ((String) -> Void)? = nil
    var onClearSelectionState: (() -> Void)? = nil
    var onResolvedPulseRectInSheet: ((CGRect, UUID) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelectionChanged: onSelectionChanged)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = MarginReaderScrollView()
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.readerDocumentID = documentID
        scrollView.readerDisplayMode = readerDisplayMode
        scrollView.onViewportBoundary = onViewportBoundary
        scrollView.hasVerticalScroller = readerDisplayMode == .continuous
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = backdropColor

        let textView = MarginReaderSelectableTextView()
        if !nativeIdentifier.isEmpty {
            textView.identifier = NSUserInterfaceItemIdentifier(nativeIdentifier)
            textView.setAccessibilityIdentifier(nativeIdentifier)
        }
        textView.readerDocumentID = documentID
        textView.readerSourceIdentity = readerSourceIdentity
        textView.readerPageIndex = pageIndex
        textView.readerToolMode = readerToolMode
        textView.readerBrightness = CGFloat(readerBrightness)
        textView.onCommitExcerptClearSelection = onClearSelectionState
        textView.onClickedExistingExcerptID = onClickedExistingExcerptID
        textView.onResolveSelectionSectionAndRange = onResolveSelectionSectionAndRange
        textView.paperSheetColor = paperColor
        textView.sheetBackdropColor = backdropColor
        textView.paperBorderColor = paperBorderColor
        textView.baseHorizontalPadding = horizontalInset
        textView.baseVerticalPadding = verticalInset
        textView.preferredMaxPaperWidth = preferredMaxPaperWidth
        textView.isSmartCropped = isSmartCropped
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = true
        textView.drawsBackground = true
        textView.backgroundColor = paperColor
        textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 680, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        textView.syncBookPageInsets()
        context.coordinator.textView = textView
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onClearSelectionState = onClearSelectionState
        context.coordinator.viewportObserver.attach(to: scrollView)
        let coord = context.coordinator
        coord.viewportObserver.onMetrics = { [weak coord] metrics in
            guard let coord else { return }
            coord.handleScrollDismissIfNeeded(scrollOffsetY: metrics.scrollOffsetY)
            coord.onViewportChanged?(metrics)
        }
        context.coordinator.onViewportChanged = onViewportChanged
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onSelectionChanged = onSelectionChanged
        context.coordinator.onSelectionRangeChanged = onSelectionRangeChanged
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onClearSelectionState = onClearSelectionState
        context.coordinator.onViewportChanged = onViewportChanged
        let coord = context.coordinator
        let effectiveKey = contentCacheKey.isEmpty ? "\(sectionIdentity)#\(attributedContent.length)" : contentCacheKey
        let sectionDidChange = (context.coordinator.lastSectionIdentity != sectionIdentity)
        let contentDidChange = context.coordinator.lastContentCacheKey != effectiveKey
        let geometryKey = "\(horizontalInset)|\(verticalInset)|\(preferredMaxPaperWidth)|\(isSmartCropped)"
        let geometryDidChange = context.coordinator.lastGeometryKey != geometryKey
        let anchorBeforeUpdate = !sectionDidChange && (contentDidChange || geometryDidChange)
            ? context.coordinator.viewportObserver.captureAnchor() : nil
        if let mScroll = scrollView as? MarginReaderScrollView {
            mScroll.readerDocumentID = documentID
            mScroll.readerDisplayMode = readerDisplayMode
            mScroll.onViewportBoundary = onViewportBoundary
            mScroll.hasVerticalScroller = readerDisplayMode == .continuous
            let targetBottomInset: CGFloat = readerDisplayMode == .continuous ? max(0, bottomReadingInset) : 0
            if abs(mScroll.contentInsets.bottom - targetBottomInset) > 0.5 {
                mScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: targetBottomInset, right: 0)
            }
        }
        scrollView.backgroundColor = backdropColor
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.backgroundColor = paperColor
        if let readerTV = textView as? MarginReaderSelectableTextView {
            readerTV.readerDocumentID = documentID
            readerTV.readerSourceIdentity = readerSourceIdentity
            readerTV.readerPageIndex = pageIndex
            readerTV.readerToolMode = readerToolMode
            readerTV.readerBrightness = CGFloat(readerBrightness)
            readerTV.onCommitExcerptClearSelection = onClearSelectionState
            readerTV.onClickedExistingExcerptID = onClickedExistingExcerptID
            readerTV.onResolveSelectionSectionAndRange = onResolveSelectionSectionAndRange
            readerTV.paperSheetColor = paperColor
            readerTV.sheetBackdropColor = backdropColor
            readerTV.paperBorderColor = paperBorderColor
            readerTV.baseHorizontalPadding = horizontalInset
            readerTV.baseVerticalPadding = verticalInset
            readerTV.preferredMaxPaperWidth = preferredMaxPaperWidth
            readerTV.isSmartCropped = isSmartCropped
            readerTV.syncBookPageInsets()
            readerTV.needsDisplay = true
        } else {
            textView.textContainerInset = NSSize(width: horizontalInset, height: verticalInset)
        }

        if sectionDidChange || contentDidChange {
            let sourceKey = readerSourceIdentity.isEmpty ? effectiveKey : "\(sectionIdentity)|\(readerSourceIdentity)"
            if let readerScroll = scrollView as? MarginReaderScrollView {
                readerScroll.updateReaderTextFingerprint(plainText: attributedContent.string, identity: sourceKey)
                let length = readerScroll.readerTextUTF16Length
                let digest = readerScroll.readerTextSourceDigest
                let callback = onTextSourceFingerprintChanged
                DispatchQueue.main.async { callback?(length, digest) }
            }
        }
        context.coordinator.lastGeometryKey = geometryKey
        context.coordinator.viewportObserver.beginUpdate(reset: sectionDidChange)
        defer {
            context.coordinator.viewportObserver.endUpdate()
            if sectionDidChange || contentDidChange || geometryDidChange {
                (scrollView as? MarginReaderScrollView)?.markReaderTextSurfacesChanged()
            }
        }
        if sectionDidChange {
            context.coordinator.lastSectionIdentity = sectionIdentity
            context.coordinator.lastContentCacheKey = effectiveKey
            context.coordinator.isProgrammaticSelectionSync = true
            textView.textStorage?.setAttributedString(attributedContent)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            context.coordinator.isProgrammaticSelectionSync = false
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            if !context.coordinator.hasAppliedInitialPosition, let initialCharacterOffset {
                context.coordinator.viewportObserver.restoreWhenReady(
                    characterOffset: initialCharacterOffset, fraction: initialScrollFraction ?? 0
                )
            } else {
                // Reassert chapter start after TextKit has sized the document view.
                // Insertion-point scrolling during initial sizing can consume top padding.
                context.coordinator.viewportObserver.seekWhenReady(fraction: 0)
            }
            context.coordinator.hasAppliedInitialPosition = true
        } else if contentDidChange {
            context.coordinator.lastContentCacheKey = effectiveKey
            let savedSelection = textView.selectedRange()
            context.coordinator.isProgrammaticSelectionSync = true
            textView.textStorage?.setAttributedString(attributedContent)
            if savedSelection.location + savedSelection.length <= attributedContent.length {
                textView.setSelectedRange(savedSelection)
            }
            context.coordinator.isProgrammaticSelectionSync = false
        }

        if let anchor = anchorBeforeUpdate {
            context.coordinator.viewportObserver.restoreWhenReady(
                characterOffset: anchor.characterOffset, fraction: anchor.fraction, lineOffset: anchor.lineOffset
            )
        }

        if let startTrigger = scrollToStartTrigger,
           context.coordinator.lastScrollToStartTrigger != startTrigger {
            context.coordinator.lastScrollToStartTrigger = startTrigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: 0)
        }

        if let endTrigger = scrollToEndTrigger,
           context.coordinator.lastScrollToEndTrigger != endTrigger {
            context.coordinator.lastScrollToEndTrigger = endTrigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: 1)
        }

        if let trigger = scrollToFractionTrigger, let fraction = scrollToFraction,
           context.coordinator.lastScrollToFractionTrigger != trigger {
            context.coordinator.lastScrollToFractionTrigger = trigger
            context.coordinator.viewportObserver.seekWhenReady(fraction: fraction)
        }

        if let trigger = viewportStepTrigger, viewportStepDirection != 0,
           context.coordinator.lastViewportStepTrigger != trigger {
            context.coordinator.lastViewportStepTrigger = trigger
            let direction = viewportStepDirection
            DispatchQueue.main.async { [weak scrollView] in
                (scrollView as? MarginReaderScrollView)?.pageViewport(direction)
            }
        }

        if context.coordinator.lastClearSelectionToken != clearSelectionToken {
            context.coordinator.lastClearSelectionToken = clearSelectionToken
            if textView.selectedRange().length > 0 {
                context.coordinator.isProgrammaticSelectionSync = true
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                context.coordinator.isProgrammaticSelectionSync = false
            }
        }

        if !continuousHighlightKey.isEmpty,
           sectionDidChange || contentDidChange || context.coordinator.lastContinuousHighlightKey != continuousHighlightKey {
            context.coordinator.lastContinuousHighlightKey = continuousHighlightKey
            if sectionDidChange || contentDidChange { coord.continuousHighlightRanges.removeAll() }
            applyContinuousHighlightsInPlace(on: textView, coordinator: coord)
        }

        if context.coordinator.lastScrollTrigger != scrollTrigger {
            let needle = scrollToSubstring.trimmingCharacters(in: .whitespacesAndNewlines)
            if !needle.isEmpty || scrollToCharacterRange != nil {
                // First-mount scroll race guard: if bounds aren't laid out yet, retry on next runloop tick
                // instead of consuming `lastScrollTrigger` and silently dropping the jump!
                if textView.bounds.width <= 10 || scrollView.contentView.bounds.height <= 10 {
                    let targetRange = scrollToCharacterRange
                    let targetNeedle = needle
                    let triggerID = scrollTrigger
                    let geometryAnchor = scrollToGeometryAnchor
                    let pulseCallback = onResolvedPulseRectInSheet
                    let spans = continuousSectionSpans
                    DispatchQueue.main.async { [weak scrollView, weak textView, weak coordinator = context.coordinator] in
                        guard let scrollView, let textView, let coordinator,
                              coordinator.lastScrollTrigger != triggerID else { return }
                        coordinator.lastScrollTrigger = triggerID
                        Self.executeTextViewScroll(
                            scrollView: scrollView,
                            textView: textView,
                            coordinator: coordinator,
                            scrollToCharacterRange: targetRange,
                            needle: targetNeedle,
                            scrollToGeometryAnchor: geometryAnchor,
                            scrollTrigger: triggerID,
                            continuousSectionSpans: spans,
                            onResolvedPulseRectInSheet: pulseCallback
                        )
                    }
                } else {
                    context.coordinator.lastScrollTrigger = scrollTrigger
                    Self.executeTextViewScroll(
                        scrollView: scrollView,
                        textView: textView,
                        coordinator: context.coordinator,
                        scrollToCharacterRange: scrollToCharacterRange,
                        needle: needle,
                        scrollToGeometryAnchor: scrollToGeometryAnchor,
                        scrollTrigger: scrollTrigger,
                        continuousSectionSpans: continuousSectionSpans,
                        onResolvedPulseRectInSheet: onResolvedPulseRectInSheet
                    )
                }
            } else {
                context.coordinator.lastScrollTrigger = scrollTrigger
            }
        }
    }

    private func applyContinuousHighlightsInPlace(on textView: NSTextView, coordinator: Coordinator) {
        let shouldApply = continuousShowAnnotations && !continuousExcerpts.isEmpty
        guard shouldApply || !coordinator.continuousHighlightRanges.isEmpty,
              let storage = textView.textStorage, storage.length > 0 else { return }
        let textInk = MarginTokens.readerPaperInk(for: continuousTheme).nsColor

        storage.beginEditing()
        defer {
            storage.endEditing()
            textView.needsDisplay = true
        }
        // Clear previous excerpt highlights & recall masks surgically in-place without touching fonts/images/tables.
        for range in coordinator.continuousHighlightRanges {
            guard range.location <= storage.length, range.length <= storage.length - range.location else { continue }
            storage.removeAttribute(.aexusExcerptID, range: range)
            storage.removeAttribute(.backgroundColor, range: range)
            storage.addAttribute(.foregroundColor, value: textInk, range: range)
        }

        coordinator.continuousHighlightRanges.removeAll(keepingCapacity: shouldApply)
        guard shouldApply else { return }
        let nsStr = storage.mutableString

        for ex in continuousExcerpts where !ex.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard continuousSectionSpans.indices.contains(ex.pageIndex) else { continue }
            let secRange = continuousSectionSpans[ex.pageIndex].globalUTF16Range
            var targetRange = NSRange(location: NSNotFound, length: 0)
            if let db = continuousDatabase,
               let anchor = EPUBExcerptTextAnchor.load(excerptID: ex.id, database: db),
               anchor.matches(sectionIndex: ex.pageIndex, version: continuousSourceVersion) {
                let loc = secRange.location + anchor.range.location
                if loc >= secRange.location && loc + anchor.range.length <= NSMaxRange(secRange) {
                    targetRange = NSRange(location: loc, length: anchor.range.length)
                }
            }
            if targetRange.location == NSNotFound {
                let needle = ex.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let found = nsStr.range(of: needle, options: [], range: secRange)
                if found.location != NSNotFound {
                    targetRange = found
                } else if needle.count > 24 {
                    targetRange = nsStr.range(of: String(needle.prefix(24)), options: [], range: secRange)
                }
            }
            guard targetRange.location != NSNotFound, targetRange.length > 0,
                  NSMaxRange(targetRange) <= storage.length else { continue }

            let swatch = MarginTokens.swatch(ex.colorIndex)
            if continuousRecallMask {
                let maskColor = swatch.cardHeader.withOpacity(0.92).nsColor
                storage.addAttribute(.backgroundColor, value: maskColor, range: targetRange)
                storage.addAttribute(.foregroundColor, value: maskColor, range: targetRange)
            } else {
                let fill = MarginTokens.readerHighlightFill(
                    colorIndex: ex.colorIndex,
                    theme: continuousTheme,
                    selected: false
                ).nsColor
                storage.addAttribute(.backgroundColor, value: fill, range: targetRange)
            }
            storage.addAttribute(.aexusExcerptID, value: ex.id, range: targetRange)
            coordinator.continuousHighlightRanges.append(targetRange)
        }
    }

    private static func executeTextViewScroll(
        scrollView: NSScrollView,
        textView: NSTextView,
        coordinator: Coordinator,
        scrollToCharacterRange: NSRange?,
        needle: String,
        scrollToGeometryAnchor: ReaderTextGeometryAnchor?,
        scrollTrigger: UUID,
        continuousSectionSpans: [EPUBContinuousSectionSpan] = [],
        onResolvedPulseRectInSheet: ((CGRect, UUID) -> Void)?
    ) {
        let ns = textView.string as NSString
        var range: NSRange
        if let sourceRange = scrollToCharacterRange, sourceRange.location >= 0,
           sourceRange.location <= ns.length, sourceRange.length <= ns.length - sourceRange.location {
            range = sourceRange
        } else {
            range = needle.isEmpty ? NSRange(location: NSNotFound, length: 0)
                : ns.range(of: needle, options: .caseInsensitive)
        }
        if range.location == NSNotFound && needle.count > 36 {
            range = ns.range(of: String(needle.prefix(36)), options: .caseInsensitive)
        }
        guard range.location != NSNotFound else { return }
        coordinator.viewportObserver.cancelPendingRestoration()
        guard let layoutManager = textView.layoutManager, let textContainer = textView.textContainer else {
            if range.length > 0 { textView.scrollRangeToVisible(range) }
            return
        }
        layoutManager.ensureLayout(for: textContainer)
        let origin = textView.textContainerOrigin
        let maxY = max(0, textView.frame.height - scrollView.contentView.bounds.height)

        if range.length == 0 {
            let targetY: CGFloat
            if range.location == 0 {
                // Chapter 0 / Cover always lands cleanly at exact top (`scrollY = 0`).
                targetY = 0
            } else {
                let targetLoc = min(max(0, range.location), max(0, ns.length - 1))
                let glyphIdx = layoutManager.glyphIndexForCharacter(at: targetLoc)
                var lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                lineRect.origin.y += origin.y
                // Land strictly inside the target section (never 12pt above on the previous chapter's separator).
                targetY = min(max(0, ceil(lineRect.minY) + 1), maxY)
            }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            glyphRect.origin.x += origin.x
            glyphRect.origin.y += origin.y

            // Keep viewport.minY inside the target chapter so TOC highlight, footer badge, and pulse label
            // never report off-by-one (chapterIndex - 1) from pulling the previous chapter's separator into view.
            var sectionFloorY: CGFloat = 0
            if let span = continuousSectionSpans.last(where: { $0.globalUTF16Range.location <= range.location }),
               span.sectionIndex > 0 {
                let secLoc = min(max(0, span.globalUTF16Range.location), max(0, ns.length - 1))
                let secGlyph = layoutManager.glyphIndexForCharacter(at: secLoc)
                let secRect = layoutManager.lineFragmentRect(forGlyphAt: secGlyph, effectiveRange: nil)
                sectionFloorY = ceil(secRect.minY + origin.y) + 1
            }
            let preferredY = glyphRect.minY - max(24, scrollView.contentView.bounds.height * 0.22)
            let targetY = min(max(sectionFloorY, preferredY), maxY)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)

            let geometryRect = scrollToGeometryAnchor.flatMap { geometry in
                guard let surface = (scrollView as? MarginReaderScrollView)?.readerTextSurfaces.first else { return nil as CGRect? }
                return surface.projectedRect(for: geometry, in: scrollView)
            }
            let rectInScrollView = geometryRect ?? scrollView.convert(glyphRect, from: textView)
            DispatchQueue.main.async {
                onResolvedPulseRectInSheet?(rectInScrollView, scrollTrigger)
            }
            textView.showFindIndicator(for: range)
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.viewportObserver.detach()
        (nsView.documentView as? NSTextView)?.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var textView: NSTextView?
        let viewportObserver = EPUBNativeViewportObserver()
        var lastSectionIdentity: String = ""
        var lastGeometryKey: String = ""
        var hasAppliedInitialPosition = false
        var lastScrollToFractionTrigger: UUID?
        var lastViewportStepTrigger: UUID?
        var lastContentCacheKey: String = ""
        var lastContinuousHighlightKey: String = ""
        var continuousHighlightRanges: [NSRange] = []
        var lastClearSelectionToken: UUID?
        var lastScrollTrigger: UUID?
        var lastScrollToStartTrigger: UUID?
        var lastScrollToEndTrigger: UUID?
        var isProgrammaticSelectionSync: Bool = false
        var onSelectionChanged: (String, CGRect) -> Void
        var onSelectionRangeChanged: ((NSRange) -> Void)?
        var onOpenLink: ((String, Int) -> Bool)?
        var onClearSelectionState: (() -> Void)?
        var onViewportChanged: ((EPUBViewportMetrics) -> Void)?
        private var lastObservedScrollY: Double?

        func handleScrollDismissIfNeeded(scrollOffsetY: Double) {
            if let prev = lastObservedScrollY, abs(scrollOffsetY - prev) > 6 {
                onClearSelectionState?()
            }
            lastObservedScrollY = scrollOffsetY
        }

        init(onSelectionChanged: @escaping (String, CGRect) -> Void) {
            self.onSelectionChanged = onSelectionChanged
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let href = (link as? URL)?.relativeString ?? (link as? String) else { return false }
            return onOpenLink?(href, charIndex) ?? false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView else { return }
            let range = tv.selectedRange()
            guard range.length > 0,
                  range.location + range.length <= (tv.string as NSString).length else {
                if !isProgrammaticSelectionSync,
                   let readerTV = tv as? MarginReaderSelectableTextView,
                   let pending = ReaderAnnotationSessionController.shared.pendingSelection,
                   pending.documentID == readerTV.readerDocumentID,
                   pending.sourceKind == .textSelection {
                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                }
                onSelectionChanged("", .zero)
                return
            }
            if !isProgrammaticSelectionSync, let readerTV = tv as? MarginReaderSelectableTextView {
                if ReaderAnnotationSessionController.shared.pendingSelection != nil {
                    ReaderAnnotationSessionController.shared.pendingSelection = nil
                }
                ReaderAnnotationShortcutHotkeysView.clearAllWindowPDFSelections()
                ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: readerTV)
            }
            onSelectionRangeChanged?(range)
            let snippet = (tv.string as NSString).substring(with: range)
            var anchorRectInScroll: CGRect = .zero
            if let lm = tv.layoutManager,
               let tc = tv.textContainer,
               let scrollView = tv.enclosingScrollView {
                lm.ensureLayout(for: tc)
                let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var glyphRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                glyphRect.origin.x += tv.textContainerOrigin.x
                glyphRect.origin.y += tv.textContainerOrigin.y
                // Convert flipped textView rect into top-leading SwiftUI scrollView viewport coordinates
                let visible = scrollView.documentVisibleRect
                anchorRectInScroll = CGRect(
                    x: glyphRect.minX - visible.minX,
                    y: glyphRect.minY - visible.minY,
                    width: max(12, glyphRect.width),
                    height: max(16, glyphRect.height)
                )
            }
            onSelectionChanged(snippet, anchorRectInScroll)
        }
    }
}

// MARK: - 1:1 MarginNote 4 #24262B Dark Charcoal Floating Text Excerpt & Action Capsule (`R-01`)

struct FloatingHUDPointerTriangle: Shape {
    let pointingUp: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if pointingUp {
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}

struct FloatingTextExcerptBar: View {
    @ObservedObject var store: MarginWorkspaceStore
    var documentID: String = ""
    var pageIndex: Int = 0
    let selectedText: String
    var explicitExistingExcerptID: String? = nil
    var anchorRect: CGRect = .zero
    var containerSize: CGSize = .zero
    let onCreateExcerpt: (Int, Bool) -> Void
    var onExplicitAddToMindMap: ((Int) -> Void)? = nil
    let onDismiss: () -> Void
    var onCreateExcerptWithComment: ((Int, String) -> Void)? = nil
    var onSaveComment: ((Int, String) -> Bool)? = nil

    @State private var showAll16Colors: Bool = false
    @State private var showCommentComposer: Bool = false
    @State private var showOCRPreview: Bool = false
    @State private var isTranslationPresented: Bool = false
    @State private var draftComment: String = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editableOCRText: String = ""
    @State private var measuredBarSize: CGSize = .zero
    @State private var hoveredActionKey: String?

    private static let qbCornerRadius: CGFloat = MarginTokens.Radius.modal // Exact 12pt QBPopupMenu radius
    private static let qbTwoTierHeight: CGFloat = 66.5
    private var quickSwatchIndices: [Int] { [0, 1, 2, 3, 15, 8, 4, 6] }
    private var compactSlotWidth: CGFloat { 32 }
    private var narrowSlotWidth: CGFloat { 26 }
    private var hudPointerHeight: CGFloat { 6.5 }
    private var hudShadowPad: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? 4 : 0
    }
    private var hudHostInset: CGFloat {
        NSApplication.shared.activationPolicy() == .prohibited ? (MarginTokens.Spacing.xxs + 4) : 0
    }

    private var compactRowWidth: CGFloat {
        compactSlotWidth * 9
            + (MarginTokens.Stroke.hairline + 6)
            + MarginTokens.Spacing.sm * 2
    }

    private var focusedTargetNode: MindMapNode? {
        guard !store.isDocumentReaderVisible else { return nil }
        if let fid = store.focusedNodeID, let node = store.nodes.first(where: { $0.id == fid }) {
            return node
        }
        return store.nodes.max(by: { $0.updatedAt < $1.updatedAt }) ?? store.nodes.last
    }

    private var matchingExistingExcerpt: Excerpt? {
        if let explicitID = explicitExistingExcerptID,
           let matched = store.excerpts.first(where: { $0.id == explicitID }) {
            return matched
        }
        guard !documentID.isEmpty, let owner = store.readerAnnotationStudySetID else { return nil }
        let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let candidates = store.excerpts.filter {
            $0.studySetID == owner && $0.documentID == documentID && $0.pageIndex == pageIndex
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let exact = candidates.filter { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == clean }
        if exact.count == 1 { return exact.first }
        guard exact.isEmpty else { return nil }
        let containing = candidates.filter {
            let text = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.contains(clean) || clean.contains(text)
        }
        return containing.count == 1 ? containing.first : nil
    }

    private struct Placement {
        let center: CGPoint
        let isAboveAnchor: Bool
        let arrowOffsetX: CGFloat
    }

    var body: some View {
        let palette = store.palette
        let hudBg = palette.darkFloatingHUD.color
        let hudHoverBg = palette.darkFloatingHUDHover.color
        let hudText = palette.darkFloatingHUDText.color
        let hudMuted = palette.darkFloatingHUDSecondaryText.color
        let hudDiv = palette.darkFloatingHUDDivider.color
        let selectedColorIndex = matchingExistingExcerpt?.colorIndex ?? store.activeColorIndex

        GeometryReader { geometry in
            let viewport = containerSize.width > 0 && containerSize.height > 0 ? containerSize : geometry.size
            let outerWidth = min(max(1, viewport.width - MarginTokens.Spacing.md * 2), compactRowWidth + hudHostInset * 2)
            let barWidth = max(1, min(compactRowWidth, outerWidth - hudHostInset * 2))
            let paletteWidth = MarginTokens.Spacing.xl * 8 + MarginTokens.Spacing.xs * 7 + MarginTokens.Spacing.lg * 2
            let hasValidAnchor = anchorRect.width > 0 && anchorRect.height > 0 && viewport.width > 80 && viewport.height > 80
            let placement = hasValidAnchor
                ? computeClampedPlacement(anchor: anchorRect, viewport: viewport, barSize: measuredBarSize)
                : Placement(center: .zero, isAboveAnchor: true, arrowOffsetX: 0)

            let capsuleBody = VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    barActionItems(
                        slotWidth: compactSlotWidth,
                        hudText: hudText,
                        hudHoverBg: hudHoverBg,
                        hudDiv: hudDiv,
                        selectedColorIndex: selectedColorIndex
                    )
                    barActionItems(
                        slotWidth: narrowSlotWidth,
                        hudText: hudText,
                        hudHoverBg: hudHoverBg,
                        hudDiv: hudDiv,
                        selectedColorIndex: selectedColorIndex
                    )
                    ScrollView(.horizontal, showsIndicators: false) {
                        barActionItems(
                            slotWidth: narrowSlotWidth,
                            hudText: hudText,
                            hudHoverBg: hudHoverBg,
                            hudDiv: hudDiv,
                            selectedColorIndex: selectedColorIndex
                        )
                    }
                    .frame(width: barWidth, height: Self.qbTwoTierHeight)
                }
                .frame(width: barWidth, height: Self.qbTwoTierHeight)

                if showAll16Colors {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(spacing: MarginTokens.Spacing.xs) {
                            ForEach(0..<2, id: \.self) { row in
                                HStack(spacing: MarginTokens.Spacing.xs) {
                                    ForEach(0..<8, id: \.self) { col in
                                        let cIdx = row * 8 + col
                                        let sw = MarginTokens.swatch(cIdx)
                                        Button {
                                            applyColorOrCreateExcerpt(colorIdx: cIdx)
                                        } label: {
                                            MarginMN4SwatchDot(
                                                colorIndex: cIdx,
                                                size: MarginTokens.Spacing.xl,
                                                isSelected: selectedColorIndex == cIdx,
                                                onDarkSurface: true
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .mn4ReaderPointingHand()
                                        .help(sw.name)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .padding(.vertical, MarginTokens.Spacing.sm)
                    }
                    .frame(
                        width: min(barWidth, paletteWidth),
                        height: MarginTokens.Spacing.xl * 2 + MarginTokens.Spacing.xs + MarginTokens.Spacing.sm * 2
                    )
                }

                if showOCRPreview {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MN4ReaderVectorIcon(.visionOCR, size: 15, lineWidth: 1.50)
                            .foregroundStyle(hudText)
                        TextField(
                            "",
                            text: $editableOCRText,
                            prompt: Text("离线文本提取预览…").foregroundStyle(hudMuted)
                        )
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(hudText)
                            .onSubmit { commitEditedOCRPreview() }
                        Button("摘录") { commitEditedOCRPreview() }
                            .buttonStyle(.plain)
                            .mn4ReaderPointingHand(enabled: !editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                            .foregroundStyle(palette.accent.color)
                            .disabled(editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .frame(height: MarginTokens.docTabBarHeight)
                }

                if showCommentComposer {
                    Rectangle().fill(hudDiv).frame(height: MarginTokens.Stroke.hairline)
                    HStack(spacing: MarginTokens.Spacing.sm) {
                        MarginMN4Icon(.excerptCommentBubble, size: 14.5, lineWidth: 1.50)
                            .foregroundStyle(hudMuted)
                        TextField(
                            "",
                            text: $draftComment,
                            prompt: Text("输入评论或 $LaTeX$ 批注…").foregroundStyle(hudMuted)
                        )
                            .textFieldStyle(.plain)
                            .font(MarginTokens.Typography.subbarTitle)
                            .foregroundStyle(hudText)
                            .onSubmit { commitCommentAction() }
                        Button("添加") { commitCommentAction() }
                            .buttonStyle(.plain)
                            .mn4ReaderPointingHand(enabled: !draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .font(MarginTokens.Typography.toolbarItem(selected: true))
                            .foregroundStyle(palette.accent.color)
                            .disabled(draftComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, MarginTokens.Spacing.lg)
                    .frame(height: MarginTokens.docTabBarHeight)
                }
            }
            .frame(width: barWidth)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                        .fill(hudBg.opacity(0.92))
                }
                .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Self.qbCornerRadius, style: .continuous)
                    .strokeBorder(hudDiv, lineWidth: MarginTokens.Stroke.hairline)
            )
            .mn4ReaderArrowCursor()

            let barHost = MN4HeadlessCompactHUDHost(palette: palette) {
                VStack(alignment: .center, spacing: 0) {
                    if !placement.isAboveAnchor {
                        pointerTriangle(pointingUp: true, offsetX: placement.arrowOffsetX, fill: hudBg)
                            .zIndex(1)
                    }

                    capsuleBody

                    if placement.isAboveAnchor {
                        pointerTriangle(pointingUp: false, offsetX: placement.arrowOffsetX, fill: hudBg)
                            .zIndex(1)
                    }
                }
                .mn4ReaderArrowCursor()
                .padding(hudShadowPad)
                .preferredColorScheme(.dark)
            }
            .background(ReaderLivePaletteGeometryMarker().allowsHitTesting(false))
            .background(
                GeometryReader { cardGeometry in
                    Color.clear
                        .onAppear { measuredBarSize = cardGeometry.size }
                        .onChange(of: cardGeometry.size) { _, size in measuredBarSize = size }
                }
            )

            if hasValidAnchor {
                barHost
                    .position(x: placement.center.x, y: placement.center.y)
                    .transition(.opacity)
            } else {
                VStack {
                    Spacer(minLength: 0)
                    barHost
                        .padding(.horizontal, MarginTokens.Spacing.md)
                        .padding(.bottom, MarginTokens.docTabBarHeight + MarginTokens.Spacing.xxl)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            editableOCRText = selectedText
            MarginLiveTelemetryBridge.shared.updateSelection(
                text: selectedText,
                documentID: documentID,
                pageIndex: pageIndex,
                rect: CodableRect(anchorRect, isNormalized: false)
            )
        }
        .onChange(of: selectedText) { _, newValue in
            editableOCRText = newValue
            isTranslationPresented = false
            MarginLiveTelemetryBridge.shared.updateSelection(
                text: newValue,
                documentID: documentID,
                pageIndex: pageIndex,
                rect: CodableRect(anchorRect, isNormalized: false)
            )
        }
        .onDisappear {
            MarginLiveTelemetryBridge.shared.clearSelection(forDocumentID: documentID)
        }
    }

    private func pointerTriangle(pointingUp: Bool, offsetX: CGFloat, fill: Color) -> some View {
        FloatingHUDPointerTriangle(pointingUp: pointingUp)
            .fill(fill)
            .frame(width: 13, height: hudPointerHeight)
            .offset(x: offsetX, y: pointingUp ? 0.5 : -0.5)
    }

    private func computeClampedPlacement(anchor: CGRect, viewport: CGSize, barSize: CGSize) -> Placement {
        let edge = MarginTokens.Spacing.md
        let availableWidth = max(1, viewport.width - edge * 2)
        let measuredWidth = min(availableWidth, compactRowWidth + hudHostInset * 2)
        let halfW = min(availableWidth, measuredWidth) * 0.5
        let naturalH = barSize.height > 0
            ? barSize.height
            : (Self.qbTwoTierHeight + hudPointerHeight + hudHostInset * 2)
        let halfH = naturalH * 0.5
        let minX = halfW + edge
        let maxX = max(minX, viewport.width - halfW - edge)
        let clampedX = min(max(minX, anchor.midX), maxX)
        let minY = halfH + MarginTokens.Spacing.sm
        let maxY = max(minY, viewport.height - halfH - MarginTokens.Spacing.sm)
        let aboveY = anchor.minY - halfH - MarginTokens.Spacing.xs
        let belowY = anchor.maxY + halfH + MarginTokens.Spacing.xs
        let isAbove: Bool
        let proposedY: CGFloat
        if aboveY >= minY {
            isAbove = true
            proposedY = aboveY
        } else if belowY <= maxY {
            isAbove = false
            proposedY = belowY
        } else {
            isAbove = anchor.midY >= viewport.height * 0.5
            proposedY = isAbove ? aboveY : belowY
        }
        let maxArrowShift = max(0, halfW - compactSlotWidth)
        let arrowOffset = min(maxArrowShift, max(-maxArrowShift, anchor.midX - clampedX))
        return Placement(
            center: CGPoint(x: clampedX, y: min(max(minY, proposedY), maxY)),
            isAboveAnchor: isAbove,
            arrowOffsetX: arrowOffset
        )
    }

    @ViewBuilder
    private func barActionItems(
        slotWidth: CGFloat,
        hudText: Color,
        hudHoverBg: Color,
        hudDiv: Color,
        selectedColorIndex: Int
    ) -> some View {
        VStack(spacing: 0) {
            // Tier 1: 8 MN4 QBPopupMenu Quick Swatches + 16-Color Grid Toggle (32pt)
            HStack(spacing: 0) {
                ForEach(quickSwatchIndices, id: \.self) { idx in
                    let sw = MarginTokens.swatch(idx)
                    Button {
                        applyColorOrCreateExcerpt(colorIdx: idx)
                    } label: {
                        MarginMN4SwatchDot(
                            colorIndex: idx,
                            size: 16,
                            isSelected: selectedColorIndex == idx,
                            onDarkSurface: true
                        )
                        .frame(width: slotWidth, height: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mn4ReaderPointingHand()
                    .help("以\(sw.name)高亮摘录")
                }

                Button {
                    withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                        showAll16Colors.toggle()
                        if showAll16Colors {
                            showCommentComposer = false
                            showOCRPreview = false
                        }
                    }
                } label: {
                    hudIconSlot(
                        MarginMN4Icon(showAll16Colors ? .chevronUp : .gridView, size: 16.5, lineWidth: 1.50),
                        slotWidth: slotWidth,
                        tint: showAll16Colors ? store.palette.accent.color : store.palette.darkFloatingHUDSecondaryText.color,
                        isActive: showAll16Colors,
                        hoverBg: hudHoverBg,
                        key: "色板"
                    )
                }
                .buttonStyle(.plain)
                .mn4ReaderPointingHand()
                .accessibilityLabel("摘录色板")
                .help(showAll16Colors ? "收起摘录色板" : "展开全部 16 色摘录色板")
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 32)

            Rectangle()
                .fill(hudDiv)
                .frame(height: MarginTokens.Stroke.hairline)

            // Document selections have their own actions and never target a mind-map card.
            HStack(spacing: 0) {
            if store.isDocumentReaderVisible {
                documentActionItems(slotWidth: slotWidth, hudText: hudText, hudHoverBg: hudHoverBg)
            } else {
            // 1. 摘录 / 加入脑图
            hudVectorActionButton(
                "摘录",
                glyph: .autoAddMindMap,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "摘录并加入脑图卡片 (⌘E)"
            ) {
                if let existing = matchingExistingExcerpt {
                    if let nodeID = existing.linkedNodeID {
                        store.jumpToMindMapNode(nodeID)
                        onDismiss()
                    } else if let ss = store.activeStudySet {
                        let undoSnapshot = MarginUndoManager.shared.makeSnapshot(from: store, actionName: "摘录加入脑图")
                        var updatedEx = existing
                        let anchorNode = store.focusedNodeID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
                            ?? store.activeChildMindMapOwnerID.flatMap { id in store.nodes.first(where: { $0.id == id }) }
                            ?? store.nodes.first(where: { $0.parentID == nil })
                        let insertAsChild = ss.autoInsertAsChild
                        let parentID: String? = insertAsChild ? anchorNode?.id : (anchorNode?.parentID ?? anchorNode?.id)
                        let parentObj = parentID.flatMap { pid in store.nodes.first(where: { $0.id == pid }) }
                        let resolvedOwner = parentObj.map { $0.hasChildMindMap ? $0.id : $0.childMindMapOwnerID } ?? store.activeChildMindMapOwnerID
                        let siblings = store.nodes.filter { $0.parentID == parentID && $0.childMindMapOwnerID == resolvedOwner }
                        let basePosX = (anchorNode?.x ?? 80) + (insertAsChild ? 290 : 0)
                        let basePosY = (siblings.last?.y ?? (anchorNode?.y ?? 140)) + (siblings.isEmpty ? 0 : 118)
                        let title = String((existing.ocrText ?? existing.text).prefix(26))
                        let node = MindMapNode(
                            studySetID: ss.id,
                            parentID: parentID,
                            childMindMapOwnerID: resolvedOwner,
                            title: title.isEmpty ? "摘录 · P.\(existing.pageIndex + 1)" : title,
                            bodyText: existing.ocrText ?? existing.text,
                            excerptID: existing.id,
                            documentID: existing.documentID,
                            pageIndex: existing.pageIndex,
                            highlightRect: existing.rects.first,
                            imagePath: existing.imagePath,
                            tags: existing.tags,
                            colorIndex: existing.colorIndex,
                            x: basePosX,
                            y: basePosY,
                            sortOrder: siblings.count
                        )
                        updatedEx.linkedNodeID = node.id
                        let didSave = (try? store.database.inTransaction { () throws -> Bool in
                            if let pid = parentID, var pNode = store.database.getNode(id: pid), pNode.isCollapsed {
                                pNode.isCollapsed = false
                                pNode.updatedAt = Date()
                                try store.database.upsertNode(pNode)
                            }
                            try store.database.upsertExcerpt(updatedEx)
                            try store.database.upsertNode(node)
                            return true
                        }) ?? false
                        guard didSave else { return }
                        if let undoSnapshot { MarginUndoManager.shared.pushSnapshot(undoSnapshot) }
                        store.reloadActiveStudySetContents(for: ss)
                        store.focusedNodeID = node.id
                        store.selectedNodeIDs = [node.id]
                        store.layoutRefreshTrigger = UUID()
                        store.showToast("已加入脑图")
                        onDismiss()
                    }
                } else if let onExplicitAddToMindMap {
                    onExplicitAddToMindMap(store.activeColorIndex)
                } else {
                    onCreateExcerpt(store.activeColorIndex, false)
                }
            }

            // 2. 合并（恒定保留槽位：无焦点卡片时合并入最近卡片或自动新建脑图卡片）
            hudVectorActionButton(
                "合并",
                glyph: .mergeIntoCard,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: focusedTargetNode.map { "合并到卡片：\($0.title)" } ?? "合并入脑图卡片（尚无卡片时自动新建）"
            ) {
                let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !documentID.isEmpty, let targetNode = focusedTargetNode else {
                    if let onExplicitAddToMindMap {
                        onExplicitAddToMindMap(store.activeColorIndex)
                    } else {
                        onCreateExcerpt(store.activeColorIndex, false)
                    }
                    return
                }
                let sel = PendingReaderSelection(
                    sourceKind: .textSelection,
                    documentID: documentID,
                    pageIndex: pageIndex,
                    selectedText: clean,
                    overlayAnchorRect: anchorRect
                )
                if store.focusedNodeID == nil { store.focusedNodeID = targetNode.id }
                ReaderAnnotationSessionController.shared.mergeSelectionIntoFocusedNode(
                    selection: sel,
                    colorIndex: store.activeColorIndex,
                    store: store
                )
                onDismiss()
            }

            // 3. 评论
            hudVectorActionButton(
                "评论",
                glyph: .commentBubble,
                slotWidth: slotWidth,
                tint: hudText,
                isActive: showCommentComposer,
                hoverBg: hudHoverBg,
                help: "添加批注评论并摘录"
            ) {
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showCommentComposer.toggle()
                    if showCommentComposer {
                        showAll16Colors = false
                        showOCRPreview = false
                    }
                }
            }

            // 4. 设为标题
            hudVectorActionButton(
                "设标题",
                glyph: .setAsTitle,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "设为焦点卡片标题或新建标题卡片"
            ) {
                let clean = selectedText
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                if let targetNode = focusedTargetNode {
                    MarginUndoManager.shared.recordSnapshot(in: store, actionName: "设为卡片标题")
                    var updated = targetNode
                    updated.title = String(clean.prefix(96))
                    store.updateNode(updated)
                    store.showToast("已设为卡片标题")
                    onDismiss()
                } else {
                    onCreateExcerpt(store.activeColorIndex, false)
                }
            }

            // 5. 填空 Cloze
            Button {
                onCreateExcerpt(store.activeColorIndex, true)
            } label: {
                hudIconSlot(
                    MarginMN4Icon(.excerptClozeBracket, size: 16.5, lineWidth: 1.50),
                    slotWidth: slotWidth,
                    tint: hudText,
                    hoverBg: hudHoverBg,
                    key: "填空"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("填空")
            .help("挖空摘录生成闪卡 (Cloze)")

            // 6. 离线 OCR
            hudVectorActionButton(
                "离线OCR",
                glyph: .visionOCR,
                slotWidth: slotWidth,
                tint: hudText,
                isActive: showOCRPreview,
                hoverBg: hudHoverBg,
                help: "离线文本提取与校对摘录 (⇧⌘O)"
            ) {
                if editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    editableOCRText = selectedText
                }
                withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                    showOCRPreview.toggle()
                    if showOCRPreview {
                        showAll16Colors = false
                        showCommentComposer = false
                    }
                }
            }

            // 7. 复制
            hudVectorActionButton(
                "复制",
                glyph: .copyClip,
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                help: "复制选中文本 (⌘C)"
            ) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(selectedText, forType: .string)
                store.showToast("已复制文本")
                onDismiss()
            }

            hudSeparator(hudDiv)

            // 8. 删除（命中既有摘录时删除摘录，否则清除当前选区；仅 Hover 态显示危险红）
            Button {
                if let existing = matchingExistingExcerpt {
                    deleteExistingExcerpt(existing)
                } else {
                    ReaderAnnotationShortcutHotkeysView.clearOtherWindowSelectableTextViews(excluding: nil)
                    onDismiss()
                }
            } label: {
                let isDangerHover = (hoveredActionKey == "删除")
                MarginMN4Icon(.libraryTrash, size: 16.5, lineWidth: 1.50)
                    .foregroundStyle(isDangerHover ? store.palette.statusDanger.color : hudText)
                    .frame(width: slotWidth, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                            .fill(isDangerHover ? store.palette.statusDanger.opacity(0.20) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mn4ReaderPointingHand()
            .onHover { inside in
                hoveredActionKey = inside ? "删除" : (hoveredActionKey == "删除" ? nil : hoveredActionKey)
            }
            .accessibilityLabel(matchingExistingExcerpt != nil ? "删除此条摘录高亮" : "清除选区")
            .help(matchingExistingExcerpt != nil ? "删除此条摘录高亮" : "清除选区 (Esc)")
            }
            }
            .padding(.horizontal, MarginTokens.Spacing.sm)
            .frame(height: 34)
        }
        .frame(height: Self.qbTwoTierHeight)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func documentActionItems(slotWidth: CGFloat, hudText: Color, hudHoverBg: Color) -> some View {
        hudVectorActionButton(
            "高亮",
            glyph: .highlighter,
            slotWidth: slotWidth,
            tint: hudText,
            hoverBg: hudHoverBg,
            help: "保存文档高亮"
        ) {
            applyColorOrCreateExcerpt(colorIdx: store.activeColorIndex)
        }

        hudVectorActionButton(
            "批注",
            glyph: .commentBubble,
            slotWidth: slotWidth,
            tint: hudText,
            isActive: showCommentComposer,
            hoverBg: hudHoverBg,
            help: "为选中文本添加文档批注"
        ) {
            withAnimation(MarginTokens.Motion.resolve(MarginTokens.Motion.quickFade, reduceMotion: reduceMotion)) {
                showCommentComposer.toggle()
                if showCommentComposer {
                    showAll16Colors = false
                    showOCRPreview = false
                }
            }
        }

        hudVectorActionButton(
            "复制",
            glyph: .copyClip,
            slotWidth: slotWidth,
            tint: hudText,
            hoverBg: hudHoverBg,
            help: "复制选中文本 (⌘C)"
        ) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selectedText, forType: .string)
            store.showToast("已复制文本")
            onDismiss()
        }

        if ReaderTranslationSupport.isAvailable {
            Button {
                isTranslationPresented = true
            } label: {
                hudIconSlot(
                    Text("译").font(.system(size: 15, weight: .medium)),
                    slotWidth: slotWidth,
                    tint: hudText,
                    hoverBg: hudHoverBg,
                    key: "翻译"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("翻译选中文本")
            .help("使用 macOS 翻译")
            .readerTranslationPresentation(isPresented: $isTranslationPresented, text: selectedText)
        }

        Button {
            let started = ReaderSpeechSynthesizerBridge.shared.toggleSpeak(selectedText)
            store.showToast(started ? "开始离线朗读" : "已停止朗读")
        } label: {
            hudIconSlot(
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 14, weight: .medium)),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "朗读"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("朗读选中文本")
        .help("离线语音朗读选中文本")

        Button {
            lookupSelectedText()
        } label: {
            hudIconSlot(
                MarginMN4Icon(.libraryGuide, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "查词"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查词")
        .help("使用 macOS 系统词典查询选中文本")

        Button {
            let query = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return }
            store.omniSearchQuery = query
            store.isOmniSearchPresented = true
            onDismiss()
        } label: {
            hudIconSlot(
                MarginMN4Icon(.search, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "搜索"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("搜索选中文本")
        .help("在文档库中搜索选中文本")

        if let existing = matchingExistingExcerpt {
            Button {
                deleteExistingExcerpt(existing)
            } label: {
                hudIconSlot(
                    MarginMN4Icon(.libraryTrash, size: 16.5, lineWidth: 1.50),
                    slotWidth: slotWidth,
                    tint: hoveredActionKey == "删除高亮" ? store.palette.statusDanger.color : hudText,
                    hoverBg: hudHoverBg,
                    key: "删除高亮"
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除此条文档高亮")
            .help("删除此条文档高亮")
        }

        Button(action: onDismiss) {
            hudIconSlot(
                MarginMN4Icon(.closeCross, size: 14.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: hudText,
                hoverBg: hudHoverBg,
                key: "清除选区"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除选区")
        .help("清除选区 (Esc)")
    }

    private func lookupSelectedText() {
        let clean = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let anchor = contentView.convert(windowPoint, from: nil)
        contentView.showDefinition(for: NSAttributedString(string: clean), at: anchor)
        onDismiss()
    }

    private func hudSeparator(_ color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: MarginTokens.Stroke.hairline, height: 18)
            .padding(.horizontal, 3)
    }

    private func hudIconSlot<IconContent: View>(
        _ icon: IconContent,
        slotWidth: CGFloat,
        tint: Color,
        isActive: Bool = false,
        hoverBg: Color,
        key: String
    ) -> some View {
        icon
            .foregroundStyle(tint)
            .frame(width: slotWidth, height: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill((isActive || hoveredActionKey == key) ? hoverBg : Color.clear)
            )
            .contentShape(Rectangle())
            .mn4ReaderPointingHand()
            .onHover { inside in
                hoveredActionKey = inside ? key : (hoveredActionKey == key ? nil : hoveredActionKey)
            }
    }

    private func hudVectorActionButton(
        _ title: String,
        glyph: MN4ReaderVectorGlyphKind,
        slotWidth: CGFloat,
        tint: Color,
        isActive: Bool = false,
        hoverBg: Color,
        help: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            hudIconSlot(
                MN4ReaderVectorIcon(glyph, size: 16.5, lineWidth: 1.50),
                slotWidth: slotWidth,
                tint: tint,
                isActive: isActive,
                hoverBg: hoverBg,
                key: title
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(help ?? title)
    }

    private func commitEditedOCRPreview() {
        let trimmed = editableOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !documentID.isEmpty else {
            onCreateExcerpt(store.activeColorIndex, false)
            return
        }
        let sel = PendingReaderSelection(
            sourceKind: .ocrSelection,
            documentID: documentID,
            pageIndex: pageIndex,
            selectedText: trimmed,
            ocrText: trimmed,
            overlayAnchorRect: anchorRect
        )
        _ = ReaderAnnotationSessionController.shared.commitSelectionAsExcerpt(
            selection: sel,
            colorIndex: store.activeColorIndex,
            autoAddNode: !store.isDocumentReaderVisible,
            insertAsChild: !store.isDocumentReaderVisible && (store.activeStudySet?.autoInsertAsChild ?? true),
            store: store
        )
        showOCRPreview = false
        onDismiss()
    }

    private func applyColorOrCreateExcerpt(colorIdx: Int) {
        if let existing = matchingExistingExcerpt {
            guard ReaderAnnotationSessionController.shared.updateExcerptColor(
                id: existing.id,
                colorIndex: colorIdx,
                store: store
            ) else { return }
            showAll16Colors = false
            onDismiss()
        } else {
            store.activeColorIndex = colorIdx
            showAll16Colors = false
            onCreateExcerpt(colorIdx, false)
        }
    }

    private func commitCommentAction() {
        let trimmed = draftComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, store.readerAnnotationStudySetID != nil else { return }
        if let existing = matchingExistingExcerpt {
            guard ReaderExcerptCommentPersistence.append(trimmed, to: existing, store: store) else { return }
        } else if let saveComment = onSaveComment {
            guard saveComment(store.activeColorIndex, trimmed) else { return }
        } else if let customWithComment = onCreateExcerptWithComment {
            customWithComment(store.activeColorIndex, trimmed)
            guard let saved = matchingExistingExcerpt else { return }
            if saved.commentText?.contains(trimmed) != true {
                guard ReaderExcerptCommentPersistence.append(trimmed, to: saved, store: store) else { return }
            }
        } else {
            let cleanText = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !documentID.isEmpty, !cleanText.isEmpty else { return }
            let (excerpt, _) = store.createExcerpt(
                documentID: documentID,
                pageIndex: pageIndex,
                kind: .text,
                text: cleanText,
                colorIndex: store.activeColorIndex,
                autoAddNode: store.isDocumentReaderVisible ? false : nil
            )
            guard ReaderExcerptCommentPersistence.append(trimmed, to: excerpt, store: store) else { return }
        }
        draftComment = ""
        showCommentComposer = false
        onDismiss()
    }

    private func deleteExistingExcerpt(_ ex: Excerpt) {
        ReaderAnnotationSessionController.shared.deleteExcerpt(id: ex.id, store: store)
        if store.database.getExcerpt(id: ex.id) == nil {
            onDismiss()
        }
    }
}
