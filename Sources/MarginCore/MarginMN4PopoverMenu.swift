import SwiftUI
import AppKit

// MARK: - 1:1 MarginNote 4 Custom Popover Menu & Picker Primitives (Zero Native NSMenu / NSPopUpButton)

public struct MN4PopoverMenuItem: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let shortcut: String?
    public let iconKind: MarginMN4IconKind?
    public let systemImage: String?
    public let assetName: String?
    public let swatchHex: String?
    public let isSelected: Bool
    public let isDestructive: Bool
    public let isToggle: Bool
    public let isDisabled: Bool
    public let children: [MN4PopoverMenuSection]?
    public let accessibilityIdentifier: String?
    public let action: (() -> Void)?

    public init(
        id: String? = nil,
        title: String,
        subtitle: String? = nil,
        shortcut: String? = nil,
        iconKind: MarginMN4IconKind? = nil,
        systemImage: String? = nil,
        assetName: String? = nil,
        swatchHex: String? = nil,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        isToggle: Bool = false,
        isDisabled: Bool = false,
        children: [MN4PopoverMenuSection]? = nil,
        accessibilityIdentifier: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.id = id ?? "\(title)-\(subtitle ?? "")-\(shortcut ?? "")"
        self.title = title
        self.subtitle = subtitle
        self.shortcut = shortcut
        self.iconKind = iconKind
        self.systemImage = systemImage
        self.assetName = assetName
        self.swatchHex = swatchHex
        self.isSelected = isSelected
        self.isDestructive = isDestructive
        self.isToggle = isToggle
        self.isDisabled = isDisabled
        self.children = children
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }
}

public struct MN4PopoverMenuSection: Identifiable {
    public let id: String
    public let title: String?
    public let items: [MN4PopoverMenuItem]

    public init(
        id: String? = nil,
        title: String? = nil,
        items: [MN4PopoverMenuItem]
    ) {
        self.id = id ?? (title ?? UUID().uuidString)
        self.title = title
        self.items = items
    }
}

@MainActor
public struct MN4CustomPopoverMenuPanel: View {
    public let sections: [MN4PopoverMenuSection]
    public let palette: MarginThemePalette
    public var minWidth: CGFloat
    public var maxWidth: CGFloat
    public var maxHeight: CGFloat
    public let onDismiss: () -> Void

    @State private var submenuPath: [String] = []
    @State private var hoveredItemID: String? = nil

    public init(
        sections: [MN4PopoverMenuSection],
        palette: MarginThemePalette,
        minWidth: CGFloat = 196,
        maxWidth: CGFloat = 290,
        maxHeight: CGFloat = 460,
        onDismiss: @escaping () -> Void
    ) {
        self.sections = sections
        self.palette = palette
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.onDismiss = onDismiss
    }

    private var resolvedSubmenu: (title: String, sections: [MN4PopoverMenuSection])? {
        guard !submenuPath.isEmpty else { return nil }
        var currentSections = sections
        var currentTitle = ""
        for itemID in submenuPath {
            var matched: MN4PopoverMenuItem?
            for sec in currentSections {
                if let found = sec.items.first(where: { $0.id == itemID }) {
                    matched = found
                    break
                }
            }
            guard let item = matched, let kids = item.children, !kids.isEmpty else {
                return currentTitle.isEmpty ? nil : (currentTitle, currentSections)
            }
            currentTitle = item.title
            currentSections = kids
        }
        return (currentTitle, currentSections)
    }

    private var activeSections: [MN4PopoverMenuSection] {
        resolvedSubmenu?.sections ?? sections
    }

    private var nonEmptySections: [MN4PopoverMenuSection] {
        activeSections.filter { !$0.items.isEmpty }
    }

