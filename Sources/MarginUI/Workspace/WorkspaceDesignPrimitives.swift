import SwiftUI
import AppKit
import MarginCore

// MARK: - Zero-Flicker Theme Palette Environment Key

private struct WorkspacePaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: MarginThemePalette = MarginTokens.palette(for: .lightWhite)
}

public extension EnvironmentValues {
    var workspacePalette: MarginThemePalette {
        get { self[WorkspacePaletteEnvironmentKey.self] }
        set { self[WorkspacePaletteEnvironmentKey.self] = newValue }
    }
}

// MARK: - 120Hz Motion Curves (Backed by MarginTokens.Motion)

public enum WorkspaceMotion {
    public static let microHover: Animation = MarginTokens.Motion.microHover
    public static let pressSpring: Animation = MarginTokens.Motion.tactilePress
    public static let snappySpring: Animation = MarginTokens.Motion.snappySpring
    public static let panelSpring: Animation = MarginTokens.Motion.panelSpring
}

// MARK: - Seamless Full-Height Sidebar & Unified Titlebar Window Configurator

private struct MN4WindowAccessorView: NSViewRepresentable {
    let isDark: Bool
    let backgroundColor: NSColor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            configure(window: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            configure(window: window)
        }
    }

    private func configure(window: NSWindow) {
        guard !(window is NSPanel) else { return }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if !window.styleMask.contains(.fullSizeContentView) && window.styleMask.contains(.titled) {
            window.styleMask.insert(.fullSizeContentView)
        }
        let targetAppearanceName: NSAppearance.Name = isDark ? .darkAqua : .aqua
        if window.appearance?.name != targetAppearanceName {
            window.appearance = NSAppearance(named: targetAppearanceName)
        }
        if !window.backgroundColor.isEqual(backgroundColor) {
            window.backgroundColor = backgroundColor
        }
    }
}

public extension View {
    /// Fuses macOS traffic lights directly into the full-height Library sidebar or 38pt Study top bar (zero extra blank titlebar).
    func mn4SeamlessWindowChrome(palette: MarginThemePalette) -> some View {
        background(
            MN4WindowAccessorView(
                isDark: palette.isDark,
                backgroundColor: palette.windowBackground.nsColor
            )
            .frame(width: 0, height: 0)
        )
    }

    /// Standard Popover surface with 5-theme purity (zero redundant inner box-in-box border inside NSPopover)
    func mn4PopoverChrome(
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.Radius.panel
    ) -> some View {
        self
            .background(palette.cardElevatedBackground.color)
            .environment(\.workspacePalette, palette)
            .tint(palette.accent.color)
            .presentationBackground(palette.cardElevatedBackground.color)
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .workspaceArrowCursor()
    }
}

// MARK: - Leak-Free AppKit Cursor Rect Modifiers (Immune to PDFView / NSTextView I-Beam Override)

public enum WorkspaceCursorKind: Equatable, Sendable {
    case arrow
    case pointingHand
    case resizeLeftRight
    case resizeUpDown

    @MainActor
    var nsCursor: NSCursor {
        switch self {
        case .arrow: return .arrow
        case .pointingHand: return .pointingHand
        case .resizeLeftRight: return .resizeLeftRight
        case .resizeUpDown: return .resizeUpDown
        }
    }
}

private struct WorkspaceCursorModifier: ViewModifier {
    let kind: WorkspaceCursorKind
    let isEnabled: Bool
    @Environment(\.isEnabled) private var envIsEnabled

    private var effectiveEnabled: Bool {
        isEnabled && envIsEnabled
    }

    func body(content: Content) -> some View {
        content.mn4AppKitCursorShield(
            kind.nsCursor,
            enabled: effectiveEnabled,
            priority: kind == .arrow ? 0 : 10
        )
    }
}

public extension View {
    func workspacePointingHand(_ isEnabled: Bool = true) -> some View {
        modifier(WorkspaceCursorModifier(kind: .pointingHand, isEnabled: isEnabled))
    }

    func workspaceArrowCursor(_ isEnabled: Bool = true) -> some View {
        modifier(WorkspaceCursorModifier(kind: .arrow, isEnabled: isEnabled))
    }

    func workspaceResizeCursor(_ kind: WorkspaceCursorKind, isEnabled: Bool = true) -> some View {
        modifier(WorkspaceCursorModifier(kind: kind, isEnabled: isEnabled))
    }
}

