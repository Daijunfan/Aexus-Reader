import AppKit
import CoreGraphics

/// Pure value-type RGBA token so host theme surfaces cross Swift 6 isolation cleanly.
public struct CanvasColorRGBA: Hashable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
        self.a = alpha
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public func withAlpha(_ alpha: Double) -> CanvasColorRGBA {
        CanvasColorRGBA(r: r, g: g, b: b, a: alpha)
    }
}

/// Optional host surface palette passed when `MapCanvas` is embedded inside a multi-theme shell
/// (such as MarginReader's 5 reading themes). Standalone `.xmind` windows leave this `nil`.
public struct CanvasHostSurface: Equatable, Sendable {
    public let isDark: Bool
    public let paper: CanvasColorRGBA
    public let primaryInk: CanvasColorRGBA
    public let accent: CanvasColorRGBA
    public let hudBackground: CanvasColorRGBA
    public let hudForeground: CanvasColorRGBA
    public let hudBorder: CanvasColorRGBA
    public let localizedChinese: Bool

    public init(
        isDark: Bool,
        paper: CanvasColorRGBA,
        primaryInk: CanvasColorRGBA,
        accent: CanvasColorRGBA,
        hudBackground: CanvasColorRGBA,
        hudForeground: CanvasColorRGBA,
        hudBorder: CanvasColorRGBA,
        localizedChinese: Bool = false
    ) {
        self.isDark = isDark
        self.paper = paper
        self.primaryInk = primaryInk
        self.accent = accent
        self.hudBackground = hudBackground
        self.hudForeground = hudForeground
        self.hudBorder = hudBorder
        self.localizedChinese = localizedChinese
    }

    public static let darkAdaptivePaper = CanvasColorRGBA(hex: 0x1A1C21)
    public static let darkAdaptiveInk = CanvasColorRGBA(hex: 0xEAECF0)
}

