import Foundation
import CoreGraphics

// MARK: - Contiguous Flat-Array STR 2D R-Tree (`RTreeSpatialIndex`)

/// Spatial index for viewport culling, point hit-testing, and freehand lasso selection.
/// Sort-Tile-Recursive (STR) bulk loading packs internal nodes and leaf entries into
/// contiguous arrays, so queries traverse integer offsets instead of node objects.
public struct RTreeSpatialIndex<ID: Hashable & Sendable>: Sendable {

    public struct Entry: Sendable, Equatable {
        public let id: ID
        public let rect: CGRect
        public let zIndex: Int

        @inlinable
        public init(id: ID, rect: CGRect, zIndex: Int = 0) {
            self.id = id
            self.rect = rect.standardized
            self.zIndex = zIndex
        }
    }

    @usableFromInline
    struct FlatNode: Sendable {
        @usableFromInline let bounds: CGRect
        @usableFromInline let childStart: Int
        @usableFromInline let childCount: Int
        @usableFromInline let isLeaf: Bool
    }

    @usableFromInline let leaves: [Entry]
    @usableFromInline let nodes: [FlatNode]
    @usableFromInline let rootIndex: Int
    public let totalBounds: CGRect
    private let indexByID: [ID: Int]

    public var count: Int { leaves.count }
    public var isEmpty: Bool { leaves.isEmpty }

    public init(entries: [Entry] = [], maxNodeCapacity: Int = 16) {
        let cap = max(4, maxNodeCapacity)
        let validEntries = entries.filter {
            !$0.rect.isNull && !$0.rect.isInfinite && $0.rect.width >= 0 && $0.rect.height >= 0
        }

        guard !validEntries.isEmpty else {
            self.leaves = []
            self.nodes = []
            self.rootIndex = -1
            self.totalBounds = .zero
            self.indexByID = [:]
            return
        }

        // STR Step 1: Sort by X center, partition into vertical slices of size S * cap
        let n = validEntries.count
        let leafGroupCount = Int(ceil(Double(n) / Double(cap)))
        let sliceCount = max(1, Int(ceil(sqrt(Double(leafGroupCount)))))
        let itemsPerSlice = max(cap, Int(ceil(Double(n) / Double(sliceCount))))

        var sortedLeaves = validEntries.sorted { a, b in
            let ax = a.rect.midX
            let bx = b.rect.midX
            if ax != bx { return ax < bx }
            return a.rect.midY < b.rect.midY
        }

        // STR Step 2: Within each vertical slice, sort by Y center
        var sliceStart = 0
        while sliceStart < n {
            let sliceEnd = min(n, sliceStart + itemsPerSlice)
            sortedLeaves[sliceStart..<sliceEnd].sort { a, b in
                let ay = a.rect.midY
                let by = b.rect.midY
                if ay != by { return ay < by }
                return a.rect.midX < b.rect.midX
            }
            sliceStart = sliceEnd
        }

        var idLookup: [ID: Int] = [:]
        idLookup.reserveCapacity(n)
        for (idx, entry) in sortedLeaves.enumerated() {
            idLookup[entry.id] = idx
        }

        // STR Step 3: Build leaf level nodes bottom-up into flat array
        var flatNodes: [FlatNode] = []
        flatNodes.reserveCapacity(leafGroupCount * 2 + 2)

        var currentLevelStart = 0
        var idx = 0
        while idx < n {
            let end = min(n, idx + cap)
            var box = sortedLeaves[idx].rect
            for j in (idx + 1)..<end {
                box = box.union(sortedLeaves[j].rect)
            }
            flatNodes.append(FlatNode(bounds: box, childStart: idx, childCount: end - idx, isLeaf: true))
            idx = end
        }
        var currentLevelCount = flatNodes.count - currentLevelStart

        // STR Step 4: Recursively pack internal levels until a single root remains
        while currentLevelCount > 1 {
            let nextLevelStart = flatNodes.count
            let levelNodeCount = currentLevelCount
            let parentGroupCount = Int(ceil(Double(levelNodeCount) / Double(cap)))
            let parentSlices = max(1, Int(ceil(sqrt(Double(parentGroupCount)))))
            let nodesPerSlice = max(cap, Int(ceil(Double(levelNodeCount) / Double(parentSlices))))

            flatNodes[currentLevelStart..<(currentLevelStart + levelNodeCount)].sort { a, b in
                let ax = a.bounds.midX
                let bx = b.bounds.midX
                if ax != bx { return ax < bx }
                return a.bounds.midY < b.bounds.midY
            }
            var sStart = 0
            while sStart < levelNodeCount {
                let sEnd = min(levelNodeCount, sStart + nodesPerSlice)
                let absStart = currentLevelStart + sStart
                let absEnd = currentLevelStart + sEnd
                flatNodes[absStart..<absEnd].sort { a, b in
                    let ay = a.bounds.midY
                    let by = b.bounds.midY
                    if ay != by { return ay < by }
                    return a.bounds.midX < b.bounds.midX
                }
                sStart = sEnd
            }

            var cIdx = 0
            while cIdx < levelNodeCount {
                let cEnd = min(levelNodeCount, cIdx + cap)
                let absStart = currentLevelStart + cIdx
                let absEnd = currentLevelStart + cEnd
                var box = flatNodes[absStart].bounds
                if absStart + 1 < absEnd {
                    for j in (absStart + 1)..<absEnd {
                        box = box.union(flatNodes[j].bounds)
                    }
                }
                flatNodes.append(FlatNode(bounds: box, childStart: absStart, childCount: cEnd - cIdx, isLeaf: false))
                cIdx = cEnd
            }

            currentLevelStart = nextLevelStart
            currentLevelCount = flatNodes.count - nextLevelStart
        }

        let rIdx = flatNodes.count - 1
        self.leaves = sortedLeaves
        self.nodes = flatNodes
        self.rootIndex = rIdx
        self.totalBounds = rIdx >= 0 ? flatNodes[rIdx].bounds : .zero
        self.indexByID = idLookup
    }

