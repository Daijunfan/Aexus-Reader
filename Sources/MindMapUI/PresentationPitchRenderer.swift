import SwiftUI
import AppKit
import MindMapCore

/// Immediate-mode renderer. Camera and emphasis share an interruptible animation;
/// only visible geometry/text is drawn, without per-node SwiftUI views.
struct PitchStage: View, @MainActor Animatable {
    let scene: PitchScene
    var emphasis: PitchEmphasis
    var camera: PitchCamera

    var animatableData: PitchMotionFrame.Vector {
        get { PitchMotionFrame(camera: camera, emphasis: emphasis).vector }
        set {
            var frame = PitchMotionFrame(camera: camera, emphasis: emphasis)
            frame.vector = newValue
            camera = frame.camera
            emphasis = frame.emphasis
        }
    }

    var body: some View {
        Canvas(opaque: true, rendersAsynchronously: false) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(scene.background))
            let presentedCamera = camera.resolved
            let scale = presentedCamera.scale
            let viewport = CGRect(x: presentedCamera.x - size.width / (2 * scale),
                                  y: presentedCamera.y - size.height / (2 * scale),
                                  width: size.width / scale, height: size.height / scale)
                .insetBy(dx: -24 / scale, dy: -24 / scale)
            var world = context
            world.translateBy(x: size.width / 2, y: size.height / 2)
            world.scaleBy(x: scale, y: scale)
            world.translateBy(x: -presentedCamera.x, y: -presentedCamera.y)
            for index in scene.decorationIndex.visible(in:viewport) {
                let d = scene.decorations[index]
                var ink = world
                ink.opacity = emphasis.opacity(for: scene.decorationEmphasisKeys[index], dim: 0.16, lit: 1)
                if let fill = d.fill { ink.fill(d.path,with:.color(fill)) }
                ink.stroke(d.path,with:.color(d.color),style:StrokeStyle(lineWidth:max(0.6/scale,d.width),
                           lineCap:.round,lineJoin:.round,dash:d.dash))
                if let title = d.title, !title.isEmpty, let rect = d.labelRect, scale*d.labelFontSize >= 4.5 {
                    let label = Text(title).font(.system(size:d.labelFontSize,weight:d.labelFontWeight))
                        .foregroundColor(scene.foreground)
                    var labelInk = ink
                    labelInk.clip(to: Path(rect))
                    labelInk.draw(label, in: rect)
                }
            }
            for index in scene.lineIndex.visible(in:viewport) {
                let line = scene.lines[index]
                var ink = world
                ink.opacity = emphasis.opacity(for: .line(line.parent, line.child), dim: 0.13, lit: 0.9)
                if line.filled {
                    ink.fill(line.path,with:.color(line.color))
                } else {
                    ink.stroke(line.path,with:.color(line.color),
                               style:StrokeStyle(lineWidth:max(0.65/scale,line.width),
                                                 lineCap:.round,lineJoin:.round,dash:line.dashed ? [5,4] : []))
                }
                if let arrow = line.arrow { ink.stroke(arrow,with:.color(line.color),lineWidth:max(0.65/scale,line.width)) }
                if let title = line.title, !title.isEmpty, let rect = line.labelRect, scale*12 >= 4.5 {
                    ink.fill(Path(roundedRect:rect,cornerRadius:4),with:.color(scene.background))
                    let label = Text(title).font(.system(size:12,weight:.medium))
                        .foregroundColor(scene.foreground)
                    let textRect = rect.insetBy(dx:7,dy:5)
                    var labelContext = ink
                    labelContext.clip(to:Path(textRect))
                    labelContext.draw(label,in:textRect)
                }
            }
            for index in scene.nodeIndex.visible(in:viewport) {
                let node = scene.nodes[index]
                var ink = world
                ink.opacity = emphasis.opacity(for: .node(node.id), dim: 0.15, lit: 1)
                let shape = node.outlinePath
                let nodeShape = node.shape
                let plain = node.isPlain
                if node.isUnderline {
                    ink.stroke(shape, with: .color(node.connection.opacity(0.92)),
                               style: StrokeStyle(lineWidth: max(0.8 / scale, node.borderWidth), lineCap: .round))
                } else if !nodeShape.contains("none") {
                    if !plain {
                        ink.fill(shape, with: .color(node.fill))
                    }
                    let borderWidth = node.borderWidth
                    if borderWidth > 0 {
                        ink.stroke(shape, with: .color(node.outline),
                                   style: StrokeStyle(lineWidth:max(0.45 / scale,borderWidth),
                                                      lineCap:.round,lineJoin:.round,dash:node.borderDash))
                    }
                }
                if let task = node.task, !node.isUnderline {
                    let r = node.rect
                    let inset = ["diamond","rhombus","hexagon","parallelogram","cloud"].contains(nodeShape)
                        ? max(10,r.width*0.23) : 8
                    let bottomInset: CGFloat = nodeShape == "callout" ? min(9,r.height*0.24)+4
                        : nodeShape == "cloud" ? max(5,r.height*0.18) : 4
                    let bar = CGRect(x:r.minX+inset,y:r.maxY-bottomInset,width:max(0,r.width-inset*2),height:2)
                    var progressInk = ink
                    if !plain {
                        progressInk.clip(to:shape)
                    }
                    progressInk.fill(Path(roundedRect:bar,cornerRadius:1),with:.color(node.border.opacity(0.2)))
                    progressInk.fill(Path(roundedRect:CGRect(x:bar.minX,y:bar.minY,width:bar.width*CGFloat(max(0,min(100,task.progress)))/100,height:2),cornerRadius:1),with:.color(node.border))
                }
                if node.collapsed && node.hasChildren {
                    let countText = "\(max(1, node.descendantCount))"
                    let badgeH: CGFloat = 16
                    let badgeW: CGFloat = max(badgeH, CGFloat(countText.count) * 6.5 + 9)
                    let badgeRect = CGRect(
                        x: node.rect.maxX - badgeW * 0.35,
                        y: node.rect.midY - badgeH / 2,
                        width: badgeW,
                        height: badgeH
                    )
                    let badgePath = Path(roundedRect: badgeRect, cornerRadius: badgeH / 2)
                    ink.fill(badgePath, with: .color(node.connection))
                    ink.stroke(badgePath, with: .color(scene.background), lineWidth: max(0.8 / scale, 1.2))
                    if 9.5 * scale >= 3.5 {
                        let countLabel = Text(countText)
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundColor(.white)
                        ink.draw(countLabel, at: CGPoint(x: badgeRect.midX, y: badgeRect.midY), anchor: .center)
                    }
                }
                // Media stays visible independently of the title's text threshold.
                // Image resources and shaped formula paths are retained by PitchScene.
                if let image = node.image, let rect = node.imageRect,
                   rect.width * scale >= 2, rect.height * scale >= 2 {
                    ink.draw(Image(nsImage: image), in: rect)
                }
                if let equation = node.equation, equation.fontSize * scale >= 4.5 {
                    var mathInk = ink
                    mathInk.translateBy(x: node.equationOrigin.x, y: node.equationOrigin.y)
                    mathInk.fill(equation.path, with: .color(node.text))
                }
                if let rect = node.labelRect, !node.labelText.isEmpty, 10 * scale >= 4.5 {
                    var labelInk = ink
                    labelInk.clip(to: Path(rect))
                    let labels = Text(node.labelText).font(.system(size: 10, weight: .medium))
                        .foregroundColor(node.text.opacity(0.8))
                    labelInk.draw(labels, in: rect)
                }

                // Tiny overview nodes retain their media without measuring titles.
                guard node.fontSize * scale >= 4.5,
                      node.titleRect.width > 1, node.titleRect.height > 1 else { continue }
                let defaultWeight: Font.Weight = node.isRoot ? .semibold : node.depth == 1 ? .medium : .regular
                let weight: Font.Weight = node.style.bold == true ? .bold
                    : node.style.bold == false ? .regular : defaultWeight
                let font = (node.fontName.map { Font.custom($0, size: node.fontSize) }
                    ?? .system(size: node.fontSize)).weight(weight)
                let title = node.title.isEmpty ? " " : node.title
                var text = ClozeStyledText.text(
                    title,
                    fallback: " ",
                    accent: node.connection,
                    underline: node.style.underline == true
                ).font(font).foregroundColor(node.text)
                if node.style.italic == true { text = text.italic() }
                if node.style.strikethrough == true { text = text.strikethrough() }
                var content = node.titleRect
                if let sticker = node.sticker,
                   let symbol = ink.resolveSymbol(id: "sticker:\(sticker)"),
                   content.width > 36 {
                    ink.draw(symbol, at: CGPoint(x: content.minX + 15, y: content.midY))
                    content.origin.x += 38
                    content.size.width -= 38
                }
                let markers = node.markers.prefix(8)
                if !markers.isEmpty && content.width > CGFloat(markers.count) * 15 + 22 {
                    for marker in markers {
                        if let symbol = ink.resolveSymbol(id: marker) {
                            ink.draw(symbol, at: CGPoint(x: content.minX + 7.5, y: content.midY))
                            content.origin.x += 15
                            content.size.width -= 15
                        }
                    }
                }
                if node.hasNotes || node.hasLink {
                    let badgeSize: CGFloat = 14
                    var bx = node.rect.maxX - badgeSize * 0.65
                    let by = node.rect.minY - badgeSize * 0.42
                    if node.hasLink {
                        let r = CGRect(x: bx, y: by, width: badgeSize, height: badgeSize)
                        let pill = Path(roundedRect: r, cornerRadius: 4)
                        ink.fill(pill, with: .color(scene.background.opacity(0.92)))
                        ink.stroke(pill, with: .color(node.connection.opacity(0.6)),
                                   lineWidth: max(0.75 / scale, 0.9))
                        Self.drawLinkBadge(in: r.insetBy(dx: 2.2, dy: 2.2),
                                           color: node.connection, context: &ink)
                        bx -= badgeSize + 3
                    }
                    if node.hasNotes {
                        let r = CGRect(x: bx, y: by, width: badgeSize, height: badgeSize)
                        let pill = Path(roundedRect: r, cornerRadius: 4)
                        ink.fill(pill, with: .color(scene.background.opacity(0.92)))
                        ink.stroke(pill, with: .color(node.border.opacity(0.6)),
                                   lineWidth: max(0.75 / scale, 0.9))
                        Self.drawNoteBadge(in: r.insetBy(dx: 2.2, dy: 2.2),
                                           color: node.text.opacity(0.85), context: &ink)
                    }
                }
                guard content.width > 1 else { continue }
                let resolved = ink.resolve(text)
                let measured = resolved.measure(in: content.size)
                let textSize = CGSize(width: min(content.width, measured.width + 1),
                                      height: min(content.height, measured.height + 1))
                let textX: CGFloat
                switch node.style.textAlignment?.lowercased() {
                case "left": textX = content.minX
                case "right": textX = content.maxX-textSize.width
                default: textX = content.midX-textSize.width/2
                }
                let textRect = CGRect(x: textX,
                                      y: content.midY - textSize.height / 2,
                                      width: textSize.width, height: textSize.height)
                var titleInk = ink
                titleInk.clip(to: Path(node.titleRect))
                titleInk.draw(resolved, in: textRect)
            }
        } symbols: {
            let darkStage = Self.isDarkColor(scene.background)
            ForEach(scene.markerIDs,id: \.self) { marker in
                MarkerGlyph(marker,size:13).tag(marker)
            }
            ForEach(scene.stickerIDs, id: \.self) { stickerID in
                if let descriptor = StickerCatalog.descriptor(for: stickerID) {
                    StickerGlyph(descriptor, size: 28, darkMode: darkStage).tag("sticker:\(stickerID)")
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func isDarkColor(_ color: Color) -> Bool {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return false }
        let lum = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
        return lum < 0.5
    }

    private static func drawNoteBadge(in rect: CGRect, color: Color, context: inout GraphicsContext) {
        let doc = Path(roundedRect: rect.insetBy(dx: 0.75, dy: 0.5), cornerRadius: 2)
        context.stroke(doc, with: .color(color), style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round))
        var lines = Path()
        lines.move(to: CGPoint(x: rect.minX + 3, y: rect.minY + 3.6))
        lines.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.minY + 3.6))
        lines.move(to: CGPoint(x: rect.minX + 3, y: rect.midY + 0.2))
        lines.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.midY + 0.2))
        lines.move(to: CGPoint(x: rect.minX + 3, y: rect.maxY - 3.2))
        lines.addLine(to: CGPoint(x: rect.maxX - 4.8, y: rect.maxY - 3.2))
        context.stroke(lines, with: .color(color), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
    }

    private static func drawLinkBadge(in rect: CGRect, color: Color, context: inout GraphicsContext) {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 2.2, y: rect.maxY - 2.2))
        path.addLine(to: CGPoint(x: rect.maxX - 2.2, y: rect.minY + 2.2))
        path.move(to: CGPoint(x: rect.midX - 0.5, y: rect.minY + 2.2))
        path.addLine(to: CGPoint(x: rect.maxX - 2.2, y: rect.minY + 2.2))
        path.addLine(to: CGPoint(x: rect.maxX - 2.2, y: rect.midY + 0.5))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
    }
}

