import AppKit
import CoreText
import PDFKit
import MarginCore
import ReaderEngine

/// Translates the reader's top-down paper layout into a single upright PDF page.
/// Each source slice keeps its own translation when paper is inserted between lines.
struct ExtendedPDFExportPage {
    private struct Slice {
        let source: CGRect
        let upright: CGRect
        let output: CGRect
        let fromOriginal: CGAffineTransform
    }

    let size: CGSize
    private let slices: [Slice]
    private let papers: [(note: PDFExtendedNote, rect: CGRect)]

    init(plan: PDFExtendedPagePlan, page: PDFPage, notes: [PDFExtendedNote]) {
        size = plan.size
        let height = plan.size.height
        func output(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        }
        let upright = page.transform(for: .mediaBox)
        slices = plan.slices.map { slice in
            let raw = slice.sourceRect.applying(upright).standardized
            let dest = output(slice.frame)
            let shift = CGAffineTransform(translationX: dest.minX - raw.minX, y: dest.minY - raw.minY)
            return Slice(source: slice.sourceRect, upright: raw, output: dest, fromOriginal: upright.concatenating(shift))
        }
        let byID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        papers = plan.placements.compactMap { item in
            guard var note = byID[item.noteID] else { return nil }
            note.mode = item.mode
            return (note, output(item.frame))
        }
    }

    func outputRects(for original: CGRect) -> [CGRect] {
        slices.compactMap { slice in
            let part = original.intersection(slice.source)
            return part.isEmpty || part.isNull ? nil : part.applying(slice.fromOriginal).standardized
        }
    }

    /// A context drawing into a bitmap can clip the original source directly.
    func drawBitmap(_ page: PDFPage, context: CGContext) {
        let clip = context.boundingBoxOfClipPath
        for slice in slices where clip.intersects(slice.output) {
            context.saveGState()
            context.clip(to: slice.output)
            context.translateBy(x: slice.output.minX - slice.upright.minX, y: slice.output.minY - slice.upright.minY)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        }
        for (note, rect) in papers where clip.intersects(rect) {
            PDFExtendedNoteRenderer.draw(note, in: rect, context: context)
        }
    }

    func drawPDF(_ page: PDFPage, context: CGContext, scale: CGFloat, editable: Bool = false) throws {
        if slices.count == 1, let slice = slices.first, slice.source == page.bounds(for: .mediaBox) {
            context.saveGState()
            context.translateBy(x: slice.output.minX - slice.upright.minX, y: slice.output.minY - slice.upright.minY)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        } else {
            // Replaying a clipped PDF text stream leaks hidden words and duplicates
            // search hits. Draw its visible strips and carry over the retained text once.
            for slice in slices {
                let width = try FoldedPDFExporter.pixelLength(slice.upright.width, scale: scale)
                try FoldedPDFExporter.renderStrips(page: page, slice: slice.upright, canvasWidth: width, scale: scale) { bitmap, row, rows in
                    guard let image = bitmap.makeImage() else { throw AnnotatedPDFExportError.contextCreationFailed("PDF strip") }
                    let unit = slice.output.height / CGFloat(rows)
                    context.draw(image, in: CGRect(x: slice.output.minX, y: slice.output.maxY - CGFloat(row + bitmap.height) * unit,
                                                   width: slice.output.width, height: CGFloat(bitmap.height) * unit))
                }
            }
            try writeSearchableText(from: page, to: context)
        }
        for (note, rect) in papers {
            PDFExtendedNoteRenderer.draw(note, in: rect, context: context, includingEditableContent: !editable)
        }
    }

