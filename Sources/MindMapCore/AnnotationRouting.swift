import Foundation
import CoreGraphics

public extension AnnotationLayout {
    /// Routes a summary connector in untransformed world coordinates.
    ///
    /// Gaps of at most 12pt have no connector. A clear straight route keeps the
    /// nearest point on the label and stops 4pt before it, matching the renderer's
    /// existing geometry. Detours also end at that same point.
    ///
    /// Finite topic bodies and the label are never crossed through their strict
    /// interiors; touching an edge is allowed. Detour corners prefer 4pt of
    /// clearance, with original corners as a fallback for narrow passages.
    /// Empty or invalid body frames are ignored. Invalid endpoints, nonfinite or
    /// insufficiently precise route arithmetic, or an endpoint inside a body
    /// produce an empty path. The 4pt gap must remain representable, and a
    /// positive body interval must not collapse into a numerical edge touch.
    ///
    /// Work is bounded: at most 25 local obstacles including the label, 102
    /// vertices per candidate graph, six local expansions, and 1,000,000
    /// rectangle checks after the straight-route scan. Clear routes take O(N);
    /// blocked routes sort the unique bodies once, then use only bounded local
    /// graphs. Exhausting these limits, finding no route in those graphs, or
    /// failing full-body validation returns empty, never an unchecked fallback.
    /// Empty therefore means no supported clear route was found, not a proof
    /// that no geometric route exists.
    static func summaryConnector(from start: CGPoint, to label: CGRect,
                                 avoiding obstacles: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        guard start.x.isFinite, start.y.isFinite,
              let labelBounds = SummaryRoutingBounds(label) else { return path }
        let nearest = CGPoint(x: min(labelBounds.maxX, max(labelBounds.minX, start.x)),
                              y: min(labelBounds.maxY, max(labelBounds.minY, start.y)))
        let dx = nearest.x - start.x, dy = nearest.y - start.y
        let distance = hypot(dx, dy)
        guard dx.isFinite, dy.isFinite, distance.isFinite, distance > 12 else { return path }
        let end = CGPoint(x: nearest.x - dx / distance * 4,
                          y: nearest.y - dy / distance * 4)
        let gap = hypot(nearest.x - end.x, nearest.y - end.y)
        guard end.x.isFinite, end.y.isFinite, gap.isFinite, abs(gap - 4) <= 0.000_001,
              let crossesLabel = labelBounds.intersectsSegment(from: start, to: end),
              !crossesLabel else { return path }

        var seen: Set<SummaryRoutingBounds> = [labelBounds]
        var all = [labelBounds]
        var local = Set<SummaryRoutingBounds>()
        // The common short gap returned before touching the obstacle collection.
        // Clear longer segments need neither a graph nor sorting.
        for rect in obstacles {
            guard let body = SummaryRoutingBounds(rect) else { continue }
            guard !body.containsInterior(start), !body.containsInterior(end) else { return path }
            guard seen.insert(body).inserted else { continue }
            all.append(body)
            guard let blocked = body.intersectsSegment(from: start, to: end) else { return path }
            if blocked { local.insert(body) }
        }
        if local.isEmpty {
            path.move(to: start)
            path.addLine(to: end)
            return path
        }

        // Canonical order also makes the bounded work independent of input
        // ordering or duplicate frames. Only the blocked case pays for sorting.
        all.sort(by: SummaryRoutingBounds.ordered)
        local.insert(labelBounds)
        var budget = SummaryRoutingBudget()
        for _ in 0..<SummaryRouting.maximumExpansions {
            guard local.count <= SummaryRouting.maximumObstacles else { return path }
            let bodies = local.sorted(by: SummaryRoutingBounds.ordered)
            var search = SummaryRouting.shortestRoute(from: start, to: end,
                                                     around: bodies, clearance: 4, budget: &budget)
            if case .disconnected = search {
                search = SummaryRouting.shortestRoute(from: start, to: end,
                                                      around: bodies, clearance: 0, budget: &budget)
            }
            guard case .found(let points) = search,
                  let blockers = SummaryRouting.blockers(on: points, among: all, budget: &budget)
            else { return path }
            if blockers.isEmpty {
                path.move(to: start)
                for point in points.dropFirst() { path.addLine(to: point) }
                return path
            }
            let previousCount = local.count
            local.formUnion(blockers)
            // Local edges were already checked; no new blocker means that this
            // candidate cannot be repaired by expanding the supported graph.
            guard local.count > previousCount else { return path }
        }
        return path
    }

