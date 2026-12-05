import AppKit
import PDFKit
import MarginCore

/// Positions count source pages from zero, with the fractional part measured from the displayed top.
/// A fold can contain separate spans after a virtual document's pages have been reordered.
struct ReaderPDFFoldSpan {
    let fold: PDFReadingFold
    let range: ClosedRange<Double>
    let limits: ClosedRange<Double>

    static func spans(of fold: PDFReadingFold, pageCount: Int) -> [Self] {
        let bands = fold.bands.sorted { ($0.pageIndex, $0.from) < ($1.pageIndex, $1.from) }
        var ranges: [ClosedRange<Double>] = []
        for band in bands where (0..<pageCount).contains(band.pageIndex) && band.from >= 0 && band.to <= 1 && band.from < band.to {
            let start = Double(band.pageIndex) + band.from
            let end = Double(band.pageIndex) + band.to
            if let last = ranges.last, start <= last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                ranges.append(start...end)
            }
        }
        return ranges.enumerated().map { i, range in
            let before = i == 0 ? 0 : ranges[i - 1].upperBound
            let after = i + 1 == ranges.count ? Double(pageCount) : ranges[i + 1].lowerBound
            return Self(fold: fold, range: range, limits: before...after)
        }
    }

    func boundedPosition(_ position: Double, start: Bool) -> Double {
        let minimum = PDFReadingFold.Band.minimumLength
        var value = min(limits.upperBound, max(limits.lowerBound, position))
        // Avoid producing an unpersistable sliver on either side of a page break.
        if start, ceil(value) - value < minimum { value = ceil(value) }
        if !start, value - floor(value) < minimum { value = floor(value) }
        if start { return max(limits.lowerBound, min(value, (range.upperBound - minimum).nextDown)) }
        return min(limits.upperBound, max(value, (range.lowerBound + minimum).nextUp))
    }

    func bands(movingStart start: Bool, to position: Double) -> [PDFReadingFold.Band] {
        let lower = start ? position : range.lowerBound
        let upper = start ? range.upperBound : position
        // Keep unedited bands byte-for-byte, including coordinates on inaccessible pages.
        let remaining = fold.bands.filter {
            Double($0.pageIndex) + $0.from < range.lowerBound || Double($0.pageIndex) + $0.to > range.upperBound
        }
        let replacement = (Int(floor(lower))..<Int(ceil(upper))).map { page in
            PDFReadingFold.Band(pageIndex: page, from: max(0, lower - Double(page)), to: min(1, upper - Double(page)))
        }
        return (remaining + replacement).sorted { ($0.pageIndex, $0.from) < ($1.pageIndex, $1.from) }
    }
}

@MainActor
final class ReaderPDFFoldEdges {
    private struct Handle {
        let span: Int
        let start: Bool
        let rect: CGRect
        var knob: CGRect { CGRect(x: rect.midX - 14, y: rect.midY - 4, width: 28, height: 8) }
    }

    private struct Drag {
        let handle: Handle
        let origin: CGPoint
        let offset: Double
        var position: Double
        var hasMoved = false
    }

    private var previews: [PDFReadingFold] = []
    private var pageCount = 0
    private var spans: [ReaderPDFFoldSpan] = []
    private var drag: Drag?
    private var tracking = false
    weak var overlay: NSView?

    func update(previews: [PDFReadingFold], pageCount: Int) {
        guard self.previews != previews || self.pageCount != pageCount else { return }
        self.previews = previews
        self.pageCount = pageCount
        spans = previews.flatMap { ReaderPDFFoldSpan.spans(of: $0, pageCount: pageCount) }
        drag = nil
        overlay?.needsDisplay = true
    }

    private func handles(on page: PDFPage, in view: PDFView) -> [Handle] {
        guard !spans.isEmpty, let index = view.readerPageIndex(for: page),
              view.readerFolds?.slot(for: page)?.isSource != false else { return [] }
        let media = view.readerMediaBox(for: page)
        let full = view.convert(media, from: page)
        let crop = view.convert(view.readerSourceCrop(for: page), from: page)
        let sourceCrop = view.readerFolds?.source.page(at: index).map { view.convert($0.bounds(for: .cropBox), from: page) } ?? crop
        guard full.height > 0, crop.width > 0, crop.height > 0 else { return [] }
        var result: [Handle] = []
        for (i, span) in spans.enumerated() {
            for start in [true, false] {
                let position = drag.flatMap { $0.handle.span == i && $0.handle.start == start ? $0.position : nil }
                    ?? (start ? span.range.lowerBound : span.range.upperBound)
                let pageIndex = start ? Int(floor(position)) : Int(ceil(position)) - 1
                guard pageIndex == index else { continue }
                let fraction = position - Double(index)
                let y = view.isFlipped ? full.minY + fraction * full.height : full.maxY - fraction * full.height
                let edgeY = max(sourceCrop.minY, min(y, sourceCrop.maxY))
                guard edgeY >= crop.minY - 0.1, edgeY <= crop.maxY + 0.1 else { continue }
                let h = min(12, crop.height)
                let center = min(crop.maxY - h / 2, max(crop.minY + h / 2, edgeY))
                result.append(.init(span: i, start: start, rect: CGRect(x: crop.minX, y: center - h / 2, width: crop.width, height: h)))
            }
        }
        return result
    }

