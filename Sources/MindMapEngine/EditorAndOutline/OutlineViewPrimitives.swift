import SwiftUI
import MarginCore

// MARK: - Self-Contained Inline Wrap Layout for Popover Tag Chips (Decoupled from Sibling Lanes)

struct OutlineWrapFlowLayout: Layout {
    var spacing: CGFloat = MarginTokens.Spacing.xs
    var lineSpacing: CGFloat = MarginTokens.Spacing.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowH: CGFloat = 0
        var usedMaxW: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.init(width: maxW, height: nil))
            if x > 0 && x + sz.width > maxW {
                usedMaxW = max(usedMaxW, x - spacing)
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        if x > 0 {
            usedMaxW = max(usedMaxW, x - spacing)
        }
        return CGSize(width: min(maxW, usedMaxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowH: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.init(width: maxW, height: nil))
            if x > bounds.minX && (x - bounds.minX) + sz.width > maxW {
                x = bounds.minX
                y += rowH + lineSpacing
                rowH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

// MARK: - Thin paper-content divider from the official Mac outline

struct MN4OutlineContentDivider: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            let y = size.height * 0.5
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: MarginTokens.Stroke.hairline, lineCap: .butt)
            )
        }
        .frame(height: MarginTokens.Stroke.hairline)
    }
}

// MARK: - Outline Vector Glyphs (`1.52pt` Uniform Optical Grid)

/// Small filled disclosure triangle observed in the official Mac outline.
struct MN4OutlineDisclosureChevron: View {
    let isExpanded: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            var chev = Path()
            if isExpanded {
                chev.move(to: CGPoint(x: w * 0.17, y: h * 0.34))
                chev.addLine(to: CGPoint(x: w * 0.50, y: h * 0.68))
                chev.addLine(to: CGPoint(x: w * 0.83, y: h * 0.34))
            } else {
                chev.move(to: CGPoint(x: w * 0.34, y: h * 0.17))
                chev.addLine(to: CGPoint(x: w * 0.68, y: h * 0.50))
                chev.addLine(to: CGPoint(x: w * 0.34, y: h * 0.83))
            }
            chev.closeSubpath()
            ctx.fill(chev, with: .color(color))
        }
        .frame(width: 11, height: 11)
        .animation(.easeOut(duration: 0.12), value: isExpanded)
    }
}

/// Authentic `indent_left@2x.png` / `indent_right@2x.png` (1.52pt uniform stroke)
struct MN4OutlineIndentVectorGlyph: View {
    let isOutdent: Bool
    var size: CGFloat = 15.5
    var lineWidth: CGFloat = 1.52

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var lines = Path()
            lines.move(to: CGPoint(x: w * 0.12, y: h * 0.18))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.18))
            lines.move(to: CGPoint(x: w * 0.48, y: h * 0.39))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.39))
            lines.move(to: CGPoint(x: w * 0.48, y: h * 0.61))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.61))
            lines.move(to: CGPoint(x: w * 0.12, y: h * 0.82))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.82))
            ctx.stroke(lines, with: .foreground, style: style)

            var arrow = Path()
            if isOutdent {
                arrow.move(to: CGPoint(x: w * 0.33, y: h * 0.35))
                arrow.addLine(to: CGPoint(x: w * 0.14, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.33, y: h * 0.65))
            } else {
                arrow.move(to: CGPoint(x: w * 0.14, y: h * 0.35))
                arrow.addLine(to: CGPoint(x: w * 0.33, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.14, y: h * 0.65))
            }
            ctx.stroke(arrow, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

/// Authentic `expandall@2x.png` / `collapseall@2x.png` (Left vertical arrows + Right 3 outline lines, 1.52pt stroke)
struct MN4OutlineExpandCollapseGlyph: View {
    let expandAll: Bool
    var size: CGFloat = 15.5
    var lineWidth: CGFloat = 1.52

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            var lines = Path()
            lines.move(to: CGPoint(x: w * 0.46, y: h * 0.22))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.22))
            lines.move(to: CGPoint(x: w * 0.54, y: h * 0.50))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.50))
            lines.move(to: CGPoint(x: w * 0.46, y: h * 0.78))
            lines.addLine(to: CGPoint(x: w * 0.88, y: h * 0.78))
            ctx.stroke(lines, with: .foreground, style: style)

            var arrows = Path()
            let ax = w * 0.23
            let wing = w * 0.11
            if expandAll {
                // Outward vertical double-arrow (`expandall@2x.png`)
                arrows.move(to: CGPoint(x: ax, y: h * 0.16))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.84))
                arrows.move(to: CGPoint(x: ax - wing, y: h * 0.28))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.15))
                arrows.addLine(to: CGPoint(x: ax + wing, y: h * 0.28))
                arrows.move(to: CGPoint(x: ax - wing, y: h * 0.72))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.85))
                arrows.addLine(to: CGPoint(x: ax + wing, y: h * 0.72))
            } else {
                // Inward converging vertical arrows (`collapseall@2x.png`)
                arrows.move(to: CGPoint(x: ax, y: h * 0.13))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.43))
                arrows.move(to: CGPoint(x: ax - wing, y: h * 0.31))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.43))
                arrows.addLine(to: CGPoint(x: ax + wing, y: h * 0.31))

                arrows.move(to: CGPoint(x: ax, y: h * 0.87))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.57))
                arrows.move(to: CGPoint(x: ax - wing, y: h * 0.69))
                arrows.addLine(to: CGPoint(x: ax, y: h * 0.57))
                arrows.addLine(to: CGPoint(x: ax + wing, y: h * 0.69))
            }
            ctx.stroke(arrows, with: .foreground, style: style)
        }
        .frame(width: size, height: size)
    }
}

