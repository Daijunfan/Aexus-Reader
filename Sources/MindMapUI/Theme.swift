import SwiftUI
import AppKit

import MindMapCore
import MindMapCanvas

/// Optional multi-theme host chrome surface (e.g. AexusReader's 5 reading themes).
/// Standalone mind-map leaves `EnvironmentValues.mindMapSurfacePalette == nil` and uses
/// `MindMapTheme`'s adaptive Light/Dark tokens unchanged.
public struct MindMapSurfacePalette: Equatable, Sendable {
    public let isDark: Bool
    public let canvas: CanvasColorRGBA
    public let chrome: CanvasColorRGBA
    public let toolbarBackground: CanvasColorRGBA
    public let panel: CanvasColorRGBA
    public let activeTab: CanvasColorRGBA
    public let activeTabBorder: CanvasColorRGBA
    public let primaryText: CanvasColorRGBA
    public let secondaryText: CanvasColorRGBA
    public let selection: CanvasColorRGBA
    public let selectionSurface: CanvasColorRGBA
    public let controlFill: CanvasColorRGBA
    public let hoverFill: CanvasColorRGBA
    public let pressedFill: CanvasColorRGBA
    public let separator: CanvasColorRGBA
    public let border: CanvasColorRGBA
    public let hudBackground: CanvasColorRGBA
    public let hudForeground: CanvasColorRGBA

    public init(
        isDark: Bool,
        canvas: CanvasColorRGBA,
        chrome: CanvasColorRGBA,
        toolbarBackground: CanvasColorRGBA,
        panel: CanvasColorRGBA,
        activeTab: CanvasColorRGBA,
        activeTabBorder: CanvasColorRGBA,
        primaryText: CanvasColorRGBA,
        secondaryText: CanvasColorRGBA,
        selection: CanvasColorRGBA,
        selectionSurface: CanvasColorRGBA,
        controlFill: CanvasColorRGBA,
        hoverFill: CanvasColorRGBA,
        pressedFill: CanvasColorRGBA,
        separator: CanvasColorRGBA,
        border: CanvasColorRGBA,
        hudBackground: CanvasColorRGBA,
        hudForeground: CanvasColorRGBA
    ) {
        self.isDark = isDark
        self.canvas = canvas
        self.chrome = chrome
        self.toolbarBackground = toolbarBackground
        self.panel = panel
        self.activeTab = activeTab
        self.activeTabBorder = activeTabBorder
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.selection = selection
        self.selectionSurface = selectionSurface
        self.controlFill = controlFill
        self.hoverFill = hoverFill
        self.pressedFill = pressedFill
        self.separator = separator
        self.border = border
        self.hudBackground = hudBackground
        self.hudForeground = hudForeground
    }

    public func canvasHostSurface(localizedChinese: Bool = false) -> CanvasHostSurface {
        CanvasHostSurface(
            isDark: isDark,
            paper: canvas,
            primaryInk: primaryText,
            accent: selection,
            hudBackground: hudBackground,
            hudForeground: hudForeground,
            hudBorder: border,
            localizedChinese: localizedChinese
        )
    }

    public var canvasHostSurface: CanvasHostSurface {
        canvasHostSurface(localizedChinese: false)
    }

    public var canvasColor: Color { Color(.sRGB, red: canvas.r, green: canvas.g, blue: canvas.b, opacity: canvas.a) }
    public var chromeColor: Color { Color(.sRGB, red: chrome.r, green: chrome.g, blue: chrome.b, opacity: chrome.a) }
    public var toolbarColor: Color { Color(.sRGB, red: toolbarBackground.r, green: toolbarBackground.g, blue: toolbarBackground.b, opacity: toolbarBackground.a) }
    public var panelColor: Color { Color(.sRGB, red: panel.r, green: panel.g, blue: panel.b, opacity: panel.a) }
    public var activeTabColor: Color { Color(.sRGB, red: activeTab.r, green: activeTab.g, blue: activeTab.b, opacity: activeTab.a) }
    public var activeTabBorderColor: Color { Color(.sRGB, red: activeTabBorder.r, green: activeTabBorder.g, blue: activeTabBorder.b, opacity: activeTabBorder.a) }
    public var primaryTextColor: Color { Color(.sRGB, red: primaryText.r, green: primaryText.g, blue: primaryText.b, opacity: primaryText.a) }
    public var secondaryTextColor: Color { Color(.sRGB, red: secondaryText.r, green: secondaryText.g, blue: secondaryText.b, opacity: secondaryText.a) }
    public var selectionColor: Color { Color(.sRGB, red: selection.r, green: selection.g, blue: selection.b, opacity: selection.a) }
    public var selectionSurfaceColor: Color { Color(.sRGB, red: selectionSurface.r, green: selectionSurface.g, blue: selectionSurface.b, opacity: selectionSurface.a) }
    public var controlFillColor: Color { Color(.sRGB, red: controlFill.r, green: controlFill.g, blue: controlFill.b, opacity: controlFill.a) }
    public var hoverFillColor: Color { Color(.sRGB, red: hoverFill.r, green: hoverFill.g, blue: hoverFill.b, opacity: hoverFill.a) }
    public var pressedFillColor: Color { Color(.sRGB, red: pressedFill.r, green: pressedFill.g, blue: pressedFill.b, opacity: pressedFill.a) }
    public var separatorColor: Color { Color(.sRGB, red: separator.r, green: separator.g, blue: separator.b, opacity: separator.a) }
    public var borderColor: Color { Color(.sRGB, red: border.r, green: border.g, blue: border.b, opacity: border.a) }
    public var hudBackgroundColor: Color { Color(.sRGB, red: hudBackground.r, green: hudBackground.g, blue: hudBackground.b, opacity: hudBackground.a) }
    public var hudForegroundColor: Color { Color(.sRGB, red: hudForeground.r, green: hudForeground.g, blue: hudForeground.b, opacity: hudForeground.a) }
}

/// Resolves an optional embedded host surface palette cleanly, falling back to
/// standalone `MindMapTheme` adaptive Light/Dark tokens when `nil`.
extension Optional where Wrapped == MindMapSurfacePalette {
    var canvas: Color { self?.canvasColor ?? MindMapTheme.canvas }
    var chrome: Color { self?.chromeColor ?? MindMapTheme.chrome }
    var toolbarBackground: Color { self?.toolbarColor ?? MindMapTheme.toolbarBackground }
    var panel: Color { self?.panelColor ?? MindMapTheme.panel }
    var activeTab: Color { self?.activeTabColor ?? MindMapTheme.activeTab }
    var activeTabBorder: Color { self?.activeTabBorderColor ?? MindMapTheme.activeTabBorder }
    var primaryText: Color { self?.primaryTextColor ?? MindMapTheme.primaryText }
    var secondaryText: Color { self?.secondaryTextColor ?? MindMapTheme.secondaryText }
    var selection: Color { self?.selectionColor ?? MindMapTheme.selection }
    var selectionSurface: Color { self?.selectionSurfaceColor ?? MindMapTheme.selectionSurface }
    var controlFill: Color { self?.controlFillColor ?? MindMapTheme.controlFill }
    var hoverFill: Color { self?.hoverFillColor ?? MindMapTheme.hoverFill }
    var pressedFill: Color { self?.pressedFillColor ?? MindMapTheme.pressedFill }
    var separator: Color { self?.separatorColor ?? MindMapTheme.separator }
    var border: Color { self?.borderColor ?? MindMapTheme.border }
    var hudBackground: Color { self?.hudBackgroundColor ?? MindMapTheme.panel }
    var hudForeground: Color { self?.hudForegroundColor ?? MindMapTheme.primaryText }
}

