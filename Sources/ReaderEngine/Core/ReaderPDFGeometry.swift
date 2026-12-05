import CoreGraphics
import PDFKit
import MarginCore

/// Geometry is kept independent of PDFKit so malformed source rectangles cannot
/// produce a nonfinite PDFDestination, and rotated note zones share crop geometry.
enum ReaderPDFGeometry {
    struct MarginZone: Equatable {
        let rect: CGRect
        let separatorStart: CGPoint
        let separatorEnd: CGPoint
    }

    static func isUsable(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }

    static func marginZones(in bounds: CGRect, margins: PageMarginExpansion, inset: CGFloat = 8) -> [MarginZone] {
        guard isUsable(bounds) else { return [] }
        func amount(_ value: CGFloat, limit: CGFloat) -> CGFloat {
            value.isFinite ? min(limit, max(0, value)) : 0
        }
        let left = amount(margins.left, limit: bounds.width)
        let right = amount(margins.right, limit: bounds.width)
        let top = amount(margins.top, limit: bounds.height)
        let bottom = amount(margins.bottom, limit: bounds.height)
        let dx = min(max(0, inset), bounds.width / 3)
        let dy = min(max(0, inset), bounds.height / 3)
        var zones: [MarginZone] = []
        if right > 1 {
            let x = bounds.maxX - right
            zones.append(MarginZone(rect: CGRect(x: x, y: bounds.minY, width: right, height: bounds.height),
                                    separatorStart: CGPoint(x: x, y: bounds.minY + dy),
                                    separatorEnd: CGPoint(x: x, y: bounds.maxY - dy)))
        }
        if left > 1 {
            let x = bounds.minX + left
            zones.append(MarginZone(rect: CGRect(x: bounds.minX, y: bounds.minY, width: left, height: bounds.height),
                                    separatorStart: CGPoint(x: x, y: bounds.minY + dy),
                                    separatorEnd: CGPoint(x: x, y: bounds.maxY - dy)))
        }
        if top > 1 {
            let y = bounds.maxY - top
            zones.append(MarginZone(rect: CGRect(x: bounds.minX, y: y, width: bounds.width, height: top),
                                    separatorStart: CGPoint(x: bounds.minX + dx, y: y),
                                    separatorEnd: CGPoint(x: bounds.maxX - dx, y: y)))
        }
        if bottom > 1 {
            let y = bounds.minY + bottom
            zones.append(MarginZone(rect: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bottom),
                                    separatorStart: CGPoint(x: bounds.minX + dx, y: y),
                                    separatorEnd: CGPoint(x: bounds.maxX - dx, y: y)))
        }
        return zones
    }

    static func resolvedHighlight(_ source: CodableRect, mediaBounds: CGRect) -> CGRect? {
        guard source.x.isFinite, source.y.isFinite, source.width.isFinite, source.height.isFinite,
              source.width > 0, source.height > 0 else { return nil }
        if source.isNormalized {
            guard isUsable(mediaBounds) else { return nil }
            let right = source.x + source.width
            let top = source.y + source.height
            guard right.isFinite, top.isFinite else { return nil }
            let leftFraction = min(1, max(0, source.x))
            let bottomFraction = min(1, max(0, source.y))
            let rightFraction = min(1, max(0, right))
            let topFraction = min(1, max(0, top))
            guard rightFraction > leftFraction, topFraction > bottomFraction else { return nil }
            let rect = CGRect(x: mediaBounds.minX + leftFraction * mediaBounds.width,
                              y: mediaBounds.minY + bottomFraction * mediaBounds.height,
                              width: (rightFraction - leftFraction) * mediaBounds.width,
                              height: (topFraction - bottomFraction) * mediaBounds.height)
            return isUsable(rect) ? rect : nil
        }
        let rect = source.cgRect
        return isUsable(rect) ? rect : nil
    }

    /// Splits stored PDF `.text` highlight rects into tight per-line glyph rects via
    /// `PDFPage.selection(for:)?.selectionsByLine()` so highlights hug text cleanly instead
    /// of stretching past line ends as oversized rectangles. Falls back to the raw rect
    /// for non-text excerpts or scanned pages without a text layer.
    @MainActor
    static func tightPerLineRects(
        for rects: [CodableRect],
        on page: PDFPage?,
        kind: ExcerptKind,
        mediaBounds: CGRect
    ) -> [CGRect] {
        var resolved: [CGRect] = []
        resolved.reserveCapacity(rects.count)
        for source in rects {
            guard let pdfRect = resolvedHighlight(source, mediaBounds: mediaBounds) else { continue }
            guard kind == .text, let page else {
                resolved.append(pdfRect)
                continue
            }
            if let selection = page.selection(for: pdfRect) {
                let lines = selection.selectionsByLine()
                let candidates = lines.isEmpty ? [selection] : lines
                let toleranceRect = pdfRect.insetBy(dx: -2.0, dy: -2.0)
                var refinedLines: [CGRect] = []
                refinedLines.reserveCapacity(candidates.count)
                for line in candidates {
                    let lineBounds = line.bounds(for: page)
                    guard isUsable(lineBounds), lineBounds.intersects(toleranceRect) else { continue }
                    let clipped = lineBounds.intersection(toleranceRect)
                    if isUsable(clipped) && clipped.width > 1.0 && clipped.height > 1.0 {
                        refinedLines.append(clipped)
                    }
                }
                if !refinedLines.isEmpty {
                    resolved.append(contentsOf: refinedLines)
                    continue
                }
            }
            resolved.append(pdfRect)
        }
        return resolved
    }

    static func focusRect(_ proposed: CGRect?, within bounds: CGRect) -> CGRect? {
        guard isUsable(bounds) else { return nil }
        if let proposed, isUsable(proposed) {
            let clipped = proposed.intersection(bounds)
            if isUsable(clipped) { return clipped }
        }
        return CGRect(x: bounds.minX + bounds.width * 0.12,
                      y: bounds.midY - min(24, bounds.height * 0.1),
                      width: bounds.width * 0.76,
                      height: min(48, bounds.height * 0.2))
    }

    static func destination(for focus: CGRect, within bounds: CGRect) -> CGPoint {
        CGPoint(x: min(bounds.maxX, max(bounds.minX, focus.minX - 36)),
                y: min(bounds.maxY, max(bounds.minY, focus.maxY + 96)))
    }
}