/// native mind-map Slide-Deck Renderer supporting Cover, Bullet List, Card Grid,
/// Split Image, and Map Overview layouts across selectable Pitch themes.
@MainActor
struct PitchDeckSlideView: View {
    @Environment(\.mindMapLocalizedChinese) private var zh
    let scene: PitchScene
    let step: PitchStep
    let slideIndex: Int
    let totalSlides: Int
    let theme: PitchDeckTheme
    let layoutOverride: PitchSlideLayout
    let focusMode: PitchFocus
    let spotlight: Bool
    var compact: Bool = false

    private var resolvedLayout: PitchSlideLayout {
        if layoutOverride != .auto { return layoutOverride }
        return step.isCover ? .auto : step.recommendedLayout
    }

    private var accent: Color {
        theme == .midnightAccent ? theme.accent : (step.isCover ? theme.accent : step.accentColor)
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                theme.slideBackground

                if theme == .midnightAccent {
                    LinearGradient(
                        colors: [
                            Color(red: 0.06, green: 0.10, blue: 0.20),
                            Color(red: 0.10, green: 0.16, blue: 0.30)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                // Subtle ambient corner glow using a true radial gradient (crisp in all renderers)
                RadialGradient(
                    colors: [
                        accent.opacity(theme.isDark ? 0.14 : 0.08),
                        accent.opacity(theme.isDark ? 0.04 : 0.02),
                        Color.clear
                    ],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.58
                )
                .allowsHitTesting(false)

                if resolvedLayout == .mapOverview {
                    mapOverviewSlide(in: size)
                } else if step.isCover && layoutOverride == .auto {
                    coverSlide(in: size)
                } else {
                    switch resolvedLayout {
                    case .cardGrid:
                        cardGridSlide(in: size)
                    case .splitImage:
                        splitImageSlide(in: size)
                    case .bulletList, .auto:
                        bulletListSlide(in: size)
                    case .mapOverview:
                        mapOverviewSlide(in: size)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if !compact && resolvedLayout != .mapOverview && !step.sheetTitle.isEmpty {
                    HStack {
                        Text(step.sheetTitle)
                            .lineLimit(1)
                        Spacer()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.secondaryText.opacity(0.7))
                    .padding(.horizontal, 40)
                    .padding(.bottom, 18)
                    .allowsHitTesting(false)
                }
            }
            .clipped()
        }
    }

    // MARK: - Cover Slide

    private func coverSlide(in size: CGSize) -> some View {
        let padH: CGFloat = compact ? 20 : max(44, size.width * 0.08)
        let padV: CGFloat = compact ? 18 : max(36, size.height * 0.08)
        return HStack(spacing: compact ? 14 : 40) {
            VStack(alignment: .leading, spacing: compact ? 8 : 20) {
                Capsule()
                    .fill(accent)
                    .frame(width: compact ? 26 : 56, height: compact ? 3 : 5)

                ClozeStyledText.text(step.rawTitle, fallback: zh ? "未命名" : "Untitled", accent: accent)
                    .font(.system(size: compact ? 20 : min(54, max(34, size.width * 0.045)),
                                  weight: .bold, design: theme.titleDesign))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if !step.subtitle.isEmpty {
                    Text(step.subtitle)
                        .font(.system(size: compact ? 10 : 17, weight: .medium))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(2)
                }

                if !step.children.isEmpty && !compact {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(zh ? "议程" : "AGENDA")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(zh ? 1.8 : 1.4)
                            .foregroundStyle(theme.secondaryText.opacity(0.75))
                        PitchAgendaFlowLayout(horizontalSpacing: 10, verticalSpacing: 10) {
                            ForEach(Array(step.children.prefix(6).enumerated()), id: \.element.id) { idx, child in
                                HStack(spacing: 8) {
                                    Text(String(format: "%02d", idx + 1))
                                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                                        .foregroundStyle(accent)
                                    ClozeStyledText.text(child.rawTitle, fallback: child.title, accent: accent)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(theme.primaryText)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(theme.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(theme.cardBorder, lineWidth: 1)
                                }
                            }
                        }
                    }
                    .padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let image = step.image, !compact {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: size.width * 0.36, maxHeight: size.height * 0.62)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(theme.cardBorder, lineWidth: 1)
                    }
                    .shadow(color: Color.black.opacity(theme.isDark ? 0.35 : 0.12), radius: 20, y: 8)
            }
        }
        .padding(.horizontal, padH)
        .padding(.vertical, padV)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Slide Header

    private func slideHeader(in size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
            HStack(spacing: compact ? 6 : 10) {
                Capsule()
                    .fill(accent)
                    .frame(width: compact ? 16 : 28, height: compact ? 2.5 : 4)
                if !step.labels.isEmpty && !compact {
                    ForEach(step.labels.prefix(3), id: \.self) { label in
                        Text(label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                }
            }

            HStack(spacing: compact ? 6 : 12) {
                if !compact {
                    ForEach(Array(step.markers.prefix(3).enumerated()), id: \.offset) { _, marker in
                        MarkerGlyph(marker, size: 22)
                    }
                }
                ClozeStyledText.text(step.rawTitle, fallback: zh ? "未命名" : "Untitled", accent: accent)
                    .font(.system(size: compact ? 15 : min(36, max(24, size.width * 0.032)),
                                  weight: .bold, design: theme.titleDesign))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Bullet List Layout

    private func bulletListSlide(in size: CGSize) -> some View {
        let padH: CGFloat = compact ? 18 : max(44, size.width * 0.075)
        let padV: CGFloat = compact ? 14 : max(34, size.height * 0.075)
        return VStack(alignment: .leading, spacing: compact ? 10 : 24) {
            if step.children.isEmpty {
                // Focused statement slide for leaf topics
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: compact ? 8 : 16) {
                    Capsule()
                        .fill(accent)
                        .frame(width: compact ? 22 : 44, height: compact ? 3 : 4)
                    ClozeStyledText.text(step.rawTitle, fallback: zh ? "未命名" : "Untitled", accent: accent)
                        .font(.system(size: compact ? 18 : min(44, max(28, size.width * 0.038)),
                                      weight: .bold, design: theme.titleDesign))
                        .foregroundStyle(theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if !step.labels.isEmpty && !compact {
                        HStack(spacing: 8) {
                            ForEach(step.labels.prefix(5), id: \.self) { label in
                                Text(label)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
                .frame(maxWidth: compact ? .infinity : 760, alignment: .leading)
                Spacer(minLength: 0)
            } else {
                slideHeader(in: size)

                VStack(alignment: .leading, spacing: compact ? 6 : 14) {
                    ForEach(step.children.prefix(compact ? 4 : 8)) { item in
                        HStack(alignment: .top, spacing: compact ? 6 : 14) {
                            if item.hasTask {
                                let done = (item.taskProgress ?? 0) >= 100
                                ZStack {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(done ? accent : Color.clear)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(done ? accent : theme.secondaryText.opacity(0.55), lineWidth: 1.5)
                                    if done {
                                        MindMapIcon(.check, size: compact ? 8 : 11)
                                            .foregroundStyle(Color.white)
                                    }
                                }
                                .frame(width: compact ? 11 : 18, height: compact ? 11 : 18)
                                .padding(.top, compact ? 1 : 3)
                            } else {
                                Circle()
                                    .fill(accent)
                                    .frame(width: compact ? 5 : 8, height: compact ? 5 : 8)
                                    .padding(.top, compact ? 4 : 8)
                            }

                            VStack(alignment: .leading, spacing: compact ? 2 : 5) {
                                HStack(spacing: compact ? 4 : 8) {
                                    if !compact {
                                        ForEach(Array(item.markers.prefix(2).enumerated()), id: \.offset) { _, marker in
                                            MarkerGlyph(marker, size: 17)
                                        }
                                    }
                                    ClozeStyledText.text(item.rawTitle, fallback: item.title, accent: accent)
                                        .font(.system(size: compact ? 10.5 : 19, weight: .semibold))
                                        .foregroundStyle(theme.primaryText)
                                        .lineLimit(2)
                                }

                                if !item.subitems.isEmpty && !compact {
                                    Text(item.subitems.joined(separator: "  ·  "))
                                        .font(.system(size: 14, weight: .regular))
                                        .foregroundStyle(theme.secondaryText)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
                .padding(.top, compact ? 2 : 4)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, padH)
        .padding(.top, padV)
        .padding(.bottom, compact ? 14 : 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Card Grid Layout

    private func cardGridSlide(in size: CGSize) -> some View {
        let padH: CGFloat = compact ? 16 : max(40, size.width * 0.065)
        let padV: CGFloat = compact ? 14 : max(32, size.height * 0.07)
        let items = Array(step.children.prefix(6))
        let colCount = items.count <= 2 ? 2 : (items.count == 4 ? 2 : 3)
        let columns = Array(repeating: GridItem(.flexible(), spacing: compact ? 8 : 16), count: colCount)

        return VStack(alignment: .leading, spacing: compact ? 10 : 24) {
            slideHeader(in: size)

            if items.isEmpty {
                bulletListSlide(in: size)
            } else {
                LazyVGrid(columns: columns, spacing: compact ? 8 : 16) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
                            HStack(spacing: compact ? 4 : 8) {
                                Text(String(format: "%02d", idx + 1))
                                    .font(.system(size: compact ? 8 : 11, weight: .bold).monospacedDigit())
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, compact ? 4 : 7)
                                    .padding(.vertical, 2)
                                    .background(accent.opacity(0.14), in: Capsule())
                                Spacer()
                                if !compact, let firstMarker = item.markers.first {
                                    MarkerGlyph(firstMarker, size: 16)
                                }
                            }

                            ClozeStyledText.text(item.rawTitle, fallback: item.title, accent: accent)
                                .font(.system(size: compact ? 10 : 17, weight: .semibold))
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(2)

                            if !item.subitems.isEmpty && !compact {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(item.rawSubitems.prefix(3), id: \.self) { sub in
                                        HStack(alignment: .top, spacing: 6) {
                                            Circle()
                                                .fill(theme.secondaryText.opacity(0.55))
                                                .frame(width: 4, height: 4)
                                                .padding(.top, 6)
                                            ClozeStyledText.text(sub, accent: accent)
                                                .font(.system(size: 13))
                                                .foregroundStyle(theme.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(compact ? 8 : 18)
                        .frame(maxWidth: .infinity, minHeight: compact ? 48 : 132, alignment: .topLeading)
                        .background(theme.cardSurface, in: RoundedRectangle(cornerRadius: compact ? 6 : 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: compact ? 6 : 12, style: .continuous)
                                .strokeBorder(theme.cardBorder, lineWidth: 1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, padH)
        .padding(.top, padV)
        .padding(.bottom, compact ? 14 : 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Split Image Layout

    private func splitImageSlide(in size: CGSize) -> some View {
        let padH: CGFloat = compact ? 16 : max(40, size.width * 0.065)
        let padV: CGFloat = compact ? 14 : max(34, size.height * 0.075)
        return HStack(spacing: compact ? 12 : 36) {
            VStack(alignment: .leading, spacing: compact ? 8 : 20) {
                slideHeader(in: size)

                VStack(alignment: .leading, spacing: compact ? 5 : 12) {
                    ForEach(step.children.prefix(compact ? 4 : 6)) { item in
                        HStack(alignment: .top, spacing: compact ? 5 : 10) {
                            Circle()
                                .fill(accent)
                                .frame(width: compact ? 4 : 7, height: compact ? 4 : 7)
                                .padding(.top, compact ? 4 : 7)
                            ClozeStyledText.text(item.rawTitle, fallback: item.title, accent: accent)
                                .font(.system(size: compact ? 10 : 17, weight: .medium))
                                .foregroundStyle(theme.primaryText)
                                .lineLimit(2)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if let image = step.image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: compact ? 6 : 14, style: .continuous)
                                .strokeBorder(theme.cardBorder, lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(theme.isDark ? 0.32 : 0.10), radius: compact ? 4 : 18, y: compact ? 2 : 6)
                } else {
                    mapOverviewSlide(in: CGSize(width: size.width * 0.44, height: size.height * 0.72))
                        .clipShape(RoundedRectangle(cornerRadius: compact ? 6 : 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: compact ? 6 : 14, style: .continuous)
                                .strokeBorder(theme.cardBorder, lineWidth: 1)
                        }
                }
            }
            .frame(width: size.width * 0.42, height: size.height * 0.72)
        }
        .padding(.horizontal, padH)
        .padding(.vertical, padV)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Map Overview / Branch Zoom Slide

    private func mapOverviewSlide(in size: CGSize) -> some View {
        let camera = PitchCamera.forStep(
            step,
            viewport: size,
            overview: slideIndex == 0,
            focus: focusMode,
            mapBounds: scene.bounds
        )
        let activeTopics = spotlight ? step.visibleIDs : nil
        let emphasis = PitchEmphasis(active: activeTopics, scene: scene)
        return PitchStage(scene: scene, emphasis: emphasis, camera: camera)
            .frame(width: size.width, height: size.height)
    }
}

/// Intrinsic-width wrapping flow layout for Pitch Cover agenda chips so titles
/// flow naturally across lines instead of truncating inside narrow fixed columns.
private struct PitchAgendaFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 10
    var verticalSpacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var totalHeight: CGFloat = 0

        for subview in subviews {
            let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
            let size = subview.sizeThatFits(itemProposal)
            if rowWidth > 0 && rowWidth + horizontalSpacing + size.width > maxWidth {
                totalWidth = max(totalWidth, rowWidth)
                totalHeight += rowHeight + verticalSpacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth > 0 ? rowWidth + horizontalSpacing + size.width : size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: maxWidth.isFinite ? maxWidth : totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let maxItemWidth = max(1, bounds.width)
            let size = subview.sizeThatFits(ProposedViewSize(width: maxItemWidth, height: nil))
            let clampedWidth = min(size.width, maxItemWidth)
            if x > bounds.minX && x + clampedWidth > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
            x += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
