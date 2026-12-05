import Foundation
import PDFKit
import MarginCore

/// Ordered, full-width regions in the original PDF coordinate system. The
/// reader and exporters share one interpretation of overlapping folds.
public struct PDFReadingFoldLayout: Sendable {
    public struct Region: Sendable {
        public let rect: CGRect
        public let foldIDs: Set<UUID>
    }

    private struct Interval: Sendable {
        var from: Double
        var to: Double
        var ids: Set<UUID>
    }

    private var bands: [Int: [Interval]] = [:]

    public init(folds: [PDFReadingFold], pageCount: Int) {
        for fold in folds {
            for band in fold.bands where band.pageIndex >= 0 && band.pageIndex < pageCount
                && band.from >= 0 && band.to <= 1 && band.to > band.from {
                bands[band.pageIndex, default: []].append(.init(from: band.from, to: band.to, ids: [fold.id]))
            }
        }
    }

    var isEmpty: Bool { bands.isEmpty }
    func hasFolds(at index: Int) -> Bool { bands[index] != nil }

    public func regions(at index: Int, on page: PDFPage, onlyFoldID: UUID? = nil) -> [Region] {
        let crop = page.bounds(for: .cropBox)
        guard let all = bands[index] else { return [Region(rect: crop, foldIDs: [])] }
        let intervals = onlyFoldID.map { id in all.filter { $0.ids.contains(id) } } ?? all
        let media = page.bounds(for: .mediaBox)
        var merged: [Interval] = []
        for interval in intervals.sorted(by: { $0.from < $1.from }) {
            if let previous = merged.last, interval.from <= previous.to {
                merged[merged.count - 1].to = max(previous.to, interval.to)
                merged[merged.count - 1].ids.formUnion(interval.ids)
            } else {
                merged.append(interval)
            }
        }

        var regions: [Region] = []
        func append(from: Double, to: Double, ids: Set<UUID> = []) {
            let rect = Self.bandRect(in: media, rotation: page.rotation, from: from, to: to).intersection(crop)
            guard !rect.isNull, rect.width > 0, rect.height > 0 else { return }
            regions.append(Region(rect: rect, foldIDs: ids))
        }
        var top = 0.0
        for interval in merged {
            append(from: top, to: interval.from)
            append(from: interval.from, to: interval.to, ids: interval.ids)
            top = interval.to
        }
        append(from: top, to: 1)
        return regions
    }

    func hidingIDs(at index: Int, on page: PDFPage, intersecting rect: CGRect?) -> Set<UUID> {
        guard let intervals = bands[index] else { return [] }
        guard let rect else { return Set(intervals.flatMap(\.ids)) }
        let media = page.bounds(for: .mediaBox)
        return Set(intervals.filter {
            Self.bandRect(in: media, rotation: page.rotation, from: $0.from, to: $0.to).intersects(rect)
        }.flatMap(\.ids))
    }

    static func bandRect(in media: CGRect, rotation: Int, from: Double, to: Double) -> CGRect {
        let start = CGFloat(from)
        let end = CGFloat(to)
        switch (rotation % 360 + 360) % 360 {
        case 90:
            return CGRect(x: media.minX + start * media.width, y: media.minY,
                          width: (end - start) * media.width, height: media.height)
        case 180:
            return CGRect(x: media.minX, y: media.minY + start * media.height,
                          width: media.width, height: (end - start) * media.height)
        case 270:
            return CGRect(x: media.maxX - end * media.width, y: media.minY,
                          width: (end - start) * media.width, height: media.height)
        default:
            return CGRect(x: media.minX, y: media.maxY - end * media.height,
                          width: media.width, height: (end - start) * media.height)
        }
    }

    static func band(pageIndex: Int, media: CGRect, rotation: Int, rect: CGRect) -> PDFReadingFold.Band? {
        let clipped = rect.intersection(media)
        guard clipped.width > 1, clipped.height > 1 else { return nil }
        let limits: (CGFloat, CGFloat)
        switch (rotation % 360 + 360) % 360 {
        case 90: limits = ((clipped.minX - media.minX) / media.width, (clipped.maxX - media.minX) / media.width)
        case 180: limits = ((clipped.minY - media.minY) / media.height, (clipped.maxY - media.minY) / media.height)
        case 270: limits = ((media.maxX - clipped.maxX) / media.width, (media.maxX - clipped.minX) / media.width)
        default: limits = ((media.maxY - clipped.maxY) / media.height, (media.maxY - clipped.minY) / media.height)
        }
        return .init(pageIndex: pageIndex, from: limits.0, to: limits.1)
    }

}
