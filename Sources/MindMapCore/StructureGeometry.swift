import Foundation
import CoreGraphics

/// Shared renderer-independent geometry in the layout's top-down world coordinates.
public enum StructurePathKind: String, Sendable, Equatable, Codable {
    case polyline, cubic
}

public enum StructureDecorationKind: String, Sendable, Equatable, Codable {
    case spine, bracket, axis, tick, matrixCell, matrixHeader, bus
}

public struct StructureConnection: Sendable, Equatable {
    public var parent: UUID
    public var child: UUID
    public var points: [CGPoint]
    public var kind: StructurePathKind
    /// The resolved structure of the parent (including inherited structure).
    public var skeleton: Skeleton

    public init(parent: UUID, child: UUID, points: [CGPoint], kind: StructurePathKind,
                skeleton: Skeleton = .mindmap) {
        self.parent = parent
        self.child = child
        self.points = points
        self.kind = kind
        self.skeleton = skeleton
    }

    /// Specialized branches must retain their semantic routing when styled.
    public var isStructural: Bool {
        switch skeleton {
        case .logic, .logicLeft, .bracket, .bracketLeft, .organization, .organizationUp,
             .tree, .treeLeft, .timelineHorizontal, .timelineHorizontalUp,
             .timelineHorizontalDown, .timelineVertical, .fishboneLeft, .fishboneRight,
             .matrix, .matrixColumn, .treeTable, .treeTableVertical:
            true
        case .mindmap, .clockwise, .counterclockwise, .left, .right:
            false
        }
    }

    /// True when this connection represents an implicit shared-border relationship
    /// (such as touching Tree Table cells) whose visible stroke should be suppressed.
    public var suppressesStroke: Bool {
        guard let first = points.first, points.count >= 2 else { return true }
        return points.dropFirst().allSatisfy { hypot($0.x - first.x, $0.y - first.y) < 0.001 }
    }

    /// A conservative bounds suitable for viewport culling, including controls.
    public var bounds: CGRect { StructureGeometry.pointBounds(points) }
    public var path: CGPath { StructureGeometry.makePath(points, kind: kind) }
}

public struct StructureDecoration: Sendable, Equatable {
    public var owner: UUID
    public var kind: StructureDecorationKind
    public var points: [CGPoint]
    public var rect: CGRect?
    public var title: String?

    public init(owner: UUID, kind: StructureDecorationKind, points: [CGPoint] = [],
                rect: CGRect? = nil, title: String? = nil) {
        self.owner = owner
        self.kind = kind
        self.points = points
        self.rect = rect
        self.title = title
    }

    public var bounds: CGRect {
        let p = StructureGeometry.pointBounds(points)
        return rect.map { p.union($0) } ?? p
    }
    /// Open polyline and/or rectangle, without any renderer-specific styling.
    public var path: CGPath {
        let p = CGMutablePath()
        if let rect { p.addRect(rect) }
        if let first = points.first {
            p.move(to: first)
            for point in points.dropFirst() { p.addLine(to: point) }
        }
        return p
    }
}

public struct StructureScene: Sendable, Equatable {
    public var connections: [StructureConnection]
    public var decorations: [StructureDecoration]

    public init(connections: [StructureConnection] = [], decorations: [StructureDecoration] = []) {
        self.connections = connections
        self.decorations = decorations
    }

    /// Geometry bounds only. Union with LayoutResult.bounds for the complete map.
    public var bounds: CGRect {
        var result = CGRect.null
        for line in connections { result = result.union(line.bounds) }
        for decoration in decorations { result = result.union(decoration.bounds) }
        return result
    }
}

/// Computes each visible parent group's connections exactly once. A shared
/// spine, bracket, matrix grid or organization bus is emitted as decorations;
/// each child edge starts at its junction instead of duplicating the shared
/// segment. No view, text measurement or graphics-context state is required.
public enum StructureGeometry {
    public static func compute(_ sheet: Sheet, layout: LayoutResult) -> StructureScene {
        var builder = Builder(sheet: sheet, layout: layout)
        return builder.build()
    }

    fileprivate static func pointBounds(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Generates smooth sampled points along a genuine 4-segment cubic-Bezier
    /// curly brace `{` (or mirrored `}`) from `lo` to `hi` along the transverse
    /// axis, with `tip` pointing toward the children and `waist` pointing toward
    /// the parent at `cross`.
    public static func curlyBracePoints(
        tip: CGFloat, rail: CGFloat, waist: CGFloat,
        lo: CGFloat, hi: CGFloat, cross: CGFloat,
        horizontal: Bool, samplesPerSegment: Int = 9
    ) -> [CGPoint] {
        func pt(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            horizontal ? CGPoint(x: along, y: across) : CGPoint(x: across, y: along)
        }
        func evalCubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint, t: CGFloat) -> CGPoint {
            let mt = 1 - t
            let mt2 = mt * mt
            let t2 = t * t
            let a = mt2 * mt
            let b = 3 * mt2 * t
            let c = 3 * mt * t2
            let d = t2 * t
            return CGPoint(
                x: a * p0.x + b * c1.x + c * c2.x + d * p1.x,
                y: a * p0.y + b * c1.y + c * c2.y + d * p1.y
            )
        }
        let span = max(1, hi - lo)
        let mid = min(max(cross, lo + span * 0.15), hi - span * 0.15)
        let upperSpan = max(0.5, mid - lo)
        let lowerSpan = max(0.5, hi - mid)
        let depth = abs(tip - waist)
        let curlUpper = min(max(depth * 1.1, 6), upperSpan * 0.48)
        let curlLower = min(max(depth * 1.1, 6), lowerSpan * 0.48)
        let steps = max(4, samplesPerSegment)

        var result: [CGPoint] = []
        result.reserveCapacity(steps * 4 + 3)

        func appendCubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint, includeStart: Bool) {
            let startIdx = includeStart ? 0 : 1
            for i in startIdx...steps {
                let t = CGFloat(i) / CGFloat(steps)
                result.append(evalCubic(p0, c1, c2, p1, t: t))
            }
        }

        // Segment 1: top tip -> upper rail
        let s1p0 = pt(tip, lo)
        let s1c1 = pt(rail, lo)
        let s1c2 = pt(rail, lo + curlUpper * 0.32)
        let s1p1 = pt(rail, lo + curlUpper)
        appendCubic(s1p0, s1c1, s1c2, s1p1, includeStart: true)

        // Segment 2: upper rail -> central cusp waist
        let upperJoin = mid - curlUpper
        if upperJoin > lo + curlUpper + 0.5 {
            result.append(pt(rail, upperJoin))
        }
        let s2p0 = pt(rail, max(lo + curlUpper, upperJoin))
        let s2c1 = pt(rail, mid - curlUpper * 0.32)
        let s2c2 = pt(rail, mid)
        let s2p1 = pt(waist, mid)
        appendCubic(s2p0, s2c1, s2c2, s2p1, includeStart: false)