    private func writeSearchableText(from page: PDFPage, to context: CGContext) throws {
        guard let source = page.string as NSString?,
              let selection = page.selection(for: page.bounds(for: .cropBox)) else { return }
        func write(_ text: String, bounds: CGRect, on slice: Slice) {
            guard !text.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            guard width > 0, ascent + descent > 0 else { return }
            context.saveGState()
            context.concatenate(slice.fromOriginal)
            context.translateBy(x: bounds.minX, y: bounds.minY)
            context.scaleBy(x: bounds.width / width, y: bounds.height / (ascent + descent))
            context.textMatrix = .identity
            context.setTextDrawingMode(.invisible)
            context.textPosition = CGPoint(x: 0, y: descent)
            CTLineDraw(line, context)
            context.restoreGState()
        }
        for line in selection.selectionsByLine() {
            try Task.checkCancellation()
            let bounds = line.bounds(for: page)
            if let covering = slices.first(where: { $0.source.contains(bounds) }) {
                write(line.string ?? "", bounds: bounds, on: covering)
                continue
            }
            // A fold or insert can cut a line. Group only fully retained, contiguous
            // characters by their output slice, including composed Unicode characters.
            for i in 0..<line.numberOfTextRanges(on: page) {
                let range = line.range(at: i, on: page)
                guard range.location != NSNotFound, NSMaxRange(range) <= source.length else { continue }
                var j = range.location, run = "", rect = CGRect.null, owner: Int?
                func finish() {
                    if let owner { write(run, bounds: rect, on: slices[owner]) }
                    run = ""; rect = .null
                }
                while j < NSMaxRange(range) {
                    let cluster = source.rangeOfComposedCharacterSequence(at: j)
                    let glyph = page.characterBounds(at: j)
                    let pieces = slices.enumerated().compactMap { index, slice -> (Int, CGFloat)? in
                        let retained = glyph.intersection(slice.source)
                        return retained.isNull ? nil : (index, retained.width * retained.height)
                    }
                    let area = glyph.width * glyph.height
                    let next = area > 0 && pieces.reduce(0, { $0 + $1.1 }) >= area * 0.999
                        ? pieces.max(by: { $0.1 < $1.1 })?.0 : nil
                    if next != owner { finish(); owner = next }
                    if next != nil { run += source.substring(with: cluster); rect = rect.union(glyph) }
                    j = NSMaxRange(cluster)
                }
                finish()
            }
        }
    }