private struct MindMapSurfacePaletteKey: EnvironmentKey {
    static let defaultValue: MindMapSurfacePalette? = nil
}

private struct XmindLocalizedChineseKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var mindMapSurfacePalette: MindMapSurfacePalette? {
        get { self[MindMapSurfacePaletteKey.self] }
        set { self[MindMapSurfacePaletteKey.self] = newValue }
    }

    /// `true` when embedded in a Chinese host shell (such as AexusReader Study Mode);
    /// standalone `aexus-mind` keeps the default `false` (English).
    var mindMapLocalizedChinese: Bool {
        get { self[XmindLocalizedChineseKey.self] }
        set { self[XmindLocalizedChineseKey.self] = newValue }
    }
}

/// Shared interface tokens. Document palettes remain in MindMapCore; these colors
/// describe application chrome and resolve against the hosting NSAppearance.
public enum MindMapTheme {
    /// Returns `true` when the user's macOS preferred languages include Chinese (disabled inside XCTest unit tests).
    public static var systemPrefersChinese: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil {
            return false
        }
        if let override = env["AEXUS_MIND_LOCALE"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if override.hasPrefix("zh") { return true }
            if override.hasPrefix("en") { return false }
        }
        return Locale.preferredLanguages.contains { $0.lowercased().hasPrefix("zh") }
    }

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ value: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                    green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let lightColor = rgb(light)
        let darkColor = rgb(dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        })
    }

    public static let accent = adaptive(0xE94B45, 0xFF766D)
    /// native mind-map Brand Coral/Red — reserved strictly for brand primary CTAs
    /// (e.g. "+ New Blank Map" in Home Gallery) and brand badges.
    public static let brandAccent = adaptive(0xE64833, 0xFF6B5B)
    public static let brandAccentHover = adaptive(0xD43B26, 0xFF5644)
    /// native mind-map macOS Selection Blue — used for canvas selection rings,
    /// active Inspector tiles, checkboxes, toggles, and active outline/gallery borders.
    public static let selection = adaptive(0x2B7DE9, 0x3E8EF7)
    public static let selectionSurface = selection.opacity(0.12)
    /// Pair these for small primary-action labels; chrome accent stays unchanged.
    public static let prominentFill = adaptive(0xE64833, 0xFF6B5B)
    public static let onAccent = adaptive(0xFFFFFF, 0xFFFFFF)
    public static let accentText = adaptive(0xC4312B, 0xFF766D)
    public static let primaryText = adaptive(0x1F2329, 0xECEEF2)
    public static let secondaryText = adaptive(0x646A73, 0x949BA6)
    public static let canvas = adaptive(0xFFFFFF, 0x1B1C1F)
    public static let chrome = adaptive(0xECEEEF, 0x1E1F22)
    public static let toolbarBackground = adaptive(0xFFFFFF, 0x26282C)
    public static let activeTab = adaptive(0xFFFFFF, 0x282A2E)
    public static let activeTabBorder = adaptive(0xD8DCE2, 0x383B42)
    public static let panel = adaptive(0xFFFFFF, 0x26282C)
    /// Native editing selections use native mind-map Selection Blue.
    public static let controlAccent = selection
    public static let controlSelectionFill = selection.opacity(0.12)
    public static let controlFill = primaryText.opacity(0.035)
    public static let hoverFill = primaryText.opacity(0.055)
    public static let pressedFill = primaryText.opacity(0.085)
    public static let selectionFill = selection.opacity(0.12)
    public static let separator = primaryText.opacity(0.10)
    public static let border = primaryText.opacity(0.14)
    public static let checkboxUncheckedBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.38)
            : NSColor.black.withAlphaComponent(0.28)
    })
    public static let checkboxUncheckedFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.02)
    })
    public static let shadow = Color.black.opacity(0.06)
    public static let quickStyleVeryImportantFill = adaptive(0xE64733, 0xE64733)
    public static let quickStyleImportantFill = adaptive(0xF59E0A, 0xF59E0A)
    public static let quickStyleImportantText = adaptive(0x17171C, 0x17171C)

    public enum Typography {
        public static let toolbar = Font.system(size: 11, weight: .medium)
        public static let control = Font.system(size: 12)
        public static let section = Font.system(size: 11, weight: .semibold)
        public static let heading = Font.system(size: 15, weight: .semibold)
        public static let gallery = Font.system(size: 28, weight: .medium)
        public static let caption = Font.system(size: 11)
    }

    public enum Radius {
        public static let control: CGFloat = 6
        public static let toolbarItem: CGFloat = 7
        public static let card: CGFloat = 9
        public static let popover: CGFloat = 12
        public static let preview: CGFloat = 16
        public static let floatingPanel: CGFloat = 18
        public static let pill: CGFloat = 100
    }

    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 6
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 12
        public static let lg: CGFloat = 16
        public static let xl: CGFloat = 20
        public static let xxl: CGFloat = 24
        public static let xxxl: CGFloat = 32
    }

    public enum Metrics {
        public static let icon: CGFloat = 18
        public static let opticalIcon: CGFloat = 18
        public static let marker: CGFloat = 18
        public static let minimumHitTarget: CGFloat = 32
    }

    public enum ThemeThumbnail {
        public static let renderWidth: CGFloat = 120
        public static let renderHeight: CGFloat = 68
        public static let displayHeight: CGFloat = 68
        public static let cornerRadius: CGFloat = 7
        public static let innerRadius: CGFloat = 6
        public static let selectionRingWidth: CGFloat = 2
        public static let checkmarkBadgeSize: CGFloat = 16
        public static let cacheLimit: Int = 64
    }

    public enum Stroke {
        public static let hairline: CGFloat = 0.5
        public static let border: CGFloat = 1
        public static let selection: CGFloat = 1.5
        public static let icon: CGFloat = 1.45
    }

    public enum Layout {
        public static let inlineInspectorWidth: CGFloat = 280
        public static let inlineInspectorMinPaneWidth: CGFloat = 920
        public static let floatingInspectorWidth: CGFloat = 264
        public static let floatingInspectorInset: CGFloat = 10
        public static let floatingInspectorCornerRadius: CGFloat = 12
        /// Comfortable minimum unobstructed map canvas width when a side panel is open.
        public static let minimumComfortableCanvasWidth: CGFloat = 420
        /// Minimum pane width required so a floating side panel leaves at least
        /// `minimumComfortableCanvasWidth` unobstructed canvas (`264 + 20 + 420 = 704pt`).
        public static var minimumPaneWidthWithSidePanel: CGFloat {
            floatingInspectorWidth + floatingInspectorInset * 2 + minimumComfortableCanvasWidth
        }
        /// Minimum pane width requested from an embedded host when Live Code split view is active
        /// so both the code editor and the live map canvas have comfortable breathing room.
        public static let minimumPaneWidthWithLiveCode: CGFloat = 680
        /// Minimum unobstructed canvas width required to display the full expanded zoom
        /// capsule; narrower unobstructed areas switch to the compact `− % +` HUD.
        public static let compactCanvasControlsThreshold: CGFloat = 280
    }

    public enum Shadow {
        public static let radius: CGFloat = 12
        public static let y: CGFloat = 3
        public static let floatingRadius: CGFloat = 8
        public static let floatingY: CGFloat = 2
    }

    /// One physical pixel on a standard or Retina screen.
    public static func hairline(for displayScale: CGFloat) -> CGFloat {
        displayScale.isFinite && displayScale > 0 ? 1 / displayScale : Stroke.hairline
    }
}