    public var body: some View {
        let menuBody = VStack(alignment: .leading, spacing: 2) {
            if let current = resolvedSubmenu {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        _ = submenuPath.popLast()
                        hoveredItemID = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        MarginMN4Icon(.chevronLeft, size: 11, lineWidth: 1.5)
                            .foregroundStyle(palette.secondaryText.color)
                        Text(current.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.primaryText.color)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mn4AppKitCursorShield(.pointingHand, enabled: true, priority: 10)

                Rectangle()
                    .fill(palette.divider.color)
                    .frame(height: MarginTokens.Stroke.hairline)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
            }

            ForEach(Array(nonEmptySections.enumerated()), id: \.element.id) { sectionIndex, section in
                if sectionIndex > 0 {
                    Rectangle()
                        .fill(palette.divider.color)
                        .frame(height: MarginTokens.Stroke.hairline)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }

                if let title = section.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.mutedText.color)
                        .padding(.horizontal, 10)
                        .padding(.top, sectionIndex == 0 ? 2 : 3)
                        .padding(.bottom, 2)
                }

                let sectionHasIcons = section.items.contains {
                    $0.swatchHex != nil || $0.iconKind != nil || $0.systemImage != nil || $0.assetName != nil
                }
                ForEach(section.items) { item in
                    menuRow(item, reserveIconSlot: sectionHasIcons)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 5)
        .frame(minWidth: minWidth, maxWidth: maxWidth, alignment: .leading)

        ViewThatFits(in: .vertical) {
            menuBody
            ScrollView(.vertical, showsIndicators: true) {
                menuBody
            }
            .frame(height: maxHeight)
        }
        .frame(maxHeight: maxHeight)
        .background(palette.cardElevatedBackground.color)
        .presentationBackground(palette.cardElevatedBackground.color)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .tint(palette.accent.color)
        .mn4AppKitCursorShield(.arrow, enabled: true, priority: 0)
        .onExitCommand { onDismiss() }
    }

    private func menuRow(_ item: MN4PopoverMenuItem, reserveIconSlot: Bool) -> some View {
        let isHovered = !item.isDisabled && hoveredItemID == item.id
        let hasSubmenu = (item.children?.isEmpty == false)
        let foreground: Color = {
            if item.isDisabled {
                return palette.mutedText.color
            }
            if item.isDestructive {
                return palette.statusDanger.color
            }
            if item.isSelected && !item.isToggle {
                return palette.accent.color
            }
            return palette.primaryText.color
        }()

        return Button {
            guard !item.isDisabled else { return }
            if let children = item.children, !children.isEmpty {
                withAnimation(.easeOut(duration: 0.14)) {
                    submenuPath.append(item.id)
                    hoveredItemID = nil
                }
                return
            }
            let action = item.action
            if !item.isToggle {
                onDismiss()
            }
            action?()
        } label: {
            HStack(spacing: 8) {
                rowLeadingIcon(item, reserveIconSlot: reserveIconSlot)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 12.5, weight: (item.isSelected && !item.isToggle) ? .medium : .regular))
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.mutedText.color)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 10)

                if let shortcut = item.shortcut, !shortcut.isEmpty {
                    Text(shortcut)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.mutedText.color)
                }

                if item.isToggle {
                    toggleSwitch(isOn: item.isSelected, isDisabled: item.isDisabled)
                } else if hasSubmenu {
                    MarginMN4Icon(.chevronRight, size: 10, lineWidth: 1.4)
                        .foregroundStyle(palette.secondaryText.color)
                } else if item.isSelected {
                    MarginMN4Icon(.checkmark, size: 12, lineWidth: 1.7)
                        .foregroundStyle(palette.accent.color)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(minHeight: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered ? palette.hoverFill.color : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.55 : 1.0)
        .onHover { hovering in
            if hovering && !item.isDisabled {
                hoveredItemID = item.id
            } else if hoveredItemID == item.id {
                hoveredItemID = nil
            }
        }
        .mn4AppKitCursorShield(.pointingHand, enabled: !item.isDisabled, priority: 10)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.isToggle ? (item.isSelected ? "开启" : "关闭") : (item.isSelected ? "已选择" : ""))
        .accessibilityIdentifier(item.accessibilityIdentifier ?? "")
    }

    @ViewBuilder
    private func rowLeadingIcon(_ item: MN4PopoverMenuItem, reserveIconSlot: Bool) -> some View {
        let iconTint: Color = {
            if item.isDestructive { return palette.statusDanger.color }
            if item.isSelected && !item.isToggle { return palette.accent.color }
            return palette.secondaryText.color
        }()
        if let hex = item.swatchHex, let swatchColor = Self.swatchColor(from: hex) {
            Circle()
                .fill(swatchColor)
                .overlay(
                    Circle()
                        .strokeBorder(
                            Color.primary.opacity(palette.isDark ? 0.28 : 0.18),
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                )
                .frame(width: 10, height: 10)
                .frame(width: 16, height: 16)
        } else if let asset = item.assetName, let img = MarginMN4NativeAssets.image(named: asset) {
            Image(nsImage: img)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 15, height: 15)
                .foregroundStyle(iconTint)
                .frame(width: 16, height: 16)
        } else if let kind = item.iconKind {
            MarginMN4Icon(kind, size: 15, lineWidth: 1.45)
                .foregroundStyle(iconTint)
                .frame(width: 16, height: 16)
        } else if let sys = item.systemImage {
            Image(systemName: sys)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(iconTint)
                .frame(width: 16, height: 16)
        } else if reserveIconSlot {
            Color.clear.frame(width: 16, height: 16)
        }
    }

    private static func swatchColor(from hex: String) -> Color? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    private func toggleSwitch(isOn: Bool, isDisabled: Bool) -> some View {
        let thumbFill: Color = palette.isDark ? palette.primaryText.color : palette.segmentedActiveThumb.color
        return ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isOn ? palette.accent.color : palette.segmentedTrack.color)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isOn ? Color.clear : (isDisabled ? palette.secondaryText.withOpacity(0.45).color : palette.cardBorder.color),
                            lineWidth: MarginTokens.Stroke.hairline
                        )
                )
                .frame(width: 28, height: 16)
            Circle()
                .fill(thumbFill)
                .frame(width: 12, height: 12)
                .padding(.horizontal, 2)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Clickable MN4 Custom Popover Button (Replaces SwiftUI.Menu)

