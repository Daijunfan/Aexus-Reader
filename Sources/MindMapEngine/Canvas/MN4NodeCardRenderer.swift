import Foundation
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import MarginCore
import XmindCore

// MARK: - 1:1 MarginNote 4 Card Visual Anatomy & Shared Canvas Renderer (`MN4NodeCardRenderer`)

public enum MN4CardVisualKind: Equatable, Sendable {
    /// Pure category / topic node (only title, no separate excerpt body, image, comments, or tags):
    /// Entire rounded card filled with `swatch.pureTitleFill(isDark:)` + crisp `1.0pt` swatch border.
    case titleOnly
    /// Excerpt / rich study card:
    /// Upper soft pastel title band (`swatch.headerFill(isDark:)`) + `0.5pt` hairline transition + `palette.cardBackground` lower body.
    case composite
}

public struct MN4CardHeaderBadgeLayout: Sendable {
    public let headerHeight: CGFloat
    public let visualKind: MN4CardVisualKind
    public let pagePillRect: CGRect?
    public let childMapPillRect: CGRect?
    public let mergedCountPillRect: CGRect?
    public let collapseBadgeRect: CGRect?
    public let availableTitleWidth: CGFloat
}

public enum MN4NodeCardRenderer {

    // MARK: - Unified 1:1 MarginNote 4 Card Geometry Constants

    public static let cardInset: CGFloat = 0.6
    public static let horizontalPadding: CGFloat = MarginTokens.Spacing.lg // 12pt
    public static let pureTitleVerticalPadding: CGFloat = 9.0
    public static let compositeHeaderVerticalPadding: CGFloat = 8.5
    public static let compositeBodyVerticalPadding: CGFloat = 9.0
    public static let titleLineSpacing: CGFloat = 2.5
    public static let bodyLineSpacing: CGFloat = 3.5
    public static let commentLineSpacing: CGFloat = 3.0
    public static let dashedDividerLineWidth: CGFloat = 0.5
    public static let dashedDividerPattern: [CGFloat] = []

    // MARK: - Card Classification & Deterministic CoreText Measurement

