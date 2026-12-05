import SwiftUI
import AppKit
import MarginCore

// MARK: - MarginNote 4 Signature 3-Zone Card Drag-and-Drop Snap Geometry & Visual Indicator

/// Represents the exact MarginNote 4 spatial drop semantics when dragging a card onto another card:
/// - Drag onto **Left Zone** -> `mergeIntoCard` ("合并入目标卡片", amber slot highlight)
/// - Drag onto **Right Zone** -> `attachAsChild` ("挂为子卡片", accent right branch stub)
/// - Drag onto **Top Edge** -> `insertSiblingBefore` ("插入为上方同级卡片")
/// - Drag onto **Bottom Edge** -> `insertSiblingAfter` ("插入为下方同级卡片")
public enum MarginCardDropSnapZone: String, CaseIterable, Equatable, Sendable {
    case mergeIntoCard
    case attachAsChild
    case insertSiblingBefore
    case insertSiblingAfter

    public var badgeTitle: String {
        switch self {
        case .mergeIntoCard: return "合并卡片"
        case .attachAsChild: return "设为子卡"
        case .insertSiblingBefore: return "上方同级"
        case .insertSiblingAfter: return "下方同级"
        }
    }

    public var iconName: String {
        switch self {
        case .mergeIntoCard: return "rectangle.compress.vertical"
        case .attachAsChild: return "arrow.turn.down.right"
        case .insertSiblingBefore: return "arrow.up.to.line"
        case .insertSiblingAfter: return "arrow.down.to.line"
        }
    }

    /// Resolves which MarginNote drop zone a pointer (`localPoint` inside `cardSize`) hits.
    public static func resolve(localPoint: CGPoint, in cardSize: CGSize) -> MarginCardDropSnapZone {
        guard cardSize.width > 1, cardSize.height > 1 else { return .attachAsChild }
        let nx = max(0, min(1, localPoint.x / cardSize.width))
        let ny = max(0, min(1, localPoint.y / cardSize.height))

        if ny < 0.20 {
            return .insertSiblingBefore
        }
        if ny > 0.80 {
            return .insertSiblingAfter
        }
        if nx < 0.42 {
            return .mergeIntoCard
        }
        return .attachAsChild
    }
}

public struct MarginCardDropSnapIndicatorView: View {
    public let zone: MarginCardDropSnapZone
    public let cardSize: CGSize
    public let palette: MarginThemePalette
    public var cornerRadius: CGFloat

    public init(
        zone: MarginCardDropSnapZone,
        cardSize: CGSize,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.cardCornerRadius
    ) {
        self.zone = zone
        self.cardSize = cardSize
        self.palette = palette
        self.cornerRadius = cornerRadius
    }

    private var mergeAmberRGBA: MarginRGBA {
        palette.statusWarning
    }

    public var body: some View {
        let mergeColor = mergeAmberRGBA.color

        ZStack {
            switch zone {
            case .mergeIntoCard:
                HStack(spacing: 0) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: cornerRadius,
                        bottomLeadingRadius: cornerRadius,
                        bottomTrailingRadius: MarginTokens.Radius.micro,
                        topTrailingRadius: MarginTokens.Radius.micro,
                        style: .continuous
                    )
                    .fill(mergeAmberRGBA.withOpacity(palette.isDark ? 0.22 : 0.16).color)
                    .frame(width: max(36, cardSize.width * 0.42))
                    .overlay(
                        UnevenRoundedRectangle(
                            topLeadingRadius: cornerRadius,
                            bottomLeadingRadius: cornerRadius,
                            bottomTrailingRadius: MarginTokens.Radius.micro,
                            topTrailingRadius: MarginTokens.Radius.micro,
                            style: .continuous
                        )
                        .strokeBorder(mergeColor, lineWidth: MarginTokens.Stroke.selection)
                    )
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .topLeading) {
                    snapPillBadge(fillColor: mergeColor)
                        .offset(x: MarginTokens.Spacing.xs, y: -25)
                }

            case .attachAsChild:
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.accent.color, lineWidth: MarginTokens.Stroke.selection)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(palette.selectionFill.color)
                    )
                    .overlay(alignment: .trailing) {
                        HStack(spacing: 0) {
                            Rectangle()
                                .fill(palette.accent.color)
                                .frame(width: 16, height: MarginTokens.Stroke.selection)
                            Circle()
                                .fill(palette.accent.color)
                                .frame(width: 7, height: 7)
                        }
                        .offset(x: 21)
                    }
                    .overlay(alignment: .topTrailing) {
                        snapPillBadge(fillColor: palette.accent.color)
                            .offset(x: 16, y: -25)
                    }

            case .insertSiblingBefore:
                VStack(spacing: 0) {
                    siblingInsertionLine(color: palette.accent.color)
                        .offset(y: -6)
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .top) {
                    snapPillBadge(fillColor: palette.accent.color)
                        .offset(y: -27)
                }

            case .insertSiblingAfter:
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    siblingInsertionLine(color: palette.accent.color)
                        .offset(y: 6)
                }
                .overlay(alignment: .bottom) {
                    snapPillBadge(fillColor: palette.accent.color)
                        .offset(y: 27)
                }
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .allowsHitTesting(false)
        .animation(MarginMotion.microHover, value: zone)
    }

    private func siblingInsertionLine(color: Color) -> some View {
        HStack(spacing: 0) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(color)
                .frame(height: MarginTokens.Stroke.selection)
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
        }
    }

    @ViewBuilder
    private var snapZoneVectorGlyph: some View {
        switch zone {
        case .mergeIntoCard:
            MarginMN4Icon(.excerptMergeIntoCard, size: 15.0, lineWidth: 1.50)
        case .attachAsChild:
            MarginMN4Icon(.mindMapAddChild, size: 15.0, lineWidth: 1.50)
        case .insertSiblingBefore:
            MarginMN4Icon(.mindMapAddSibling, size: 15.0, lineWidth: 1.50)
                .scaleEffect(x: 1.0, y: -1.0)
        case .insertSiblingAfter:
            MarginMN4Icon(.mindMapAddSibling, size: 15.0, lineWidth: 1.50)
        }
    }

    private func snapPillBadge(fillColor: Color) -> some View {
        let foreground = zone == .mergeIntoCard ? palette.onWarningForeground : palette.onAccentForeground

        return HStack(spacing: MarginTokens.Spacing.xxs) {
            snapZoneVectorGlyph
            Text(zone.badgeTitle)
                .font(.system(size: 11.0, weight: .semibold))
        }
        .foregroundStyle(foreground.color)
        .padding(.horizontal, MarginTokens.Spacing.sm)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .fill(fillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    foreground.withOpacity(0.18).color,
                    lineWidth: MarginTokens.Stroke.hairline
                )
        )
        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
    }
}