/// Shared projection-layer SwiftUI `Text` builder that strips `{{cN::...}}`
/// delimiters via `MindMapCore.ClozeMarkupProjection` and renders cloze spans
/// with a subtle tinted background and crisp accent underline.
public enum ClozeStyledText {
    public static func text(
        _ raw: String,
        fallback: String = "",
        accent: Color = MindMapTheme.selection,
        underline: Bool = false
    ) -> Text {
        let projected = ClozeMarkupProjection.project(raw)
        if projected.plainText.isEmpty {
            return Text(fallback)
        }
        guard projected.hasClozes else {
            return underline ? Text(projected.plainText).underline() : Text(projected.plainText)
        }
        var attributed = AttributedString(projected.plainText)
        let totalLen = (projected.plainText as NSString).length
        for span in projected.spans {
            guard span.range.location >= 0, NSMaxRange(span.range) <= totalLen,
                  let swiftRange = Range(span.range, in: projected.plainText),
                  let lower = AttributedString.Index(swiftRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(swiftRange.upperBound, within: attributed) else {
                continue
            }
            attributed[lower..<upper].backgroundColor = accent.opacity(0.16)
            attributed[lower..<upper].underlineStyle = Text.LineStyle(pattern: .solid, color: accent.opacity(0.85))
        }
        return Text(attributed)
    }
}

/// Short, interruptible feedback shared by SwiftUI surfaces. The native canvas
/// owns its display-link camera; no timer is started by these value tokens.
public enum MindMapMotion {
    public static let hover = Animation.easeOut(duration: 0.12)
    public static let press = Animation.easeOut(duration: 0.08)
    public static let camera = Animation.timingCurve(1.0 / 3.0, 1, 2.0 / 3.0, 1, duration: 0.28)
    public static let reflow = Animation.spring(response: 0.32, dampingFraction: 0.90, blendDuration: 0.08)
    public static let panel = Animation.easeInOut(duration: 0.20)
    public static let fade = Animation.easeOut(duration: 0.10)

    public static func animation(_ value: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : value
    }
}

/// Shared chrome feedback must also settle in a hidden, non-activating host
/// when no geometry recorder is installed.
@MainActor
private enum ThemeControlMotion {
    static func isSuppressed(reduceMotion: Bool, recordsSnapshot: Bool) -> Bool {
        reduceMotion || recordsSnapshot || NSApp?.activationPolicy() == .prohibited
    }
}

/// Adds tactile feedback without choosing a control's colors or geometry.
@MainActor
public struct MindMapPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var motionDisabled: Bool {
        !enabled || ThemeControlMotion.isSuppressed(
            reduceMotion: reduceMotion, recordsSnapshot: snapshotRecorder != nil
        )
    }

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        return configuration.label
            .opacity(enabled ? (pressed ? 0.88 : 1) : 0.45)
            .scaleEffect(pressed && !motionDisabled ? 0.98 : 1)
            .animation(MindMapMotion.animation(pressed ? MindMapMotion.press : MindMapMotion.reflow,
                                            reduceMotion: motionDisabled), value: pressed)
            .transaction { transaction in
                if motionDisabled {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

/// High-contrast macOS checkbox with crisp borders in both Dark and Light Mode,
/// ensuring unchecked boxes never disappear into dark inspector surfaces.
@MainActor
public struct MindMapCheckboxToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        XmindCheckboxToggleBody(configuration: configuration)
    }
}

public extension ToggleStyle where Self == MindMapCheckboxToggleStyle {
    @MainActor
    static var mindMapCheckbox: MindMapCheckboxToggleStyle { MindMapCheckboxToggleStyle() }
}

@MainActor
private struct XmindCheckboxToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder

    private var motionDisabled: Bool {
        !enabled || ThemeControlMotion.isSuppressed(
            reduceMotion: reduceMotion, recordsSnapshot: snapshotRecorder != nil
        )
    }

    var body: some View {
        let checked = configuration.isOn
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(checked ? MindMapTheme.selection : (hovered && enabled ? MindMapTheme.hoverFill : MindMapTheme.checkboxUncheckedFill))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(checked ? MindMapTheme.selection : MindMapTheme.checkboxUncheckedBorder, lineWidth: 1.5)
                    if checked {
                        Path { path in
                            path.move(to: CGPoint(x: 3.5, y: 7.7))
                            path.addLine(to: CGPoint(x: 6.3, y: 10.6))
                            path.addLine(to: CGPoint(x: 11.6, y: 4.7))
                        }
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(width: 15, height: 15)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovered = $0 && enabled }
        .onChange(of: enabled) { _, value in if !value { hovered = false } }
        .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
        .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: checked)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(checked ? "Checked" : "Unchecked")
    }
}

// ThemePalette is shared by the canvas and export pipeline. Applying a
// palette preserves explicit per-topic overrides and clears the custom
// background so the selected theme's canvas color takes effect.
extension Sheet {
    mutating func applyInspectorPalette(_ palette: ThemePalette) {
        applyTheme(palette)
    }
}

extension Color {
    /// Accept mind-map RGB and RGBA hexadecimal values (also short RGB).
    init?(inspectorHex value: String) {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        let expanded: String
        if hex.count == 3 || hex.count == 4 {
            expanded = hex.map { String(repeating: String($0), count: 2) }.joined()
        } else {
            expanded = hex
        }
        guard expanded.count == 6 || expanded.count == 8,
              let bits = UInt32(expanded, radix: 16) else { return nil }
        let rgba = expanded.count == 8 ? bits : (bits << 8) | 0xFF
        self.init(.sRGB,
                  red: Double((rgba >> 24) & 255) / 255,
                  green: Double((rgba >> 16) & 255) / 255,
                  blue: Double((rgba >> 8) & 255) / 255,
                  opacity: Double(rgba & 255) / 255)
    }

    @MainActor var inspectorHex: String? {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> Int {
            guard component.isFinite else { return 0 }
            return Int((min(max(component, 0), 1) * 255).rounded())
        }
        let base = String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
        return rgb.alphaComponent < 0.999 ? base + String(format: "%02X", byte(rgb.alphaComponent)) : base
    }
}


@MainActor
private enum InspectorPreviewCache {
    struct Sample {
        let layout: LayoutResult
        let scene: StructureScene
        let root: UUID
        let order: [UUID]
        let depth: [UUID: Int]
        let branch: [UUID: Int]
        let bounds: CGRect
    }

    // Build only the requested structure. Opening one inspector thumbnail must
    // not synchronously lay out the entire catalog on the main thread.
    // Skeleton has a finite set of cases, so this cache stays naturally bounded.
    private static var samples: [Skeleton: Sample] = [:]

