import SwiftUI
import AppKit
import MarginCore

// MARK: - 1. MarginNote 4 Signature Recall / Emphasis Mask Mode Floating Status Pill

public struct MarginRecallModeFloatingPillView: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPillHovered: Bool = false
    @State private var isExitHovered: Bool = false

    @MainActor
    public init(store: MarginWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let palette = store.palette

        if store.recallMaskEnabled {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(.excerptRecallMask, size: 17.0, lineWidth: 1.50)
                    .foregroundStyle(palette.accent.color)

                Text("回忆模式")
                    .font(MarginTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)

                Text("点击遮罩揭晓")
                    .font(MarginTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)

                MarginKbdBadgeView("⇧Z", palette: palette, compact: true)

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: MarginTokens.Stroke.hairline, height: 14)

                Button {
                    withAnimation(MarginMotion.resolve(MarginMotion.snappySpring, reduceMotion: reduceMotion)) {
                        store.recallMaskEnabled = false
                    }
                    store.showToast("已关闭回忆模式")
                } label: {
                    Text("退出")
                        .font(MarginTokens.Typography.cardMeta)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .fill(isExitHovered ? palette.hoverFill.color : palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                                .strokeBorder(
                                    palette.cardBorder.color,
                                    lineWidth: MarginTokens.Stroke.hairline
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isExitHovered = hovering
                }
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isExitHovered)
                .marginPointingHand()
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(palette.cardElevatedBackground.color)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isPillHovered
                            ? palette.accent.withOpacity(0.55).color
                            : palette.cardBorder.color,
                        lineWidth: MarginTokens.Stroke.hairline
                    )
            )
            .mn4Shadow(MarginTokens.Elevation.floatingHUD(isDark: palette.isDark))
            .onHover { hovering in
                isPillHovered = hovering
            }
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isPillHovered)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - 2. Freeform MindMap Magnetic Alignment Guide Engine & 120Hz Vector Overlay

public struct MarginMagneticGuideLine: Identifiable, Equatable, Sendable {
    public enum Orientation: String, Sendable {
        case vertical
        case horizontal
    }

    public var id: String { "\(orientation.rawValue)-\(Int(position * 10))" }
    public let orientation: Orientation
    public let position: CGFloat
    public let spanStart: CGFloat
    public let spanEnd: CGFloat

    public init(orientation: Orientation, position: CGFloat, spanStart: CGFloat, spanEnd: CGFloat) {
        self.orientation = orientation
        self.position = position
        self.spanStart = min(spanStart, spanEnd)
        self.spanEnd = max(spanStart, spanEnd)
    }
}

public enum MarginMagneticSnapEngine {
    /// Computes snapped freeform card origin + active alignment guide lines in O(K) over visible candidate frames.
    public static func snapRect(
        _ movingRect: CGRect,
        against neighborRects: [CGRect],
        threshold: CGFloat = 6.0
    ) -> (snappedOrigin: CGPoint, guides: [MarginMagneticGuideLine]) {
        guard !neighborRects.isEmpty else {
            return (movingRect.origin, [])
        }

        var bestDX: CGFloat? = nil
        var bestVGuide: MarginMagneticGuideLine? = nil
        var bestDY: CGFloat? = nil
        var bestHGuide: MarginMagneticGuideLine? = nil

        let mAnchorsX: [(offset: CGFloat, val: CGFloat)] = [
            (0, movingRect.minX),
            (movingRect.width * 0.5, movingRect.midX),
            (movingRect.width, movingRect.maxX)
        ]
        let mAnchorsY: [(offset: CGFloat, val: CGFloat)] = [
            (0, movingRect.minY),
            (movingRect.height * 0.5, movingRect.midY),
            (movingRect.height, movingRect.maxY)
        ]

        for n in neighborRects {
            let nXs = [n.minX, n.midX, n.maxX]
            for m in mAnchorsX {
                for nx in nXs {
                    let delta = nx - m.val
                    if abs(delta) <= threshold && (bestDX == nil || abs(delta) < abs(bestDX!)) {
                        bestDX = delta
                        bestVGuide = MarginMagneticGuideLine(
                            orientation: .vertical,
                            position: nx,
                            spanStart: min(movingRect.minY, n.minY) - 18,
                            spanEnd: max(movingRect.maxY, n.maxY) + 18
                        )
                    }
                }
            }

            let nYs = [n.minY, n.midY, n.maxY]
            for m in mAnchorsY {
                for ny in nYs {
                    let delta = ny - m.val
                    if abs(delta) <= threshold && (bestDY == nil || abs(delta) < abs(bestDY!)) {
                        bestDY = delta
                        bestHGuide = MarginMagneticGuideLine(
                            orientation: .horizontal,
                            position: ny,
                            spanStart: min(movingRect.minX, n.minX) - 18,
                            spanEnd: max(movingRect.maxX, n.maxX) + 18
                        )
                    }
                }
            }
        }

        let snapped = CGPoint(
            x: movingRect.origin.x + (bestDX ?? 0),
            y: movingRect.origin.y + (bestDY ?? 0)
        )
        var guides: [MarginMagneticGuideLine] = []
        if let v = bestVGuide { guides.append(v) }
        if let h = bestHGuide { guides.append(h) }
        return (snapped, guides)
    }
}

public struct MarginMagneticAlignmentCanvas: View {
    public let guides: [MarginMagneticGuideLine]
    public let palette: MarginThemePalette

    public init(guides: [MarginMagneticGuideLine], palette: MarginThemePalette) {
        self.guides = guides
        self.palette = palette
    }

    public var body: some View {
        Canvas { context, _ in
            let strokeStyle = StrokeStyle(lineWidth: MarginTokens.Stroke.card, lineCap: .round, dash: [4.5, 3.5])
            let color = palette.accent.withOpacity(0.82).color

            for g in guides {
                var path = Path()
                switch g.orientation {
                case .vertical:
                    path.move(to: CGPoint(x: g.position, y: g.spanStart))
                    path.addLine(to: CGPoint(x: g.position, y: g.spanEnd))
                case .horizontal:
                    path.move(to: CGPoint(x: g.spanStart, y: g.position))
                    path.addLine(to: CGPoint(x: g.spanEnd, y: g.position))
                }
                context.stroke(path, with: .color(color), style: strokeStyle)
            }
        }
        .allowsHitTesting(false)
    }
}