// MARK: - Precision 1.55pt CoreGraphics Vector Toolbar Iconography (`MN4ToolbarVectorIcon`)

public enum MN4ToolbarVectorKind: Sendable {
    case libraryHome
    case backChevron
    case moreEllipsisCircle
    case undoCurvedArrow
    case redoCurvedArrow
    case searchMagnifier
    case themeAppearanceSwatch
    case exportShareBox
    case biDocComparison
    case pageDisplaySliders
    case docTabCloseCross
    case docTabList
    case docTabPlus
    case cardInspectorSidebar
}

public struct MN4ToolbarVectorIcon: View {
    public let kind: MN4ToolbarVectorKind
    public var size: CGFloat
    public var lineWidth: CGFloat

    public init(_ kind: MN4ToolbarVectorKind, size: CGFloat = 18.0, lineWidth: CGFloat = 1.50) {
        self.kind = kind
        self.size = size
        self.lineWidth = lineWidth
    }

    private var effectiveStrokeWidth: CGFloat {
        MarginTokens.IconMetrics.resolveLineWidth(size: size, requested: lineWidth)
    }

    /// Native bitmap names are kept separate from the public semantic cases.
    /// Unknown references retain their existing vector until visually verified.
    private var nativeAssetName: String? {
        switch kind {
        case .libraryHome: return "shelf"
        case .backChevron: return "back"
        case .moreEllipsisCircle: return "other"
        case .undoCurvedArrow: return "undo2"
        case .redoCurvedArrow: return "redo2"
        case .searchMagnifier: return "search36"
        case .exportShareBox: return "share"
        case .pageDisplaySliders: return "tune50"
        case .docTabCloseCross: return "QMBTabViewCloseButton"
        case .docTabList: return "doclist"
        case .docTabPlus: return "plus"
        case .cardInspectorSidebar: return "rightside"
        case .themeAppearanceSwatch, .biDocComparison: return nil
        }
    }

    private var nativeGlyphSize: CGFloat {
        // QMB's 18px @2x tab close bitmap is a 9pt glyph, with no surrounding
        // bitmap padding. Keep that optical size inside the existing hit frame.
        if case .docTabCloseCross = kind { return min(size, 9) }
        return size
    }