    static func sample(for skeleton: Skeleton) -> Sample {
        if let cached = samples[skeleton] { return cached }
        let root = Topic(title: "Map", children: (0..<4).map { index in
            Topic(title: ["Plan", "Explore", "Build", "Review"][index],
                  children: (0..<(index == 1 ? 1 : 2)).map { _ in Topic(title: "Idea") })
        })
        var sheet = Sheet(title: skeleton.title, root: root)
        sheet.skeleton = skeleton
        sheet.options.compact = true
        let layout = MindLayout.compute(sheet)
        let scene = StructureGeometry.compute(sheet, layout: layout)
        var depth: [UUID: Int] = [root.id: 0]
        var branch: [UUID: Int] = [:]
        var order = [root.id]
        for (index, topic) in root.children.enumerated() {
            var stack: [(Topic, Int)] = [(topic, 1)]
            while let (node, level) = stack.popLast() {
                depth[node.id] = level
                branch[node.id] = index
                order.append(node.id)
                stack.append(contentsOf: node.children.reversed().map { ($0, level + 1) })
            }
        }
        var bounds = layout.bounds
        func include(_ point: CGPoint) {
            guard point.x.isFinite, point.y.isFinite else { return }
            bounds = bounds.union(CGRect(x: point.x, y: point.y, width: 0.01, height: 0.01))
        }
        for connection in scene.connections { for point in connection.points { include(point) } }
        for decoration in scene.decorations {
            if let rect = decoration.rect, !rect.isNull, !rect.isInfinite { bounds = bounds.union(rect) }
            for point in decoration.points { include(point) }
        }
        let sample = Sample(layout: layout, scene: scene, root: root.id,
                            order: order, depth: depth, branch: branch, bounds: bounds)
        samples[skeleton] = sample
        return sample
    }
}

/// A compact live preview based on the same layout and path data used by
/// MapCanvas, export and presentation. All supported structures therefore
/// reflect the current solver, including its matrix cells, fishbone ribs,
/// hierarchy buses, braces, and timeline axes.
@MainActor
struct InspectorStructureThumbnail: View {
    let skeleton: Skeleton
    let palette: ThemePalette
    /// Skeleton cards show crisp high-contrast geometry with an accent root node;
    /// palette cards retain the map's colors.
    var monochrome: Bool = false
    /// Optional neutral ink lets compact dark previews raise contrast while
    /// preserving the existing light appearance, geometry and palette previews.
    var monochromeInk: Color? = nil
    /// Optional root accent color for monochrome structure diagrams (defaults to `surface.selection`).
    var accentRootColor: Color? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mindMapSurfacePalette) private var surface

    var body: some View {
        let sample = InspectorPreviewCache.sample(for: skeleton)
        let darkCanvas: Bool = {
            if monochrome {
                return surface?.isDark ?? (colorScheme == .dark)
            }
            let canvasColor = Color(inspectorHex: palette.canvas) ?? .white
            return NSColor(canvasColor).usingColorSpace(.sRGB).map {
                $0.redComponent * 0.2126 + $0.greenComponent * 0.7152 + $0.blueComponent * 0.0722 < 0.4
            } ?? false
        }()
        let canvasColor: Color = monochrome
            ? (darkCanvas ? Color(nsColor: CanvasHostSurface.darkAdaptivePaper.nsColor) : surface.panel)
            : (Color(inspectorHex: palette.canvas) ?? .white)
        // Match the main renderer's solid Classic main-topic fill.
        let firstLevelOpacity: Double = palette.usesSolidMainTopics ? 1 : (darkCanvas ? 0.20 : 0.17)
        let paperEdge = (darkCanvas ? Color.white : Color.black).opacity(darkCanvas ? 0.14 : 0.10)
        let hairline = MindMapTheme.hairline(for: displayScale)
        let resolvedAccent = accentRootColor ?? surface.selection
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard !sample.bounds.isNull, !sample.bounds.isInfinite,
                  sample.bounds.width > 0, sample.bounds.height > 0,
                  size.width > 12, size.height > 12 else { return }
            let pad: CGFloat = monochrome ? 7 : MindMapTheme.Spacing.xs
            let scale = min((size.width - 2 * pad) / sample.bounds.width,
                            (size.height - 2 * pad) / sample.bounds.height)
            guard scale.isFinite, scale > 0 else { return }
            let dx = (size.width - sample.bounds.width * scale) / 2 - sample.bounds.minX * scale
            let dy = (size.height - sample.bounds.height * scale) / 2 - sample.bounds.minY * scale
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + dx, y: p.y * scale + dy) }
            func rect(_ r: CGRect) -> CGRect {
                CGRect(x: r.minX * scale + dx, y: r.minY * scale + dy,
                       width: r.width * scale, height: r.height * scale)
            }
            let neutralInk = monochromeInk ?? surface.primaryText
            let rootColor = monochrome ? resolvedAccent : (Color(inspectorHex: palette.root) ?? .primary)
            let textColor = monochrome ? neutralInk : (Color(inspectorHex: palette.topicText) ?? .primary)
            func ink(_ id: UUID) -> Color {
                if monochrome { return neutralInk.opacity(darkCanvas ? 0.62 : 0.50) }
                guard let index = sample.branch[id], !palette.branches.isEmpty else { return rootColor }
                return Color(inspectorHex: palette.branches[index % palette.branches.count]) ?? rootColor
            }
            func decorationInk(_ owner: UUID) -> Color {
                // Match the canvas and export: root-owned rails and cells use
                // topic ink, not the root fill (notably different in dark themes).
                owner == sample.root ? textColor : ink(owner)
            }
            func strokePoints(_ points: [CGPoint], color: Color, width: CGFloat) {
                guard let first = points.first, points.count > 1 else { return }
                var path = Path()
                path.move(to: point(first))
                for p in points.dropFirst() { path.addLine(to: point(p)) }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }

            // Matrix cell/header backgrounds first; never obscure topology.
            for decoration in sample.scene.decorations {
                guard let r = decoration.rect, !r.isNull, !r.isInfinite else { continue }
                let region = rect(r)
                let color = decorationInk(decoration.owner)
                switch decoration.kind {
                case .matrixCell:
                    context.fill(Path(region), with: .color(color.opacity(darkCanvas ? 0.08 : 0.05)))
                    context.stroke(Path(region), with: .color(color.opacity(0.32)), lineWidth: hairline)
                case .matrixHeader:
                    context.fill(Path(region), with: .color(color.opacity(darkCanvas ? 0.22 : 0.14)))
                    context.stroke(Path(region), with: .color(color.opacity(0.52)), lineWidth: hairline)
                default: break
                }
            }
            for connection in sample.scene.connections {
                guard let first = connection.points.first, connection.points.count > 1 else { continue }
                var path = Path()
                path.move(to: point(first))
                if connection.kind == .cubic && connection.points.count == 4 {
                    path.addCurve(to: point(connection.points[3]), control1: point(connection.points[1]), control2: point(connection.points[2]))
                } else {
                    for p in connection.points.dropFirst() { path.addLine(to: point(p)) }
                }
                let primaryBranch = (sample.depth[connection.child] ?? 1) == 1
                let width: CGFloat = monochrome ? (primaryBranch ? 1.35 : 0.95) : (primaryBranch ? 1.45 : 0.95)
                let strokeColor = monochrome
                    ? (primaryBranch ? resolvedAccent.opacity(darkCanvas ? 0.72 : 0.62) : neutralInk.opacity(darkCanvas ? 0.50 : 0.42))
                    : ink(connection.child)
                context.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            for decoration in sample.scene.decorations {
                let color = decorationInk(decoration.owner)
                switch decoration.kind {
                case .spine, .axis:
                    strokePoints(decoration.points, color: monochrome ? resolvedAccent.opacity(0.85) : color.opacity(0.90), width: MindMapTheme.Stroke.icon)
                case .bracket, .bus:
                    strokePoints(decoration.points, color: color.opacity(monochrome ? 0.72 : 0.72), width: 1.3)
                case .tick:
                    strokePoints(decoration.points, color: color.opacity(0.75), width: 1.1)
                case .matrixCell, .matrixHeader:
                    break
                }
            }
            for id in sample.order {
                guard let frame = sample.layout.frames[id] else { continue }
                let nodeRect = rect(frame)
                let level = sample.depth[id] ?? 0
                let nodeInk = ink(id)
                let shape = Path(roundedRect: nodeRect, cornerRadius: min(3.5, nodeRect.height * 0.27))
                if monochrome {
                    if level == 0 {
                        context.fill(shape, with: .color(resolvedAccent))
                        // Crisp white micro-bar inside accent root node
                        let barW = max(4, nodeRect.width * 0.55)
                        let barH = min(2.0, max(1.2, nodeRect.height * 0.22))
                        let bar = CGRect(x: nodeRect.midX - barW * 0.5, y: nodeRect.midY - barH * 0.5, width: barW, height: barH)
                        context.fill(Path(roundedRect: bar, cornerRadius: barH * 0.5), with: .color(Color.white.opacity(0.90)))
                    } else if level == 1 {
                        context.fill(shape, with: .color(canvasColor))
                        context.fill(shape, with: .color(resolvedAccent.opacity(darkCanvas ? 0.22 : 0.14)))
                        context.stroke(shape, with: .color(resolvedAccent.opacity(darkCanvas ? 0.65 : 0.52)), lineWidth: 0.9)
                    } else {
                        context.fill(shape, with: .color(canvasColor))
                        context.fill(shape, with: .color(neutralInk.opacity(darkCanvas ? 0.20 : 0.12)))
                        context.stroke(shape, with: .color(neutralInk.opacity(darkCanvas ? 0.45 : 0.34)), lineWidth: 0.75)
                    }
                } else if id == sample.root {
                    context.fill(shape, with: .color(rootColor))
                } else if level == 1 {
                    context.fill(shape, with: .color(nodeInk.opacity(firstLevelOpacity)))
                    context.stroke(shape, with: .color(nodeInk), lineWidth: 0.7)
                } else {
                    context.fill(shape, with: .color(canvasColor))
                    context.stroke(shape, with: .color(nodeInk.opacity(0.95)), lineWidth: 0.85)
                }
                if !monochrome && nodeRect.width >= 8 && nodeRect.height >= 4 {
                    let lineWidth = min(nodeRect.width * 0.54, 20)
                    let line = CGRect(x: nodeRect.midX - lineWidth / 2, y: nodeRect.midY - 0.6, width: lineWidth, height: 1.2)
                    let label = id == sample.root ? (Color(inspectorHex: palette.rootText) ?? .white) : textColor
                    context.fill(Path(roundedRect: line, cornerRadius: 0.6), with: .color(label.opacity(level == 0 ? 0.92 : 0.65)))
                }
            }
        }
        .background(canvasColor)
        .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                .strokeBorder(paperEdge, lineWidth: hairline)
        }
        .accessibilityHidden(true)
    }
}

