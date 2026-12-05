import AppKit
import CoreGraphics
import QuartzCore
import XmindCore

// Renderer implementation values. These stay internal to XmindCanvas; the
// public surface is MapCanvas and its explicit workspace/diagnostic requests.

/// Synchronous request from a topic accessory in its exact document host.
@MainActor
public final class CanvasTopicDetailsRequest: NSObject {
    public enum Action: String, Sendable { case notes, hyperlink }
    public static let notificationName = Notification.Name("AexusXmindCanvasTopicDetailsRequest")
    public let store: MindStore
    public let window: NSWindow
    public let topicID: UUID
    public let action: Action
    public var handled = false

    public init(store: MindStore, window: NSWindow, topicID: UUID, action: Action) {
        self.store = store
        self.window = window
        self.topicID = topicID
        self.action = action
        super.init()
    }
}

// All coordinates are in the layout engine's unscaled, top-down coordinate space.
struct CanvasCamera {
    var scale: CGFloat = 1
    var translation: CGPoint = .zero
    static let scaleRange: ClosedRange<CGFloat> = 0.002...4.0

    func world(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - translation.x) / scale, y: (p.y - translation.y) / scale)
    }

    func screen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + translation.x, y: p.y * scale + translation.y)
    }

    func world(_ r: CGRect) -> CGRect {
        CGRect(origin: world(r.origin),
               size: CGSize(width: r.width / scale, height: r.height / scale))
    }

    func screen(_ r: CGRect) -> CGRect {
        CGRect(origin: screen(r.origin),
               size: CGSize(width: r.width * scale, height: r.height * scale))
    }

    mutating func zoom(to proposed: CGFloat, anchor: CGPoint) {
        guard proposed.isFinite, anchor.x.isFinite, anchor.y.isFinite else { return }
        let before = world(anchor)
        scale = min(Self.scaleRange.upperBound, max(Self.scaleRange.lowerBound, proposed))
        translation = CGPoint(x: anchor.x - before.x * scale,
                              y: anchor.y - before.y * scale)
    }
}

struct CanvasCurve {
    let a: CGPoint
    let b: CGPoint
    let c1: CGPoint
    let c2: CGPoint

    init(from p: CGRect, to q: CGRect, horizontal preferred: Bool? = nil) {
        let dx = q.midX - p.midX, dy = q.midY - p.midY
        let horizontal = preferred ?? (abs(dx) >= abs(dy) * 0.72)
        if horizontal {
            let sign: CGFloat = dx >= 0 ? 1 : -1
            a = CGPoint(x: sign > 0 ? p.maxX : p.minX, y: p.midY)
            b = CGPoint(x: sign > 0 ? q.minX : q.maxX, y: q.midY)
            let reach = max(12, min(140, abs(b.x - a.x) * 0.52))
            c1 = CGPoint(x: a.x + reach * sign, y: a.y)
            c2 = CGPoint(x: b.x - reach * sign, y: b.y)
        } else {
            let sign: CGFloat = dy >= 0 ? 1 : -1
            a = CGPoint(x: p.midX, y: sign > 0 ? p.maxY : p.minY)
            b = CGPoint(x: q.midX, y: sign > 0 ? q.minY : q.maxY)
            let reach = max(12, min(140, abs(b.y - a.y) * 0.52))
            c1 = CGPoint(x: a.x, y: a.y + reach * sign)
            c2 = CGPoint(x: b.x, y: b.y - reach * sign)
        }
    }

    init(a: CGPoint, b: CGPoint, c1: CGPoint, c2: CGPoint) {
        self.a = a; self.b = b; self.c1 = c1; self.c2 = c2
    }

    var path: CGPath {
        let path = CGMutablePath()
        path.move(to: a)
        path.addCurve(to: b, control1: c1, control2: c2)
        return path
    }

    var bounds: CGRect { path.boundingBoxOfPath.insetBy(dx: -8, dy: -8) }

