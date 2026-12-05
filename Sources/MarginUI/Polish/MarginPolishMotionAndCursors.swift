import SwiftUI
import AppKit
import MarginCore

// MARK: - 120Hz ProMotion Spring & Micro-Interaction Motion Tokens (Backed by MarginTokens.Motion)

public enum MarginMotion {
    /// Crisp hover highlight transition (zero lag at 120Hz).
    public static let microHover: Animation = MarginTokens.Motion.microHover

    /// Tactile button press/release spring.
    public static let tactilePress: Animation = MarginTokens.Motion.tactilePress

    /// Snappy segmented pill, tab bar, and color swatch selection spring.
    public static let snappySpring: Animation = MarginTokens.Motion.snappySpring

    /// Smooth drawer, inspector, omni-search, and split-pane transition spring.
    public static let panelSpring: Animation = MarginTokens.Motion.panelSpring

    /// Signature card fly-in and merge confirmation choreography.
    public static let cardChoreography: Animation = MarginTokens.Motion.cardChoreography

    /// Standard duration (seconds) for bidirectional PDF/MindMap pulse spotlight rings.
    public static let pulseRingDuration: TimeInterval = MarginTokens.Motion.pulseRingDuration

    /// Standard duration (seconds) for subtle MindMap node focus halo settling.
    public static let nodePulseHaloDuration: TimeInterval = MarginTokens.Motion.nodePulseHaloDuration

    /// Subtle MindMap node focus halo settling animation.
    public static let nodePulseHalo: Animation = MarginTokens.Motion.nodePulseHalo

    public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        MarginTokens.Motion.resolve(animation, reduceMotion: reduceMotion)
    }
}

// MARK: - Leak-Free AppKit Cursor Rect Modifiers (Zero NSCursor Stack Corruption)

public enum MarginResizeAxis: Sendable {
    case horizontal
    case vertical
}

public extension View {
    /// Applies a leak-free pointing-hand cursor on hover via AppKit cursor rects.
    func marginPointingHand(_ isEnabled: Bool = true) -> some View {
        mn4AppKitCursorShield(.pointingHand, enabled: isEnabled, priority: 10)
    }

    /// Applies a leak-free split-divider resize cursor (`resizeLeftRight` or `resizeUpDown`).
    func marginResizeCursor(_ axis: MarginResizeAxis, isEnabled: Bool = true) -> some View {
        mn4AppKitCursorShield(
            axis == .horizontal ? .resizeLeftRight : .resizeUpDown,
            enabled: isEnabled,
            priority: 10
        )
    }
}

// MARK: - Theme-Aware Tactile Toolbar & Capsule Button Style (6pt Hover Fill, Zero Boxy Hover Border)

public struct MarginTactileButtonStyle: ButtonStyle {
    public let palette: MarginThemePalette
    public var isSelected: Bool
    public var cornerRadius: CGFloat
    public var pressedScale: CGFloat

    public init(
        palette: MarginThemePalette,
        isSelected: Bool = false,
        cornerRadius: CGFloat = MarginTokens.toolbarButtonCornerRadius,
        pressedScale: CGFloat = 0.97
    ) {
        self.palette = palette
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        MarginTactileButtonBody(
            configuration: configuration,
            palette: palette,
            isSelected: isSelected,
            cornerRadius: cornerRadius,
            pressedScale: pressedScale
        )
    }

    private struct MarginTactileButtonBody: View {
        let configuration: Configuration
        let palette: MarginThemePalette
        let isSelected: Bool
        let cornerRadius: CGFloat
        let pressedScale: CGFloat

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false

        private var backgroundFill: Color {
            guard isEnabled else {
                return .clear
            }
            if isSelected {
                return palette.selectionFill.color
            }
            if configuration.isPressed {
                return palette.pressedFill.color
            }
            if isHovered {
                return palette.hoverFill.color
            }
            return .clear
        }

        private var borderStroke: Color {
            guard isEnabled, isSelected else {
                return .clear
            }
            return palette.accent.withOpacity(0.28).color
        }

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(backgroundFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderStroke, lineWidth: MarginTokens.Stroke.hairline)
                )
                .opacity(isEnabled ? 1.0 : 0.38)
                .scaleEffect((isEnabled && configuration.isPressed && !reduceMotion) ? pressedScale : 1.0)
                .animation(MarginMotion.resolve(MarginMotion.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .onHover { hovering in
                    isHovered = isEnabled ? hovering : false
                }
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled {
                        isHovered = false
                    }
                }
                .marginPointingHand(isEnabled)
        }
    }
}

// MARK: - Crisp Native macOS Keycap Shortcut Badge (Harmonized Across All 5 Themes Including Dark Gray #323232)

public struct MarginKbdBadgeView: View {
    public let keys: String
    public let palette: MarginThemePalette
    public var compact: Bool

    public init(_ keys: String, palette: MarginThemePalette, compact: Bool = false) {
        self.keys = keys
        self.palette = palette
        self.compact = compact
    }

    public var body: some View {
        Text(keys)
            .font(.system(size: compact ? 10.5 : 11.0, weight: .medium, design: .default))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, compact ? 5.5 : 6.5)
            .padding(.vertical, compact ? 2.0 : 2.5)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill(palette.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
            )
    }
}

// MARK: - 16-Color Highlight Swatch Dot Strip (Reusable Quick Picker Reusing MarginMN4SwatchDot)

public struct MarginColorSwatchStripView: View {
    public let selectedIndex: Int
    public let palette: MarginThemePalette
    public var dotSize: CGFloat
    public var indices: [Int]
    public var onDarkSurfaceOverride: Bool?
    public let onSelect: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredIndex: Int? = nil

    public init(
        selectedIndex: Int,
        palette: MarginThemePalette,
        dotSize: CGFloat = 16,
        indices: [Int] = Array(0..<16),
        onDarkSurfaceOverride: Bool? = nil,
        onSelect: @escaping (Int) -> Void
    ) {
        self.selectedIndex = selectedIndex
        self.palette = palette
        self.dotSize = dotSize
        self.indices = indices
        self.onDarkSurfaceOverride = onDarkSurfaceOverride
        self.onSelect = onSelect
    }

    public var body: some View {
        let darkSurface = onDarkSurfaceOverride ?? palette.isDark

        HStack(spacing: 5) {
            ForEach(indices, id: \.self) { idx in
                let swatch = MarginTokens.swatch(idx)
                let active = (selectedIndex == idx)
                let hovered = (hoveredIndex == idx)

                Button {
                    onSelect(idx)
                } label: {
                    MarginMN4SwatchDot(
                        colorIndex: idx,
                        size: dotSize,
                        isSelected: active,
                        onDarkSurface: darkSurface
                    )
                    .scaleEffect((hovered && !reduceMotion) ? 1.05 : 1.0)
                    .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: hovered)
                    .animation(MarginMotion.resolve(MarginMotion.snappySpring, reduceMotion: reduceMotion), value: active)
                }
                .buttonStyle(.plain)
                .help("\(swatch.name) (\(swatch.englishName))")
                .marginPointingHand()
                .onHover { h in
                    hoveredIndex = h ? idx : (hoveredIndex == idx ? nil : hoveredIndex)
                }
            }
        }
    }
}
