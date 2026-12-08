import AppKit
import CoreGraphics
import QuartzCore
import MindMapCore

// Topic styling, media, silhouettes and interactive overlays.
extension MapCanvas {
    private func defaultFloatingTopicFill() -> NSColor {
        if let host = hostSurface {
            let mixRatio: Double = host.isDark ? 0.11 : 0.045
            let p = host.paper
            let ink = host.primaryInk
            return NSColor(
                srgbRed: p.r * (1 - mixRatio) + ink.r * mixRatio,
                green: p.g * (1 - mixRatio) + ink.g * mixRatio,
                blue: p.b * (1 - mixRatio) + ink.b * mixRatio,
                alpha: 1.0
            )
        }
        return (themeDark ? CanvasTokens.Colors.floatingTopicFillDark : CanvasTokens.Colors.floatingTopicFillLight).nsColor
    }

    private func cachedCollapseBadgeLabel(countText: String, color: NSColor, alpha: CGFloat) -> (text: NSAttributedString, size: CGSize) {
        let quantizedAlpha = Int((min(1, max(0, alpha)) * 100).rounded())
        let rgb = color.usingColorSpace(.sRGB)
        let r = Int(((rgb?.redComponent ?? 0) * 255).rounded())
        let g = Int(((rgb?.greenComponent ?? 0) * 255).rounded())
        let b = Int(((rgb?.blueComponent ?? 0) * 255).rounded())
        let key = "\(countText)|\(r),\(g),\(b)|\(quantizedAlpha)"
        if let cached = collapseBadgeTextCache[key] { return cached }
        if collapseBadgeTextCache.count > 256 { collapseBadgeTextCache.removeAll(keepingCapacity: true) }
        let attributed = NSAttributedString(string: countText, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: color.withAlphaComponent(CGFloat(quantizedAlpha) / 100.0)
        ])
        let entry = (attributed, attributed.size())
        collapseBadgeTextCache[key] = entry
        return entry
    }

    func drawNode(_ n: CanvasNode, selected: Bool, opacity: CGFloat = 1, ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let r = n.frame, t = n.topic, s = t.style
        let matches = searchMatches.contains(t.id)
        let searchOpacity: CGFloat = selected ? 1 :
            (filteredOpacity[t.id] ?? (!searchQuery.isEmpty && !matches ? CanvasTokens.Filter.dimmedTopicOpacity : 1))
        let draggedOpacity: CGFloat = didDrag && dragForbidden.contains(t.id) ? 1 - 0.45 * dragLiftFraction : 1
        ctx.setAlpha(opacity * (enteringOpacity[t.id] ?? 1) * searchOpacity * draggedOpacity)
        let branch = branchColor(n.branch)
        let root = t.id == rootID
        let isFloatingRoot = n.depth == 0 && !root && t.id != store?.focusID
        let inTreeTable = presentationLayout?.isInsideTreeTable(t.id) == true
        let defaultFloatingFill = defaultFloatingTopicFill()
        let baseFill = NSColor.canvasHex(s.fill) ?? (root ? rootFill :
                    isFloatingRoot ? defaultFloatingFill :
                    n.depth == 1 ? branch.withAlphaComponent(solidMainTopics ? 1 : (themeDark ? 0.22 : 0.16)) : paper)
        let fillAlpha = CGFloat(max(0, min(1, s.fillOpacity ?? 1)))
        let fill = fillAlpha >= 0.999 ? baseFill : baseFill.withAlphaComponent(baseFill.alphaComponent * fillAlpha)
        let defaultFloatingBorder = (themeDark ? CanvasTokens.Colors.floatingTopicBorderDark : CanvasTokens.Colors.floatingTopicBorderLight).nsColor
        let border = NSColor.canvasHex(s.border) ?? (root ? baseFill : (isFloatingRoot ? defaultFloatingBorder : branch))
        let branchLineColor = NSColor.canvasHex(s.branchColor) ?? NSColor.canvasHex(s.border) ?? branch
        let path = presentedOutline(n)
        let rawShape = effectiveShape(for: t, depth: n.depth)
        let shape = (inTreeTable && rawShape.contains("underline")) ? "none" : rawShape
        let plain = shape.contains("underline") || shape.contains("none") || shape == "bracket"
        let hasShadow = !plain && (s.shadow ?? (isFloatingRoot || (currentPalette.defaultShadow && (root || n.depth == 1))))

        if !plain {
            ctx.saveGState()
            if hasShadow {
                let shadowAlpha: CGFloat = root ? (themeDark ? 0.34 : 0.12) : (themeDark ? 0.24 : 0.07)
                let shadowBlur: CGFloat = root ? 10 : 5
                let shadowOffsetY: CGFloat = root ? 3 : 1.5
                ctx.setShadow(offset: CGSize(width: 0, height: shadowOffsetY),
                              blur: shadowBlur,
                              color: NSColor.black.withAlphaComponent(shadowAlpha).cgColor)
            }
            ctx.addPath(path)
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
        if shape.contains("underline") {
            ctx.move(to: CGPoint(x: r.minX, y: r.maxY))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            ctx.setStrokeColor(branchLineColor.withAlphaComponent(0.92).cgColor)
            let uw = s.borderWidth.map { CGFloat(max(0, min(12, $0))) } ?? max(0.85 / camera.scale, min(4, CGFloat(s.lineWidth)))
            ctx.setLineWidth(uw)
            ctx.strokePath()
        } else if !shape.contains("none") {
            ctx.addPath(path)
            ctx.setStrokeColor(border.withAlphaComponent(s.border != nil ? border.alphaComponent : (root ? 0.25 : n.depth == 1 ? 0.88 : 0.58)).cgColor)
            let strokeWidth = s.borderWidth.map { CGFloat(max(0, min(12, $0))) } ?? max(0.75 / camera.scale, min(4, CGFloat(s.lineWidth) * 0.65))
            ctx.setLineWidth(strokeWidth)
            switch s.borderDash?.lowercased() {
            case "dashed", "dash": ctx.setLineDash(phase: 0, lengths: [max(3, strokeWidth * 3), max(2, strokeWidth * 2)])
            case "dotted", "dot": ctx.setLineDash(phase: 0, lengths: [max(0.1, strokeWidth * 0.1), max(2, strokeWidth * 2.5)])
            default: break
            }
            if strokeWidth > 0 { ctx.strokePath() } else { ctx.beginPath() }
            ctx.setLineDash(phase: 0, lengths: [])
        }

        let targetGlow = dragTargetGlow[t.id] ?? 0
        let hoverAlpha = hoverProgress[t.id] ?? (hoverID == t.id ? 1 : 0)
        // Silhouette-accurate Selection Blue ring + soft outer glow
        if editingNode != t.id, matches || selected || hoverAlpha > 0.001 || targetGlow > 0.001 || pendingRelationHoverTarget == t.id {
            let isRelTarget = pendingRelationHoverTarget == t.id
            let pulse = targetGlow * (1 - targetGlow) * CanvasTokens.Selection.pulseOutset
            let pad = (CanvasTokens.Selection.ringOutset + pulse) / camera.scale
            let ringPath = selectionOutlinePath(for: n, outset: pad)
            let ringColor = matches ? NSColor.systemOrange : chromeAccent
            if targetGlow > 0.001 || isRelTarget {
                ctx.addPath(ringPath)
                ctx.setFillColor(ringColor.withAlphaComponent(isRelTarget ? CanvasTokens.Selection.relationHoverFillAlpha : CanvasTokens.Selection.targetGlowFillAlpha * targetGlow).cgColor)
                ctx.fillPath()
            }
            if selected || isRelTarget {
                // Soft outer glow halo
                ctx.addPath(ringPath)
                ctx.setStrokeColor(ringColor.withAlphaComponent(CanvasTokens.Selection.haloAlpha).cgColor)
                ctx.setLineWidth(CanvasTokens.Selection.haloLineWidth / camera.scale)
                ctx.strokePath()
            }
            ctx.addPath(ringPath)
            let strength: CGFloat = (selected || matches || isRelTarget) ? 1 : max(CanvasTokens.Selection.hoverRingAlpha * hoverAlpha, targetGlow)
            ctx.setStrokeColor(ringColor.withAlphaComponent(strength).cgColor)
            ctx.setLineWidth(((selected || isRelTarget) ? CanvasTokens.Selection.activeLineWidth : CanvasTokens.Selection.hoverLineWidth + CanvasTokens.Selection.targetGlowLineBoost * targetGlow) / camera.scale)
            ctx.strokePath()
        }

        let showsDetails = camera.scale > CanvasTokens.Interaction.detailsScaleThreshold || root || selected || matches
        if editingNode != t.id, imageResize?.topic != t.id,
           let imageRect = t.imageDisplayRect(in: r.insetBy(dx: 8, dy: 8)),
           imageRect.intersects(ctx.boundingBoxOfClipPath),
           showsDetails || (camera.scale >= CanvasTokens.Interaction.simplifiedNodesScaleThreshold && min(imageRect.width, imageRect.height) * camera.scale >= 16),
           let image = nodeImage(n) {
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
        }
        guard showsDetails else { return }

        var cachedResolvedTextColor: NSColor?
        func lazyResolvedTextColor() -> NSColor {
            if let existing = cachedResolvedTextColor { return existing }
            let computed = resolvedTopicTextColor(for: n, fill: fill, plain: plain)
            cachedResolvedTextColor = computed
            return computed
        }
        let hasTaskMetaPills = !(t.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(t.task?.assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        if editingNode != t.id {
            var textRect = topicTextArea(for: n)
            let contentMidY = topicRowMidY(for: n, textRect: textRect, shape: shape)

            // Draw optional Sticker on the left of title content
            if let sticker = t.sticker, !sticker.isEmpty, textRect.width > 28 {
                let stickerSide: CGFloat = min(24, max(16, textRect.height - 2))
                let stickerRect = CGRect(x: textRect.minX, y: contentMidY - stickerSide / 2,
                                         width: stickerSide, height: stickerSide)
                CanvasMarkerArtwork.drawSticker(sticker, in: stickerRect, context: ctx)
                textRect.origin.x += stickerSide + 5
                textRect.size.width = max(1, textRect.width - stickerSide - 5)
            }

            // Draw interactive Task Checkbox (15×15pt) to the left of title when topic has a task
            if let checkboxRect = taskCheckboxRect(for: n), t.task != nil {
                drawTaskCheckbox(in: checkboxRect, progress: taskProgress[t.id] ?? t.task?.progress ?? 0,
                                 accent: root ? rootInk : branch, ctx: ctx)
                let shift = max(0, checkboxRect.maxX + 5 - textRect.minX)
                textRect.origin.x += shift
                textRect.size.width = max(1, textRect.width - shift)
            }

            if textRect.width > 0 {
                let attributed: NSAttributedString
                let clozeRanges: [NSRange]
                let clozeInkIsLight: Bool
                let projectedTitle = ClozeMarkupProjection.project(t.title)
                if let cached = textCache[t.id], !projectedTitle.hasClozes {
                    attributed = cached
                    clozeRanges = []
                    clozeInkIsLight = false
                } else {
                    let fsize = topicFontSize(s, root: root)
                    let font = topicFont(s, size: fsize, root: root, depth: n.depth)
                    let style = NSMutableParagraphStyle()
                    style.alignment = topicAlignment(s); style.lineBreakMode = .byWordWrapping
                    var rawTitle = projectedTitle.plainText.isEmpty ? " " : projectedTitle.plainText
                    switch s.textCase?.lowercased() {
                    case "uppercase", "upper": rawTitle = rawTitle.uppercased()
                    case "lowercase", "lower": rawTitle = rawTitle.lowercased()
                    case "capitalize", "title": rawTitle = rawTitle.capitalized
                    default: break
                    }
                    let prefixShift: Int
                    if let number = topicNumbers[t.id] {
                        let prefix = number + "  "
                        prefixShift = (prefix as NSString).length
                        rawTitle = prefix + rawTitle
                    } else {
                        prefixShift = 0
                    }
                    let taskDone = (t.task != nil) && ((taskProgress[t.id] ?? t.task?.progress ?? 0) >= 100)
                    let strike = (s.strikethrough == true) || (s.strikethrough == nil && taskDone)
                    let resolvedTextColor = lazyResolvedTextColor()
                    let effectiveTextColor = taskDone && s.textColor == nil
                        ? resolvedTextColor.withAlphaComponent(0.62) : resolvedTextColor
                    let totalUTF16 = (rawTitle as NSString).length
                    if projectedTitle.hasClozes {
                        clozeRanges = projectedTitle.spans.compactMap { span in
                            let shifted = NSRange(location: span.range.location + prefixShift, length: span.range.length)
                            guard shifted.location >= 0, NSMaxRange(shifted) <= totalUTF16, shifted.length > 0 else { return nil }
                            return shifted
                        }
                        if let rgb = effectiveTextColor.usingColorSpace(.sRGB) {
                            let lum = ThemePalette.relativeLuminance(
                                r: Double(rgb.redComponent),
                                g: Double(rgb.greenComponent),
                                b: Double(rgb.blueComponent)
                            )
                            clozeInkIsLight = lum > 0.45
                        } else {
                            clozeInkIsLight = false
                        }
                    } else {
                        clozeRanges = []
                        clozeInkIsLight = false
                    }
                    attributed = NSAttributedString(string: rawTitle, attributes: [
                        .font: font,
                        .foregroundColor: effectiveTextColor,
                        .paragraphStyle: style,
                        .underlineStyle: s.underline == true ? NSUnderlineStyle.single.rawValue : 0,
                        .strikethroughStyle: strike ? NSUnderlineStyle.single.rawValue : 0
                    ])
                    textCache[t.id] = attributed
                }
                let markers = Array(t.markers.prefix(8))
                var stackedMarkers = false
                if !markers.isEmpty {
                    let advance: CGFloat = 15, side: CGFloat = 13
                    let neededMarkerWidth = CGFloat(markers.count) * advance
                    if textRect.width - neededMarkerWidth < TopicMedia.minimumSideImageTitleWidth {
                        // Place markers in clean compact row(s) above the title so title keeps full readable width
                        stackedMarkers = true
                        let perRow = max(1, Int(floor((textRect.width + 2) / advance)))
                        let rowCount = (markers.count + perRow - 1) / perRow
                        let markerBlockHeight = CGFloat(rowCount) * 16 + 2
                        let markerStartY = textRect.minY
                        for (i, marker) in markers.enumerated() {
                            let row = i / perRow
                            let col = i % perRow
                            let rowItems = min(perRow, markers.count - row * perRow)
                            let rowW = CGFloat(rowItems) * advance - 2
                            let rowStartX: CGFloat
                            switch topicAlignment(s) {
                            case .left: rowStartX = textRect.minX
                            case .right: rowStartX = textRect.maxX - rowW
                            default: rowStartX = textRect.midX - rowW / 2
                            }
                            let x = rowStartX + CGFloat(col) * advance
                            let y = markerStartY + CGFloat(row) * 16
                            drawMarker(marker, in: CGRect(x: x, y: y, width: side, height: side), ctx: ctx)
                        }
                        textRect.origin.y += markerBlockHeight
                        textRect.size.height = max(1, textRect.height - markerBlockHeight)
                    } else {
                        let reserve = min(textRect.width - 1, neededMarkerWidth)
                        let usable = max(1, textRect.width - reserve)
                        let titleWidth = min(usable, ceil(attributed.size().width))
                        let start: CGFloat
                        switch topicAlignment(s) {
                        case .left: start = textRect.minX
                        case .right: start = textRect.maxX - titleWidth - reserve
                        default: start = textRect.midX - (titleWidth + reserve) / 2
                        }
                        for (i, marker) in markers.enumerated() {
                            let x = start + CGFloat(i) * advance
                            guard x + side <= start + reserve else { break }
                            drawMarker(marker, in: CGRect(x: x, y: contentMidY - 6.5, width: side, height: side), ctx: ctx)
                        }
                        textRect.origin.x = start + reserve
                        textRect.size.width = titleWidth
                    }
                }
                let measuredHeight: CGFloat
                if let cached = textMeasureCache[t.id] { measuredHeight = cached }
                else {
                    let measured = attributed.boundingRect(with: CGSize(width: textRect.width, height: .greatestFiniteMagnitude),
                                                           options: [.usesLineFragmentOrigin, .usesFontLeading])
                    measuredHeight = ceil(measured.height)
                    textMeasureCache[t.id] = measuredHeight
                }
                let titleMidY = stackedMarkers ? textRect.midY : contentMidY
                let clozeSurfaceFill = plain ? paper : fill
                let isOverflowExpanded = store?.expandedOverflowTopicIDs.contains(t.id) == true
                let affordanceReserve = CanvasTokens.Overflow.pillHeight + CanvasTokens.Overflow.topGap
                let hasRoomForPill = textRect.height > affordanceReserve + 12
                let hasCollapsedOverflow = !isOverflowExpanded
                    && measuredHeight > textRect.height + 2
                    && hasRoomForPill
                let expandedLineInfo: (totalLines: Int, visibleHeight: CGFloat, hiddenLines: Int)? = {
                    guard isOverflowExpanded, hasRoomForPill else { return nil }
                    let info = measureOverflowLines(
                        attributed: attributed,
                        width: textRect.width,
                        maxVisibleHeight: .greatestFiniteMagnitude
                    )
                    return info.totalLines > MindLayout.TopicWrapTokens.maxDisplayLines ? info : nil
                }()
                if hasCollapsedOverflow {
                    let availableTextH = max(12, textRect.height - affordanceReserve)
                    let overflowInfo = measureOverflowLines(
                        attributed: attributed,
                        width: textRect.width,
                        maxVisibleHeight: availableTextH
                    )
                    let drawTextH = overflowInfo.visibleHeight > 0 ? min(availableTextH, overflowInfo.visibleHeight) : availableTextH
                    let totalBlockH = drawTextH + affordanceReserve
                    let blockTopY = titleMidY - min(textRect.height, totalBlockH) / 2
                    let visibleTextRect = CGRect(x: textRect.minX, y: blockTopY, width: textRect.width, height: drawTextH)
                    ctx.saveGState(); ctx.clip(to: r.insetBy(dx: 3, dy: 2))
                    if !clozeRanges.isEmpty {
                        drawClozeSpanHighlights(
                            attributed: attributed,
                            ranges: clozeRanges,
                            in: visibleTextRect,
                            surfaceFill: clozeSurfaceFill,
                            lightInk: clozeInkIsLight,
                            ctx: ctx
                        )
                    }
                    attributed.draw(with: visibleTextRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
                    let inkColor = lazyResolvedTextColor()
                    let pillRect = drawOverflowAffordancePill(
                        hiddenLines: overflowInfo.hiddenLines,
                        expanded: false,
                        isHovered: hoverOverflowTopicID == t.id,
                        in: CGRect(
                            x: textRect.minX,
                            y: visibleTextRect.maxY + CanvasTokens.Overflow.topGap,
                            width: textRect.width,
                            height: CanvasTokens.Overflow.pillHeight
                        ),
                        inkColor: inkColor,
                        ctx: ctx
                    )
                    overflowPillRects[t.id] = pillRect
                    ctx.restoreGState()
                } else if expandedLineInfo != nil {
                    let availableTextH = max(12, textRect.height - affordanceReserve)
                    let drawTextH = min(availableTextH, measuredHeight + 1)
                    let totalBlockH = drawTextH + affordanceReserve
                    let blockTopY = titleMidY - min(textRect.height, totalBlockH) / 2
                    let visibleTextRect = CGRect(x: textRect.minX, y: blockTopY, width: textRect.width, height: drawTextH)
                    ctx.saveGState(); ctx.clip(to: r.insetBy(dx: 3, dy: 2))
                    if !clozeRanges.isEmpty {
                        drawClozeSpanHighlights(
                            attributed: attributed,
                            ranges: clozeRanges,
                            in: visibleTextRect,
                            surfaceFill: clozeSurfaceFill,
                            lightInk: clozeInkIsLight,
                            ctx: ctx
                        )
                    }
                    attributed.draw(with: visibleTextRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                    let inkColor = lazyResolvedTextColor()
                    let pillRect = drawOverflowAffordancePill(
                        hiddenLines: 0,
                        expanded: true,
                        isHovered: hoverOverflowTopicID == t.id,
                        in: CGRect(
                            x: textRect.minX,
                            y: visibleTextRect.maxY + CanvasTokens.Overflow.topGap,
                            width: textRect.width,
                            height: CanvasTokens.Overflow.pillHeight
                        ),
                        inkColor: inkColor,
                        ctx: ctx
                    )
                    overflowPillRects[t.id] = pillRect
                    ctx.restoreGState()
                } else {
                    overflowPillRects.removeValue(forKey: t.id)
                    textRect.origin.y = titleMidY - min(textRect.height, measuredHeight) / 2
                    textRect.size.height = min(textRect.height, measuredHeight + 1)
                    ctx.saveGState(); ctx.clip(to: r.insetBy(dx: 3, dy: 2))
                    if !clozeRanges.isEmpty {
                        drawClozeSpanHighlights(
                            attributed: attributed,
                            ranges: clozeRanges,
                            in: textRect,
                            surfaceFill: clozeSurfaceFill,
                            lightInk: clozeInkIsLight,
                            ctx: ctx
                        )
                    }
                    attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
                    ctx.restoreGState()
                }
            }
        }
        if editingNode != t.id, let equation = equations[t.id] {
            let origin = equationOrigin(equation, node: n)
            ctx.saveGState()
            ctx.clip(to: r.insetBy(dx: 3, dy: 2))
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.setFillColor(lazyResolvedTextColor().cgColor)
            ctx.addPath(equation.path)
            ctx.fillPath()
            ctx.restoreGState()
        }
        for badge in labelBadges[t.id] ?? [] {
            let bp = CGPath(roundedRect: badge.rect, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ctx.addPath(bp)
            ctx.setFillColor((themeDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.06)).cgColor)
            ctx.fillPath()
            ctx.addPath(bp)
            ctx.setStrokeColor(border.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(max(0.75 / camera.scale, 0.7))
            ctx.strokePath()
            badge.text.draw(with: badge.rect.insetBy(dx: 5, dy: 2),
                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        // Task rollup badge (e.g. 2/4) & below-title Due Date / Assignee pills
        if editingNode != t.id {
            drawTaskMetadataPills(for: n, branch: branch, hasTaskMetaPills: hasTaskMetaPills, ctx: ctx)
        }
        if selected, editingNode != t.id, imageResize?.topic != t.id,
           let rect = imageRect(for: n), nodeImage(n) != nil {
            drawImageHandles(rect, ctx: ctx)
        }
        // Single-selected topic width resize handles (left/right vertical blue pills)
        if selected, store?.selection.count == 1, editingNode != t.id, camera.scale > CanvasTokens.Interaction.widthResizeScaleThreshold {
            drawWidthResizeHandles(for: n, ctx: ctx)
        }
        let collapseFraction = collapseBadgeFractions[t.id] ?? (t.collapsed ? 1 : 0)
        let collapseVisibility: CGFloat = (t.collapsed || selected || collapseFraction > 0.001) ? 1 : hoverAlpha
        if !t.children.isEmpty && collapseVisibility > 0.001 {
            let c = collapseRect(n)
            let collapseHover = collapseHoverProgress[t.id] ?? (hoverCollapseID == t.id ? 1 : 0)
            ctx.saveGState()
            if collapseVisibility < 0.999 {
                ctx.setAlpha(collapseVisibility)
            }
            if collapseBadgeFractions[t.id] != nil || collapseHover > 0.001 {
                ctx.translateBy(x: c.midX, y: c.midY)
                if collapseBadgeFractions[t.id] != nil {
                    ctx.rotate(by: collapseBadgePulse * (t.collapsed ? 0.055 : -0.055))
                }
                let pulseScale = collapseBadgeFractions[t.id] != nil ? (1 + 0.08 * collapseBadgePulse) : 1
                let hoverScale = 1 + CanvasTokens.Hover.collapseScaleBoost * collapseHover
                let scale = pulseScale * hoverScale
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -c.midX, y: -c.midY)
            }
            let badge = CGPath(roundedRect: c, cornerWidth: c.height / 2,
                               cornerHeight: c.height / 2, transform: nil)
            // Crisp halo separating badge from branch line
            ctx.addPath(badge)
            ctx.setStrokeColor(paper.cgColor)
            ctx.setLineWidth(max(1.5 / camera.scale, 2.2))
            ctx.strokePath()
            let foldRingColor: NSColor = collapseFraction > 0.5
                ? branch
                : ((selected || collapseHover > 0.25) ? chromeAccent : (themeDark ? NSColor.white.withAlphaComponent(0.36) : NSColor.black.withAlphaComponent(0.28)))
            let foldMinusColor: NSColor = (selected || collapseHover > 0.25) ? chromeAccent : ink.withAlphaComponent(0.75)
            ctx.addPath(badge)
            ctx.setFillColor((collapseFraction > 0.5 ? branch : paper).cgColor)
            ctx.fillPath()
            if collapseHover > 0.001 && collapseFraction <= 0.5 {
                ctx.addPath(badge)
                ctx.setFillColor(chromeAccent.withAlphaComponent(0.12 * collapseHover).cgColor)
                ctx.fillPath()
            }
            ctx.addPath(badge)
            ctx.setStrokeColor(foldRingColor.cgColor)
            ctx.setLineWidth(max(0.75 / camera.scale, 1.1))
            ctx.strokePath()
            if collapseFraction < 1 {
                ctx.setStrokeColor(foldMinusColor.withAlphaComponent(1 - collapseFraction).cgColor)
                ctx.move(to: CGPoint(x: c.midX - 3, y: c.midY))
                ctx.addLine(to: CGPoint(x: c.midX + 3, y: c.midY))
                ctx.strokePath()
            }
            if collapseFraction > 0 {
                let count = descendantCounts[t.id] ?? t.children.count
                let countText = count > 99 ? "99+" : String(count)
                let labelColor = collapseFraction > 0.5 ? contrastingColor(for: branch) : branch
                let (label, size) = cachedCollapseBadgeLabel(countText: countText, color: labelColor, alpha: collapseFraction)
                label.draw(at: CGPoint(x: c.midX - size.width / 2, y: c.midY - size.height / 2))
            }
            ctx.restoreGState()
        }
        // Hover '+' quick-add subtopic handle
        if hoverAlpha > 0.001, editingNode != t.id, camera.scale > CanvasTokens.Interaction.quickAddScaleThreshold, let addRect = quickAddRect(for: n) {
            let quickHover = quickAddHoverProgress[t.id] ?? (hoverQuickAddID == t.id ? 1 : 0)
            ctx.saveGState()
            if hoverAlpha < 0.999 { ctx.setAlpha(hoverAlpha) }
            if quickHover > 0.001 {
                let scale = 1 + CanvasTokens.Hover.quickAddScaleBoost * quickHover
                ctx.translateBy(x: addRect.midX, y: addRect.midY)
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -addRect.midX, y: -addRect.midY)
            }
            let circle = CGPath(ellipseIn: addRect, transform: nil)
            ctx.addPath(circle)
            ctx.setFillColor(paper.cgColor)
            ctx.fillPath()
            if quickHover > 0.001 {
                ctx.addPath(circle)
                ctx.setFillColor(chromeAccent.withAlphaComponent(0.16 * quickHover).cgColor)
                ctx.fillPath()
            }
            ctx.addPath(circle)
            ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.85 + 0.15 * quickHover).cgColor)
            ctx.setLineWidth(max(0.85 / camera.scale, 1.1))
            ctx.strokePath()
            let arm = addRect.width * CanvasTokens.Hover.quickAddArmRatio
            ctx.setStrokeColor(chromeAccent.cgColor)
            ctx.setLineWidth(max(1.0 / camera.scale, 1.3))
            ctx.move(to: CGPoint(x: addRect.midX - arm, y: addRect.midY))
            ctx.addLine(to: CGPoint(x: addRect.midX + arm, y: addRect.midY))
            ctx.move(to: CGPoint(x: addRect.midX, y: addRect.midY - arm))
            ctx.addLine(to: CGPoint(x: addRect.midX, y: addRect.midY + arm))
            ctx.strokePath()
            ctx.restoreGState()
        }
        // Callout speech bubble (with custom calloutStyle, calloutOffset, and selection ring!)
        if let callout = callouts[t.id] {
            drawCallout(callout, for: n, ctx: ctx)
        }
        let inlineBadges = detailsBadges(for: n)
        if !inlineBadges.isEmpty {
            let badgeInk = lazyResolvedTextColor()
            for badge in inlineBadges {
                let isHovered = hoverDetailsBadge?.topicID == t.id && hoverDetailsBadge?.kind == badge.kind
                drawDetailsBadge(badge, baseInk: badgeInk, isHovered: isHovered, ctx: ctx)
            }
        }
    }

    func resolvedTopicTextColor(for n: CanvasNode, fill: NSColor, plain: Bool) -> NSColor {
        let t = n.topic, s = t.style, root = t.id == rootID
        if let explicit = NSColor.canvasHex(s.textColor) { return explicit }
        if plain {
            return automaticTextColor(ink, on: paper, adjust: true)
        }
        if let fillHex = s.fill, !fillHex.isEmpty {
            return contrastingColor(for: fill)
        }
        if root {
            return automaticTextColor(rootInk, on: fill, adjust: true)
        }
        if solidMainTopics && n.depth == 1 {
            return contrastingColor(for: fill)
        }
        return automaticTextColor(ink, on: fill, adjust: true)
    }

    private func measureOverflowLines(
        attributed: NSAttributedString,
        width: CGFloat,
        maxVisibleHeight: CGFloat
    ) -> (totalLines: Int, visibleHeight: CGFloat, hiddenLines: Int) {
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        var totalLines = 0
        var visibleLines = 0
        var snappedHeight: CGFloat = 0
        let totalGlyphs = layoutManager.numberOfGlyphs
        if totalGlyphs > 0 {
            layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: totalGlyphs)) { rect, _, _, _, _ in
                totalLines += 1
                if rect.maxY <= maxVisibleHeight + 1.0 {
                    visibleLines += 1
                    snappedHeight = ceil(rect.maxY)
                }
            }
        }
        let hidden = max(1, totalLines - max(1, visibleLines))
        return (totalLines: totalLines, visibleHeight: snappedHeight, hiddenLines: hidden)
    }

    @discardableResult
    private func drawOverflowAffordancePill(
        hiddenLines: Int,
        expanded: Bool,
        isHovered: Bool,
        in containerRect: CGRect,
        inkColor: NSColor,
        ctx: CGContext
    ) -> CGRect {
        let isLightInk: Bool = {
            guard let rgb = inkColor.usingColorSpace(.sRGB) else { return false }
            return ThemePalette.relativeLuminance(
                r: Double(rgb.redComponent),
                g: Double(rgb.greenComponent),
                b: Double(rgb.blueComponent)
            ) > 0.45
        }()
        let zh = hostSurface?.localizedChinese == true
        let label: String
        if expanded {
            label = zh ? "收起" : "Show less"
        } else {
            label = zh ? "展开更多 · +\(hiddenLines) 行" : "More · +\(hiddenLines) lines"
        }
        let font = NSFont.systemFont(ofSize: CanvasTokens.Overflow.fontSize, weight: .medium)
        let textAlpha = isHovered ? CanvasTokens.Overflow.hoverTextAlpha : CanvasTokens.Overflow.textAlpha
        let text = NSAttributedString(string: label, attributes: [
            .font: font,
            .foregroundColor: inkColor.withAlphaComponent(textAlpha)
        ])
        let size = text.size()
        let pillW = min(containerRect.width, ceil(size.width) + CanvasTokens.Overflow.horizontalPadding * 2)
        let pillH = min(containerRect.height, CanvasTokens.Overflow.pillHeight)
        let pillRect = CGRect(
            x: containerRect.midX - pillW / 2,
            y: containerRect.midY - pillH / 2,
            width: pillW,
            height: pillH
        )
        let fill: NSColor = {
            if isHovered {
                return (isLightInk
                    ? CanvasTokens.Colors.overflowPillHoverFillOnDark
                    : CanvasTokens.Colors.overflowPillHoverFillOnLight).nsColor
            }
            return (isLightInk
                ? CanvasTokens.Colors.overflowPillFillOnDark
                : CanvasTokens.Colors.overflowPillFillOnLight).nsColor
        }()
        let path = CGPath(
            roundedRect: pillRect,
            cornerWidth: CanvasTokens.Overflow.cornerRadius,
            cornerHeight: CanvasTokens.Overflow.cornerRadius,
            transform: nil
        )
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        if isHovered {
            ctx.addPath(path)
            ctx.setStrokeColor(chromeAccent.withAlphaComponent(CanvasTokens.Overflow.hoverStrokeAlpha).cgColor)
            ctx.setLineWidth(CanvasTokens.Overflow.strokeWidth)
            ctx.strokePath()
        }
        let textOrigin = CGPoint(
            x: pillRect.midX - size.width / 2,
            y: pillRect.midY - size.height / 2
        )
        text.draw(at: textOrigin)
        ctx.restoreGState()
        return pillRect
    }

    private func resolvedClozeHighlightColors(
        surfaceFill: NSColor,
        lightInk: Bool
    ) -> (pillFill: NSColor, underline: NSColor) {
        let accent = chromeAccent.usingColorSpace(.sRGB) ?? chromeAccent
        let compositedSurface: NSColor = {
            guard let f = surfaceFill.usingColorSpace(.sRGB), let p = paper.usingColorSpace(.sRGB) else {
                return surfaceFill
            }
            let a = f.alphaComponent
            if a >= 0.999 { return f }
            return NSColor(
                srgbRed: f.redComponent * a + p.redComponent * (1 - a),
                green: f.greenComponent * a + p.greenComponent * (1 - a),
                blue: f.blueComponent * a + p.blueComponent * (1 - a),
                alpha: 1
            )
        }()
        let fillLuminance: Double
        let fillChroma: Double
        if let rgb = compositedSurface.usingColorSpace(.sRGB) {
            fillLuminance = ThemePalette.relativeLuminance(
                r: Double(rgb.redComponent),
                g: Double(rgb.greenComponent),
                b: Double(rgb.blueComponent)
            )
            let maxC = max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
            let minC = min(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
            fillChroma = Double(maxC - minC)
        } else {
            fillLuminance = lightInk ? 0.1 : 0.9
            fillChroma = 0
        }

        if lightInk || fillLuminance < CanvasTokens.Cloze.darkFillLuminanceThreshold {
            // Dark fills (e.g. navy root #293245): lift theme accent toward white so
            // the pill glows with crisp accent chroma instead of a muddy grey slab.
            let liftedFill = accent.blended(withFraction: CanvasTokens.Cloze.darkAccentLiftFraction, of: .white) ?? accent
            let liftedUnderline = accent.blended(withFraction: CanvasTokens.Cloze.darkUnderlineLiftFraction, of: .white) ?? accent
            return (
                pillFill: liftedFill.withAlphaComponent(CanvasTokens.Cloze.darkFillAlpha),
                underline: liftedUnderline.withAlphaComponent(CanvasTokens.Cloze.darkUnderlineAlpha)
            )
        }

        if fillChroma >= CanvasTokens.Cloze.saturatedFillChromaThreshold {
            // Saturated fills (e.g. mustard #D4A017, bright green, vivid pastel):
            // low-alpha blue directly over yellow cancels into muddy olive-grey.
            // Use a clean white-lifted accent tint + deepened accent underline so
            // dark ink remains high-contrast and the span reads as a hidden answer.
            let liftedFill = accent.blended(withFraction: CanvasTokens.Cloze.saturatedAccentLiftFraction, of: .white) ?? accent
            let crispUnderline = accent.blended(withFraction: CanvasTokens.Cloze.saturatedUnderlineDarkenFraction, of: .black) ?? accent
            return (
                pillFill: liftedFill.withAlphaComponent(CanvasTokens.Cloze.saturatedFillAlpha),
                underline: crispUnderline.withAlphaComponent(CanvasTokens.Cloze.saturatedUnderlineAlpha)
            )
        }

        // Light neutral or soft pastel surfaces: crisp translucent theme-accent tint.
        return (
            pillFill: accent.withAlphaComponent(CanvasTokens.Cloze.lightFillAlpha),
            underline: accent.withAlphaComponent(CanvasTokens.Cloze.lightUnderlineAlpha)
        )
    }

    private func drawClozeSpanHighlights(
        attributed: NSAttributedString,
        ranges: [NSRange],
        in textRect: CGRect,
        surfaceFill: NSColor,
        lightInk: Bool,
        ctx: CGContext
    ) {
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: textRect.width, height: textRect.height + 2))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let (pillFill, underlineColor) = resolvedClozeHighlightColors(surfaceFill: surfaceFill, lightInk: lightInk)
        let underlineHeight = CanvasTokens.Cloze.underlineHeight

        ctx.saveGState()
        for range in ranges {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, lineGlyphRange, _ in
                let slice = NSIntersectionRange(glyphRange, lineGlyphRange)
                guard slice.length > 0 else { return }
                let rect = layoutManager.boundingRect(forGlyphRange: slice, in: container)
                guard rect.width > 0.5, rect.height > 0.5 else { return }
                let pillPad = CanvasTokens.Cloze.pillHorizontalPad
                let pillRect = CGRect(
                    x: textRect.minX + rect.minX - pillPad,
                    y: textRect.minY + rect.minY + 0.5,
                    width: rect.width + pillPad * 2,
                    height: max(4, rect.height - 1)
                )
                let pillPath = CGPath(
                    roundedRect: pillRect,
                    cornerWidth: CanvasTokens.Cloze.pillCornerRadius,
                    cornerHeight: CanvasTokens.Cloze.pillCornerRadius,
                    transform: nil
                )
                ctx.addPath(pillPath)
                ctx.setFillColor(pillFill.cgColor)
                ctx.fillPath()

                let barInset = CanvasTokens.Cloze.underlineHorizontalInset
                let barRect = CGRect(
                    x: pillRect.minX + barInset,
                    y: pillRect.maxY - underlineHeight,
                    width: max(0, pillRect.width - barInset * 2),
                    height: underlineHeight
                )
                if barRect.width > 0.5 {
                    let barPath = CGPath(
                        roundedRect: barRect,
                        cornerWidth: CanvasTokens.Cloze.underlineCornerRadius,
                        cornerHeight: CanvasTokens.Cloze.underlineCornerRadius,
                        transform: nil
                    )
                    ctx.addPath(barPath)
                    ctx.setFillColor(underlineColor.cgColor)
                    ctx.fillPath()
                }
            }
        }
        ctx.restoreGState()
    }

    func contrastingColor(for color: NSColor) -> NSColor {
        guard let rgb = color.usingColorSpace(.sRGB),
              let bg = paper.usingColorSpace(.sRGB) else { return .white }
        let a = rgb.alphaComponent
        let r = rgb.redComponent * a + bg.redComponent * (1 - a)
        let g = rgb.greenComponent * a + bg.greenComponent * (1 - a)
        let b = rgb.blueComponent * a + bg.blueComponent * (1 - a)
        let hex = String(format: "#%02X%02X%02X",
                         max(0, min(255, Int((r * 255).rounded()))),
                         max(0, min(255, Int((g * 255).rounded()))),
                         max(0, min(255, Int((b * 255).rounded()))))
        return NSColor.canvasHex(ThemePalette.contrastingTextHex(for: hex)) ?? .white
    }

    func topicContentArea(for n: CanvasNode) -> CGRect {
        let root = n.topic.id == rootID
        let paddingX: CGFloat = root ? 24 : 15
        let paddingY: CGFloat = root ? 14 : 9
        var content = n.frame.insetBy(dx: paddingX, dy: paddingY)
        if n.topic.imageDisplaySize != nil {
            let mediaBounds = n.frame.insetBy(dx: 8, dy: 8)
            let (_, mediaContent) = n.topic.imageAndContentRects(in: mediaBounds)
            let minX = max(content.minX, mediaContent.minX)
            let maxX = min(content.maxX, mediaContent.maxX)
            let minY = max(content.minY, mediaContent.minY)
            let maxY = min(content.maxY, mediaContent.maxY)
            content = CGRect(
                x: minX, y: minY,
                width: max(1, maxX - minX),
                height: max(1, maxY - minY)
            )
        } else {
            content.size.width = max(1, content.width)
            content.size.height = max(1, content.height)
        }
        return content
    }

    func topicTextArea(for n: CanvasNode) -> CGRect {
        var textRect = topicContentArea(for: n)
        let detailsWidth = AnnotationLayout.inlineDetailsAccessoryWidth(for: n.topic)
        if detailsWidth > 0 {
            textRect.size.width = max(1, textRect.size.width - detailsWidth)
        }
        if !n.topic.labels.isEmpty { textRect.size.height -= 19 }
        if let equation = equations[n.topic.id] { textRect.size.height -= equation.layout.size.height + 8 }
        textRect.size.height = max(1, textRect.height)
        return textRect
    }

    func topicRowMidY(for n: CanvasNode, textRect: CGRect, shape: String) -> CGFloat {
        guard shape.contains("underline"),
              n.topic.labels.isEmpty,
              equations[n.topic.id] == nil,
              n.topic.imageDisplaySize == nil || n.topic.resolvedImagePlacement != "bottom" else {
            return textRect.midY
        }
        let fsize = topicFontSize(n.topic.style, root: n.topic.id == rootID)
        let hasSticker = !(n.topic.sticker?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let estimatedRowH = max(fsize * 1.35, hasSticker ? 24 : (n.topic.task != nil ? 17 : fsize * 1.35))
        let rowHalf = min(textRect.height * 0.5, estimatedRowH * 0.5)
        let anchoredMidY = n.frame.maxY - 5 - rowHalf
        return max(textRect.minY + rowHalf, min(textRect.maxY - rowHalf, anchoredMidY))
    }

    func taskCheckboxRect(for n: CanvasNode) -> CGRect? {
        guard n.topic.task != nil else { return nil }
        let textRect = topicTextArea(for: n)
        let inTreeTable = presentationLayout?.isInsideTreeTable(n.topic.id) == true
        let rawShape = effectiveShape(for: n.topic, depth: n.depth)
        let shape = (inTreeTable && rawShape.contains("underline")) ? "none" : rawShape
        let midY = topicRowMidY(for: n, textRect: textRect, shape: shape)
        var x = max(textRect.minX - 4, n.frame.minX + 6)
        if n.topic.imageDisplaySize != nil && n.topic.resolvedImagePlacement == "left" {
            x = textRect.minX
        }
        if let sticker = n.topic.sticker, !sticker.isEmpty {
            let stickerSide: CGFloat = min(24, max(16, textRect.height - 2))
            x = textRect.minX + stickerSide + 5
        }
        let side: CGFloat = 15
        return CGRect(x: x, y: midY - side / 2, width: side, height: side)
    }

    private func drawTaskCheckbox(in rect: CGRect, progress: Int, accent: NSColor, ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let p = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        let done = progress >= 100
        if done {
            ctx.addPath(p)
            ctx.setFillColor(chromeAccent.cgColor)
            ctx.fillPath()
            // Crisp white checkmark
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: rect.minX + 3.5, y: rect.midY + 0.3))
            ctx.addLine(to: CGPoint(x: rect.midX - 0.8, y: rect.maxY - 3.6))
            ctx.addLine(to: CGPoint(x: rect.maxX - 3.2, y: rect.minY + 3.8))
            ctx.strokePath()
        } else {
            ctx.addPath(p)
            ctx.setFillColor(paper.withAlphaComponent(0.95).cgColor)
            ctx.fillPath()
            if progress > 0 {
                // Mini pie indicator inside checkbox
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let radius = rect.width * 0.32
                let pie = CGMutablePath()
                pie.move(to: center)
                let startAngle = -CGFloat.pi / 2
                let endAngle = startAngle + CGFloat.pi * 2 * CGFloat(progress) / 100
                pie.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                pie.closeSubpath()
                ctx.addPath(pie)
                ctx.setFillColor(chromeAccent.cgColor)
                ctx.fillPath()
            }
            ctx.addPath(p)
            ctx.setStrokeColor((progress > 0 ? chromeAccent : ink.withAlphaComponent(0.45)).cgColor)
            ctx.setLineWidth(1.3)
            ctx.strokePath()
        }
    }

    private func drawTaskMetadataPills(for n: CanvasNode, branch: NSColor, hasTaskMetaPills: Bool, ctx: CGContext) {
        let t = n.topic
        let rollup = taskRollupCounts[t.id]
        let showRollup = (rollup?.total ?? 0) > 0 && (t.task == nil || (rollup?.total ?? 0) > 1)
        guard showRollup || hasTaskMetaPills else { return }

        var pills: [(text: String, bg: NSColor, fg: NSColor)] = []
        if showRollup, let rollup {
            let pct = taskProgress[t.id] ?? 0
            let bg: NSColor
            let fg: NSColor
            if pct >= 100 {
                bg = themeDark
                    ? CanvasTokens.Colors.taskDoneFillDark.nsColor
                    : NSColor.systemGreen.withAlphaComponent(0.16)
                fg = themeDark
                    ? CanvasTokens.Colors.taskDoneTextDark.nsColor
                    : CanvasTokens.Colors.taskDoneTextLight.nsColor
            } else {
                bg = themeDark
                    ? CanvasTokens.Colors.taskProgressFillDark.nsColor
                    : chromeAccent.withAlphaComponent(0.12)
                fg = themeDark
                    ? CanvasTokens.Colors.taskProgressTextDark.nsColor
                    : chromeAccent
            }
            pills.append(("\(rollup.done)/\(rollup.total)", bg, fg))
        }
        if let due = t.task?.due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty {
            pills.append((due, NSColor.systemOrange.withAlphaComponent(themeDark ? 0.25 : 0.13),
                          themeDark ? NSColor.systemOrange : CanvasTokens.Colors.taskDueTextLight.nsColor))
        }
        if let assignee = t.task?.assignee.trimmingCharacters(in: .whitespacesAndNewlines), !assignee.isEmpty {
            pills.append(("@" + assignee, branch.withAlphaComponent(themeDark ? 0.24 : 0.13),
                          themeDark ? ink : branch))
        }
        guard !pills.isEmpty else { return }

        let pillHeight: CGFloat = 15
        let gap: CGFloat = 4
        var x = n.frame.minX + 4
        let y = n.frame.maxY + 3
        let font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        for pill in pills {
            let attr = NSAttributedString(string: pill.text, attributes: [.font: font, .foregroundColor: pill.fg])
            let size = attr.size()
            let w = ceil(size.width) + 10
            let rect = CGRect(x: x, y: y, width: w, height: pillHeight)
            let p = CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.addPath(p)
            ctx.setFillColor(paper.withAlphaComponent(0.95).cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setFillColor(pill.bg.cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setStrokeColor(pill.fg.withAlphaComponent(0.28).cgColor)
            ctx.setLineWidth(max(0.6 / camera.scale, 0.7))
            ctx.strokePath()
            attr.draw(at: CGPoint(x: rect.minX + 5, y: rect.midY - size.height / 2))
            x += w + gap
        }
    }

    func widthResizeHandles(for n: CanvasNode) -> (left: CGRect, right: CGRect) {
        let w = 4.5 / camera.scale
        let h = min(n.frame.height * 0.52, 16 / camera.scale)
        let offset = 3.5 / camera.scale
        let left = CGRect(x: n.frame.minX - offset - w / 2, y: n.frame.midY - h / 2, width: w, height: h)
        let right = CGRect(x: n.frame.maxX + offset - w / 2, y: n.frame.midY - h / 2, width: w, height: h)
        return (left, right)
    }

    private func drawWidthResizeHandles(for n: CanvasNode, ctx: CGContext) {
        let handles = widthResizeHandles(for: n)
        ctx.saveGState()
        for rect in [handles.left, handles.right] {
            let p = CGPath(roundedRect: rect, cornerWidth: rect.width / 2, cornerHeight: rect.width / 2, transform: nil)
            ctx.addPath(p)
            ctx.setFillColor(chromeAccent.cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setStrokeColor(paper.cgColor)
            ctx.setLineWidth(0.9 / camera.scale)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    func quickAddRect(for n: CanvasNode) -> CGRect? {
        let r = n.frame
        let side = CanvasTokens.Hover.quickAddSize
        let direction = outerBranchDirection(for: n)
        let hasCollapse = !n.topic.children.isEmpty
        if hasCollapse {
            let c = collapseRect(n)
            // Sit neatly right beyond the collapse button along the outer direction
            let cx = c.midX + direction.x * (c.width / 2 + side / 2 + 4)
            let cy = c.midY + direction.y * (c.height / 2 + side / 2 + 4)
            return CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
        } else {
            let cx = r.midX + direction.x * (r.width / 2 + side / 2 + 5)
            let cy = r.midY + direction.y * (r.height / 2 + side / 2 + 5)
            return CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side)
        }
    }

    func outerBranchDirection(for n: CanvasNode) -> CGPoint {
        switch n.skeleton {
        case .organization, .matrix, .tree, .treeLeft, .treeTableVertical: return CGPoint(x: 0, y: 1)
        case .organizationUp: return CGPoint(x: 0, y: -1)
        case .left, .logicLeft, .bracketLeft, .fishboneRight: return CGPoint(x: -1, y: 0)
        case .right, .logic, .bracket, .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .fishboneLeft, .treeTable, .matrixColumn: return CGPoint(x: 1, y: 0)
        case .timelineVertical: return CGPoint(x: 0, y: 1)
        case .mindmap, .clockwise: return CGPoint(x: 1, y: 0)
        case .counterclockwise: return CGPoint(x: -1, y: 0)
        }
    }

    func selectionOutlinePath(for n: CanvasNode, outset pad: CGFloat) -> CGPath {
        let shape = effectiveShape(for: n.topic, depth: n.depth)
        let r = n.frame.insetBy(dx: -pad, dy: -pad)
        if shape.contains("underline") || shape.contains("none") || shape == "bracket" {
            return CGPath(roundedRect: r, cornerWidth: 6 / camera.scale, cornerHeight: 6 / camera.scale, transform: nil)
        }
        return nodePath(r, shape: shape)
    }

    private func drawCallout(_ callout: CanvasCallout, for n: CanvasNode, ctx: CGContext) {
        let t = n.topic
        let isSelected = store?.selectedAnnotation == .callout(t.id)
        let previewOffset = (dragCalloutTopicID == t.id ? dragCalloutPreviewOffset : nil) ?? .zero
        let body = previewOffset == .zero ? callout.body : callout.body.offsetBy(dx: previewOffset.x, dy: previewOffset.y)
        let bodyPath = previewOffset == .zero
            ? callout.path
            : CGPath(roundedRect: body, cornerWidth: 8, cornerHeight: 8, transform: nil)
        let tailPath = previewOffset == .zero ? callout.tail : calloutTail(from: n.frame, to: body)
        let labelRect = previewOffset == .zero
            ? callout.label.rect
            : callout.label.rect.offsetBy(dx: previewOffset.x, dy: previewOffset.y)
        ctx.saveGState()
        let style = t.calloutStyle
        let fill = NSColor.canvasHex(style?.fill)
            ?? NSColor.canvasHex(currentPalette.calloutFill)
            ?? (themeDark ? CanvasTokens.Colors.calloutFillDark : CanvasTokens.Colors.calloutFillLight).nsColor
        let border = NSColor.canvasHex(style?.border)
            ?? branchColor(n.branch).withAlphaComponent(0.75)
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4,
                      color: NSColor.black.withAlphaComponent(themeDark ? 0.28 : 0.08).cgColor)
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(tailPath); ctx.fillPath()
        ctx.addPath(bodyPath); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        ctx.setStrokeColor((isSelected ? chromeAccent : border).cgColor)
        ctx.setLineWidth(max(0.75 / camera.scale, isSelected ? 2.0 : 1.15))
        ctx.addPath(tailPath); ctx.strokePath()
        // Re-fill body slightly to hide inner tail seam cleanly
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(bodyPath); ctx.fillPath()
        ctx.addPath(bodyPath); ctx.strokePath()

        if isSelected {
            let halo = CGPath(roundedRect: body.insetBy(dx: -2.5 / camera.scale, dy: -2.5 / camera.scale),
                              cornerWidth: 9, cornerHeight: 9, transform: nil)
            ctx.addPath(halo)
            ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.22).cgColor)
            ctx.setLineWidth(4.5 / camera.scale)
            ctx.strokePath()
        }
        if editingAnnotation != .callout(t.id) {
            callout.label.text.draw(with: labelRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        ctx.restoreGState()
    }
    // Preserve a theme's intended text color when legible; a custom fill or
    // background may need an automatic contrasting ink, especially on dark themes.
    private func automaticTextColor(_ preferred:NSColor, on fill:NSColor, adjust:Bool) -> NSColor {
        guard adjust,
              let f=fill.usingColorSpace(.sRGB),
              let p=paper.usingColorSpace(.sRGB),
              let t=preferred.usingColorSpace(.sRGB) else {return preferred}
        let alpha=f.alphaComponent
        func linear(_ channel:CGFloat)->CGFloat {
            channel <= 0.04045 ? channel/12.92 : pow((channel+0.055)/1.055,2.4)
        }
        func luminance(_ r:CGFloat,_ g:CGFloat,_ b:CGFloat)->CGFloat {
            0.2126*linear(r)+0.7152*linear(g)+0.0722*linear(b)
        }
        let bg=luminance(f.redComponent*alpha+p.redComponent*(1-alpha),
                         f.greenComponent*alpha+p.greenComponent*(1-alpha),
                         f.blueComponent*alpha+p.blueComponent*(1-alpha))
        let fg=luminance(t.redComponent,t.greenComponent,t.blueComponent)
        func contrast(_ foreground:CGFloat)->CGFloat {
            (max(bg,foreground)+0.05)/(min(bg,foreground)+0.05)
        }
        if contrast(fg)>=4.5 {return preferred}
        let dark = CanvasTokens.Colors.darkContrastInk.nsColor
        let darkContrast=contrast(luminance(23.0/255.0,32.0/255.0,51.0/255.0))
        let whiteContrast=contrast(1)
        // Measure the ink we actually paint. Around mid-gray, neither the
        // branded dark nor white reaches the threshold, so use actual black.
        if max(darkContrast,whiteContrast)>=4.5 {
            return darkContrast>=whiteContrast ? dark : .white
        }
        return contrast(0)>=whiteContrast ? .black : .white
    }
    func topicAlignment(_ style: TopicStyle) -> NSTextAlignment {
        switch style.textAlignment?.lowercased() {
        case "left": .left
        case "right": .right
        default: .center
        }
    }
    func topicFontSize(_ style: TopicStyle, root: Bool) -> CGFloat {
        // Match MindLayout.topicSize so large text and deeper topics use the
        // same metrics in layout, drawing, and the in-place editor.
        let requested = style.fontSize ?? (root ? 22 : 15)
        return CGFloat(requested.isFinite ? min(144, max(8, requested)) : 15)
    }

    func topicFont(_ style: TopicStyle, size: CGFloat, root: Bool, depth: Int) -> NSFont {
        let defaultWeight: NSFont.Weight = root ? .bold : depth == 1 ? .semibold : .regular
        let weight: NSFont.Weight = {
            if let fw = style.fontWeight?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                switch fw {
                case "ultralight", "100": return .ultraLight
                case "thin", "200": return .thin
                case "light", "300": return .light
                case "regular", "normal", "400": return .regular
                case "medium", "500": return .medium
                case "semibold", "600": return .semibold
                case "bold", "700": return .bold
                case "heavy", "800": return .heavy
                case "black", "900": return .black
                default: break
                }
            }
            if style.bold == true { return .bold }
            if style.bold == false { return .regular }
            return defaultWeight
        }()
        let requestedName = style.fontName ?? store?.sheet.globalFont
        var font = requestedName.flatMap { NSFont(name: $0, size: size) } ?? NSFont.systemFont(ofSize: size, weight: weight)
        let manager = NSFontManager.shared
        if style.bold == true || weight == .bold || weight == .heavy || weight == .black {
            font = manager.convert(font, toHaveTrait: .boldFontMask)
        } else if style.bold == false {
            font = manager.convert(font, toNotHaveTrait: .boldFontMask)
        }
        if style.italic == true { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        else if style.italic == false { font = manager.convert(font, toNotHaveTrait: .italicFontMask) }
        return font
    }

    /// Draw marker art in a 16-unit vector space. Paths remain crisp at Retina
    /// and arbitrary canvas zoom; priorities use tabular numerals, not emoji.
    private func drawMarker(_ identifier: String, in rect: CGRect, ctx: CGContext) {
        CanvasMarkerArtwork.draw(identifier, in: rect, context: ctx)
    }

    func nodeImage(_ n: CanvasNode) -> NSImage? {
        let key = n.topic.id as NSUUID
        if let image = images.object(forKey: key) { return image }
        guard !failedImages.contains(n.topic.id), let data = n.topic.image else { return nil }
        imageSources[n.topic.id] = data
        guard let image = NSImage(data: data), image.isValid else {
            failedImages.insert(n.topic.id)
            return nil
        }
        // Highly compressed images still consume their decoded pixel storage.
        // Weight that storage while retaining the existing count/cost limits.
        images.setObject(image, forKey: key, cost: CanvasImageCache.cost(of: image, encodedBytes: data.count))
        return image
    }
    func canonicalShape(_ value: String) -> String {
        let shape = value.lowercased()
        switch shape {
        case "plain", "text": return "none"
        case "line": return "underline"
        default: return shape
        }
    }

    func presentedOutline(_ node: CanvasNode) -> CGPath {
        let offset = node.outlineOffset
        guard offset != .zero else { return node.outline }
        guard offset.x.isFinite, offset.y.isFinite else { return nodePath(node.frame, shape: effectiveShape(for: node.topic, depth: node.depth)) }
        var translation = CGAffineTransform(translationX: offset.x, y: offset.y)
        outlineMaterializationCount &+= 1
        return node.outline.copy(using: &translation) ?? nodePath(node.frame, shape: effectiveShape(for: node.topic, depth: node.depth))
    }

    func nodePath(_ r: CGRect, shape: String) -> CGPath {
        let shape = canonicalShape(shape)
        if shape.contains("ellipse") || shape.contains("oval") || shape.contains("circle") {
            return CGPath(ellipseIn: r, transform: nil)
        }
        if shape.contains("diamond") || shape.contains("rhombus") {
            let p = CGMutablePath(); p.addLines(between: [
                CGPoint(x:r.midX,y:r.minY),CGPoint(x:r.maxX,y:r.midY),
                CGPoint(x:r.midX,y:r.maxY),CGPoint(x:r.minX,y:r.midY)])
            p.closeSubpath(); return p
        }
        if shape == "parallelogram" || shape == "hexagon" {
            let cut=min(r.height*0.25,r.width*0.2)
            let p=CGMutablePath()
            let points:[CGPoint] = shape == "parallelogram"
                ? [CGPoint(x:r.minX+cut,y:r.minY),CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX-cut,y:r.maxY),CGPoint(x:r.minX,y:r.maxY)]
                : [CGPoint(x:r.minX+cut,y:r.minY),CGPoint(x:r.maxX-cut,y:r.minY),CGPoint(x:r.maxX,y:r.midY),CGPoint(x:r.maxX-cut,y:r.maxY),CGPoint(x:r.minX+cut,y:r.maxY),CGPoint(x:r.minX,y:r.midY)]
            p.addLines(between:points);p.closeSubpath();return p
        }
        if shape == "cloud" {
            // Smooth overlapping lobes form one closed outline, not circles
            // with intersecting internal strokes.
            let p=CGMutablePath()
            func pt(_ x:CGFloat,_ y:CGFloat)->CGPoint {CGPoint(x:r.minX+x*r.width,y:r.minY+y*r.height)}
            p.move(to:pt(0.09,0.68))
            p.addCurve(to:pt(0.15,0.21),control1:pt(-0.02,0.68),control2:pt(-0.02,0.21))
            p.addCurve(to:pt(0.38,0.12),control1:pt(0.13,-0.01),control2:pt(0.31,-0.03))
            p.addCurve(to:pt(0.65,0.12),control1:pt(0.43,-0.02),control2:pt(0.58,-0.03))
            p.addCurve(to:pt(0.87,0.21),control1:pt(0.72,-0.03),control2:pt(0.89,0.01))
            p.addCurve(to:pt(0.92,0.69),control1:pt(1.04,0.20),control2:pt(1.03,0.62))
            p.addCurve(to:pt(0.68,0.89),control1:pt(0.96,0.91),control2:pt(0.78,1.01))
            p.addCurve(to:pt(0.40,0.89),control1:pt(0.62,1.03),control2:pt(0.45,1.02))
            p.addCurve(to:pt(0.09,0.68),control1:pt(0.31,1.02),control2:pt(0.09,0.98))
            p.closeSubpath();return p
        }
        if shape == "bracket" {
            let p=CGMutablePath();let cut=min(9,r.width*0.15)
            p.addLines(between:[CGPoint(x:r.minX+cut,y:r.minY),CGPoint(x:r.minX,y:r.minY),CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.minX+cut,y:r.maxY)])
            p.move(to:CGPoint(x:r.maxX-cut,y:r.minY));p.addLines(between:[CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX,y:r.maxY),CGPoint(x:r.maxX-cut,y:r.maxY)])
            return p
        }
        if shape == "callout" {
            let p=CGMutablePath();let tail=min(9,r.height*0.24),top=r.minY,bottom=r.maxY-tail
            let x=r.minX+min(18,r.width*0.28),radius=min(7,r.height*0.18)
            p.move(to:CGPoint(x:r.minX+radius,y:top));p.addLine(to:CGPoint(x:r.maxX-radius,y:top))
            p.addQuadCurve(to:CGPoint(x:r.maxX,y:top+radius),control:CGPoint(x:r.maxX,y:top))
            p.addLine(to:CGPoint(x:r.maxX,y:bottom-radius));p.addQuadCurve(to:CGPoint(x:r.maxX-radius,y:bottom),control:CGPoint(x:r.maxX,y:bottom))
            p.addLine(to:CGPoint(x:x+tail*1.5,y:bottom));p.addLine(to:CGPoint(x:x,y:r.maxY));p.addLine(to:CGPoint(x:x,y:bottom))
            p.addLine(to:CGPoint(x:r.minX+radius,y:bottom));p.addQuadCurve(to:CGPoint(x:r.minX,y:bottom-radius),control:CGPoint(x:r.minX,y:bottom))
            p.addLine(to:CGPoint(x:r.minX,y:top+radius));p.addQuadCurve(to:CGPoint(x:r.minX+radius,y:top),control:CGPoint(x:r.minX,y:top))
            p.closeSubpath();return p
        }
        if shape.contains("rect") && !shape.contains("round") { return CGPath(rect:r,transform:nil) }
        let radius = shape.contains("pill") || shape.contains("capsule") ? r.height/2 : min(9,r.height/3)
        return CGPath(roundedRect:r,cornerWidth:radius,cornerHeight:radius,transform:nil)
    }
    func collapseRect(_ n: CanvasNode) -> CGRect {
        let r = n.frame
        // A downward organization tree must expose its collapse affordance
        // below the node, while a left-growing branch exposes it on the left.
        let direction: CGPoint
        switch n.skeleton {
        case .organization, .matrix, .tree, .treeLeft, .treeTableVertical: direction = CGPoint(x:0,y:1)
        case .organizationUp: direction = CGPoint(x:0,y:-1)
        case .left, .logicLeft, .bracketLeft, .fishboneRight: direction = CGPoint(x:-1,y:0)
        case .right, .logic, .bracket, .timelineHorizontal, .timelineHorizontalUp, .timelineHorizontalDown, .fishboneLeft, .treeTable, .matrixColumn: direction = CGPoint(x:1,y:0)
        case .timelineVertical: direction = CGPoint(x:0,y:1)
        // A split root keeps the solver's first-branch side even when its
        // children are collapsed or manually moved across the root.
        case .mindmap, .clockwise: direction = CGPoint(x:1,y:0)
        case .counterclockwise: direction = CGPoint(x:-1,y:0)
        }
        let fraction = collapseBadgeFractions[n.topic.id] ?? (n.topic.collapsed ? 1 : 0)
        let count = descendantCounts[n.topic.id] ?? n.topic.children.count
        let label = String(count)
        let capsuleWidth = max(18, CGFloat(label.count) * 6 + 10)
        let width = 12 + (capsuleWidth - 12) * fraction
        let height = 12 + 4 * fraction
        let horizontalOffset = 8 * (1 - fraction) + (width / 2 + 4) * fraction
        let verticalOffset = 8 * (1 - fraction) + (height / 2 + 4) * fraction
        let cx = r.midX + direction.x * (r.width / 2 + horizontalOffset)
        let cy = r.midY + direction.y * (r.height / 2 + verticalOffset)
        return CGRect(x: cx - width / 2, y: cy - height / 2, width: width, height: height)
    }
    func drawDragGhost(_ node: CanvasNode, at p: CGPoint, ctx: CGContext) {
        if let cue = presentedDragCue, cue.opacity > 0 {
            ctx.saveGState()
            ctx.setAlpha(cue.opacity)
            ctx.setStrokeColor(chromeAccent.cgColor)
            ctx.setLineWidth((1.7 + 0.8 * cue.insertion) / camera.scale)
            ctx.addPath(cue.curve.path)
            ctx.strokePath()
            let dotRadius = (cue.insertion > 0.5 ? 2.6 * cue.insertion : 2.2) / camera.scale
            if dotRadius > 0.1 {
                ctx.setFillColor(chromeAccent.cgColor)
                let dotPoints = cue.insertion > 0.5 ? [cue.curve.a, cue.curve.b] : [cue.curve.a]
                for point in dotPoints {
                    ctx.fillEllipse(in: CGRect(x: point.x - dotRadius, y: point.y - dotRadius,
                                               width: dotRadius * 2, height: dotRadius * 2))
                }
            }
            if let slot = cue.childSlot, cue.insertion < 0.5 {
                let slotAlpha = cue.opacity * (1 - cue.insertion * 2)
                if slotAlpha > 0.01 {
                    let radius = CanvasTokens.Drag.childSlotCornerRadius
                    let slotPath = CGPath(roundedRect: slot, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    ctx.setAlpha(slotAlpha)
                    ctx.addPath(slotPath)
                    ctx.setFillColor(chromeAccent.withAlphaComponent(CanvasTokens.Drag.childSlotFillAlpha).cgColor)
                    ctx.fillPath()
                    ctx.addPath(slotPath)
                    ctx.setStrokeColor(chromeAccent.withAlphaComponent(CanvasTokens.Drag.childSlotStrokeAlpha).cgColor)
                    ctx.setLineWidth(1.4 / camera.scale)
                    ctx.setLineDash(phase: 0, lengths: [4 / camera.scale, 3 / camera.scale])
                    ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: [])
                }
            }
            ctx.restoreGState()
        }
        let r = CGRect(x: p.x - node.frame.width / 2, y: p.y - node.frame.height / 2,
                       width: node.frame.width, height: node.frame.height)
        ctx.saveGState()
        let ghostAlpha = CanvasTokens.Drag.ghostMinOpacity
            + (CanvasTokens.Drag.ghostOpacity - CanvasTokens.Drag.ghostMinOpacity) * dragLiftFraction
        ctx.setAlpha(ghostAlpha)
        ctx.setShadow(offset: CGSize(width: 0, height: (2 + 2 * dragLiftFraction) / camera.scale),
                      blur: (7 + 5 * dragLiftFraction) / camera.scale,
                      color: NSColor.black.withAlphaComponent(themeDark ? 0.32 : 0.16).cgColor)
        ctx.addPath(nodePath(r, shape: node.topic.style.shape))
        ctx.setFillColor(paper.cgColor)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(nodePath(r, shape: node.topic.style.shape))
        ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.86).cgColor)
        ctx.setLineWidth(1.25 / camera.scale)
        ctx.strokePath()
        let label = NSAttributedString(string: node.topic.title, attributes: [
            .font: topicFont(node.topic.style, size: topicFontSize(node.topic.style, root: false),
                             root: false, depth: node.depth),
            .foregroundColor: ink
        ])
        let labelSize = label.size()
        ctx.clip(to: r.insetBy(dx: 6, dy: 3))
        label.draw(at: CGPoint(x: r.midX - labelSize.width / 2, y: r.midY - labelSize.height / 2))
        ctx.restoreGState()
        if presentedDragCue == nil || (presentedDragCue?.opacity ?? 0) <= 0,
           dragTarget == nil, dragInsertion == nil, store?.sheet.options.freePosition == true {
            // Subtle floating-detach ghost badge when dragging outside snap radius
            let badgeText = NSAttributedString(string: "Detach as Floating", attributes: [
                .font: NSFont.systemFont(ofSize: max(9, 10.5 / camera.scale), weight: .medium),
                .foregroundColor: NSColor.white
            ])
            let bSize = badgeText.size()
            let padX = 7 / camera.scale, padY = 3 / camera.scale
            let badgeRect = CGRect(x: r.midX - bSize.width / 2 - padX, y: r.maxY + 6 / camera.scale,
                                   width: bSize.width + padX * 2, height: bSize.height + padY * 2)
            let bp = CGPath(roundedRect: badgeRect, cornerWidth: badgeRect.height / 2,
                            cornerHeight: badgeRect.height / 2, transform: nil)
            ctx.saveGState()
            ctx.addPath(bp)
            ctx.setFillColor(chromeAccent.withAlphaComponent(0.92).cgColor)
            ctx.fillPath()
            badgeText.draw(at: CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY))
            ctx.restoreGState()
        }
    }
    var minimapRect: CGRect {
        let w = CanvasTokens.Minimap.width
        let h = CanvasTokens.Minimap.height
        let mr = CanvasTokens.Minimap.marginRight
        let mb = CanvasTokens.Minimap.marginBottom
        let inset = overlayBottomInset.isFinite ? min(max(0, overlayBottomInset), max(0, bounds.height - h - mb - 8)) : 0
        let rightInset = trailingInspectorInset.isFinite ? max(0, trailingInspectorInset) : 0
        return CGRect(x: max(8, bounds.maxX - w - mr - rightInset), y: max(8, bounds.maxY - h - mb - inset), width: w, height: h)
    }
    func minimapTransform() -> CGAffineTransform {
        let r = minimapRect.insetBy(dx: CanvasTokens.Minimap.contentInset, dy: CanvasTokens.Minimap.contentInset)
        let z = min(r.width / max(1, worldBounds.width), r.height / max(1, worldBounds.height))
        return CGAffineTransform(a: z, b: 0, c: 0, d: z, tx: r.midX - worldBounds.midX * z, ty: r.midY - worldBounds.midY * z)
    }
    func drawMinimap(_ ctx: CGContext) {
        guard !worldBounds.isNull else { return }
        let r = minimapRect
        let corner = CanvasTokens.Minimap.cornerRadius
        let p = CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8,
                      color: NSColor.black.withAlphaComponent(themeDark ? 0.35 : 0.10).cgColor)
        ctx.addPath(p); ctx.setFillColor(paper.withAlphaComponent(0.96).cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(p); ctx.setStrokeColor(ink.withAlphaComponent(0.16).cgColor); ctx.setLineWidth(1); ctx.strokePath()
        let clipRect = r.insetBy(dx: CanvasTokens.Minimap.clipInset, dy: CanvasTokens.Minimap.clipInset)
        ctx.saveGState(); ctx.clip(to: clipRect)
        let xform = minimapTransform()
        ctx.saveGState()
        ctx.concatenate(xform)
        ctx.addPath(overviewCellPath); ctx.addPath(structurePath)
        ctx.setStrokeColor(ink.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(0.7 / max(0.0001, xform.a)); ctx.strokePath()
        // Render minimap nodes in their actual branch colors
        if nodes.count <= CanvasTokens.Minimap.branchColorNodeLimit {
            for node in nodes.values {
                let c: NSColor = node.topic.id == rootID
                    ? rootFill.withAlphaComponent(0.88)
                    : (NSColor.canvasHex(node.topic.style.fill) ?? branchColor(node.branch)).withAlphaComponent(0.68)
                ctx.setFillColor(c.cgColor)
                ctx.fill(node.frame)
            }
        } else {
            ctx.addPath(minimapPath); ctx.setFillColor(ink.withAlphaComponent(0.36).cgColor); ctx.fillPath()
        }
        ctx.restoreGState()
        // Draw viewport frame in minimap screen space, clamped inside the inset bounds
        // so it remains crisp and visible even when zoomed out <= 70%.
        let rawViewport = camera.world(bounds).applying(xform)
        let strokePad = CanvasTokens.Minimap.viewportStrokeWidth * 0.5 + 1.0
        let safeViewportBounds = clipRect.insetBy(dx: strokePad, dy: strokePad)
        var viewportRect = rawViewport.intersection(safeViewportBounds)
        if viewportRect.isNull || viewportRect.isEmpty {
            let clampedX = min(max(rawViewport.midX, safeViewportBounds.minX), safeViewportBounds.maxX)
            let clampedY = min(max(rawViewport.midY, safeViewportBounds.minY), safeViewportBounds.maxY)
            let minSide = CanvasTokens.Minimap.viewportMinSize
            viewportRect = CGRect(x: clampedX - minSide / 2, y: clampedY - minSide / 2, width: minSide, height: minSide)
                .intersection(safeViewportBounds)
        } else {
            let minSide = CanvasTokens.Minimap.viewportMinSize
            if viewportRect.width < minSide {
                let cx = min(max(viewportRect.midX, safeViewportBounds.minX + minSide / 2), safeViewportBounds.maxX - minSide / 2)
                viewportRect.origin.x = cx - minSide / 2
                viewportRect.size.width = min(minSide, safeViewportBounds.width)
            }
            if viewportRect.height < minSide {
                let cy = min(max(viewportRect.midY, safeViewportBounds.minY + minSide / 2), safeViewportBounds.maxY - minSide / 2)
                viewportRect.origin.y = cy - minSide / 2
                viewportRect.size.height = min(minSide, safeViewportBounds.height)
            }
        }
        if !viewportRect.isEmpty {
            let vpRadius = min(CanvasTokens.Minimap.viewportCornerRadius, min(viewportRect.width, viewportRect.height) * 0.35)
            let vpPath = CGPath(roundedRect: viewportRect, cornerWidth: vpRadius, cornerHeight: vpRadius, transform: nil)
            ctx.addPath(vpPath)
            ctx.setFillColor(chromeAccent.withAlphaComponent(0.09).cgColor)
            ctx.fillPath()
            ctx.addPath(vpPath)
            ctx.setStrokeColor(chromeAccent.withAlphaComponent(0.88).cgColor)
            ctx.setLineWidth(CanvasTokens.Minimap.viewportStrokeWidth)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    func drawMarkerLegend(_ ctx: CGContext) {
        let items = Array(usedSheetMarkers.prefix(12))
        guard !items.isEmpty else { return }
        let rowHeight: CGFloat = 20
        let headerHeight: CGFloat = 22
        let padX: CGFloat = 12, padY: CGFloat = 10
        let font = NSFont.systemFont(ofSize: 11, weight: .regular)
        let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let headerAttr = NSAttributedString(string: "Legend", attributes: [
            .font: headerFont, .foregroundColor: ink.withAlphaComponent(0.85)
        ])
        let labels = items.map { id -> (String, NSAttributedString) in
            let title = CanvasMarkerArtwork.displayName(for: id)
            return (id, NSAttributedString(string: title, attributes: [
                .font: font, .foregroundColor: ink.withAlphaComponent(0.82)
            ]))
        }
        let maxTextW = labels.map { ceil($0.1.size().width) }.max() ?? 60
        let cardW = max(126, min(220, padX * 2 + 20 + maxTextW + 4))
        let cardH = padY * 2 + headerHeight + CGFloat(labels.count) * rowHeight
        let inset = overlayBottomInset.isFinite ? min(max(0, overlayBottomInset), max(0, bounds.height - cardH - 24)) : 0
        let cardRect = CGRect(x: 16, y: max(16, bounds.maxY - cardH - 16 - inset), width: cardW, height: cardH)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 10,
                      color: NSColor.black.withAlphaComponent(themeDark ? 0.35 : 0.10).cgColor)
        ctx.addPath(cardPath)
        ctx.setFillColor(paper.withAlphaComponent(0.95).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(ink.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()

        headerAttr.draw(at: CGPoint(x: cardRect.minX + padX, y: cardRect.minY + padY))
        var y = cardRect.minY + padY + headerHeight
        for (markerID, attr) in labels {
            let iconRect = CGRect(x: cardRect.minX + padX, y: y + 2.5, width: 15, height: 15)
            CanvasMarkerArtwork.draw(markerID, in: iconRect, context: ctx)
            let size = attr.size()
            attr.draw(at: CGPoint(x: iconRect.maxX + 7, y: y + (rowHeight - size.height) / 2))
            y += rowHeight
        }
    }
}