    public var body: some View {
        if let name = nativeAssetName,
           let image = MarginMN4NativeAssets.image(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: nativeGlyphSize, height: nativeGlyphSize)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            vectorGlyph
        }
    }

    private var vectorGlyph: some View {
        let lw = effectiveStrokeWidth
        return Canvas { ctx, sz in
            let w = sz.width
            let h = sz.height
            let stroke = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)

            switch kind {
            case .libraryHome:
                // Official macOS library control: triangular pediment, four
                // columns and two stepped base rules. All ink follows foreground.
                var pediment = Path()
                pediment.move(to: CGPoint(x: w * 0.10, y: h * 0.34))
                pediment.addLine(to: CGPoint(x: w * 0.50, y: h * 0.10))
                pediment.addLine(to: CGPoint(x: w * 0.90, y: h * 0.34))
                pediment.closeSubpath()
                ctx.fill(pediment, with: .foreground)

                var columnsAndBase = Path()
                let columnFractions: [CGFloat] = [0.23, 0.41, 0.59, 0.77]
                for xFraction in columnFractions {
                    columnsAndBase.move(to: CGPoint(x: w * xFraction, y: h * 0.40))
                    columnsAndBase.addLine(to: CGPoint(x: w * xFraction, y: h * 0.72))
                }
                columnsAndBase.move(to: CGPoint(x: w * 0.18, y: h * 0.81))
                columnsAndBase.addLine(to: CGPoint(x: w * 0.82, y: h * 0.81))
                columnsAndBase.move(to: CGPoint(x: w * 0.10, y: h * 0.92))
                columnsAndBase.addLine(to: CGPoint(x: w * 0.90, y: h * 0.92))
                ctx.stroke(columnsAndBase, with: .foreground, style: stroke)

            case .backChevron:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.64, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.30, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.64, y: h * 0.82))
                ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: lw * 1.05, lineCap: .round, lineJoin: .round))

            case .moreEllipsisCircle:
                let circleRect = CGRect(x: w * 0.10, y: h * 0.10, width: w * 0.80, height: h * 0.80)
                ctx.stroke(Path(ellipseIn: circleRect), with: .foreground, style: StrokeStyle(lineWidth: lw * 0.94))
                let dotR = max(1.15, w * 0.068)
                for xf in [0.32, 0.50, 0.68] {
                    let dr = CGRect(x: w * xf - dotR, y: h * 0.50 - dotR, width: dotR * 2, height: dotR * 2)
                    ctx.fill(Path(ellipseIn: dr), with: .foreground)
                }

            case .undoCurvedArrow:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.42, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.20, y: h * 0.38))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.56))
                p.move(to: CGPoint(x: w * 0.22, y: h * 0.38))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.38))
                p.addArc(
                    center: CGPoint(x: w * 0.58, y: h * 0.60),
                    radius: h * 0.22,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(90),
                    clockwise: false
                )
                p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.82))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .redoCurvedArrow:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.58, y: h * 0.20))
                p.addLine(to: CGPoint(x: w * 0.80, y: h * 0.38))
                p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.56))
                p.move(to: CGPoint(x: w * 0.78, y: h * 0.38))
                p.addLine(to: CGPoint(x: w * 0.42, y: h * 0.38))
                p.addArc(
                    center: CGPoint(x: w * 0.42, y: h * 0.60),
                    radius: h * 0.22,
                    startAngle: .degrees(-90),
                    endAngle: .degrees(90),
                    clockwise: true
                )
                p.addLine(to: CGPoint(x: w * 0.66, y: h * 0.82))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .searchMagnifier:
                let r = w * 0.31
                let cx = w * 0.43
                let cy = h * 0.43
                let ring = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.stroke(Path(ellipseIn: ring), with: .foreground, style: stroke)
                var handle = Path()
                handle.move(to: CGPoint(x: cx + r * 0.71, y: cy + r * 0.71))
                handle.addLine(to: CGPoint(x: w * 0.86, y: h * 0.86))
                ctx.stroke(handle, with: .foreground, style: StrokeStyle(lineWidth: lw * 1.08, lineCap: .round))

            case .themeAppearanceSwatch:
                let outer = CGRect(x: w * 0.12, y: h * 0.12, width: w * 0.76, height: h * 0.76)
                ctx.stroke(Path(ellipseIn: outer), with: .foreground, style: stroke)
                var half = Path()
                half.addArc(
                    center: CGPoint(x: outer.midX, y: outer.midY),
                    radius: outer.width * 0.5,
                    startAngle: .degrees(90),
                    endAngle: .degrees(270),
                    clockwise: false
                )
                half.closeSubpath()
                ctx.fill(half, with: .foreground)

            case .exportShareBox:
                var tray = Path()
                tray.move(to: CGPoint(x: w * 0.28, y: h * 0.42))
                tray.addLine(to: CGPoint(x: w * 0.18, y: h * 0.42))
                tray.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.48), control: CGPoint(x: w * 0.14, y: h * 0.42))
                tray.addLine(to: CGPoint(x: w * 0.14, y: h * 0.82))
                tray.addQuadCurve(to: CGPoint(x: w * 0.20, y: h * 0.88), control: CGPoint(x: w * 0.14, y: h * 0.88))
                tray.addLine(to: CGPoint(x: w * 0.80, y: h * 0.88))
                tray.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.82), control: CGPoint(x: w * 0.86, y: h * 0.88))
                tray.addLine(to: CGPoint(x: w * 0.86, y: h * 0.48))
                tray.addQuadCurve(to: CGPoint(x: w * 0.82, y: h * 0.42), control: CGPoint(x: w * 0.86, y: h * 0.42))
                tray.addLine(to: CGPoint(x: w * 0.72, y: h * 0.42))
                ctx.stroke(tray, with: .foreground, style: stroke)

                var arrow = Path()
                arrow.move(to: CGPoint(x: w * 0.50, y: h * 0.64))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.12))
                arrow.move(to: CGPoint(x: w * 0.33, y: h * 0.28))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.11))
                arrow.addLine(to: CGPoint(x: w * 0.67, y: h * 0.28))
                ctx.stroke(arrow, with: .foreground, style: stroke)

            case .biDocComparison:
                let leftDoc = CGRect(x: w * 0.08, y: h * 0.15, width: w * 0.37, height: h * 0.70)
                let rightDoc = CGRect(x: w * 0.55, y: h * 0.15, width: w * 0.37, height: h * 0.70)
                ctx.stroke(Path(roundedRect: leftDoc, cornerRadius: 2.0), with: .foreground, style: stroke)
                ctx.stroke(Path(roundedRect: rightDoc, cornerRadius: 2.0), with: .foreground, style: stroke)
                var lines = Path()
                for yf in [0.36, 0.54, 0.70] {
                    lines.move(to: CGPoint(x: leftDoc.minX + 2.4, y: h * yf))
                    lines.addLine(to: CGPoint(x: leftDoc.maxX - 2.4, y: h * yf))
                    lines.move(to: CGPoint(x: rightDoc.minX + 2.4, y: h * yf))
                    lines.addLine(to: CGPoint(x: rightDoc.maxX - 2.4, y: h * yf))
                }
                ctx.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: lw * 0.74, lineCap: .round))

            case .pageDisplaySliders:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.32))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.32))
                p.move(to: CGPoint(x: w * 0.14, y: h * 0.68))
                p.addLine(to: CGPoint(x: w * 0.86, y: h * 0.68))
                ctx.stroke(p, with: .foreground, style: stroke)
                let knobR = max(2.1, w * 0.13)
                let r1 = CGRect(x: w * 0.34 - knobR, y: h * 0.32 - knobR, width: knobR * 2, height: knobR * 2)
                let r2 = CGRect(x: w * 0.66 - knobR, y: h * 0.68 - knobR, width: knobR * 2, height: knobR * 2)
                ctx.fill(Path(ellipseIn: r1), with: .foreground)
                ctx.fill(Path(ellipseIn: r2), with: .foreground)

            case .docTabCloseCross:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.24, y: h * 0.24))
                p.addLine(to: CGPoint(x: w * 0.76, y: h * 0.76))
                p.move(to: CGPoint(x: w * 0.76, y: h * 0.24))
                p.addLine(to: CGPoint(x: w * 0.24, y: h * 0.76))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .docTabList:
                // The document-list trigger is a pair of filled triangles, not a
                // chevron/list composite. At the default 18pt size the gap is 2pt.
                let halfGap = h / 18.0
                var triangles = Path()
                triangles.move(to: CGPoint(x: w * 0.50, y: h * 0.18))
                triangles.addLine(to: CGPoint(x: w * 0.78, y: h * 0.50 - halfGap))
                triangles.addLine(to: CGPoint(x: w * 0.22, y: h * 0.50 - halfGap))
                triangles.closeSubpath()
                triangles.move(to: CGPoint(x: w * 0.22, y: h * 0.50 + halfGap))
                triangles.addLine(to: CGPoint(x: w * 0.78, y: h * 0.50 + halfGap))
                triangles.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                triangles.closeSubpath()
                ctx.fill(triangles, with: .foreground)

            case .docTabPlus:
                var p = Path()
                p.move(to: CGPoint(x: w * 0.50, y: h * 0.18))
                p.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
                p.move(to: CGPoint(x: w * 0.18, y: h * 0.50))
                p.addLine(to: CGPoint(x: w * 0.82, y: h * 0.50))
                ctx.stroke(p, with: .foreground, style: stroke)

            case .cardInspectorSidebar:
                let outer = CGRect(x: w * 0.10, y: h * 0.15, width: w * 0.80, height: h * 0.70)
                ctx.stroke(Path(roundedRect: outer, cornerRadius: 2.4), with: .foreground, style: stroke)
                var div = Path()
                let splitX = w * 0.60
                div.move(to: CGPoint(x: splitX, y: outer.minY))
                div.addLine(to: CGPoint(x: splitX, y: outer.maxY))
                ctx.stroke(div, with: .foreground, style: StrokeStyle(lineWidth: lw * 0.92, lineCap: .butt))
                var details = Path()
                details.move(to: CGPoint(x: splitX + w * 0.08, y: h * 0.36))
                details.addLine(to: CGPoint(x: outer.maxX - w * 0.08, y: h * 0.36))
                details.move(to: CGPoint(x: splitX + w * 0.08, y: h * 0.52))
                details.addLine(to: CGPoint(x: outer.maxX - w * 0.08, y: h * 0.52))
                details.move(to: CGPoint(x: splitX + w * 0.08, y: h * 0.66))
                details.addLine(to: CGPoint(x: outer.maxX - w * 0.12, y: h * 0.66))
                ctx.stroke(details, with: .foreground, style: StrokeStyle(lineWidth: lw * 0.76, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Screenshot-Calibrated Borderless Toolbar Buttons
// MN4 manual shows blue active labels on a pale fill without an outlined frame.
// Press feedback changes the surface tint while keeping the glyph geometry stable.

public struct WorkspaceToolbarButtonStyle: ButtonStyle {
    public var isSelected: Bool
    public var palette: MarginThemePalette
    public var cornerRadius: CGFloat
    public var horizontalPadding: CGFloat
    public var height: CGFloat

    public init(
        isSelected: Bool = false,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.Radius.control,
        horizontalPadding: CGFloat = 6,
        height: CGFloat = 28
    ) {
        self.isSelected = isSelected
        self.palette = palette
        self.cornerRadius = cornerRadius
        self.horizontalPadding = horizontalPadding
        self.height = height
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: horizontalPadding > 0 ? height : nil, minHeight: height)
            .modifier(WorkspaceButtonFeedback(
                isPressed: configuration.isPressed,
                isSelected: isSelected,
                palette: palette,
                cornerRadius: cornerRadius
            ))
    }
}

public struct MN4MonochromeIconButtonStyle: ButtonStyle {
    public var isSelected: Bool
    public var palette: MarginThemePalette
    public var size: CGFloat
    public var cornerRadius: CGFloat

    public init(
        isSelected: Bool = false,
        palette: MarginThemePalette,
        size: CGFloat = 30,
        cornerRadius: CGFloat = MarginTokens.Radius.control
    ) {
        self.isSelected = isSelected
        self.palette = palette
        self.size = size
        self.cornerRadius = cornerRadius
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .modifier(WorkspaceButtonFeedback(
                isPressed: configuration.isPressed,
                isSelected: isSelected,
                palette: palette,
                cornerRadius: cornerRadius
            ))
    }
}

/// Shared interaction feedback; each public style retains its own layout.
private struct WorkspaceButtonFeedback: ViewModifier {
    let isPressed: Bool
    let isSelected: Bool
    let palette: MarginThemePalette
    let cornerRadius: CGFloat
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(foregroundColor)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? 1.0 : 0.38)
            .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isPressed)
            .animation(MarginTokens.Motion.resolve(WorkspaceMotion.microHover, reduceMotion: reduceMotion), value: isHovered)
            .onHover { hovering in
                isHovered = isEnabled ? hovering : false
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { isHovered = false }
            }
            .workspacePointingHand(isEnabled)
    }

    private var foregroundColor: Color {
        if isSelected {
            return palette.accent.color
        }
        return (isEnabled && (isHovered || isPressed)) ? palette.primaryText.color : palette.secondaryText.color
    }

    private var backgroundFill: Color {
        guard isEnabled else { return .clear }
        if isPressed {
            return palette.pressedFill.color
        }
        if isSelected {
            return palette.selectionFill.color
        }
        return isHovered ? palette.hoverFill.color : .clear
    }
}