    /// Source annotations live on a PDFPage copy owned by this export.
    func makePDFPage(from source: PDFPage, editable: Bool) throws -> PDFPage {
        var bounds = CGRect(origin: .zero, size: size)
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes),
              let ctx = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
            throw AnnotatedPDFExportError.contextCreationFailed("Extended note paper")
        }
        let show = source.displaysAnnotations
        defer { source.displaysAnnotations = show }
        if editable { source.displaysAnnotations = false }
        ctx.beginPDFPage(nil)
        do { try drawPDF(source, context: ctx, scale: 2, editable: editable) }
        catch { ctx.endPDFPage(); ctx.closePDF(); throw error }
        ctx.endPDFPage(); ctx.closePDF()
        guard let page = PDFDocument(data: bytes as Data)?.page(at: 0) else { throw AnnotatedPDFExportError.unreadablePage(1) }
        if editable {
            for annotation in source.annotations { copyAnnotation(annotation, to: page) }
            for (note, rect) in papers where note.mode != .collapsed { addNoteAnnotations(note, rect: rect, to: page) }
        } else {
            // Links do not have a painted equivalent, including when the page is flattened.
            for annotation in source.annotations where annotation.type == "Link" { copyAnnotation(annotation, to: page) }
        }
        return page
    }

    private func copyAnnotation(_ annotation: PDFAnnotation, to page: PDFPage) {
        let old = annotation.bounds
        let intersecting = slices.filter { $0.source.intersects(old) }
        if annotation.type == "Ink", let paths = annotation.paths {
            for slice in intersecting {
                var runs: [[CGPoint]] = []
                for path in paths {
                    let flat = path.flattened
                    var previous: CGPoint?
                    var startOfPath: CGPoint?
                    var elementPoints = [NSPoint](repeating: .zero, count: 3)
                    for i in 0..<flat.elementCount {
                        let kind = flat.element(at: i, associatedPoints: &elementPoints)
                        let p = elementPoints[0]
                        let next = kind == .closePath ? startOfPath : CGPoint(x: p.x + old.minX, y: p.y + old.minY)
                        if kind == .moveTo { startOfPath = next }
                        if kind != .moveTo, let next, let previous, let (a, b) = Self.clipLine(previous, next, to: slice.source) {
                            let start = a.applying(slice.fromOriginal), end = b.applying(slice.fromOriginal)
                            if runs.last?.last == start { runs[runs.count-1].append(end) }
                            else { runs.append([start,end]) }
                        }
                        previous = kind == .closePath ? nil : next
                    }
                }
                if let copy = Self.ink(runs, color: annotation.color, width: annotation.border?.lineWidth ?? 1) {
                    copy.contents = annotation.contents
                    copy.userName = annotation.userName
                    page.addAnnotation(copy)
                }
            }
            return
        }
        let markup = ["Highlight", "Underline", "StrikeOut", "Link", "Square", "Line"].contains(annotation.type ?? "")
        let kept = markup ? intersecting : Array(intersecting.sorted {
            let a = old.intersection($0.source), b = old.intersection($1.source)
            return a.width * a.height > b.width * b.height
        }.prefix(1))
        for slice in kept {
            guard let copy = annotation.copy() as? PDFAnnotation else { continue }
            let rect = old.intersection(slice.source).applying(slice.fromOriginal).standardized
            guard !rect.isEmpty else { continue }
            copy.bounds = rect
            if let quad = annotation.quadrilateralPoints, !quad.isEmpty {
                copy.quadrilateralPoints = quad.map { value in
                    let p = value.pointValue
                    let fixed = CGPoint(x: min(slice.source.maxX,max(slice.source.minX,old.minX+p.x)),
                                        y: min(slice.source.maxY,max(slice.source.minY,old.minY+p.y))).applying(slice.fromOriginal)
                    return NSValue(point: CGPoint(x: fixed.x - rect.minX, y: fixed.y - rect.minY))
                }
            }
            if annotation.type == "Line" {
                let a = annotation.startPoint, b = annotation.endPoint
                if let (p,q) = Self.clipLine(CGPoint(x:old.minX+a.x,y:old.minY+a.y), CGPoint(x:old.minX+b.x,y:old.minY+b.y), to: slice.source) {
                    let u = p.applying(slice.fromOriginal), v = q.applying(slice.fromOriginal)
                    copy.startPoint = CGPoint(x:u.x-rect.minX,y:u.y-rect.minY)
                    copy.endPoint = CGPoint(x:v.x-rect.minX,y:v.y-rect.minY)
                }
            }
            page.addAnnotation(copy)
        }
    }

    private static func clipLine(_ a: CGPoint, _ b: CGPoint, to rect: CGRect) -> (CGPoint,CGPoint)? {
        let dx = b.x - a.x, dy = b.y - a.y
        var lo: CGFloat = 0, hi: CGFloat = 1
        for (p, q) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x), (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
            if p == 0 {
                if q < 0 { return nil }
                continue
            }
            if p < 0 { lo = max(lo, q / p) } else { hi = min(hi, q / p) }
            if lo > hi { return nil }
        }
        return (CGPoint(x: a.x + lo * dx, y: a.y + lo * dy), CGPoint(x: a.x + hi * dx, y: a.y + hi * dy))
    }

    private static func ink(_ runs: [[CGPoint]], color: NSColor, width: CGFloat) -> PDFAnnotation? {
        let points = runs.flatMap { $0 }
        guard let first = points.first else { return nil }
        var bounds = CGRect(origin: first, size: .zero)
        for p in points { bounds = bounds.union(CGRect(origin: p, size: .zero)) }
        bounds = bounds.insetBy(dx: -max(1,width), dy: -max(1,width))
        let ann = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        ann.color = color
        let border = PDFBorder()
        border.lineWidth = width
        ann.border = border
        for run in runs {
            guard let first = run.first else { continue }
            let path = NSBezierPath()
            path.move(to: CGPoint(x:first.x-bounds.minX,y:first.y-bounds.minY))
            for p in run.dropFirst() { path.line(to: CGPoint(x:p.x-bounds.minX,y:p.y-bounds.minY)) }
            ann.add(path)
        }
        return ann
    }

    private func addNoteAnnotations(_ note: PDFExtendedNote, rect: CGRect, to page: PDFPage) {
        let frames = PDFExtendedNoteRenderer.blockFrames(of: note, width: rect.width)
        for block in note.blocks where block.kind == .plainText || block.kind == .markdown {
            guard let local = frames[block.id] else { continue }
            let bounds = CGRect(x:rect.minX + local.minX, y:rect.maxY - local.maxY, width:local.width, height:local.height)
            let ann = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
            ann.contents = block.content
            ann.font = NSFont(name: "Helvetica Neue", size: 13)
            ann.fontColor = NSColor(srgbRed: 0.14, green: 0.18, blue: 0.20, alpha: 1)
            ann.color = .clear
            ann.userName = "Aexus MarginReader"
            page.addAnnotation(ann)
        }
        let scale = PDFExtendedNoteRenderer.inkScale(of: note, width: rect.width)
        for stroke in note.strokes {
            let points = stroke.points.map { CGPoint(x: rect.minX + $0.x * scale, y: rect.maxY - $0.y * scale) }
            let color = MarginTokens.swatch(stroke.colorIndex).cardHeader.nsColor
            if points.count == 1, let p = points.first {
                let r = stroke.width * scale / 2
                let dot = PDFAnnotation(bounds: CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r), forType:.circle, withProperties:nil)
                dot.interiorColor = color; dot.color = color; page.addAnnotation(dot)
            } else if let ann = Self.ink([points], color: color, width: stroke.width * scale) {
                ann.userName = "Aexus MarginReader"; page.addAnnotation(ann)
            }
        }
    }
}