/// Crisp Title-Only vs Full Digest density glyph (`1.52pt` stroke)
struct MN4OutlineDensityGlyph: View {
    let titleOnly: Bool
    var size: CGFloat = 15.5
    var lineWidth: CGFloat = 1.52

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            var p = Path()

            if titleOnly {
                for yf in [0.24, 0.50, 0.76] {
                    let dotR: CGFloat = 1.35
                    ctx.fill(Path(ellipseIn: CGRect(x: w * 0.16 - dotR, y: h * yf - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground)
                    p.move(to: CGPoint(x: w * 0.34, y: h * yf))
                    p.addLine(to: CGPoint(x: w * 0.86, y: h * yf))
                }
                ctx.stroke(p, with: .foreground, style: style)
            } else {
                // Primary headline + two indented excerpt digest lines
                let dotR: CGFloat = 1.4
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.16 - dotR, y: h * 0.24 - dotR, width: dotR * 2, height: dotR * 2)), with: .foreground)
                p.move(to: CGPoint(x: w * 0.34, y: h * 0.24))
                p.addLine(to: CGPoint(x: w * 0.88, y: h * 0.24))
                ctx.stroke(p, with: .foreground, style: style)

                var sub = Path()
                sub.move(to: CGPoint(x: w * 0.34, y: h * 0.50))
                sub.addLine(to: CGPoint(x: w * 0.84, y: h * 0.50))
                sub.move(to: CGPoint(x: w * 0.34, y: h * 0.74))
                sub.addLine(to: CGPoint(x: w * 0.70, y: h * 0.74))
                var subCtx = ctx
                subCtx.opacity = 0.74
                subCtx.stroke(sub, with: .foreground, style: StrokeStyle(lineWidth: lineWidth * 0.88, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

/// Crisp 4-dot swatch cluster glyph for opening the 16-color palette (`1.50pt` grid)
struct MN4OutlineMoreSwatchesGlyph: View {
    var size: CGFloat = 15

    var body: some View {
        Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let r = min(w, h) * 0.155
            let pts: [CGPoint] = [
                CGPoint(x: w * 0.32, y: h * 0.32),
                CGPoint(x: w * 0.68, y: h * 0.32),
                CGPoint(x: w * 0.32, y: h * 0.68),
                CGPoint(x: w * 0.68, y: h * 0.68)
            ]
            for pt in pts {
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                    with: .foreground,
                    style: StrokeStyle(lineWidth: 1.38)
                )
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Outline Toolbar Button (Uniform `MarginTokens.Radius.control` & `palette.hoverFill`)

struct MN4OutlineCustomButton<IconContent: View>: View {
    var label: String? = nil
    var isActive: Bool = false
    var isDisabled: Bool = false
    let palette: MarginThemePalette
    let tooltip: String
    let action: () -> Void
    @ViewBuilder let iconContent: () -> IconContent

    @State private var isHovered: Bool = false

    init(
        label: String? = nil,
        isActive: Bool = false,
        isDisabled: Bool = false,
        palette: MarginThemePalette,
        tooltip: String,
        action: @escaping () -> Void,
        @ViewBuilder iconContent: @escaping () -> IconContent
    ) {
        self.label = label
        self.isActive = isActive
        self.isDisabled = isDisabled
        self.palette = palette
        self.tooltip = tooltip
        self.action = action
        self.iconContent = iconContent
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.xxs) {
                iconContent()
                if let label {
                    Text(label)
                        .font(MarginTokens.Typography.subbarTitle)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(
                isDisabled
                    ? palette.mutedText.withOpacity(0.40).color
                    : (isActive ? palette.accent.color : (isHovered ? palette.primaryText.color : palette.secondaryText.color))
            )
            .padding(.horizontal, label == nil ? 0 : MarginTokens.Spacing.xs)
            .frame(minWidth: 28, minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(
                        isActive
                            ? palette.selectionFill.color
                            : (isHovered && !isDisabled ? palette.hoverFill.color : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .help(tooltip)
    }
}