@MainActor
public struct MN4CustomPopoverButton<Label: View>: View {
    public let palette: MarginThemePalette
    public var arrowEdge: Edge
    public var minWidth: CGFloat
    public var maxWidth: CGFloat
    public var maxHeight: CGFloat
    public var isDisabled: Bool
    public var controlID: String?
    public var controlLabel: String?
    public let sectionsProvider: () -> [MN4PopoverMenuSection]
    public let label: () -> Label

    @State private var isPresented: Bool = false
    @Environment(\.isEnabled) private var envIsEnabled
    @Environment(\.mn4SuppressAppKitCursorShield) private var suppressAppKitOverlays

    private var effectiveEnabled: Bool {
        !isDisabled && envIsEnabled
    }

    public init(
        palette: MarginThemePalette,
        arrowEdge: Edge = .bottom,
        minWidth: CGFloat = 196,
        maxWidth: CGFloat = 290,
        maxHeight: CGFloat = 460,
        isDisabled: Bool = false,
        controlID: String? = nil,
        controlLabel: String? = nil,
        sections: @escaping () -> [MN4PopoverMenuSection],
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.palette = palette
        self.arrowEdge = arrowEdge
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.isDisabled = isDisabled
        self.controlID = controlID
        self.controlLabel = controlLabel
        self.sectionsProvider = sections
        self.label = label
    }

    public init(
        palette: MarginThemePalette,
        arrowEdge: Edge = .bottom,
        minWidth: CGFloat = 196,
        maxWidth: CGFloat = 290,
        maxHeight: CGFloat = 460,
        isDisabled: Bool = false,
        controlID: String? = nil,
        controlLabel: String? = nil,
        items: @escaping () -> [MN4PopoverMenuItem],
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.init(
            palette: palette,
            arrowEdge: arrowEdge,
            minWidth: minWidth,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            isDisabled: isDisabled,
            controlID: controlID,
            controlLabel: controlLabel,
            sections: { [MN4PopoverMenuSection(id: "root", items: items())] },
            label: label
        )
    }