// MARK: - MarginNote 4 Signature 3-Segment Top Switcher (`脑图 | 复习 | 阅读`, Exact `26pt` Height & `6.5pt` Radius)

public struct MN4SegmentedItem<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let iconKind: MarginMN4IconKind?
    public let badgeCount: Int
    public let tooltip: String

    public init(
        id: ID,
        title: String,
        iconKind: MarginMN4IconKind? = nil,
        badgeCount: Int = 0,
        tooltip: String = ""
    ) {
        self.id = id
        self.title = title
        self.iconKind = iconKind
        self.badgeCount = badgeCount
        self.tooltip = tooltip
    }
}

public struct MN4SegmentedModeControl<ID: Hashable>: View {
    public let items: [MN4SegmentedItem<ID>]
    public let selection: ID
    public let palette: MarginThemePalette
    public let onSelect: (ID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: ID? = nil

    public init(
        items: [MN4SegmentedItem<ID>],
        selection: ID,
        palette: MarginThemePalette,
        onSelect: @escaping (ID) -> Void
    ) {
        self.items = items
        self.selection = selection
        self.palette = palette
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = (item.id == selection)
                let isHovered = (hoveredID == item.id && !isSelected)

                Button {
                    withAnimation(reduceMotion ? nil : WorkspaceMotion.snappySpring) {
                        onSelect(item.id)
                    }
                } label: {
                    HStack(spacing: 5.0) {
                        if let iconKind = item.iconKind {
                            MarginMN4Icon(iconKind, size: 15.5, lineWidth: isSelected ? 1.60 : 1.52)
                        }

                        if !item.title.isEmpty {
                            Text(item.title)
                                .font(MarginTokens.Typography.toolbarItem(selected: isSelected))
                                .lineLimit(1)
                        }

                        if item.badgeCount > 0 {
                            Text("\(item.badgeCount)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(palette.onWarningForeground.color)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(palette.statusWarning.color)
                                )
                        }
                    }
                    .foregroundStyle(
                        isSelected
                            ? palette.primaryText.color
                            : (isHovered ? palette.primaryText.color : palette.secondaryText.color)
                    )
                    .padding(.horizontal, 11)
                    .frame(height: 22)
                    .background(
                        Group {
                            if isSelected {
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(palette.segmentedActiveThumb.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                            .strokeBorder(
                                                palette.cardBorder.withOpacity(palette.isDark ? 0.55 : 0.36).color,
                                                lineWidth: MarginTokens.Stroke.hairline
                                            )
                                    )
                                    .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous)
                                    .fill(palette.hoverFill.color)
                            }
                        }
                    )
                    .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.segmentedThumb, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredID = hovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
                }
                .animation(reduceMotion ? nil : WorkspaceMotion.microHover, value: isHovered)
                .workspacePointingHand()
                .accessibilityLabel(item.title.isEmpty ? item.tooltip : item.title)
                .accessibilityValue(isSelected ? "已选中" : "未选中")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .help(item.tooltip)

                if index < items.count - 1 {
                    let nextSelected = (items[index + 1].id == selection)
                    Rectangle()
                        .fill((isSelected || nextSelected) ? Color.clear : palette.divider.withOpacity(0.78).color)
                        .frame(width: MarginTokens.Stroke.hairline, height: 12)
                        .padding(.horizontal, 1)
                }
            }
        }
        .padding(2)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                .fill(palette.segmentedTrack.color)
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.segmented, style: .continuous)
                        .strokeBorder(palette.divider.withOpacity(palette.isDark ? 0.48 : 0.38).color, lineWidth: MarginTokens.Stroke.hairline)
                )
        )
    }
}

