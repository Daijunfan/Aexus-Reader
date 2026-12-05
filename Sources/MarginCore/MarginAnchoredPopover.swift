import SwiftUI
import CoreGraphics

// MARK: - Unified Anchored Popover & Modal Scrim Primitive (Single Source of Truth)
// Shared across MarginCore, ReaderEngine, MindMapEngine, ReviewEngine, and MarginUI
// (including live overlays and HeadlessUISnapshotEngine) so every floating panel anchors
// cleanly to its subject/trigger without ever obscuring edited content or crossing panes.

public enum MarginPopoverEdge: String, CaseIterable, Sendable, Hashable {
    case top
    case bottom
    case leading
    case trailing

    public var opposite: MarginPopoverEdge {
        switch self {
        case .top: return .bottom
        case .bottom: return .top
        case .leading: return .trailing
        case .trailing: return .leading
        }
    }

    public var defaultFallbackOrder: [MarginPopoverEdge] {
        switch self {
        case .top: return [.bottom, .trailing, .leading]
        case .bottom: return [.top, .trailing, .leading]
        case .leading: return [.trailing, .top, .bottom]
        case .trailing: return [.leading, .top, .bottom]
        }
    }

    public var isVertical: Bool {
        self == .top || self == .bottom
    }
}

public struct MarginAnchoredPopoverPlacement: Equatable, Sendable {
    public let origin: CGPoint
    public let size: CGSize
    public let resolvedEdge: MarginPopoverEdge
    /// Offset from the bubble's leading (for top/bottom) or top (for leading/trailing) edge to the arrow tip.
    public let arrowOffset: CGFloat

    public var frame: CGRect { CGRect(origin: origin, size: size) }
    public var center: CGPoint { CGPoint(x: origin.x + size.width * 0.5, y: origin.y + size.height * 0.5) }

    public init(origin: CGPoint, size: CGSize, resolvedEdge: MarginPopoverEdge, arrowOffset: CGFloat) {
        self.origin = origin
        self.size = size
        self.resolvedEdge = resolvedEdge
        self.arrowOffset = arrowOffset
    }
}

public enum MarginAnchoredPopoverLayout {
    /// Resolves a non-overlapping placement for a floating popover of `contentSize` relative to `anchor`
    /// inside `containerBounds` (e.g., the owning reader or mind-map pane).
    ///
    /// Guarantees:
    /// - Tests `preferredEdge` first, then `fallbackOrder`.
    /// - Picks the first edge that fits cleanly inside the padded container with zero overlap against `anchor`.
    /// - When the container is tighter than ideal, selects the edge providing maximum free clearance.
    /// - Computes `arrowOffset` pointing directly at `anchor`'s midpoint along the resolved axis.
    public static func resolve(
        anchor: CGRect,
        contentSize: CGSize,
        containerBounds: CGRect,
        preferredEdge: MarginPopoverEdge = .top,
        fallbackOrder: [MarginPopoverEdge]? = nil,
        gap: CGFloat = MarginTokens.Popover.anchorGap,
        padding: CGFloat = MarginTokens.Popover.containerPadding,
        arrowEdgeMargin: CGFloat = MarginTokens.Popover.arrowEdgeMargin
    ) -> MarginAnchoredPopoverPlacement {
        let safeContainer = containerBounds.insetBy(
            dx: min(padding, max(0, (containerBounds.width - contentSize.width) * 0.5)),
            dy: min(padding, max(0, (containerBounds.height - contentSize.height) * 0.5))
        )
        let w = max(1, contentSize.width)
        let h = max(1, contentSize.height)
        let minX = safeContainer.minX
        let maxX = max(minX, safeContainer.maxX - w)
        let minY = safeContainer.minY
        let maxY = max(minY, safeContainer.maxY - h)

        let candidates: [MarginPopoverEdge] = [preferredEdge] + (fallbackOrder ?? preferredEdge.defaultFallbackOrder)
            .filter { $0 != preferredEdge }

        let expandedAnchor = anchor.insetBy(dx: -max(0, gap * 0.5), dy: -max(0, gap * 0.5))

        func clamped(_ v: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
            max(low, min(high, v))
        }

        func candidatePlacement(for edge: MarginPopoverEdge) -> (placement: MarginAnchoredPopoverPlacement, fitsCleanly: Bool, clearance: CGFloat) {
            let rawOrigin: CGPoint
            let available: CGFloat
            switch edge {
            case .top:
                available = anchor.minY - gap - safeContainer.minY
                rawOrigin = CGPoint(
                    x: clamped(anchor.midX - w * 0.5, low: minX, high: maxX),
                    y: anchor.minY - gap - h
                )
            case .bottom:
                available = safeContainer.maxY - (anchor.maxY + gap)
                rawOrigin = CGPoint(
                    x: clamped(anchor.midX - w * 0.5, low: minX, high: maxX),
                    y: anchor.maxY + gap
                )
            case .leading:
                available = anchor.minX - gap - safeContainer.minX
                rawOrigin = CGPoint(
                    x: anchor.minX - gap - w,
                    y: clamped(anchor.midY - h * 0.5, low: minY, high: maxY)
                )
            case .trailing:
                available = safeContainer.maxX - (anchor.maxX + gap)
                rawOrigin = CGPoint(
                    x: anchor.maxX + gap,
                    y: clamped(anchor.midY - h * 0.5, low: minY, high: maxY)
                )
            }

            let clampedOrigin = CGPoint(
                x: clamped(rawOrigin.x, low: minX, high: maxX),
                y: clamped(rawOrigin.y, low: minY, high: maxY)
            )
            let rect = CGRect(origin: clampedOrigin, size: CGSize(width: w, height: h))
            let required = edge.isVertical ? h : w
            let fitsContainer = available >= required - 0.5
            let nonOverlapping = !rect.intersects(expandedAnchor)
            let fitsCleanly = fitsContainer && nonOverlapping

            let overlapArea: CGFloat
            if rect.intersects(anchor) {
                let inter = rect.intersection(anchor)
                overlapArea = inter.width * inter.height
            } else {
                overlapArea = 0
            }
            let score = (nonOverlapping ? 1_000_000 : -overlapArea) + (available - required)

            let span = edge.isVertical ? w : h
            let targetCoord = edge.isVertical ? (anchor.midX - clampedOrigin.x) : (anchor.midY - clampedOrigin.y)
            let safeMargin = min(arrowEdgeMargin, span * 0.45)
            let arrowOffset = clamped(targetCoord, low: safeMargin, high: max(safeMargin, span - safeMargin))

            return (
                MarginAnchoredPopoverPlacement(
                    origin: clampedOrigin,
                    size: CGSize(width: w, height: h),
                    resolvedEdge: edge,
                    arrowOffset: arrowOffset
                ),
                fitsCleanly,
                score
            )
        }

        var best: (placement: MarginAnchoredPopoverPlacement, score: CGFloat)?
        for edge in candidates {
            let evaluated = candidatePlacement(for: edge)
            if evaluated.fitsCleanly {
                return evaluated.placement
            }
            if best == nil || evaluated.clearance > best!.score {
                best = (evaluated.placement, evaluated.clearance)
            }
        }
        return best!.placement
    }
}

