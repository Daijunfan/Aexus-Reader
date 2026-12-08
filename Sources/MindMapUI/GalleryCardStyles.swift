import SwiftUI
import AppKit

/// Hover belongs to the individual row, never to the catalog or preview cache.
@MainActor
struct GallerySidebarRow: View {
    let title: String
    let icon: MindMapIcon.Name
    let count: Int?
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    init(title: String, icon: MindMapIcon.Name, count: Int? = nil,
         selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.count = count
        self.selected = selected
        self.action = action
    }

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(icon, size: 18)
                    .foregroundStyle(MindMapTheme.primaryText)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: MindMapTheme.Spacing.xxs)
                if let count {
                    Text("\(count)")
                        .font(MindMapTheme.Typography.caption.monospacedDigit())
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize()
                }
            }
            .foregroundStyle(MindMapTheme.primaryText)
            .padding(.horizontal, MindMapTheme.Spacing.md)
            .frame(minHeight: 34)
            .background(selected ? MindMapTheme.pressedFill : hovered && enabled ? MindMapTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        }
        .buttonStyle(MindMapPressStyle())
        .onHover { hovered = $0 && enabled }
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .onDisappear { hovered = false }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion), value: selected)
        .accessibilityLabel(title)
        .accessibilityValue(count.map { "\($0) items" } ?? "")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Reusing the same label keeps the card's map independent of hover animation.
@MainActor
struct GalleryCardStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        GalleryCardSurface(configuration: configuration, selected: selected)
    }
}

@MainActor
private struct GalleryCardSurface: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    init(configuration: ButtonStyleConfiguration, selected: Bool) {
        self.configuration = configuration
        self.selected = selected
    }

    private var quietMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous)
        configuration.label
            .background(MindMapTheme.panel)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(selected ? MindMapTheme.selection : MindMapTheme.border,
                                   lineWidth: selected ? MindMapTheme.Stroke.selection : MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .shadow(color: hovered && enabled ? MindMapTheme.shadow : .clear,
                    radius: MindMapTheme.Shadow.radius, y: MindMapTheme.Shadow.y)
            .offset(y: hovered && enabled && !quietMotion ? -2 : 0)
            .opacity(enabled ? (configuration.isPressed ? 0.92 : 1) : 0.45)
            .contentShape(shape)
            .onHover { hovered = $0 && enabled }
            .onChange(of: enabled) { _, value in if !value { hovered = false } }
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: quietMotion), value: hovered)
            .animation(MindMapMotion.animation(MindMapMotion.press, reduceMotion: quietMotion), value: configuration.isPressed)
            .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: quietMotion), value: selected)
            .transaction { transaction in
                if quietMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}