    public var body: some View {
        Button {
            guard effectiveEnabled else { return }
            isPresented.toggle()
        } label: {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .mn4AppKitCursorShield(.pointingHand, enabled: effectiveEnabled, priority: 10)
        .background {
            if let controlID, !suppressAppKitOverlays {
                Color.clear.mn4LiveTestableControl(id: controlID, label: controlLabel) {
                    guard effectiveEnabled else { return }
                    isPresented.toggle()
                }
            }
        }
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            MN4CustomPopoverMenuPanel(
                sections: sectionsProvider(),
                palette: palette,
                minWidth: minWidth,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                onDismiss: { isPresented = false }
            )
        }
    }
}

// MARK: - Clickable MN4 Custom Popover Picker (Replaces SwiftUI.Picker(.menu))

public struct MN4PopoverPickerOption<Value: Hashable>: Identifiable {
    public let id: Value
    public let value: Value
    public let title: String
    public let iconKind: MarginMN4IconKind?
    public let systemImage: String?
    public let isDisabled: Bool

    public init(
        value: Value,
        title: String,
        iconKind: MarginMN4IconKind? = nil,
        systemImage: String? = nil,
        isDisabled: Bool = false
    ) {
        self.id = value
        self.value = value
        self.title = title
        self.iconKind = iconKind
        self.systemImage = systemImage
        self.isDisabled = isDisabled
    }
}

@MainActor
public struct MN4CustomPopoverPicker<Value: Hashable>: View {
    @Binding public var selection: Value
    public let options: [MN4PopoverPickerOption<Value>]
    public let palette: MarginThemePalette
    public var arrowEdge: Edge
    public var minWidth: CGFloat
    public var buttonHeight: CGFloat
    public var isDisabled: Bool
    public var onSelect: ((Value) -> Void)?

    public init(
        selection: Binding<Value>,
        options: [MN4PopoverPickerOption<Value>],
        palette: MarginThemePalette,
        arrowEdge: Edge = .bottom,
        minWidth: CGFloat = 176,
        buttonHeight: CGFloat = 26,
        isDisabled: Bool = false,
        onSelect: ((Value) -> Void)? = nil
    ) {
        self._selection = selection
        self.options = options
        self.palette = palette
        self.arrowEdge = arrowEdge
        self.minWidth = minWidth
        self.buttonHeight = buttonHeight
        self.isDisabled = isDisabled
        self.onSelect = onSelect
    }

    private var selectedTitle: String {
        options.first(where: { $0.value == selection })?.title ?? ""
    }

    public var body: some View {
        MN4CustomPopoverButton(
            palette: palette,
            arrowEdge: arrowEdge,
            minWidth: minWidth,
            isDisabled: isDisabled,
            items: {
                options.map { opt in
                    MN4PopoverMenuItem(
                        id: "\(opt.title)-\(opt.value.hashValue)",
                        title: opt.title,
                        iconKind: opt.iconKind,
                        systemImage: opt.systemImage,
                        isSelected: selection == opt.value,
                        isDisabled: opt.isDisabled
                    ) {
                        selection = opt.value
                        onSelect?(opt.value)
                    }
                }
            }
        ) {
            HStack(spacing: 6) {
                Text(selectedTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.primaryText.color)
                    .lineLimit(1)
                Spacer(minLength: 4)
                MarginMN4Icon(.chevronDown, size: 9, lineWidth: 1.4)
                    .foregroundStyle(palette.secondaryText.color)
            }
            .padding(.horizontal, 9)
            .frame(height: buttonHeight)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(palette.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(palette.cardBorder.color, lineWidth: MarginTokens.Stroke.hairline)
            )
        }
    }
}