// MARK: - Crisp 0.5pt Retina Hairline Divider (1 Physical Pixel on 2x Displays)

public struct WorkspaceHairline: View {
    public enum Axis {
        case horizontal
        case vertical
    }

    public let axis: Axis
    public let color: Color
    public let thickness: CGFloat

    public init(
        _ axis: Axis = .horizontal,
        palette: MarginThemePalette,
        thickness: CGFloat = MarginTokens.Stroke.hairline
    ) {
        self.axis = axis
        self.color = palette.divider.color
        self.thickness = thickness
    }

    public var body: some View {
        switch axis {
        case .horizontal:
            Rectangle()
                .fill(color)
                .frame(height: thickness)
        case .vertical:
            Rectangle()
                .fill(color)
                .frame(width: thickness)
        }
    }
}

// MARK: - MN4 Split Divider Center Pill Grabber (`4pt × 30pt` Subtle Native Handle)

public struct MN4SplitDividerGrabberPill: View {
    public let isVerticalDivider: Bool
    public let isHoveredOrDragging: Bool
    public let palette: MarginThemePalette

    public init(isVerticalDivider: Bool = true, isHoveredOrDragging: Bool = false, palette: MarginThemePalette) {
        self.isVerticalDivider = isVerticalDivider
        self.isHoveredOrDragging = isHoveredOrDragging
        self.palette = palette
    }

