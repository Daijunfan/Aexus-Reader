import SwiftUI
import AppKit
import Combine
import MindMapCore
import MindMapCanvas

/// Optional manual clock for the real Pitch renderer in an existing hidden host.
/// It supplies CPU interpolation evidence; it does not measure display cadence.
@MainActor
public final class PitchMotionCapture: ObservableObject {
    /// Matches MindMapMotion.camera and CanvasMotionCurve.camera.
    public static let duration: TimeInterval = 0.28

    @Published private var presented: PitchMotionFrame?
    private var origin: PitchMotionFrame?
    private var destination: PitchMotionFrame?
    private var source: PitchSceneKey?
    private var attachment: UUID?
    private var targetStepID: UUID?
    private weak var hostWindow: NSWindow?
    private var sampling = false
    private var reducedMotion = false
    private var elapsed: TimeInterval = 0
    private var transitionStart: TimeInterval = 0
    private var progress = 1.0
    private var easedProgress = 1.0
    private var sampleCount = 0

    public init() {}

    @discardableResult
    public func begin(in window: NSWindow) -> Bool {
        guard NSApp?.activationPolicy() == .prohibited, !window.isVisible,
              let content = window.contentView,
              content.bounds.width.isFinite, content.bounds.height.isFinite,
              content.bounds.width > 0, content.bounds.height > 0 else { return false }
        content.layoutSubtreeIfNeeded()
        guard attachment != nil, let destination else { return false }
        hostWindow = window
        sampling = true
        elapsed = 0
        transitionStart = 0
        sampleCount = 0
        progress = 1
        easedProgress = 1
        origin = destination
        publish(destination)
        return true
    }

    /// Absolute seconds since begin; equal timestamps permit interruption checks.
    @discardableResult
    public func sample(at time: TimeInterval) -> Bool {
        guard sampling, attachment != nil, let window = hostWindow,
              !window.isVisible, NSApp?.activationPolicy() == .prohibited,
              time.isFinite, time >= elapsed,
              let origin, let destination else { return false }
        elapsed = time
        sampleCount += 1
        progress = reducedMotion || origin == destination
            ? 1 : min(1, max(0, (time - transitionStart) / Self.duration))
        easedProgress = Double(CanvasMotionCurve.camera(progress))
        publish(origin.interpolated(to: destination, progress: easedProgress))
        return true
    }

    public func end() {
        sampling = false
        hostWindow = nil
        progress = 1
        easedProgress = 1
        if let destination {
            origin = destination
            publish(destination)
        }
    }

    public func nodeOpacity(for id: UUID) -> Double? {
        presented?.emphasis.opacity(for: .node(id), dim: 0.15, lit: 1)
    }

    public func diagnostics() -> [String: Any] {
        var value: [String: Any] = [
            "attached": attachment != nil,
            "sampling": sampling,
            "active": sampling && progress < 1,
            "elapsed": elapsed,
            "transitionStart": transitionStart,
            "duration": Self.duration,
            "progress": progress,
            "easedProgress": easedProgress,
            "sampleCount": sampleCount,
            "reduceMotion": reducedMotion,
            "hostHidden": hostWindow.map { !$0.isVisible } ?? false,
            "prohibited": NSApp?.activationPolicy() == .prohibited
        ]
        if let targetStepID { value["targetStepID"] = targetStepID.uuidString }
        if let presented { value["camera"] = cameraValues(presented.camera) }
        if let origin { value["fromCamera"] = cameraValues(origin.camera) }
        if let destination { value["targetCamera"] = cameraValues(destination.camera) }
        return value
    }

    private func cameraValues(_ camera: PitchCamera) -> [String: Double] {
        let value = camera.resolved
        return ["x": Double(value.x), "y": Double(value.y), "scale": Double(value.scale)]
    }

    private func publish(_ frame: PitchMotionFrame) {
        if presented != frame { presented = frame }
    }

    fileprivate func frame(for target: PitchCaptureTarget, owner: UUID) -> PitchMotionFrame {
        guard attachment == owner, source == target.source else { return target.frame }
        return presented ?? target.frame
    }

