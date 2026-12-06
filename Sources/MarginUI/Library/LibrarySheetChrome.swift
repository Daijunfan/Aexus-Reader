import SwiftUI
import MarginCore

// Shared production chrome for library sheets and their extracted controls.
extension View {
    func mn4ModalSheetSurface(palette: MarginThemePalette, width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.modal, style: .continuous)
        return self
            .padding(MarginTokens.Spacing.xl)
            .frame(width: width)
            .background(shape.fill(palette.cardElevatedBackground.color))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.35).color,
                    lineWidth: MarginTokens.Stroke.hairline
                )
            )
            .mn4Shadow(MarginTokens.Elevation.popover(isDark: palette.isDark))
            .tint(palette.accent.color)
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .presentationBackground(.clear)
    }

    func mn4DialogInsetSurface(
        palette: MarginThemePalette,
        isFocused: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
        return self
            .background(shape.fill(palette.cardBackground.color))
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    isFocused ? palette.accent.color : palette.cardBorder.color,
                    lineWidth: isFocused ? MarginTokens.Stroke.card : MarginTokens.Stroke.hairline
                )
            )
    }

    func mn4DialogFieldSurface(palette: MarginThemePalette, isFocused: Bool) -> some View {
        self
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: MarginTokens.libraryControlHeight)
            .mn4DialogInsetSurface(palette: palette, isFocused: isFocused)
    }
}

enum MN4LibraryDialogButtonRole {
    case secondary
    case primary
    case destructive
}

struct MN4LibraryDialogButtonStyle: ButtonStyle {
    let palette: MarginThemePalette
    var role: MN4LibraryDialogButtonRole = .secondary
    var height: CGFloat = MarginTokens.libraryControlHeight
    var horizontalPadding: CGFloat = MarginTokens.Spacing.md + MarginTokens.Spacing.xxs

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            palette: palette,
            role: role,
            height: height,
            horizontalPadding: horizontalPadding
        )
    }

    private struct BodyView: View {
        let configuration: Configuration
        let palette: MarginThemePalette
        let role: MN4LibraryDialogButtonRole
        let height: CGFloat
        let horizontalPadding: CGFloat

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered: Bool = false

        private var isFilled: Bool {
            isEnabled && (role == .primary || role == .destructive)
        }

        private var foreground: Color {
            guard isEnabled else {
                return palette.isDark
                    ? palette.secondaryText.withOpacity(0.84).color
                    : palette.mutedText.color
            }
            switch role {
            case .primary, .destructive:
                return palette.onAccentForeground.color
            case .secondary:
                return palette.primaryText.color
            }
        }

        private var baseFill: Color {
            guard isEnabled else {
                return palette.isDark
                    ? palette.subtleSurface.withOpacity(0.88).color
                    : palette.subtleSurface.color
            }
            switch role {
            case .primary:
                return palette.accent.color
            case .destructive:
                return palette.statusDanger.color
            case .secondary:
                if configuration.isPressed { return palette.pressedFill.color }
                if isHovered { return palette.hoverFill.color }
                return palette.subtleSurface.color
            }
        }

        private var overlayTint: Color {
            guard isFilled else { return .clear }
            if configuration.isPressed { return Color.black.opacity(0.14) }
            if isHovered { return Color.white.opacity(0.10) }
            return .clear
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
            configuration.label
                .font(MarginTokens.Typography.toolbarItem(selected: role != .secondary))
                .foregroundStyle(foreground)
                .padding(.horizontal, horizontalPadding)
                .frame(height: height)
                .background(
                    shape
                        .fill(baseFill)
                        .overlay(shape.fill(overlayTint))
                )
                .overlay(
                    shape.strokeBorder(
                        isFilled
                            ? Color.clear
                            : (isEnabled
                                ? (isHovered ? palette.secondaryText.withOpacity(0.36).color : palette.cardBorder.color)
                                : (palette.isDark ? palette.secondaryText.withOpacity(0.34).color : palette.cardBorder.color)),
                        lineWidth: MarginTokens.Stroke.hairline
                    )
                )
                .opacity(isEnabled ? 1.0 : (palette.isDark ? 0.84 : 0.68))
                .scaleEffect((isEnabled && configuration.isPressed && !reduceMotion) ? 0.975 : 1.0)
                .animation(MarginMotion.resolve(MarginMotion.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
                .contentShape(shape)
                .onHover { hovering in
                    isHovered = isEnabled ? hovering : false
                }
                .onChange(of: isEnabled) { _, enabled in
                    if !enabled { isHovered = false }
                }
                .marginPointingHand(isEnabled)
        }
    }
}

struct MN4DialogActionButtons: View {
    var cancelTitle: String = "取消"
    let confirmTitle: String
    let theme: MN4LibraryTheme
    var isConfirmEnabled: Bool = true
    var usesDefaultActionShortcut: Bool = true
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var palette: MarginThemePalette { theme.palette }

    var body: some View {
        HStack(spacing: MarginTokens.Spacing.sm) {
            Spacer()
            Button(cancelTitle, action: onCancel)
                .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .secondary))
                .keyboardShortcut(.cancelAction)
            Button(confirmTitle) {
                guard isConfirmEnabled else { return }
                onConfirm()
            }
            .buttonStyle(MN4LibraryDialogButtonStyle(palette: palette, role: .primary))
            .disabled(!isConfirmEnabled)
            .keyboardShortcut(usesDefaultActionShortcut ? KeyboardShortcut.defaultAction : nil)
        }
    }
}