    func point(_ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*b.x,
                       y: u*u*u*a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*b.y)
    }

    /// A smooth high-resolution organic tapered Bezier contour with rounded caps
    /// (Official Xmind Snowbrush signature look).
    func taperedPath(startWidth: CGFloat, endWidth: CGFloat) -> CGPath {
        let steps = 40
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        left.reserveCapacity(steps + 1)
        right.reserveCapacity(steps + 1)

        var startTangent = CGPoint(x: 1, y: 0)
        var endTangent = CGPoint(x: 1, y: 0)

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let u = 1 - t
            let p = point(t)
            var dx = 3 * u * u * (c1.x - a.x) + 6 * u * t * (c2.x - c1.x) + 3 * t * t * (b.x - c2.x)
            var dy = 3 * u * u * (c1.y - a.y) + 6 * u * t * (c2.y - c1.y) + 3 * t * t * (b.y - c2.y)
            var len = hypot(dx, dy)
            if len < 0.001 {
                // Fallback to chord direction for degenerate control points.
                dx = b.x - a.x
                dy = b.y - a.y
                len = max(0.001, hypot(dx, dy))
            }
            let tx = dx / len
            let ty = dy / len
            if i == 0 { startTangent = CGPoint(x: tx, y: ty) }
            if i == steps { endTangent = CGPoint(x: tx, y: ty) }

            // Smooth organic ease-out flare: stays fuller near the root and tapers gracefully.
            let ease = pow(1 - t, 1.35)
            let halfWidth = (endWidth + (startWidth - endWidth) * ease) * 0.5
            let nx = -ty * halfWidth
            let ny = tx * halfWidth
            left.append(CGPoint(x: p.x + nx, y: p.y + ny))
            right.append(CGPoint(x: p.x - nx, y: p.y - ny))
        }

        let path = CGMutablePath()
        guard let firstLeft = left.first, let lastLeft = left.last,
              let firstRight = right.first, let lastRight = right.last else { return path }

        path.move(to: firstLeft)
        // Smooth quadratic midpoint chaining along left contour
        for i in 1..<left.count - 1 {
            let mid = CGPoint(x: (left[i].x + left[i + 1].x) * 0.5,
                              y: (left[i].y + left[i + 1].y) * 0.5)
            path.addQuadCurve(to: mid, control: left[i])
        }
        path.addLine(to: lastLeft)

        // Rounded end cap
        let endRadius = max(0.5, endWidth * 0.5)
        let endCapControl = CGPoint(x: b.x + endTangent.x * endRadius * 1.15,
                                    y: b.y + endTangent.y * endRadius * 1.15)
        path.addQuadCurve(to: lastRight, control: endCapControl)

        // Smooth quadratic midpoint chaining back along right contour
        for i in stride(from: right.count - 2, through: 1, by: -1) {
            let mid = CGPoint(x: (right[i].x + right[i - 1].x) * 0.5,
                              y: (right[i].y + right[i - 1].y) * 0.5)
            path.addQuadCurve(to: mid, control: right[i])
        }
        path.addLine(to: firstRight)

        // Rounded start cap
        let startRadius = max(0.5, startWidth * 0.5)
        let startCapControl = CGPoint(x: a.x - startTangent.x * startRadius * 1.15,
                                      y: a.y - startTangent.y * startRadius * 1.15)
        path.addQuadCurve(to: firstLeft, control: startCapControl)
        path.closeSubpath()
        return path
    }
}

final class CanvasNode {
    let topic: Topic
    let depth: Int
    let branch: Int
    let parent: UUID?
    var frame: CGRect
    let skeleton: Skeleton
    var outline: CGPath
    var outlineOffset: CGPoint

    init(topic: Topic, depth: Int, branch: Int, parent: UUID?, frame: CGRect,
         skeleton: Skeleton, outline: CGPath, outlineOffset: CGPoint = .zero) {
        self.topic = topic; self.depth = depth; self.branch = branch; self.parent = parent
        self.frame = frame; self.skeleton = skeleton; self.outline = outline
        self.outlineOffset = outlineOffset
    }
}
struct CanvasDropInsertion {
    let parent: UUID
    let index: Int
    let a: CGPoint
    let b: CGPoint
}
final class CanvasEdge {
    let identity: LayoutEdge
    var path: CGPath?
    var geometry: StructureConnection?
    var bounds: CGRect
    var currentBoundsPending = false
    let branch: Int
    let style: TopicStyle
    let isTapered: Bool
    var strokeBounds: [CGRect]
    var parentAnchor: CGPoint?
    var childAnchor: CGPoint?

