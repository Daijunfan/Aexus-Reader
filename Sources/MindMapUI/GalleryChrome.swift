import SwiftUI
import AppKit

/// Gallery controls share workspace colors, while hover remains local to each
/// control so browsing does not rebuild the map thumbnails.
@MainActor
struct GalleryControlStyle: ButtonStyle {
    var prominent = false
    var selected = false
    var bordered = false
    var horizontalPadding: CGFloat = MindMapTheme.Spacing.md

    func makeBody(configuration: Configuration) -> some View {
        GalleryControlSurface(configuration: configuration, prominent: prominent,
                              selected: selected, bordered: bordered,
                              horizontalPadding: horizontalPadding)
    }
}

@MainActor
private struct GalleryControlSurface: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let selected: Bool
    let bordered: Bool
    let horizontalPadding: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var suppressMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    private var fill: Color {
        if prominent {
            return hovered && enabled ? MindMapTheme.brandAccentHover : MindMapTheme.brandAccent
        }
        if configuration.isPressed && enabled { return MindMapTheme.pressedFill }
        if selected { return MindMapTheme.selectionSurface }
        if hovered && enabled { return MindMapTheme.hoverFill }
        return bordered ? MindMapTheme.panel : .clear
    }

    var body: some View {
        configuration.label
            .font(MindMapTheme.Typography.control)
            .foregroundStyle(prominent ? MindMapTheme.onAccent : (selected ? MindMapTheme.selection : MindMapTheme.primaryText))
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: MindMapTheme.Metrics.minimumHitTarget, minHeight: 30)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected && hovered && enabled && !configuration.isPressed && !prominent
                                  ? MindMapTheme.hoverFill : .clear)
                            .allowsHitTesting(false)
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(bordered && !prominent ? MindMapTheme.border : .clear,
                                  lineWidth: MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.42)
            .scaleEffect(configuration.isPressed && enabled && !suppressMotion ? 0.98 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onHover { hovered = $0 && enabled }
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: suppressMotion), value: hovered)
            .animation(MindMapMotion.animation(MindMapMotion.press, reduceMotion: suppressMotion), value: configuration.isPressed)
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: suppressMotion), value: selected)
            .transaction { transaction in
                if suppressMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

@MainActor
struct GalleryIconButton: View {
    let icon: MindMapIcon.Name
    let title: String
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            MindMapIcon(icon, size: MindMapTheme.Metrics.opticalIcon)
        }
        .buttonStyle(GalleryControlStyle(selected: selected, horizontalPadding: MindMapTheme.Spacing.xs))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One physical pixel on both standard and Retina displays.
@MainActor
struct GalleryHairline: View {
    var vertical = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(MindMapTheme.separator)
            .frame(width: vertical ? MindMapTheme.hairline(for: displayScale) : nil,
                   height: vertical ? nil : MindMapTheme.hairline(for: displayScale))
            .accessibilityHidden(true)
    }
}