    // MARK: - O(1) Lookup by ID

    public func rect(for id: ID) -> CGRect? {
        guard let idx = indexByID[id] else { return nil }
        return leaves[idx].rect
    }

    public var allEntries: [Entry] { leaves }

    // MARK: - Viewport Culling and Shared Spatial Traversal

    /// Invokes `body` for every entry whose bounding rectangle intersects `queryRect`.
    public func forEach(intersecting queryRect: CGRect, _ body: (Entry) -> Void) {
        guard !queryRect.isNull else { return }
        let target = queryRect.standardized
        forEach(matching: { $0.intersects(target) }, body)
    }

    private func forEach(matching matches: (CGRect) -> Bool, _ body: (Entry) -> Void) {
        guard rootIndex >= 0, matches(nodes[rootIndex].bounds) else { return }

        var stack: [Int] = []
        stack.reserveCapacity(32)
        stack.append(rootIndex)

        while let nodeIdx = stack.popLast() {
            let node = nodes[nodeIdx]
            if node.isLeaf {
                let end = node.childStart + node.childCount
                for i in node.childStart..<end {
                    let entry = leaves[i]
                    if matches(entry.rect) {
                        body(entry)
                    }
                }
            } else {
                let end = node.childStart + node.childCount
                for i in node.childStart..<end {
                    if matches(nodes[i].bounds) {
                        stack.append(i)
                    }
                }
            }
        }
    }

    /// Returns all entries intersecting `queryRect`, sorted back-to-front by `zIndex`.
    public func queryEntries(intersecting queryRect: CGRect) -> [Entry] {
        var results: [Entry] = []
        results.reserveCapacity(64)
        forEach(intersecting: queryRect) { entry in
            results.append(entry)
        }
        if results.count > 1 {
            results.sort { a, b in
                if a.zIndex != b.zIndex { return a.zIndex < b.zIndex }
                let ay = a.rect.minY
                let by = b.rect.minY
                if ay != by { return ay < by }
                return a.rect.minX < b.rect.minX
            }
        }
        return results
    }

    /// Returns IDs of all entries intersecting `queryRect`, sorted back-to-front by `zIndex`.
    public func query(intersecting queryRect: CGRect) -> [ID] {
        queryEntries(intersecting: queryRect).map(\.id)
    }

    // MARK: - Point Hit-Testing (Front-to-Back Priority)

    /// Returns all entries containing `point` (expanded by `slop` in world coordinates),
    /// ordered from topmost (`zIndex` descending, then smallest area first so child cards inside frames win).
    public func hitTest(point: CGPoint, slop: CGFloat = 0) -> [Entry] {
        var hits: [Entry] = []
        forEach(containing: point, slop: slop) { entry in
            hits.append(entry)
        }
        if hits.count > 1 {
            hits.sort { Self.isInFront($0, of: $1) }
        }
        return hits
    }

