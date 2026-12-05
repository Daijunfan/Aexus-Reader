import SwiftUI
import AppKit

/// Gallery controls share workspace colors, while hover remains local to each
/// control so browsing does not rebuild the map thumbnails.
@MainActor
struct GalleryControlStyle: ButtonStyle {
    var prominent = false
    var selected = false
    var bordered = false
    var horizontalPadding: CGFloat = XmindTheme.Spacing.md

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
            return hovered && enabled ? XmindTheme.brandAccentHover : XmindTheme.brandAccent
        }
        if configuration.isPressed && enabled { return XmindTheme.pressedFill }
        if selected { return XmindTheme.selectionSurface }
        if hovered && enabled { return XmindTheme.hoverFill }
        return bordered ? XmindTheme.panel : .clear
    }

    var body: some View {
        configuration.label
            .font(XmindTheme.Typography.control)
            .foregroundStyle(prominent ? XmindTheme.onAccent : (selected ? XmindTheme.selection : XmindTheme.primaryText))
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: XmindTheme.Metrics.minimumHitTarget, minHeight: 30)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selected && hovered && enabled && !configuration.isPressed && !prominent
                                  ? XmindTheme.hoverFill : .clear)
                            .allowsHitTesting(false)
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(bordered && !prominent ? XmindTheme.border : .clear,
                                  lineWidth: XmindTheme.hairline(for: displayScale))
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
            .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: hovered)
            .animation(XmindMotion.animation(XmindMotion.press, reduceMotion: suppressMotion), value: configuration.isPressed)
            .animation(XmindMotion.animation(XmindMotion.hover, reduceMotion: suppressMotion), value: selected)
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
    let icon: XmindIcon.Name
    let title: String
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            XmindIcon(icon, size: XmindTheme.Metrics.opticalIcon)
        }
        .buttonStyle(GalleryControlStyle(selected: selected, horizontalPadding: XmindTheme.Spacing.xs))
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
            .fill(XmindTheme.separator)
            .frame(width: vertical ? XmindTheme.hairline(for: displayScale) : nil,
                   height: vertical ? nil : XmindTheme.hairline(for: displayScale))
            .accessibilityHidden(true)
    }
}