// MARK: - Continuous Rounded Bubble Shape with Seam-Free Directional Arrow

/// Draws a unified rounded-rectangle popover silhouette with an integrated arrow tip on the
/// edge facing the anchor (`resolvedEdge.opposite`). Single continuous path ensures crisp
/// hairline borders with zero seam line between arrow and body.
public struct MarginAnchoredPopoverShape: Shape, Sendable {
    /// Edge where the popover sits relative to the anchor (e.g., `.top` puts the arrow on the bottom pointing down).
    public let placementEdge: MarginPopoverEdge
    public let arrowOffset: CGFloat
    public let cornerRadius: CGFloat
    public let arrowWidth: CGFloat
    public let arrowHeight: CGFloat
    public let showsArrow: Bool

    public init(
        placementEdge: MarginPopoverEdge,
        arrowOffset: CGFloat,
        cornerRadius: CGFloat = MarginTokens.Popover.cornerRadius,
        arrowWidth: CGFloat = MarginTokens.Popover.arrowWidth,
        arrowHeight: CGFloat = MarginTokens.Popover.arrowHeight,
        showsArrow: Bool = true
    ) {
        self.placementEdge = placementEdge
        self.arrowOffset = arrowOffset
        self.cornerRadius = cornerRadius
        self.arrowWidth = arrowWidth
        self.arrowHeight = arrowHeight
        self.showsArrow = showsArrow
    }

