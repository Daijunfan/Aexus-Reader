import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Structural path construction, precise culling hulls and decoration painting.
extension MapCanvas {
    /// Conservative bounds for long stroked paths. Each leaf encloses the full
    /// Bezier control hull; subdivision never replaces the path that is drawn.
    /// Empty means retain the broad candidate (unsupported or excessive data).
    func strokePrecisionBounds(for path: CGPath, padding: CGFloat) -> [CGRect] {
        guard padding.isFinite, padding >= 0 else { return [] }
        var pieces: [CGRect] = []
        pieces.reserveCapacity(16)
        var valid = true
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var hasCurrent = false

        func finite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x * 0.5 + b.x * 0.5, y: a.y * 0.5 + b.y * 0.5)
        }
        func appendCurve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, depth: Int) {
            guard valid else { return }
            guard finite(a), finite(b), finite(c), finite(d) else { valid = false; return }
            let minX = min(min(a.x, b.x), min(c.x, d.x))
            let maxX = max(max(a.x, b.x), max(c.x, d.x))
            let minY = min(min(a.y, b.y), min(c.y, d.y))
            let maxY = max(max(a.y, b.y), max(c.y, d.y))
            let width = maxX - minX, height = maxY - minY
            guard width.isFinite, height.isFinite else { valid = false; return }
            if depth >= 4 || max(width, height) <= 256 || width == 0 || height == 0 {
                guard pieces.count < 256 else { valid = false; return }
                let box = CGRect(x: minX, y: minY, width: width, height: height)
                    .insetBy(dx: -padding, dy: -padding)
                guard box.minX.isFinite, box.maxX.isFinite,
                      box.minY.isFinite, box.maxY.isFinite else { valid = false; return }
                pieces.append(box)
                return
            }
            // Fixed-size point arithmetic avoids temporary control arrays while
            // rebuilding large maps. Both halves retain the original cubic.
            let ab = midpoint(a, b), bc = midpoint(b, c), cd = midpoint(c, d)
            let abc = midpoint(ab, bc), bcd = midpoint(bc, cd)
            let middle = midpoint(abc, bcd)
            appendCurve(a, ab, abc, middle, depth: depth + 1)
            appendCurve(middle, bcd, cd, d, depth: depth + 1)
        }

        path.applyWithBlock { pointer in
            guard valid else { return }
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                let point = element.points[0]
                guard finite(point) else { valid = false; return }
                current = point; subpathStart = point; hasCurrent = true
            case .addLineToPoint:
                guard hasCurrent else { valid = false; return }
                let end = element.points[0]
                // This collinear cubic covers exactly the same line segment.
                appendCurve(current, current, end, end, depth: 0)
                current = end
            case .addQuadCurveToPoint:
                guard hasCurrent else { valid = false; return }
                let control = element.points[0], end = element.points[1]
                guard finite(control), finite(end) else { valid = false; return }
                // Exact degree elevation of a quadratic to a cubic.
                let first = CGPoint(x: current.x / 3 + control.x * (2.0 / 3.0),
                                    y: current.y / 3 + control.y * (2.0 / 3.0))
                let second = CGPoint(x: end.x / 3 + control.x * (2.0 / 3.0),
                                     y: end.y / 3 + control.y * (2.0 / 3.0))
                appendCurve(current, first, second, end, depth: 0)
                current = end
            case .addCurveToPoint:
                guard hasCurrent else { valid = false; return }
                let end = element.points[2]
                appendCurve(current, element.points[0], element.points[1], end, depth: 0)
                current = end
            case .closeSubpath:
                guard hasCurrent else { valid = false; return }
                appendCurve(current, current, subpathStart, subpathStart, depth: 0)
                current = subpathStart
            @unknown default:
                valid = false
            }
        }
        return valid ? pieces : []
    }

    nonisolated static func finiteMotionPoints(_ points: [CGPoint]) -> Bool {
        for point in points where !point.x.isFinite || !point.y.isFinite { return false }
        return true
    }

    /// Called only by the actual detailed paint path, never by diagnostics or
    /// isVisible. The broad motion envelope remains valid until this resolution.
    func resolveCurrentEdgeBoundsForDrawing(_ edge: CanvasEdge) {
        guard edge.currentBoundsPending else { return }
        edge.currentBoundsPending = false
        if let geometry = edge.geometry {
            edge.bounds = geometry.bounds.insetBy(dx: -64, dy: -64)
        }
    }

    func presentedEdgePath(_ edge: CanvasEdge) -> CGPath {
        if let path = edge.path { return path }
        guard let geometry = edge.geometry else { return CGMutablePath() }
        if geometry.suppressesStroke {
            let empty = CGMutablePath()
            edge.path = empty
            edge.bounds = .null
            edge.currentBoundsPending = false
            return empty
        }
        let underlineMaxY: CGFloat? = {
            guard let child = nodes[edge.identity.child],
                  presentationLayout?.isInsideTreeTable(child.topic.id) != true,
                  effectiveShape(for: child.topic, depth: child.depth).contains("underline") else { return nil }
            return child.frame.maxY
        }()
        let path = connectionPath(geometry, style: edge.style, tapered: edge.isTapered, underlineChildMaxY: underlineMaxY)
        let padding = max(10, min(32, CGFloat(edge.style.lineWidth) * 2.5))
        edge.path = path
        edge.bounds = path.boundingBoxOfPath.insetBy(dx: -padding, dy: -padding)
        edge.currentBoundsPending = false
        edgeMaterializationCount &+= 1
        return path
    }

    func connectionPath(_ connection: StructureConnection, style: TopicStyle, tapered: Bool? = nil, underlineChildMaxY: CGFloat? = nil) -> CGPath {
        guard !connection.suppressesStroke else { return CGMutablePath() }
        let pts = connection.points
        let useTapered = tapered ?? (style.tapered && connection.skeleton.supportsTaperedBranches)
        if connection.kind == .cubic, pts.count == 4 {
            var a = pts[0], c1 = pts[1], c2 = pts[2], b = pts[3]
            if let maxY = underlineChildMaxY, !connection.isStructural {
                let dy = maxY - b.y
                b.y = maxY
                c2.y += dy * 0.85
            }
            let curve = CanvasCurve(a: a, b: b, c1: c1, c2: c2)
            return edgePath(curve, style: style, tapered: useTapered, allowRoutingOverride: !connection.isStructural)
        }
        return polylinePath(pts, style: style, tapered: useTapered)
    }

    /// Keep structural corners and endpoints exact. Wobble each segment along
    /// its local normal rather than shifting all branches vertically.
    private func polylinePath(_ points:[CGPoint], style:TopicStyle, sampled:Bool = false, tapered: Bool? = nil) -> CGPath {
        guard let first=points.first else {return CGMutablePath()}
        var pts=[first]
        for (a,b) in zip(points,points.dropFirst()) {
            let dx=b.x-a.x,dy=b.y-a.y,len=hypot(dx,dy)
            guard len>0.001 else {continue}
            if style.handDrawn && !sampled && len>10 {
                let subdivisions=min(24,max(2,Int(len/7)))
                for i in 1..<subdivisions {
                    let t=CGFloat(i)/CGFloat(subdivisions)
                    let noise=sin(t*CGFloat.pi*6)*sin(t*CGFloat.pi)*0.85
                    pts.append(CGPoint(x:a.x+dx*t-dy/len*noise,y:a.y+dy*t+dx/len*noise))
                }
            }
            pts.append(b)
        }
        let p=CGMutablePath()
        guard pts.count>=2 else {p.move(to:first);return p}
        let useTapered = tapered ?? style.tapered
        if !useTapered {p.addLines(between:pts);return p}
        let width=max(0.6,min(16,CGFloat(style.lineWidth)))
        var lengths:[CGFloat]=[0]
        for (a,b) in zip(pts,pts.dropFirst()) {lengths.append(lengths.last!+hypot(b.x-a.x,b.y-a.y))}
        let length=max(0.001,lengths.last ?? 0)
        for i in 0..<(pts.count-1) {
            let a=pts[i],b=pts[i+1]
            let dx=b.x-a.x,dy=b.y-a.y,len=hypot(dx,dy)
            guard len>0.001 else {continue}
            let r0=width*(1-0.675*lengths[i]/length)
            let r1=width*(1-0.675*lengths[i+1]/length)
            let nx = -dy/len,ny=dx/len
            p.addLines(between:[CGPoint(x:a.x+nx*r0,y:a.y+ny*r0),CGPoint(x:a.x-nx*r0,y:a.y-ny*r0),CGPoint(x:b.x-nx*r1,y:b.y-ny*r1),CGPoint(x:b.x+nx*r1,y:b.y+ny*r1)])
            p.closeSubpath()
            p.addEllipse(in:CGRect(x:a.x-r0,y:a.y-r0,width:2*r0,height:2*r0))
            if i==pts.count-2 {p.addEllipse(in:CGRect(x:b.x-r1,y:b.y-r1,width:2*r1,height:2*r1))}
        }
        return p
    }

    /// Paint semantic decorations once behind nodes and connections. Matrix
    /// cells are intentionally translucent so boundary shading remains visible.
    func drawStructure(_ ctx: CGContext, visible: CGRect, cellsOnly: Bool, transitionsOnly: Bool = false) {
        for i in decorationIndex.query(visible).sorted() {
            let decoration = decorations[i]
            let cell = decoration.kind == .matrixCell || decoration.kind == .matrixHeader
            guard cell == cellsOnly, decoration.bounds.intersects(visible),
                  !transitionsOnly || enteringDecorationOpacity[decoration.identity] != nil else { continue }
            drawDecoration(decoration, opacity: enteringDecorationOpacity[decoration.identity] ?? 1, ctx: ctx)
        }
        guard !retiringDecorations.isEmpty else { return }
        ctx.saveGState()
        clipRetiringContent(in: visible, ctx: ctx)
        for decoration in retiringDecorations where decoration.bounds.intersects(visible) {
            let cell = decoration.kind == .matrixCell || decoration.kind == .matrixHeader
            guard cell == cellsOnly else { continue }
            drawDecoration(decoration, opacity: retiringDecorationAlphas[decoration.identity] ?? 0, ctx: ctx)
        }
        ctx.restoreGState()
    }

    private func drawDecoration(_ d: CanvasDecoration, opacity: CGFloat, ctx: CGContext) {
        guard opacity > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(min(1, max(0, opacity)))
        switch d.kind {
        case .matrixCell, .matrixHeader:
            let header = d.kind == .matrixHeader
            ctx.addPath(d.path)
            ctx.setFillColor(d.color.withAlphaComponent(header ? (themeDark ? 0.18 : 0.10) : (themeDark ? 0.065 : 0.038)).cgColor)
            ctx.fillPath()
            ctx.addPath(d.path)
            ctx.setStrokeColor(d.color.withAlphaComponent(header ? 0.45 : 0.24).cgColor)
            ctx.setLineWidth(max(0.75/camera.scale,0.8))
            ctx.strokePath()
        case .spine, .axis, .bus, .bracket, .tick:
            ctx.addPath(d.path)
            let strong = d.kind == .spine || d.kind == .axis
            ctx.setStrokeColor(d.color.withAlphaComponent(strong ? 0.90 : 0.72).cgColor)
            ctx.setLineWidth(max(0.85/camera.scale, strong ? 2.6 : (d.kind == .tick ? 1.4 : 1.8)))
            ctx.strokePath()
        @unknown default:
            ctx.addPath(d.path); ctx.setStrokeColor(d.color.cgColor); ctx.setLineWidth(1.6); ctx.strokePath()
        }
        if let label = d.label, camera.scale > 0.28 {
            let size = label.size()
            if let r = d.rect, r.width > 2, r.height > 2 {
                ctx.saveGState(); ctx.clip(to:r.insetBy(dx:3,dy:2))
                label.draw(at:CGPoint(x:r.midX-size.width/2,y:r.midY-size.height/2))
                ctx.restoreGState()
            } else {
                label.draw(at: CGPoint(x:d.bounds.maxX-size.width-8,y:d.bounds.maxY-size.height-8))
            }
        }
    }

    private func edgePath(_ c: CanvasCurve, style: TopicStyle, tapered: Bool? = nil, allowRoutingOverride: Bool = true) -> CGPath {
        let width=max(0.6,min(16,CGFloat(style.lineWidth)))
        let line=style.lineStyle.lowercased()
        let useTapered = tapered ?? style.tapered
        // Routing, taper and hand-drawn texture are independent switches.
        // Preserve semantic structural connections while allowing user
        // routing overrides for ordinary parent-child branches.
        if allowRoutingOverride && (line.contains("straight") || line=="line") {
            return polylinePath([c.a,c.b],style:style,tapered:useTapered)
        }
        if allowRoutingOverride && (line.contains("elbow") || line.contains("orthogonal") || line.contains("angle")) {
            let horizontal=abs(c.c1.x-c.a.x)>0.01
            if horizontal {
                let mid=(c.a.x+c.b.x)/2
                return polylinePath([c.a,CGPoint(x:mid,y:c.a.y),CGPoint(x:mid,y:c.b.y),c.b],style:style,tapered:useTapered)
            } else {
                let mid=(c.a.y+c.b.y)/2
                return polylinePath([c.a,CGPoint(x:c.a.x,y:mid),CGPoint(x:c.b.x,y:mid),c.b],style:style,tapered:useTapered)
            }
        }
        if style.handDrawn {
            let count=24
            let pts=(0...count).map { i -> CGPoint in
                let t=CGFloat(i)/CGFloat(count)
                let point=c.point(t)
                let before=c.point(max(0,t-0.02)),after=c.point(min(1,t+0.02))
                let dx=after.x-before.x,dy=after.y-before.y,len=max(0.001,hypot(dx,dy))
                let noise=sin(t*16*CGFloat.pi)*sin(t*CGFloat.pi)*0.9
                return CGPoint(x:point.x-dy/len*noise,y:point.y+dx/len*noise)
            }
            return polylinePath(pts,style:style,sampled:true,tapered:useTapered)
        }
        if useTapered {
            return c.taperedPath(startWidth: max(6.8, width * 3.1), endWidth: max(1.9, width * 0.95))
        }
        return c.path
    }
}