struct LibraryDocumentSelectionRow: View {
    let document: MarginDocument
    let isSelected: Bool
    let palette: MarginThemePalette
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: MarginTokens.Spacing.sm) {
                MarginMN4Icon(
                    isSelected ? .selectionCircleOn : .selectionCircleOff,
                    size: 16,
                    lineWidth: 1.55
                )
                .foregroundStyle(isSelected ? palette.selectionCheckBlue.color : palette.mutedText.color)
                MarginMN4Icon(.libraryDocuments, size: 15, lineWidth: 1.5)
                    .foregroundStyle(palette.secondaryText.color)
                Text(document.title)
                    .font(MarginTokens.Typography.shelfItemTitle)
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                Spacer()
                Text(document.pageCount > 0 ? "\(document.pageCount) \(document.format == .epub ? "章" : "页")" : (document.format == .epub ? "章数待解析" : "页数待解析"))
                    .font(MarginTokens.Typography.shelfItemMeta)
                    .foregroundStyle(palette.mutedText.color)
            }
            .padding(.horizontal, MarginTokens.Spacing.md)
            .frame(height: 32)
            .background(
                isSelected
                    ? palette.sidebarSelectionPill.withOpacity(0.65).color
                    : (isHovered ? palette.hoverFill.color : Color.clear)
            )
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.divider.withOpacity(0.55).color)
                    .frame(height: MarginTokens.Stroke.hairline)
            }
            .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .workspacePointingHand()
        .help(document.title)
        .accessibilityLabel(document.title)
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }
}

struct LibrarySheetSelectionPill: View {
    let title: String
    let isSelected: Bool
    let palette: MarginThemePalette
    var expands: Bool = false
    var height: CGFloat = 24
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? MarginTokens.Typography.sectionHeader : MarginTokens.Typography.caption)
                .foregroundStyle(isSelected ? palette.accent.color : (isHovered ? palette.primaryText.color : palette.secondaryText.color))
                .lineLimit(1)
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(maxWidth: expands ? .infinity : nil)
                .frame(height: height)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(isSelected ? palette.sidebarSelectionPill.color : (isHovered ? palette.hoverFill.color : palette.subtleSurface.color))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(
                            isSelected ? palette.accent.withOpacity(0.36).color : (isHovered ? palette.secondaryText.withOpacity(0.32).color : palette.cardBorder.withOpacity(0.55).color),
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                )
                .animation(MarginMotion.resolve(MarginMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .workspacePointingHand()
        .accessibilityValue(isSelected ? "已选择" : "未选择")
    }
}
