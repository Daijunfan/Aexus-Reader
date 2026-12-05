import Foundation
import PDFKit
import MarginCore

/// Source rectangles use original, unrotated PDF coordinates. Output rectangles
/// use upright points measured from the composed page's top left.
public struct PDFExtendedPagePlan: Sendable {
    public struct Slice: Sendable {
        public let sourceRect: CGRect
        public let frame: CGRect
    }
    public struct Placement: Sendable {
        public let noteID: String
        public let mode: PDFExtendedNote.Mode
        public let frame: CGRect
    }
    enum Content: Sendable { case source(CGRect), fold(Set<UUID>), paper }
    struct Segment: Sendable { let content: Content; let frame: CGRect }
    public let size: CGSize
    public let slices: [Slice]
    public let placements: [Placement]
    let segments: [Segment]
    let marginWidth: CGFloat

    public init(page: PDFPage, pageIndex: Int, folds: PDFReadingFoldLayout, notes: [PDFExtendedNote],
                onlyFoldID: UUID? = nil, foldMarkerHeight: CGFloat = 0,
                placement: PDFExtendedNotePlacement = .init()) {
        let crop = page.bounds(for: .cropBox)
        let media = page.bounds(for: .mediaBox)
        let rotation = page.rotation
        let upright = Self.upright(crop, in: crop, rotation: rotation)
        let regions = folds.regions(at: pageIndex, on: page, onlyFoldID: onlyFoldID)
        let rows = regions.map { Self.upright($0.rect, in: crop, rotation: rotation) }
        let included = regions.map { region in onlyFoldID.map { region.foldIDs.contains($0) } ?? region.foldIDs.isEmpty }
        var byRegion: [Int: [(note: PDFExtendedNote, y: CGFloat)]] = [:]
        for note in notes where note.pageIndex == pageIndex {
            let anchor = CGRect(x: media.minX + note.anchor.x * media.width,
                                y: media.minY + note.anchor.y * media.height, width: 0, height: 0)
            let y = min(upright.height, max(0, Self.upright(anchor, in: crop, rotation: rotation).minY))
            if let i = rows.indices.first(where: { included[$0] && y >= rows[$0].minY - 0.00001 && y <= rows[$0].maxY + 0.00001 }) {
                byRegion[i, default: []].append((note, y))
            }
        }
        let hasMargin = placement.opensMargin || byRegion.values.contains { $0.contains { $0.note.mode == .margin } }
        marginWidth = hasMargin ? placement.width(for: upright.width) : 0
        let width = upright.width + marginWidth
        var ordered: [Segment] = [], source: [Slice] = [], paper: [Placement] = []
        var margins: [(id: String, y: CGFloat, height: CGFloat)] = []
        var cursor: CGFloat = 0
        func append(_ content: Content, height: CGFloat) {
            guard height > 0.00001 else { return }
            let frame = CGRect(x: 0, y: cursor, width: width, height: height)
            ordered.append(Segment(content: content, frame: frame))
            if case let .source(rect) = content {
                source.append(Slice(sourceRect: rect, frame: CGRect(x: 0, y: cursor, width: upright.width, height: height)))
            }
            cursor += height
        }
        func sourceSpan(_ from: CGFloat, _ to: CGFloat) {
            guard to > from, upright.height > 0 else { return }
            let rect = PDFReadingFoldLayout.bandRect(in: crop, rotation: rotation, from: from / upright.height, to: to / upright.height)
            append(.source(rect), height: to - from)
        }
        for i in regions.indices {
            guard included[i] else {
                if onlyFoldID == nil { append(.fold(regions[i].foldIDs), height: foldMarkerHeight) }
                continue
            }
            var top = rows[i].minY
            // Preserve store order for notes inserted at precisely the same anchor.
            let entries = (byRegion[i] ?? []).enumerated().sorted { ($0.element.y, $0.offset) < ($1.element.y, $1.offset) }
            for (_, entry) in entries {
                var note = entry.note
                let y = entry.y
                note.mode = placement.displayMode(for: note.mode)
                if note.mode == .margin {
                    margins.append((note.id, cursor + y - top, PDFExtendedNoteRenderer.height(of: note, width: marginWidth)))
                } else {
                    sourceSpan(top, y)
                    top = y
                    let height = note.mode == .collapsed ? 26 : PDFExtendedNoteRenderer.height(of: note, width: upright.width)
                    paper.append(.init(noteID: note.id, mode: note.mode, frame: CGRect(x: 0, y: cursor, width: upright.width, height: height)))
                    append(.paper, height: height)
                }
            }
            sourceSpan(top, rows[i].maxY)
        }
        if !margins.isEmpty {
            let gap: CGFloat = 6
            var remaining = margins.reduce(-gap) { $0 + $1.height + gap }
            let height = max(cursor, remaining)
            var next: CGFloat = 0
            for margin in margins {
                let y = max(next, min(margin.y, height - remaining))
                paper.append(.init(noteID: margin.id, mode: .margin, frame: CGRect(x: upright.width, y: y, width: marginWidth, height: margin.height)))
                next = y + margin.height + gap
                remaining -= margin.height + gap
            }
            append(.paper, height: height - cursor)
        }
        size = .init(width: width, height: cursor)
        segments = ordered
        slices = source
        placements = paper
    }

    public static func upright(_ rect: CGRect, in crop: CGRect, rotation: Int) -> CGRect {
        switch (rotation % 360 + 360) % 360 {
        case 90: return CGRect(x: rect.minY - crop.minY, y: rect.minX - crop.minX, width: rect.height, height: rect.width)
        case 180: return CGRect(x: crop.maxX - rect.maxX, y: rect.minY - crop.minY, width: rect.width, height: rect.height)
        case 270: return CGRect(x: crop.maxY - rect.maxY, y: crop.maxX - rect.maxX, width: rect.height, height: rect.width)
        default: return CGRect(x: rect.minX - crop.minX, y: crop.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
    }

    static func extendingRight(_ rect: CGRect, by width: CGFloat, rotation: Int) -> CGRect {
        switch (rotation % 360 + 360) % 360 {
        case 90: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + width)
        case 180: return CGRect(x: rect.minX - width, y: rect.minY, width: rect.width + width, height: rect.height)
        case 270: return CGRect(x: rect.minX, y: rect.minY - width, width: rect.width, height: rect.height + width)
        default: return CGRect(x: rect.minX, y: rect.minY, width: rect.width + width, height: rect.height)
        }
    }
}
