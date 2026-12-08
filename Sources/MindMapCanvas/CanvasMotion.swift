import Foundation
import CoreGraphics
import MindMapCore

/// Time-based curves shared by the native canvas camera and its layout transition.
public enum CanvasMotionCurve {
    public static func camera(_ progress: Double) -> CGFloat {
        let t = unitProgress(progress)
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        let remaining = 1 - t
        return CGFloat(1 - remaining * remaining * remaining)
    }

    public static func reflow(_ progress: Double) -> CGFloat {
        let t = unitProgress(progress)
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        // A critically damped step response, normalized to finish exactly at one.
        // It is monotonic, so interpolated widths and heights never overshoot.
        let response = 1 - (1 + damping * t) * exp(-damping * t)
        return CGFloat(min(1, max(0, response / finalResponse)))
    }

    private static let damping: Double = 8
    private static let finalResponse: Double = 1 - (1 + damping) * exp(-damping)

    private static func unitProgress(_ progress: Double) -> Double {
        // A missing/invalid timestamp must settle rather than poison geometry.
        guard progress.isFinite else { return 1 }
        return min(1, max(0, progress))
    }
}

/// Deforms a retiring connection with the same endpoint displacement as its
/// topics. Cubic, orthogonal, hand-drawn and filled tapered paths retain their
/// authored topology; no line is replaced by a generic curve during collapse.
public enum CanvasMotionGeometry {
    public static func retreat(_ path: CGPath,
                               fromParent: CGPoint, fromChild: CGPoint,
                               toParent: CGPoint, toChild: CGPoint,
                               progress: CGFloat) -> CGPath {
        guard progress.isFinite, progress > 0,
              [fromParent, fromChild, toParent, toChild].allSatisfy({
                  $0.x.isFinite && $0.y.isFinite
              }) else { return path }
        let t = min(1, progress)
        let dx = fromChild.x - fromParent.x, dy = fromChild.y - fromParent.y
        let magnitude = max(abs(dx), abs(dy))
        guard dx.isFinite, dy.isFinite, magnitude.isFinite else { return path }
        let ax = magnitude > 0 ? dx / magnitude : 0
        let ay = magnitude > 0 ? dy / magnitude : 0
        let denominator = ax * ax + ay * ay
        let parentDelta = CGPoint(x: toParent.x - fromParent.x, y: toParent.y - fromParent.y)
        let childDelta = CGPoint(x: toChild.x - fromChild.x, y: toChild.y - fromChild.y)
        guard [parentDelta, childDelta].allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return path }
        func moved(_ point: CGPoint) -> CGPoint {
            let projected: CGFloat
            if magnitude > 0, denominator > 0 {
                projected = (((point.x - fromParent.x) / magnitude) * ax +
                             ((point.y - fromParent.y) / magnitude) * ay) / denominator
            } else { projected = 0.5 }
            let weight = projected.isFinite ? min(1, max(0, projected)) : 0.5
            let result = CGPoint(
                x: point.x + (parentDelta.x * (1 - weight) + childDelta.x * weight) * t,
                y: point.y + (parentDelta.y * (1 - weight) + childDelta.y * weight) * t
            )
            return result.x.isFinite && result.y.isFinite ? result : point
        }
        let result = CGMutablePath()
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint: result.move(to: moved(element.points[0]))
            case .addLineToPoint: result.addLine(to: moved(element.points[0]))
            case .addQuadCurveToPoint:
                result.addQuadCurve(to: moved(element.points[1]), control: moved(element.points[0]))
            case .addCurveToPoint:
                result.addCurve(to: moved(element.points[2]),
                                control1: moved(element.points[0]), control2: moved(element.points[1]))
            case .closeSubpath: result.closeSubpath()
            @unknown default: break
            }
        }
        return result
    }
}

/// Interpolates only renderer geometry. The target's visible IDs, connections and
/// resolved structures remain authoritative; no document or solver state changes.
public struct CanvasLayoutTween: Sendable {
    private struct PreparedFrame: Sendable {
        let id: UUID
        let source: CGRect
        let destination: CGRect
        let interpolates: Bool

