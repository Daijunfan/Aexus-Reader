import SwiftUI
import AppKit
import AexusCore

// MARK: - 1. Aexus Reader Recall / Emphasis Mask Mode Floating Status Pill

public struct AexusRecallModeFloatingPillView: View {
    @ObservedObject public var store: AexusWorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPillHovered: Bool = false
    @State private var isExitHovered: Bool = false

    @MainActor
    public init(store: AexusWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let palette = store.palette

        if store.recallMaskEnabled {
            HStack(spacing: AexusTokens.Spacing.sm) {
                ReaderIcon(.excerptRecallMask, size: 17.0, lineWidth: 1.50)
                    .foregroundStyle(palette.accent.color)

                Text("回忆模式")
                    .font(AexusTokens.Typography.cardTitle)
                    .foregroundStyle(palette.primaryText.color)

                Text("点击遮罩揭晓")
                    .font(AexusTokens.Typography.caption)
                    .foregroundStyle(palette.secondaryText.color)

                AexusKbdBadgeView("⇧Z", palette: palette, compact: true)

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(width: AexusTokens.Stroke.hairline, height: 14)

                Button {
                    withAnimation(AexusMotion.resolve(AexusMotion.snappySpring, reduceMotion: reduceMotion)) {
                        store.recallMaskEnabled = false
                    }
                    store.showToast("已关闭回忆模式")
                } label: {
                    Text("退出")
                        .font(AexusTokens.Typography.cardMeta)
                        .foregroundStyle(palette.primaryText.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                                .fill(isExitHovered ? palette.hoverFill.color : palette.subtleSurface.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AexusTokens.Radius.micro, style: .continuous)
                                .strokeBorder(
                                    palette.cardBorder.color,
                                    lineWidth: AexusTokens.Stroke.hairline
                                )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isExitHovered = hovering
                }
                .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isExitHovered)
                .marginPointingHand()
            }
            .padding(.horizontal, AexusTokens.Spacing.md)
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
                        lineWidth: AexusTokens.Stroke.hairline
                    )
            )
            .readerShadow(AexusTokens.Elevation.floatingHUD(isDark: palette.isDark))
            .onHover { hovering in
                isPillHovered = hovering
            }
            .animation(AexusMotion.resolve(AexusMotion.microHover, reduceMotion: reduceMotion), value: isPillHovered)
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - 2. Freeform MindMap Magnetic Alignment Guide Engine & 120Hz Vector Overlay

public struct AexusMagneticGuideLine: Identifiable, Equatable, Sendable {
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

public enum AexusMagneticSnapEngine {
    /// Computes snapped freeform card origin + active alignment guide lines in O(K) over visible candidate frames.
    public static func snapRect(
        _ movingRect: CGRect,
        against neighborRects: [CGRect],
        threshold: CGFloat = 6.0
    ) -> (snappedOrigin: CGPoint, guides: [AexusMagneticGuideLine]) {
        guard !neighborRects.isEmpty else {
            return (movingRect.origin, [])
        }

        var bestDX: CGFloat? = nil
        var bestVGuide: AexusMagneticGuideLine? = nil
        var bestDY: CGFloat? = nil
        var bestHGuide: AexusMagneticGuideLine? = nil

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
                        bestVGuide = AexusMagneticGuideLine(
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
                        bestHGuide = AexusMagneticGuideLine(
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
        var guides: [AexusMagneticGuideLine] = []
        if let v = bestVGuide { guides.append(v) }
        if let h = bestHGuide { guides.append(h) }
        return (snapped, guides)
    }
}

public struct AexusMagneticAlignmentCanvas: View {
    public let guides: [AexusMagneticGuideLine]
    public let palette: AexusThemePalette

    public init(guides: [AexusMagneticGuideLine], palette: AexusThemePalette) {
        self.guides = guides
        self.palette = palette
    }

    public var body: some View {
        Canvas { context, _ in
            let strokeStyle = StrokeStyle(lineWidth: AexusTokens.Stroke.card, lineCap: .round, dash: [4.5, 3.5])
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