    init(identity: LayoutEdge, path: CGPath?, bounds: CGRect, branch: Int, style: TopicStyle,
         isTapered: Bool? = nil,
         strokeBounds: [CGRect] = [], parentAnchor: CGPoint? = nil, childAnchor: CGPoint? = nil,
         geometry: StructureConnection? = nil) {
        self.identity = identity
        self.path = path
        self.geometry = geometry
        self.bounds = bounds
        self.branch = branch
        self.style = style
        self.isTapered = isTapered ?? style.tapered
        self.strokeBounds = strokeBounds
        self.parentAnchor = parentAnchor
        self.childAnchor = childAnchor
    }

    func isVisible(in rect: CGRect) -> Bool {
        bounds.intersects(rect) && (strokeBounds.isEmpty || strokeBounds.contains { $0.intersects(rect) })
    }
}
/// Cached paths and labels keep display refresh independent of the structure solver.
struct CanvasImageResize {
    let topic: UUID
    let sheet: UUID
    let revision: Int
    let image: Data
    let originalSize: CGSize
    let opposite: CGPoint
    let sign: CGPoint
    let grabOffset: CGPoint
    var preview: CGRect
}
struct CanvasWidthResize {
    let topic: UUID
    let side: CGFloat // -1 left edge, +1 right edge
    let startWorldX: CGFloat
    let initialWidth: CGFloat
    var currentWidth: CGFloat
}
enum CanvasAnnotationEditTarget: Equatable {
    case boundary(UUID)
    case summary(UUID)
    case relationship(UUID)
    case callout(UUID)
}
struct CanvasEquation {
    let source: String
    let fontSize: CGFloat
    let layout: MathLayout
    let path: CGPath
}
struct CanvasLabelBadge {
    let text: NSAttributedString
    let rect: CGRect
}
struct CanvasDetailsBadge {
    enum Kind: String { case notes, hyperlink, topicLink, attachment }
    let action: CanvasTopicDetailsRequest.Action
    let kind: Kind
    let rect: CGRect

    init(action: CanvasTopicDetailsRequest.Action, kind: Kind? = nil, rect: CGRect) {
        self.action = action
        self.kind = kind ?? (action == .notes ? .notes : .hyperlink)
        self.rect = rect
    }
}
struct CanvasAnnotationLabel {
    let rect: CGRect
    let text: NSAttributedString
}
struct CanvasCallout {
    let body: CGRect
    let path: CGPath
    let tail: CGPath
    let label: CanvasAnnotationLabel
    let bounds: CGRect
}
struct CanvasOverviewKey {
    let generation: UInt64
    let zoom: CGFloat
    let density: CGFloat
    let color: CGColor

    func matches(_ other: CanvasOverviewKey) -> Bool {
        generation == other.generation && zoom == other.zoom &&
            density == other.density && color == other.color
    }
}
struct CanvasOverviewRaster {
    let image: CGImage
    let worldRect: CGRect
    let bytes: Int
    let firstBuildMilliseconds: Double
}
struct CanvasDecorationID: Hashable {
    let owner: UUID
    let kind: String
    let ordinal: Int
}
struct CanvasDecoration {
    let identity: CanvasDecorationID
    let geometry: StructureDecoration
    let kind: StructureDecorationKind
    let path: CGPath
    let bounds: CGRect
    let rect: CGRect?
    let color: NSColor
    let label: NSAttributedString?
}
private final class CanvasHexColorCache: @unchecked Sendable {
    static let shared = CanvasHexColorCache()
    private let cache: NSCache<NSString, NSColor> = {
        let c = NSCache<NSString, NSColor>()
        c.countLimit = 512
        return c
    }()
    func color(for key: String) -> NSColor? {
        cache.object(forKey: key as NSString)
    }
    func store(_ color: NSColor, for key: String) {
        cache.setObject(color, forKey: key as NSString)
    }
}

extension NSColor {
    static func canvasHex(_ value: String?) -> NSColor? {
        guard let value, !value.isEmpty else { return nil }
        if let cached = CanvasHexColorCache.shared.color(for: value) { return cached }
        var raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") { raw.removeFirst() }
        if raw.count == 3 || raw.count == 4 { raw = raw.map { "\($0)\($0)" }.joined() }
        guard raw.count == 6 || raw.count == 8, let number = UInt64(raw, radix: 16) else { return nil }
        let rgb = raw.count == 8 ? number >> 8 : number
        let color = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                            green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255,
                            alpha: raw.count == 8 ? CGFloat(number & 255) / 255 : 1)
        CanvasHexColorCache.shared.store(color, for: value)
        return color
    }
}