        init(id: UUID, source: CGRect, destination: CGRect) {
            self.id = id
            self.source = source
            self.destination = destination
            // Equal or invalid pairs return the destination even at progress
            // zero. Classify these immutable endpoints in the original order.
            guard source != destination else {
                interpolates = false
                return
            }
            guard CanvasLayoutTween.isFinite(source),
                  CanvasLayoutTween.isFinite(destination) else {
                interpolates = false
                return
            }
            interpolates = true
        }
    }

    private struct PreparedCellGroup: Sendable {
        let owner: UUID
        let frames: [PreparedFrame]
    }

    private let target: LayoutResult
    private let preparedFrames: [PreparedFrame]
    private let preparedCellGroups: [PreparedCellGroup]

    public init(from: LayoutResult, to: LayoutResult, enteringOrigins: [UUID: CGPoint] = [:]) {
        target = to
        var starts: [UUID: CGRect] = [:]
        starts.reserveCapacity(to.frames.count)

        for (id, destination) in to.frames {
            if let source = from.frames[id] {
                starts[id] = Self.isFinite(source) ? source : destination
            } else if let center = enteringOrigins[id],
                      center.x.isFinite, center.y.isFinite,
                      Self.isFinite(destination) {
                // Newly visible topics enter from an existing ancestor while
                // retaining readable body dimensions throughout the transition.
                let source = CGRect(
                    x: center.x - destination.width / 2,
                    y: center.y - destination.height / 2,
                    width: destination.width,
                    height: destination.height
                )
                starts[id] = Self.isFinite(source) ? source : destination
            } else {
                starts[id] = destination
            }
        }

        // New matrix and tree-table cells must travel with their entering
        // topics instead of appearing at the destination before the topic.
        // Keep every existing cell's source rectangle and interpolation intact.
        var cellStarts = from.cellGroups
        for (owner, destinations) in to.cellGroups {
            var sources = cellStarts[owner] ?? [:]
            var changed = false
            for (id, destination) in destinations {
                guard sources[id] == nil, from.frames[id] == nil,
                      let sourceFrame = starts[id], let targetFrame = to.frames[id],
                      sourceFrame != targetFrame,
                      Self.isFinite(sourceFrame), Self.isFinite(targetFrame),
                      Self.isFinite(destination) else { continue }
                // Preserve the authored cell's inset relative to its topic.
                // Adding that local offset avoids subtracting distant origins.
                let source = CGRect(
                    x: sourceFrame.minX + (destination.minX - targetFrame.minX),
                    y: sourceFrame.minY + (destination.minY - targetFrame.minY),
                    width: destination.width,
                    height: destination.height
                )
                guard Self.isFinite(source) else { continue }
                sources[id] = source
                changed = true
            }
            if changed { cellStarts[owner] = sources }
        }

        // Resolve source lookups once and retain only moving, finite pairs.
        // Fixed and invalid pairs keep the target's exact stored fields.
        var frames: [PreparedFrame] = []
        frames.reserveCapacity(to.frames.count)
        for (id, destination) in to.frames {
            let frame = PreparedFrame(id: id, source: starts[id] ?? destination,
                                      destination: destination)
            if frame.interpolates { frames.append(frame) }
        }
        preparedFrames = frames

        var cellGroups: [PreparedCellGroup] = []
        cellGroups.reserveCapacity(to.cellGroups.count)
        for (owner, destinations) in to.cellGroups {
            let sources = cellStarts[owner]
            var cells: [PreparedFrame] = []
            cells.reserveCapacity(destinations.count)
            for (id, destination) in destinations {
                let frame = PreparedFrame(id: id, source: sources?[id] ?? destination,
                                          destination: destination)
                if frame.interpolates { cells.append(frame) }
            }
            if !cells.isEmpty { cellGroups.append(PreparedCellGroup(owner: owner, frames: cells)) }
        }
        preparedCellGroups = cellGroups
    }