    @inline(__always)
    public static func cleanTitle(of node: MindMapNode) -> String {
        node.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @inline(__always)
    public static func cleanDistinctExcerpt(of node: MindMapNode) -> String {
        let t = cleanTitle(of: node)
        let b = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty, b != t, b != "图片摘录" else { return "" }
        return b
    }

    /// Normalizes cloze & inline markdown tokens to match rendered glyph width in CoreText.
    public static func normalizedDisplayStringForMeasurement(_ rawText: String) -> String {
        guard !rawText.isEmpty else { return "" }
        let hasCloze = rawText.contains("{{")
        let hasBold = rawText.contains("**")
        let hasUnder = rawText.contains("__")
        let hasCode = rawText.contains("`")
        guard hasCloze || hasBold || hasUnder || hasCode else { return rawText }
        var s = hasCloze ? ClozeMarkupProjection.replacingTokens(in: rawText) { "\u{200A}\($0.answer)\u{200A}" } : rawText
        if hasBold && s.contains("**") {
            s = s.replacingOccurrences(of: "**", with: "")
        }
        if hasUnder && s.contains("__") {
            s = s.replacingOccurrences(of: "__", with: "")
        }
        if hasCode && s.contains("`") {
            s = s.replacingOccurrences(of: "`", with: "")
        }
        return s
    }

    /// Thread-safe exact single-line CoreText metrics (width + line height in one CTLine pass).
    public static func measureSingleLineMetrics(_ text: String, font: NSFont) -> (width: CGFloat, rawWidth: CGFloat, lineHeight: CGFloat) {
        let clean = normalizedDisplayStringForMeasurement(text)
        guard !clean.isEmpty else { return (0, 0, ceil(font.ascender - font.descender)) }
        let attr = NSAttributedString(string: clean, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let h = max(ceil(font.ascender - font.descender), ceil(ascent + descent + max(0, leading)))
        return (ceil(rawW), rawW, h)
    }

    /// Thread-safe exact single-line typographic width via CoreText.
    public static func measureSingleLineWidth(_ text: String, font: NSFont) -> CGFloat {
        let clean = normalizedDisplayStringForMeasurement(text)
        guard !clean.isEmpty else { return 0 }
        let attr = NSAttributedString(string: clean, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    /// Thread-safe exact multi-line wrapped height via CoreText `CTFramesetter`, shared between layout & rasterization.
    public static func measureWrappedPlainHeight(
        _ rawText: String,
        width: CGFloat,
        font: NSFont,
        lineSpacing: CGFloat,
        maxLines: Int
    ) -> (height: CGFloat, lineCount: Int) {
        let clean = normalizedDisplayStringForMeasurement(rawText)
        guard !clean.isEmpty, width > 8, maxLines > 0 else { return (0, 0) }
        let attr = NSAttributedString(string: clean, attributes: [.font: font])
        let effectiveWidth = max(12.0, width)
        // Fast path ONLY for short strings very likely to fit on 1 line (avoids paying CTLine + CTFramesetter on multi-line bodies).
        if clean.utf8.count <= Int(effectiveWidth / 4.5), !clean.utf8.contains(0x0A) {
            let singleLine = CTLineCreateWithAttributedString(attr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let rawW = CGFloat(CTLineGetTypographicBounds(singleLine, &ascent, &descent, &leading))
            if rawW <= effectiveWidth - 2.0 {
                let h = max(ceil(font.ascender - font.descender), ceil(ascent + descent + max(0, leading)))
                return (h, 1)
            }
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: effectiveWidth, height: 2000), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attr.length), path, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else {
            return (ceil(font.ascender - font.descender), 1)
        }
        let usedCount = min(maxLines, lines.count)
        var totalH: CGFloat = 0
        for i in 0..<usedCount {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(lines[i], &ascent, &descent, &leading)
            totalH += ceil(ascent + descent + max(0, leading))
            if i < usedCount - 1 {
                totalH += lineSpacing
            }
        }
        return (max(ceil(font.ascender - font.descender), totalH), usedCount)
    }

    private final class ImageDimensionBox: @unchecked Sendable {
        let lock = NSLock()
        let cacheLimit = 1024
        let missingPathLimit = 256
        let missingPathRetryDelay: TimeInterval = 2.0
        var cache: [String: CGSize] = [:]
        var cacheLastAccess: [String: UInt64] = [:]
        var accessSequence: UInt64 = 0
        // Monotonic deadlines let an image that is still being imported become readable later.
        var missingPathRetryAfter: [String: TimeInterval] = [:]
    }
    private static let imageDimensionStore = ImageDimensionBox()

    public static func cachedImagePixelSize(atPath path: String, allowDiskRead: Bool = true) -> CGSize? {
        guard !path.isEmpty else { return nil }
        let lookupTime = ProcessInfo.processInfo.systemUptime
        imageDimensionStore.lock.lock()
        if let hit = imageDimensionStore.cache[path] {
            imageDimensionStore.accessSequence &+= 1
            imageDimensionStore.cacheLastAccess[path] = imageDimensionStore.accessSequence
            imageDimensionStore.lock.unlock()
            return hit
        }
        if let retryAfter = imageDimensionStore.missingPathRetryAfter[path] {
            if lookupTime < retryAfter {
                imageDimensionStore.lock.unlock()
                return nil
            }
            imageDimensionStore.missingPathRetryAfter.removeValue(forKey: path)
        }
        imageDimensionStore.lock.unlock()
        guard allowDiskRead else { return nil }

        // Keep metadata I/O outside the lock so unrelated cached dimensions remain available.
        let url = URL(fileURLWithPath: path)
        var resolved: CGSize? = nil
        if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           pw > 0, ph > 0 {
            resolved = CGSize(width: pw, height: ph)
        }

        let completionTime = ProcessInfo.processInfo.systemUptime
        imageDimensionStore.lock.lock()
        defer { imageDimensionStore.lock.unlock() }
        // A concurrent successful read wins over an older request that failed.
        if let hit = imageDimensionStore.cache[path] {
            imageDimensionStore.accessSequence &+= 1
            imageDimensionStore.cacheLastAccess[path] = imageDimensionStore.accessSequence
            imageDimensionStore.missingPathRetryAfter.removeValue(forKey: path)
            return hit
        }
        if let resolved {
            if imageDimensionStore.cache.count >= imageDimensionStore.cacheLimit,
               let evictedPath = imageDimensionStore.cacheLastAccess.min(by: { $0.value < $1.value })?.key {
                imageDimensionStore.cache.removeValue(forKey: evictedPath)
                imageDimensionStore.cacheLastAccess.removeValue(forKey: evictedPath)
            }
            imageDimensionStore.accessSequence &+= 1
            imageDimensionStore.cache[path] = resolved
            imageDimensionStore.cacheLastAccess[path] = imageDimensionStore.accessSequence
            imageDimensionStore.missingPathRetryAfter.removeValue(forKey: path)
        } else {
            if imageDimensionStore.missingPathRetryAfter[path] == nil,
               imageDimensionStore.missingPathRetryAfter.count >= imageDimensionStore.missingPathLimit,
               let evictedPath = imageDimensionStore.missingPathRetryAfter.min(by: { $0.value < $1.value })?.key {
                imageDimensionStore.missingPathRetryAfter.removeValue(forKey: evictedPath)
            }
            imageDimensionStore.missingPathRetryAfter[path] = completionTime + imageDimensionStore.missingPathRetryDelay
        }
        return resolved
    }

    /// Filters out 1x1 dummy PNGs and redundant MN4 `ZHIGHLIGHT_PIC` text-line raster strips when highlight text already exists,
    /// while preserving genuine cropped figures/diagrams (e.g. square/tall diagrams or image-only rect excerpts).
    public static func isRenderableCardImage(
        path: String,
        hasTextExcerpt: Bool,
        isPrimarySlot: Bool,
        allowDiskRead: Bool = true
    ) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let fileName = (trimmed as NSString).lastPathComponent
        let isImportedMN4Blob = fileName.hasPrefix("mn4_")

        if let px = cachedImagePixelSize(atPath: trimmed, allowDiskRead: allowDiskRead) {
            if px.width <= 4 || px.height <= 4 {
                return false
            }
            if isImportedMN4Blob && hasTextExcerpt {
                if isPrimarySlot {
                    if px.width > px.height * 2.0 {
                        return false
                    }
                } else if px.width >= 960 && px.width > px.height * 2.1 {
                    return false
                }
            }
            return true
        }

        // Cache-only drawing keeps an unresolved candidate visible so the existing
        // thumbnail worker can load metadata and invalidate its dependent card.
        if !allowDiskRead { return true }
        if isImportedMN4Blob && hasTextExcerpt && isPrimarySlot {
            return false
        }
        return true
    }

    public static func effectivePrimaryImagePath(for node: MindMapNode, allowDiskRead: Bool = true) -> String? {
        guard let img = node.imagePath, !img.isEmpty else { return nil }
        let rawBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = !rawBody.isEmpty && rawBody != "图片摘录"
        return isRenderableCardImage(path: img, hasTextExcerpt: hasText, isPrimarySlot: true, allowDiskRead: allowDiskRead) ? img : nil
    }

    public static func visibleComments(for node: MindMapNode, allowDiskRead: Bool = true) -> [CommentBlock] {
        guard !node.comments.isEmpty else { return [] }
        let rawBody = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = !rawBody.isEmpty && rawBody != "图片摘录"
        return node.comments.filter { c in
            if c.kind == .image {
                let cleanText = c.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if let p = c.imagePath, !p.isEmpty {
                    if isRenderableCardImage(path: p, hasTextExcerpt: hasText, isPrimarySlot: false, allowDiskRead: allowDiskRead) {
                        return true
                    }
                    return !cleanText.isEmpty
                }
                return !cleanText.isEmpty
            }
            return true
        }
    }

    /// 1:1 MarginNote 4 visual classification:
    /// Cards without distinct excerpt body, image, comments, or tags render as clean full-pastel `.titleOnly` cards.
    public static func classify(node: MindMapNode, validLinkedCount: Int? = nil, allowDiskRead: Bool = true) -> MN4CardVisualKind {
        _ = validLinkedCount
        let excerpt = cleanDistinctExcerpt(of: node)
        if !excerpt.isEmpty { return .composite }
        if effectivePrimaryImagePath(for: node, allowDiskRead: allowDiskRead) != nil { return .composite }
        if !visibleComments(for: node, allowDiskRead: allowDiskRead).isEmpty { return .composite }
        if !node.tags.isEmpty { return .composite }
        return .titleOnly
    }

    public static func computeBadgeLayout(
        bounds: CGRect,
        node: MindMapNode,
        isRoot: Bool = false,
        hiddenDescendantCount: Int = 0,
        validLinkedCount: Int? = nil,
        allowDiskRead: Bool = true
    ) -> MN4CardHeaderBadgeLayout {
        _ = isRoot
        _ = hiddenDescendantCount
        let cardRect = bounds.insetBy(dx: cardInset, dy: cardInset)
        let kind = classify(node: node, validLinkedCount: validLinkedCount, allowDiskRead: allowDiskRead)
        let rawTitle = cleanTitle(of: node)

        // Zero knockoff `P.1` or `×2` header pills (`01_ANTI_KNOCKOFF_LEDGER.md` LANE_7 #1).
        // Only reserve a minimal 18pt frameless icon slot when `node.hasChildMindMap` is active.
        let hasChildMap = node.hasChildMindMap
        let hasSource = node.documentID != nil || node.excerptID != nil || !node.mergedExcerptIDs.isEmpty
        let childIconReserve: CGFloat = hasChildMap || hasSource ? 20.0 : 0.0
        let availTitleW = max(56.0, cardRect.width - horizontalPadding * 2.0 - childIconReserve)

        let titleFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardTitle, weight: .regular)
        let headerH: CGFloat
        switch kind {
        case .titleOnly:
            headerH = cardRect.height
        case .composite:
            if !rawTitle.isEmpty {
                let measured = measureWrappedPlainHeight(
                    rawTitle,
                    width: availTitleW - 2.0,
                    font: titleFont,
                    lineSpacing: titleLineSpacing,
                    maxLines: 2
                )
                let mathExtra = estimateMathExtra(in: rawTitle, maxExtra: 14.0)
                let targetH = ceil(measured.height + compositeHeaderVerticalPadding * 2.0 + mathExtra)
                headerH = min(max(28.0, cardRect.height - 26.0), targetH)
            } else if hasChildMap {
                headerH = min(cardRect.height * 0.45, 24.0)
            } else {
                // Verified MN4 macOS excerpt cards retain a slim colored title rail.
                headerH = min(12.0, cardRect.height * 0.18)
            }
        }

        var childMapRect: CGRect? = nil
        if hasChildMap {
            let iconSize: CGFloat = 15.0
            let iy: CGFloat
            if kind == .titleOnly {
                iy = cardRect.midY - iconSize * 0.5
            } else if headerH >= 18.0 {
                iy = cardRect.minY + (headerH - iconSize) * 0.5
            } else {
                iy = cardRect.minY + 6.0
            }
            let r = CGRect(x: cardRect.maxX - horizontalPadding - iconSize + 2.0, y: iy, width: iconSize, height: iconSize)
            if r.minX >= cardRect.minX + 40.0 {
                childMapRect = r
            }
        }

        return MN4CardHeaderBadgeLayout(
            headerHeight: headerH,
            visualKind: kind,
            pagePillRect: hasSource && !hasChildMap ? CGRect(
                x: cardRect.maxX - 17.0,
                y: cardRect.minY + max(0.0, (headerH - 12.0) * 0.5),
                width: 12.0, height: 12.0
            ) : nil,
            childMapPillRect: childMapRect,
            mergedCountPillRect: nil,
            collapseBadgeRect: nil,
            availableTitleWidth: availTitleW
        )
    }

    public static func estimateMathExtra(in text: String, maxExtra: CGFloat) -> CGFloat {
        guard NativeMathInlineTokenizer.containsMathDelimiters(text) else { return 0 }
        let tokens = NativeMathInlineTokenizer.tokenize(text, parseInlineCode: false)
        var extra: CGFloat = 0
        for tok in tokens {
            if case .math(let latex, let displayMode) = tok {
                if displayMode || latex.contains("\\begin{") || latex.contains("\\sum") || latex.contains("\\int") {
                    extra = max(extra, maxExtra)
                } else if latex.contains("\\frac") || latex.contains("\\sqrt") {
                    extra = max(extra, min(maxExtra, 10))
                } else {
                    extra = max(extra, min(maxExtra, 5))
                }
            }
        }
        return extra
    }

    public static func splitExcerptParagraphs(_ rawExcerpt: String) -> [String] {
        guard !rawExcerpt.isEmpty else { return [] }
        let normalized = rawExcerpt
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n---\n", with: "\u{001E}")
            .replacingOccurrences(of: "\n───\n", with: "\u{001E}")
            .replacingOccurrences(of: "\n\n", with: "\u{001E}")
        let parts = normalized
            .split(separator: "\u{001E}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [rawExcerpt] : parts
    }

    // MARK: - Shared Vector Primitives (Shadows, Frames, Curly Braces, Connectors, CrossLinks)

    @inline(__always)
    private static func blendRGBA(
        _ primary: MarginRGBA,
        _ secondary: MarginRGBA,
        weight: Double,
        alpha: Double
    ) -> MarginRGBA {
        let w = min(1.0, max(0.0, weight))
        let inv = 1.0 - w
        return MarginRGBA(
            r: primary.r * w + secondary.r * inv,
            g: primary.g * w + secondary.g * inv,
            b: primary.b * w + secondary.b * inv,
            a: alpha
        )
    }

    /// Harmonized 1:1 MarginNote 4 top pastel header-band fill across all 5 themes (including dark-charcoal `softGray` `#3C3C3C`).
    @inline(__always)
    public static func resolvedHeaderFill(for swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        let isNeutral = (12...14).contains(swatch.index)
        if palette.isDark {
            let cardLum = 0.2126 * palette.cardBackground.r + 0.7152 * palette.cardBackground.g + 0.0722 * palette.cardBackground.b
            if palette.preset == .softGray || cardLum > 0.19 {
                return blendRGBA(
                    swatch.base,
                    palette.cardElevatedBackground,
                    weight: isNeutral ? 0.14 : 0.23,
                    alpha: 1.0
                )
            }
            if isNeutral {
                return blendRGBA(swatch.headerFill(isDark: true), palette.cardElevatedBackground, weight: 0.65, alpha: 1.0)
            }
            return swatch.headerFill(isDark: true)
        } else {
            if palette.preset != .lightWhite {
                return blendRGBA(
                    swatch.headerFill(isDark: false),
                    isNeutral ? palette.cardElevatedBackground : palette.cardBackground,
                    weight: isNeutral ? 0.58 : 0.88,
                    alpha: 1.0
                )
            }
            return swatch.headerFill(isDark: false)
        }
    }

    /// Harmonized 1:1 MarginNote 4 pure-title card fill across all 5 themes.
    @inline(__always)
    public static func resolvedPureTitleFill(for swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        let isNeutral = (12...14).contains(swatch.index)
        if palette.isDark {
            let cardLum = 0.2126 * palette.cardBackground.r + 0.7152 * palette.cardBackground.g + 0.0722 * palette.cardBackground.b
            if palette.preset == .softGray || cardLum > 0.19 {
                return blendRGBA(
                    swatch.base,
                    palette.cardElevatedBackground,
                    weight: isNeutral ? 0.12 : 0.20,
                    alpha: 1.0
                )
            }
            return swatch.pureTitleFill(isDark: true)
        } else {
            if palette.preset != .lightWhite {
                return blendRGBA(
                    swatch.pureTitleFill(isDark: false),
                    isNeutral ? palette.cardElevatedBackground : palette.cardBackground,
                    weight: isNeutral ? 0.58 : 0.88,
                    alpha: 1.0
                )
            }
            return swatch.pureTitleFill(isDark: false)
        }
    }

    /// Crisp `1.0pt` saturated card border across all 5 themes.
    @inline(__always)
    public static func resolvedCardBorder(for swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        let isNeutral = (12...14).contains(swatch.index)
        if palette.isDark {
            let cardLum = 0.2126 * palette.cardBackground.r + 0.7152 * palette.cardBackground.g + 0.0722 * palette.cardBackground.b
            if palette.preset == .softGray || cardLum > 0.19 {
                return isNeutral
                    ? blendRGBA(swatch.base, palette.cardBorder, weight: 0.48, alpha: 0.88)
                    : swatch.base.withOpacity(0.68)
            }
        }
        return swatch.borderStroke(isDark: palette.isDark)
    }

    /// Crisp `0.5pt` Retina hairline seam separating dual-band header from card body.
    @inline(__always)
    public static func resolvedHeaderDivider(for swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        resolvedCardBorder(for: swatch, palette: palette).withOpacity(palette.isDark ? 0.36 : 0.28)
    }

    public static func drawCardAmbientShadow(
        for cardRect: CGRect,
        in ctx: CGContext,
        palette: MarginThemePalette,
        isElevated: Bool = false
    ) {
        let spec = isElevated
            ? MarginTokens.Elevation.floatingHUD(isDark: palette.isDark)
            : MarginTokens.Elevation.card(isDark: palette.isDark)
        let radius = MarginTokens.cardCornerRadius
        ctx.saveGState()

        // A real soft shadow follows the paper edge; offset filled silhouettes
        // made the previous cards look like stacked plastic tiles.
        ctx.setShadow(
            offset: CGSize(width: spec.x, height: isElevated ? 2.5 : 1.5),
            blur: isElevated ? 8.0 : 4.0,
            color: spec.color.cgColor
        )
        let paperPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        ctx.setFillColor(palette.cardBackground.cgColor)
        ctx.addPath(paperPath)
        ctx.fillPath()

        ctx.restoreGState()
    }

    public static func drawMindMapFrameBody(
        _ rf: MindMapResolvedFrame,
        in ctx: CGContext,
        palette: MarginThemePalette,
        isSelected: Bool = false
    ) {
        let swatch = MarginTokens.swatch(rf.frame.colorIndex)
        let path = CGPath(
            roundedRect: rf.worldRect,
            cornerWidth: MarginTokens.frameCornerRadius,
            cornerHeight: MarginTokens.frameCornerRadius,
            transform: nil
        )
        ctx.saveGState()
        let fillRGBA = swatch.base.withOpacity(palette.preset == .softGray ? 0.09 : (palette.isDark ? 0.075 : 0.055))
        ctx.setFillColor(fillRGBA.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        let strokeRGBA = isSelected
            ? palette.accent
            : (palette.isDark ? swatch.base.withOpacity(0.56) : swatch.cardHeader.withOpacity(0.48))
        ctx.setStrokeColor(strokeRGBA.cgColor)
        ctx.setLineWidth(isSelected ? MarginTokens.Stroke.selection : MarginTokens.Stroke.card)
        if !isSelected {
            ctx.setLineDash(phase: 0, lengths: [5.0, 3.5])
        }
        ctx.addPath(path)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()
    }

    public static func drawMindMapFrameHeaderPill(
        _ rf: MindMapResolvedFrame,
        in ctx: CGContext,
        palette: MarginThemePalette,
        cache: MindMapCardBitmapCache,
        isSelected: Bool = false
    ) {
        let swatch = MarginTokens.swatch(rf.frame.colorIndex)
        let strippedFrameTitle = ClozeMarkupProjection.strip(rf.frame.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText = strippedFrameTitle.isEmpty
            ? MarginMN4Strings.MindMap.summaryFrame
            : strippedFrameTitle
        let pillRect = rf.headerRect
        let pillRadius = MarginTokens.Radius.micro
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillRadius, cornerHeight: pillRadius, transform: nil)

        ctx.saveGState()
        ctx.setFillColor(palette.mindMapBackground.cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()

        ctx.setFillColor(resolvedHeaderFill(for: swatch, palette: palette).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()

        let border = isSelected ? palette.accent : resolvedCardBorder(for: swatch, palette: palette).withOpacity(0.88)
        ctx.setStrokeColor(border.cgColor)
        ctx.setLineWidth(isSelected ? MarginTokens.Stroke.selection : MarginTokens.Stroke.card)
        ctx.addPath(pillPath)
        ctx.strokePath()

        cache.drawSingleLineText(
            titleText,
            in: ctx,
            rect: pillRect.insetBy(dx: MarginTokens.Spacing.sm, dy: 2.0),
            font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .medium),
            color: palette.primaryText.nsColor
        )
        ctx.restoreGState()
    }

    // MARK: - 1:1 MarginNote 4 Parent Departure Port & Collapsed Circular Count Badge

    public static func collapsedPortBadgeWorldRect(
        for cardRect: CGRect,
        count: Int,
        layoutStyle: MindMapLayoutStyle
    ) -> CGRect {
        let label = "+\(max(1, count))"
        let h: CGFloat = 18.0
        let w: CGFloat = max(24.0, CGFloat(label.count) * 6.2 + 9.0)
        if layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - w * 0.5, y: cardRect.maxY + 5.0, width: w, height: h)
        } else {
            return CGRect(x: cardRect.maxX + 5.0, y: cardRect.midY - h * 0.5, width: w, height: h)
        }
    }

    public static func expandedBranchPortWorldRect(
        for cardRect: CGRect,
        layoutStyle: MindMapLayoutStyle
    ) -> CGRect {
        let d: CGFloat = 6.8
        if layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - d * 0.5, y: cardRect.maxY + 6.0, width: d, height: d)
        } else {
            return CGRect(x: cardRect.maxX + 6.5, y: cardRect.midY - d * 0.5, width: d, height: d)
        }
    }

    public static func branchDepartureWorldPoint(
        for cardRect: CGRect,
        layoutStyle: MindMapLayoutStyle
    ) -> CGPoint {
        let port = expandedBranchPortWorldRect(for: cardRect, layoutStyle: layoutStyle)
        if layoutStyle == .treeDown {
            return CGPoint(x: port.midX, y: port.maxY)
        } else {
            return CGPoint(x: port.maxX, y: port.midY)
        }
    }

    @inline(__always)
    public static func branchWireCGColor(colorIndex: Int, palette: MarginThemePalette) -> CGColor {
        let swatch = MarginTokens.swatch(colorIndex)
        let sourceHue = (palette.isDark && palette.preset == .softGray) ? swatch.base : swatch.branchWire
        return blendRGBA(
            sourceHue,
            palette.defaultBranchWire,
            weight: (palette.isDark && palette.preset == .softGray) ? 0.64 : 0.70,
            alpha: palette.isDark ? 0.88 : 0.84
        ).cgColor
    }

    public static func drawParentBranchPortBadge(
        for node: MindMapNode,
        cardRect: CGRect,
        visibleChildCount: Int,
        hiddenDescendantCount: Int,
        layoutStyle: MindMapLayoutStyle,
        in ctx: CGContext,
        palette: MarginThemePalette,
        cache: MindMapCardBitmapCache,
        drawText: Bool = true
    ) {
        let swatch = MarginTokens.swatch(node.colorIndex)
        let strokeColor = resolvedCardBorder(for: swatch, palette: palette).cgColor
        let wireColor = branchWireCGColor(colorIndex: node.colorIndex, palette: palette)

        if hiddenDescendantCount > 0 {
            let badgeRect = collapsedPortBadgeWorldRect(for: cardRect, count: hiddenDescendantCount, layoutStyle: layoutStyle)
            ctx.saveGState()
            ctx.setStrokeColor(wireColor)
            ctx.setLineWidth(1.35)
            ctx.setLineCap(.round)
            if layoutStyle == .treeDown {
                ctx.move(to: CGPoint(x: cardRect.midX, y: cardRect.maxY - 0.5))
                ctx.addLine(to: CGPoint(x: badgeRect.midX, y: badgeRect.minY))
            } else {
                ctx.move(to: CGPoint(x: cardRect.maxX - 0.5, y: cardRect.midY))
                ctx.addLine(to: CGPoint(x: badgeRect.minX, y: badgeRect.midY))
            }
            ctx.strokePath()

            let radius = badgeRect.height * 0.5
            let shadowSpec = MarginTokens.Elevation.card(isDark: palette.isDark)
            let shadowPath = CGPath(
                roundedRect: badgeRect.offsetBy(dx: shadowSpec.x, dy: shadowSpec.y),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            ctx.setFillColor(shadowSpec.color.cgColor)
            ctx.addPath(shadowPath)
            ctx.fillPath()

            let pillPath = CGPath(roundedRect: badgeRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.setFillColor(palette.cardElevatedBackground.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()

            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(MarginTokens.Stroke.card)
            ctx.addPath(pillPath)
            ctx.strokePath()

            if drawText {
                cache.drawSingleLineText(
                    "+\(hiddenDescendantCount)",
                    in: ctx,
                    rect: badgeRect.insetBy(dx: 2.0, dy: 2.0),
                    font: NSFont.monospacedDigitSystemFont(ofSize: MarginTokens.FontSize.microNumeric - 0.5, weight: .semibold),
                    color: palette.primaryText.nsColor,
                    alignment: .center
                )
            }
            ctx.restoreGState()
        } else if visibleChildCount > 0 && layoutStyle != .radial && layoutStyle != .freeform {
            let portRect = expandedBranchPortWorldRect(for: cardRect, layoutStyle: layoutStyle)
            ctx.saveGState()
            ctx.setStrokeColor(wireColor)
            ctx.setLineWidth(1.35)
            ctx.setLineCap(.round)
            if layoutStyle == .treeDown {
                ctx.move(to: CGPoint(x: cardRect.midX, y: cardRect.maxY - 0.5))
                ctx.addLine(to: CGPoint(x: portRect.midX, y: portRect.minY))
            } else {
                ctx.move(to: CGPoint(x: cardRect.maxX - 0.5, y: cardRect.midY))
                ctx.addLine(to: CGPoint(x: portRect.minX, y: portRect.midY))
            }
            ctx.strokePath()

            ctx.setFillColor(palette.cardBackground.cgColor)
            ctx.fillEllipse(in: portRect)
            ctx.setStrokeColor(wireColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: portRect)
            ctx.restoreGState()
        }
    }

    public static func drawFrameworkGroup(
        _ group: MindMapFrameworkGroup,
        in ctx: CGContext,
        palette: MarginThemePalette
    ) {
        let swatch = MarginTokens.swatch(group.colorIndex)
        ctx.saveGState()

        let top = group.braceTop
        let tip = group.braceTip
        let bot = group.braceBottom
        let midX = (tip.x + top.x) * 0.5

        let brace = CGMutablePath()
        brace.move(to: CGPoint(x: top.x + 3.5, y: top.y))
        brace.addCurve(
            to: tip,
            control1: CGPoint(x: midX, y: top.y),
            control2: CGPoint(x: midX + 2.0, y: tip.y)
        )
        brace.addCurve(
            to: CGPoint(x: bot.x + 3.5, y: bot.y),
            control1: CGPoint(x: midX + 2.0, y: tip.y),
            control2: CGPoint(x: midX, y: bot.y)
        )

        let braceColor = blendRGBA(
            swatch.branchWire,
            palette.defaultBranchWire,
            weight: 0.72,
            alpha: palette.isDark ? 0.88 : 0.85
        ).cgColor
        ctx.setStrokeColor(braceColor)
        ctx.setLineWidth(1.65)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(brace)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawBranchConnector(
        _ conn: MindMapRoutedConnector,
        in ctx: CGContext,
        palette: MarginThemePalette,
        isHighlighted: Bool = false,
        strokedOutline: CGPath? = nil
    ) {
        let wireColor: CGColor
        if isHighlighted {
            wireColor = palette.accent.cgColor
        } else {
            wireColor = branchWireCGColor(colorIndex: conn.colorIndex, palette: palette)
        }

        if let strokedOutline {
            ctx.saveGState()
            ctx.setFillColor(wireColor)
            ctx.addPath(strokedOutline)
            ctx.fillPath()
            ctx.restoreGState()
            return
        }

        ctx.saveGState()
        ctx.setStrokeColor(wireColor)
        let baseWidth = max(1.8, conn.lineWidth)
        ctx.setLineWidth(isHighlighted ? baseWidth + 0.65 : baseWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: conn.start)
        ctx.addCurve(to: conn.end, control1: conn.control1, control2: conn.control2)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawCrossLink(
        _ rl: MindMapResolvedCrossLink,
        in ctx: CGContext,
        palette: MarginThemePalette,
        cache: MindMapCardBitmapCache,
        showLabelPill: Bool = true,
        isSelected: Bool = false,
        isHovered: Bool = false
    ) {
        // Authentic MN4 CrossLink (`1.35pt` outward-arching Bezier + compact `10.5pt` `secondaryText` + `0.5pt` hairline pill)
        let baseStroke: MarginRGBA
        if rl.link.colorIndex == 9 || rl.link.colorIndex < 0 || rl.link.colorIndex >= MarginTokens.highlightPalette.count {
            baseStroke = palette.crossLinkAccent
        } else {
            baseStroke = MarginTokens.swatch(rl.link.colorIndex).branchWire
        }
        let strokeRGBA = (isSelected || isHovered)
            ? palette.accent
            : baseStroke.withOpacity(palette.isDark ? 0.90 : 0.88)
        let strokeColor = strokeRGBA.cgColor

        ctx.saveGState()
        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(isSelected ? MarginTokens.Stroke.selection : (isHovered ? 1.55 : 1.35))
        ctx.setLineCap(.round)
        if rl.link.style == .dashed {
            ctx.setLineDash(phase: 0, lengths: [5.0, 3.5])
        } else {
            ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.move(to: rl.start)
        ctx.addCurve(to: rl.end, control1: rl.control1, control2: rl.control2)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        if rl.link.style == .bidirectional {
            drawVectorArrowhead(in: ctx, tip: rl.start, from: rl.control1, color: strokeColor)
        } else {
            let anchorRect = CGRect(x: rl.start.x - 2.3, y: rl.start.y - 2.3, width: 4.6, height: 4.6)
            ctx.setFillColor(palette.cardBackground.cgColor)
            ctx.fillEllipse(in: anchorRect)
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: anchorRect)
        }
        drawVectorArrowhead(in: ctx, tip: rl.end, from: rl.control2, color: strokeColor)

        if showLabelPill {
            let pill = rl.labelPillRect
            let pillRadius = min(MarginTokens.Radius.control, pill.height * 0.5)
            let pillPath = CGPath(
                roundedRect: pill,
                cornerWidth: pillRadius,
                cornerHeight: pillRadius,
                transform: nil
            )
            ctx.setFillColor(palette.cardBackground.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()

            let pillBorder = isSelected
                ? palette.accent.cgColor
                : baseStroke.withOpacity(palette.isDark ? 0.62 : 0.52).cgColor
            ctx.setStrokeColor(pillBorder)
            ctx.setLineWidth(isSelected ? MarginTokens.Stroke.card : MarginTokens.Stroke.hairline)
            ctx.addPath(pillPath)
            ctx.strokePath()

            let rawLabel = ClozeMarkupProjection.strip(rl.link.label).trimmingCharacters(in: .whitespacesAndNewlines)
            if rawLabel.isEmpty {
                drawVectorChainLinkGlyph(
                    in: ctx,
                    center: CGPoint(x: pill.midX, y: pill.midY),
                    color: baseStroke.withOpacity(0.85).cgColor
                )
            } else {
                cache.drawSingleLineText(
                    rawLabel,
                    in: ctx,
                    rect: pill.insetBy(dx: MarginTokens.Spacing.xs, dy: 2.0),
                    font: NSFont.systemFont(ofSize: MarginTokens.FontSize.microNumeric, weight: .medium),
                    color: palette.secondaryText.nsColor,
                    alignment: .center
                )
            }
        }

        if isSelected {
            let handleRect = CGRect(x: rl.midPoint.x - 4.0, y: rl.midPoint.y - 17.0, width: 8.0, height: 8.0)
            ctx.setFillColor(palette.accent.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(palette.cardBackground.cgColor)
            ctx.setLineWidth(MarginTokens.Stroke.card)
            ctx.strokeEllipse(in: handleRect)
        }
        ctx.restoreGState()
    }

    // MARK: - Crisp CoreGraphics Vector Micro-Icons (Zero Emojis)

    public static func drawVectorArrowhead(in ctx: CGContext, tip: CGPoint, from prev: CGPoint, color: CGColor) {
        let angle = atan2(tip.y - prev.y, tip.x - prev.x)
        let len: CGFloat = 7.6
        let spread: CGFloat = .pi / 6.6
        let p1 = CGPoint(x: tip.x - cos(angle - spread) * len, y: tip.y - sin(angle - spread) * len)
        let p2 = CGPoint(x: tip.x - cos(angle + spread) * len, y: tip.y - sin(angle + spread) * len)

        let arrow = CGMutablePath()
        arrow.move(to: tip)
        arrow.addLine(to: p1)
        arrow.addLine(to: p2)
        arrow.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(arrow)
        ctx.fillPath()
    }

    public static func drawVectorSourceJumpGlyph(in ctx: CGContext, rect: CGRect, color: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.15)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let bx = rect.minX + 1.0
        let by = rect.minY + 2.0
        let bw = max(5.0, rect.width - 2.5)
        let bh = max(5.0, rect.height - 2.5)

        ctx.move(to: CGPoint(x: bx + bw * 0.55, y: by))
        ctx.addLine(to: CGPoint(x: bx, y: by))
        ctx.addLine(to: CGPoint(x: bx, y: by + bh))
        ctx.addLine(to: CGPoint(x: bx + bw, y: by + bh))
        ctx.addLine(to: CGPoint(x: bx + bw, y: by + bh * 0.45))

        let tip = CGPoint(x: rect.maxX - 0.8, y: rect.minY + 1.0)
        ctx.move(to: CGPoint(x: bx + bw * 0.38, y: by + bh * 0.62))
        ctx.addLine(to: tip)
        ctx.move(to: CGPoint(x: tip.x - 3.2, y: tip.y))
        ctx.addLine(to: tip)
        ctx.addLine(to: CGPoint(x: tip.x, y: tip.y + 3.2))
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawVectorChildMapGlyph(in ctx: CGContext, rect: CGRect, color: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(1.15)
        ctx.setLineCap(.round)

        let rootCenter = CGPoint(x: rect.minX + 2.5, y: rect.midY)
        let topChild = CGPoint(x: rect.maxX - 2.5, y: rect.minY + 2.8)
        let botChild = CGPoint(x: rect.maxX - 2.5, y: rect.maxY - 2.8)
        let midX = (rootCenter.x + topChild.x) * 0.5

        ctx.fillEllipse(in: CGRect(x: rootCenter.x - 1.5, y: rootCenter.y - 1.5, width: 3.0, height: 3.0))
        ctx.fillEllipse(in: CGRect(x: topChild.x - 1.3, y: topChild.y - 1.3, width: 2.6, height: 2.6))
        ctx.fillEllipse(in: CGRect(x: botChild.x - 1.3, y: botChild.y - 1.3, width: 2.6, height: 2.6))

        ctx.move(to: rootCenter)
        ctx.addLine(to: CGPoint(x: midX, y: rootCenter.y))
        ctx.move(to: CGPoint(x: midX, y: topChild.y))
        ctx.addLine(to: CGPoint(x: midX, y: botChild.y))
        ctx.move(to: CGPoint(x: midX, y: topChild.y))
        ctx.addLine(to: topChild)
        ctx.move(to: CGPoint(x: midX, y: botChild.y))
        ctx.addLine(to: botChild)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawVectorChainLinkGlyph(in ctx: CGContext, center: CGPoint, color: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.2)
        let leftLoop = CGRect(x: center.x - 5.2, y: center.y - 2.4, width: 6.2, height: 4.8)
        let rightLoop = CGRect(x: center.x - 1.0, y: center.y - 2.4, width: 6.2, height: 4.8)
        ctx.addPath(CGPath(roundedRect: leftLoop, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
        ctx.strokePath()
        ctx.addPath(CGPath(roundedRect: rightLoop, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawVectorCommentGlyph(in ctx: CGContext, rect: CGRect, color: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.1)
        ctx.setLineJoin(.round)
        let bubble = CGRect(x: rect.minX + 0.8, y: rect.minY + 1.0, width: rect.width - 1.6, height: rect.height - 3.0)
        ctx.addPath(CGPath(roundedRect: bubble, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawVectorImagePlaceholder(in ctx: CGContext, rect: CGRect, color: CGColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let iconW: CGFloat = min(22.0, rect.width * 0.3)
        let iconH: CGFloat = min(16.0, rect.height * 0.4)
        let box = CGRect(
            x: rect.midX - iconW * 0.5,
            y: rect.midY - iconH * 0.5,
            width: iconW,
            height: iconH
        )
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.strokePath()

        ctx.strokeEllipse(in: CGRect(x: box.minX + 3.2, y: box.minY + 3.0, width: 3.0, height: 3.0))
        ctx.move(to: CGPoint(x: box.minX + 2.2, y: box.maxY - 2.6))
        ctx.addLine(to: CGPoint(x: box.minX + iconW * 0.42, y: box.midY + 0.5))
        ctx.addLine(to: CGPoint(x: box.minX + iconW * 0.64, y: box.maxY - 3.8))
        ctx.addLine(to: CGPoint(x: box.maxX - 2.2, y: box.midY - 0.5))
        ctx.strokePath()
        ctx.restoreGState()
    }
}