    public var body: some View {
        let minor: CGFloat = isHoveredOrDragging ? 5.0 : 4.0
        let major: CGFloat = isHoveredOrDragging ? 38.0 : 30.0
        Capsule(style: .continuous)
            .fill(isHoveredOrDragging ? palette.accent.color : palette.splitHandleIdle.color)
            .frame(
                width: isVerticalDivider ? minor : major,
                height: isVerticalDivider ? major : minor
            )
    }
}

// MARK: - Clean Non-Form MN4 Custom Theme-Pure Pill Switch Row

public struct MN4CleanSwitchRow: View {
    public let title: String
    public let subtitle: String?
    @Binding public var isOn: Bool
    public let palette: MarginThemePalette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    public init(
        _ title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        palette: MarginThemePalette
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.palette = palette
    }

    public var body: some View {
        let thumbFill: Color = palette.isDark
            ? palette.primaryText.color
            : palette.segmentedActiveThumb.color

        Button {
            withAnimation(reduceMotion ? nil : WorkspaceMotion.pressSpring) {
                isOn.toggle()
            }
        } label: {
            HStack(spacing: MarginTokens.Spacing.md) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.primaryText.color)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.mutedText.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: MarginTokens.Spacing.sm)

                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(isOn ? palette.accent.color : palette.segmentedTrack.color)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    isOn ? Color.clear : (isEnabled ? palette.cardBorder.color : palette.secondaryText.withOpacity(0.45).color),
                                    lineWidth: MarginTokens.Stroke.hairline
                                )
                                .allowsHitTesting(false)
                        )
                        .frame(width: 30, height: 17)

                    Circle()
                        .fill(thumbFill)
                        .frame(width: 13, height: 13)
                        .mn4Shadow(MarginTokens.Elevation.card(isDark: palette.isDark))
                        .padding(.horizontal, 2)
                }
                .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .fill(isHovered ? palette.hoverFill.color : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1.0 : 0.62)
        .onHover { isHovered = isEnabled ? $0 : false }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { isHovered = false }
        }
        .animation(reduceMotion ? nil : WorkspaceMotion.microHover, value: isHovered)
        .workspacePointingHand(isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "开启" : "关闭")
        .accessibilityHint(subtitle ?? "")
    }
}