    fileprivate func receive(_ target: PitchCaptureTarget, owner: UUID, reduceMotion: Bool) {
        let replacedScene = attachment != owner || source != target.source
        attachment = owner
        source = target.source
        targetStepID = target.stepID
        reducedMotion = reduceMotion
        if replacedScene || !sampling || reduceMotion {
            origin = target.frame
            destination = target.frame
            transitionStart = elapsed
            progress = 1
            easedProgress = 1
            publish(target.frame)
        } else if destination != target.frame {
            // The manual clock is already at the last displayed sample. A new
            // real selection continues from those exact pixels, not its old goal.
            origin = presented ?? target.frame
            destination = target.frame
            transitionStart = elapsed
            progress = origin == destination ? 1 : 0
            easedProgress = progress
        }
    }

    fileprivate func detach(owner: UUID) {
        guard attachment == owner else { return }
        attachment = nil
        source = nil
        targetStepID = nil
        sampling = false
        hostWindow = nil
    }
}

private struct PitchMotionCaptureKey: EnvironmentKey {
    static let defaultValue: PitchMotionCapture? = nil
}

public extension EnvironmentValues {
    var pitchMotionCapture: PitchMotionCapture? {
        get { self[PitchMotionCaptureKey.self] }
        set { self[PitchMotionCaptureKey.self] = newValue }
    }
}

struct PitchSceneKey: Equatable {
    let store: ObjectIdentifier
    let sheet: UUID
    let revision: Int
}

struct PitchCamera: Equatable {
    var x: CGFloat
    var y: CGFloat
    var scale: CGFloat

    static func forStep(_ step: PitchStep, viewport: CGSize, overview: Bool,
                        focus: PitchFocus = .branch, mapBounds: CGRect? = nil) -> Self {
        if overview || focus == .map {
            return fit(mapBounds ?? step.bounds, viewport: viewport, inset: 34, maximumZoom: 1.6)
        }
        if focus == .topic {
            return fit(step.focusBounds, viewport: viewport, inset: 48, maximumZoom: 3)
        }
        let group = fit(step.bounds, viewport: viewport, inset: 42, maximumZoom: 2.5)
        // Very wide branches may have direct children separated by their enormous
        // mixed-layout subtrees. Never reduce a focused topic to unreadable pixels.
        // The overview remains available; subsequent slides visit each child.
        if group.scale >= 0.82 { return group }
        return fit(step.focusBounds, viewport: viewport, inset: 50, maximumZoom: 2.5)
    }

    var resolved: Self {
        Self(x: x.isFinite ? x : 0,
             y: y.isFinite ? y : 0,
             scale: scale.isFinite ? min(4, max(0.000001, scale)) : 1)
    }

    static func fit(_ rect: CGRect, viewport: CGSize, inset: CGFloat, maximumZoom: CGFloat) -> Self {
        let validRect = !rect.isNull && !rect.isInfinite && rect.midX.isFinite && rect.midY.isFinite
            && rect.width.isFinite && rect.height.isFinite
        let target = validRect ? rect.standardized : CGRect(x: -0.5, y: -0.5, width: 1, height: 1)
        let margin = inset.isFinite ? max(0, inset) : 0
        let width = max(1, (viewport.width.isFinite ? viewport.width : 1) - margin * 2)
        let height = max(1, (viewport.height.isFinite ? viewport.height : 1) - margin * 2.4)
        let limit = maximumZoom.isFinite ? min(4, max(0.000001, maximumZoom)) : 1
        let scale = max(0.000001, min(limit, width / max(1, target.width), height / max(1, target.height)))
        return Self(x: target.midX, y: target.midY, scale: scale)
    }
}

/// Sparse emphasis is interpolated with the camera, including an interrupted
/// focus change. Overview is one scalar; it never expands every topic into a view.
struct PitchEmphasis: VectorArithmetic {
    struct DecorationOwners: Hashable {
        let ids: Set<UUID>
        private let cachedHash: Int

        init(_ ids: Set<UUID>) {
            self.ids = ids
            cachedHash = ids.hashValue
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.cachedHash == rhs.cachedHash && lhs.ids == rhs.ids
        }

        func hash(into hasher: inout Hasher) {
            // Large boundaries hash their owner set once when the scene is built.
            // Equality still compares the set, so a collision cannot merge groups.
            hasher.combine(cachedHash)
        }
    }

    enum Element: Hashable {
        case node(UUID)
        case line(UUID, UUID)
        case decoration(DecorationOwners)
    }

    private var defaultWeight: Double = 0
    private var weights: [Element: Double] = [:]

    private init() {}