    /// World-space rectangle occupied by a summary's curly brace strip.
    static func summaryBraceRect(for groupEnvelope: CGRect, rootMidX: CGFloat) -> CGRect {
        guard !groupEnvelope.isNull, !groupEnvelope.isInfinite,
              groupEnvelope.width > 0, groupEnvelope.height > 0 else { return .null }
        let x = groupEnvelope.midX < rootMidX ? groupEnvelope.minX - 39 : groupEnvelope.maxX + 15
        return CGRect(x: x, y: groupEnvelope.minY, width: 24, height: groupEnvelope.height)
    }

    /// Computes an obstacle-avoiding, proportionally bounded cubic Bezier curve
    /// between `sourceFrame` and `targetFrame`, steering clear of topics, summary
    /// braces, summary labels, callouts, task pills, matrix cells, unrelated
    /// boundaries, and branch edges without runaway outer loops.
    static func relationshipCurve(
        from sourceFrame: CGRect,
        to targetFrame: CGRect,
        sourceID: UUID,
        targetID: UUID,
        labelSize: CGSize = .zero,
        obstacles: RelationshipRoutingObstacles
    ) -> RelationshipCurve {
        let a = sourceFrame
        let b = targetFrame
        let dx = b.midX - a.midX
        let dy = b.midY - a.midY
        let vertical = abs(dy) > abs(dx)
        let length = hypot(dx, dy)
        let reach = max(32, min(112, length * 0.30))
        let maxArchOffset = min(196, max(76, length * 0.52))

        var alternatives: [RelationshipCurve] = []
        alternatives.reserveCapacity(32)

        // 1. Monotonic outer arch curves with proportionally bounded excursion.
        for multiplier: CGFloat in [0.55, 0.90, 1.30, 1.75, 2.25] {
            let offset = min(maxArchOffset, reach * multiplier)
            for sign: CGFloat in [-1, 1] {
                if vertical {
                    let p = CGPoint(x: sign > 0 ? a.maxX : a.minX, y: a.midY)
                    let q = CGPoint(x: sign > 0 ? b.maxX : b.minX, y: b.midY)
                    let edge = sign > 0 ? max(p.x, q.x) + offset : min(p.x, q.x) - offset
                    alternatives.append(RelationshipCurve(
                        a: p, b: q,
                        c1: CGPoint(x: edge, y: p.y),
                        c2: CGPoint(x: edge, y: q.y)
                    ))
                } else {
                    let p = CGPoint(x: a.midX, y: sign > 0 ? a.maxY : a.minY)
                    let q = CGPoint(x: b.midX, y: sign > 0 ? b.maxY : b.minY)
                    let edge = sign > 0 ? max(p.y, q.y) + offset : min(p.y, q.y) - offset
                    alternatives.append(RelationshipCurve(
                        a: p, b: q,
                        c1: CGPoint(x: p.x, y: edge),
                        c2: CGPoint(x: q.x, y: edge)
                    ))
                }
            }
        }

        // 2. Smooth facing-edge S-curves / gentle arches bounded within major-axis span.
        let dirX: CGFloat = dx >= 0 ? 1 : -1
        let dirY: CGFloat = dy >= 0 ? 1 : -1
        if !vertical, abs(dx) > 36 {
            let p = CGPoint(x: dirX > 0 ? a.maxX : a.minX, y: a.midY)
            let q = CGPoint(x: dirX > 0 ? b.minX : b.maxX, y: b.midY)
            let spanX = q.x - p.x
            if spanX * dirX > 20 {
                for bowSign: CGFloat in [-1, 1] {
                    for bowScale: CGFloat in [0.35, 0.75, 1.25] {
                        let bow = bowSign * min(maxArchOffset, reach * bowScale)
                        alternatives.append(RelationshipCurve(
                            a: p, b: q,
                            c1: CGPoint(x: p.x + spanX * 0.30, y: p.y + bow),
                            c2: CGPoint(x: q.x - spanX * 0.30, y: q.y + bow)
                        ))
                    }
                }
            }
        } else if vertical, abs(dy) > 36 {
            let p = CGPoint(x: a.midX, y: dirY > 0 ? a.maxY : a.minY)
            let q = CGPoint(x: b.midX, y: dirY > 0 ? b.minY : b.maxY)
            let spanY = q.y - p.y
            if spanY * dirY > 20 {
                for bowSign: CGFloat in [-1, 1] {
                    for bowScale: CGFloat in [0.35, 0.75, 1.25] {
                        let bow = bowSign * min(maxArchOffset, reach * bowScale)
                        alternatives.append(RelationshipCurve(
                            a: p, b: q,
                            c1: CGPoint(x: p.x + bow, y: p.y + spanY * 0.30),
                            c2: CGPoint(x: q.x + bow, y: q.y - spanY * 0.30)
                        ))
                    }
                }
            }
        }

        // 3. Mixed-face L-curves exiting cleanly toward the target.
        let handleX = min(reach * 1.25, max(40, abs(dx) * 0.45))
        let handleY = min(reach * 1.25, max(40, abs(dy) * 0.45))
        let pVert = CGPoint(x: a.midX, y: dirY > 0 ? a.maxY : a.minY)
        let qSide = CGPoint(x: dirX > 0 ? b.minX : b.maxX, y: b.midY)
        alternatives.append(RelationshipCurve(
            a: pVert, b: qSide,
            c1: CGPoint(x: pVert.x, y: pVert.y + dirY * handleY),
            c2: CGPoint(x: qSide.x - dirX * handleX, y: qSide.y)
        ))
        let pSide = CGPoint(x: dirX > 0 ? a.maxX : a.minX, y: a.midY)
        let qVert = CGPoint(x: b.midX, y: dirY > 0 ? b.minY : b.maxY)
        alternatives.append(RelationshipCurve(
            a: pSide, b: qVert,
            c1: CGPoint(x: pSide.x + dirX * handleX, y: pSide.y),
            c2: CGPoint(x: qVert.x, y: qVert.y - dirY * handleY)
        ))

        let endpointsBox = a.union(b)
        let sampleCount = 28
        let invSampleCount = 1.0 / CGFloat(sampleCount)

        func penalty(_ c: RelationshipCurve, index: Int) -> Int {
            let curveBox = c.bounds
            // Prefer tighter, proportional arcs when obstacle scores are equal.
            let excursionX = max(0, endpointsBox.minX - curveBox.minX) + max(0, curveBox.maxX - endpointsBox.maxX)
            let excursionY = max(0, endpointsBox.minY - curveBox.minY) + max(0, curveBox.maxY - endpointsBox.maxY)
            var score = index + Int((excursionX + excursionY) / 28)

            var samples: [CGPoint] = []
            samples.reserveCapacity(sampleCount - 1)
            for step in 1..<sampleCount {
                samples.append(c.point(CGFloat(step) * invSampleCount))
            }

            // Topic rectangles — heavy penalty so curves never slice through topic boxes.
            for (id, frame) in obstacles.topicFrames where id != sourceID && id != targetID {
                let padded = frame.insetBy(dx: -8, dy: -8)
                guard padded.intersects(curveBox) else { continue }
                for pt in samples where padded.contains(pt) { score += 65 }
            }

            // Below-title task metadata pills — avoid slicing pills.
            for pr in obstacles.taskPills where pr.intersects(curveBox) {
                let padded = pr.insetBy(dx: -4, dy: -4)
                for pt in samples where padded.contains(pt) { score += 65 }
            }

            // Matrix & tree-table cells — strongly avoid cutting across unrelated cells.
            for mr in obstacles.matrixCells where mr.intersects(curveBox) {
                let containsEndpoint = mr.intersects(a) || mr.intersects(b)
                if !containsEndpoint {
                    let padded = mr.insetBy(dx: -3, dy: -3)
                    for pt in samples where padded.contains(pt) { score += 32 }
                } else {
                    for pt in samples.dropFirst(2).dropLast(2) where mr.contains(pt) { score += 10 }
                }
            }

            // Branch edges — avoid slicing across unrelated branch lines.
            for edge in obstacles.branchEdges where edge.bounds.intersects(curveBox) {
                guard edge.child != sourceID && edge.child != targetID &&
                      edge.parent != sourceID && edge.parent != targetID else { continue }
                for pt in samples where edge.bounds.contains(pt) {
                    if !edge.points.isEmpty {
                        for gp in edge.points {
                            if hypot(pt.x - gp.x, pt.y - gp.y) < 10 { score += 6; break }
                        }
                    } else {
                        score += 3
                    }
                }
            }

            // Unrelated boundaries — only penalize crossing boundaries that contain
            // NEITHER endpoint (never force a curve between two co-bounded topics to
            // loop 280px outside its own boundary).
            for br in obstacles.boundaryBoxes where br.intersects(curveBox) {
                let containsSource = br.contains(a)
                let containsTarget = br.contains(b)
                if !containsSource && !containsTarget {
                    for pt in samples where br.contains(pt) { score += 14 }
                }
            }

            // Summary braces — heavy penalty so curves never cut through curly braces.
            for brace in obstacles.summaryBraces where brace.intersects(curveBox) {
                let padded = brace.insetBy(dx: -6, dy: -6)
                for pt in samples where padded.contains(pt) { score += 85 }
            }

            // Callouts & summary labels — heavy penalty.
            for cr in obstacles.callouts where cr.intersects(curveBox) {
                let padded = cr.insetBy(dx: -6, dy: -6)
                for pt in samples where padded.contains(pt) { score += 55 }
            }
            for sr in obstacles.summaryLabels where sr.intersects(curveBox) {
                let padded = sr.insetBy(dx: -6, dy: -6)
                for pt in samples where padded.contains(pt) { score += 65 }
            }

            // Relationship label pill clearance at curve midpoint.
            if labelSize.width > 0 && labelSize.height > 0 {
                let mid = c.point(0.5)
                let label = CGRect(
                    x: mid.x - labelSize.width / 2 - 9,
                    y: mid.y - labelSize.height / 2 - 5,
                    width: labelSize.width + 18,
                    height: labelSize.height + 10
                )
                for (_, frame) in obstacles.topicFrames {
                    if frame.insetBy(dx: -6, dy: -4).intersects(label) { score += 120 }
                }
                for mr in obstacles.matrixCells where mr.intersects(label) { score += 55 }
                for edge in obstacles.branchEdges where edge.bounds.intersects(label) { score += 22 }
                for brace in obstacles.summaryBraces where brace.insetBy(dx: -6, dy: -6).intersects(label) { score += 110 }
                for cr in obstacles.callouts where cr.intersects(label) { score += 80 }
                for sr in obstacles.summaryLabels where sr.intersects(label) { score += 90 }
                for pr in obstacles.taskPills where pr.intersects(label) { score += 100 }
            }
            return score
        }

        var best = alternatives[0]
        var bestScore = penalty(best, index: 0)
        for (idx, candidate) in alternatives.enumerated().dropFirst() {
            let next = penalty(candidate, index: idx)
            if next < bestScore {
                best = candidate
                bestScore = next
            }
        }
        return best
    }

