import CoreGraphics

/// An immutable, bulk-loaded STR R-tree for viewport candidates. Each key has
/// one leaf record; long edges do not occupy many grid cells or a linear side
/// list. Queries prune enclosing boxes before using CGRect's exact leaf test.
struct CanvasSpatialIndex<Key: Hashable> {
    private struct Bounds {
        var minX: CGFloat
        var minY: CGFloat
        var maxX: CGFloat
        var maxY: CGFloat

        init?(_ rect: CGRect) {
            guard !rect.isNull, !rect.isInfinite,
                  rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.width.isFinite, rect.size.height.isFinite,
                  rect.minX.isFinite, rect.minY.isFinite,
                  rect.maxX.isFinite, rect.maxY.isFinite else { return nil }
            minX = rect.minX
            minY = rect.minY
            maxX = rect.maxX
            maxY = rect.maxY
        }

        // Opposite, very large finite coordinates can have an infinite
        // difference. Extrema and half-sums need no width or height arithmetic.
        var centerX: CGFloat { minX * 0.5 + maxX * 0.5 }
        var centerY: CGFloat { minY * 0.5 + maxY * 0.5 }

        mutating func include(_ other: Bounds) {
            minX = min(minX, other.minX)
            minY = min(minY, other.minY)
            maxX = max(maxX, other.maxX)
            maxY = max(maxY, other.maxY)
        }

        func overlaps(_ other: Bounds) -> Bool {
            // Broad-phase comparisons are inclusive. Exact touching/degenerate
            // semantics belong to CGRect.intersects at the leaves.
            !(maxX < other.minX || other.maxX < minX ||
              maxY < other.minY || other.maxY < minY)
        }
    }

    private struct Entry {
        let key: Key
        let rect: CGRect
        let bounds: Bounds
    }

    private struct Node {
        let bounds: Bounds
        /// Leaves address entries; branches address slots in childIndices.
        let range: Range<Int>
        let isLeaf: Bool
    }

    private let entries: [Entry]
    private let nodes: [Node]
    private let childIndices: [Int]
    private let root: Int?

    // A computed constant is supported on a generic Swift type.
    private static var capacity: Int { 12 }

    init(_ input: [(Key, CGRect)]) {
        var unique: [Entry] = []
        unique.reserveCapacity(input.count)
        var positions: [Key: Int] = [:]
        positions.reserveCapacity(input.count)

        for (key, rect) in input {
            guard let bounds = Bounds(rect) else { continue }
            let entry = Entry(key: key, rect: rect, bounds: bounds)
            // Match the previous canvas grid: the last valid rectangle wins.
            // A later malformed rectangle must not erase a valid earlier one.
            if let index = positions[key] {
                unique[index] = entry
            } else {
                positions[key] = unique.count
                unique.append(entry)
            }
        }

        guard !unique.isEmpty else {
            entries = []
            nodes = []
            childIndices = []
            root = nil
            return
        }

        let order = Self.packedOrder(count: unique.count) { unique[$0].bounds }
        let packedEntries = order.map { unique[$0] }
        let leafCount = Self.groupCount(for: packedEntries.count)
        var builtNodes: [Node] = []
        builtNodes.reserveCapacity(leafCount + leafCount / Self.capacity + 2)
        var builtChildren: [Int] = []
        builtChildren.reserveCapacity(leafCount)
        var level: [Int] = []
        level.reserveCapacity(leafCount)

        var start = 0
        while start < packedEntries.count {
            let end = start + min(Self.capacity, packedEntries.count - start)
            var bounds = packedEntries[start].bounds
            for index in (start + 1)..<end {
                bounds.include(packedEntries[index].bounds)
            }
            level.append(builtNodes.count)
            builtNodes.append(Node(bounds: bounds, range: start..<end, isLeaf: true))
            start = end
        }

        // Pack each successive level independently. Child slots keep sibling
        // ranges contiguous without moving nodes that earlier parents reference.
        while level.count > 1 {
            let current = level
            let order = Self.packedOrder(count: current.count) { builtNodes[current[$0]].bounds }
            var next: [Int] = []
            next.reserveCapacity(Self.groupCount(for: current.count))
            var start = 0
            while start < current.count {
                let end = start + min(Self.capacity, current.count - start)
                var bounds = builtNodes[current[order[start]]].bounds
                let firstChild = builtChildren.count
                for index in start..<end {
                    let child = current[order[index]]
                    bounds.include(builtNodes[child].bounds)
                    builtChildren.append(child)
                }
                next.append(builtNodes.count)
                builtNodes.append(Node(bounds: bounds,
                                       range: firstChild..<builtChildren.count,
                                       isLeaf: false))
                start = end
            }
            level = next
        }

        entries = packedEntries
        nodes = builtNodes
        childIndices = builtChildren
        root = level.first
    }

    func query(_ rect: CGRect) -> Set<Key> {
        guard let root, !rect.isEmpty, let queryBounds = Bounds(rect),
              nodes[root].bounds.overlaps(queryBounds) else { return [] }

        var result = Set<Key>()
        var pending: [Int] = [root]
        pending.reserveCapacity(32)
        while let index = pending.popLast() {
            let node = nodes[index]
            guard node.bounds.overlaps(queryBounds) else { continue }
            if node.isLeaf {
                for entryIndex in node.range {
                    let entry = entries[entryIndex]
                    if entry.rect.intersects(rect) { result.insert(entry.key) }
                }
            } else {
                for slot in node.range {
                    let child = childIndices[slot]
                    if nodes[child].bounds.overlaps(queryBounds) {
                        pending.append(child)
                    }
                }
            }
        }
        return result
    }

    private static func groupCount(for count: Int) -> Int {
        count / capacity + (count % capacity == 0 ? 0 : 1)
    }

    /// Sort by X, tile into approximately square slices, then sort each slice
    /// by Y. Slice sizes are multiples of node capacity so leaf/branch groups
    /// never straddle slices. Original ordinals break ties deterministically.
    private static func packedOrder(count: Int, bounds: (Int) -> Bounds) -> [Int] {
        guard count > 0 else { return [] }
        var order = Array(0..<count)
        guard count > capacity else { return order }

        order.sort { left, right in
            let a = bounds(left), b = bounds(right)
            if a.centerX != b.centerX { return a.centerX < b.centerX }
            if a.centerY != b.centerY { return a.centerY < b.centerY }
            return left < right
        }

        let groups = groupCount(for: count)
        let slices = max(1, Int(Double(groups).squareRoot().rounded(.up)))
        let groupsPerSlice = groups / slices + (groups % slices == 0 ? 0 : 1)
        // Prove the multiplication fits before evaluating it. Taking the
        // complete final slice also avoids adding capacity - 1 to count.
        let sliceSize = groupsPerSlice > count / capacity
            ? count : groupsPerSlice * capacity
        var start = 0
        while start < count {
            let end = start + min(sliceSize, count - start)
            order[start..<end].sort { left, right in
                let a = bounds(left), b = bounds(right)
                if a.centerY != b.centerY { return a.centerY < b.centerY }
                if a.centerX != b.centerX { return a.centerX < b.centerX }
                return left < right
            }
            start = end
        }
        return order
    }
}
