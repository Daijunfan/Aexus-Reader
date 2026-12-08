import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import MindMapCore

// Immutable preview data is generated from the same workbook, layout and
// structure geometry used by the editor. Never recycle its UUIDs when a user
// creates a document: makeWorkbook() is called again at the point of selection.
struct GalleryEquation {
    let layout: MathLayout
    let path: CGPath
}

struct GalleryNode {
    let topic: Topic
    let frame: CGRect
    let depth: Int
    let branch: Int
    let number: String
    let equation: GalleryEquation?
}

struct GallerySheet {
    let sheet: Sheet
    let layout: LayoutResult
    let scene: StructureScene
    let nodes: [GalleryNode]
    let lookup: [UUID: GalleryNode]
    let annotations: AnnotationPlacements
    let boundaryBounds: [UUID: CGRect]
    let summaryBounds: [UUID: CGRect]
    let taskProgress: [UUID: Int]
    let bounds: CGRect
    let palette: ThemePalette
    let markerIDs: [String]
    let images: [UUID: CGImage]

    init(_ sheet: Sheet) {
        self.sheet = sheet
        let layout = MindLayout.compute(sheet)
        let scene = StructureGeometry.compute(sheet, layout: layout)
        let annotations = AnnotationLayout.compute(sheet, layout: layout)
        self.layout = layout
        self.scene = scene
        self.annotations = annotations
        self.palette = ThemePalette.lookup(sheet.theme)
        var pending: [(Topic, Int, Int, String)] = sheet.floating.enumerated().reversed().map {
            ($0.element, 0, $0.offset + 1, "")
        }
        pending.append((sheet.root, 0, 0, ""))
        var items: [GalleryNode] = []
        var ordered: [Topic] = []
        var seen = Set<UUID>()
        var equations: [String: [CGFloat: GalleryEquation]] = [:]
        while let (topic, depth, branch, number) = pending.popLast() {
            guard seen.insert(topic.id).inserted else { continue }
            ordered.append(topic)
            // Task rollup includes hidden descendants, but only layout frames
            // become drawable nodes or contribute to visible group envelopes.
            for (index, child) in topic.children.enumerated().reversed() {
                let childNumber = sheet.options.numbering
                    ? (number.isEmpty ? String(index + 1) : number + "." + String(index + 1)) : ""
                pending.append((child, depth + 1, depth == 0 ? index : branch, childNumber))
            }
            guard let frame = layout.frames[topic.id], !frame.isEmpty, !frame.isInfinite else { continue }
            let equation: GalleryEquation?
            if let source = topic.equation, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let requested = topic.style.fontSize ?? (topic.id == sheet.root.id ? 22 : 15)
                let fontSize = CGFloat(requested.isFinite ? min(144, max(8, requested)) : 15)
                let cached: GalleryEquation
                if let existing = equations[source]?[fontSize] {
                    cached = existing
                } else {
                    let math = MathTypesetter.layout(source, fontSize: fontSize)
                    cached = GalleryEquation(layout: math, path: MathTypesetter.path(math))
                    equations[source, default: [:]][fontSize] = cached
                }
                equation = cached.layout.isEmpty ? nil : cached
            } else { equation = nil }
            items.append(GalleryNode(topic: topic, frame: frame, depth: depth, branch: branch,
                                     number: number, equation: equation))
        }
        self.nodes = items
        self.lookup = Dictionary(items.map { ($0.topic.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.markerIDs = Array(Set(items.flatMap { Array($0.topic.markers.prefix(8)) })).sorted()

        // Decode visible media once for this immutable preview. Share repeated
        // sources and scale the pixel budget across image-heavy maps; drawing,
        // hover and magnification never decode the original attachments again.
        let mediaNodes = items.filter { $0.topic.image != nil }
        let maximumImagePixels = Int(min(512, max(1, sqrt(524_288 / Double(max(1, mediaNodes.count))))))
        var decodedImages: [Data: CGImage] = [:]
        var images: [UUID: CGImage] = [:]
        for node in mediaNodes {
            guard let data = node.topic.image else { continue }
            if let cached = decodedImages[data] {
                images[node.topic.id] = cached
                continue
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumImagePixels
                  ] as CFDictionary) else { continue }
            decodedImages[data] = image
            images[node.topic.id] = image
        }
        self.images = images

        // One reverse visible traversal serves every boundary and summary.
        // Drawing must never flatten each annotated subtree again.
        var envelopes: [UUID: CGRect] = [:]
        envelopes.reserveCapacity(items.count)
        for node in items.reversed() {
            var rect = node.frame
            if !node.topic.collapsed {
                for child in node.topic.children {
                    if let childRect = envelopes[child.id] { rect = rect.union(childRect) }
                }
            }
            envelopes[node.topic.id] = rect
        }
        func groupBounds(_ ids: [UUID]) -> CGRect {
            ids.reduce(CGRect.null) { rect, id in
                envelopes[id].map { rect.union($0) } ?? rect
            }
        }
        let boundaryBounds = Dictionary(sheet.boundaries.map { ($0.id, groupBounds($0.topics)) },
                                        uniquingKeysWith: { _, last in last })
        let summaryBounds = Dictionary(sheet.summaries.map { ($0.id, groupBounds($0.topics)) },
                                       uniquingKeysWith: { _, last in last })
        self.boundaryBounds = boundaryBounds
        self.summaryBounds = summaryBounds

        // Match the canvas's equal-weight terminal-task projection once per
        // immutable preview, including parents without their own task record.
        var totals: [UUID: (sum: Int, count: Int)] = [:]
        var progress: [UUID: Int] = [:]
        totals.reserveCapacity(ordered.count)
        for topic in ordered.reversed() {
            var sum = 0, count = 0
            for child in topic.children {
                if let value = totals[child.id] { sum += value.sum; count += value.count }
            }
            if count == 0, let task = topic.task {
                sum = max(0, min(100, task.progress)); count = 1
            }
            if count > 0 { progress[topic.id] = sum / count }
            totals[topic.id] = (sum, count)
        }
        self.taskProgress = progress

        // Decoration, connection and actual annotation extents all participate
        // in fitting. A long or displaced callout must not be clipped by a card.
        var full = layout.bounds
        func include(_ rect: CGRect) {
            guard !rect.isNull, !rect.isInfinite,
                  rect.minX.isFinite, rect.minY.isFinite,
                  rect.maxX.isFinite, rect.maxY.isFinite else { return }
            full = full.union(rect)
        }
        func includePoint(_ point: CGPoint) {
            guard point.x.isFinite, point.y.isFinite else { return }
            include(CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
        }
        for connection in scene.connections {
            for point in connection.points { includePoint(point) }
        }
        for decoration in scene.decorations {
            for point in decoration.points { includePoint(point) }
            if let rect = decoration.rect { include(rect) }
        }
        for relation in sheet.relationships {
            if let point = relation.control1 { includePoint(point) }
            if let point = relation.control2 { includePoint(point) }
            if let a = layout.frames[relation.source], let b = layout.frames[relation.target] {
                let lift = min(90, max(24, abs(a.midX - b.midX) * 0.25))
                includePoint(CGPoint(x: a.midX, y: a.midY - lift))
                includePoint(CGPoint(x: b.midX, y: b.midY - lift))
            }
        }
        for rect in boundaryBounds.values where !rect.isNull {
            include(rect.insetBy(dx: -15, dy: -15))
        }
        let rootMidX = layout.frames[sheet.root.id]?.midX ?? 0
        for rect in summaryBounds.values where !rect.isNull {
            let x = rect.midX < rootMidX ? rect.minX - 40 : rect.maxX + 14
            include(CGRect(x: x, y: rect.minY - 1, width: 26, height: rect.height + 2))
        }
        include(annotations.bounds.insetBy(dx: -1, dy: -1))
        self.bounds = full.isNull || full.isInfinite ? CGRect(x: 0, y: 0, width: 100, height: 60) : full
    }
}

struct GalleryEntry: Identifiable {
    let descriptor: TemplateDescriptor
    var id: String { descriptor.id }
    var topics: Int { descriptor.topicCount }
    var sheetCount: Int { descriptor.sheetCount }

    @MainActor var sheetTitles: [String] { GalleryPreviewCache.sheetTitles(for: descriptor) }

    @MainActor func preview(at index: Int) -> GallerySheet? {
        GalleryPreviewCache.preview(for: descriptor, at: index)
    }
}

// Visible cards request only their first sheet. Opening a detail tab lays out
// that sheet once; neither hovering nor listing sheet names solves hidden maps.
@MainActor private enum GalleryPreviewCache {
    private final class Box {
        let source: [Sheet]
        var previews: [Int: GallerySheet] = [:]
        init(_ source: [Sheet]) { self.source = source }
    }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 32
        return cache
    }()

    private static func box(for descriptor: TemplateDescriptor) -> Box {
        let key = descriptor.id as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let value = Box(descriptor.makeWorkbook().sheets)
        cache.setObject(value, forKey: key)
        return value
    }

    static func sheetTitles(for descriptor: TemplateDescriptor) -> [String] {
        box(for: descriptor).source.map(\.title)
    }

    static func preview(for descriptor: TemplateDescriptor, at index: Int) -> GallerySheet? {
        let value = box(for: descriptor)
        guard !value.source.isEmpty else { return nil }
        let position = min(max(0, index), value.source.count - 1)
        if let cached = value.previews[position] { return cached }
        let preview = GallerySheet(value.source[position])
        value.previews[position] = preview
        return preview
    }
}