    /// Convenience overload computing a relationship curve directly from
    /// sheet, layout, and annotation placements.
    static func relationshipCurve(
        for relationship: Relationship,
        in sheet: Sheet,
        layout: LayoutResult,
        placements: AnnotationPlacements? = nil,
        labelSize: CGSize = .zero
    ) -> RelationshipCurve? {
        guard let a = layout.frames[relationship.source],
              let b = layout.frames[relationship.target] else { return nil }
        let resolvedPlacements = placements ?? AnnotationLayout.compute(sheet, layout: layout)
        let rootMidX = layout.frames[sheet.root.id]?.midX ?? 0
        let boundaryBoxes = sheet.boundaries.compactMap { boundary -> CGRect? in
            let env = AnnotationLayout.groupEnvelope(for: boundary.topics, in: sheet, layout: layout)
            let box = AnnotationLayout.boundaryBox(for: env)
            return box.isNull ? nil : box
        }
        let summaryBraces = sheet.summaries.compactMap { summary -> CGRect? in
            let env = AnnotationLayout.groupEnvelope(for: summary.topics, in: sheet, layout: layout)
            let brace = AnnotationLayout.summaryBraceRect(for: env, rootMidX: rootMidX)
            return brace.isNull ? nil : brace
        }
        let descTasks = AnnotationLayout.descendantTaskCounts(in: sheet)
        let taskPills = sheet.allTopics.compactMap { topic -> CGRect? in
            guard let frame = layout.frames[topic.id] else { return nil }
            return AnnotationLayout.taskMetadataPillRect(
                for: topic,
                frame: frame,
                descendantTaskCount: descTasks[topic.id] ?? 0
            )
        }
        let scene = StructureGeometry.compute(sheet, layout: layout)
        let branchEdges = scene.connections.map { conn -> RelationshipEdgeObstacle in
            var minX = CGFloat.infinity, minY = CGFloat.infinity
            var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
            for p in conn.points {
                minX = min(minX, p.x); minY = min(minY, p.y)
                maxX = max(maxX, p.x); maxY = max(maxY, p.y)
            }
            let bounds = (minX <= maxX && minY <= maxY)
                ? CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
                : .null
            return RelationshipEdgeObstacle(parent: conn.parent, child: conn.child, bounds: bounds, points: conn.points)
        }
        let matrixCells = scene.decorations.compactMap { dec -> CGRect? in
            guard dec.kind == .matrixCell || dec.kind == .matrixHeader else { return nil }
            return dec.rect
        }
        let obstacles = RelationshipRoutingObstacles(
            topicFrames: layout.frames,
            boundaryBoxes: boundaryBoxes,
            summaryBraces: summaryBraces,
            summaryLabels: Array(resolvedPlacements.summaryLabels.values),
            callouts: Array(resolvedPlacements.callouts.values),
            taskPills: taskPills,
            matrixCells: matrixCells,
            branchEdges: branchEdges
        )
        let base = relationshipCurve(
            from: a,
            to: b,
            sourceID: relationship.source,
            targetID: relationship.target,
            labelSize: labelSize,
            obstacles: obstacles
        )
        return RelationshipCurve(
            a: base.a,
            b: base.b,
            c1: relationship.control1 ?? base.c1,
            c2: relationship.control2 ?? base.c2
        )
    }
}