    public func path(in rect: CGRect) -> Path {
        guard showsArrow, arrowHeight > 0.5, arrowWidth > 1 else {
            return Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
        }

        let r = min(cornerRadius, min(rect.width, rect.height) * 0.45)
        let halfW = arrowWidth * 0.5
        let ah = arrowHeight
        let arrowEdge = placementEdge.opposite

        // Inset the bubble rectangle on the side hosting the arrow so total bounds stay within `rect`.
        let body = CGRect(
            x: rect.minX + (arrowEdge == .leading ? ah : 0),
            y: rect.minY + (arrowEdge == .top ? ah : 0),
            width: max(r * 2 + 2, rect.width - (arrowEdge.isVertical ? 0 : ah)),
            height: max(r * 2 + 2, rect.height - (arrowEdge.isVertical ? ah : 0))
        )

        func clampedTip(_ raw: CGFloat, min minVal: CGFloat, max maxVal: CGFloat) -> CGFloat {
            let lo = minVal + r + halfW
            let hi = maxVal - r - halfW
            if lo >= hi { return (minVal + maxVal) * 0.5 }
            return Swift.max(lo, Swift.min(hi, raw))
        }

        var p = Path()

        // Top-left corner start
        p.move(to: CGPoint(x: body.minX + r, y: body.minY))

        // Top edge (arrow points up when placementEdge == .bottom)
        if arrowEdge == .top {
            let tipX = clampedTip(body.minX + arrowOffset, min: body.minX, max: body.maxX)
            p.addLine(to: CGPoint(x: tipX - halfW, y: body.minY))
            p.addLine(to: CGPoint(x: tipX, y: rect.minY))
            p.addLine(to: CGPoint(x: tipX + halfW, y: body.minY))
        }
        p.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        p.addArc(
            center: CGPoint(x: body.maxX - r, y: body.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // Trailing edge (arrow points right when placementEdge == .leading)
        if arrowEdge == .trailing {
            let tipY = clampedTip(body.minY + arrowOffset, min: body.minY, max: body.maxY)
            p.addLine(to: CGPoint(x: body.maxX, y: tipY - halfW))
            p.addLine(to: CGPoint(x: rect.maxX, y: tipY))
            p.addLine(to: CGPoint(x: body.maxX, y: tipY + halfW))
        }
        p.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        p.addArc(
            center: CGPoint(x: body.maxX - r, y: body.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        // Bottom edge (arrow points down when placementEdge == .top)
        if arrowEdge == .bottom {
            let tipX = clampedTip(body.minX + arrowOffset, min: body.minX, max: body.maxX)
            p.addLine(to: CGPoint(x: tipX + halfW, y: body.maxY))
            p.addLine(to: CGPoint(x: tipX, y: rect.maxY))
            p.addLine(to: CGPoint(x: tipX - halfW, y: body.maxY))
        }
        p.addLine(to: CGPoint(x: body.minX + r, y: body.maxY))
        p.addArc(
            center: CGPoint(x: body.minX + r, y: body.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        // Leading edge (arrow points left when placementEdge == .trailing)
        if arrowEdge == .leading {
            let tipY = clampedTip(body.minY + arrowOffset, min: body.minY, max: body.maxY)
            p.addLine(to: CGPoint(x: body.minX, y: tipY + halfW))
            p.addLine(to: CGPoint(x: rect.minX, y: tipY))
            p.addLine(to: CGPoint(x: body.minX, y: tipY - halfW))
        }
        p.addLine(to: CGPoint(x: body.minX, y: body.minY + r))
        p.addArc(
            center: CGPoint(x: body.minX + r, y: body.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        p.closeSubpath()
        return p
    }
}

// MARK: - Shared Anchored Popover Bubble & Modal Scrim Views

@MainActor
public struct MarginAnchoredPopoverBubble<Content: View>: View {
    public let palette: MarginThemePalette
    public let placementEdge: MarginPopoverEdge
    public let arrowOffset: CGFloat
    public let cornerRadius: CGFloat
    public let showsArrow: Bool
    public let backgroundFill: Color?
    public let content: Content

    public init(
        palette: MarginThemePalette,
        placementEdge: MarginPopoverEdge,
        arrowOffset: CGFloat,
        cornerRadius: CGFloat = MarginTokens.Popover.cornerRadius,
        showsArrow: Bool = true,
        backgroundFill: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.palette = palette
        self.placementEdge = placementEdge
        self.arrowOffset = arrowOffset
        self.cornerRadius = cornerRadius
        self.showsArrow = showsArrow
        self.backgroundFill = backgroundFill
        self.content = content()
    }

    private var arrowEdge: MarginPopoverEdge { placementEdge.opposite }
    private var arrowInset: CGFloat { showsArrow ? MarginTokens.Popover.arrowHeight : 0 }

    public var body: some View {
        let shape = MarginAnchoredPopoverShape(
            placementEdge: placementEdge,
            arrowOffset: arrowOffset,
            cornerRadius: cornerRadius,
            showsArrow: showsArrow
        )
        let fillColor = backgroundFill ?? palette.floatingBarBackground.color
        let borderColor = palette.cardBorder.withOpacity(palette.isDark ? 0.72 : 0.65).color
        let spec = MarginTokens.Elevation.popover(isDark: palette.isDark)

        content
            .padding(.top, arrowEdge == .top ? arrowInset : 0)
            .padding(.bottom, arrowEdge == .bottom ? arrowInset : 0)
            .padding(.leading, arrowEdge == .leading ? arrowInset : 0)
            .padding(.trailing, arrowEdge == .trailing ? arrowInset : 0)
            .background(shape.fill(fillColor))
            .clipShape(shape)
            .overlay(
                shape.stroke(borderColor, lineWidth: MarginTokens.Stroke.hairline)
                    .allowsHitTesting(false)
            )
            .shadow(color: spec.color.color, radius: spec.radius, x: spec.x, y: spec.y)
    }
}

/// Canonical dimmed backdrop scrim for centered modal sheets and in-window dialogs.
@MainActor
public struct MarginModalSheetScrim: View {
    public let isDark: Bool
    public var onDismiss: (() -> Void)?

    public init(isDark: Bool, onDismiss: (() -> Void)? = nil) {
        self.isDark = isDark
        self.onDismiss = onDismiss
    }

    public var body: some View {
        MarginTokens.Elevation.modalScrim(isDark: isDark).color
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                onDismiss?()
            }
    }
}