/// Single source of truth for native `MapCanvas` geometry, motion timings, chrome colors and interaction constants.
enum CanvasTokens {
    enum Colors {
        static let selectionLight = CanvasColorRGBA(hex: 0x2B7DE9)
        static let selectionDark = CanvasColorRGBA(hex: 0x3E8EF7)
        static let darkAdaptivePaper = CanvasColorRGBA(hex: 0x1B1C20)
        static let floatingTopicFillLight = CanvasColorRGBA(hex: 0xF2F5F7)
        static let floatingTopicFillDark = CanvasColorRGBA(hex: 0x333840)
        static let floatingTopicBorderLight = CanvasColorRGBA(r: 0, g: 0, b: 0, a: 0.16)
        static let floatingTopicBorderDark = CanvasColorRGBA(r: 1, g: 1, b: 1, a: 0.22)
        static let zoomHUDFillLight = CanvasColorRGBA(hex: 0xFFFFFF)
        static let zoomHUDFillDark = CanvasColorRGBA(hex: 0x2B2C33)
        static let zoomHUDTextLight = CanvasColorRGBA(hex: 0x282A30)
        static let zoomHUDTextDark = CanvasColorRGBA(hex: 0xF0F0F2)
        static let taskDoneFillDark = CanvasColorRGBA(r: 0.14, g: 0.36, b: 0.22, a: 0.92)
        static let taskDoneTextDark = CanvasColorRGBA(r: 0.56, g: 0.95, b: 0.68, a: 1.0)
        static let taskDoneTextLight = CanvasColorRGBA(hex: 0x15803D)
        static let taskProgressFillDark = CanvasColorRGBA(r: 0.15, g: 0.27, b: 0.44, a: 0.92)
        static let taskProgressTextDark = CanvasColorRGBA(r: 0.68, g: 0.85, b: 1.0, a: 1.0)
        static let taskDueTextLight = CanvasColorRGBA(hex: 0xB45309)
        static let calloutFillLight = CanvasColorRGBA(r: 1.0, g: 0.97, b: 0.86, a: 1.0)
        static let calloutFillDark = CanvasColorRGBA(r: 0.18, g: 0.20, b: 0.25, a: 1.0)
        static let summaryLabelFillLight = CanvasColorRGBA(r: 0.96, g: 0.97, b: 0.98, a: 0.96)
        static let summaryLabelFillDark = CanvasColorRGBA(r: 0.17, g: 0.19, b: 0.23, a: 0.96)
        static let darkContrastInk = CanvasColorRGBA(hex: 0x172033)
        static let clozePillFillOnDark = CanvasColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.20)
        static let clozePillFillOnLight = CanvasColorRGBA(hex: 0x2B7DE9, alpha: 0.14)
        static let clozeUnderlineOnDark = CanvasColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.86)
        static let clozeUnderlineOnLight = CanvasColorRGBA(hex: 0x266ED6, alpha: 0.82)
        static let overflowPillFillOnDark = CanvasColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.16)
        static let overflowPillFillOnLight = CanvasColorRGBA(r: 0.0, g: 0.0, b: 0.0, a: 0.09)
        static let overflowPillHoverFillOnDark = CanvasColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.28)
        static let overflowPillHoverFillOnLight = CanvasColorRGBA(r: 0.0, g: 0.0, b: 0.0, a: 0.16)
    }

    enum Motion {
        static let cameraDuration: CFTimeInterval = 0.26
        static let wheelCameraDuration: CFTimeInterval = 0.14
        static let reflowDuration: CFTimeInterval = 0.30
        static let hoverFadeDuration: CFTimeInterval = 0.11
        static let filterDuration: CFTimeInterval = 0.18
        static let dragCueDuration: CFTimeInterval = 0.14
        static let dragLiftDuration: CFTimeInterval = 0.15
        static let editorResizeDuration: CFTimeInterval = 0.12
        static let zoomHUDHoldDuration: CFTimeInterval = 0.85
        static let zoomHUDFadeDuration: CFTimeInterval = 0.18
        static let hoverDwellExpandDelay: TimeInterval = 0.45
        static let zoomPublishInterval: CFTimeInterval = 1.0 / 60.0
    }

    enum Filter {
        static let dimmedTopicOpacity: CGFloat = 0.30
        static let overviewActiveOpacity: CGFloat = 0.40
        static let overviewFilteredOpacity: CGFloat = 0.12
    }

    enum Hover {
        static let collapseScaleBoost: CGFloat = 0.12
        static let quickAddScaleBoost: CGFloat = 0.10
        static let quickAddSize: CGFloat = 15.0
        static let quickAddArmRatio: CGFloat = 0.26
        static let damagePadding: CGFloat = 14.0
    }

    enum Editor {
        static let minFontSize: CGFloat = 8.0
        static let maxFontSize: CGFloat = 144.0
        static let minWidthAtUnitScale: CGFloat = 72.0
        static let minHeightAtUnitScale: CGFloat = 24.0
        static let minAbsoluteWidth: CGFloat = 44.0
        static let minAbsoluteHeight: CGFloat = 18.0
        static let maxWidth: CGFloat = 520.0
        static let viewportHorizontalMargin: CGFloat = 32.0
        static let horizontalInset: CGFloat = 6.0
        static let verticalInset: CGFloat = 4.0
        static let borderWidth: CGFloat = 2.0
        static let cornerRadius: CGFloat = 8.0
        static let annotationCornerRadius: CGFloat = 6.0
        static let annotationMinWidth: CGFloat = 110.0
        static let annotationMinHeight: CGFloat = 28.0
        static let annotationMinFontSize: CGFloat = 9.0
        static let annotationMaxFontSize: CGFloat = 48.0
    }

    enum DetailsBadge {
        static let restNotesAlpha: CGFloat = 0.62
        static let restAccentAlpha: CGFloat = 0.78
        static let hoverAlpha: CGFloat = 0.96
        static let hoverFillAlpha: CGFloat = 0.12
        static let hoverPillInset: CGFloat = 2.5
        static let hoverPillCornerRadius: CGFloat = 3.5
        static let strokeWidth: CGFloat = 1.15
    }

    enum Minimap {
        static let width: CGFloat = 168.0
        static let height: CGFloat = 114.0
        static let marginRight: CGFloat = 12.0
        static let marginBottom: CGFloat = 12.0
        static let cornerRadius: CGFloat = 10.0
        static let contentInset: CGFloat = 9.0
        static let clipInset: CGFloat = 4.0
        static let viewportStrokeWidth: CGFloat = 1.5
        static let viewportCornerRadius: CGFloat = 3.0
        static let viewportMinSize: CGFloat = 10.0
        static let branchColorNodeLimit: Int = 3_000
    }

    enum Selection {
        static let ringOutset: CGFloat = 2.5
        static let pulseOutset: CGFloat = 3.0
        static let haloLineWidth: CGFloat = 5.5
        static let haloAlpha: CGFloat = 0.18
        static let activeLineWidth: CGFloat = 2.0
        static let hoverLineWidth: CGFloat = 1.4
        static let hoverRingAlpha: CGFloat = 0.42
        static let targetGlowLineBoost: CGFloat = 0.6
        static let targetGlowFillAlpha: CGFloat = 0.07
        static let relationHoverFillAlpha: CGFloat = 0.10
    }

    enum ZoomHUD {
        static let minimumWidth: CGFloat = 72
        static let horizontalPadding: CGFloat = 32
        static let height: CGFloat = 32
        static let bottomMargin: CGFloat = 52
        static let damageStripHeight: CGFloat = 80
        static let cornerRadius: CGFloat = 9
        static let fontSize: CGFloat = 12
        static let shadowOffsetY: CGFloat = 3
        static let shadowBlur: CGFloat = 12
        static let shadowAlpha: CGFloat = 0.08
        static let borderAlpha: CGFloat = 0.12
        static let borderWidth: CGFloat = 0.5
    }

    enum Camera {
        static let initialOpenMinScale: CGFloat = 0.65
        static let initialOpenMaxScale: CGFloat = 1.15
        static let initialOpenMargin: CGFloat = 56.0
    }

    enum Drag {
        static let ghostMinOpacity: CGFloat = 0.40
        static let ghostOpacity: CGFloat = 0.72
        static let ghostCursorOffset = CGPoint(x: 20.0, y: 26.0)
        static let childSlotGap: CGFloat = 22.0
        static let childSlotWidth: CGFloat = 46.0
        static let childSlotHeight: CGFloat = 18.0
        static let childSlotCornerRadius: CGFloat = 5.0
        static let childSlotFillAlpha: CGFloat = 0.14
        static let childSlotStrokeAlpha: CGFloat = 0.85
    }

    enum Cloze {
        static let pillHorizontalPad: CGFloat = 2.5
        static let pillCornerRadius: CGFloat = 3.5
        static let underlineHeight: CGFloat = 1.75
        static let underlineHorizontalInset: CGFloat = 1.5
        static let underlineCornerRadius: CGFloat = 0.875
        /// Luminance & chroma thresholds for adapting theme-accent cloze tint across
        /// dark navy roots, saturated mustard/green cards, pastel fills, and light paper.
        static let darkFillLuminanceThreshold: Double = 0.30
        static let saturatedFillChromaThreshold: Double = 0.28
        static let darkAccentLiftFraction: CGFloat = 0.38
        static let darkUnderlineLiftFraction: CGFloat = 0.56
        static let darkFillAlpha: CGFloat = 0.30
        static let darkUnderlineAlpha: CGFloat = 0.94
        static let saturatedAccentLiftFraction: CGFloat = 0.78
        static let saturatedFillAlpha: CGFloat = 0.78
        static let saturatedUnderlineDarkenFraction: CGFloat = 0.18
        static let saturatedUnderlineAlpha: CGFloat = 0.96
        static let lightFillAlpha: CGFloat = 0.16
        static let lightUnderlineAlpha: CGFloat = 0.90
        static let editorSelectionOnDarkLiftFraction: CGFloat = 0.25
        static let editorSelectionOnDarkAlpha: CGFloat = 0.42
        static let editorSelectionOnLightAlpha: CGFloat = 0.24
    }

    enum Overflow {
        static let pillHeight: CGFloat = 15.0
        static let topGap: CGFloat = 3.0
        static let horizontalPadding: CGFloat = 7.0
        static let cornerRadius: CGFloat = 7.5
        static let fontSize: CGFloat = 10.0
        static let textAlpha: CGFloat = 0.86
        static let hoverTextAlpha: CGFloat = 1.0
        static let hitExpansion: CGFloat = 3.0
        static let hoverStrokeAlpha: CGFloat = 0.38
        static let strokeWidth: CGFloat = 0.75
    }

    enum Interaction {
        static let dragThreshold: CGFloat = 3.0
        static let rightMousePanThreshold: CGFloat = 4.0
        static let autoPanEdgeMargin: CGFloat = 36.0
        static let autoPanMaxSpeedPerSecond: CGFloat = 840.0
        static let discreteWheelPanStep: CGFloat = 12.0
        static let preciseWheelZoomSensitivity: CGFloat = 0.008
        static let discreteWheelZoomSensitivity: CGFloat = 0.038
        static let fitPadding: CGFloat = 96.0
        static let revealInset: CGFloat = 30.0
        static let revealBottomPadding: CGFloat = 24.0
        static let overviewScaleThreshold: CGFloat = 0.12
        static let simplifiedNodesScaleThreshold: CGFloat = 0.14
        static let detailsScaleThreshold: CGFloat = 0.26
        static let quickAddScaleThreshold: CGFloat = 0.35
        static let widthResizeScaleThreshold: CGFloat = 0.30
    }
}
