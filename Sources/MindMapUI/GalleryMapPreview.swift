import SwiftUI
import AppKit
import CoreGraphics
import MindMapCore

func galleryColor(_ hex: String?, fallback: Color) -> Color {
    guard let hex else { return fallback }
    return Color(inspectorHex: hex) ?? fallback
}

/// Compact native rendering. Structural lines and cells come from Core's
/// StructureScene rather than independently invented thumbnail diagrams.
@MainActor
struct GalleryMap: View {
    let preview: GallerySheet
    var detailed = false

    private var paper: Color {
        galleryColor(preview.sheet.options.background ?? preview.palette.canvas, fallback: .white)
    }

    private var paperIsDark: Bool {
        guard let rgb = NSColor(paper).usingColorSpace(.sRGB) else { return false }
        return rgb.redComponent * 0.2126 + rgb.greenComponent * 0.7152 + rgb.blueComponent * 0.0722 < 0.4
    }

    var body: some View {
        Canvas { context, size in
            var context = context
            let geometry = GalleryPreviewGeometry(bounds: preview.bounds.insetBy(dx: -8, dy: -8),
                                                  padding: detailed ? 20 : 12)
            guard let scale = geometry.scale(in: size) else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -geometry.bounds.midX, y: -geometry.bounds.midY)
            drawMap(&context, scale: scale)
        } symbols: {
            ForEach(preview.markerIDs, id: \.self) { marker in
                MarkerGlyph(marker, size: 13).tag(marker)
            }
        }
        .background(paper)
        .accessibilityHidden(true)
    }

    private func branchColor(_ index: Int) -> Color {
        let branches = preview.palette.branches
        guard !branches.isEmpty else { return .accentColor }
        return galleryColor(branches[(preview.sheet.options.rainbow ? max(0, index) : 0) % branches.count],
                            fallback: .accentColor)
    }

    private func drawMap(_ context: inout GraphicsContext, scale: CGFloat) {
        let ink = galleryColor(preview.palette.topicText, fallback: .primary)
        let root = galleryColor(preview.palette.root, fallback: .accentColor)
        let darkPaper = paperIsDark
        let minimumLine = (detailed ? 0.7 : 0.5) / scale
        for decoration in preview.scene.decorations {
            guard let owner = preview.lookup[decoration.owner] else { continue }
            // The editor uses topic ink for root-owned structure geometry and
            // the authored border/branch color for a mixed structure's owner.
            let color = owner.topic.id == preview.sheet.root.id ? ink :
                galleryColor(owner.topic.style.border, fallback: branchColor(owner.branch))
            if let rect = decoration.rect {
                let header = decoration.kind == .matrixHeader
                let fillOpacity = header ? (darkPaper ? 0.18 : 0.10) : (darkPaper ? 0.065 : 0.038)
                let path = Path(roundedRect: rect, cornerRadius: 3)
                context.fill(path, with: .color(color.opacity(fillOpacity)))
                context.stroke(path, with: .color(color.opacity(header ? 0.45 : 0.24)),
                               lineWidth: max(0.75 / scale, 0.8))
            }
            if decoration.points.count > 1 {
                let strong = decoration.kind == .spine || decoration.kind == .axis
                let width: CGFloat = strong ? 2.6 : (decoration.kind == .tick ? 1.4 : 1.8)
                context.stroke(linePath(decoration.points),
                               with: .color(color.opacity(strong ? 0.90 : 0.72)),
                               style: StrokeStyle(lineWidth: max(0.85 / scale, width),
                                                  lineCap: .round, lineJoin: .round))
            }
            if detailed, let title = decoration.title, let rect = decoration.rect,
               !title.isEmpty, rect.width > 2, rect.height > 2 {
                var labelContext = context
                labelContext.clip(to: Path(rect.insetBy(dx: 3, dy: 2)))
                labelContext.draw(Text(title).font(.system(size: 11, weight: .semibold))
                    .foregroundColor(ink.opacity(0.78)), at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }
        // Reuse the visible subtree union and Core's measured label placement.
        for boundary in preview.sheet.boundaries {
            guard let rect = preview.boundaryBounds[boundary.id], !rect.isNull else { continue }
            let expanded = rect.insetBy(dx: -14, dy: -14)
            let path = Path(roundedRect: expanded, cornerRadius: 14)
            let color = galleryColor("#8490A9", fallback: .gray)
            let dash: [CGFloat]
            switch boundary.lineStyle?.lowercased() {
            case "solid": dash = []
            case "dotted": dash = [1, 4]
            default: dash = [6, 4]
            }
            context.fill(path, with: .color(color.opacity(0.08)))
            context.stroke(path, with: .color(color.opacity(0.85)),
                           style: StrokeStyle(lineWidth: max(1.5, minimumLine),
                                              lineCap: .round, lineJoin: .round, dash: dash))
            if detailed || AnnotationLayout.boundaryFontSize * scale >= 3.5,
               let label = preview.annotations.boundaryLabels[boundary.id] {
                context.draw(annotationText(boundary.title, size: AnnotationLayout.boundaryFontSize,
                                            weight: .medium, color: ink), in: label)
            }
        }
        for connection in preview.scene.connections {
            guard connection.points.count > 1 else { continue }
            let child = preview.lookup[connection.child]
            let color = galleryColor(child?.topic.style.border, fallback: branchColor(child?.branch ?? 0))
            let width = max(minimumLine, min(5, CGFloat(child?.topic.style.lineWidth ?? 2)))
            let path: Path
            if connection.kind == .cubic, connection.points.count == 4 {
                path = Path { p in
                    p.move(to: connection.points[0])
                    p.addCurve(to: connection.points[3], control1: connection.points[1],
                               control2: connection.points[2])
                }
            } else { path = linePath(connection.points) }
            let lineStyle = child?.topic.style.lineStyle.lowercased() ?? ""
            let dash: [CGFloat] = lineStyle.contains("dash") ? [6, 4] : lineStyle.contains("dot") ? [1, 4] : []
            context.stroke(path, with: .color(color),
                           style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
        }
        // Relationship arcs are distinct from the parent–child structure.
        for relationship in preview.sheet.relationships {
            guard let source = preview.layout.frames[relationship.source],
                  let target = preview.layout.frames[relationship.target] else { continue }
            let a = CGPoint(x: source.midX, y: source.midY)
            let b = CGPoint(x: target.midX, y: target.midY)
            let lift = min(90, max(24, abs(a.x - b.x) * 0.25))
            let c1 = relationship.control1 ?? CGPoint(x: a.x, y: a.y - lift)
            let c2 = relationship.control2 ?? CGPoint(x: b.x, y: b.y - lift)
            let path = Path { p in
                p.move(to: a)
                p.addCurve(to: b, control1: c1, control2: c2)
            }
            context.stroke(path, with: .color(ink.opacity(0.65)),
                           style: StrokeStyle(lineWidth: max(1.4, minimumLine), dash: [7, 4]))
            if detailed, !relationship.title.isEmpty {
                // Midpoint of the cubic, not the centre of its control polygon.
                let midpoint = CGPoint(x: (a.x + 3 * c1.x + 3 * c2.x + b.x) / 8,
                                       y: (a.y + 3 * c1.y + 3 * c2.y + b.y) / 8)
                let title = context.resolve(Text(relationship.title).font(.system(size: 11, weight: .medium)).foregroundColor(ink))
                let size = title.measure(in: CGSize(width: 180, height: 20))
                let label = CGRect(x: midpoint.x - size.width / 2, y: midpoint.y - size.height - 3,
                                   width: size.width, height: size.height)
                context.fill(Path(roundedRect: label.insetBy(dx: -4, dy: -2), cornerRadius: 4), with: .color(paper))
                context.draw(title, in: label)
            }
        }
        for summary in preview.sheet.summaries {
            guard let rect = preview.summaryBounds[summary.id], !rect.isNull else { continue }
            let rootMidX = preview.layout.frames[preview.sheet.root.id]?.midX ?? 0
            let left = rect.midX < rootMidX
            let sign: CGFloat = left ? -1 : 1
            let x = (left ? rect.minX : rect.maxX) + 15 * sign
            let rail = x + 12 * sign
            let path = Path { p in
                p.move(to: CGPoint(x: x, y: rect.minY))
                p.addQuadCurve(to: CGPoint(x: rail, y: rect.minY + 10), control: CGPoint(x: rail, y: rect.minY))
                p.addLine(to: CGPoint(x: rail, y: rect.midY - 8))
                p.addQuadCurve(to: CGPoint(x: rail + 12 * sign, y: rect.midY), control: CGPoint(x: rail, y: rect.midY))
                p.addQuadCurve(to: CGPoint(x: rail, y: rect.midY + 8), control: CGPoint(x: rail, y: rect.midY))
                p.addLine(to: CGPoint(x: rail, y: rect.maxY - 10))
                p.addQuadCurve(to: CGPoint(x: x, y: rect.maxY), control: CGPoint(x: rail, y: rect.maxY))
            }
            context.stroke(path, with: .color(ink.opacity(0.7)), lineWidth: max(1.7, minimumLine))
            if let label = preview.annotations.summaryLabels[summary.id] {
                let connector = summaryConnector(from: rect, to: label, rootMidX: rootMidX)
                context.stroke(connector, with: .color(ink.opacity(0.5)), lineWidth: max(1, minimumLine))
                if detailed || AnnotationLayout.summaryFontSize * scale >= 3.5 {
                    context.draw(annotationText(summary.title, size: AnnotationLayout.summaryFontSize,
                                                weight: .medium, color: ink), in: label)
                }
            }
        }
        for node in preview.nodes {
            let style = node.topic.style
            let branch = branchColor(node.branch)
            let isRoot = node.topic.id == preview.sheet.root.id
            let solidMain = node.depth == 1 && preview.palette.usesSolidMainTopics
            let opacity = style.fillOpacity.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 1
            let baseFill = galleryColor(style.fill, fallback: isRoot ? root :
                node.depth == 1 ? branch.opacity(solidMain ? 1 : (darkPaper ? 0.20 : 0.17)) : paper)
            let fill = baseFill.opacity(opacity)
            let border = galleryColor(style.border, fallback: isRoot ? baseFill : branch)
            let shape = canonicalShape(style.shape)
            let plain = shape.contains("none") || shape.contains("underline") || shape == "bracket"
            let path = nodePath(node.frame, shape: shape)
            // Imported text/line aliases can retain a fill attribute. The
            // production renderer still treats these as outline-only shapes.
            if !plain { context.fill(path, with: .color(fill)) }
            let connectorWidth = style.lineWidth.isFinite ? max(0, style.lineWidth) : 2
            let borderWidth = style.borderWidth.flatMap { $0.isFinite ? min(12, max(0, $0)) : nil }
                .map { CGFloat($0) } ?? max(minimumLine, min(4, CGFloat(connectorWidth) * 0.65))
            let borderOpacity = isRoot ? 0.30 : node.depth == 1 ? 0.90 : 0.65
            let outlineColor = style.border == nil
                ? Color(nsColor: NSColor(border).withAlphaComponent(CGFloat(borderOpacity))) : border
            let dash: [CGFloat]
            switch style.borderDash?.lowercased() {
            case "dashed": dash = [max(3, borderWidth * 3), max(2, borderWidth * 2)]
            case "dotted": dash = [max(0.1, borderWidth * 0.1), max(2, borderWidth * 2.5)]
            default: dash = []
            }
            if borderWidth > 0 && !shape.contains("none") {
                let outline = shape.contains("underline")
                    ? linePath([CGPoint(x: node.frame.minX, y: node.frame.maxY),
                                CGPoint(x: node.frame.maxX, y: node.frame.maxY)]) : path
                context.stroke(outline, with: .color(outlineColor),
                               style: StrokeStyle(lineWidth: borderWidth, lineCap: .round,
                                                  lineJoin: .round, dash: dash))
            }
            let preferredInk = isRoot && !plain
                ? galleryColor(preview.palette.rootText, fallback: .white) : ink
            let automaticInk = readableInk(preferredInk, on: plain ? paper : fill,
                adjust: solidMain || style.fill != nil || style.fillOpacity != nil || preview.sheet.options.background != nil)
            let textColor = galleryColor(style.textColor, fallback: automaticInk)
            if let image = preview.images[node.topic.id],
               let imageRect = node.topic.imageDisplayRect(in: node.frame.insetBy(dx: 8, dy: 8)) {
                context.draw(Image(decorative: image, scale: 1), in: imageRect)
            }
            drawTitle(node, color: textColor, scale: scale, context: &context)
            drawAccessoryRows(node, color: textColor, branch: branch, scale: scale, context: &context)
            if let progress = preview.taskProgress[node.topic.id] {
                let bar = CGRect(x: node.frame.minX + 8, y: node.frame.maxY - 4,
                                 width: max(0, node.frame.width - 16), height: 2)
                var progressContext = context
                if !plain { progressContext.clip(to: path) }
                progressContext.fill(Path(bar), with: .color(border.opacity(0.2)))
                let filled = CGRect(x: bar.minX, y: bar.minY,
                                    width: bar.width * CGFloat(progress) / 100, height: bar.height)
                progressContext.fill(Path(filled), with: .color(border))
            }
            if let note = node.topic.callout,
               let rect = preview.annotations.callouts[node.topic.id] {
                let tail = calloutTail(from: node.frame, to: rect)
                let body = Path(roundedRect: rect, cornerRadius: 7)
                context.fill(tail, with: .color(paper))
                context.stroke(tail, with: .color(border.opacity(0.7)), lineWidth: max(1, minimumLine))
                context.fill(body, with: .color(paper))
                context.stroke(body, with: .color(border.opacity(0.7)), lineWidth: max(1, minimumLine))
                if detailed || AnnotationLayout.calloutFontSize * scale >= 3.5 {
                    let inset = AnnotationLayout.calloutTextInset
                    context.draw(annotationText(note, size: AnnotationLayout.calloutFontSize,
                                                weight: .regular, color: ink),
                                 in: rect.insetBy(dx: inset.width, dy: inset.height))
                }
            }
        }
    }

    private func drawAccessoryRows(_ node: GalleryNode, color: Color, branch: Color,
                                   scale: CGFloat, context: inout GraphicsContext) {
        let paddingY: CGFloat = node.topic.id == preview.sheet.root.id ? 14 : 9
        let labelHeight: CGFloat = node.topic.labels.isEmpty ? 0 : 19
        if let equation = node.equation {
            let size = equation.layout.size
            if detailed || size.height * scale >= 3 {
                var mathContext = context
                mathContext.translateBy(x: node.frame.midX - size.width / 2,
                                        y: node.frame.maxY - paddingY - labelHeight - size.height)
                mathContext.fill(Path(equation.path), with: .color(color))
            }
        }
        guard labelHeight > 0, detailed || 10 * scale >= 2.1 else { return }
        let paddingX: CGFloat = node.topic.id == preview.sheet.root.id ? 24 : 15
        let available = max(1, node.frame.width - paddingX * 2)
        let labels = node.topic.labels
        let shown: [String]
        if labels.count > 1 && available < 64 {
            shown = [String(labels.count) + " labels"]
        } else if labels.count > 2 && available < 80 {
            shown = [labels[0], "+" + String(labels.count - 1)]
        } else {
            shown = Array(labels.prefix(2)) + (labels.count > 2 ? ["+" + String(labels.count - 2)] : [])
        }
        let labelInk = galleryColor(preview.palette.topicText, fallback: .primary)
        let labelBorder = galleryColor(node.topic.style.border, fallback: branch)
        var x = node.frame.minX + paddingX
        let right = node.frame.maxX - paddingX
        for (index, title) in shown.enumerated() {
            let text = context.resolve(Text(title).font(.system(size: 10, weight: .medium))
                .foregroundColor(labelInk))
            let measured = text.measure(in: CGSize(width: 140, height: 16))
            let reserve = CGFloat(shown.count - index - 1) * 28
            let width = min(max(1, right - x - reserve), max(24, min(140, ceil(measured.width) + 12)))
            let row = CGRect(x: x, y: node.frame.maxY - paddingY - 16, width: width, height: 16)
            let capsule = Path(roundedRect: row, cornerRadius: 5)
            context.fill(capsule, with: .color(paper.opacity(0.92)))
            context.stroke(capsule, with: .color(labelBorder.opacity(0.24)), lineWidth: 0.7)
            var labelContext = context
            labelContext.clip(to: capsule)
            labelContext.draw(text, in: row.insetBy(dx: 6, dy: 2))
            x += width + 4
        }
    }

    private func readableInk(_ preferred: Color, on fill: Color, adjust: Bool) -> Color {
        guard adjust,
              let surface = NSColor(fill).usingColorSpace(.sRGB),
              let background = NSColor(paper).usingColorSpace(.sRGB),
              let foreground = NSColor(preferred).usingColorSpace(.sRGB) else { return preferred }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
            0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let alpha = surface.alphaComponent
        let surfaceLight = luminance(
            surface.redComponent * alpha + background.redComponent * (1 - alpha),
            surface.greenComponent * alpha + background.greenComponent * (1 - alpha),
            surface.blueComponent * alpha + background.blueComponent * (1 - alpha))
        let textLight = luminance(foreground.redComponent, foreground.greenComponent, foreground.blueComponent)
        let contrast = (max(surfaceLight, textLight) + 0.05) / (min(surfaceLight, textLight) + 0.05)
        guard contrast < 4.5 else { return preferred }
        let dark = galleryColor("#172033", fallback: .black)
        let darkLight = luminance(CGFloat(23) / 255, CGFloat(32) / 255, CGFloat(51) / 255)
        let darkContrast = (max(surfaceLight, darkLight) + 0.05) / (min(surfaceLight, darkLight) + 0.05)
        let whiteContrast = 1.05 / (surfaceLight + 0.05)
        if darkContrast >= 4.5 || whiteContrast >= 4.5 {
            return darkContrast >= whiteContrast ? dark : .white
        }
        // Measure the color that will actually be painted. Mid-gray surfaces
        // can require true black after both branded dark ink and white fall short.
        let blackContrast = (surfaceLight + 0.05) / 0.05
        return blackContrast >= whiteContrast ? .black : .white
    }

    private func drawTitle(_ node: GalleryNode, color: Color, scale: CGFloat,
                           context: inout GraphicsContext) {
        let style = node.topic.style
        let isRoot = node.topic.id == preview.sheet.root.id
        let requestedSize = style.fontSize ?? (isRoot ? 22 : 15)
        let fontSize = CGFloat(requestedSize.isFinite ? min(144, max(8, requestedSize)) : 15)
        guard detailed || fontSize * scale >= 2.1 || isRoot else { return }
        let defaultWeight: Font.Weight = isRoot ? .semibold : node.depth == 1 ? .medium : .regular
        let weight: Font.Weight = style.bold.map { $0 ? .bold : .regular } ?? defaultWeight
        var font = style.fontName.map { Font.custom($0, size: fontSize).weight(weight) }
            ?? .system(size: fontSize, weight: weight)
        if style.italic == true { font = font.italic() }
        let paddingX: CGFloat = isRoot ? 24 : 15
        let paddingY: CGFloat = isRoot ? 14 : 9
        var rect = node.frame.insetBy(dx: paddingX, dy: paddingY)
        let labelHeight: CGFloat = node.topic.labels.isEmpty ? 0 : 19
        let equationHeight = node.equation.map { $0.layout.size.height + 8 } ?? 0
        rect.size.height = max(1, rect.height - labelHeight - equationHeight)
        if let imageSize = node.topic.imageDisplaySize {
            let reserved = imageSize.height + TopicMedia.imageSpacing
            rect.origin.y += reserved
            rect.size.height = max(1, rect.height - reserved)
        }
        if style.shape.lowercased() == "callout" {
            rect.size.height = max(1, rect.height - min(9, node.frame.height * 0.24))
        }
        guard rect.width > 0, rect.height > 0 else { return }
        let label = node.number.isEmpty ? node.topic.displayTitle : node.number + "  " + node.topic.displayTitle
        let text = context.resolve(Text(label.isEmpty ? " " : label).font(font).foregroundColor(color)
            .underline(style.underline == true)
            .strikethrough(style.strikethrough == true))
        // Reserve the same 15pt per marker as the editor and Core layout. The
        // symbols reuse the actual marker artwork instead of substitute emoji.
        let markers = Array(node.topic.markers.prefix(8))
        let markerWidth = min(max(0, rect.width - 1), CGFloat(markers.count) * 15)
        let usableWidth = max(1, rect.width - markerWidth)
        let measured = text.measure(in: CGSize(width: usableWidth, height: rect.height))
        let width = min(usableWidth, measured.width)
        let height = min(rect.height, measured.height)
        let start: CGFloat
        switch style.textAlignment?.lowercased() {
        case "left": start = rect.minX
        case "right": start = rect.maxX - width - markerWidth
        default: start = rect.midX - (width + markerWidth) / 2
        }
        for (index, marker) in markers.enumerated() {
            let x = start + CGFloat(index) * 15
            guard x + 13 <= start + markerWidth else { break }
            if let symbol = context.resolveSymbol(id: marker) {
                context.draw(symbol, at: CGPoint(x: x + 6.5, y: rect.midY))
            }
        }
        var clipped = context
        clipped.clip(to: Path(node.frame.insetBy(dx: 3, dy: 2)))
        clipped.draw(text, in: CGRect(x: start + markerWidth, y: rect.midY - height / 2,
                                     width: width, height: height))
    }

    private func canonicalShape(_ value: String) -> String {
        switch value.lowercased() {
        case "plain", "text": return "none"
        case "line": return "underline"
        default: return value.lowercased()
        }
    }

    private func annotationText(_ value: String, size: CGFloat, weight: Font.Weight, color: Color) -> Text {
        Text(value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
            .font(.system(size: size, weight: weight)).foregroundColor(color)
    }

    private func calloutTail(from node: CGRect, to body: CGRect) -> Path {
        Path { path in
            guard !node.isNull, !body.isEmpty, !body.isInfinite, !node.intersects(body) else { return }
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
        }
    }

    private func summaryConnector(from group: CGRect, to label: CGRect, rootMidX: CGFloat) -> Path {
        Path { path in
            guard !group.isNull, !label.isEmpty else { return }
            let sign: CGFloat = group.midX < rootMidX ? -1 : 1
            let start = CGPoint(x: (sign < 0 ? group.minX : group.maxX) + 39 * sign, y: group.midY)
            let nearest = CGPoint(x: max(label.minX, min(label.maxX, start.x)),
                                  y: max(label.minY, min(label.maxY, start.y)))
            let dx = nearest.x - start.x, dy = nearest.y - start.y
            let distance = hypot(dx, dy)
            guard distance.isFinite, distance > 12 else { return }
            path.move(to: start)
            path.addLine(to: CGPoint(x: nearest.x - dx / distance * 4,
                                    y: nearest.y - dy / distance * 4))
        }
    }

    private func linePath(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
        }
    }

    private func nodePath(_ rect: CGRect, shape: String) -> Path {
        if shape.contains("ellipse") || shape.contains("circle") || shape.contains("oval") {
            return Path(ellipseIn: rect)
        }
        if shape.contains("diamond") || shape.contains("rhombus") {
            return Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
                path.closeSubpath()
            }
        }
        if shape == "parallelogram" || shape.contains("hexagon") {
            return Path { path in
                let cut = min(rect.height * 0.25, rect.width * 0.2)
                path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
                if shape == "parallelogram" {
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                } else {
                    path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                    path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
                }
                path.closeSubpath()
            }
        }
        if shape == "cloud" {
            return Path { path in
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
                }
                path.move(to: point(0.09, 0.68))
                path.addCurve(to: point(0.15, 0.21), control1: point(-0.02, 0.68), control2: point(-0.02, 0.21))
                path.addCurve(to: point(0.38, 0.12), control1: point(0.13, -0.01), control2: point(0.31, -0.03))
                path.addCurve(to: point(0.65, 0.12), control1: point(0.43, -0.02), control2: point(0.58, -0.03))
                path.addCurve(to: point(0.87, 0.21), control1: point(0.72, -0.03), control2: point(0.89, 0.01))
                path.addCurve(to: point(0.92, 0.69), control1: point(1.04, 0.20), control2: point(1.03, 0.62))
                path.addCurve(to: point(0.68, 0.89), control1: point(0.96, 0.91), control2: point(0.78, 1.01))
                path.addCurve(to: point(0.40, 0.89), control1: point(0.62, 1.03), control2: point(0.45, 1.02))
                path.addCurve(to: point(0.09, 0.68), control1: point(0.31, 1.02), control2: point(0.09, 0.98))
                path.closeSubpath()
            }
        }
        if shape == "bracket" {
            return Path { path in
                let cut = min(9, rect.width * 0.15)
                path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
                path.move(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            }
        }
        if shape == "callout" {
            return Path { path in
                let tail = min(9, rect.height * 0.24)
                let bottom = rect.maxY - tail
                let x = rect.minX + min(18, rect.width * 0.28)
                let radius = min(7, rect.height * 0.18)
                path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
                path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + radius),
                                  control: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: bottom - radius))
                path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: bottom),
                                  control: CGPoint(x: rect.maxX, y: bottom))
                path.addLine(to: CGPoint(x: x + tail * 1.5, y: bottom))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
                path.addLine(to: CGPoint(x: x, y: bottom))
                path.addLine(to: CGPoint(x: rect.minX + radius, y: bottom))
                path.addQuadCurve(to: CGPoint(x: rect.minX, y: bottom - radius),
                                  control: CGPoint(x: rect.minX, y: bottom))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
                path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY),
                                  control: CGPoint(x: rect.minX, y: rect.minY))
                path.closeSubpath()
            }
        }
        if shape.contains("pill") || shape.contains("capsule") {
            return Path(roundedRect: rect, cornerRadius: rect.height / 2)
        }
        if shape.contains("rect") && !shape.contains("round") { return Path(rect) }
        return Path(roundedRect: rect, cornerRadius: min(9, rect.height / 3))
    }
}