/// Cubic Bezier curve for a cross-branch relationship in world coordinates.
public struct RelationshipCurve: Equatable, Sendable {
    public let a: CGPoint
    public let b: CGPoint
    public let c1: CGPoint
    public let c2: CGPoint

    public init(a: CGPoint, b: CGPoint, c1: CGPoint, c2: CGPoint) {
        self.a = a
        self.b = b
        self.c1 = c1
        self.c2 = c2
    }

    public func point(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        let uu = u * u
        let tt = t * t
        return CGPoint(
            x: uu * u * a.x + 3 * uu * t * c1.x + 3 * u * tt * c2.x + tt * t * b.x,
            y: uu * u * a.y + 3 * uu * t * c1.y + 3 * u * tt * c2.y + tt * t * b.y
        )
    }

    public var bounds: CGRect {
        var minX = min(a.x, b.x), maxX = max(a.x, b.x)
        var minY = min(a.y, b.y), maxY = max(a.y, b.y)
        for step in 1..<16 {
            let p = point(CGFloat(step) / 16)
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Branch edge obstacle descriptor for relationship curve routing.
public struct RelationshipEdgeObstacle: Sendable {
    public let parent: UUID
    public let child: UUID
    public let bounds: CGRect
    public let points: [CGPoint]

    public init(parent: UUID, child: UUID, bounds: CGRect, points: [CGPoint]) {
        self.parent = parent
        self.child = child
        self.bounds = bounds
        self.points = points
    }
}

/// World-space obstacle set consumed by `AnnotationLayout.relationshipCurve`.
public struct RelationshipRoutingObstacles: Sendable {
    public var topicFrames: [UUID: CGRect]
    public var boundaryBoxes: [CGRect]
    public var summaryBraces: [CGRect]
    public var summaryLabels: [CGRect]
    public var callouts: [CGRect]
    public var taskPills: [CGRect]
    public var matrixCells: [CGRect]
    public var branchEdges: [RelationshipEdgeObstacle]

    public init(
        topicFrames: [UUID: CGRect] = [:],
        boundaryBoxes: [CGRect] = [],
        summaryBraces: [CGRect] = [],
        summaryLabels: [CGRect] = [],
        callouts: [CGRect] = [],
        taskPills: [CGRect] = [],
        matrixCells: [CGRect] = [],
        branchEdges: [RelationshipEdgeObstacle] = []
    ) {
        self.topicFrames = topicFrames
        self.boundaryBoxes = boundaryBoxes
        self.summaryBraces = summaryBraces
        self.summaryLabels = summaryLabels
        self.callouts = callouts
        self.taskPills = taskPills
        self.matrixCells = matrixCells
        self.branchEdges = branchEdges
    }
}

private struct SummaryRoutingBounds: Hashable {
    let minX: CGFloat
    let minY: CGFloat
    let maxX: CGFloat
    let maxY: CGFloat

    init?(_ rect: CGRect) {
        guard !rect.isNull, !rect.isInfinite, rect.width > 0, rect.height > 0,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite,
              rect.minX < rect.maxX, rect.minY < rect.maxY else { return nil }
        minX = rect.minX
        minY = rect.minY
        maxX = rect.maxX
        maxY = rect.maxY
    }

    static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
        if lhs.minY != rhs.minY { return lhs.minY < rhs.minY }
        if lhs.maxX != rhs.maxX { return lhs.maxX < rhs.maxX }
        return lhs.maxY < rhs.maxY
    }

    func containsInterior(_ point: CGPoint) -> Bool {
        point.x > minX && point.x < maxX && point.y > minY && point.y < maxY
    }

    /// nil denotes unsupported arithmetic; false includes edge/corner contact.
    /// Open slab intervals preserve even arbitrarily thin positive-size bodies.
    func intersectsSegment(from a: CGPoint, to b: CGPoint) -> Bool? {
        let dx = b.x - a.x, dy = b.y - a.y
        guard dx.isFinite, dy.isFinite else { return nil }
        if max(a.x, b.x) <= minX || min(a.x, b.x) >= maxX ||
            max(a.y, b.y) <= minY || min(a.y, b.y) >= maxY { return false }
        var lower: CGFloat = 0, upper: CGFloat = 1
        for (origin, delta, minimum, maximum) in [
            (a.x, dx, minX, maxX), (a.y, dy, minY, maxY)
        ] {
            if delta == 0 {
                guard origin > minimum, origin < maximum else { return false }
                continue
            }
            let firstOffset = minimum - origin, lastOffset = maximum - origin
            // A positive slab can collapse during translation or division.
            // Insufficient precision is unsupported, never a clear edge touch.
            guard firstOffset.isFinite, lastOffset.isFinite,
                  firstOffset != lastOffset else { return nil }
            let first = firstOffset / delta, last = lastOffset / delta
            guard first.isFinite, last.isFinite, first != last else { return nil }
            lower = max(lower, min(first, last))
            upper = min(upper, max(first, last))
            if lower >= upper { return false }
        }
        return lower < upper
    }
}

private struct SummaryRoutingPoint: Hashable {
    let x: CGFloat
    let y: CGFloat
    init(_ point: CGPoint) { x = point.x; y = point.y }
}

private struct SummaryRoutingBudget {
    private var remaining = 1_000_000
    mutating func take() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}

private enum SummaryRoutingSearch {
    case found([CGPoint])
    case disconnected
    case unsupported
}

private enum SummaryRouting {
    static let maximumObstacles = 25
    static let maximumVertices = 102
    static let maximumExpansions = 6

    static func shortestRoute(from start: CGPoint, to end: CGPoint,
                              around bodies: [SummaryRoutingBounds], clearance: CGFloat,
                              budget: inout SummaryRoutingBudget) -> SummaryRoutingSearch {
        var seen: Set<SummaryRoutingPoint> = [SummaryRoutingPoint(start), SummaryRoutingPoint(end)]
        var corners: [CGPoint] = []
        corners.reserveCapacity(bodies.count * 4)
        for body in bodies {
            let left = body.minX - clearance, right = body.maxX + clearance
            let top = body.minY - clearance, bottom = body.maxY + clearance
            guard left.isFinite, right.isFinite, top.isFinite, bottom.isFinite else { return .unsupported }
            for point in [CGPoint(x: left, y: top), CGPoint(x: left, y: bottom),
                          CGPoint(x: right, y: top), CGPoint(x: right, y: bottom)] {
                guard seen.insert(SummaryRoutingPoint(point)).inserted else { continue }
                var inside = false
                for other in bodies {
                    guard budget.take() else { return .unsupported }
                    if other.containsInterior(point) { inside = true; break }
                }
                if !inside { corners.append(point) }
            }
        }
        corners.sort {
            $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x
        }
        let points = [start, end] + corners
        guard points.count <= maximumVertices else { return .unsupported }
        var distances = [CGFloat](repeating: .infinity, count: points.count)
        var previous = [Int](repeating: -1, count: points.count)
        var settled = [Bool](repeating: false, count: points.count)
        distances[0] = 0

        // A dense local Dijkstra search evaluates visibility only when relaxing
        // an improving edge. No global N-by-N graph or mutable cache is built.
        for _ in points.indices {
            var next: Int?
            for index in points.indices where !settled[index] && distances[index].isFinite {
                if let current = next {
                    if distances[index] < distances[current] { next = index }
                } else { next = index }
            }
            guard let current = next else { return .disconnected }
            if current == 1 {
                var reversed: [CGPoint] = []
                var cursor = current
                for _ in points.indices {
                    reversed.append(points[cursor])
                    if cursor == 0 { return .found(Array(reversed.reversed())) }
                    guard previous[cursor] >= 0 else { return .unsupported }
                    cursor = previous[cursor]
                }
                return .unsupported
            }
            settled[current] = true
            for index in points.indices where !settled[index] {
                let dx = points[index].x - points[current].x
                let dy = points[index].y - points[current].y
                let length = hypot(dx, dy)
                let candidate = distances[current] + length
                guard dx.isFinite, dy.isFinite, length.isFinite, candidate.isFinite else { return .unsupported }
                guard length > 0, candidate < distances[index] else { continue }
                var clear = true
                for body in bodies {
                    guard budget.take() else { return .unsupported }
                    guard let blocked = body.intersectsSegment(from: points[current], to: points[index])
                    else { return .unsupported }
                    if blocked { clear = false; break }
                }
                if clear {
                    distances[index] = candidate
                    previous[index] = current
                }
            }
        }
        return .disconnected
    }

    static func blockers(on points: [CGPoint], among bodies: [SummaryRoutingBounds],
                         budget: inout SummaryRoutingBudget) -> Set<SummaryRoutingBounds>? {
        var result = Set<SummaryRoutingBounds>()
        for body in bodies {
            for (a, b) in zip(points, points.dropFirst()) {
                guard budget.take(),
                      let blocked = body.intersectsSegment(from: a, to: b) else { return nil }
                if blocked { result.insert(body); break }
            }
        }
        return result
    }
}