    /// Accepts an already-eased fraction. At one the exact solver result is
    /// returned, including cells and metadata, with no accumulated rounding.
    public func value(at progress: CGFloat) -> LayoutResult {
        guard progress.isFinite else { return target }
        let fraction = min(CGFloat(1), max(CGFloat(0), progress))
        guard fraction < 1 else { return target }

        // Opacity-only reflows reuse all target geometry, including the flattened
        // cells already produced by LayoutResult. A sparse change copies a COW
        // table once and hashes only its moving keys instead of rebuilding it.
        guard !preparedFrames.isEmpty || !preparedCellGroups.isEmpty else { return target }
        var frames = target.frames
        for frame in preparedFrames {
            frames[frame.id] = Self.interpolate(frame, fraction: fraction)
        }

        var cellGroups = target.cellGroups
        for group in preparedCellGroups {
            var cells = target.cellGroups[group.owner] ?? [:]
            for frame in group.frames {
                cells[frame.id] = Self.interpolate(frame, fraction: fraction)
            }
            cellGroups[group.owner] = cells
        }

        return LayoutResult(
            frames: frames,
            edges: target.edges,
            cellGroups: cellGroups,
            resolvedSkeletons: target.resolvedSkeletons,
            reversedSiblingOrder: target.reversedSiblingOrder
        )
    }

    private static func interpolate(_ frame: PreparedFrame, fraction: CGFloat) -> CGRect {
        guard frame.interpolates else { return frame.destination }
        let source = frame.source, destination = frame.destination
        guard fraction > 0 else { return source }
        // A weighted sum avoids overflowing the difference between large,
        // opposite-sign world coordinates.
        let remainder = 1 - fraction
        let sourceWidth = source.width, destinationWidth = destination.width
        let sourceHeight = source.height, destinationHeight = destination.height
        let result = CGRect(
            x: source.origin.x * remainder + destination.origin.x * fraction,
            y: source.origin.y * remainder + destination.origin.y * fraction,
            width: sourceWidth == destinationWidth ? destinationWidth : sourceWidth * remainder + destinationWidth * fraction,
            height: sourceHeight == destinationHeight ? destinationHeight : sourceHeight * remainder + destinationHeight * fraction
        )
        return isFinite(result) ? result : destination
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.size.width.isFinite && rect.size.height.isFinite
            && rect.size.width >= 0 && rect.size.height >= 0
            && rect.maxX.isFinite && rect.maxY.isFinite
    }
}

/// Topology is resolved only at the two ends of a reflow. Interpolating those
/// paths keeps shared rails and endpoints coherent without running the complete
/// structural router on every display tick. The final scene is exact.
public struct CanvasStructureTween: Sendable {
    private struct DecorationKey: Hashable, Sendable {
        let owner: UUID
        let kind: String
        let ordinal: Int
    }
    private let target: StructureScene
    private let starts: [StructureConnection]
    private let decorationStarts: [StructureDecoration]
    private let connectionIndices: [Int]
    private let decorationPointIndices: [Int]
    private let decorationRectIndices: [Int]