/// Bounded `CGImage` cache for miniature theme gallery previews so Inspector scrolling
/// and hovering perform zero per-frame CoreGraphics redraws.
@MainActor
private final class InspectorPaletteThumbnailCache {
    static let shared = InspectorPaletteThumbnailCache()

    private final class Box: NSObject {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = MindMapTheme.ThemeThumbnail.cacheLimit
        return c
    }()

    func image(for palette: ThemePalette, scale: CGFloat) -> CGImage? {
        let clampedScale = max(1, min(3, scale.isFinite ? scale : 2))
        let bucket = Int((clampedScale * 100).rounded())
        let key = "\(palette.id)@\(bucket)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.image
        }
        guard let rendered = Self.render(palette: palette, scale: clampedScale) else {
            return nil
        }
        cache.setObject(Box(rendered), forKey: key)
        return rendered
    }

    private static func cgColor(_ hex: String, alpha: CGFloat = 1.0, fallback: CGColor) -> CGColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return fallback }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    private static func cornerRadius(for shape: String, height: CGFloat, defaultRadius: CGFloat) -> CGFloat {
        switch shape.lowercased() {
        case "pill", "capsule": return height * 0.5
        case "rect", "rectangle": return 1.5
        default: return defaultRadius
        }
    }

    private static func render(palette: ThemePalette, scale: CGFloat) -> CGImage? {
        let w = MindMapTheme.ThemeThumbnail.renderWidth
        let h = MindMapTheme.ThemeThumbnail.renderHeight
        let pxW = max(1, Int((w * scale).rounded()))
        let pxH = max(1, Int((h * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        // Top-down logical coordinates (0, 0) at top-left, (w, h) at bottom-right.
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        let canvasRect = CGRect(x: 0, y: 0, width: w, height: h)
        let canvasColor = cgColor(palette.canvas, fallback: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        let rootColor = cgColor(palette.root, fallback: CGColor(srgbRed: 0.16, green: 0.22, blue: 0.34, alpha: 1))
        let rootTextColor = cgColor(palette.rootText, alpha: 0.94, fallback: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.94))
        let topicTextColor = cgColor(palette.topicText, alpha: 0.80, fallback: CGColor(srgbRed: 0.15, green: 0.16, blue: 0.20, alpha: 0.80))
        let subtopicTextColor = cgColor(palette.topicText, alpha: 0.62, fallback: CGColor(srgbRed: 0.15, green: 0.16, blue: 0.20, alpha: 0.62))
        let branchHexes = palette.branches.isEmpty ? ["#5B8DEF"] : palette.branches

        // 1. Authentic paper canvas background (never flattened to dark gray).
        ctx.setFillColor(canvasColor)
        ctx.fill(canvasRect)

        // 2. Layout specification for 6 asymmetric organic branches (3 right, 3 left).
        let rootRect = CGRect(x: 44.0, y: 26.5, width: 32.0, height: 15.0)
        struct BranchSpec {
            let side: CGFloat // +1 right, -1 left
            let startY: CGFloat
            let endY: CGFloat
            let mainX: CGFloat
            let mainW: CGFloat
            let mainH: CGFloat
            let hasSubtopic: Bool
        }
        let specs: [BranchSpec] = [
            // Right side (branches 0, 1, 2) — bottom-right stays clear of the optional adaptive corner fold
            BranchSpec(side: 1, startY: 31.5, endY: 14.0, mainX: 88.5, mainW: 16.5, mainH: 8.5, hasSubtopic: true),
            BranchSpec(side: 1, startY: 34.0, endY: 33.5, mainX: 91.0, mainW: 18.0, mainH: 8.5, hasSubtopic: false),
            BranchSpec(side: 1, startY: 36.5, endY: 51.5, mainX: 86.5, mainW: 16.5, mainH: 8.5, hasSubtopic: false),
            // Left side (branches 3, 4, 5)
            BranchSpec(side: -1, startY: 31.5, endY: 15.0, mainX: 15.0, mainW: 16.5, mainH: 8.5, hasSubtopic: true),
            BranchSpec(side: -1, startY: 34.0, endY: 34.5, mainX: 11.0, mainW: 17.5, mainH: 8.5, hasSubtopic: false),
            BranchSpec(side: -1, startY: 36.5, endY: 53.5, mainX: 15.5, mainW: 16.5, mainH: 8.5, hasSubtopic: true),
        ]

        // 3. Draw branches (tapered ribbon when palette.defaultTapered, else crisp cubic curve).
        for (idx, spec) in specs.enumerated() {
            let hex = branchHexes[idx % branchHexes.count]
            let bColor = cgColor(hex, fallback: rootColor)
            let p0 = CGPoint(x: spec.side > 0 ? rootRect.maxX - 1.5 : rootRect.minX + 1.5, y: spec.startY)
            let p3 = CGPoint(x: spec.side > 0 ? spec.mainX + 0.5 : spec.mainX + spec.mainW - 0.5, y: spec.endY)
            let dx = p3.x - p0.x
            let c1 = CGPoint(x: p0.x + dx * 0.48, y: p0.y)
            let c2 = CGPoint(x: p0.x + dx * 0.52, y: p3.y)

            if palette.defaultTapered {
                drawTaperedCurve(ctx: ctx, p0: p0, c1: c1, c2: c2, p3: p3, startWidth: 2.7, endWidth: 1.05, color: bColor)
            } else {
                ctx.saveGState()
                ctx.setStrokeColor(bColor)
                ctx.setLineWidth(1.45)
                ctx.setLineCap(.round)
                ctx.beginPath()
                ctx.move(to: p0)
                ctx.addCurve(to: p3, control1: c1, control2: c2)
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Optional subtopic stub reflecting palette.subtopicShape
            if spec.hasSubtopic {
                let subStart = CGPoint(x: spec.side > 0 ? spec.mainX + spec.mainW : spec.mainX, y: spec.endY)
                let subGap: CGFloat = 3.2
                let stubW: CGFloat = 6.8
                let subX = spec.side > 0 ? subStart.x + subGap : subStart.x - subGap - stubW
                let subEnd = CGPoint(x: spec.side > 0 ? subX : subX + stubW, y: spec.endY)

                ctx.saveGState()
                ctx.setStrokeColor(bColor)
                ctx.setLineWidth(0.95)
                ctx.setLineCap(.round)
                ctx.beginPath()
                ctx.move(to: subStart)
                ctx.addLine(to: subEnd)
                ctx.strokePath()
                ctx.restoreGState()

                if palette.subtopicShape.lowercased() == "underline" {
                    ctx.saveGState()
                    ctx.setStrokeColor(bColor)
                    ctx.setLineWidth(1.0)
                    ctx.setLineCap(.round)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: subX, y: spec.endY + 1.5))
                    ctx.addLine(to: CGPoint(x: subX + stubW, y: spec.endY + 1.5))
                    ctx.strokePath()
                    // Micro text bar above underline
                    let bar = CGRect(x: subX + 0.8, y: spec.endY - 1.4, width: stubW - 1.6, height: 1.4)
                    ctx.setFillColor(subtopicTextColor)
                    ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 0.7, cornerHeight: 0.7, transform: nil))
                    ctx.fillPath()
                    ctx.restoreGState()
                } else {
                    let subH: CGFloat = 4.8
                    let subRect = CGRect(x: subX, y: spec.endY - subH * 0.5, width: stubW, height: subH)
                    let subR = cornerRadius(for: palette.subtopicShape, height: subH, defaultRadius: 1.6)
                    let subPath = CGPath(roundedRect: subRect, cornerWidth: subR, cornerHeight: subR, transform: nil)
                    ctx.saveGState()
                    ctx.setFillColor(cgColor(hex, alpha: palette.isDark ? 0.22 : 0.14, fallback: bColor))
                    ctx.addPath(subPath)
                    ctx.fillPath()
                    ctx.setStrokeColor(cgColor(hex, alpha: 0.75, fallback: bColor))
                    ctx.setLineWidth(0.7)
                    ctx.addPath(subPath)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
        }

        // 4. Draw main topics respecting palette.mainShape and palette.usesSolidMainTopics.
        for (idx, spec) in specs.enumerated() {
            let hex = branchHexes[idx % branchHexes.count]
            let bColor = cgColor(hex, fallback: rootColor)
            let rect = CGRect(x: spec.mainX, y: spec.endY - spec.mainH * 0.5, width: spec.mainW, height: spec.mainH)
            let r = cornerRadius(for: palette.mainShape, height: spec.mainH, defaultRadius: 2.6)
            let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

            ctx.saveGState()
            if palette.defaultShadow {
                ctx.setShadow(offset: CGSize(width: 0, height: -0.8), blur: 1.6,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: palette.isDark ? 0.34 : 0.12))
            }
            if palette.usesSolidMainTopics {
                ctx.setFillColor(bColor)
                ctx.addPath(path)
                ctx.fillPath()
            } else {
                // Paint opaque canvas under tint so branch curve never bleeds through
                ctx.setFillColor(canvasColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setFillColor(cgColor(hex, alpha: palette.isDark ? 0.24 : 0.16, fallback: bColor))
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(bColor)
                ctx.setLineWidth(0.95)
                ctx.addPath(path)
                ctx.strokePath()
            }
            ctx.restoreGState()

            // Crisp micro-text bar inside main topic
            let barW = spec.mainW * 0.58
            let barH: CGFloat = 1.9
            let barRect = CGRect(x: rect.midX - barW * 0.5, y: rect.midY - barH * 0.5, width: barW, height: barH)
            let textColor: CGColor
            if palette.usesSolidMainTopics {
                textColor = cgColor(ThemePalette.contrastingTextHex(for: hex), alpha: 0.92, fallback: rootTextColor)
            } else {
                textColor = topicTextColor
            }
            ctx.setFillColor(textColor)
            ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: barH * 0.5, cornerHeight: barH * 0.5, transform: nil))
            ctx.fillPath()
        }

        // 5. Bold central topic respecting palette.rootShape & palette.defaultShadow.
        let rootR = cornerRadius(for: palette.rootShape, height: rootRect.height, defaultRadius: 4.0)
        let rootPath = CGPath(roundedRect: rootRect, cornerWidth: rootR, cornerHeight: rootR, transform: nil)
        ctx.saveGState()
        if palette.defaultShadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -1.4), blur: 3.0,
                          color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: palette.isDark ? 0.42 : 0.20))
        }
        ctx.setFillColor(rootColor)
        ctx.addPath(rootPath)
        ctx.fillPath()
        ctx.restoreGState()

        let rootBarW: CGFloat = 19.0
        let rootBarH: CGFloat = 2.6
        let rootBar = CGRect(x: rootRect.midX - rootBarW * 0.5, y: rootRect.midY - rootBarH * 0.5, width: rootBarW, height: rootBarH)
        ctx.setFillColor(rootTextColor)
        ctx.addPath(CGPath(roundedRect: rootBar, cornerWidth: rootBarH * 0.5, cornerHeight: rootBarH * 0.5, transform: nil))
        ctx.fillPath()

        // 6. Crisp inner hairline border.
        let hairline = 1.0 / scale
        let innerEdge = palette.isDark
            ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12)
            : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10)
        ctx.setStrokeColor(innerEdge)
        ctx.setLineWidth(hairline)
        let borderRect = canvasRect.insetBy(dx: hairline * 0.5, dy: hairline * 0.5)
        let borderR = max(0, MindMapTheme.ThemeThumbnail.innerRadius - hairline * 0.5)
        ctx.addPath(CGPath(roundedRect: borderRect, cornerWidth: borderR, cornerHeight: borderR, transform: nil))
        ctx.strokePath()

        return ctx.makeImage()
    }

    /// Samples a cubic Bezier into a smooth tapered ribbon polygon.
    private static func drawTaperedCurve(
        ctx: CGContext,
        p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint,
        startWidth: CGFloat, endWidth: CGFloat,
        color: CGColor
    ) {
        let steps = 14
        var upper: [CGPoint] = []
        var lower: [CGPoint] = []
        upper.reserveCapacity(steps + 1)
        lower.reserveCapacity(steps + 1)

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let mt = 1 - t
            let x = mt * mt * mt * p0.x + 3 * mt * mt * t * c1.x + 3 * mt * t * t * c2.x + t * t * t * p3.x
            let y = mt * mt * mt * p0.y + 3 * mt * mt * t * c1.y + 3 * mt * t * t * c2.y + t * t * t * p3.y
            let tx = 3 * mt * mt * (c1.x - p0.x) + 6 * mt * t * (c2.x - c1.x) + 3 * t * t * (p3.x - c2.x)
            let ty = 3 * mt * mt * (c1.y - p0.y) + 6 * mt * t * (c2.y - c1.y) + 3 * t * t * (p3.y - c2.y)
            let len = max(0.001, hypot(tx, ty))
            let nx = -ty / len
            let ny = tx / len
            let halfW = (startWidth + (endWidth - startWidth) * t) * 0.5
            upper.append(CGPoint(x: x + nx * halfW, y: y + ny * halfW))
            lower.append(CGPoint(x: x - nx * halfW, y: y - ny * halfW))
        }

        let path = CGMutablePath()
        path.move(to: upper[0])
        for pt in upper.dropFirst() { path.addLine(to: pt) }
        for pt in lower.reversed() { path.addLine(to: pt) }
        path.closeSubpath()

        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// Purpose-built miniature mind-map illustration for Inspector Color Theme cards.