// MARK: - Sculpted Multi-Keycap Shortcut Badge

public struct WorkspaceKeycapBadge: View {
    public let text: String
    public let palette: MarginThemePalette
    public var compact: Bool

    public init(_ text: String, palette: MarginThemePalette, compact: Bool = false) {
        self.text = text
        self.palette = palette
        self.compact = compact
    }

    public var body: some View {
        Text(text)
            .font(.system(size: compact ? 10 : 11, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(palette.secondaryText.color)
            .padding(.horizontal, compact ? 5 : 6.5)
            .padding(.vertical, compact ? 1.5 : 2.5)
            .background(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .fill(palette.subtleSurface.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.micro, style: .continuous)
                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )
    }
}

// MARK: - Quick Go-To-Page Popover (`⌘G` — 5-Theme Pure MN4 Popover Chrome)

public struct WorkspacePageJumpPopover: View {
    @ObservedObject public var store: MarginWorkspaceStore
    @Binding public var isPresented: Bool
    @State private var pageInput: String = ""
    @FocusState private var isFocused: Bool

    public init(store: MarginWorkspaceStore, isPresented: Binding<Bool>) {
        self.store = store
        self._isPresented = isPresented
    }

    public var body: some View {
        let palette = store.palette
        let maxPages = max(1, store.activeDocument?.pageCount ?? 1)
        let isEPUB = store.activeDocument?.format == .epub
        let currentOneBased = min(maxPages, max(1, store.activePageIndex + 1))
        let validBookmarks = (store.activeDocument?.bookmarks ?? []).filter { $0 >= 0 && $0 < maxPages }

        VStack(alignment: .leading, spacing: MarginTokens.Spacing.md) {
            HStack {
                Text(isEPUB ? "跳转到章节" : "跳转到页码")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.primaryText.color)
                Spacer()
                Text("第 \(currentOneBased) / \(maxPages) \(isEPUB ? "章" : "页")")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
            }

            HStack(spacing: MarginTokens.Spacing.xs) {
                HStack(spacing: 4) {
                    Text(isEPUB ? "章" : "P.")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.mutedText.color)
                    TextField("1 - \(maxPages)", text: $pageInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.primaryText.color)
                        .focused($isFocused)
                        .accessibilityLabel(isEPUB ? "目标章节" : "目标页码")
                        .help("输入 1 到 \(maxPages) 之间的\(isEPUB ? "章节编号" : "页码")")
                        .onSubmit { commitJump() }
                }
                .padding(.horizontal, MarginTokens.Spacing.sm)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.subtleSurface.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .strokeBorder(isFocused ? palette.accent.color : palette.cardBorder.color, lineWidth: MarginTokens.Stroke.subtle)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )

                Button {
                    commitJump()
                } label: {
                    Text("前往")
                        .font(MarginTokens.Typography.toolbarItem(selected: true))
                        .foregroundStyle(palette.onAccentForeground.color)
                        .padding(.horizontal, MarginTokens.Spacing.lg)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                                .fill(palette.accent.color)
                        )
                }
                .buttonStyle(.plain)
                .workspacePointingHand()
            }