    public init(from: StructureScene, to: StructureScene) {
        target = to
        let connections = Dictionary(from.connections.map {
            (LayoutEdge(parent: $0.parent, child: $0.child), $0)
        }, uniquingKeysWith: { _, last in last })
        func alignedPoints(_ source: [CGPoint], target: [CGPoint]) -> [CGPoint] {
            guard let a = target.first, let b = target.last,
                  let nextA = source.first, let nextB = source.last else { return target }
            let dx = b.x - a.x, dy = b.y - a.y
            let magnitude = max(abs(dx), abs(dy))
            let ax = magnitude > 0 ? dx / magnitude : 0
            let ay = magnitude > 0 ? dy / magnitude : 0
            let denominator = ax * ax + ay * ay
            return target.enumerated().map { index, point in
                if index == 0 { return nextA }
                if index == target.count - 1 { return nextB }
                let projection = magnitude > 0 && denominator > 0
                    ? (((point.x - a.x) / magnitude) * ax + ((point.y - a.y) / magnitude) * ay) / denominator
                    : CGFloat(index) / CGFloat(max(1, target.count - 1))
                let weight = projection.isFinite ? min(1, max(0, projection)) : 0.5
                let moved = CGPoint(
                    x: point.x + (nextA.x - a.x) * (1 - weight) + (nextB.x - b.x) * weight,
                    y: point.y + (nextA.y - a.y) * (1 - weight) + (nextB.y - b.y) * weight)
                return moved.x.isFinite && moved.y.isFinite ? moved : point
            }
        }
        let sourceConnections = to.connections.map { end in
            guard let start = connections[LayoutEdge(parent: end.parent, child: end.child)] else { return end }
            if start.kind == end.kind, start.points.count == end.points.count { return start }
            // Resolve changed topology at source anchors, never at its final
            // location while the topics are still at their starting positions.
            return StructureConnection(parent: end.parent, child: end.child,
                points: alignedPoints(start.points, target: end.points), kind: end.kind, skeleton: end.skeleton)
        }
        starts = sourceConnections
        var counts: [String: Int] = [:]
        var decorations: [DecorationKey: StructureDecoration] = [:]
        for item in from.decorations {
            let group = item.owner.uuidString + item.kind.rawValue
            let ordinal = counts[group, default: 0]
            counts[group] = ordinal + 1
            decorations[DecorationKey(owner: item.owner, kind: item.kind.rawValue, ordinal: ordinal)] = item
        }
        counts.removeAll(keepingCapacity: true)
        let sourceDecorations = to.decorations.map { end in
            let group = end.owner.uuidString + end.kind.rawValue
            let ordinal = counts[group, default: 0]
            counts[group] = ordinal + 1
            guard let start = decorations[DecorationKey(owner: end.owner, kind: end.kind.rawValue, ordinal: ordinal)],
                  start.points.count == end.points.count else { return end }
            return start
        }
        decorationStarts = sourceDecorations

        // Classify geometry once. Most paths stay still during a local reflow;
        // they can share the target's point buffers on every display-link tick.
        connectionIndices = sourceConnections.indices.filter {
            sourceConnections[$0].points != to.connections[$0].points
        }
        decorationPointIndices = sourceDecorations.indices.filter {
            sourceDecorations[$0].points != to.decorations[$0].points
        }
        decorationRectIndices = sourceDecorations.indices.filter {
            guard let source = sourceDecorations[$0].rect,
                  let destination = to.decorations[$0].rect else { return false }
            return source != destination
        }
    }

    public func value(at progress: CGFloat) -> StructureScene {
        guard progress.isFinite else { return target }
        let t = min(1, max(0, progress))
        guard t < 1 else { return target }
        guard !connectionIndices.isEmpty || !decorationPointIndices.isEmpty ||
                !decorationRectIndices.isEmpty else { return target }
        let remainder = 1 - t
        func point(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let result = CGPoint(x: a.x * remainder + b.x * t,
                                 y: a.y * remainder + b.y * t)
            return result.x.isFinite && result.y.isFinite ? result : b
        }

        // Keep the destination's topology and metadata authoritative. Copy-on-
        // write touches only arrays with moving geometry; fixed point arrays,
        // new connections and unmatched decorations remain shared and exact.
        var scene = target
        for index in connectionIndices {
            scene.connections[index].points = zip(starts[index].points, target.connections[index].points)
                .map { point($0, $1) }
        }
        for index in decorationPointIndices {
            scene.decorations[index].points = zip(decorationStarts[index].points, target.decorations[index].points)
                .map { point($0, $1) }
        }
        for index in decorationRectIndices {
            guard let source = decorationStarts[index].rect,
                  let destination = target.decorations[index].rect else { continue }
            scene.decorations[index].rect = CGRect(
                x: source.minX * remainder + destination.minX * t,
                y: source.minY * remainder + destination.minY * t,
                width: source.width * remainder + destination.width * t,
                height: source.height * remainder + destination.height * t
            )
        }
        return scene
    }
}