/// Always displays the theme's authentic canvas and branch palette without dog-ear overlays.
@MainActor
struct InspectorPaletteThumbnail: View {
    let palette: ThemePalette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let cgImage = InspectorPaletteThumbnailCache.shared.image(
                for: palette,
                scale: displayScale
            ) {
                Image(decorative: cgImage, scale: max(1, displayScale))
                    .resizable()
                    .interpolation(.high)
            } else {
                Color(inspectorHex: palette.canvas) ?? MindMapTheme.panel
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.ThemeThumbnail.innerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct InspectorStructureCategory: Identifiable, Sendable {
    let title: String
    let skeletons: [Skeleton]
    var id: String { title }
    static let all: [Self] = {
        let preferred = ["Mind Maps", "Hierarchy", "Timelines", "Cause & Effect", "Tables"]
        let groups = Dictionary(grouping: Skeleton.allCases, by: \.family)
        let names = preferred.filter { groups[$0] != nil } + groups.keys.filter { !preferred.contains($0) }.sorted()
        let preferredOrder = ["mindmap", "clockwise", "counterclockwise", "left", "right", "logic", "logicLeft", "bracket", "bracketLeft", "organization", "organizationUp", "tree", "treeLeft", "timelineHorizontal", "timelineHorizontalUp", "timelineHorizontalDown", "timelineVertical", "fishboneLeft", "fishboneRight", "matrix", "matrixColumn", "treeTable", "treeTableVertical"]
        let ranks = Dictionary(uniqueKeysWithValues: preferredOrder.enumerated().map { ($1, $0) })
        return names.map { name in
            let sorted = (groups[name] ?? []).sorted { a, b in
                let x = ranks[a.rawValue] ?? Int.max, y = ranks[b.rawValue] ?? Int.max
                return x == y ? a.title < b.title : x < y
            }
            return .init(title: name, skeletons: sorted)
        }
    }()
}

@MainActor
struct InspectorStructureGallery: View {
    var selected: Skeleton?
    var mixed: Bool = false
    var allowsInheritance: Bool = false
    let palette: ThemePalette
    var onSelect: (Skeleton?) -> Void
    var onClose: () -> Void
    var showsUndoHint: Bool = true
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.mindMapSurfacePalette) private var surface

    private var motionDisabled: Bool {
        ThemeControlMotion.isSuppressed(
            reduceMotion: reduceMotion, recordsSnapshot: snapshotRecorder != nil
        )
    }

    private var filteredCategories: [InspectorStructureCategory] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return InspectorStructureCategory.all }
        return InspectorStructureCategory.all.compactMap { category in
            let matches = category.skeletons.filter { skeleton in
                [category.title, skeleton.title, skeleton.rawValue, skeleton.explanation]
                    .contains { $0.localizedCaseInsensitiveContains(term) }
            }
            return matches.isEmpty ? nil : .init(title: category.title, skeletons: matches)
        }
    }

    private var separator: some View {
        Rectangle()
            .fill(MindMapTheme.separator)
            .frame(height: MindMapTheme.hairline(for: displayScale))
            .accessibilityHidden(true)
    }

    private func localizedCategoryTitle(_ title: String) -> String {
        guard zh else { return title }
        switch title {
        case "Mind Map": return "思维导图"
        case "Logic Chart": return "逻辑图"
        case "Brace Map": return "括号图"
        case "Org Chart": return "组织结构图"
        case "Tree Chart": return "树形图"
        case "Timeline": return "时间轴"
        case "Fishbone": return "鱼骨图"
        case "Matrix & Table": return "矩阵与表格"
        default: return title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: MindMapTheme.Spacing.md) {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(zh ? "选择结构" : "Choose Structure")
                        .font(MindMapTheme.Typography.heading)
                        .foregroundStyle(surface.primaryText)
                    Text(zh ? "共 \(Skeleton.allCases.count) 种结构布局方式" : "\(Skeleton.allCases.count) ways to arrange your ideas")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(surface.secondaryText)
                }
                Spacer(minLength: MindMapTheme.Spacing.sm)
                Button(action: onClose) {
                    MindMapIcon(.close, size: MindMapTheme.Metrics.opticalIcon)
                        .foregroundStyle(surface.secondaryText)
                        .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                               height: MindMapTheme.Metrics.minimumHitTarget)
                        .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
                }
                .buttonStyle(MindMapPressStyle())
                .help(zh ? "关闭结构选择器 · Esc" : "Close structure picker · Esc")
                .accessibilityLabel(zh ? "关闭结构选择器" : "Close structure picker")
            }
            .padding(MindMapTheme.Spacing.lg)

            HStack(spacing: MindMapTheme.Spacing.sm) {
                MindMapIcon(.search, size: MindMapTheme.Metrics.opticalIcon)
                    .foregroundStyle(surface.secondaryText)
                TextField(zh ? "搜索结构" : "Search structures", text: $query)
                    .textFieldStyle(.plain)
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(surface.primaryText)
                    .focused($searchFocused)
                    .onSubmit {
                        let matches = filteredCategories.flatMap(\.skeletons)
                        if matches.count == 1, let match = matches.first {
                            onSelect(match)
                            onClose()
                        }
                    }
                    .accessibilityLabel(zh ? "搜索结构" : "Search structures")
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    MindMapIcon(.close, size: 14)
                        .foregroundStyle(surface.secondaryText)
                        .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                               height: MindMapTheme.Metrics.minimumHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MindMapPressStyle())
                .opacity(query.isEmpty ? 0 : 1)
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled),
                           value: query.isEmpty)
                .disabled(query.isEmpty)
                .accessibilityHidden(query.isEmpty)
                .accessibilityLabel(zh ? "清空结构搜索" : "Clear structure search")
            }
            .padding(.leading, MindMapTheme.Spacing.sm)
            .background(surface.controlFill,
                        in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control)
                    .strokeBorder(searchFocused ? surface.selection : surface.border,
                                  lineWidth: MindMapTheme.Stroke.border)
            }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled),
                       value: searchFocused)
            .padding(.horizontal, MindMapTheme.Spacing.lg)
            .padding(.bottom, MindMapTheme.Spacing.md)

            separator
            ScrollView {
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                    if allowsInheritance {
                        Button {
                            onSelect(nil)
                            onClose()
                        } label: {
                            HStack(spacing: MindMapTheme.Spacing.sm) {
                                MindMapIcon(.subtopic)
                                    .foregroundStyle(surface.secondaryText)
                                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                                    Text(zh ? "继承父级结构" : "Inherit from parent")
                                        .font(MindMapTheme.Typography.control)
                                        .foregroundStyle(surface.primaryText)
                                    Text(zh ? "跟随父分支的结构布局。" : "Follow the parent branch's structure.")
                                        .font(MindMapTheme.Typography.caption)
                                        .foregroundStyle(surface.secondaryText)
                                }
                                Spacer(minLength: MindMapTheme.Spacing.sm)
                                if selected == nil && !mixed {
                                    MindMapIcon(.check, size: MindMapTheme.Metrics.opticalIcon)
                                        .foregroundStyle(surface.selection)
                                }
                            }
                            .padding(MindMapTheme.Spacing.md)
                        }
                        .buttonStyle(InspectorStructureTileStyle(selected: selected == nil && !mixed))
                        .accessibilityLabel(zh ? "继承父级结构" : "Inherit from parent")
                        .accessibilityHint(zh ? "移除当前分支的独立结构覆盖。" : "Remove this branch's structure override.")
                        .accessibilityAddTraits(selected == nil && !mixed ? .isSelected : [])
                    }

                    if filteredCategories.isEmpty {
                        VStack(spacing: MindMapTheme.Spacing.sm) {
                            MindMapIcon(.search)
                                .foregroundStyle(surface.secondaryText)
                            Text(zh ? "没有匹配的结构" : "No matching structures")
                                .font(MindMapTheme.Typography.heading)
                                .foregroundStyle(surface.primaryText)
                            Text(zh ? "请尝试输入其他结构名称或分类。" : "Try a structure name or category.")
                                .font(MindMapTheme.Typography.control)
                                .foregroundStyle(surface.secondaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, MindMapTheme.Spacing.xxxl)
                    }

                    ForEach(filteredCategories) { category in
                        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                            Text(localizedCategoryTitle(category.title))
                                .font(MindMapTheme.Typography.section)
                                .foregroundStyle(surface.secondaryText)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: MindMapTheme.Spacing.sm), count: 3),
                                      spacing: MindMapTheme.Spacing.sm) {
                                ForEach(category.skeletons, id: \.self) { skeleton in
                                    structureCard(skeleton)
                                }
                            }
                        }
                    }
                }
                .padding(MindMapTheme.Spacing.lg)
            }
            .scrollIndicators(.automatic)
            if showsUndoHint {
                separator
                HStack(spacing: MindMapTheme.Spacing.sm) {
                    MindMapIcon(.undo, size: 14)
                    Text(zh ? "结构更改支持随时撤销。" : "Changes can be undone.")
                        .font(MindMapTheme.Typography.caption)
                    Spacer()
                }
                .foregroundStyle(surface.secondaryText)
                .padding(.horizontal, MindMapTheme.Spacing.lg)
                .padding(.vertical, MindMapTheme.Spacing.md)
            }
        }
        .frame(width: 480, height: allowsInheritance ? 640 : 600)
        .background(surface.panel)
        .tint(surface.selection)
        .accentColor(surface.selection)
        .onAppear { searchFocused = true }
        .onExitCommand(perform: onClose)
        .transaction { transaction in
            if motionDisabled {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func structureCard(_ skeleton: Skeleton) -> some View {
        let active = !mixed && selected == skeleton
        return Button {
            onSelect(skeleton)
            onClose()
        } label: {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                InspectorStructureThumbnail(skeleton: skeleton, palette: palette, monochrome: true)
                    .frame(height: 72)
                    .overlay(alignment: .topTrailing) {
                        if active {
                            MindMapIcon(.check, size: 12)
                                .foregroundStyle(Color.white)
                                .frame(width: 20, height: 20)
                                .background(MindMapTheme.controlAccent, in: Circle())
                                .padding(MindMapTheme.Spacing.xxs)
                                .accessibilityHidden(true)
                        }
                    }
                Text(skeleton.title)
                    .font(MindMapTheme.Typography.section)
                    .foregroundStyle(active ? MindMapTheme.controlAccent : MindMapTheme.primaryText)
                    .lineLimit(2)
                    .frame(height: 28, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(MindMapTheme.Spacing.xs)
        }
        .buttonStyle(InspectorStructureTileStyle(selected: active))
        .help(skeleton.explanation)
        .accessibilityLabel(skeleton.title)
        .accessibilityHint(skeleton.explanation)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor
private struct InspectorStructureTileStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        InspectorStructureTileBody(label: configuration.label, selected: selected,
                                   pressed: configuration.isPressed)
    }
}

@MainActor
private struct InspectorStructureTileBody<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.mindMapSurfacePalette) private var surface

    private var motionDisabled: Bool {
        !enabled || ThemeControlMotion.isSuppressed(
            reduceMotion: reduceMotion, recordsSnapshot: snapshotRecorder != nil
        )
    }

    var body: some View {
        let isHovered = enabled && hovered
        let isPressed = enabled && pressed
        let shape = RoundedRectangle(cornerRadius: MindMapTheme.Radius.card)
        return label
            .background {
                shape.fill(selected ? MindMapTheme.controlSelectionFill : MindMapTheme.panel)
                    .overlay {
                        shape.fill(isPressed ? MindMapTheme.pressedFill
                                   : isHovered ? MindMapTheme.hoverFill : .clear)
                    }
            }
            .overlay {
                shape.strokeBorder(selected ? MindMapTheme.controlAccent : MindMapTheme.border,
                                   lineWidth: selected ? MindMapTheme.Stroke.border
                                   : MindMapTheme.hairline(for: displayScale))
                    .allowsHitTesting(false)
            }
            .shadow(color: isHovered ? MindMapTheme.shadow : .clear,
                    radius: 8, y: 2)
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(isPressed && !motionDisabled ? 0.98 : 1)
            .onHover { hovered = $0 && enabled }
            .onChange(of: enabled) { _, active in
                if !active { hovered = false }
            }
            .onDisappear { hovered = false }
            .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: isHovered)
            .animation(MindMapMotion.animation(isPressed ? MindMapMotion.press : MindMapMotion.reflow,
                                            reduceMotion: motionDisabled), value: isPressed)
            .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: selected)
            .transaction { transaction in
                if motionDisabled {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}
