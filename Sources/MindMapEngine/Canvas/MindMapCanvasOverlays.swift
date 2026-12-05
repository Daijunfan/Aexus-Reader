import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import MarginCore

extension MindMapInfiniteCanvasNSView {
    private func drawArrowhead(in ctx: CGContext, tip: CGPoint, from prev: CGPoint, color: CGColor) {
        let angle = atan2(tip.y - prev.y, tip.x - prev.x)
        let len: CGFloat = 9.0
        let spread: CGFloat = .pi / 6.2
        let p1 = CGPoint(x: tip.x - cos(angle - spread) * len, y: tip.y - sin(angle - spread) * len)
        let p2 = CGPoint(x: tip.x - cos(angle + spread) * len, y: tip.y - sin(angle + spread) * len)

        let arrow = CGMutablePath()
        arrow.move(to: tip)
        arrow.addLine(to: p1)
        arrow.addLine(to: p2)
        arrow.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(arrow)
        ctx.fillPath()
    }

    func drawArrivalPulseRings(around rect: CGRect, progress: CGFloat, in ctx: CGContext, palette: MarginThemePalette) {
        ctx.saveGState()
        for ring in 0..<2 {
            let localP = min(1.0, max(0.0, progress * 1.25 - CGFloat(ring) * 0.22))
            guard localP > 0 && localP < 1.0 else { continue }
            let expand = 6.0 + localP * 26.0
            let alpha = Double((1.0 - localP) * 0.78)
            let r = rect.insetBy(dx: -expand, dy: -expand)
            let path = CGPath(roundedRect: r, cornerWidth: MarginTokens.cardCornerRadius + expand * 0.4, cornerHeight: MarginTokens.cardCornerRadius + expand * 0.4, transform: nil)
            ctx.setStrokeColor(palette.accent.withOpacity(alpha).cgColor)
            ctx.setLineWidth(2.6 - localP * 1.2)
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    func drawInteractiveOverlay(in ctx: CGContext, palette: MarginThemePalette) {
        if let extSnap = externalDragSnapZone {
            drawDropSnapZoneIndicator(extSnap, in: ctx, palette: palette)
        } else if let extPt = externalDragWorldPoint {
            let invZ = inverseClampedZoom
            let ghost = CGRect(x: extPt.x - 104 * invZ, y: extPt.y - 24 * invZ, width: 208 * invZ, height: 48 * invZ)
            let path = CGPath(
                roundedRect: ghost,
                cornerWidth: MarginTokens.Radius.card * invZ,
                cornerHeight: MarginTokens.Radius.card * invZ,
                transform: nil
            )
            ctx.saveGState()
            ctx.setFillColor(palette.accent.withOpacity(0.12).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(1.6 * invZ)
            ctx.setLineDash(phase: 0, lengths: [5.5 * invZ, 3.8 * invZ])
            ctx.addPath(path)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawSnapFloatingBadge(
                text: "松手新建卡片",
                anchor: CGPoint(x: ghost.minX + 8 * invZ, y: ghost.minY - 25 * invZ),
                fill: palette.accent,
                palette: palette,
                in: ctx
            )
            ctx.restoreGState()
        }

        switch interaction {
        case let .marqueeSelecting(startW, curW, _, _):
            let r = CGRect(
                x: min(startW.x, curW.x),
                y: min(startW.y, curW.y),
                width: abs(curW.x - startW.x),
                height: abs(curW.y - startW.y)
            )
            guard r.width > 1.5 || r.height > 1.5 else { break }
            ctx.saveGState()
            ctx.setFillColor(palette.accent.withOpacity(0.12).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(palette.accent.withOpacity(0.88).cgColor)
            ctx.setLineWidth(1.25 / max(0.35, zoomScale))
            ctx.stroke(r)
            ctx.restoreGState()

        case let .lassoSelecting(points, _, _):
            guard points.count >= 2 else { break }
            let path = CGMutablePath()
            path.move(to: points[0])
            for pt in points.dropFirst() {
                path.addLine(to: pt)
            }
            path.closeSubpath()

            ctx.saveGState()
            ctx.setFillColor(palette.selectionFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(1.6 / max(0.35, zoomScale))
            ctx.setLineDash(phase: 0, lengths: [6 / max(0.35, zoomScale), 4 / max(0.35, zoomScale)])
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()

        case let .creatingFrame(startW, curW):
            let r = CGRect(
                x: min(startW.x, curW.x),
                y: min(startW.y, curW.y),
                width: abs(curW.x - startW.x),
                height: abs(curW.y - startW.y)
            )
            let path = CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.saveGState()
            ctx.setFillColor(palette.accent.withOpacity(0.10).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(2.0 / max(0.4, zoomScale))
            ctx.setLineDash(phase: 0, lengths: [7, 4])
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()

        case let .creatingCrossLink(sourceID, curW, hoveredTargetID):
            guard let srcRect = snapshot.nodeRects[sourceID] else { break }
            let start: CGPoint
            let end: CGPoint
            let c1: CGPoint
            let c2: CGPoint
            if let tid = hoveredTargetID, let dstRect = snapshot.nodeRects[tid] {
                let hl = dstRect.insetBy(dx: -3, dy: -3)
                ctx.setStrokeColor(palette.accent.cgColor)
                ctx.setLineWidth(2.0)
                ctx.addPath(CGPath(roundedRect: hl, cornerWidth: MarginTokens.cardCornerRadius + 2, cornerHeight: MarginTokens.cardCornerRadius + 2, transform: nil))
                ctx.strokePath()

                if abs(srcRect.midX - dstRect.midX) < max(srcRect.width, dstRect.width) * 0.8 {
                    start = CGPoint(x: srcRect.maxX, y: srcRect.midY)
                    end = CGPoint(x: dstRect.maxX, y: dstRect.midY)
                    let bowX = max(srcRect.maxX, dstRect.maxX) + 74.0
                    let dy = end.y - start.y
                    c1 = CGPoint(x: bowX, y: start.y + dy * 0.24)
                    c2 = CGPoint(x: bowX, y: start.y + dy * 0.76)
                } else {
                    start = AdvancedMindMapLayoutEngine.rectPortPoint(rect: srcRect, toward: CGPoint(x: dstRect.midX, y: dstRect.midY))
                    end = AdvancedMindMapLayoutEngine.rectPortPoint(rect: dstRect, toward: CGPoint(x: srcRect.midX, y: srcRect.midY))
                    let midX = (start.x + end.x) * 0.5
                    c1 = CGPoint(x: midX, y: start.y - 36)
                    c2 = CGPoint(x: midX, y: end.y - 36)
                }
            } else {
                start = AdvancedMindMapLayoutEngine.rectPortPoint(rect: srcRect, toward: curW)
                end = curW
                let midX = (start.x + end.x) * 0.5
                c1 = CGPoint(x: midX, y: start.y - 36)
                c2 = CGPoint(x: midX, y: end.y - 36)
            }

            ctx.saveGState()
            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(2.2)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.move(to: start)
            ctx.addCurve(to: end, control1: c1, control2: c2)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            drawArrowhead(in: ctx, tip: end, from: c2, color: palette.accent.cgColor)
            ctx.restoreGState()

        case let .draggingNodes(_, _, _, _, _, .some(snap), _):
            drawDropSnapZoneIndicator(snap, in: ctx, palette: palette)

        default:
            break
        }
    }

    @inline(__always)
    private var inverseClampedZoom: CGFloat {
        1.0 / min(2.0, max(0.45, zoomScale))
    }

    private func drawDropSnapZoneIndicator(_ snap: MindMapDropSnapZone, in ctx: CGContext, palette: MarginThemePalette) {
        let invZ = inverseClampedZoom
        ctx.saveGState()
        switch snap {
        case let .mergeInto(targetID):
            guard let rect = snapshot.nodeRects[targetID] else { break }
            // Match the merge region to the layout axis used by the drop hit test.
            let mergeSlot = snapshot.layoutStyle == .treeDown
                ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.42)
                : CGRect(x: rect.minX, y: rect.minY, width: rect.width * 0.42, height: rect.height)
            let mergeAccent = palette.statusWarning
            let haloPad = 2.0 * invZ
            let fullOutline = CGPath(
                roundedRect: rect.insetBy(dx: -haloPad, dy: -haloPad),
                cornerWidth: MarginTokens.cardCornerRadius + haloPad,
                cornerHeight: MarginTokens.cardCornerRadius + haloPad,
                transform: nil
            )
            let slotInset = min(2.0 * invZ, min(mergeSlot.width, mergeSlot.height) * 0.15)
            let slotPath = CGPath(
                roundedRect: mergeSlot.insetBy(dx: slotInset, dy: slotInset),
                cornerWidth: MarginTokens.Radius.micro,
                cornerHeight: MarginTokens.Radius.micro,
                transform: nil
            )

            ctx.setFillColor(mergeAccent.withOpacity(palette.isDark ? 0.24 : 0.20).cgColor)
            ctx.addPath(slotPath)
            ctx.fillPath()
            ctx.setStrokeColor(mergeAccent.cgColor)
            ctx.setLineWidth(2.0 * invZ)
            ctx.addPath(fullOutline)
            ctx.strokePath()

            drawSnapFloatingBadge(
                text: "合并到卡片",
                anchor: CGPoint(x: rect.minX + 4.0 * invZ, y: rect.minY - 25.0 * invZ),
                fill: mergeAccent,
                foreground: palette.onWarningForeground,
                palette: palette,
                in: ctx
            )

        case let .attachAsChild(parentID):
            guard let rect = snapshot.nodeRects[parentID] else { break }
            let gap = 34.0 * invZ
            let previewW = 104.0 * invZ
            let previewH = 36.0 * invZ
            let isVertical = snapshot.layoutStyle == .treeDown
            let previewChild = isVertical
                ? CGRect(x: rect.midX - previewW * 0.5, y: rect.maxY + gap, width: previewW, height: previewH)
                : CGRect(x: rect.maxX + gap, y: rect.midY - previewH * 0.5, width: previewW, height: previewH)
            ctx.setStrokeColor(palette.accent.cgColor)
            ctx.setLineWidth(1.8 * invZ)
            ctx.setLineCap(.round)
            if isVertical {
                ctx.move(to: CGPoint(x: rect.midX, y: rect.maxY))
                ctx.addCurve(
                    to: CGPoint(x: previewChild.midX, y: previewChild.minY),
                    control1: CGPoint(x: rect.midX, y: rect.maxY + gap * 0.48),
                    control2: CGPoint(x: previewChild.midX, y: rect.maxY + gap * 0.52)
                )
            } else {
                ctx.move(to: CGPoint(x: rect.maxX, y: rect.midY))
                ctx.addCurve(
                    to: CGPoint(x: previewChild.minX, y: previewChild.midY),
                    control1: CGPoint(x: rect.maxX + gap * 0.48, y: rect.midY),
                    control2: CGPoint(x: rect.maxX + gap * 0.52, y: previewChild.midY)
                )
            }
            ctx.strokePath()

            let ghostRadius = MarginTokens.cardCornerRadius * invZ
            let ghostPath = CGPath(roundedRect: previewChild, cornerWidth: ghostRadius, cornerHeight: ghostRadius, transform: nil)
            ctx.setFillColor(palette.accent.withOpacity(0.14).cgColor)
            ctx.addPath(ghostPath)
            ctx.fillPath()
            ctx.setLineDash(phase: 0, lengths: [5.0 * invZ, 3.2 * invZ])
            ctx.addPath(ghostPath)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            drawSnapFloatingBadge(
                text: "成为子卡片",
                anchor: CGPoint(x: previewChild.minX, y: previewChild.minY - 24.0 * invZ),
                fill: palette.accent,
                palette: palette,
                in: ctx
            )

        case let .insertSiblingBefore(targetID, _, _):
            guard let rect = snapshot.nodeRects[targetID] else { break }
            if snapshot.layoutStyle == .treeDown {
                let lineX = rect.minX - 8.0 * invZ
                drawSiblingInsertionBar(
                    from: CGPoint(x: lineX, y: rect.minY), to: CGPoint(x: lineX, y: rect.maxY),
                    label: "左侧同级", palette: palette, in: ctx
                )
            } else {
                let lineY = rect.minY - 8.0 * invZ
                drawSiblingInsertionBar(
                    from: CGPoint(x: rect.minX, y: lineY), to: CGPoint(x: rect.maxX, y: lineY),
                    label: "上方同级", palette: palette, in: ctx
                )
            }

        case let .insertSiblingAfter(targetID, _, _):
            guard let rect = snapshot.nodeRects[targetID] else { break }
            if snapshot.layoutStyle == .treeDown {
                let lineX = rect.maxX + 8.0 * invZ
                drawSiblingInsertionBar(
                    from: CGPoint(x: lineX, y: rect.minY), to: CGPoint(x: lineX, y: rect.maxY),
                    label: "右侧同级", palette: palette, in: ctx
                )
            } else {
                let lineY = rect.maxY + 8.0 * invZ
                drawSiblingInsertionBar(
                    from: CGPoint(x: rect.minX, y: lineY), to: CGPoint(x: rect.maxX, y: lineY),
                    label: "下方同级", palette: palette, in: ctx
                )
            }

        case let .linkTo(targetID):
            guard let rect = snapshot.nodeRects[targetID] else { break }
            let linkColor = palette.accent
            let haloPad = 2.5 * invZ
            let fullOutline = CGPath(
                roundedRect: rect.insetBy(dx: -haloPad, dy: -haloPad),
                cornerWidth: MarginTokens.cardCornerRadius + haloPad,
                cornerHeight: MarginTokens.cardCornerRadius + haloPad,
                transform: nil
            )
            ctx.setFillColor(linkColor.withOpacity(palette.isDark ? 0.16 : 0.12).cgColor)
            ctx.addPath(fullOutline)
            ctx.fillPath()
            ctx.setStrokeColor(linkColor.cgColor)
            ctx.setLineWidth(2.0 * invZ)
            ctx.setLineDash(phase: 0, lengths: [6.0 * invZ, 3.5 * invZ])
            ctx.addPath(fullOutline)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            drawSnapFloatingBadge(
                text: "建立关联",
                anchor: CGPoint(x: rect.minX + 4.0 * invZ, y: rect.minY - 25.0 * invZ),
                fill: linkColor,
                palette: palette,
                in: ctx
            )
        }
        ctx.restoreGState()
    }

    private func drawSiblingInsertionBar(
        from start: CGPoint, to end: CGPoint, label: String,
        palette: MarginThemePalette, in ctx: CGContext
    ) {
        let invZ = inverseClampedZoom
        let dotD = 7.6 * invZ
        let isVertical = abs(end.y - start.y) > abs(end.x - start.x)
        ctx.setStrokeColor(palette.accent.cgColor)
        ctx.setLineWidth(2.1 * invZ)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(
            x: start.x + (isVertical ? 0 : dotD * 0.7),
            y: start.y + (isVertical ? dotD * 0.7 : 0)
        ))
        ctx.addLine(to: end)
        ctx.strokePath()
        ctx.setFillColor(palette.accent.cgColor)
        ctx.fillEllipse(in: CGRect(
            x: start.x - dotD * (isVertical ? 0.5 : 0.15),
            y: start.y - dotD * (isVertical ? 0.15 : 0.5),
            width: dotD, height: dotD
        ))
        drawSnapFloatingBadge(
            text: label,
            anchor: CGPoint(x: start.x + 10.0 * invZ, y: start.y - 24.0 * invZ),
            fill: palette.accent,
            palette: palette,
            in: ctx
        )
    }

    private func drawSnapFloatingBadge(
        text: String,
        anchor: CGPoint,
        fill: MarginRGBA,
        foreground: MarginRGBA? = nil,
        palette: MarginThemePalette,
        in ctx: CGContext
    ) {
        let invZ = inverseClampedZoom
        let charUnits = CGFloat(AdvancedMindMapLayoutEngine.visualCharacterUnits(text))
        let w = (charUnits * 11.2 + 15.0) * invZ
        let h = 19.5 * invZ
        let radius = MarginTokens.Radius.micro * invZ
        let badge = CGRect(x: anchor.x, y: anchor.y, width: w, height: h)

        ctx.setFillColor(fill.cgColor)
        ctx.addPath(CGPath(roundedRect: badge, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()

        let fgNSColor = (foreground ?? palette.onAccentForeground).nsColor

        bitmapCache.drawSingleLineText(
            text,
            in: ctx,
            rect: badge.insetBy(dx: 6.0 * invZ, dy: 2.0 * invZ),
            font: NSFont.systemFont(ofSize: 10.5 * invZ, weight: .semibold),
            color: fgNSColor,
            alignment: .center
        )
    }

}