    init(active: Set<UUID>?, scene: PitchScene) {
        guard let active else {
            defaultWeight = 1
            return
        }
        weights.reserveCapacity(active.count)
        for id in active { weights[.node(id)] = 1 }
        for line in scene.lines where active.contains(line.parent) && active.contains(line.child) {
            weights[.line(line.parent, line.child)] = 1
        }
        for (index, decoration) in scene.decorations.enumerated()
            where !active.isDisjoint(with: decoration.owners) {
            weights[scene.decorationEmphasisKeys[index]] = 1
        }
    }

    static var zero: Self { Self() }

    static func + (lhs: Self, rhs: Self) -> Self {
        var result = lhs
        result.accumulate(rhs, by: 1)
        return result
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        var result = lhs
        result.accumulate(rhs, by: -1)
        return result
    }

    private mutating func accumulate(_ other: Self, by factor: Double) {
        defaultWeight += other.defaultWeight * factor
        for (element, weight) in other.weights {
            let next = weights[element, default: 0] + weight * factor
            if next == 0 { weights.removeValue(forKey: element) }
            else { weights[element] = next }
        }
    }

    mutating func scale(by rhs: Double) {
        if rhs == 0 {
            self = .zero
            return
        }
        defaultWeight *= rhs
        for (element, weight) in weights {
            let next = weight * rhs
            if next == 0 { weights.removeValue(forKey: element) }
            else { weights[element] = next }
        }
    }

    var magnitudeSquared: Double {
        weights.values.reduce(defaultWeight * defaultWeight) { $0 + $1 * $1 }
    }

    func opacity(for element: Element, dim: Double, lit: Double) -> Double {
        let value = defaultWeight + weights[element, default: 0]
        // Arithmetic remains linear; only rendered opacity is bounded.
        guard value.isFinite else { return lit }
        if value <= 0 { return dim }
        if value >= 1 { return lit }
        return dim + (lit - dim) * value
    }
}

/// The same vector is used by SwiftUI's production animation and manual samples.
struct PitchMotionFrame: Equatable {
    typealias Vector = AnimatablePair<AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>, PitchEmphasis>

    var camera: PitchCamera
    var emphasis: PitchEmphasis

    var vector: Vector {
        get {
            let value = camera.resolved
            return .init(.init(.init(value.x, value.y), CGFloat(log(Double(value.scale)))), emphasis)
        }
        set {
            let logarithm = Double(newValue.first.second)
            let scale = logarithm.isFinite
                ? CGFloat(exp(min(log(4.0), max(log(0.000001), logarithm)))) : camera.resolved.scale
            camera = PitchCamera(x: newValue.first.first.first,
                                 y: newValue.first.first.second, scale: scale).resolved
            emphasis = newValue.second
        }
    }

    func interpolated(to target: Self, progress: Double) -> Self {
        guard progress.isFinite else { return target }
        if progress <= 0 { return self }
        if progress >= 1 { return target }
        var delta = target.vector - vector
        delta.scale(by: progress)
        var result = self
        result.vector = vector + delta
        return result
    }
}

struct PitchCaptureTarget: Equatable {
    let source: PitchSceneKey
    let stepID: UUID
    let frame: PitchMotionFrame
}

/// Capture observes real production targets after layout; body never publishes.
@MainActor
struct CapturedPitchStage: View {
    @ObservedObject var capture: PitchMotionCapture
    let scene: PitchScene
    let target: PitchCaptureTarget
    let reduceMotion: Bool
    @State private var owner = UUID()

    init(capture: PitchMotionCapture, scene: PitchScene,
         target: PitchCaptureTarget, reduceMotion: Bool) {
        _capture = ObservedObject(wrappedValue: capture)
        self.scene = scene
        self.target = target
        self.reduceMotion = reduceMotion
    }

    var body: some View {
        let frame = capture.frame(for: target, owner: owner)
        PitchStage(scene: scene, emphasis: frame.emphasis, camera: frame.camera)
            .onAppear { capture.receive(target, owner: owner, reduceMotion: reduceMotion) }
            .onChange(of: target) { _, next in
                capture.receive(next, owner: owner, reduceMotion: reduceMotion)
            }
            .onChange(of: reduceMotion) { _, next in
                capture.receive(target, owner: owner, reduceMotion: next)
            }
            .onDisappear { capture.detach(owner: owner) }
    }
}