    /// Finds the highest-priority hit without collecting and sorting all matching entries.
    public func topmostHit(at point: CGPoint, slop: CGFloat = 0) -> ID? {
        var bestHit: Entry?
        forEach(containing: point, slop: slop) { entry in
            if let current = bestHit, !Self.isInFront(entry, of: current) { return }
            bestHit = entry
        }
        return bestHit?.id
    }

    private func forEach(containing point: CGPoint, slop: CGFloat, _ body: (Entry) -> Void) {
        // Point containment also works at zero slop; an empty rectangle probe does not.
        forEach(matching: { $0.insetBy(dx: -slop, dy: -slop).contains(point) }, body)
    }

    private static func isInFront(_ lhs: Entry, of rhs: Entry) -> Bool {
        if lhs.zIndex != rhs.zIndex { return lhs.zIndex > rhs.zIndex }
        let lhsArea = lhs.rect.width * lhs.rect.height
        let rhsArea = rhs.rect.width * rhs.rect.height
        return lhsArea < rhsArea
    }

    // MARK: - Freehand Lasso Polygon & Marquee Rect Queries (`套索框选多选`)

    public func query(marqueeRect: CGRect) -> Set<ID> {
        var set = Set<ID>()
        forEach(intersecting: marqueeRect.standardized) { entry in
            set.insert(entry.id)
        }
        return set
    }

    /// Selects all entries intersecting or enclosed by a closed freehand lasso polygon in world space.
    public func query(lassoPolygon polygon: [CGPoint]) -> Set<ID> {
        guard polygon.count >= 3, rootIndex >= 0 else { return [] }

        var minX = polygon[0].x
        var maxX = polygon[0].x
        var minY = polygon[0].y
        var maxY = polygon[0].y
        for pt in polygon.dropFirst() {
            if pt.x < minX { minX = pt.x }
            if pt.x > maxX { maxX = pt.x }
            if pt.y < minY { minY = pt.y }
            if pt.y > maxY { maxY = pt.y }
        }
        let lassoBounds = CGRect(x: minX, y: minY, width: max(0.1, maxX - minX), height: max(0.1, maxY - minY))

        var selected = Set<ID>()
        forEach(intersecting: lassoBounds) { entry in
            if Self.polygonIntersectsRect(polygon: polygon, rect: entry.rect) {
                selected.insert(entry.id)
            }
        }
        return selected
    }

    // MARK: - Exact Geometry Helpers

    private static func polygonIntersectsRect(polygon: [CGPoint], rect: CGRect) -> Bool {
        let testPoints = [
            CGPoint(x: rect.midX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ]
        for pt in testPoints where pointInPolygon(pt, polygon: polygon) {
            return true
        }
        for v in polygon where rect.contains(v) {
            return true
        }
        let r0 = CGPoint(x: rect.minX, y: rect.minY)
        let r1 = CGPoint(x: rect.maxX, y: rect.minY)
        let r2 = CGPoint(x: rect.maxX, y: rect.maxY)
        let r3 = CGPoint(x: rect.minX, y: rect.maxY)
        let rectEdges = [(r0, r1), (r1, r2), (r2, r3), (r3, r0)]

        let count = polygon.count
        for i in 0..<count {
            let a = polygon[i]
            let b = polygon[(i + 1) % count]
            for (c, d) in rectEdges where segmentsIntersect(a, b, c, d) {
                return true
            }
        }
        return false
    }

    private static func pointInPolygon(_ pt: CGPoint, polygon: [CGPoint]) -> Bool {
        var inside = false
        let n = polygon.count
        var j = n - 1
        for i in 0..<n {
            let pi = polygon[i]
            let pj = polygon[j]
            if (pi.y > pt.y) != (pj.y > pt.y) {
                let xIntersect = (pj.x - pi.x) * (pt.y - pi.y) / (pj.y - pi.y) + pi.x
                if pt.x < xIntersect {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    private static func segmentsIntersect(_ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ p4: CGPoint) -> Bool {
        func ccw(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let d1 = ccw(p3, p4, p1)
        let d2 = ccw(p3, p4, p2)
        let d3 = ccw(p1, p2, p3)
        let d4 = ccw(p1, p2, p4)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
               ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }
}
