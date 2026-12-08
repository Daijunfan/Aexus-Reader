import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Annotation geometry, accessories and their shared painted bounds.
extension MapCanvas {
    private func annotationLabel(_ value: String, in rect: CGRect,
                                 fontSize: CGFloat, weight: NSFont.Weight,
                                 color: NSColor? = nil) -> CanvasAnnotationLabel {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        let normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let text = NSAttributedString(string: normalized, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color ?? ink, .paragraphStyle: paragraph
        ])
        return CanvasAnnotationLabel(rect: rect, text: text)
    }

    func calloutTail(from node: CGRect, to body: CGRect) -> CGPath {
        let path = CGMutablePath()
        guard !node.isNull, !body.isEmpty, !body.isInfinite, !node.intersects(body) else { return path }
        let tip = CGPoint(x: max(node.minX, min(node.maxX, body.midX)),
                          y: max(node.minY, min(node.maxY, body.midY)))
        let dx = tip.x - body.midX, dy = tip.y - body.midY
        path.move(to: tip)
        if abs(dx) / max(1, body.width) > abs(dy) / max(1, body.height) {
            let margin = min(13, body.height / 2)
            let y = max(body.minY + margin, min(body.maxY - margin, tip.y))
            let x = dx < 0 ? body.minX + 1 : body.maxX - 1
            path.addLine(to: CGPoint(x: x, y: y - 6))
            path.addLine(to: CGPoint(x: x, y: y + 6))
        } else {
            let margin = min(13, body.width / 2)
            let x = max(body.minX + margin, min(body.maxX - margin, tip.x))
            let y = dy < 0 ? body.minY + 1 : body.maxY - 1
            path.addLine(to: CGPoint(x: x - 6, y: y))
            path.addLine(to: CGPoint(x: x + 6, y: y))
        }
        path.closeSubpath()
        return path
    }

    func summaryConnector(from group: CGRect, to label: CGRect, rootMidX: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard !group.isNull, !label.isEmpty else { return path }
        let sign: CGFloat = group.midX < rootMidX ? -1 : 1
        let start = CGPoint(x: (sign < 0 ? group.minX : group.maxX) + 39 * sign, y: group.midY)
        let nearest = CGPoint(x: max(label.minX, min(label.maxX, start.x)),
                              y: max(label.minY, min(label.maxY, start.y)))
        let dx = nearest.x - start.x, dy = nearest.y - start.y
        let distance = hypot(dx, dy)
        // The normal 8pt brace-to-label gap stays unchanged. A moved label gets
        // a connector ending before the text, rather than another label copy.
        guard distance.isFinite, distance > 12 else { return path }
        // Route against the currently presented bodies, including during a
        // reflow. Canvas and exports share Core's deterministic obstacle rules.
        return AnnotationLayout.summaryConnector(from: start, to: label,
                                                   avoiding: nodes.values.map(\.frame))
    }

    func updateAnnotations(_ sheet: Sheet, placements: AnnotationPlacements, reusingText: Bool) {
        let previousCallouts = callouts
        let previousBoundaries = boundaryLabels
        let previousSummaries = summaryLabels
        callouts.removeAll(keepingCapacity: true)
        boundaryLabels.removeAll(keepingCapacity: true)
        summaryLabels.removeAll(keepingCapacity: true)
        summaryConnectors.removeAll(keepingCapacity: true)
        if !reusingText { worldBounds = worldBounds.union(placements.bounds) }
        func label(_ value: String, in rect: CGRect, fontSize: CGFloat,
                   weight: NSFont.Weight, color: NSColor? = nil, previous: CanvasAnnotationLabel?) -> CanvasAnnotationLabel {
            if reusingText, let previous {
                return CanvasAnnotationLabel(rect: rect, text: previous.text)
            }
            return annotationLabel(value, in: rect, fontSize: fontSize, weight: weight, color: color)
        }
        let defaultCalloutText = NSColor.canvasHex(currentPalette.calloutText) ?? ink
        for (id, rawBody) in placements.callouts {
            guard let node = nodes[id], let value = node.topic.callout else { continue }
            // AnnotationLayout.compute already applies Topic.calloutOffset canonically.
            let body = rawBody
            let tail = calloutTail(from: node.frame, to: body)
            let path = CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
            let inset = AnnotationLayout.calloutTextInset
            let textColor = NSColor.canvasHex(node.topic.calloutStyle?.textColor) ?? defaultCalloutText
            let text = label(value, in: body.insetBy(dx: inset.width, dy: inset.height),
                             fontSize: AnnotationLayout.calloutFontSize, weight: .regular,
                             color: textColor, previous: previousCallouts[id]?.label)
            var painted = body.insetBy(dx: -2, dy: -2)
            if !tail.isEmpty { painted = painted.union(tail.boundingBoxOfPath.insetBy(dx: -2, dy: -2)) }
            callouts[id] = CanvasCallout(body: body, path: path, tail: tail, label: text, bounds: painted)
        }
        for boundary in sheet.boundaries {
            guard let rect = placements.boundaryLabels[boundary.id] else { continue }
            boundaryLabels[boundary.id] = label(boundary.title, in: rect,
                fontSize: AnnotationLayout.boundaryFontSize, weight: .medium,
                previous: previousBoundaries[boundary.id])
        }
        for summary in sheet.summaries {
            guard let rect = placements.summaryLabels[summary.id] else { continue }
            let sumTextColor = NSColor.canvasHex(summary.topicStyle?.textColor) ?? ink
            summaryLabels[summary.id] = label(summary.title, in: rect,
                fontSize: AnnotationLayout.summaryFontSize, weight: .medium,
                color: sumTextColor, previous: previousSummaries[summary.id])
        }
    }

    func updateMovingAccessories(from previousFrames: [UUID: CGRect]) {
        var moved: [UUID: [CanvasLabelBadge]] = [:]
        moved.reserveCapacity(labelBadges.count)
        // Target accessory membership is fixed for this reflow. Most large
        // maps have no labels; do not rescan every topic on every display tick.
        for id in labelBadges.keys {
            guard let node = nodes[id] else { continue }
            if let previous = previousFrames[id], let badges = labelBadges[id],
               previous.size == node.frame.size {
                let dx = node.frame.minX - previous.minX
                let dy = node.frame.minY - previous.minY
                if dx.isFinite, dy.isFinite {
                    moved[id] = badges.map {
                        CanvasLabelBadge(text: $0.text, rect: $0.rect.offsetBy(dx: dx, dy: dy))
                    }
                } else { moved[id] = makeLabelBadges(node) }
            } else {
                moved[id] = makeLabelBadges(node)
            }
        }
        labelBadges = moved
    }

    func updateAccessories() {
        var retained: [UUID: CanvasEquation] = [:]
        labelBadges.removeAll(keepingCapacity: true)
        for (id, node) in nodes {
            if let source = node.topic.equation, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let size = topicFontSize(node.topic.style, root: id == rootID)
                if let cached = equations[id], cached.source == source, cached.fontSize == size {
                    retained[id] = cached
                } else {
                    let layout = MathTypesetter.layout(source, fontSize: size)
                    if !layout.isEmpty {
                        retained[id] = CanvasEquation(source: source, fontSize: size, layout: layout,
                                                      path: MathTypesetter.path(layout))
                    }
                }
            }
            if !node.topic.labels.isEmpty { labelBadges[id] = makeLabelBadges(node) }
        }
        equations = retained
    }

    private func makeLabelBadges(_ node: CanvasNode) -> [CanvasLabelBadge] {
        let content = topicContentArea(for: node)
        let available = max(1, content.width)
        let labels = node.topic.labels
        let shown: [String]
        if labels.count > 1, available < 64 {
            shown = [String(labels.count) + " labels"]
        } else if labels.count > 2, available < 80 {
            shown = [labels[0], "+" + String(labels.count - 1)]
        } else {
            shown = Array(labels.prefix(2)) + (labels.count > 2 ? ["+" + String(labels.count - 2)] : [])
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        var result: [CanvasLabelBadge] = []
        var x = content.minX
        let right = content.maxX
        for (index, title) in shown.enumerated() {
            let label = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: ink,
                .paragraphStyle: style
            ])
            let reserve = CGFloat(shown.count - index - 1) * 28
            let width = min(max(1, right - x - reserve), max(24, min(140, ceil(label.size().width) + 12)))
            let rect = CGRect(x: x, y: content.maxY - 16, width: width, height: 16)
            result.append(CanvasLabelBadge(text: label, rect: rect))
            x += width + 4
        }
        return result
    }

    func equationOrigin(_ equation: CanvasEquation, node: CanvasNode) -> CGPoint {
        let content = topicContentArea(for: node)
        let labelsHeight: CGFloat = node.topic.labels.isEmpty ? 0 : 19
        return CGPoint(x: content.midX - equation.layout.size.width / 2,
                       y: content.maxY - labelsHeight - equation.layout.size.height)
    }

    func labelSize(_ text: String, fontSize: CGFloat, weight: NSFont.Weight = .regular) -> CGSize {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight)
        ]).size()
    }

    func detailsBadges(for node: CanvasNode) -> [CanvasDetailsBadge] {
        var items: [(CanvasTopicDetailsRequest.Action, CanvasDetailsBadge.Kind)] = []
        if !node.topic.notes.isEmpty { items.append((.notes, .notes)) }
        if let link = node.topic.link?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty {
            let isTopicLink = link.lowercased().hasPrefix("xmind:#")
            items.append((.hyperlink, isTopicLink ? .topicLink : .hyperlink))
        }
        let hasAttachmentName = !(node.topic.attachmentName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasAttachmentResource = !(node.topic.attachmentResource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if hasAttachmentName || hasAttachmentResource {
            items.append((.notes, .attachment))
        }
        guard !items.isEmpty else { return [] }

        // Optically integrate trailing detail icons INSIDE the topic card's title row,
        // using the exact strip reserved by `MindLayout.topicSize` via `DetailsAccessoryTokens`.
        let iconSize = AnnotationLayout.DetailsAccessoryTokens.iconSize
        let spacing = AnnotationLayout.DetailsAccessoryTokens.iconSpacing
        let step = iconSize + spacing
        let totalW = CGFloat(items.count) * iconSize + CGFloat(max(0, items.count - 1)) * spacing
        let content = topicContentArea(for: node)
        let hasRightImage = node.topic.imageDisplaySize != nil && node.topic.resolvedImagePlacement == "right"
        let trailingEdge = hasRightImage
            ? content.maxX
            : (node.frame.maxX - AnnotationLayout.DetailsAccessoryTokens.trailingPadding)
        let startX = max(content.minX, trailingEdge - totalW)

        let textRect = topicTextArea(for: node)
        let inTreeTable = presentationLayout?.isInsideTreeTable(node.topic.id) == true
        let rawShape = effectiveShape(for: node.topic, depth: node.depth)
        let shape = (inTreeTable && rawShape.contains("underline")) ? "none" : rawShape
        let midY = topicRowMidY(for: node, textRect: textRect, shape: shape)
        let y = midY - iconSize / 2

        return items.enumerated().map { index, item in
            let rect = CGRect(x: startX + CGFloat(index) * step, y: y, width: iconSize, height: iconSize)
            return CanvasDetailsBadge(action: item.0, kind: item.1, rect: rect)
        }
    }

    func drawDetailsBadge(_ badge: CanvasDetailsBadge, baseInk: NSColor, isHovered: Bool, ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let rgb = baseInk.usingColorSpace(.sRGB)
        let inkLuminance = rgb.map { 0.2126 * $0.redComponent + 0.7152 * $0.greenComponent + 0.0722 * $0.blueComponent } ?? 0
        let lightInkOnFilledCard = inkLuminance > 0.65

        let strokeColor: NSColor
        let targetAlpha = isHovered ? CanvasTokens.DetailsBadge.hoverAlpha : CanvasTokens.DetailsBadge.restAccentAlpha
        switch badge.kind {
        case .notes:
            strokeColor = baseInk.withAlphaComponent(isHovered ? CanvasTokens.DetailsBadge.hoverAlpha : CanvasTokens.DetailsBadge.restNotesAlpha)
        case .hyperlink:
            strokeColor = (lightInkOnFilledCard ? baseInk : chromeAccent).withAlphaComponent(targetAlpha)
        case .topicLink:
            strokeColor = (lightInkOnFilledCard ? baseInk : NSColor.systemPurple).withAlphaComponent(targetAlpha)
        case .attachment:
            strokeColor = (lightInkOnFilledCard ? baseInk : NSColor.systemOrange).withAlphaComponent(targetAlpha)
        }

        // No detached floating box at rest; reveal a soft rounded hover pill on pointer hover.
        if isHovered {
            let inset = CanvasTokens.DetailsBadge.hoverPillInset
            let pillRect = badge.rect.insetBy(dx: -inset, dy: -inset)
            let corner = CanvasTokens.DetailsBadge.hoverPillCornerRadius
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.addPath(pillPath)
            ctx.setFillColor(strokeColor.withAlphaComponent(CanvasTokens.DetailsBadge.hoverFillAlpha).cgColor)
            ctx.fillPath()
        }

        ctx.translateBy(x: badge.rect.minX, y: badge.rect.minY)
        ctx.scaleBy(x: badge.rect.width / 14, y: badge.rect.height / 13)
        ctx.setShouldAntialias(true)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(CanvasTokens.DetailsBadge.strokeWidth)
        ctx.setStrokeColor(strokeColor.cgColor)
        let path = CGMutablePath()
        switch badge.kind {
        case .notes:
            path.move(to: CGPoint(x: 8.5, y: 1.5))
            path.addLine(to: CGPoint(x: 3.5, y: 1.5))
            path.addQuadCurve(to: CGPoint(x: 2, y: 3), control: CGPoint(x: 2, y: 1.5))
            path.addLine(to: CGPoint(x: 2, y: 10.5))
            path.addQuadCurve(to: CGPoint(x: 3.5, y: 12), control: CGPoint(x: 2, y: 12))
            path.addLine(to: CGPoint(x: 10.5, y: 12))
            path.addQuadCurve(to: CGPoint(x: 12, y: 10.5), control: CGPoint(x: 12, y: 12))
            path.addLine(to: CGPoint(x: 12, y: 5))
            path.closeSubpath()
            path.move(to: CGPoint(x: 8.5, y: 1.5))
            path.addLine(to: CGPoint(x: 8.5, y: 5))
            path.addLine(to: CGPoint(x: 12, y: 5))
            path.move(to: CGPoint(x: 4.5, y: 7.5))
            path.addLine(to: CGPoint(x: 9.5, y: 7.5))
            path.move(to: CGPoint(x: 4.5, y: 9.5))
            path.addLine(to: CGPoint(x: 8, y: 9.5))
        case .hyperlink:
            path.move(to: CGPoint(x: 6, y: 2.5))
            path.addLine(to: CGPoint(x: 3.5, y: 2.5))
            path.addQuadCurve(to: CGPoint(x: 2, y: 4), control: CGPoint(x: 2, y: 2.5))
            path.addLine(to: CGPoint(x: 2, y: 10))
            path.addQuadCurve(to: CGPoint(x: 3.5, y: 11.5), control: CGPoint(x: 2, y: 11.5))
            path.addLine(to: CGPoint(x: 9.5, y: 11.5))
            path.addQuadCurve(to: CGPoint(x: 11, y: 10), control: CGPoint(x: 11, y: 11.5))
            path.addLine(to: CGPoint(x: 11, y: 7.5))
            path.move(to: CGPoint(x: 6.5, y: 7))
            path.addLine(to: CGPoint(x: 12, y: 1.5))
            path.move(to: CGPoint(x: 8, y: 1.5))
            path.addLine(to: CGPoint(x: 12, y: 1.5))
            path.addLine(to: CGPoint(x: 12, y: 5.5))
        case .topicLink:
            // Internal jump arrow inside rounded box
            path.addRoundedRect(in: CGRect(x: 2, y: 2, width: 10, height: 9), cornerWidth: 2, cornerHeight: 2)
            path.move(to: CGPoint(x: 4.5, y: 6.5)); path.addLine(to: CGPoint(x: 9.5, y: 6.5))
            path.move(to: CGPoint(x: 7.5, y: 4.3)); path.addLine(to: CGPoint(x: 9.8, y: 6.5)); path.addLine(to: CGPoint(x: 7.5, y: 8.7))
        case .attachment:
            // Crisp paperclip vector
            path.move(to: CGPoint(x: 10.5, y: 5.2))
            path.addLine(to: CGPoint(x: 5.4, y: 10.3))
            path.addQuadCurve(to: CGPoint(x: 3.1, y: 8.0), control: CGPoint(x: 3.2, y: 11.2))
            path.addLine(to: CGPoint(x: 8.4, y: 2.7))
            path.addQuadCurve(to: CGPoint(x: 11.4, y: 5.7), control: CGPoint(x: 11.2, y: 2.0))
            path.addLine(to: CGPoint(x: 6.7, y: 10.4))
        }
        ctx.addPath(path)
        ctx.strokePath()
    }

    func paintBounds(for node: CanvasNode) -> CGRect {
        var painted = node.frame.insetBy(dx: -24, dy: -24)
        if !node.topic.children.isEmpty { painted = painted.union(collapseRect(node).insetBy(dx: -4, dy: -4)) }
        if let addRect = quickAddRect(for: node) { painted = painted.union(addRect.insetBy(dx: -3, dy: -3)) }
        for badge in detailsBadges(for: node) { painted = painted.union(badge.rect.insetBy(dx: -2, dy: -2)) }
        if let callout = callouts[node.topic.id] { painted = painted.union(callout.bounds) }
        return painted
    }

    func paintBounds(for curve: CanvasCurve, title: String, includingHandles: Bool = false, isStraight: Bool = false) -> CGRect {
        var painted = isStraight
            ? CGRect(x: min(curve.a.x, curve.b.x), y: min(curve.a.y, curve.b.y),
                     width: abs(curve.b.x - curve.a.x), height: abs(curve.b.y - curve.a.y)).insetBy(dx: -12, dy: -12)
            : curve.bounds
        if !title.isEmpty {
            let size = labelSize(title, fontSize: 12, weight: .medium)
            let midpoint = isStraight
                ? CGPoint(x: (curve.a.x + curve.b.x) * 0.5, y: (curve.a.y + curve.b.y) * 0.5)
                : curve.point(0.5)
            painted = painted.union(CGRect(x: midpoint.x - size.width / 2 - 9,
                                          y: midpoint.y - size.height / 2 - 4,
                                          width: size.width + 18, height: size.height + 8))
        }
        if includingHandles && !isStraight {
            let radius = 6 / camera.scale
            for point in [curve.c1, curve.c2] {
                painted = painted.union(CGRect(x: point.x - radius, y: point.y - radius,
                                              width: radius * 2, height: radius * 2))
            }
        }
        return painted
    }

    func paintBoundsForBoundary(_ rect: CGRect, label: CGRect?) -> CGRect {
        guard !rect.isNull else { return .null }
        var painted = rect.insetBy(dx: -1, dy: -1)
        if let label { painted = painted.union(label) }
        return painted
    }

    func paintBoundsForSummary(_ rect: CGRect, label: CGRect?, connector: CGPath?,
                                      rootMidX: CGFloat) -> CGRect {
        guard !rect.isNull else { return .null }
        let left = rect.midX < rootMidX
        let sign: CGFloat = left ? -1 : 1
        let x = (left ? rect.minX : rect.maxX) + 15 * sign
        let edge = x + 12 * sign
        let brace = CGRect(x: min(x, edge + 12 * sign), y: rect.minY, width: 24, height: rect.height)
        var painted = brace.insetBy(dx: -2, dy: -2)
        if let label { painted = painted.union(label) }
        if let connector, !connector.isEmpty {
            painted = painted.union(connector.boundingBoxOfPath.insetBy(dx: -1, dy: -1))
        }
        return painted
    }
    func subtreeBounds(_ ids: [UUID], includingAnnotations: Bool = false, includeDetailsBadges: Bool = false) -> CGRect {
        var rect = CGRect.null
        var stack = ids
        var seen = Set<UUID>()
        while let id = stack.popLast() {
            guard seen.insert(id).inserted, let n = nodes[id] else { continue }
            let rollupTotal = taskRollupCounts[id]?.total ?? 0
            let descTasks = max(0, rollupTotal - (n.topic.task != nil ? 1 : 0))
            var envelope = AnnotationLayout.envelopeFrame(for: n.topic, frame: n.frame, descendantTaskCount: descTasks)
            if includeDetailsBadges {
                let inset = CanvasTokens.DetailsBadge.hoverPillInset
                for badge in detailsBadges(for: n) {
                    envelope = envelope.union(badge.rect.insetBy(dx: -inset, dy: -inset))
                }
            }
            rect = rect.union(includingAnnotations ? (presentedPaintBounds(id) ?? envelope).union(envelope) : envelope)
            if !n.topic.collapsed { stack.append(contentsOf:n.topic.children.map(\.id)) }
        }
        if includingAnnotations, let sheet = store?.sheet {
            for boundary in sheet.boundaries where boundary.topics.contains(where: { seen.contains($0) }) {
                if let painted = boundaryPaintBounds[boundary.id] { rect = rect.union(painted) }
            }
            for summary in sheet.summaries where summary.topics.contains(where: { seen.contains($0) }) {
                if let painted = summaryPaintBounds[summary.id] { rect = rect.union(painted) }
            }
        }
        return rect
    }
    func boundaryShapePath(_ r: CGRect, shape: String?) -> CGPath {
        switch shape?.lowercased() {
        case "rect", "rectangle":
            return CGPath(rect: r, transform: nil)
        case "wave", "waves":
            let p = CGMutablePath()
            let amp: CGFloat = 4.5, step: CGFloat = 18
            func addWave(from a: CGPoint, to b: CGPoint, nx: CGFloat, ny: CGFloat) {
                let len = hypot(b.x - a.x, b.y - a.y)
                let count = max(2, Int((len / step).rounded()))
                for i in 0..<count {
                    let t0 = CGFloat(i) / CGFloat(count)
                    let t1 = CGFloat(i + 1) / CGFloat(count)
                    let tm = (t0 + t1) * 0.5
                    let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
                    let end = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                    let ctrl = CGPoint(x: a.x + (b.x - a.x) * tm + nx * amp * sign,
                                       y: a.y + (b.y - a.y) * tm + ny * amp * sign)
                    p.addQuadCurve(to: end, control: ctrl)
                }
            }
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            addWave(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: r.minY), nx: 0, ny: -1)
            addWave(from: CGPoint(x: r.maxX, y: r.minY), to: CGPoint(x: r.maxX, y: r.maxY), nx: 1, ny: 0)
            addWave(from: CGPoint(x: r.maxX, y: r.maxY), to: CGPoint(x: r.minX, y: r.maxY), nx: 0, ny: 1)
            addWave(from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.minX, y: r.minY), nx: -1, ny: 0)
            p.closeSubpath()
            return p
        case "scallop", "cloud":
            let p = CGMutablePath()
            let amp: CGFloat = 6, step: CGFloat = 20
            func addScallop(from a: CGPoint, to b: CGPoint, nx: CGFloat, ny: CGFloat) {
                let len = hypot(b.x - a.x, b.y - a.y)
                let count = max(2, Int((len / step).rounded()))
                for i in 0..<count {
                    let t0 = CGFloat(i) / CGFloat(count)
                    let t1 = CGFloat(i + 1) / CGFloat(count)
                    let tm = (t0 + t1) * 0.5
                    let end = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                    let ctrl = CGPoint(x: a.x + (b.x - a.x) * tm + nx * amp,
                                       y: a.y + (b.y - a.y) * tm + ny * amp)
                    p.addQuadCurve(to: end, control: ctrl)
                }
            }
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            addScallop(from: CGPoint(x: r.minX, y: r.minY), to: CGPoint(x: r.maxX, y: r.minY), nx: 0, ny: -1)
            addScallop(from: CGPoint(x: r.maxX, y: r.minY), to: CGPoint(x: r.maxX, y: r.maxY), nx: 1, ny: 0)
            addScallop(from: CGPoint(x: r.maxX, y: r.maxY), to: CGPoint(x: r.minX, y: r.maxY), nx: 0, ny: 1)
            addScallop(from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.minX, y: r.minY), nx: -1, ny: 0)
            p.closeSubpath()
            return p
        case "tension":
            let p = CGMutablePath()
            let pull = min(14, min(r.width, r.height) * 0.14)
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.minY + pull))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.maxX - pull, y: r.midY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY), control: CGPoint(x: r.midX, y: r.maxY - pull))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY), control: CGPoint(x: r.minX + pull, y: r.midY))
            p.closeSubpath()
            return p
        default:
            return CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil)
        }
    }

    func boundaryTitlePillRect(for boundary: Boundary, box: CGRect) -> CGRect? {
        let title = boundary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let size = labelSize(title, fontSize: AnnotationLayout.boundaryFontSize, weight: .semibold)
        return AnnotationLayout.boundaryHeaderPillRect(
            textSize: size,
            box: box,
            placedLabel: boundaryLabels[boundary.id]?.rect
        )
    }

    func drawBoundaries(_ sheet: Sheet, ctx: CGContext, visible: CGRect) {
        let defaultColor = NSColor.canvasHex(currentPalette.boundaryColor) ?? .systemBlue
        for b in sheet.boundaries {
            let r = AnnotationLayout.boundaryBox(for: boundaryBounds[b.id] ?? .null)
            guard !r.isNull, (boundaryPaintBounds[b.id] ?? r).insetBy(dx: -12, dy: -16).intersects(visible) else { continue }
            let isSelected = store?.selectedAnnotation == .boundary(b.id)
            let borderColor = NSColor.canvasHex(b.borderColor) ?? defaultColor
            let fillColor = NSColor.canvasHex(b.fillColor) ?? borderColor
            let p = boundaryShapePath(r, shape: b.shape)
            ctx.saveGState()
            ctx.addPath(p)
            ctx.setFillColor(fillColor.withAlphaComponent(themeDark ? 0.14 : 0.08).cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setStrokeColor((isSelected ? chromeAccent : borderColor).withAlphaComponent(isSelected ? 1.0 : 0.88).cgColor)
            let dash: [CGFloat]
            switch b.lineStyle?.lowercased() {
            case "solid": dash = []
            case "dotted", "dot": dash = [1.5, 4]
            default: dash = [6, 4]
            }
            let lw = b.borderWidth.map { CGFloat(max(0.5, min(8, $0))) } ?? 1.5
            ctx.setLineWidth(max(0.85 / camera.scale, isSelected ? max(2.2, lw + 0.6) : lw))
            ctx.setLineDash(phase: 0, lengths: dash)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            if isSelected {
                ctx.addPath(p)
                ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.20).cgColor)
                ctx.setLineWidth(5 / camera.scale)
                ctx.strokePath()
            }
            // Crisp opaque rounded title pill sitting astride the top-left border
            if editingAnnotation != .boundary(b.id), let pillRect = boundaryTitlePillRect(for: b, box: r) {
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                              color: NSColor.black.withAlphaComponent(themeDark ? 0.25 : 0.10).cgColor)
                ctx.addPath(pillPath)
                ctx.setFillColor((isSelected ? chromeAccent : borderColor).cgColor)
                ctx.fillPath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                let titleAttr = NSAttributedString(string: b.title, attributes: [
                    .font: NSFont.systemFont(ofSize: AnnotationLayout.boundaryFontSize, weight: .semibold),
                    .foregroundColor: contrastingColor(for: isSelected ? chromeAccent : borderColor)
                ])
                let ts = titleAttr.size()
                titleAttr.draw(at: CGPoint(x: pillRect.midX - ts.width / 2, y: pillRect.midY - ts.height / 2))
            }
            ctx.restoreGState()
        }
    }

    func relationshipCurve(_ a: CGRect, _ b: CGRect, source: UUID, target: UUID, title: String) -> CanvasCurve {
        let labelSize = title.isEmpty ? .zero : NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium)
        ]).size()

        let rootMidX = rootID.flatMap { nodes[$0]?.frame.midX } ?? 0
        let boundaryBoxes = boundaryBounds.values
            .map { AnnotationLayout.boundaryBox(for: $0) }
            .filter { !$0.isNull }
        let summaryBraces = summaryBounds.values
            .map { AnnotationLayout.summaryBraceRect(for: $0, rootMidX: rootMidX) }
            .filter { !$0.isNull }
        let summaryRects = summaryLabels.values.map(\.rect)
        let calloutRects = callouts.values.map(\.body)
        let taskPillRects: [CGRect] = nodes.values.compactMap { node in
            let rollupTotal = taskRollupCounts[node.topic.id]?.total ?? 0
            let descTasks = max(0, rollupTotal - (node.topic.task != nil ? 1 : 0))
            return AnnotationLayout.taskMetadataPillRect(for: node.topic, frame: node.frame, descendantTaskCount: descTasks)
        }
        let matrixRects: [CGRect] = decorations.compactMap { dec in
            guard dec.kind == .matrixCell || dec.kind == .matrixHeader else { return nil }
            let r = dec.rect ?? dec.bounds
            return r.isNull ? nil : r
        }
        let branchEdges = edges.map { edge in
            RelationshipEdgeObstacle(
                parent: edge.identity.parent,
                child: edge.identity.child,
                bounds: edge.bounds,
                points: edge.geometry?.points ?? []
            )
        }
        let topicFrames = nodes.mapValues(\.frame)
        let obstacles = RelationshipRoutingObstacles(
            topicFrames: topicFrames,
            boundaryBoxes: boundaryBoxes,
            summaryBraces: summaryBraces,
            summaryLabels: summaryRects,
            callouts: calloutRects,
            taskPills: taskPillRects,
            matrixCells: matrixRects,
            branchEdges: branchEdges
        )
        let routed = AnnotationLayout.relationshipCurve(
            from: a,
            to: b,
            sourceID: source,
            targetID: target,
            labelSize: labelSize,
            obstacles: obstacles
        )
        return CanvasCurve(a: routed.a, b: routed.b, c1: routed.c1, c2: routed.c2)
    }

    private func drawArrowhead(at tip: CGPoint, angle: CGFloat, style: String, color: NSColor, width: CGFloat, ctx: CGContext) {
        let kind = style.lowercased()
        guard kind != "none" else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let len = max(8, width * 4.5)
        switch kind {
        case "dot", "circle":
            let r = max(3.2, width * 1.8)
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2))
        case "diamond":
            let half = len * 0.58
            let back = CGPoint(x: tip.x - len * cos(angle), y: tip.y - len * sin(angle))
            let mid = CGPoint(x: (tip.x + back.x) * 0.5, y: (tip.y + back.y) * 0.5)
            let nx = -sin(angle) * half * 0.6, ny = cos(angle) * half * 0.6
            let p = CGMutablePath()
            p.move(to: tip)
            p.addLine(to: CGPoint(x: mid.x + nx, y: mid.y + ny))
            p.addLine(to: back)
            p.addLine(to: CGPoint(x: mid.x - nx, y: mid.y - ny))
            p.closeSubpath()
            ctx.setFillColor(color.cgColor)
            ctx.addPath(p); ctx.fillPath()
        case "open":
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(width)
            ctx.move(to: CGPoint(x: tip.x - len * cos(angle - 0.48), y: tip.y - len * sin(angle - 0.48)))
            ctx.addLine(to: tip)
            ctx.addLine(to: CGPoint(x: tip.x - len * cos(angle + 0.48), y: tip.y - len * sin(angle + 0.48)))
            ctx.strokePath()
        default: // "arrow" (filled triangular arrowhead)
            let p = CGMutablePath()
            p.move(to: tip)
            p.addLine(to: CGPoint(x: tip.x - len * cos(angle - 0.44), y: tip.y - len * sin(angle - 0.44)))
            p.addLine(to: CGPoint(x: tip.x - len * cos(angle + 0.44), y: tip.y - len * sin(angle + 0.44)))
            p.closeSubpath()
            ctx.setFillColor(color.cgColor)
            ctx.addPath(p); ctx.fillPath()
        }
    }

    func relationshipLabelPillRect(for relation: Relationship, curve: CanvasCurve) -> CGRect? {
        guard !relation.title.isEmpty else { return nil }
        let isStraight = relation.lineShape?.lowercased() == "straight"
        let p = isStraight
            ? CGPoint(x: (curve.a.x + curve.b.x) * 0.5, y: (curve.a.y + curve.b.y) * 0.5)
            : curve.point(0.5)
        let size = labelSize(relation.title, fontSize: 12, weight: .medium)
        return CGRect(x: p.x - size.width / 2 - 8, y: p.y - size.height / 2 - 3.5,
                      width: size.width + 16, height: size.height + 7)
    }

    func drawRelationships(_ sheet: Sheet, ctx: CGContext, visible: CGRect) {
        let defaultColor = NSColor.canvasHex(currentPalette.relationshipColor) ?? .systemOrange
        for relation in sheet.relationships {
            guard let base = relationCurves[relation.id] else { continue }
            let isSelected = activeRelation == relation.id || store?.selectedAnnotation == .relationship(relation.id)
            var a = base.a, b = base.b
            if let ep = relationEndpointDrag, ep.id == relation.id {
                if ep.isStart { a = ep.currentWorld } else { b = ep.currentWorld }
            }
            let c1 = isSelected && relationHandle == 1 ? (relationPreview ?? base.c1) : base.c1
            let c2 = isSelected && relationHandle == 2 ? (relationPreview ?? base.c2) : base.c2
            let curve = CanvasCurve(a: a, b: b, c1: c1, c2: c2)
            let isStraight = relation.lineShape?.lowercased() == "straight"
            let path: CGPath
            if isStraight {
                let p = CGMutablePath()
                p.move(to: curve.a); p.addLine(to: curve.b)
                path = p
            } else {
                path = curve.path
            }
            let painted = isSelected
                ? paintBounds(for: curve, title: relation.title, includingHandles: !isStraight, isStraight: isStraight)
                : (relationshipPaintBounds[relation.id] ?? curve.bounds)
            guard painted.insetBy(dx: -14, dy: -14).intersects(visible) else { continue }
            let baseColor = NSColor.canvasHex(relation.lineColor) ?? defaultColor
            let color = isSelected ? chromeAccent : baseColor
            let lw = max(0.85 / camera.scale, CGFloat(relation.lineWidth ?? 1.9))
            let dash: [CGFloat]
            switch relation.lineStyle?.lowercased() {
            case "solid": dash = []
            case "dotted", "dot": dash = [1.5, 4]
            default: dash = [6, 4]
            }

            ctx.saveGState()
            if isSelected {
                ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.20).cgColor)
                ctx.setLineWidth(lw + 4 / camera.scale)
                ctx.addPath(path); ctx.strokePath()
            }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineDash(phase: 0, lengths: dash)
            ctx.addPath(path); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            let endAngle = isStraight
                ? atan2(curve.b.y - curve.a.y, curve.b.x - curve.a.x)
                : atan2(curve.b.y - curve.c2.y, curve.b.x - curve.c2.x)
            let startAngle = isStraight
                ? atan2(curve.a.y - curve.b.y, curve.a.x - curve.b.x)
                : atan2(curve.a.y - curve.c1.y, curve.a.x - curve.c1.x)
            drawArrowhead(at: curve.b, angle: endAngle, style: relation.endArrow ?? "arrow", color: color, width: lw, ctx: ctx)
            drawArrowhead(at: curve.a, angle: startAngle, style: relation.startArrow ?? "none", color: color, width: lw, ctx: ctx)

            if isSelected {
                if !isStraight {
                    ctx.setLineWidth(1 / camera.scale)
                    ctx.setStrokeColor(color.withAlphaComponent(0.45).cgColor)
                    ctx.setLineDash(phase: 0, lengths: [3 / camera.scale, 3 / camera.scale])
                    ctx.move(to: curve.a); ctx.addLine(to: curve.c1)
                    ctx.move(to: curve.b); ctx.addLine(to: curve.c2)
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                    for handle in [curve.c1, curve.c2] {
                        let radius = 5 / camera.scale
                        let rect = CGRect(x: handle.x - radius, y: handle.y - radius, width: 2 * radius, height: 2 * radius)
                        ctx.setFillColor(NSColor.systemYellow.cgColor); ctx.fillEllipse(in: rect)
                        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1.5 / camera.scale); ctx.strokeEllipse(in: rect)
                    }
                }
                // Draggable start & end endpoint handles for retargeting
                for endpoint in [curve.a, curve.b] {
                    let radius = 4.5 / camera.scale
                    let rect = CGRect(x: endpoint.x - radius, y: endpoint.y - radius, width: 2 * radius, height: 2 * radius)
                    ctx.setFillColor(paper.cgColor); ctx.fillEllipse(in: rect)
                    ctx.setStrokeColor(chromeAccent.cgColor); ctx.setLineWidth(1.6 / camera.scale); ctx.strokeEllipse(in: rect)
                }
            }

            // Opaque rounded label pill (with subtle border + soft shadow) so curves NEVER slice through text!
            if editingAnnotation != .relationship(relation.id),
               let pillRect = relationshipLabelPillRect(for: relation, curve: curve) {
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                              color: NSColor.black.withAlphaComponent(themeDark ? 0.30 : 0.09).cgColor)
                ctx.setFillColor(paper.cgColor)
                ctx.addPath(pillPath); ctx.fillPath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setStrokeColor(color.withAlphaComponent(isSelected ? 0.9 : 0.42).cgColor)
                ctx.setLineWidth(max(0.75 / camera.scale, 1.0))
                ctx.addPath(pillPath); ctx.strokePath()
                let label = NSAttributedString(string: relation.title, attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: ink
                ])
                let size = label.size()
                label.draw(at: CGPoint(x: pillRect.midX - size.width / 2, y: pillRect.midY - size.height / 2))
            }
            ctx.restoreGState()
        }
    }

    func drawPendingRelationshipPreview(_ ctx: CGContext) {
        guard let sourceID = store?.pendingRelationshipSourceID,
              let sourceFrame = nodes[sourceID]?.frame,
              let mouseWorld = pendingRelationMouseWorld else { return }
        let targetPoint: CGPoint
        if let hoverID = pendingRelationHoverTarget, hoverID != sourceID, let targetFrame = nodes[hoverID]?.frame {
            targetPoint = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        } else {
            targetPoint = mouseWorld
        }
        let start = CGPoint(x: sourceFrame.midX, y: sourceFrame.midY)
        let dx = targetPoint.x - start.x, dy = targetPoint.y - start.y
        let curve = CanvasCurve(
            a: start,
            b: targetPoint,
            c1: CGPoint(x: start.x + dx * 0.35 - dy * 0.18, y: start.y + dy * 0.35 + dx * 0.18),
            c2: CGPoint(x: start.x + dx * 0.65 - dy * 0.18, y: start.y + dy * 0.65 + dx * 0.18)
        )
        ctx.saveGState()
        ctx.setStrokeColor(chromeAccent.cgColor)
        ctx.setLineWidth(max(1.0 / camera.scale, 2.0))
        ctx.setLineDash(phase: 0, lengths: [6 / camera.scale, 4 / camera.scale])
        ctx.addPath(curve.path)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        let angle = atan2(curve.b.y - curve.c2.y, curve.b.x - curve.c2.x)
        drawArrowhead(at: curve.b, angle: angle, style: "arrow", color: chromeAccent, width: max(1.0 / camera.scale, 2.0), ctx: ctx)
        ctx.restoreGState()
    }

    func summaryBracePath(for r: CGRect, left: Bool, shape: String?) -> CGPath {
        let sign: CGFloat = left ? -1 : 1
        let x = (left ? r.minX : r.maxX) + 15 * sign
        let edge = x + 12 * sign
        let tip = edge + 12 * sign
        let p = CGMutablePath()
        let canonical = Summary.canonicalBraceShape(shape) ?? shape?.lowercased() ?? "curly"
        switch canonical {
        case "square", "bracket":
            p.move(to: CGPoint(x: x, y: r.minY))
            p.addLine(to: CGPoint(x: edge, y: r.minY))
            p.addLine(to: CGPoint(x: edge, y: r.maxY))
            p.addLine(to: CGPoint(x: x, y: r.maxY))
            p.move(to: CGPoint(x: edge, y: r.midY))
            p.addLine(to: CGPoint(x: tip, y: r.midY))
        case "round":
            let rad = min(14, r.height * 0.35)
            p.move(to: CGPoint(x: x, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: edge, y: r.minY + rad), control: CGPoint(x: edge, y: r.minY))
            p.addLine(to: CGPoint(x: edge, y: r.maxY - rad))
            p.addQuadCurve(to: CGPoint(x: x, y: r.maxY), control: CGPoint(x: edge, y: r.maxY))
            p.move(to: CGPoint(x: edge, y: r.midY))
            p.addLine(to: CGPoint(x: tip, y: r.midY))
        case "angled", "angle":
            p.move(to: CGPoint(x: x, y: r.minY))
            p.addLine(to: CGPoint(x: tip, y: r.midY))
            p.addLine(to: CGPoint(x: x, y: r.maxY))
        default: // "curly" — smooth 4-segment cubic-Bezier curly brace matching StructureGeometry
            let pts = StructureGeometry.curlyBracePoints(
                tip: x, rail: edge, waist: tip,
                lo: r.minY, hi: r.maxY, cross: r.midY,
                horizontal: true, samplesPerSegment: 12
            )
            if let first = pts.first {
                p.move(to: first)
                for pt in pts.dropFirst() { p.addLine(to: pt) }
            }
        }
        return p
    }

    func drawSummaries(_ sheet: Sheet, ctx: CGContext, visible: CGRect) {
        let defaultColor = NSColor.canvasHex(currentPalette.summaryColor) ?? ink.withAlphaComponent(0.7)
        for summary in sheet.summaries {
            let r = summaryBounds[summary.id] ?? .null
            guard !r.isNull, (summaryPaintBounds[summary.id] ?? r).insetBy(dx: -12, dy: -12).intersects(visible) else { continue }
            let isSelected = store?.selectedAnnotation == .summary(summary.id)
            let left = r.midX < (nodes[sheet.root.id]?.frame.midX ?? 0)
            let color = isSelected ? chromeAccent : (NSColor.canvasHex(summary.lineColor) ?? defaultColor)
            let p = summaryBracePath(for: r, left: left, shape: summary.braceShape)
            ctx.saveGState()
            if isSelected {
                ctx.addPath(p)
                ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(5 / camera.scale)
                ctx.strokePath()
            }
            ctx.addPath(p)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(max(0.85 / camera.scale, isSelected ? 2.2 : 1.8))
            ctx.strokePath()
            if let connector = summaryConnectors[summary.id] {
                ctx.addPath(connector)
                ctx.setLineWidth(max(0.75 / camera.scale, 1.1))
                ctx.setStrokeColor(color.withAlphaComponent(0.65).cgColor)
                ctx.strokePath()
            }
            if editingAnnotation != .summary(summary.id), let label = summaryLabels[summary.id] {
                let box = label.rect.insetBy(dx: -7, dy: -4)
                let boxPath = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
                let boxFill = NSColor.canvasHex(summary.topicStyle?.fill)
                    ?? (themeDark ? CanvasTokens.Colors.summaryLabelFillDark.nsColor : CanvasTokens.Colors.summaryLabelFillLight.nsColor)
                let boxBorder = isSelected ? chromeAccent : (NSColor.canvasHex(summary.topicStyle?.border) ?? color.withAlphaComponent(0.55))
                ctx.addPath(boxPath); ctx.setFillColor(boxFill.cgColor); ctx.fillPath()
                ctx.addPath(boxPath); ctx.setStrokeColor(boxBorder.cgColor)
                ctx.setLineWidth(max(0.75 / camera.scale, isSelected ? 1.8 : 1.1)); ctx.strokePath()
                label.text.draw(with: label.rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
            ctx.restoreGState()
        }
    }
}