            if maxPages > 1 {
                HStack(spacing: MarginTokens.Spacing.xxs) {
                    quickStepButton(isEPUB ? "首章" : "首页", enabled: store.activePageIndex > 0, palette: palette) {
                        jumpTo(pageIndex: 0)
                    }
                    quickStepButton(isEPUB ? "上一章" : "上一页", enabled: store.activePageIndex > 0, palette: palette) {
                        jumpTo(pageIndex: max(0, store.activePageIndex - 1))
                    }
                    quickStepButton(isEPUB ? "下一章" : "下一页", enabled: store.activePageIndex < maxPages - 1, palette: palette) {
                        jumpTo(pageIndex: min(maxPages - 1, store.activePageIndex + 1))
                    }
                    quickStepButton(isEPUB ? "末章" : "末页", enabled: store.activePageIndex < maxPages - 1, palette: palette) {
                        jumpTo(pageIndex: maxPages - 1)
                    }
                }
            }

            if !validBookmarks.isEmpty {
                WorkspaceHairline(.horizontal, palette: palette)
                Text(MarginMN4Strings.Library.documents + "书签")
                    .font(MarginTokens.Typography.microNumeric)
                    .foregroundStyle(palette.mutedText.color)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(validBookmarks, id: \.self) { p in
                            Button(isEPUB ? "第\(p + 1)章" : "P.\(p + 1)") {
                                jumpTo(pageIndex: p)
                            }
                            .buttonStyle(WorkspaceToolbarButtonStyle(
                                isSelected: p == store.activePageIndex,
                                palette: palette,
                                cornerRadius: MarginTokens.Radius.micro,
                                horizontalPadding: 7,
                                height: 22
                            ))
                            .font(MarginTokens.Typography.microNumeric)
                        }
                    }
                }
            }
        }
        .padding(MarginTokens.Spacing.lg)
        .frame(width: 268)
        .mn4PopoverChrome(palette: palette)
        .onExitCommand { isPresented = false }
        .onAppear {
            pageInput = "\(currentOneBased)"
            DispatchQueue.main.async {
                guard isPresented else { return }
                isFocused = true
            }
        }
        .onDisappear { isFocused = false }
    }

    private func quickStepButton(_ label: String, enabled: Bool, palette: MarginThemePalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(WorkspaceToolbarButtonStyle(palette: palette, cornerRadius: MarginTokens.Radius.micro, horizontalPadding: 4, height: 22))
        .disabled(!enabled)
    }

    private func commitJump() {
        let trimmed = pageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let oneBased = Int(trimmed), let doc = store.activeDocument else { return }
        let maxPages = max(1, doc.pageCount)
        let clampedOneBased = min(maxPages, max(1, oneBased))
        jumpTo(pageIndex: clampedOneBased - 1)
    }

    private func jumpTo(pageIndex: Int) {
        guard let doc = store.activeDocument else { return }
        let maxPages = max(1, doc.pageCount)
        let safeIndex = min(maxPages - 1, max(0, pageIndex))
        if store.activePageIndex != safeIndex {
            store.recordReadingJump(fromDocID: doc.id, fromPage: store.activePageIndex)
        }
        store.updateDocumentProgress(documentID: doc.id, pageIndex: safeIndex)
        store.latestPulseJump = PulseJumpRequest(
            studySetID: store.activeStudySet?.id,
            documentID: doc.id,
            pageIndex: safeIndex
        )
        isPresented = false
    }
}

extension MN4PopoverMenuItem {
    @MainActor static func extendedNoteMargin(for store: MarginWorkspaceStore) -> Self {
        .init(id: "reader.extendedNote.margin", title: "新扩展笔记写在页边",
              iconKind: .sidebarToggleWithMenu, isSelected: store.pdfExtendedDefaultMode == .margin,
              isToggle: true, isDisabled: store.activeDocument?.format != .pdf,
              accessibilityIdentifier: "reader.extendedNote.defaultMargin") {
            store.pdfExtendedDefaultMode = store.pdfExtendedDefaultMode == .margin ? .embedded : .margin
        }
    }
}
