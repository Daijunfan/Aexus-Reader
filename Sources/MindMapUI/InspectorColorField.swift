import SwiftUI
import AppKit
import MindMapCore

/// Keeps the caller's captured binding intact while presenting an in-place color editor.
@MainActor
struct InspectorColorField: View {
    let store: MindStore
    let title: String
    @Binding var value: String?
    let automatic: Color
    let palette: ThemePalette
    let mixed: Bool
    let canReset: Bool

    @State private var expanded = false
    @State private var hexDraft = ""
    @State private var hexBaseline: HexSource?
    @State private var invalidHex = false
    @State private var colorHovered = false
    @State private var resetHovered = false
    @State private var automaticHovered = false
    @State private var closeHovered = false
    @State private var applyHovered = false
    @State private var hoveredSwatch: String?
    @FocusState private var hexFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isEnabled) private var enabled
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapSurfacePalette) private var surface
    @Environment(\.mindMapLocalizedChinese) private var zh

    private struct HexSource: Equatable {
        let explicit: String?
        let automatic: String?
        let mixed: Bool
    }

    init(store: MindStore, title: String, value: Binding<String?>, automatic: Color,
         palette: ThemePalette, mixed: Bool, canReset: Bool) {
        self.store = store
        self.title = title
        _value = value
        self.automatic = automatic
        self.palette = palette
        self.mixed = mixed
        self.canReset = canReset
    }

    private var color: Color { value.flatMap { Color(inspectorHex: $0) } ?? automatic }
    private var valueLabel: String {
        if mixed { return zh ? "混合" : "Mixed" }
        return value ?? (zh ? "自动" : "Automatic")
    }
    private var hexSource: HexSource {
        HexSource(explicit: value, automatic: value == nil ? automatic.inspectorHex : nil, mixed: mixed)
    }
    private var modelHexDraft: String { mixed ? "" : (value ?? automatic.inspectorHex ?? "") }
    private var pickerTitle: String {
        if zh {
            return title.hasSuffix("颜色") ? title : title + "颜色"
        }
        return title.lowercased().hasSuffix("color") ? title : title + " Color"
    }
    private var hairline: CGFloat { MindMapTheme.hairline(for: displayScale) }
    private var suppressMotion: Bool {
        reduceMotion || snapshotRecorder != nil || NSApp?.activationPolicy() == .prohibited
    }
    private var hoverAnimation: Animation? {
        MindMapMotion.animation(MindMapMotion.hover, reduceMotion: suppressMotion)
    }

    private var swatches: [String] {
        // These values are editable document colors, independent of the chrome palette.
        let colors = [palette.root, palette.canvas] + palette.branches
            + ["#FFFFFF", "#E5E7EB", "#9CA3AF", "#475569", "#111827",
               "#EF4444", "#F59E0B", "#22C55E", "#3B82F6", "#A855F7"]
        var seen = Set<String>()
        return colors.filter { seen.insert($0.uppercased()).inserted }
    }

    var body: some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(surface.secondaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    InspectorColorChip(color: color, mixed: mixed)
                        .frame(width: 44, height: 16)
                    MindMapIcon(.chevronDown, size: 12)
                        .foregroundStyle(surface.secondaryText)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: suppressMotion), value: expanded)
                }
                .padding(.horizontal, 8)
                .frame(width: 78)
                .frame(height: 26)
                .background(controlSurface(selected: expanded, hovered: colorHovered))
                .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            }
            .buttonStyle(MindMapPressStyle())
            .mindMapPointingHand(enabled)
            .layoutPriority(1)
            .onHover { colorHovered = $0 && enabled }
            .animation(hoverAnimation, value: colorHovered)
            .accessibilityLabel(pickerTitle)
            .accessibilityValue(mixed ? (zh ? "多种颜色" : "Mixed colors") : valueLabel)
            .help(zh ? "选择\(pickerTitle)" : "Choose " + pickerTitle.lowercased())
            .popover(isPresented: $expanded, arrowEdge: .leading) {
                colorPalette
            }

            Button {
                value = nil
            } label: {
                MindMapIcon(.reset, size: 16)
                    .foregroundStyle(surface.secondaryText)
                    .frame(width: 24, height: 26)
                    .background(resetHovered && canReset ? surface.hoverFill : .clear,
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                    .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            }
            .buttonStyle(MindMapPressStyle())
            .mindMapPointingHand(canReset && enabled)
            .onHover { resetHovered = $0 && canReset && enabled }
            .animation(hoverAnimation, value: resetHovered)
            .disabled(!canReset)
            .help(zh ? "恢复默认\(title)" : "Use automatic " + title.lowercased())
            .accessibilityLabel(zh ? "重置\(title)" : "Reset " + title)
        }
        .frame(minHeight: 26)
        .foregroundStyle(surface.primaryText)
        .onChange(of: enabled) { _, value in
            if !value {
                expanded = false
                hexFocused = false
                clearHover()
            }
        }
        .onChange(of: canReset) { _, value in
            if !value { resetHovered = false }
        }
        .onChange(of: expanded) { _, value in
            if !value {
                hexFocused = false
                clearHover()
            }
        }
        .onDisappear { clearHover() }
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func controlSurface(selected: Bool, hovered: Bool) -> some View {
        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
            .fill(selected ? surface.selectionSurface : hovered ? surface.hoverFill : surface.controlFill)
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                    .strokeBorder(selected ? surface.selection : surface.border,
                                  lineWidth: selected ? MindMapTheme.Stroke.border : hairline)
            }
    }

    private var colorPalette: some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md) {
            HStack(spacing: MindMapTheme.Spacing.xxs) {
                Text(pickerTitle)
                    .font(MindMapTheme.Typography.heading)
                    .foregroundStyle(surface.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    expanded = false
                } label: {
                    MindMapIcon(.close, size: 16)
                        .foregroundStyle(surface.secondaryText)
                        .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                               height: MindMapTheme.Metrics.minimumHitTarget)
                        .background(closeHovered ? surface.hoverFill : .clear,
                                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                        .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                }
                .buttonStyle(MindMapPressStyle())
                .mindMapPointingHand()
                .onHover { closeHovered = $0 }
                .animation(hoverAnimation, value: closeHovered)
                .help(zh ? "关闭取色器" : "Close color picker")
                .accessibilityLabel(zh ? "关闭取色器" : "Close color picker")
            }
            .padding(.leading, MindMapTheme.Spacing.xxs)

            if mixed {
                Text(zh ? "为所有选中的主题选择颜色。" : "Choose a color for all selected topics.")
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(surface.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, MindMapTheme.Spacing.xxs)
            }

            automaticButton

            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                Text(zh ? "预设色板" : "Theme & standard colors")
                    .font(MindMapTheme.Typography.section)
                    .foregroundStyle(surface.secondaryText)
                    .padding(.horizontal, MindMapTheme.Spacing.xxs)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: MindMapTheme.Spacing.xxs), count: 7),
                          alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    ForEach(swatches, id: \.self) { hex in
                        swatchButton(hex)
                    }
                }
            }

            Rectangle()
                .fill(surface.separator)
                .frame(height: hairline)

            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xs) {
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    Text(zh ? "色值" : "Hex")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(surface.secondaryText)
                    TextField("#RRGGBB", text: $hexDraft)
                        .font(MindMapTheme.Typography.control.monospaced())
                        .textFieldStyle(.plain)
                        .focused($hexFocused)
                        .onSubmit { applyHex() }
                        .onChange(of: hexDraft) { _, _ in invalidHex = false }
                        .padding(.horizontal, MindMapTheme.Spacing.sm)
                        .frame(height: MindMapTheme.Metrics.minimumHitTarget)
                        .background(surface.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                        .overlay {
                            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                                .strokeBorder(hexFocused || invalidHex ? surface.selection : surface.border,
                                              lineWidth: hexFocused || invalidHex ? MindMapTheme.Stroke.border : hairline)
                        }
                        .accessibilityLabel(zh ? "\(title)十六进制色值" : title + " hexadecimal color")
                    Button {
                        applyHex()
                    } label: {
                        Text(zh ? "应用" : "Apply")
                            .font(.system(size: 12))
                            .foregroundStyle(surface.selection)
                            .padding(.horizontal, MindMapTheme.Spacing.sm)
                            .frame(height: MindMapTheme.Metrics.minimumHitTarget)
                            .background(controlSurface(selected: false, hovered: applyHovered))
                            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                    }
                    .buttonStyle(MindMapPressStyle())
                    .mindMapPointingHand(!hexDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .onHover { applyHovered = $0 }
                    .animation(hoverAnimation, value: applyHovered)
                    .disabled(hexDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if invalidHex {
                    Text(zh ? "请使用 #RGB、#RGBA、#RRGGBB 或 #RRGGBBAA 格式。" : "Use #RGB, #RGBA, #RRGGBB, or #RRGGBBAA.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(surface.selection)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: suppressMotion), value: invalidHex)
            .padding(.horizontal, MindMapTheme.Spacing.xxs)

            ColorPicker(zh ? "自定义颜色" : "Custom color", selection: Binding(
                get: { color },
                set: { newColor in
                    if let hex = newColor.inspectorHex { value = hex }
                }
            ), supportsOpacity: true)
            .font(.system(size: 12))
            .frame(minHeight: 26)
            .padding(.horizontal, MindMapTheme.Spacing.xxs)
        }
        .padding(MindMapTheme.Spacing.sm)
        .frame(width: 264)
        .foregroundStyle(surface.primaryText)
        .background(surface.panel)
        .tint(surface.selection)
        .onAppear { synchronizeHex() }
        .onChange(of: hexSource) { _, _ in
            // Automatic colors and mixed selections may change without changing
            // the representative topic's explicit value. Keep active drafts intact.
            if !hexFocused { synchronizeHex() }
        }
        .onExitCommand {
            guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
                return
            }
            hexFocused = false
            expanded = false
        }
        .transaction { transaction in
            if suppressMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private var automaticButton: some View {
        let selected = !mixed && value == nil
        return Button {
            value = nil
            expanded = false
        } label: {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                InspectorColorChip(color: automatic)
                    .frame(width: 24, height: 20)
                Text(zh ? "自动" : "Automatic")
                    .font(.system(size: 12))
                Spacer(minLength: MindMapTheme.Spacing.xxs)
                if selected {
                    MindMapIcon(.check, size: 16)
                        .foregroundStyle(surface.selection)
                }
            }
            .padding(MindMapTheme.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: MindMapTheme.Metrics.minimumHitTarget)
            .background(controlSurface(selected: selected, hovered: automaticHovered))
            .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
        }
        .buttonStyle(MindMapPressStyle())
        .mindMapPointingHand()
        .onHover { automaticHovered = $0 }
        .animation(hoverAnimation, value: automaticHovered)
        .accessibilityLabel(zh ? "自动\(title)" : "Automatic " + title.lowercased())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func swatchButton(_ hex: String) -> some View {
        let normalizedValue = value.flatMap { Color(inspectorHex: $0)?.inspectorHex }
        let normalizedSwatch = Color(inspectorHex: hex)?.inspectorHex ?? hex
        let selected = !mixed && normalizedValue?.caseInsensitiveCompare(normalizedSwatch) == .orderedSame
        let hovered = hoveredSwatch == hex
        return Button {
            value = hex
            expanded = false
        } label: {
            InspectorColorChip(color: Color(inspectorHex: hex) ?? .clear)
                .frame(width: 24, height: 24)
                .padding(MindMapTheme.Spacing.xxs)
                .background(selected ? surface.selectionSurface : hovered ? surface.hoverFill : .clear,
                            in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                .overlay {
                    RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                        .strokeBorder(selected ? surface.selection : hovered ? surface.border : .clear,
                                      lineWidth: MindMapTheme.Stroke.border)
                }
                .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
        }
        .buttonStyle(MindMapPressStyle())
        .mindMapPointingHand()
        .onHover { inside in
            if inside { hoveredSwatch = hex }
            else if hoveredSwatch == hex { hoveredSwatch = nil }
        }
        .animation(hoverAnimation, value: hovered)
        .help(hex)
        .accessibilityLabel(hex)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func clearHover() {
        colorHovered = false
        resetHovered = false
        automaticHovered = false
        closeHovered = false
        applyHovered = false
        hoveredSwatch = nil
    }

    private func synchronizeHex() {
        hexBaseline = hexSource
        hexDraft = modelHexDraft
        invalidHex = false
    }

    private func applyHex() {
        guard WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() != true else {
            return
        }
        // Undo, theme changes and live edits remain authoritative when a draft
        // was opened against an older color. A second explicit edit can proceed.
        guard hexBaseline == hexSource else {
            synchronizeHex()
            return
        }
        let candidate = hexDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Color(inspectorHex: candidate), let hex = parsed.inspectorHex else {
            invalidHex = true
            return
        }
        value = hex
        hexBaseline = hexSource
        hexDraft = hex
        invalidHex = false
        hexFocused = false
    }
}

/// Opaque colors render cleanly without checkerboard noise; `Color.clear` (plain/no-fill)
/// renders a crisp diagonal "No Fill" swatch; only explicit translucent overrides show a subtle checkerboard.
@MainActor
private struct InspectorColorChip: View {
    let color: Color
    var mixed = false
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mindMapSurfacePalette) private var surface

    private var resolvedAlpha: CGFloat {
        NSColor(color).usingColorSpace(.sRGB)?.alphaComponent ?? 1.0
    }

    var body: some View {
        let alpha = resolvedAlpha
        let isNoFill = !mixed && alpha <= 0.01
        let isTranslucentOverride = !mixed && alpha > 0.01 && alpha < 0.99

        ZStack {
            if mixed {
                Rectangle().fill(surface.controlFill)
                MindMapIcon(.minus, size: 14)
                    .foregroundStyle(surface.secondaryText)
            } else if isNoFill {
                Rectangle().fill(surface.panel)
                Canvas { context, size in
                    guard size.width > 2, size.height > 2 else { return }
                    var slash = Path()
                    slash.move(to: CGPoint(x: 2, y: size.height - 2))
                    slash.addLine(to: CGPoint(x: size.width - 2, y: 2))
                    context.stroke(
                        slash,
                        with: .color(MindMapTheme.brandAccent.opacity(0.82)),
                        style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
                    )
                }
            } else {
                if isTranslucentOverride {
                    Canvas { context, size in
                        guard size.width.isFinite, size.height.isFinite,
                              size.width > 0, size.height > 0 else { return }
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(surface.panel))
                        let cell = MindMapTheme.Spacing.xxs
                        let columns = Int((size.width / cell).rounded(.up))
                        let rows = Int((size.height / cell).rounded(.up))
                        var checks = Path()
                        for row in 0..<rows {
                            for column in 0..<columns where (row + column).isMultiple(of: 2) {
                                checks.addRect(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell,
                                                      width: cell, height: cell))
                            }
                        }
                        context.fill(checks, with: .color(surface.separator))
                    }
                }
                Rectangle().fill(color)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                .strokeBorder(surface.border, lineWidth: MindMapTheme.hairline(for: displayScale))
        }
        .accessibilityHidden(true)
    }
}