    func draw(in view: PDFView, to context: CGContext) {
        guard !spans.isEmpty, let overlay else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(NSColor.controlAccentColor.cgColor)
        for handle in view.visiblePages.flatMap({ handles(on: $0, in: view) }) {
            let rect = overlay.convert(handle.rect, from: view)
            let knob = overlay.convert(handle.knob, from: view)
            context.fill(CGRect(x: rect.minX, y: rect.midY - 0.75, width: rect.width, height: 1.5))
            context.addPath(CGPath(roundedRect: knob, cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.fillPath()
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1)
            context.move(to: CGPoint(x: knob.midX - 6, y: knob.midY))
            context.addLine(to: CGPoint(x: knob.midX + 6, y: knob.midY))
            context.strokePath()
        }
    }

    private func handle(at point: CGPoint, in view: PDFView) -> Handle? {
        guard !spans.isEmpty, let page = view.page(for: point, nearest: false) else { return nil }
        return handles(on: page, in: view).filter { $0.rect.contains(point) }
            .min { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }
    }

    func contains(_ point: CGPoint, in view: PDFView) -> Bool { handle(at: point, in: view) != nil }

    private func sourcePosition(at point: CGPoint, in view: PDFView) -> Double? {
        guard let page = view.page(for: point, nearest: true), let index = view.readerPageIndex(for: page),
              view.readerFolds?.slot(for: page)?.isSource != false else { return nil }
        let media = view.convert(view.readerMediaBox(for: page), from: page)
        guard media.height > 0 else { return nil }
        let fromTop = view.isFlipped ? point.y - media.minY : media.maxY - point.y
        return Double(index) + min(1, max(0, fromTop / media.height))
    }

    func begin(at point: CGPoint, in view: PDFView) -> Bool {
        // A cancelled drag can lose its mouse-up when its window loses focus.
        tracking = false
        guard let handle = handle(at: point, in: view), let pointer = sourcePosition(at: point, in: view) else { return false }
        let span = spans[handle.span]
        let position = handle.start ? span.range.lowerBound : span.range.upperBound
        drag = .init(handle: handle, origin: point, offset: position - pointer, position: position)
        tracking = true
        return true
    }

    func move(with event: NSEvent, in view: PDFView) -> Bool {
        guard tracking else { return false }
        guard var drag else { return true }
        let point = view.convert(event.locationInWindow, from: nil)
        guard drag.hasMoved || hypot(point.x - drag.origin.x, point.y - drag.origin.y) >= 2 else { return true }
        drag.hasMoved = true
        if event.type == .leftMouseDragged {
            _ = view.documentView?.autoscroll(with: event)
        }
        guard let pointer = sourcePosition(at: point, in: view) else { return true }
        let span = spans[drag.handle.span]
        let position = span.boundedPosition(pointer + drag.offset, start: drag.handle.start)
        guard abs(drag.position - position) > 0.000001 else { return true }
        drag.position = position
        self.drag = drag
        overlay?.needsDisplay = true
        return true
    }

    func end(with event: NSEvent, in view: PDFView, commit: (PDFReadingFold, [PDFReadingFold.Band]) -> Void) -> Bool {
        guard tracking else { return false }
        _ = move(with: event, in: view)
        tracking = false
        guard let drag else { return true }
        self.drag = nil
        let span = spans[drag.handle.span]
        if abs(drag.position - (drag.handle.start ? span.range.lowerBound : span.range.upperBound)) > 0.000001 {
            commit(span.fold, span.bands(movingStart: drag.handle.start, to: drag.position))
        }
        overlay?.needsDisplay = true
        return true
    }

    @discardableResult
    func cancel() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        overlay?.needsDisplay = true
        return true
    }
}