        // Segment 3: central cusp waist -> lower rail
        let s3p0 = s2p1
        let s3c1 = pt(rail, mid)
        let s3c2 = pt(rail, mid + curlLower * 0.32)
        let s3p1 = pt(rail, mid + curlLower)
        appendCubic(s3p0, s3c1, s3c2, s3p1, includeStart: false)

        // Segment 4: lower rail -> bottom tip
        let lowerJoin = hi - curlLower
        if lowerJoin > mid + curlLower + 0.5 {
            result.append(pt(rail, lowerJoin))
        }
        let s4p0 = pt(rail, max(mid + curlLower, lowerJoin))
        let s4c1 = pt(rail, hi - curlLower * 0.32)
        let s4c2 = pt(rail, hi)
        let s4p1 = pt(tip, hi)
        appendCubic(s4p0, s4c1, s4c2, s4p1, includeStart: false)

        return result
    }

    fileprivate static func makePath(_ points: [CGPoint], kind: StructurePathKind) -> CGPath {
        let result = CGMutablePath()
        guard let start = points.first, points.count >= 2 else { return result }
        if points.dropFirst().allSatisfy({ hypot($0.x - start.x, $0.y - start.y) < 0.001 }) {
            return result
        }
        result.move(to: start)
        if kind == .cubic, points.count == 4 {
            result.addCurve(to: points[3], control1: points[1], control2: points[2])
        } else {
            for point in points.dropFirst() { result.addLine(to: point) }
        }
        return result
    }

    private enum Direction {
        case right, left, down, up
        var horizontal: Bool { self == .right || self == .left }
        var sign: CGFloat { self == .right || self == .down ? 1 : -1 }

        /// Point on the outward-facing or inward-facing edge of a node.
        func face(_ r: CGRect, outward: Bool = true) -> CGPoint {
            let positive = (sign > 0) == outward
            return horizontal
                ? CGPoint(x: positive ? r.maxX : r.minX, y: r.midY)
                : CGPoint(x: r.midX, y: positive ? r.maxY : r.minY)
        }

        func along(_ p: CGPoint) -> CGFloat { horizontal ? p.x : p.y }
        func across(_ p: CGPoint) -> CGFloat { horizontal ? p.y : p.x }
        func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            horizontal ? CGPoint(x: along, y: across) : CGPoint(x: across, y: along)
        }
        static func dominant(from a: CGRect, to b: CGRect) -> Self {
            let dx = b.midX - a.midX, dy = b.midY - a.midY
            if abs(dx) >= abs(dy) { return dx >= 0 ? .right : .left }
            return dy >= 0 ? .down : .up
        }
    }

    private struct Mode {
        var skeleton: Skeleton
        var direction: Direction? = nil

        static func explicit(_ skeleton: Skeleton) -> Self {
            switch skeleton {
            case .right, .logic, .bracket, .treeTable, .matrixColumn:
                Self(skeleton: skeleton, direction: .right)
            case .left, .logicLeft, .bracketLeft:
                Self(skeleton: skeleton, direction: .left)
            case .organization, .matrix, .tree, .treeLeft, .treeTableVertical:
                Self(skeleton: skeleton, direction: .down)
            case .organizationUp: Self(skeleton: skeleton, direction: .up)
            case .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .fishboneLeft:
                Self(skeleton: skeleton, direction: .right)
            case .fishboneRight: Self(skeleton: skeleton, direction: .left)
            case .timelineVertical: Self(skeleton: skeleton, direction: .down)
            case .mindmap, .clockwise, .counterclockwise: Self(skeleton: skeleton)
            }
        }

        func inherited(parent: CGRect, child: CGRect, childIndex: Int) -> Self {
            switch skeleton {
            case .mindmap, .clockwise, .counterclockwise:
                let d: Direction = child.midX >= parent.midX ? .right : .left
                return Self(skeleton: d == .right ? .right : .left, direction: d)
            case .timelineHorizontal:
                // Absolute anchors move a milestone, not the direction of
                // its detail branch. Match Layout's stable document order.
                return .explicit(childIndex.isMultiple(of: 2) ? .organization : .organizationUp)
            case .timelineHorizontalUp: return .explicit(.organizationUp)
            case .timelineHorizontalDown: return .explicit(.organization)
            case .fishboneLeft: return .explicit(.right)
            case .fishboneRight: return .explicit(.left)
            case .timelineVertical:
                return .explicit(childIndex.isMultiple(of: 2) ? .right : .left)
            case .matrix:
                return Self(skeleton: .organization, direction: .down)
            case .matrixColumn:
                return .explicit(.right)
            default:
                return self
            }
        }
    }

    private struct Child {
        let id: UUID
        let rect: CGRect
        let envelope: CGRect
    }

    /// A balanced range of sibling envelopes. Internal buckets are only a
    /// conservative broad phase; leaves retain the existing exact checks.
    private struct EnvelopeBucket {
        let bounds: CGRect
        let child: UUID?
        let left: Int
        let right: Int
    }

    private struct Builder {
        let sheet: Sheet
        let layout: LayoutResult
        var edgesByParent: [UUID: [UUID]] = [:]
        var connections: [LayoutEdge: StructureConnection] = [:]
        var decorations: [StructureDecoration] = []
        var envelopes: [UUID: CGRect] = [:]
        var childEnvelopeTrees: [UUID: [EnvelopeBucket]] = [:]
        var order: [(UUID, Mode)] = []
        var seen: Set<UUID> = []
        var tableOwners: [UUID: Skeleton] = [:]
        var emittedTableCells: [UUID: [CGRect]] = [:]
        var underlineTopics: Set<UUID> = []

        var compact: Bool { sheet.options.compact }

        init(sheet: Sheet, layout: LayoutResult) {
            self.sheet = sheet
            self.layout = layout
        }

        private func isUnderlineTopic(_ topic: Topic, depth: Int, palette: ThemePalette) -> Bool {
            let explicit = topic.style.shape.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if explicit == "underline" { return true }
            if !explicit.isEmpty && explicit != "rounded" { return false }
            if depth == 0 { return palette.rootShape == "underline" }
            if depth == 1 { return palette.mainShape == "underline" }
            return palette.subtopicShape == "underline"
        }

        mutating func build() -> StructureScene {
            let palette = ThemePalette.lookup(sheet.theme)
            edgesByParent.reserveCapacity(layout.edges.count)
            connections.reserveCapacity(layout.edges.count)
            envelopes.reserveCapacity(layout.frames.count)
            order.reserveCapacity(layout.frames.count)
            seen.reserveCapacity(layout.frames.count)
            for edge in layout.edges {
                if valid(layout.frames[edge.parent]), valid(layout.frames[edge.child]) {
                    edgesByParent[edge.parent, default: []].append(edge.child)
                }
            }

            // Traverse the real visible forest, preserving document order.
            // Avoid recursive sheet.find() and per-node subtree walks.
            var pending = sheet.floating.reversed().map { ($0, Mode.explicit($0.skeleton ?? .right), 1) }
            pending.append((sheet.root, .explicit(sheet.root.skeleton ?? sheet.skeleton), 0))
            while let (topic, inheritedMode, depth) = pending.popLast() {
                guard seen.insert(topic.id).inserted else { continue }
                // The solver resolves inheritance before applying absolute
                // anchors. Custom layouts without metadata retain inference.
                let mode = layout.resolvedSkeletons[topic.id].map(Mode.explicit) ?? inheritedMode
                guard let rect = layout.frames[topic.id], valid(rect) else {
                    // When layout is isolated to a focused subtree (`focusID != nil`),
                    // ancestors above the focused root have no frame; continue descending
                    // so the focused subtree is discovered and routed cleanly.
                    for child in topic.children.reversed() {
                        let childMode = child.skeleton.map(Mode.explicit) ?? mode
                        pending.append((child, childMode, depth + 1))
                    }
                    continue
                }
                order.append((topic.id, mode))
                let inTreeTable = mode.skeleton == .treeTable
                    || mode.skeleton == .treeTableVertical
                    || layout.isInsideTreeTable(topic.id)
                if isUnderlineTopic(topic, depth: depth, palette: palette) && !inTreeTable {
                    underlineTopics.insert(topic.id)
                }
                if mode.skeleton == .treeTable || mode.skeleton == .treeTableVertical {
                    tableOwners[topic.id] = mode.skeleton
                }
                envelopes[topic.id] = rect
                let childIDs = Set(edgesByParent[topic.id] ?? [])
                for childIndex in topic.children.indices.reversed() {
                    let child = topic.children[childIndex]
                    guard childIDs.contains(child.id), let childRect = layout.frames[child.id] else { continue }
                    let childMode = child.skeleton.map(Mode.explicit)
                        ?? mode.inherited(parent: rect, child: childRect, childIndex: childIndex)
                    pending.append((child, childMode, depth + 1))
                }
            }

            // Compute descendant bounds once. Matrix cells can include an
            // entire mixed-layout subtree without quadratic scans.
            for (id, _) in order.reversed() {
                guard var rect = envelopes[id] else { continue }
                for child in edgesByParent[id] ?? [] {
                    if let box = envelopes[child] ?? layout.frames[child] {
                        rect = rect.union(box)
                    }
                }
                // Layout cell borders are part of the occupied geometry, not
                // just the topic rectangles. Keep nested matrix/tree-table
                // gutters out of shared rails as well.
                if let group = layout.cellGroups[id] {
                    for cell in group.values { rect = rect.union(cell) }
                }
                envelopes[id] = rect
            }

            for (id, mode) in order {
                guard let rect = layout.frames[id] else { continue }
                let childIDs = edgesByParent[id] ?? []
                var children: [Child] = []
                children.reserveCapacity(childIDs.count)
                // Avoid capturing the entire value-type Builder in a hot
                // closure; preserve the same child order and frame filtering.
                for cid in childIDs {
                    guard let frame = layout.frames[cid], valid(frame) else { continue }
                    children.append(Child(id: cid, rect: frame, envelope: envelopes[cid] ?? frame))
                }
                if children.isEmpty {
                    if (mode.skeleton == .treeTable || mode.skeleton == .treeTableVertical),
                       let cell = layout.cellGroups[id]?[id] {
                        emitTableCell(id, rect: cell, header: false)
                    }
                    continue
                }
                route(owner: id, parent: rect, children: children, mode: mode)
            }

            // Preserve edge count/order even for a manually assembled
            // LayoutResult whose frames are not present in the workbook.
            var result: [StructureConnection] = []
            result.reserveCapacity(layout.edges.count)
            for edge in layout.edges {
                if let connection = connections[edge] {
                    result.append(connection)
                } else if let a = layout.frames[edge.parent], let b = layout.frames[edge.child],
                          valid(a), valid(b) {
                    let direction = Direction.dominant(from: a, to: b)
                    result.append(StructureConnection(parent: edge.parent, child: edge.child,
                        points: cubic(a, b, direction: direction), kind: .cubic))
                }
            }
            return StructureScene(connections: result, decorations: decorations)
        }

        /// Splitting contiguous document-order ranges is deterministic and
        /// keeps construction linear, with only logarithmic recursion depth.
        func envelopeTree(_ children: [UUID]) -> [EnvelopeBucket] {
            guard !children.isEmpty else { return [] }
            var tree: [EnvelopeBucket] = []
            tree.reserveCapacity(children.count * 2 - 1)
            func append(_ lower: Int, _ upper: Int) -> Int {
                let index = tree.count
                if upper - lower == 1 {
                    let child = children[lower]
                    tree.append(EnvelopeBucket(bounds: envelopes[child] ?? .null,
                                               child: child, left: -1, right: -1))
                } else {
                    tree.append(EnvelopeBucket(bounds: .null, child: nil, left: -1, right: -1))
                    let middle = lower + (upper - lower) / 2
                    let left = append(lower, middle)
                    let right = append(middle, upper)
                    let bounds = tree[left].bounds.union(tree[right].bounds)
                    tree[index] = EnvelopeBucket(bounds: bounds, child: nil, left: left, right: right)
                }
                return index
            }
            _ = append(0, children.count)
            return tree
        }

        func valid(_ rect: CGRect?) -> Bool {
            guard let rect, !rect.isNull, !rect.isInfinite else { return false }
            return rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
                && rect.width > 0 && rect.height > 0
        }

        mutating func route(owner: UUID, parent: CGRect, children: [Child], mode: Mode) {
            switch mode.skeleton {
            case .logic, .logicLeft:
                routeBus(owner, parent, children, direction: mode.direction ?? .right, skeleton: mode.skeleton)
            case .organization, .organizationUp:
                routeBus(owner, parent, children, direction: mode.direction ?? .down, skeleton: mode.skeleton)
            case .bracket, .bracketLeft:
                routeBracket(owner, parent, children, direction: mode.direction ?? .right, skeleton: mode.skeleton)
            case .tree, .treeLeft:
                routeTree(owner, parent, children, skeleton: mode.skeleton)
            case .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown:
                routeTimeline(owner, parent, children, horizontal: true, skeleton: mode.skeleton)
            case .timelineVertical:
                routeTimeline(owner, parent, children, horizontal: false, skeleton: mode.skeleton)
            case .fishboneLeft, .fishboneRight:
                routeFishbone(owner, parent, children, direction: mode.direction ?? .right, skeleton: mode.skeleton)
            case .matrix, .matrixColumn:
                routeMatrix(owner, parent, children, skeleton: mode.skeleton)
            case .treeTable, .treeTableVertical:
                routeTreeTable(owner, parent, children, skeleton: mode.skeleton)
            case .mindmap, .clockwise, .counterclockwise, .left, .right:
                // Ordinary wide maps never run mixed-curve collision checks.
                // Build an index only when this owner can use it repeatedly,
                // matching avoidMixedCurve's inexpensive eligibility guard.
                if children.count >= 16, children.contains(where: { child in
                    let d = mode.direction ?? (child.rect.midX >= parent.midX ? .right : .left)
                    let end = d.along(d.face(child.rect, outward: false))
                    let near = d.along(d.face(child.envelope, outward: false))
                    guard (end - near) * d.sign > 1 else { return false }
                    return (near - d.along(d.face(parent))) * d.sign > 2
                }) {
                    childEnvelopeTrees[owner] = envelopeTree(children.map(\.id))
                }
                for child in children {
                    let d = mode.direction ?? (child.rect.midX >= parent.midX ? .right : .left)
                    let underline = underlineTopics.contains(child.id)
                    let path = mode.skeleton == .clockwise || mode.skeleton == .counterclockwise
                        ? clockwise(parent, child.rect, reversed: mode.skeleton == .counterclockwise)
                        : cubic(parent, child.rect, direction: d, underlineChild: underline)
                    if let detour = avoidMixedCurve(path, owner: owner, parent: parent,
                                                   child: child, direction: d) {
                        add(owner, child.id, detour, .polyline, mode.skeleton)
                    } else {
                        add(owner, child.id, path, .cubic, mode.skeleton)
                    }
                }
            }
        }

        mutating func add(_ parent: UUID, _ child: UUID, _ points: [CGPoint],
                          _ kind: StructurePathKind, _ skeleton: Skeleton) {
            guard points.count >= 2, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
            let normalized: [CGPoint]
            if kind == .polyline {
                var compacted: [CGPoint] = []
                for p in points where compacted.last != p { compacted.append(p) }
                normalized = compacted.count >= 2 ? compacted : points
            } else {
                normalized = points
            }
            connections[LayoutEdge(parent: parent, child: child)] =
                StructureConnection(parent: parent, child: child,
                                    points: normalized, kind: kind, skeleton: skeleton)
        }

        mutating func decorate(_ owner: UUID, _ kind: StructureDecorationKind,
                               _ points: [CGPoint] = [], rect: CGRect? = nil, title: String? = nil) {
            guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
                  points.count >= 2 || valid(rect) else { return }
            decorations.append(StructureDecoration(owner: owner, kind: kind, points: points, rect: rect, title: title))
        }

        func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

        /// Ray intersection with the actual rectangular node outline, so
        /// oblique fishbone and radial clockwise branches never enter text.
        func boundary(_ r: CGRect, toward p: CGPoint) -> CGPoint {
            let dx = p.x - r.midX, dy = p.y - r.midY
            guard abs(dx) + abs(dy) > 0.000001 else { return CGPoint(x: r.maxX, y: r.midY) }
            let scale = min(abs(dx) > 0.000001 ? (r.width / 2) / abs(dx) : .infinity,
                            abs(dy) > 0.000001 ? (r.height / 2) / abs(dy) : .infinity)
            return CGPoint(x: r.midX + dx * scale, y: r.midY + dy * scale)
        }

        func childEntryFace(_ child: Child, direction d: Direction) -> CGPoint {
            let base = d.face(child.rect, outward: false)
            if d.horizontal && underlineTopics.contains(child.id) {
                return CGPoint(x: base.x, y: child.rect.maxY)
            }
            return base
        }

        func cubic(_ a: CGRect, _ b: CGRect, direction: Direction, underlineChild: Bool = false) -> [CGPoint] {
            let start = direction.face(a)
            var end = direction.face(b, outward: false)
            if underlineChild && direction.horizontal {
                end.y = b.maxY
            }
            let distance = (direction.along(end) - direction.along(start)) * direction.sign
            guard distance >= 0 else {
                // A manually positioned node may violate the preferred side.
                let p = boundary(a, toward: center(b)), q = boundary(b, toward: center(a))
                let dx = q.x - p.x, dy = q.y - p.y
                return [p, CGPoint(x: p.x + dx / 3, y: p.y + dy / 3),
                        CGPoint(x: p.x + dx * 2 / 3, y: p.y + dy * 2 / 3), q]
            }
            let middle = (direction.along(start) + direction.along(end)) / 2
            return [start, direction.point(middle, direction.across(start)),
                    direction.point(middle, direction.across(end)), end]
        }

        /// Clockwise branches leave the center radially rather than using
        /// the mind map's horizontal tangents; bend in the same screen-space
        /// rotational direction on both sides of the map.
        func clockwise(_ a: CGRect, _ b: CGRect, reversed: Bool) -> [CGPoint] {
            let p = boundary(a, toward: center(b)), q = boundary(b, toward: center(a))
            let dx = q.x - p.x, dy = q.y - p.y
            let length = hypot(dx, dy)
            guard length > 0.001 else { return [p, p, q, q] }
            let bend = min(26, length * 0.15) * (reversed ? -1 : 1)
            let nx = -dy / length * bend, ny = dx / length * bend
            return [p, CGPoint(x: p.x + dx * 0.33 + nx, y: p.y + dy * 0.33 + ny),
                    CGPoint(x: p.x + dx * 0.72 + nx, y: p.y + dy * 0.72 + ny), q]
        }

        mutating func direct(_ owner: UUID, _ parent: CGRect, _ child: Child, skeleton: Skeleton) {
            let p = boundary(parent, toward: center(child.rect))
            let q = boundary(child.rect, toward: center(parent))
            add(owner, child.id, [p, q], .polyline, skeleton)
        }

        /// A shared bus terminates at the inward face of each topic. An
        /// explicitly reversed subtree may have its own descendants in
        /// that short entry segment. Search just the affected subtree,
        /// pruning by its already-computed bounds, and use an orthogonal
        /// side-entry detour only when a real topic would be crossed.
        /// Normal branches take the O(1) fast path.
        func branchPath(from start: CGPoint, to child: Child, direction d: Direction) -> [CGPoint] {
            let end = childEntryFace(child, direction: d)
            let straight = [start, end]
            let near = d.along(d.face(child.envelope, outward: false))
            let gap = (near - d.along(start)) * d.sign
            guard gap > 0.5,
                  (d.along(end) - near) * d.sign > 0.5,
                  !clear(straight, descendantsOf: child.id) else { return straight }

            // Keep a readable gap between the branch stroke and the
            // neighboring topic. Even compact bracket rows reserve 7pt.
            let clearance: CGFloat = compact ? 4.5 : 7
            let entry = near - d.sign * min(clearance, gap / 2)
            let low = (d.horizontal ? child.envelope.minY : child.envelope.minX) - clearance
            let high = (d.horizontal ? child.envelope.maxY : child.envelope.maxX) + clearance
            let transverse = d.across(end)
            let anchor = d.along(center(child.rect))
            let sides = abs(low - transverse) <= abs(high - transverse) ? [low, high] : [high, low]
            for side in sides {
                let edge = side == low
                    ? (d.horizontal ? child.rect.minY : child.rect.minX)
                    : (d.horizontal ? child.rect.maxY : child.rect.maxX)
                let path = [start, d.point(entry, transverse), d.point(entry, side),
                            d.point(anchor, side), d.point(anchor, edge)]
                if clear(path, descendantsOf: child.id) { return path }
            }
            // Manually positioned descendants can surround the topic.
            // Preserve topology in that case rather than inventing a route.
            return straight
        }

        /// Standard mind-map curves are untouched. When a child grows
        /// backwards into its parent's approach lane, test the actual
        /// curve against nearby topic rectangles AND sibling subtree
        /// envelopes (which bound sibling edges, timeline axes, fishbone
        /// spines, and structural decorations). A blocked branch routes
        /// through the clear parent gutter before entering its own band.
        func avoidMixedCurve(_ curve: [CGPoint], owner: UUID, parent: CGRect,
                             child: Child, direction d: Direction) -> [CGPoint]? {
            let start = d.face(parent)
            let end = childEntryFace(child, direction: d)
            let near = d.along(d.face(child.envelope, outward: false))
            let gap = (near - d.along(start)) * d.sign
            guard curve.count == 4, gap > 2, (d.along(end) - near) * d.sign > 1 else {
                return nil
            }
            // Flatten only this exceptional branch for the collision test;
            // normal branches never visit the descendant index.
            let distance = hypot(curve[3].x - curve[0].x, curve[3].y - curve[0].y)
            guard distance.isFinite else { return nil }
            let samples = max(16, Int(ceil(min(64, distance / 12))))
            let flattened = (0...samples).map { i -> CGPoint in
                let t = CGFloat(i) / CGFloat(samples), u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, e = t * t * t
                return CGPoint(x: a * curve[0].x + b * curve[1].x + c * curve[2].x + e * curve[3].x,
                               y: a * curve[0].y + b * curve[1].y + c * curve[2].y + e * curve[3].y)
            }
            let hitsTopic = !clear(flattened, descendantsOf: owner, ignoring: child.id)
            let hitsSiblingEnvelope = !clearOfSiblingEnvelopes(flattened, owner: owner,
                                                               parent: parent, child: child)
            guard hitsTopic || hitsSiblingEnvelope else { return nil }
            // Keep the vertical corridor rail strictly inside the parent's
            // exit gutter ahead of every same-side sibling envelope.
            var nearestGap = gap
            for sibling in edgesByParent[owner] ?? [] where sibling != child.id {
                guard let env = envelopes[sibling], !env.intersects(parent) else { continue }
                let sibGap = (d.along(d.face(env, outward: false)) - d.along(start)) * d.sign
                if sibGap > 2 { nearestGap = min(nearestGap, sibGap) }
            }
            let rail = d.along(start) + d.sign * max(2, nearestGap * 0.5)
            let hub = d.point(rail, d.across(start))
            let attachment = d.point(rail, d.across(end))
            let path = [start, hub] + branchPath(from: attachment, to: child, direction: d)
            let pathClear = clear(path, descendantsOf: owner, ignoring: child.id)
                && clearOfSiblingEnvelopes(path, owner: owner, parent: parent, child: child)
            return pathClear ? path : nil
        }

        private func clearOfSiblingEnvelopes(_ path: [CGPoint], owner: UUID,
                                             parent: CGRect, child: Child) -> Bool {
            guard let siblings = edgesByParent[owner], siblings.count > 1 else { return true }
            let bounds = StructureGeometry.pointBounds(path)
            let segments = Array(zip(path, path.dropFirst()))
            func segmentHits(_ rect: CGRect, _ a: CGPoint, _ b: CGPoint) -> Bool {
                let r = rect.insetBy(dx: 0.25, dy: 0.25)
                guard r.width > 0, r.height > 0 else { return false }
                var low: CGFloat = 0, high: CGFloat = 1
                func clip(_ start: CGFloat, _ delta: CGFloat, _ min: CGFloat, _ max: CGFloat) -> Bool {
                    if abs(delta) < 0.000001 { return start > min && start < max }
                    let t0 = (min - start) / delta, t1 = (max - start) / delta
                    low = Swift.max(low, Swift.min(t0, t1))
                    high = Swift.min(high, Swift.max(t0, t1))
                    return low < high
                }
                return clip(a.x, b.x - a.x, r.minX, r.maxX)
                    && clip(a.y, b.y - a.y, r.minY, r.maxY)
            }
            for sibling in siblings where sibling != child.id {
                guard let env = envelopes[sibling],
                      !env.intersects(parent),
                      !env.intersects(child.rect) else { continue }
                let inner = env.insetBy(dx: 0.25, dy: 0.25)
                guard bounds.maxX > inner.minX, bounds.minX < inner.maxX,
                      bounds.maxY > inner.minY, bounds.minY < inner.maxY else { continue }
                for (a, b) in segments {
                    if max(a.x, b.x) <= inner.minX || min(a.x, b.x) >= inner.maxX
                        || max(a.y, b.y) <= inner.minY || min(a.y, b.y) >= inner.maxY { continue }
                    if segmentHits(env, a, b) { return false }
                }
            }
            return true
        }

        func clear(_ path: [CGPoint], descendantsOf id: UUID, ignoring target: UUID? = nil) -> Bool {
            func hits(_ rect: CGRect, _ a: CGPoint, _ b: CGPoint) -> Bool {
                // Slab clip handles both axis-aligned and sampled cubic
                // segments. Treat an edge touch as clear, since the
                // connection may legally end at a topic boundary.
                let r = rect.insetBy(dx: 0.25, dy: 0.25)
                var low: CGFloat = 0, high: CGFloat = 1
                func clip(_ start: CGFloat, _ delta: CGFloat, _ min: CGFloat, _ max: CGFloat) -> Bool {
                    if abs(delta) < 0.000001 { return start > min && start < max }
                    let t0 = (min - start) / delta, t1 = (max - start) / delta
                    low = Swift.max(low, Swift.min(t0, t1))
                    high = Swift.min(high, Swift.max(t0, t1))
                    return low < high
                }
                return clip(a.x, b.x - a.x, r.minX, r.maxX)
                    && clip(a.y, b.y - a.y, r.minY, r.maxY)
            }
            // Reject distant subtrees in O(1) before touching individual
            // segments. This matters for a wide mixed map where a sampled
            // cubic may otherwise test every segment against every sibling.
            let bounds = StructureGeometry.pointBounds(path)
            let segments = Array(zip(path, path.dropFirst()))
            func intersects(_ rect: CGRect) -> Bool {
                let inner = rect.insetBy(dx: 0.25, dy: 0.25)
                guard bounds.maxX > inner.minX, bounds.minX < inner.maxX,
                      bounds.maxY > inner.minY, bounds.minY < inner.maxY else { return false }
                for (a, b) in segments {
                    if max(a.x, b.x) <= inner.minX || min(a.x, b.x) >= inner.maxX
                        || max(a.y, b.y) <= inner.minY || min(a.y, b.y) >= inner.maxY { continue }
                    if hits(rect, a, b) { return true }
                }
                return false
            }
            func appendChildren(of owner: UUID, to pending: inout [UUID]) {
                guard let tree = childEnvelopeTrees[owner], !tree.isEmpty else {
                    pending.append(contentsOf: edgesByParent[owner] ?? [])
                    return
                }
                var buckets = [0]
                while let index = buckets.popLast() {
                    let bucket = tree[index]
                    if let child = bucket.child {
                        pending.append(child)
                    } else if intersects(bucket.bounds.insetBy(dx: -0.5, dy: -0.5)) {
                        // The padded aggregate can only add candidates. Keep
                        // all leaf tests and the original edge-touch tolerance
                        // below, including descendants of an ignored target.
                        buckets.append(bucket.right)
                        buckets.append(bucket.left)
                    }
                }
            }
            var pending: [UUID] = []
            appendChildren(of: id, to: &pending)
            while let next = pending.popLast() {
                guard let box = envelopes[next], intersects(box) else { continue }
                if next != target, let frame = layout.frames[next], intersects(frame) { return false }
                appendChildren(of: next, to: &pending)
            }
            return true
        }

        /// Orthogonal bus shared by all direct children. The rail is placed
        /// in the closest free parent–child gap, not through their envelopes.
        mutating func routeBus(_ owner: UUID, _ parent: CGRect, _ children: [Child],
                               direction d: Direction, skeleton: Skeleton) {
            let start = d.face(parent)
            let base = d.along(start)
            var regular: [(Child, CGPoint)] = []
            for child in children {
                let end = d.face(child.rect, outward: false)
                if (d.along(d.face(child.envelope, outward: false)) - base) * d.sign > 1 {
                    regular.append((child, end))
                } else {
                    direct(owner, parent, child, skeleton: skeleton)
                }
            }
            guard !regular.isEmpty else { return }
            let distance = regular.map {
                (d.along(d.face($0.0.envelope, outward: false)) - base) * d.sign
            }.min() ?? 0
            let rail = base + d.sign * distance * ((skeleton == .logic || skeleton == .logicLeft) ? 0.58 : 0.5)
            let cross = d.across(start)
            var lo = cross, hi = cross
            for (_, end) in regular { lo = min(lo, d.across(end)); hi = max(hi, d.across(end)) }
            let hub = d.point(rail, cross)
            decorate(owner, .bus, [start, hub])
            if hi - lo > 0.001 { decorate(owner, .bus, [d.point(rail, lo), d.point(rail, hi)]) }
            for (child, end) in regular {
                add(owner, child.id, branchPath(from: d.point(rail, d.across(end)), to: child,
                                                 direction: d), .polyline, skeleton)
            }
        }

        /// A smooth cubic-Bezier curly brace `{` with gentle end curls and a central
        /// cusp notch, plus one clean branch from the brace curve to each child.
        mutating func routeBracket(_ owner: UUID, _ parent: CGRect, _ children: [Child], direction d: Direction, skeleton: Skeleton) {
            let start = d.face(parent)
            let base = d.along(start)
            var regular: [(Child, CGPoint)] = []
            for child in children {
                let end = d.face(child.rect, outward: false)
                if (d.along(d.face(child.envelope, outward: false)) - base) * d.sign > 4 {
                    regular.append((child, end))
                }
                else { direct(owner, parent, child, skeleton: skeleton) }
            }
            guard !regular.isEmpty else { return }
            let nearest = regular.map {
                (d.along(d.face($0.0.envelope, outward: false)) - base) * d.sign
            }.min() ?? 0
            let rail = base + d.sign * nearest * 0.58
            let cap = min(compact ? 7 : 10, max(4, nearest * 0.22))
            let cross = d.across(start)
            var lo = cross, hi = cross
            for (child, end) in regular {
                let half = (d.horizontal ? child.rect.height : child.rect.width) / 2
                let pad = regular.count == 1 ? half * 0.65 : min(6, half * 0.25)
                lo = min(lo, d.across(end) - pad)
                hi = max(hi, d.across(end) + pad)
            }
            let waist = rail - d.sign * cap
            let tip = rail + d.sign * cap
            let bracket = StructureGeometry.curlyBracePoints(
                tip: tip, rail: rail, waist: waist,
                lo: lo, hi: hi, cross: cross,
                horizontal: d.horizontal
            )
            decorate(owner, .bracket, bracket)
            let span = max(1, hi - lo)
            let cuspCross = min(max(cross, lo + span * 0.15), hi - span * 0.15)
            decorate(owner, .bus, [start, d.point(waist, cuspCross)])
            for (child, end) in regular {
                let transverse = d.across(end)
                // Attach cleanly on the nearest sampled point of the curly brace.
                let anchor = bracket.min(by: {
                    abs(d.across($0) - transverse) < abs(d.across($1) - transverse)
                }) ?? d.point(rail, transverse)
                add(owner, child.id, branchPath(from: d.point(d.along(anchor), transverse), to: child,
                                                 direction: d), .polyline, skeleton)
            }
        }

        /// Outline-tree branches use a vertical left-hand trunk, with
        /// horizontal elbow lines terminating at each indented row.
        mutating func routeTree(_ owner: UUID, _ parent: CGRect, _ children: [Child], skeleton: Skeleton) {
            let mirrored = skeleton == .treeLeft
            let indent = min(parent.width * 0.35, compact ? 10 : 15)
            let trunk = mirrored ? parent.maxX - indent : parent.minX + indent
            let start = CGPoint(x: trunk, y: parent.maxY)
            var lastY = start.y
            for child in children {
                let end = CGPoint(x: mirrored ? child.rect.maxX : child.rect.minX, y: child.rect.midY)
                if end.y > start.y && (mirrored ? end.x < trunk - 1 : end.x > trunk + 1) {
                    lastY = max(lastY, end.y)
                    add(owner, child.id,
                        branchPath(from: CGPoint(x: trunk, y: end.y), to: child,
                                   direction: mirrored ? .left : .right), .polyline, skeleton)
                } else {
                    direct(owner, parent, child, skeleton: skeleton)
                }
            }
            if lastY > start.y { decorate(owner, .bus, [start, CGPoint(x: trunk, y: lastY)]) }
        }

        /// Timelines have a straight chronological axis, visible milestone
        /// ticks and perpendicular connectors. Both sides are supported
        /// (including explicitly moved milestones).
        mutating func routeTimeline(_ owner: UUID, _ parent: CGRect, _ children: [Child], horizontal: Bool, skeleton: Skeleton) {
            let axis: Direction = horizontal ? .right : .down
            let baseline = axis.across(center(parent))
            let near = axis.along(axis.face(parent, outward: false))
            let far = axis.along(axis.face(parent))
            let half: CGFloat = compact ? 4 : 6
            var minAlong = near, maxAlong = far
            var markerMin = near, markerMax = far
            var occupied: [(lower: CGFloat, upper: CGFloat)] = []
            var milestones: [CGFloat: Int] = [:]
            var ticks: [(along: CGFloat, lower: CGFloat, upper: CGFloat)] = []
            for child in children {
                let c = center(child.rect)
                let along = axis.along(c), across = axis.across(c)
                let crossMin = horizontal ? child.rect.minY : child.rect.minX
                let crossMax = horizontal ? child.rect.maxY : child.rect.maxX
                let alongMin = axis.along(axis.face(child.rect, outward: false))
                let alongMax = axis.along(axis.face(child.rect))
                let coversAxis = crossMin <= baseline && crossMax >= baseline
                if coversAxis { occupied.append((alongMin, alongMax)) }
                if crossMin < baseline + half && crossMax > baseline - half {
                    // A free-positioned topic can contain the old center-based
                    // arrow tip, even when its body only approaches the axis.
                    markerMin = min(markerMin, alongMin)
                    markerMax = max(markerMax, alongMax)
                }
                let junction = axis.point(along, baseline)
                if along > near && along < far {
                    // Free-positioned milestone projected inside the root:
                    // draw directly rather than pretending the root is a tick.
                    direct(owner, parent, child, skeleton: skeleton)
                    continue
                }
                minAlong = min(minAlong, along)
                maxAlong = max(maxAlong, along)
                if coversAxis {
                    // The whole rectangle matters: an off-center node can
                    // still cover the junction and would otherwise be entered
                    // from its interior by a perpendicular branch.
                    direct(owner, parent, child, skeleton: skeleton)
                } else {
                    let entryDirection: Direction = horizontal
                        ? (across > baseline ? .down : .up)
                        : (across > baseline ? .right : .left)
                    add(owner, child.id,
                        branchPath(from: junction, to: child, direction: entryDirection),
                        .polyline, skeleton)
                    // Shorten a tick at a nearby topic boundary. Shared
                    // milestones retain the clearance required on both sides.
                    let lower = across < baseline ? max(baseline - half, crossMax) : baseline - half
                    let upper = across > baseline ? min(baseline + half, crossMin) : baseline + half
                    if let index = milestones[along] {
                        ticks[index].lower = max(ticks[index].lower, lower)
                        ticks[index].upper = min(ticks[index].upper, upper)
                    } else {
                        milestones[along] = ticks.count
                        ticks.append((along, lower, upper))
                    }
                }
            }
            // Merge only actual axis occlusions. Automatic layouts have none;
            // their original continuous axis, point order and ticks survive.
            occupied.sort { $0.lower < $1.lower }
            var blocked: [(lower: CGFloat, upper: CGFloat)] = []
            for interval in occupied {
                if let last = blocked.last, interval.lower <= last.upper {
                    blocked[blocked.count - 1].upper = max(last.upper, interval.upper)
                } else { blocked.append(interval) }
            }
            func isBlocked(_ coordinate: CGFloat) -> Bool {
                var lower = 0, upper = blocked.count
                while lower < upper {
                    let middle = lower + (upper - lower) / 2
                    if blocked[middle].upper < coordinate { lower = middle + 1 }
                    else { upper = middle }
                }
                return lower < blocked.count && blocked[lower].lower <= coordinate
            }
            for tick in ticks where !isBlocked(tick.along) && tick.upper - tick.lower > 0.001 {
                decorate(owner, .tick, [axis.point(tick.along, tick.lower), axis.point(tick.along, tick.upper)])
            }
            func axisSegments(from start: CGFloat, to end: CGFloat) -> [[CGPoint]] {
                guard !blocked.isEmpty else {
                    return [[axis.point(start, baseline), axis.point(end, baseline)]]
                }
                var cursor = min(start, end)
                let limit = max(start, end)
                var segments: [[CGPoint]] = []
                for interval in blocked {
                    if interval.upper <= cursor { continue }
                    if interval.lower >= limit { break }
                    if interval.lower > cursor {
                        segments.append([axis.point(cursor, baseline), axis.point(interval.lower, baseline)])
                    }
                    cursor = max(cursor, interval.upper)
                    if cursor >= limit { break }
                }
                if cursor < limit {
                    segments.append([axis.point(cursor, baseline), axis.point(limit, baseline)])
                }
                return start <= end ? segments : segments.reversed().map { Array($0.reversed()) }
            }
            let tail: CGFloat = compact ? 10 : 16
            if maxAlong > far {
                let end = max(maxAlong, markerMax) + tail
                for points in axisSegments(from: far, to: end) { decorate(owner, .axis, points) }
                decorate(owner, .axis, [axis.point(end - 7, baseline - 4),
                                        axis.point(end, baseline), axis.point(end - 7, baseline + 4)])
            }
            if minAlong < near {
                let end = min(minAlong, markerMin) - tail
                for points in axisSegments(from: near, to: end) { decorate(owner, .axis, points) }
            }
        }

        /// Fishbone roots are the effect/head. Every rib joins one shared
        /// horizontal spine at the reserved projection from the layout
        /// solver, slanting toward the head at a 0.65:1 horizontal/vertical
        /// ratio (rather than a perpendicular timeline connector).
        mutating func routeFishbone(_ owner: UUID, _ parent: CGRect, _ children: [Child],
                                    direction d: Direction, skeleton: Skeleton) {
            let start = d.face(parent)
            let y = parent.midY
            var tailX = start.x
            for child in children {
                let c = center(child.rect)
                let projection = 0.65 * abs(c.y - y)
                let ideal = c.x - d.sign * projection
                let x = d.sign > 0 ? max(start.x, ideal) : min(start.x, ideal)
                guard (c.x - start.x) * d.sign > 0, abs(c.y - y) > 0.001 else {
                    direct(owner, parent, child, skeleton: skeleton)
                    continue
                }
                let junction = CGPoint(x: x, y: y)
                let end = boundary(child.rect, toward: junction)
                var points = [junction, end]
                if !clear(points, descendantsOf: child.id) {
                    // Preserve ordinary inclined ribs. Only a mixed subtree
                    // blocking the rib needs the existing side-entry route.
                    let candidate = branchPath(from: junction, to: child,
                                               direction: c.y > y ? .down : .up)
                    let hasDiagonal = zip(candidate, candidate.dropFirst()).contains { a, b in
                        abs(a.x - b.x) > 0.001 && abs(a.y - b.y) > 0.001
                    }
                    if hasDiagonal {
                        // Manually moved siblings may occupy an otherwise
                        // reserved gutter. Reuse the envelope broad phase so
                        // wide mixed fishbones do not rescan every sibling.
                        if children.count >= 16, childEnvelopeTrees[owner] == nil {
                            childEnvelopeTrees[owner] = envelopeTree(children.map(\.id))
                        }
                        if clear(candidate, descendantsOf: owner, ignoring: child.id) {
                            points = candidate
                        }
                    }
                }
                add(owner, child.id, points, .polyline, skeleton)
                // Extend to the projection, not to the child center.
                tailX = d.sign > 0 ? max(tailX, x) : min(tailX, x)
            }
            let tipX = tailX + d.sign * (compact ? 14 : 23)
            if abs(tipX - start.x) > 0.001 {
                decorate(owner, .spine, [start, CGPoint(x: tipX, y: y)])
                // A small open tail fin distinguishes the fishbone from
                // a directional timeline arrow. The root is its head.
                let fin: CGFloat = compact ? 5 : 8
                decorate(owner, .spine, [CGPoint(x: tipX + d.sign * fin, y: y - fin),
                                         CGPoint(x: tipX, y: y),
                                         CGPoint(x: tipX + d.sign * fin, y: y + fin)])
            }
        }

        /// Matrix cells follow the layout solver's row-major columns.
        /// Cell bounds contain entire descendant envelopes and are aligned
        /// per row and column, so nested mixed diagrams remain inside cells.
        mutating func routeMatrix(_ owner: UUID, _ parent: CGRect, _ children: [Child], skeleton: Skeleton) {
            let transposed = skeleton == .matrixColumn
            let d: Direction = transposed ? .right : .down
            let laneCount = max(1, Int(ceil(sqrt(Double(children.count)))))
            let otherCount = (children.count + laneCount - 1) / laneCount
            let columns = transposed ? otherCount : laneCount
            let rows = transposed ? laneCount : otherCount
            func lane(_ index: Int) -> (Int, Int) {
                transposed ? (index / rows, index % rows) : (index % columns, index / columns)
            }
            var xMin = Array(repeating: CGFloat.infinity, count: columns)
            var xMax = Array(repeating: -CGFloat.infinity, count: columns)
            var yMin = Array(repeating: CGFloat.infinity, count: rows)
            var yMax = Array(repeating: -CGFloat.infinity, count: rows)
            for (index, child) in children.enumerated() {
                let (col, row) = lane(index)
                xMin[col] = min(xMin[col], child.envelope.minX)
                xMax[col] = max(xMax[col], child.envelope.maxX)
                yMin[row] = min(yMin[row], child.envelope.minY)
                yMax[row] = max(yMax[row], child.envelope.maxY)
            }
            let desiredPadding: CGFloat = compact ? 3 : 6
            var xPad = desiredPadding, yPad = desiredPadding
            for i in 1..<columns {
                xPad = min(xPad, max(0, (xMin[i] - xMax[i - 1]) * 0.4))
            }
            for i in 1..<rows {
                yPad = min(yPad, max(0, (yMin[i] - yMax[i - 1]) * 0.4))
            }
            var grid = CGRect.null
            for (index, child) in children.enumerated() {
                let (col, row) = lane(index)
                let aligned = CGRect(x: xMin[col], y: yMin[row],
                                     width: xMax[col] - xMin[col], height: yMax[row] - yMin[row])
                    .insetBy(dx: -xPad, dy: -yPad)
                let cell = layout.cellGroups[owner]?[child.id] ?? aligned.union(child.envelope)
                grid = grid.union(cell)
                decorate(owner, .matrixCell, rect: cell)
                let end = d.face(child.rect, outward: false)
                let start = d.point(d.along(d.face(cell, outward: false)), d.across(end))
                if abs(d.along(end) - d.along(start)) > 0.001 {
                    // A reversed subtree can sit between the cell border and
                    // its topic. Use the same reserved side gutter as mixed
                    // tree tables instead of drawing through descendant text.
                    add(owner, child.id, branchPath(from: start, to: child, direction: d),
                        .polyline, skeleton)
                } else {
                    let secondary: Direction = transposed ? .down : .right
                    let p = secondary.face(child.rect, outward: false)
                    let q = secondary.point(secondary.along(secondary.face(cell, outward: false)), secondary.across(p))
                    add(owner, child.id, branchPath(from: q, to: child, direction: secondary),
                        .polyline, skeleton)
                }
            }
            guard !grid.isNull else { return }
            let start = d.face(parent)
            let along = d.along(d.face(grid, outward: false))
            let gap = along - d.along(start)
            let lo = transposed ? grid.minY : grid.minX
            let hi = transposed ? grid.maxY : grid.maxX
            if gap > 2 {
                let header = along - min(compact ? 5 : 9, gap * 0.45)
                let cross = min(max(d.across(start), lo), hi)
                decorate(owner, .matrixHeader,
                         [d.point(along, lo), d.point(header, lo), d.point(header, hi), d.point(along, hi)])
                decorate(owner, .bus, [start, d.point(header, d.across(start)), d.point(header, cross)])
            }
        }

        /// A hierarchical tree table is NOT a matrix: the layout reserves
        /// one header cell per node spanning its entire direct-child band.
        /// Exact cells are emitted once per visible topic, including leaves;
        /// children stay in the next depth column (or transposed row).
        mutating func routeTreeTable(_ owner: UUID, _ parent: CGRect, _ children: [Child], skeleton: Skeleton) {
            let d: Direction = skeleton == .treeTable ? .right : .down
            let padding: CGFloat = compact ? 3 : 5
            let ownerCell = layout.cellGroups[owner]?[owner] ?? parent.insetBy(dx: -padding, dy: -padding)
            emitTableCell(owner, rect: ownerCell, header: true)
            for child in children {
                let cell = layout.cellGroups[owner]?[child.id] ?? child.rect.insetBy(dx: -padding, dy: -padding)
                // Owner-specific rectangles are essential in mixed layouts.
                // Emit the child slot even if it contains another structure;
                // identical nested header rectangles are deduplicated.
                let isTableParent = tableOwners[child.id] == skeleton
                    && edgesByParent[child.id]?.isEmpty == false
                emitTableCell(child.id, rect: cell, header: isTableParent)
                let start = d.face(ownerCell)
                let end = d.face(child.rect, outward: false)
                let cellEntry = d.point(d.along(d.face(cell, outward: false)), d.across(end))
                // A merged terminal cell may contain a reversed structure.
                // Reuse the reserved side-entry gutter instead of crossing
                // that child's descendants on the way to its topic frame.
                let entryPath = branchPath(from: cellEntry, to: child, direction: d)
                let gap = d.along(cellEntry) - d.along(start)
                if gap > 0.5 {
                    // Connect the parent-cell border to the child row
                    // in the narrow gap without crossing other cells.
                    let rail = d.along(start) + gap / 2
                    let childCross = d.across(end)
                    let parentLo = d.horizontal ? ownerCell.minY : ownerCell.minX
                    let parentHi = d.horizontal ? ownerCell.maxY : ownerCell.maxX
                    let joinCross = min(max(childCross, parentLo), parentHi)
                    let approach = [d.point(d.along(start), joinCross), d.point(rail, joinCross),
                                    d.point(rail, childCross)]
                    add(owner, child.id, approach + entryPath, .polyline, skeleton)
                } else {
                    // Touching Tree Table cells encode their parent-child
                    // relationship purely by shared cell borders — emit a
                    // zero-length suppressed connector (empty CGPath) so no
                    // dangling internal stub wire is drawn inside the cell.
                    add(owner, child.id, [cellEntry, cellEntry], .polyline, skeleton)
                }
            }
        }

        mutating func emitTableCell(_ id: UUID, rect: CGRect, header: Bool) {
            guard valid(rect), !(emittedTableCells[id] ?? []).contains(rect) else { return }
            emittedTableCells[id, default: []].append(rect)
            decorate(id, header ? .matrixHeader : .matrixCell, rect: rect)
        }
    }
}
