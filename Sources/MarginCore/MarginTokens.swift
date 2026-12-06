import SwiftUI
import AppKit

// MARK: - RGBA Value Type (Sendable Theme Values)

public struct MarginRGBA: Codable, Hashable, Sendable {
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

    public var color: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var hex: String {
        let ri = Int((min(max(r, 0), 1) * 255.0).rounded())
        let gi = Int((min(max(g, 0), 1) * 255.0).rounded())
        let bi = Int((min(max(b, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    public func withOpacity(_ newAlpha: Double) -> MarginRGBA {
        MarginRGBA(r: r, g: g, b: b, a: newAlpha)
    }

    public func opacity(_ newAlpha: Double) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a * newAlpha)
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }
}

// MARK: - Unified Shadow Specification (Single Source of Truth Elevation)

public struct MarginShadowSpec: Sendable, Equatable {
    public let color: MarginRGBA
    public let radius: CGFloat
    public let x: CGFloat
    public let y: CGFloat

    public init(color: MarginRGBA, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
        self.color = color
        self.radius = radius
        self.x = x
        self.y = y
    }

    public static let none = MarginShadowSpec(color: MarginRGBA(hex: 0x000000, alpha: 0.0), radius: 0, x: 0, y: 0)
}

public extension View {
    func mn4Shadow(_ spec: MarginShadowSpec) -> some View {
        shadow(color: spec.color.color, radius: spec.radius, x: spec.x, y: spec.y)
    }
}

// MARK: - 16 Authentic MarginNote 4 Highlight & Dual-Band Card Swatches (`defaultExcerptColorTemplate` 0..f)

public struct MarginHighlightSwatch: Identifiable, Sendable {
    public let index: Int
    public let name: String
    public let englishName: String
    /// Primary highlight & swatch dot color (1:1 MN4 `defaultExcerptColorTemplate` `0..f`)
    public let base: MarginRGBA
    /// Saturated card border / branch wire / active dot ring (`1.0pt` MN4 stroke)
    public let cardHeader: MarginRGBA
    /// Pastel header-band & pure-title card fill in Light / Sepia / Green themes
    public let cardTintLight: MarginRGBA
    /// Harmonized deep pastel header-band & pure-title card fill in Dark / Gray themes
    public let cardTintDark: MarginRGBA
    /// Dedicated MN4 dual-band top header fill in light modes (matches `m5_mn4_cards_detail.png`)
    public let headerBandLight: MarginRGBA
    /// Dedicated MN4 dual-band top header fill in dark/charcoal modes
    public let headerBandDark: MarginRGBA
    /// Smooth cubic-bezier branch wire color when branch-colored mode is active
    public let branchWire: MarginRGBA

    public init(
        index: Int,
        name: String,
        englishName: String,
        base: MarginRGBA,
        cardHeader: MarginRGBA,
        cardTintLight: MarginRGBA,
        cardTintDark: MarginRGBA,
        headerBandLight: MarginRGBA? = nil,
        headerBandDark: MarginRGBA? = nil,
        branchWire: MarginRGBA? = nil
    ) {
        self.index = index
        self.name = name
        self.englishName = englishName
        self.base = base
        self.cardHeader = cardHeader
        self.cardTintLight = cardTintLight
        self.cardTintDark = cardTintDark
        self.headerBandLight = headerBandLight ?? cardTintLight
        self.headerBandDark = headerBandDark ?? cardTintDark
        self.branchWire = branchWire ?? cardHeader.withOpacity(0.82)
    }

    public var id: Int { index }

    public var hex: String { base.hex }

    /// Convenience alias for light card fill (`ReviewStudioView` & card renderers)
    public var cardFill: MarginRGBA {
        cardTintLight
    }

    public var pdfHighlightColor: NSColor {
        base.withOpacity(0.36).nsColor
    }

    public func headerFill(isDark: Bool) -> MarginRGBA {
        isDark ? headerBandDark : headerBandLight
    }

    public func pureTitleFill(isDark: Bool) -> MarginRGBA {
        isDark ? cardTintDark : headerBandLight
    }

    public func borderStroke(isDark: Bool) -> MarginRGBA {
        isDark ? base.withOpacity(0.62) : cardHeader.withOpacity(0.72)
    }

    public func clozeMaskFill(isDark: Bool) -> MarginRGBA {
        isDark ? cardHeader.withOpacity(0.24) : base.withOpacity(0.32)
    }
}

// MARK: - Shared Five-Theme UI Palettes

public struct MarginThemePalette: Sendable {
    public let preset: ThemePreset
    public let isDark: Bool
    /// Root backdrop; the library may use its dedicated shelf surface.
    public let windowBackground: MarginRGBA
    /// Full-height navigation surface for the current theme.
    public let sidebarBackground: MarginRGBA
    /// Integrated library and study toolbar surface; geometry lives in MarginTokens.
    public let toolbarBackground: MarginRGBA
    public let floatingBarBackground: MarginRGBA
    public let readerBackdrop: MarginRGBA
    public let readerPageTint: MarginRGBA
    /// Infinite canvas surface; V9 light mode is neutral `#F2F2F2`.
    public let mindMapBackground: MarginRGBA
    public let mindMapGridDot: MarginRGBA
    public let cardBackground: MarginRGBA
    public let cardElevatedBackground: MarginRGBA
    public let cardBorder: MarginRGBA
    public let primaryText: MarginRGBA
    public let secondaryText: MarginRGBA
    public let mutedText: MarginRGBA
    public let divider: MarginRGBA
    public let accent: MarginRGBA
    public let selectionFill: MarginRGBA

    // Extended 1:1 MarginNote 4 Chrome & Canvas Tokens
    public let sidebarSelectionPill: MarginRGBA
    public let segmentedTrack: MarginRGBA
    public let segmentedActiveThumb: MarginRGBA
    public let docTabStripBackground: MarginRGBA
    public let mindMapSubbarBackground: MarginRGBA
    public let darkFloatingHUD: MarginRGBA
    public let darkFloatingHUDText: MarginRGBA
    public let darkFloatingHUDDivider: MarginRGBA
    public let defaultBranchWire: MarginRGBA
    public let crossLinkAccent: MarginRGBA
    public let splitHandleIdle: MarginRGBA

    // Semantic Surface, Interactive, Cover & Status Tokens (Zero Hardcoded RGB Across All Tracks)
    public let onAccentForeground: MarginRGBA
    /// Dark ink for the amber count badge; accent-button white is too faint on this surface.
    public let onWarningForeground: MarginRGBA
    public let hoverFill: MarginRGBA
    public let pressedFill: MarginRGBA
    public let subtleSurface: MarginRGBA
    public let dashedSeparator: MarginRGBA
    public let statusDanger: MarginRGBA
    public let statusWarning: MarginRGBA
    public let statusSuccess: MarginRGBA
    public let statusInfo: MarginRGBA
    public let darkFloatingHUDHover: MarginRGBA
    public let darkFloatingHUDSecondaryText: MarginRGBA
    public let notebookCoverSpine: MarginRGBA
    public let notebookCoverFillTop: MarginRGBA
    public let notebookCoverFillBottom: MarginRGBA
    public let libraryFolderBack: MarginRGBA
    public let libraryFolderFrontTop: MarginRGBA
    public let libraryFolderFrontBottom: MarginRGBA
    public let libraryFolderTopLip: MarginRGBA
    public let virtualCoverSpine: MarginRGBA
    public let virtualCoverFillTop: MarginRGBA
    public let virtualCoverFillBottom: MarginRGBA
    public let virtualCoverBand: MarginRGBA
    public let notebookSpiralRing: MarginRGBA
    public let libraryFolderMidPaper: MarginRGBA
    public let selectionCheckBlue: MarginRGBA
    /// Main library shelf surface, separated from elevated cards and reader paper.
    public let libraryShelfBackground: MarginRGBA

    public init(
        preset: ThemePreset,
        isDark: Bool,
        windowBackground: MarginRGBA,
        sidebarBackground: MarginRGBA,
        toolbarBackground: MarginRGBA,
        floatingBarBackground: MarginRGBA,
        readerBackdrop: MarginRGBA,
        readerPageTint: MarginRGBA,
        mindMapBackground: MarginRGBA,
        mindMapGridDot: MarginRGBA,
        cardBackground: MarginRGBA,
        cardElevatedBackground: MarginRGBA,
        cardBorder: MarginRGBA,
        primaryText: MarginRGBA,
        secondaryText: MarginRGBA,
        mutedText: MarginRGBA,
        divider: MarginRGBA,
        accent: MarginRGBA,
        selectionFill: MarginRGBA,
        sidebarSelectionPill: MarginRGBA? = nil,
        segmentedTrack: MarginRGBA? = nil,
        segmentedActiveThumb: MarginRGBA? = nil,
        docTabStripBackground: MarginRGBA? = nil,
        mindMapSubbarBackground: MarginRGBA? = nil,
        darkFloatingHUD: MarginRGBA? = nil,
        darkFloatingHUDText: MarginRGBA? = nil,
        darkFloatingHUDDivider: MarginRGBA? = nil,
        defaultBranchWire: MarginRGBA? = nil,
        crossLinkAccent: MarginRGBA? = nil,
        splitHandleIdle: MarginRGBA? = nil,
        onAccentForeground: MarginRGBA? = nil,
        hoverFill: MarginRGBA? = nil,
        pressedFill: MarginRGBA? = nil,
        subtleSurface: MarginRGBA? = nil,
        dashedSeparator: MarginRGBA? = nil,
        statusDanger: MarginRGBA? = nil,
        statusWarning: MarginRGBA? = nil,
        statusSuccess: MarginRGBA? = nil,
        statusInfo: MarginRGBA? = nil,
        darkFloatingHUDHover: MarginRGBA? = nil,
        darkFloatingHUDSecondaryText: MarginRGBA? = nil,
        notebookCoverSpine: MarginRGBA? = nil,
        notebookCoverFillTop: MarginRGBA? = nil,
        notebookCoverFillBottom: MarginRGBA? = nil,
        libraryFolderBack: MarginRGBA? = nil,
        libraryFolderFrontTop: MarginRGBA? = nil,
        libraryFolderFrontBottom: MarginRGBA? = nil,
        virtualCoverSpine: MarginRGBA? = nil,
        virtualCoverFillTop: MarginRGBA? = nil,
        virtualCoverFillBottom: MarginRGBA? = nil,
        virtualCoverBand: MarginRGBA? = nil,
        notebookSpiralRing: MarginRGBA? = nil,
        libraryFolderMidPaper: MarginRGBA? = nil,
        selectionCheckBlue: MarginRGBA? = nil,
        libraryShelfBackground: MarginRGBA? = nil,
        libraryFolderTopLip: MarginRGBA? = nil,
        onWarningForeground: MarginRGBA? = nil
    ) {
        self.preset = preset
        self.isDark = isDark
        self.windowBackground = windowBackground
        self.sidebarBackground = sidebarBackground
        self.toolbarBackground = toolbarBackground
        self.floatingBarBackground = floatingBarBackground
        self.readerBackdrop = readerBackdrop
        self.readerPageTint = readerPageTint
        self.mindMapBackground = mindMapBackground
        self.mindMapGridDot = mindMapGridDot
        self.cardBackground = cardBackground
        self.cardElevatedBackground = cardElevatedBackground
        self.cardBorder = cardBorder
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.mutedText = mutedText
        self.divider = divider
        self.accent = accent
        self.selectionFill = selectionFill
        self.sidebarSelectionPill = sidebarSelectionPill ?? selectionFill
        self.segmentedTrack = segmentedTrack ?? primaryText.withOpacity(isDark ? 0.14 : 0.08)
        self.segmentedActiveThumb = segmentedActiveThumb ?? cardElevatedBackground
        let unifiedSubbar = mindMapSubbarBackground ?? docTabStripBackground ?? toolbarBackground
        self.docTabStripBackground = docTabStripBackground ?? unifiedSubbar
        self.mindMapSubbarBackground = mindMapSubbarBackground ?? unifiedSubbar
        self.darkFloatingHUD = darkFloatingHUD ?? MarginRGBA(hex: 0x333333, alpha: 0.98)
        self.darkFloatingHUDText = darkFloatingHUDText ?? MarginRGBA(hex: 0xFFFFFF)
        self.darkFloatingHUDDivider = darkFloatingHUDDivider ?? MarginRGBA(hex: 0x5C5C5C)
        self.defaultBranchWire = defaultBranchWire ?? secondaryText.withOpacity(0.62)
        self.crossLinkAccent = crossLinkAccent ?? (isDark ? MarginRGBA(hex: 0x48BF7A) : MarginRGBA(hex: 0x2B995A))
        self.splitHandleIdle = splitHandleIdle ?? secondaryText.withOpacity(0.45)

        self.onAccentForeground = onAccentForeground ?? MarginRGBA(hex: 0xFFFFFF)
        self.onWarningForeground = onWarningForeground ?? MarginRGBA(hex: 0x1C1C1E)
        self.hoverFill = hoverFill ?? primaryText.withOpacity(isDark ? 0.085 : 0.06)
        self.pressedFill = pressedFill ?? primaryText.withOpacity(isDark ? 0.14 : 0.10)
        self.subtleSurface = subtleSurface ?? cardElevatedBackground
        self.dashedSeparator = dashedSeparator ?? divider
        self.statusDanger = statusDanger ?? (isDark ? MarginRGBA(hex: 0xEE6B66) : MarginRGBA(hex: 0xD94842))
        self.statusWarning = statusWarning ?? (isDark ? MarginRGBA(hex: 0xD9A443) : MarginRGBA(hex: 0xC08A2E))
        self.statusSuccess = statusSuccess ?? (isDark ? MarginRGBA(hex: 0x48BF7A) : MarginRGBA(hex: 0x299657))
        self.statusInfo = statusInfo ?? accent
        self.darkFloatingHUDHover = darkFloatingHUDHover ?? MarginRGBA(hex: 0x474747)
        self.darkFloatingHUDSecondaryText = darkFloatingHUDSecondaryText ?? MarginRGBA(hex: 0xD8D8D8)
        self.notebookCoverSpine = notebookCoverSpine ?? (isDark ? MarginRGBA(hex: 0x3B4F66) : MarginRGBA(hex: 0x9FB2C5))
        self.notebookCoverFillTop = notebookCoverFillTop ?? (isDark ? MarginRGBA(hex: 0x2E445E) : MarginRGBA(hex: 0xA6D2F3))
        self.notebookCoverFillBottom = notebookCoverFillBottom ?? (isDark ? MarginRGBA(hex: 0x25374D) : MarginRGBA(hex: 0xC3E1F8))
        self.libraryFolderBack = libraryFolderBack ?? (isDark ? MarginRGBA(hex: 0x3A4E66) : MarginRGBA(hex: 0x8FAAC4))
        self.libraryFolderFrontTop = libraryFolderFrontTop ?? (isDark ? MarginRGBA(hex: 0x48607C) : MarginRGBA(hex: 0xA6BDD4))
        self.libraryFolderFrontBottom = libraryFolderFrontBottom ?? (isDark ? MarginRGBA(hex: 0x3D526B) : MarginRGBA(hex: 0xC4D7E6))
        self.libraryFolderTopLip = libraryFolderTopLip ?? MarginRGBA(hex: 0xFFFFFF, alpha: isDark ? 0.25 : 0.42)
        self.virtualCoverSpine = virtualCoverSpine ?? (isDark ? MarginRGBA(hex: 0x3E4956) : MarginRGBA(hex: 0xC6D6E2))
        self.virtualCoverFillTop = virtualCoverFillTop ?? (isDark ? MarginRGBA(hex: 0x313A45) : MarginRGBA(hex: 0xCFDCE5))
        self.virtualCoverFillBottom = virtualCoverFillBottom ?? (isDark ? MarginRGBA(hex: 0x29313B) : MarginRGBA(hex: 0xDCE5EC))
        self.virtualCoverBand = virtualCoverBand ?? (isDark ? MarginRGBA(hex: 0x429CF0) : MarginRGBA(hex: 0x4EB7F4))
        self.notebookSpiralRing = notebookSpiralRing ?? (isDark ? MarginRGBA(hex: 0x949CA8) : MarginRGBA(hex: 0xB8BDC7))
        self.libraryFolderMidPaper = libraryFolderMidPaper ?? (isDark ? MarginRGBA(hex: 0x7E8C9B) : MarginRGBA(hex: 0xE1E8ED))
        self.selectionCheckBlue = selectionCheckBlue ?? accent
        self.libraryShelfBackground = libraryShelfBackground ?? windowBackground
    }

    /// Semantic popover surface token (aliases cardElevatedBackground for uniform 5-theme popover chrome).
    public var popoverBackground: MarginRGBA { cardElevatedBackground }

    // MARK: - V7 Exact Spec Semantic Aliases (5-Theme Single Source of Truth)
    public var windowBg: MarginRGBA { windowBackground }
    public var canvasBg: MarginRGBA { windowBackground }
    public var sidebarBg: MarginRGBA { sidebarBackground }
    public var toolbarBg: MarginRGBA { toolbarBackground }
    public var surfaceElevated: MarginRGBA { cardElevatedBackground }
    public var bookPageBg: MarginRGBA { MarginTokens.readerPaperBackground(for: preset) }
    public var hairlineDivider: MarginRGBA { divider }
    public var accentTint: MarginRGBA { accent }
    public var sidebarActivePill: MarginRGBA { sidebarSelectionPill }

    /// Restrained editorial linen/paper StudySet hardcover palettes across light and dark polarities (zero gaudy poster blocks).
    public func studySetCoverPalette(index: Int) -> (
        spine: MarginRGBA,
        topFill: MarginRGBA,
        bottomFill: MarginRGBA,
        plateBorder: MarginRGBA
    ) {
        let slot = ((index % 5) + 5) % 5
        if isDark {
            switch slot {
            case 0: // Mist Slate Linen
                return (MarginRGBA(hex: 0x353A46), MarginRGBA(hex: 0x2B2F38), MarginRGBA(hex: 0x24272F), MarginRGBA(hex: 0x454C5C, alpha: 0.55))
            case 1: // Warm Stone Linen
                return (MarginRGBA(hex: 0x423B35), MarginRGBA(hex: 0x332E2A), MarginRGBA(hex: 0x2A2623), MarginRGBA(hex: 0x544B44, alpha: 0.55))
            case 2: // Sage Charcoal Linen
                return (MarginRGBA(hex: 0x323E38), MarginRGBA(hex: 0x27312C), MarginRGBA(hex: 0x212925), MarginRGBA(hex: 0x42524A, alpha: 0.55))
            case 3: // Dusk Indigo Linen
                return (MarginRGBA(hex: 0x393848), MarginRGBA(hex: 0x2D2C3A), MarginRGBA(hex: 0x252430), MarginRGBA(hex: 0x4B4A60, alpha: 0.55))
            default: // Graphite Linen
                return (MarginRGBA(hex: 0x3A3D42), MarginRGBA(hex: 0x2E3035), MarginRGBA(hex: 0x26282C), MarginRGBA(hex: 0x4C5057, alpha: 0.55))
            }
        } else {
            switch slot {
            case 0: // Cool Linen Paper
                return (MarginRGBA(hex: 0xCFD7E3), MarginRGBA(hex: 0xFAFBFD), MarginRGBA(hex: 0xEFF2F7), MarginRGBA(hex: 0xC6CFDC, alpha: 0.65))
            case 1: // Warm Ivory Linen
                return (MarginRGBA(hex: 0xD8CFC2), MarginRGBA(hex: 0xFCFBF8), MarginRGBA(hex: 0xF3EFE8), MarginRGBA(hex: 0xCFC5B7, alpha: 0.65))
            case 2: // Mist Sage Linen
                return (MarginRGBA(hex: 0xC9D8CE), MarginRGBA(hex: 0xF8FBF9), MarginRGBA(hex: 0xEDF4EF), MarginRGBA(hex: 0xBFCFC4, alpha: 0.65))
            case 3: // Pale Periwinkle Linen
                return (MarginRGBA(hex: 0xD1D2E4), MarginRGBA(hex: 0xFAFAFD), MarginRGBA(hex: 0xEFEFF7), MarginRGBA(hex: 0xC5C6DA, alpha: 0.65))
            default: // Soft Dove Linen
                return (MarginRGBA(hex: 0xD3D6DC), MarginRGBA(hex: 0xFBFBFD), MarginRGBA(hex: 0xF1F2F5), MarginRGBA(hex: 0xC8CCD4, alpha: 0.65))
            }
        }
    }
}

public enum MarginTokens {
    // MARK: - Library Geometry and Native macOS Header Metrics
    // Point dimensions. The 32pt header follows the real AppKit controls at centerY=16.
    public static let librarySidebarWidth: CGFloat = 280
    public static let libraryTopBarHeight: CGFloat = 32
    public static let nativeWindowControlsLeadingInset: CGFloat = 84
    public static let libraryShelfHorizontalPadding: CGFloat = 28
    public static let libraryGridMinimumColumnWidth: CGFloat = 160
    public static let libraryGridMaximumColumnWidth: CGFloat = 160
    public static let libraryGridColumnSpacing: CGFloat = 24
    public static let libraryFilterBarHeight: CGFloat = 28
    public static let libraryControlHeight: CGFloat = 28
    public static let librarySearchFieldWidth: CGFloat = 196
    public static let libraryListMinimumWidth: CGFloat = 780
    public static let emptyStateIconSize: CGFloat = 34
    public static let readerPageHUDHeight: CGFloat = 26
    public static let readerPageHUDCornerRadius: CGFloat = 7.0
    public static let readerMarginPreFilterDivider: MarginRGBA = MarginRGBA(r: 0.78, g: 0.77, b: 0.74, a: 0.65)
    public static let readerMarginPreFilterFill: MarginRGBA = MarginRGBA(r: 0.96, g: 0.96, b: 0.95, a: 0.35)
    // Native controls and primary tools share a 32pt row, centered at 16pt.
    public static let topToolbarHeight: CGFloat = 32
    // Both panes share one subbar height so their document/canvas origins stay aligned.
    public static let docTabBarHeight: CGFloat = 34
    public static let mindMapSubToolbarHeight: CGFloat = docTabBarHeight
    /// Shared bottom rail height across TOC drawer footer and mind map sheet bar.
    public static let readerBottomRailHeight: CGFloat = 34
    /// Bottom clearance reserved for floating overlays above the transparent MN4 floating progress rail.
    public static let readerFloatingProgressClearance: CGFloat = 54
    /// High-legibility matte pill fill for the centered floating page badge above the MN4 progress rail.
    /// Tuned so dense body text underneath never bleeds through the white digits across all 5 themes.
    public static func readerFloatingRailBadgeFill(isDark: Bool, isHovered: Bool) -> MarginRGBA {
        if isDark {
            return MarginRGBA(hex: isHovered ? 0x54575F : 0x3D3F46, alpha: isHovered ? 0.98 : 0.95)
        }
        return MarginRGBA(hex: isHovered ? 0x5F636B : 0x6E727A, alpha: isHovered ? 0.98 : 0.95)
    }
    /// Crisp 0.5pt hairline border for the floating page badge pill.
    public static func readerFloatingRailBadgeBorder(isDark: Bool) -> MarginRGBA {
        isDark
            ? MarginRGBA(hex: 0xFFFFFF, alpha: 0.16)
            : MarginRGBA(hex: 0x000000, alpha: 0.12)
    }
    /// Circular fill for the far-left / far-right MN4 view-history buttons on the floating progress rail.
    public static func readerFloatingRailCircleFill(isDark: Bool, isEnabled: Bool, isHovered: Bool) -> MarginRGBA {
        if isEnabled {
            if isDark {
                return MarginRGBA(hex: isHovered ? 0x6C6F78 : 0x565961, alpha: 0.92)
            }
            return MarginRGBA(hex: isHovered ? 0x5A5F68 : 0x737882, alpha: 0.88)
        }
        return isDark
            ? MarginRGBA(hex: 0x3A3C42, alpha: 0.62)
            : MarginRGBA(hex: 0xC6C8CD, alpha: 0.68)
    }
    public static let floatingToolCapsuleHeight: CGFloat = 36
    public static let sideDrawerWidth: CGFloat = 248
    public static let cardInspectorWidth: CGFloat = 320
    public static let cardCornerRadius: CGFloat = Radius.card
    public static let libraryCoverCornerRadius: CGFloat = Radius.cover
    public static let frameCornerRadius: CGFloat = Radius.panel
    public static let toolbarButtonCornerRadius: CGFloat = Radius.control
    public static let segmentedControlCornerRadius: CGFloat = Radius.segmented
    /// True 1px physical Retina hairline (`0.5pt` at 2x backing scale)
    public static let hairlineWidth: CGFloat = Stroke.hairline
    /// Pure white/light foreground for filled primary accent or danger buttons
    public static let onAccentForeground: MarginRGBA = MarginRGBA(hex: 0xFFFFFF)
    /// Exact macOS traffic-light clearance (`74pt`) when `.windowStyle(.hiddenTitleBar)` + `fullSizeContentView` is active
    public static let trafficLightsClearanceWidth: CGFloat = 74
    /// Comfortable multi-line excerpt card title length before ellipsis (prevents choppy 26-char mid-word truncation).
    public static let excerptCardTitleMaxLength: Int = 76
    /// Generous multi-line display budget for study mind-map excerpt topics (full text always stays in notes).
    public static let excerptTopicDisplayMaxLength: Int = 240

    /// Truncates text to at most `limit` characters without ever splitting inside
    /// LaTeX math (`$$...$$`, `$...$`) or progressive cloze (`{{cN::...}}`) syntax.
    public static func smartTruncatePreservingSyntax(_ rawText: String, limit: Int) -> String {
        let collapsed = rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let safeLimit = max(8, limit)
        guard collapsed.count > safeLimit else { return collapsed }

        let chars = Array(collapsed)
        let n = chars.count

        // Collect all closed protected syntax spans: $$...$$, $...$, and {{...}}.
        var protectedSpans: [(start: Int, end: Int)] = []
        var i = 0
        while i < n {
            if chars[i] == "\\", i + 1 < n {
                i += 2
                continue
            }
            if chars[i] == "{", i + 1 < n, chars[i + 1] == "{" {
                var j = i + 2
                while j + 1 < n {
                    if chars[j] == "}", chars[j + 1] == "}" {
                        protectedSpans.append((i, j + 2))
                        i = j + 2
                        break
                    }
                    j += 1
                }
                if j + 1 >= n { i += 2 }
                continue
            }
            if chars[i] == "$", i + 1 < n, chars[i + 1] == "$" {
                var j = i + 2
                var closed = false
                while j + 1 < n {
                    if chars[j] == "\\", j + 1 < n { j += 2; continue }
                    if chars[j] == "$", chars[j + 1] == "$" {
                        protectedSpans.append((i, j + 2))
                        i = j + 2
                        closed = true
                        break
                    }
                    j += 1
                }
                if !closed { i += 2 }
                continue
            }
            if chars[i] == "$" {
                var j = i + 1
                var closed = false
                while j < n {
                    if chars[j] == "\\", j + 1 < n { j += 2; continue }
                    if chars[j] == "$" {
                        if j > i + 1 {
                            protectedSpans.append((i, j + 1))
                        }
                        i = j + 1
                        closed = true
                        break
                    }
                    j += 1
                }
                if !closed { i += 1 }
                continue
            }
            i += 1
        }

        var cut = min(safeLimit, n)
        if let enclosing = protectedSpans.first(where: { $0.start < cut && cut < $0.end }) {
            let extraTolerance = enclosing.start < 6 ? 48 : 28
            if enclosing.end <= safeLimit + extraTolerance {
                // Keep the complete formula/cloze intact when it only modestly exceeds limit.
                cut = enclosing.end
            } else if enclosing.start > 0 {
                // Back up strictly before the opening delimiter so no unclosed formula leaks.
                cut = enclosing.start
            } else {
                // Formula starts at index 0: keep the complete closed formula instead of slicing it in half.
                cut = enclosing.end
            }
        }

        if cut >= n {
            return collapsed
        }

        // If cutting inside an ASCII word (outside any protected span), back up to last whitespace.
        let inProtected = protectedSpans.contains { $0.start < cut && cut < $0.end }
        if !inProtected, cut > 0, cut < n,
           chars[cut - 1].isASCII && (chars[cut - 1].isLetter || chars[cut - 1].isNumber),
           chars[cut].isASCII && (chars[cut].isLetter || chars[cut].isNumber) {
            var back = cut - 1
            while back > safeLimit / 2 && !chars[back].isWhitespace {
                back -= 1
            }
            if back > safeLimit / 2 && chars[back].isWhitespace {
                let backedInProtected = protectedSpans.contains { $0.start < back && back < $0.end }
                if !backedInProtected {
                    cut = back
                }
            }
        }

        var prefix = String(chars[0..<cut])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = prefix.last, "，,、:：;-—(".contains(last) {
            prefix.removeLast()
            prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Final safety guard: never emit an unclosed trailing `$` or `$$` or `{{`.
        if prefix.hasSuffix("$$") && !protectedSpans.contains(where: { $0.end == prefix.count }) {
            prefix = String(prefix.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if prefix.hasSuffix("$") && !protectedSpans.contains(where: { $0.end == prefix.count }) {
            prefix = String(prefix.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return prefix.isEmpty ? collapsed : "\(prefix)…"
    }

    /// Derives a clean, syntax- & word-boundary-respecting card title from excerpt text without mid-formula chopping.
    public static func deriveExcerptCardTitle(
        from rawText: String,
        pageIndex: Int,
        fallbackPrefix: String = "摘录",
        maxLength: Int? = nil
    ) -> String {
        let collapsed = rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return "\(fallbackPrefix) · P.\(pageIndex + 1)" }
        let limit = max(16, maxLength ?? excerptCardTitleMaxLength)
        return smartTruncatePreservingSyntax(collapsed, limit: limit)
    }

    /// Derives a multi-line study mind-map topic title from excerpt content (up to `excerptTopicDisplayMaxLength`).
    public static func deriveExcerptTopicTitle(from rawText: String, pageIndex: Int) -> String {
        deriveExcerptCardTitle(
            from: rawText,
            pageIndex: pageIndex,
            fallbackPrefix: "第 \(pageIndex + 1) 页摘录",
            maxLength: excerptTopicDisplayMaxLength
        )
    }

    // MARK: - Spacing Grid (`4 / 6 / 8 / 10 / 12 / 16 / 20 / 24pt`)
    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 6
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 10
        public static let lg: CGFloat = 12
        public static let xl: CGFloat = 16
        public static let xxl: CGFloat = 20
        public static let section: CGFloat = 24
    }

    // MARK: - Corner Radius Ladder
    public enum Radius {
        /// Keycaps, inline badges, compact tags (`5pt`)
        public static let micro: CGFloat = 5.0
        /// Toolbar hover pills, text inputs, standard action buttons (`6pt`)
        public static let control: CGFloat = 6.0
        /// Segmented control outer track (`6.5pt`, active thumb `5pt`)
        public static let segmented: CGFloat = 6.5
        public static let segmentedThumb: CGFloat = 5.0
        /// Restrained corners for the flat library metadata cards and cover thumbnails.
        public static let cover: CGFloat = 3.0
        /// MindMap cards (`6.5pt`).
        public static let card: CGFloat = 6.5
        /// Compact floating excerpt and handwriting controls (V9 visual target).
        public static let capsule: CGFloat = 7.0
        /// Popovers, Review index card, MindMap summary frame (`10pt`)
        public static let panel: CGFloat = 10.0
        /// OmniSearch, Shortcut HUD, modal sheets (`12pt`)
        public static let modal: CGFloat = 12.0
    }

    // MARK: - Retina Stroke Scale
    public enum Stroke {
        /// 1 physical Retina pixel (`0.5pt`) — chrome dividers, table lines, popover borders
        public static let hairline: CGFloat = 0.5
        /// Subtle control border (`0.75pt`)
        public static let subtle: CGFloat = 0.75
        /// Standard MN4 card & active input border (`1.0pt`)
        public static let card: CGFloat = 1.0
        /// Selected MindMap card & focus halo (`1.75pt`)
        public static let selection: CGFloat = 1.75
    }

    // MARK: - Shared Icon Optical Metrics
    public enum IconMetrics {
        /// Shared optical stroke rules for library, reader, and workspace icons.
        public static func resolveLineWidth(size: CGFloat, requested: CGFloat) -> CGFloat {
            let isDefaultStroke = abs(requested - 1.50) < 0.04 || abs(requested - 1.62) < 0.04 || abs(requested - 1.55) < 0.04
            if size <= 10.5 {
                let micro = max(1.15, size * 0.125)
                return isDefaultStroke ? micro : min(requested, micro + 0.15)
            }
            if size <= 13.0 {
                if isDefaultStroke {
                    return 1.38
                }
                return min(max(requested, 1.28), 1.50)
            }
            if size <= 22.0 {
                if isDefaultStroke {
                    return 1.50
                }
                if size >= 15.0 && requested < 1.42 {
                    return 1.50
                }
                return min(max(requested, 1.40), 2.00)
            }
            // Larger icons scale smoothly while retaining explicit heavier strokes.
            let largeTarget = min(2.50, 1.55 + (size - 22.0) * 0.032)
            return isDefaultStroke ? largeTarget : max(requested, largeTarget * 0.92)
        }
    }

    // MARK: - Ambient Shadow Scale
    public enum Elevation {
        public static let none: MarginShadowSpec = .none

        public static func subtleControl(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.22 : 0.045),
                radius: 1.5,
                x: 0,
                y: 0.75
            )
        }

        public static func card(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.26 : 0.05),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func cover(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.18 : 0.06),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func floatingHUD(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.44 : 0.16),
                radius: 10.0,
                x: 0,
                y: 3.5
            )
        }

        /// Subtle elevation shadow separating the floating page badge pill from underlying dense paper text.
        public static func readerFloatingRailBadge(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.34 : 0.14),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func popover(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.48 : 0.16),
                radius: 16.0,
                x: 0,
                y: 6.0
            )
        }

        /// Subtle physical sheet elevation for PDF, EPUB, and Markdown pages over the reader backdrop.
        public static func readerPaper(isDark: Bool) -> MarginShadowSpec {
            MarginShadowSpec(
                color: MarginRGBA(hex: 0x000000, alpha: isDark ? 0.42 : 0.11),
                radius: isDark ? 12.0 : 8.0,
                x: 0,
                y: isDark ? 3.0 : 2.0
            )
        }

        /// Canonical dimmed backdrop scrim behind centered modal sheets and dialogs.
        public static func modalScrim(isDark: Bool) -> MarginRGBA {
            MarginRGBA(hex: 0x000000, alpha: isDark ? 0.48 : 0.24)
        }
    }

    // MARK: - Unified Anchored Popover Geometry Tokens
    public enum Popover {
        public static let anchorGap: CGFloat = 8.0
        public static let containerPadding: CGFloat = 12.0
        public static let arrowWidth: CGFloat = 14.0
        public static let arrowHeight: CGFloat = 7.0
        public static let arrowEdgeMargin: CGFloat = 22.0
        public static let cornerRadius: CGFloat = Radius.panel
    }

    // MARK: - Typography Scale (Tabular Numerals & Exact MN4 Optical Hierarchy)
    public enum Typography {
        public static let libraryHeaderTitle: Font = .system(size: 18, weight: .bold)
        public static let emptyStateTitle: Font = .system(size: 14, weight: .medium)
        public static let sectionHeader: Font = .system(size: 11, weight: .semibold)
        public static func sidebarRow(selected: Bool) -> Font {
            .system(size: 13, weight: selected ? .semibold : .regular)
        }
        public static func toolbarItem(selected: Bool = false) -> Font {
            .system(size: 12, weight: selected ? .semibold : .medium)
        }
        public static let subbarTitle: Font = .system(size: 11.5, weight: .medium)
        public static let cardTitle: Font = .system(size: 13, weight: .semibold)
        public static let cardBody: Font = .system(size: 12, weight: .regular)
        public static let cardMeta: Font = .system(size: 11, weight: .regular)
        public static let outlineTitle: Font = .system(size: 13.5, weight: .medium)
        public static let outlineBody: Font = .system(size: 12.5, weight: .regular)
        public static let reviewQuestion: Font = .system(size: 15.5, weight: .medium)
        public static let reviewAnswer: Font = .system(size: 13.5, weight: .regular)
        public static let shelfItemTitle: Font = .system(size: 12.5, weight: .medium)
        public static let shelfItemMeta: Font = .system(size: 11, weight: .regular).monospacedDigit()
        public static let caption: Font = .system(size: 11, weight: .regular)
        public static let microNumeric: Font = .system(size: 11, weight: .medium).monospacedDigit()
    }

    // MARK: - AppKit / CoreText Point Sizes (Zero Magic Numbers in NSView / CoreGraphics Renderers)
    public enum FontSize {
        public static let libraryHeaderTitle: CGFloat = 18.0
        public static let reviewQuestion: CGFloat = 15.5
        public static let reviewAnswer: CGFloat = 13.5
        public static let cardTitle: CGFloat = 13.0
        public static let sidebarRow: CGFloat = 13.0
        public static let shelfItemTitle: CGFloat = 12.5
        public static let cardBody: CGFloat = 12.0
        public static let toolbarItem: CGFloat = 12.0
        public static let subbarTitle: CGFloat = 11.5
        public static let cardMeta: CGFloat = 11.0
        public static let caption: CGFloat = 11.0
        public static let microNumeric: CGFloat = 11.0
    }

    // MARK: - Canonical 120Hz Motion & Transition Tokens (Single Source of Truth)
    public enum Motion {
        public static let microHoverDuration: TimeInterval = 0.11
        public static let microHover: Animation = .easeOut(duration: microHoverDuration)

        public static let quickFadeDuration: TimeInterval = 0.14
        public static let quickFade: Animation = .easeOut(duration: quickFadeDuration)

        public static let themeCrossfadeDuration: TimeInterval = quickFadeDuration
        public static let pageTurnDuration: TimeInterval = 0.16
        public static let immersiveDockHiddenOffsetY: CGFloat = 12
        public static let immersiveDockBottomPadding: CGFloat = 20
        public static let immersiveDockHoverZoneHeight: CGFloat = 72

        public static let segmentEaseDuration: TimeInterval = 0.16
        public static let segmentEase: Animation = .easeInOut(duration: segmentEaseDuration)

        public static let tactilePress: Animation = .spring(response: 0.16, dampingFraction: 0.82)
        public static let snappySpring: Animation = .spring(response: 0.22, dampingFraction: 0.85)
        public static let panelSpring: Animation = .spring(response: 0.27, dampingFraction: 0.88)
        public static let cardChoreography: Animation = .spring(response: 0.34, dampingFraction: 0.84)
        public static let cardFlip: Animation = .spring(response: 0.36, dampingFraction: 0.86)

        public static let zoomEaseDuration: TimeInterval = 0.22
        public static let splitResetDuration: TimeInterval = 0.24
        public static let pulseRingDuration: TimeInterval = 1.65
        public static let nodePulseHaloDuration: TimeInterval = 0.56
        public static let nodePulseHalo: Animation = .easeOut(duration: nodePulseHaloDuration)

        /// Single source of truth for the 120Hz `CALayer` 3D perspective Review card flip.
        public enum CardFlip {
            public static let duration: TimeInterval = 0.38
            public static let perspectiveM34: CGFloat = -1.0 / 2000.0
            public static let midScale: CGFloat = 0.88
            public static let peakDimOpacity: Float = 0.12
            public static let timingControlPoint1: (Float, Float) = (0.32, 0.0)
            public static let timingControlPoint2: (Float, Float) = (0.22, 1.0)
            public static let restShadowRadius: CGFloat = 10.0
            public static let peakShadowRadius: CGFloat = 28.0
            public static let restShadowOffsetY: CGFloat = -2.0
            public static let peakShadowOffsetY: CGFloat = -14.0
            public static func restShadowOpacity(isDark: Bool) -> Float { isDark ? 0.24 : 0.08 }
            public static func peakShadowOpacity(isDark: Bool) -> Float { isDark ? 0.38 : 0.20 }
        }

        public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : animation
        }
    }

    // MARK: - Split Stage Geometry & Snap Ratios
    public enum SplitStage {
        public static let goldenResetRatio: Double = 0.50
        public static let minimumPaneLength: CGFloat = 220
        /// Minimum document pane width preserved when the mind-map pane temporarily
        /// borrows width to host the Format Inspector without starving the canvas.
        public static let minimumDocumentPaneWhileBorrowing: CGFloat = 300
        public static let dividerHitSlop: CGFloat = 5.0
        public static let snapRatios: [Double] = [0.382, 0.46, 0.50, 0.54, 0.618]
        public static let snapTolerance: Double = 0.011
    }

    // MARK: - Floating Excerpt HUD Metrics
    public enum ExcerptHUD {
        public static let cornerRadius: CGFloat = Radius.capsule
        public static let primaryRowHeight: CGFloat = 34
        public static let compactSlotWidth: CGFloat = 32
        public static let narrowSlotWidth: CGFloat = 28
        public static let textActionWidth: CGFloat = 46
        public static let pointerHeight: CGFloat = 6.5
        public static let deleteTint = MarginRGBA(hex: 0xFF6B6B)
        public static let linkTint = MarginRGBA(hex: 0x6EB5FF)
    }

    // MARK: - Review Stage and Rating Semantics
    // V9 frozen review targets, corroborated by the official MN4 review image.
    // The review stage keeps its charcoal surround across themes; card paper stays themed.
    public enum Review {
        public static let stageBackground = MarginRGBA(hex: 0x3E3E3E)
        public static let toolbarBackground = MarginRGBA(hex: 0x4C4C4C)
        public static let stageForeground = MarginRGBA(hex: 0xFFFFFF)
        // FSRS rating semantic colors: 重来=red, 困难=orange/amber, 良好=green, 简单=blue
        public static let again = MarginRGBA(hex: 0xE54D4D)
        public static let hard = MarginRGBA(hex: 0xF0922B)
        public static let good = MarginRGBA(hex: 0x3BB273)
        public static let easy = MarginRGBA(hex: 0x3B82F6)
        public static let ratingForeground = MarginRGBA(hex: 0xFFFFFF)

        // Review Stage Layout Geometry
        public static let queueSidebarWidth: CGFloat = 224
        public static let floatingQueueMaxWidth: CGFloat = 264
        public static let contextSwitcherHeight: CGFloat = 24
        public static let contextSegmentWidth: CGFloat = 70
        public static let actionBarHeight: CGFloat = 34
        public static let cardStageVerticalPadding: CGFloat = 12
        public static let cardStageMinimumHeight: CGFloat = 164
        public static let cardStageWidthFraction: CGFloat = 0.82
    }

    // MARK: - Canonical Reader Paper & Ink (PDF, EPUB, Markdown, Thumbnail & Review Crop)
    // V9 paper targets are sampled from the official /mn4/document-reading-settings/
    // theme_{white,dark,gray,sepia,green}.webp references (1200 × 1718).
    // The flat paper sample is x1000...1149, y150...229: all 12,000 decoded pixels agree.
    // These iPad captures establish color behavior only, never macOS window geometry.
    // The compressed source may differ from original app color constants by a small amount.
    public static func readerPaperBackground(for preset: ThemePreset) -> MarginRGBA {
        switch preset {
        case .lightWhite:    return MarginRGBA(hex: 0xFFFFFF)
        // Elevated dark charcoal paper (prevents #000000 halation & black-hole cutout on dark backdrop).
        case .darkBlack:     return MarginRGBA(hex: 0x222224)
        case .softGray:      return MarginRGBA(hex: 0x4C4B4E)
        case .warmParchment: return MarginRGBA(hex: 0xF8F2E2)
        // Calm bright sage paper clearly separated from recessed sage chrome and backdrop.
        case .eyeCareGreen:  return MarginRGBA(hex: 0xF1FBE2)
        }
    }

    public static func readerPaperInk(for preset: ThemePreset) -> MarginRGBA {
        switch preset {
        case .lightWhite:    return MarginRGBA(hex: 0x1C1D20)
        case .darkBlack:     return MarginRGBA(hex: 0xDCDCE0)
        case .softGray:      return MarginRGBA(hex: 0xDFDFE2)
        // In the official theme references, original black glyph cores remain black.
        // Tint the paper rather than lifting the document's black endpoint into brown or green.
        case .warmParchment: return MarginRGBA(hex: 0x000000)
        case .eyeCareGreen:  return MarginRGBA(hex: 0x000000)
        }
    }

    /// Selection ring sampled from the official MN4 color palette and macOS excerpt bar.
    /// Compressed references cluster around #FF80FF; this is a visual target, not a source constant.
    public static let swatchSelectionRing = MarginRGBA(hex: 0xFF80FF)

    /// MN4 signature 6 quick swatches (`0` Light Yellow, `1` Light Green, `2` Light Blue, `3` Light Pink, `15` Light Purple, `8` Amber Orange)
    public static let quickExcerptSwatchIndices: [Int] = [0, 1, 2, 3, 15, 8]

    // MARK: - Exact 16-Color `defaultExcerptColorTemplate` (`mbooks-annotation{0|1|2}{0..f}`)
    // Existing excerpt color indices are retained; V9 changes chrome and paper, not stored highlight semantics.
    public static let highlightPalette: [MarginHighlightSwatch] = [
        // 0 (`0`): Light Yellow (#FFFFAA — MN4 Default Yellow 1)
        .init(
            index: 0,
            name: "浅柠檬黄",
            englishName: "Light Yellow",
            base: .init(hex: 0xFFFFAA),
            cardHeader: .init(hex: 0xD6B024),
            cardTintLight: .init(hex: 0xFFF9C4),
            cardTintDark: .init(hex: 0x3B3519),
            headerBandLight: .init(hex: 0xFCEEB0),
            headerBandDark: .init(hex: 0x423B1C),
            branchWire: .init(hex: 0xC8A528)
        ),
        // 1 (`1`): Light Green (#BEFFBE — MN4 Classic Mint Green 2)
        .init(
            index: 1,
            name: "浅薄荷绿",
            englishName: "Light Green",
            base: .init(hex: 0xBEFFBE),
            cardHeader: .init(hex: 0x52B762),
            cardTintLight: .init(hex: 0xDCFBE0),
            cardTintDark: .init(hex: 0x1D3722),
            headerBandLight: .init(hex: 0xC5F8C2),
            headerBandDark: .init(hex: 0x224028),
            branchWire: .init(hex: 0x50AC5E)
        ),
        // 2 (`2`): Light Blue (#ADD2FF — MN4 Classic Sky Blue 3)
        .init(
            index: 2,
            name: "浅天空蓝",
            englishName: "Light Blue",
            base: .init(hex: 0xADD2FF),
            cardHeader: .init(hex: 0x5693E3),
            cardTintLight: .init(hex: 0xDCEBFF),
            cardTintDark: .init(hex: 0x1E2D44),
            headerBandLight: .init(hex: 0xC2DFFD),
            headerBandDark: .init(hex: 0x233550),
            branchWire: .init(hex: 0x5A90DC)
        ),
        // 3 (`3`): Light Pink (#FFAABE — MN4 Classic Sakura Pink 4)
        .init(
            index: 3,
            name: "浅樱花粉",
            englishName: "Light Pink",
            base: .init(hex: 0xFFAABE),
            cardHeader: .init(hex: 0xDE708E),
            cardTintLight: .init(hex: 0xFDE2EA),
            cardTintDark: .init(hex: 0x3D212B),
            headerBandLight: .init(hex: 0xFCD4E0),
            headerBandDark: .init(hex: 0x452531),
            branchWire: .init(hex: 0xD4728E)
        ),
        // 4 (`4`): Bright Yellow (#FFFF00 — MN4 Vivid Gold Yellow 5)
        .init(
            index: 4,
            name: "明亮柠檬黄",
            englishName: "Bright Yellow",
            base: .init(hex: 0xFFFF00),
            cardHeader: .init(hex: 0xD19E14),
            cardTintLight: .init(hex: 0xFFF59E),
            cardTintDark: .init(hex: 0x403612),
            headerBandLight: .init(hex: 0xFFEE8A),
            headerBandDark: .init(hex: 0x483D15),
            branchWire: .init(hex: 0xC69614)
        ),
        // 5 (`5`): Bright Green (#00FF00 — MN4 Vivid Sprout Green 6)
        .init(
            index: 5,
            name: "鲜翠嫩绿",
            englishName: "Bright Green",
            base: .init(hex: 0x00FF00),
            cardHeader: .init(hex: 0x2DA642),
            cardTintLight: .init(hex: 0xD4F8D6),
            cardTintDark: .init(hex: 0x1A3820),
            headerBandLight: .init(hex: 0xBEF4C2),
            headerBandDark: .init(hex: 0x1F4226),
            branchWire: .init(hex: 0x329F45)
        ),
        // 6 (`6`): Bright Cyan (#00BEFF — MN4 Glacier Cyan 7)
        .init(
            index: 6,
            name: "冰川亮青",
            englishName: "Bright Cyan",
            base: .init(hex: 0x00BEFF),
            cardHeader: .init(hex: 0x2299DD),
            cardTintLight: .init(hex: 0xD4F0FE),
            cardTintDark: .init(hex: 0x193142),
            headerBandLight: .init(hex: 0xB8E9FD),
            headerBandDark: .init(hex: 0x1D394D),
            branchWire: .init(hex: 0x2C9AD8)
        ),
        // 7 (`7`): Coral Red (#FF0000 — MN4 Emphasis Red 8)
        .init(
            index: 7,
            name: "绯红重点",
            englishName: "Coral Red",
            base: .init(hex: 0xFF0000),
            cardHeader: .init(hex: 0xD8484E),
            cardTintLight: .init(hex: 0xFDE0E1),
            cardTintDark: .init(hex: 0x401E21),
            headerBandLight: .init(hex: 0xFCCFD1),
            headerBandDark: .init(hex: 0x492226),
            branchWire: .init(hex: 0xCF4C52)
        ),
        // 8 (`8`): Amber Orange (#FF8000 — MN4 Warm Orange 9)
        .init(
            index: 8,
            name: "琥珀亮橙",
            englishName: "Amber Orange",
            base: .init(hex: 0xFF8000),
            cardHeader: .init(hex: 0xE6833A),
            cardTintLight: .init(hex: 0xFDE6CE),
            cardTintDark: .init(hex: 0x402B19),
            headerBandLight: .init(hex: 0xFBD8B5),
            headerBandDark: .init(hex: 0x48301C),
            branchWire: .init(hex: 0xDC7E38)
        ),
        // 9 (`9`): Pine Emerald (#008040 — MN4 Deep Forest Green 10)
        .init(
            index: 9,
            name: "松石深绿",
            englishName: "Forest Green",
            base: .init(hex: 0x008040),
            cardHeader: .init(hex: 0x228450),
            cardTintLight: .init(hex: 0xD5F0E0),
            cardTintDark: .init(hex: 0x183325),
            headerBandLight: .init(hex: 0xC2E9D3),
            headerBandDark: .init(hex: 0x1D3C2B),
            branchWire: .init(hex: 0x278352)
        ),
        // 10 (`a`): Royal Cobalt (#003EB3 — MN4 Deep Indigo Blue 11)
        .init(
            index: 10,
            name: "皇家深蓝",
            englishName: "Royal Blue",
            base: .init(hex: 0x003EB3),
            cardHeader: .init(hex: 0x3462C8),
            cardTintLight: .init(hex: 0xDAE4FB),
            cardTintDark: .init(hex: 0x1D2742),
            headerBandLight: .init(hex: 0xC8D8FA),
            headerBandDark: .init(hex: 0x222F4F),
            branchWire: .init(hex: 0x3B67C6)
        ),
        // 11 (`b`): Crimson Wine (#CF1B11 — MN4 Deep Crimson 12)
        .init(
            index: 11,
            name: "胭脂深红",
            englishName: "Crimson Red",
            base: .init(hex: 0xCF1B11),
            cardHeader: .init(hex: 0xBF352C),
            cardTintLight: .init(hex: 0xFADCD9),
            cardTintDark: .init(hex: 0x3D1E1D),
            headerBandLight: .init(hex: 0xF7CCC8),
            headerBandDark: .init(hex: 0x462220),
            branchWire: .init(hex: 0xBA3B32)
        ),
        // 12 (`c`): Pure Ivory White (#FFFFFF — MN4 Clean White 13)
        .init(
            index: 12,
            name: "素雅纯白",
            englishName: "Ivory White",
            base: .init(hex: 0xFFFFFF),
            cardHeader: .init(hex: 0x9CA3AF),
            cardTintLight: .init(hex: 0xFAFBFD),
            cardTintDark: .init(hex: 0x2B2F38),
            headerBandLight: .init(hex: 0xF3F4F7),
            headerBandDark: .init(hex: 0x303540),
            branchWire: .init(hex: 0x8C95A4)
        ),
        // 13 (`d`): Mist Silver (#DADADA — MN4 Light Gray 14)
        .init(
            index: 13,
            name: "浅雾银灰",
            englishName: "Light Gray",
            base: .init(hex: 0xDADADA),
            cardHeader: .init(hex: 0x8A919C),
            cardTintLight: .init(hex: 0xECEEF2),
            cardTintDark: .init(hex: 0x272B33),
            headerBandLight: .init(hex: 0xE3E6EC),
            headerBandDark: .init(hex: 0x2D323B),
            branchWire: .init(hex: 0x808894)
        ),
        // 14 (`e`): Slate Gray (#B4B4B4 — MN4 Medium Slate 15)
        .init(
            index: 14,
            name: "石板中灰",
            englishName: "Slate Gray",
            base: .init(hex: 0xB4B4B4),
            cardHeader: .init(hex: 0x6A717D),
            cardTintLight: .init(hex: 0xE2E5EB),
            cardTintDark: .init(hex: 0x22262E),
            headerBandLight: .init(hex: 0xD6DAE2),
            headerBandDark: .init(hex: 0x272C35),
            branchWire: .init(hex: 0x676E7A)
        ),
        // 15 (`f`): Lilac Purple (#C39DE0 — MN4 Signature Lilac Purple 16)
        .init(
            index: 15,
            name: "丁香浅紫",
            englishName: "Light Purple",
            base: .init(hex: 0xC39DE0),
            cardHeader: .init(hex: 0x9C78C8),
            cardTintLight: .init(hex: 0xECE4F8),
            cardTintDark: .init(hex: 0x2F233E),
            headerBandLight: .init(hex: 0xDFDAF4),
            headerBandDark: .init(hex: 0x362848),
            branchWire: .init(hex: 0x9878C2)
        )
    ]

    public static func swatch(_ index: Int) -> MarginHighlightSwatch {
        let safe = ((index % 16) + 16) % 16
        return highlightPalette[safe]
    }

    /// Theme-calibrated reader text highlight fill engineered for true GPU `.multiply`
    /// (light themes) and `.screen` (dark themes) compositing against live PDF tiles.
    /// Guarantees >= 7.0:1 AAA on light themes, >= 6.0:1 on `darkBlack`, and >= 4.8:1 (WCAG AA)
    /// on `softGray` across all 16 swatches while preserving vivid jewel hues on dark paper.
    public static func readerHighlightFill(
        colorIndex: Int,
        theme: ThemePreset,
        selected: Bool = false
    ) -> MarginRGBA {
        let base = swatch(colorIndex).base
        let r = base.r
        let g = base.g
        let b = base.b

        @inline(__always)
        func srgbToLinear(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }

        @inline(__always)
        func linearLuminance(_ cr: Double, _ cg: Double, _ cb: Double) -> Double {
            0.2126 * srgbToLinear(cr) + 0.7152 * srgbToLinear(cg) + 0.0722 * srgbToLinear(cb)
        }

        switch theme {
        case .darkBlack, .softGray:
            // Saturation-preserving jewel luminance cap for `.screen` compositing:
            // Strip neutral white wash (`min(r,g,b)`) before luminance capping so pastel
            // swatches become vivid jewel tones rather than washed-out grey slabs.
            let minC = min(r, min(g, b))
            let maxC = max(r, max(g, b))
            let chroma = maxC - minC
            let jr: Double
            let jg: Double
            let jb: Double
            if chroma > 0.05 {
                let wash = minC * 0.92
                var tr = r - wash
                var tg = g - wash
                var tb = b - wash
                let peak = max(tr, max(tg, tb))
                if peak > 0.01 {
                    let norm = 0.85 / peak
                    tr *= norm
                    tg *= norm
                    tb *= norm
                }
                let jLuma = linearLuminance(tr, tg, tb)
                let linCap = (theme == .darkBlack) ? 0.125 : 0.045
                if jLuma > linCap {
                    let scale = pow(linCap / max(1e-5, jLuma), 1.0 / 2.2)
                    tr *= scale
                    tg *= scale
                    tb *= scale
                }
                jr = tr
                jg = tg
                jb = tb
            } else {
                let luma = linearLuminance(r, g, b)
                let linCap = (theme == .darkBlack) ? 0.08 : 0.025
                let scale = luma > linCap ? pow(linCap / max(1e-5, luma), 1.0 / 2.2) : 1.0
                jr = r * scale
                jg = g * scale
                jb = b * scale
            }
            let alpha: Double = (theme == .darkBlack)
                ? (selected ? 0.56 : 0.46)
                : (selected ? 0.44 : 0.36)
            return MarginRGBA(
                r: min(1.0, max(0.0, jr)),
                g: min(1.0, max(0.0, jg)),
                b: min(1.0, max(0.0, jb)),
                a: alpha
            )

        case .lightWhite, .warmParchment, .eyeCareGreen:
            // True `.multiply` compositing leaves dark PDF ink 100% untouched while tinting paper.
            // Moderate alpha on deep swatches so all 16 swatches maintain >= 7.0:1 AAA contrast.
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let baseAlpha: Double = (theme == .lightWhite)
                ? (selected ? 0.62 : 0.50)
                : (selected ? 0.60 : 0.48)
            let alpha: Double = luma < 0.45
                ? baseAlpha * (0.50 + 0.50 * (luma / 0.45))
                : baseAlpha
            return base.withOpacity(alpha)
        }
    }

    /// Canonical swatch fill & border for the 5-theme picker shared across Reader, Library, and Study UIs.
    public static func themePickerSwatch(for preset: ThemePreset) -> (fill: MarginRGBA, border: MarginRGBA) {
        switch preset {
        case .lightWhite:
            return (MarginRGBA(hex: 0xFFFFFF), MarginRGBA(hex: 0xC8CDD6))
        case .warmParchment:
            return (MarginRGBA(hex: 0xF5EBD6), MarginRGBA(hex: 0xCBBCA0))
        case .softGray:
            return (MarginRGBA(hex: 0xD3D7DC), MarginRGBA(hex: 0xA2A8B2))
        case .darkBlack:
            return (MarginRGBA(hex: 0x222428), MarginRGBA(hex: 0x4E535E))
        case .eyeCareGreen:
            return (MarginRGBA(hex: 0xCFE3C4), MarginRGBA(hex: 0x99B58C))
        }
    }

    // MARK: - V9 Theme Palettes (Frozen Targets + Documented Web / Asset Evidence)
    // Paper colors above are measured; panel shades are semantic adaptations of those families.
    // Light shelf/sidebar/selection/accent follow the Manager's frozen macOS reference targets.
    // Assets.car confirms secondaryText #606367, mutedText #747378, settings #F1F2F4 / #E0E0E0.

    /// 1. 白色 — frozen macOS shelf #F2F2F2, white sidebar, blue #458FF4 selection.
    private static let lightWhitePalette = MarginThemePalette(
        preset: .lightWhite,
        isDark: false,
        windowBackground: .init(hex: 0xF2F2F2),
        sidebarBackground: .init(hex: 0xFFFFFF),
        toolbarBackground: .init(hex: 0xFFFFFF),
        floatingBarBackground: .init(hex: 0xFFFFFF, alpha: 0.98),
        readerBackdrop: .init(hex: 0xF2F2F2),
        readerPageTint: .init(hex: 0xFFFFFF, alpha: 0.0),
        mindMapBackground: .init(hex: 0xF2F2F2),
        mindMapGridDot: .init(hex: 0xD9D9D9, alpha: 0.16),
        cardBackground: .init(hex: 0xFFFFFF),
        cardElevatedBackground: .init(hex: 0xFFFFFF),
        cardBorder: .init(hex: 0xD7D7D7),
        primaryText: .init(hex: 0x1C1C1E),
        secondaryText: .init(hex: 0x606367),
        mutedText: .init(hex: 0x747378),
        divider: .init(hex: 0xE4E4E4),
        accent: .init(hex: 0x458FF4),
        selectionFill: .init(hex: 0x458FF4, alpha: 0.12),
        sidebarSelectionPill: .init(hex: 0xEDF7FF),
        segmentedTrack: .init(hex: 0xE0E0E0),
        segmentedActiveThumb: .init(hex: 0xFFFFFF),
        docTabStripBackground: .init(hex: 0xF3F4F6),
        mindMapSubbarBackground: .init(hex: 0xFFFFFF),
        defaultBranchWire: .init(hex: 0x909090),
        crossLinkAccent: .init(hex: 0x2B995A),
        splitHandleIdle: .init(hex: 0xBDBDBD),
        subtleSurface: .init(hex: 0xF1F2F4),
        dashedSeparator: .init(hex: 0xD4D4D4),
        statusDanger: .init(hex: 0xD94842),
        statusWarning: .init(hex: 0xC08A2E),
        statusSuccess: .init(hex: 0x299657),
        notebookCoverSpine: .init(hex: 0xCFD7E3),
        notebookCoverFillTop: .init(hex: 0xFAFBFD),
        notebookCoverFillBottom: .init(hex: 0xEFF2F7),
        libraryFolderBack: .init(hex: 0xE2E5EC),
        libraryFolderFrontTop: .init(hex: 0xF5F6F8),
        libraryFolderFrontBottom: .init(hex: 0xE8EBF0),
        virtualCoverSpine: .init(hex: 0xDCE2EB),
        virtualCoverFillTop: .init(hex: 0xFDFDFB),
        virtualCoverFillBottom: .init(hex: 0xF6F7F9),
        virtualCoverBand: .init(hex: 0x458FF4, alpha: 0.28),
        libraryFolderMidPaper: .init(hex: 0xFFFFFF),
        selectionCheckBlue: .init(hex: 0x458FF4),
        libraryShelfBackground: .init(hex: 0xF2F2F2),
        libraryFolderTopLip: .init(hex: 0xFFFFFF, alpha: 0.88)
    )

    /// 2. 暗黑 — Mac library sample: shelf/top #212121 and metadata card #151515; reader paper stays black.
    private static let darkBlackPalette = MarginThemePalette(
        preset: .darkBlack,
        isDark: true,
        windowBackground: .init(hex: 0x212121),
        sidebarBackground: .init(hex: 0x1A1A1A),
        toolbarBackground: .init(hex: 0x212121),
        floatingBarBackground: .init(hex: 0x2A2A2A, alpha: 0.98),
        readerBackdrop: .init(hex: 0x111113),
        readerPageTint: .init(hex: 0x1A1A1D, alpha: 0.16),
        mindMapBackground: .init(hex: 0x212121),
        mindMapGridDot: .init(hex: 0x3C3C3C, alpha: 0.15),
        cardBackground: .init(hex: 0x1A1A1D),
        cardElevatedBackground: .init(hex: 0x2A2A2E),
        cardBorder: .init(hex: 0x3A3A3F),
        primaryText: .init(hex: 0xE2E2E2),
        secondaryText: .init(hex: 0xB4B4B4),
        mutedText: .init(hex: 0x8E8E93),
        divider: .init(hex: 0x363636),
        accent: .init(hex: 0x458FF4),
        selectionFill: .init(hex: 0x458FF4, alpha: 0.18),
        sidebarSelectionPill: .init(hex: 0x458FF4, alpha: 0.18),
        segmentedTrack: .init(hex: 0x151515),
        segmentedActiveThumb: .init(hex: 0x3A3A3A),
        docTabStripBackground: .init(hex: 0x212121),
        mindMapSubbarBackground: .init(hex: 0x212121),
        defaultBranchWire: .init(hex: 0x8E8E93),
        crossLinkAccent: .init(hex: 0x48BF7A),
        splitHandleIdle: .init(hex: 0x525252),
        subtleSurface: .init(hex: 0x2E2E2E),
        dashedSeparator: .init(hex: 0x444444),
        statusDanger: .init(hex: 0xEE6B66),
        statusWarning: .init(hex: 0xD2A24F),
        statusSuccess: .init(hex: 0x48BF7A),
        notebookCoverSpine: .init(hex: 0x353A46),
        notebookCoverFillTop: .init(hex: 0x2B2F38),
        notebookCoverFillBottom: .init(hex: 0x24272F),
        libraryFolderBack: .init(hex: 0x22242A),
        libraryFolderFrontTop: .init(hex: 0x303238),
        libraryFolderFrontBottom: .init(hex: 0x26282E),
        virtualCoverSpine: .init(hex: 0x323640),
        virtualCoverFillTop: .init(hex: 0x282A30),
        virtualCoverFillBottom: .init(hex: 0x222429),
        virtualCoverBand: .init(hex: 0x458FF4, alpha: 0.34),
        libraryFolderMidPaper: .init(hex: 0x40444E),
        selectionCheckBlue: .init(hex: 0x458FF4),
        libraryShelfBackground: .init(hex: 0x212121),
        libraryFolderTopLip: .init(hex: 0xFFFFFF, alpha: 0.14)
    )

    /// 3. 灰色 — measured #4C4B4E paper; charcoal panels keep the brighter gray polarity distinct from black.
    private static let softGrayPalette = MarginThemePalette(
        preset: .softGray,
        isDark: true,
        windowBackground: .init(hex: 0x4C4B4E),
        sidebarBackground: .init(hex: 0x444346),
        toolbarBackground: .init(hex: 0x4C4B4E),
        floatingBarBackground: .init(hex: 0x57565A, alpha: 0.98),
        readerBackdrop: .init(hex: 0x3D383C),
        readerPageTint: .init(hex: 0x4C4B4E, alpha: 0.16),
        mindMapBackground: .init(hex: 0x4C4B4E),
        mindMapGridDot: .init(hex: 0x79787B, alpha: 0.15),
        cardBackground: .init(hex: 0x555457),
        cardElevatedBackground: .init(hex: 0x59585B),
        cardBorder: .init(hex: 0x6C6B6F),
        // Readability adaptation: 7.09:1 on the fixed #555457 card, not a sampled official text color.
        primaryText: .init(hex: 0xF8F8FA),
        // Small metadata also appears on the lighter elevated popover surface.
        secondaryText: .init(hex: 0xD0CFD3),
        mutedText: .init(hex: 0xAAA9AD),
        divider: .init(hex: 0x666569),
        // High-contrast MN4 soft-gray active blue so selected TOC/filter/page-jump labels stay crisp on #555457/#4C4B4E.
        accent: .init(hex: 0x72B2FF),
        selectionFill: .init(hex: 0x72B2FF, alpha: 0.22),
        sidebarSelectionPill: .init(hex: 0x72B2FF, alpha: 0.22),
        segmentedTrack: .init(hex: 0x38373A),
        segmentedActiveThumb: .init(hex: 0x68676B),
        docTabStripBackground: .init(hex: 0x444346),
        mindMapSubbarBackground: .init(hex: 0x444346),
        defaultBranchWire: .init(hex: 0xB2B1B5),
        crossLinkAccent: .init(hex: 0x52C784),
        splitHandleIdle: .init(hex: 0x828185),
        subtleSurface: .init(hex: 0x444346),
        dashedSeparator: .init(hex: 0x707074),
        statusDanger: .init(hex: 0xF07570),
        statusWarning: .init(hex: 0xE0AD4E),
        statusSuccess: .init(hex: 0x52C784),
        notebookCoverSpine: .init(hex: 0x484C56),
        notebookCoverFillTop: .init(hex: 0x3E4148),
        notebookCoverFillBottom: .init(hex: 0x36383E),
        libraryFolderBack: .init(hex: 0x34363C),
        libraryFolderFrontTop: .init(hex: 0x45484F),
        libraryFolderFrontBottom: .init(hex: 0x383A40),
        virtualCoverSpine: .init(hex: 0x464A52),
        virtualCoverFillTop: .init(hex: 0x3E4046),
        virtualCoverFillBottom: .init(hex: 0x36383E),
        virtualCoverBand: .init(hex: 0x458FF4, alpha: 0.34),
        libraryFolderMidPaper: .init(hex: 0x565962),
        selectionCheckBlue: .init(hex: 0x458FF4),
        libraryShelfBackground: .init(hex: 0x4C4B4E),
        libraryFolderTopLip: .init(hex: 0xFFFFFF, alpha: 0.14)
    )

    /// 4. 棕褐色 — measured #F8F2E2 paper and #EFE8DA secondary strip; active tools remain blue.
    private static let warmParchmentPalette = MarginThemePalette(
        preset: .warmParchment,
        isDark: false,
        windowBackground: .init(hex: 0xEFE8DA),
        sidebarBackground: .init(hex: 0xF8F2E2),
        toolbarBackground: .init(hex: 0xF8F2E2),
        floatingBarBackground: .init(hex: 0xFCF8EF, alpha: 0.98),
        readerBackdrop: .init(hex: 0xEFE8DA),
        readerPageTint: .init(hex: 0xF8F2E2, alpha: 0.34),
        mindMapBackground: .init(hex: 0xEFE8DA),
        mindMapGridDot: .init(hex: 0xC9C1B0, alpha: 0.16),
        cardBackground: .init(hex: 0xF8F2E2),
        cardElevatedBackground: .init(hex: 0xFCF8EF),
        cardBorder: .init(hex: 0xD9D1C0),
        primaryText: .init(hex: 0x3F3528),
        // Preserve the parchment hue while keeping small shelf metadata readable.
        secondaryText: .init(hex: 0x6F6659),
        mutedText: .init(hex: 0x9A9183),
        divider: .init(hex: 0xE0D8C8),
        accent: .init(hex: 0x458FF4),
        selectionFill: .init(hex: 0x458FF4, alpha: 0.12),
        sidebarSelectionPill: .init(hex: 0x458FF4, alpha: 0.12),
        segmentedTrack: .init(hex: 0xE8E0D0),
        segmentedActiveThumb: .init(hex: 0xFCF8EF),
        docTabStripBackground: .init(hex: 0xEFE8DA),
        mindMapSubbarBackground: .init(hex: 0xF8F2E2),
        defaultBranchWire: .init(hex: 0xA59B89),
        crossLinkAccent: .init(hex: 0x359A5C),
        splitHandleIdle: .init(hex: 0xBEB4A2),
        subtleSurface: .init(hex: 0xEFE8DA),
        dashedSeparator: .init(hex: 0xD3C9B6),
        statusDanger: .init(hex: 0xC8463B),
        statusWarning: .init(hex: 0xB5781E),
        statusSuccess: .init(hex: 0x2E8E53),
        notebookCoverSpine: .init(hex: 0xD2C3AA),
        notebookCoverFillTop: .init(hex: 0xFBF4E4),
        notebookCoverFillBottom: .init(hex: 0xEFE5CE),
        libraryFolderBack: .init(hex: 0xDDD3BC),
        libraryFolderFrontTop: .init(hex: 0xF6F0E2),
        libraryFolderFrontBottom: .init(hex: 0xE7DEC9),
        virtualCoverSpine: .init(hex: 0xD9CDB7),
        virtualCoverFillTop: .init(hex: 0xFDF8EC),
        virtualCoverFillBottom: .init(hex: 0xF3EBDA),
        virtualCoverBand: .init(hex: 0x458FF4, alpha: 0.28),
        libraryFolderMidPaper: .init(hex: 0xFFF9EE),
        selectionCheckBlue: .init(hex: 0x458FF4),
        libraryShelfBackground: .init(hex: 0xEFE8DA),
        libraryFolderTopLip: .init(hex: 0xFFFBF2, alpha: 0.80)
    )

    /// 5. 绿色 — 3-step sage depth hierarchy: recessed #DCEBC7 backdrop, #E7F4D4 chrome, #F1FBE2 paper.
    private static let eyeCareGreenPalette = MarginThemePalette(
        preset: .eyeCareGreen,
        isDark: false,
        windowBackground: .init(hex: 0xDCEBC7),
        sidebarBackground: .init(hex: 0xE7F4D4),
        toolbarBackground: .init(hex: 0xE7F4D4),
        floatingBarBackground: .init(hex: 0xF6FDE9, alpha: 0.98),
        readerBackdrop: .init(hex: 0xDCEBC7),
        readerPageTint: .init(hex: 0xF1FBE2, alpha: 0.34),
        mindMapBackground: .init(hex: 0xDCEBC7),
        mindMapGridDot: .init(hex: 0xB4C99A, alpha: 0.18),
        cardBackground: .init(hex: 0xEEF9DD),
        cardElevatedBackground: .init(hex: 0xF6FDE9),
        cardBorder: .init(hex: 0xC2D7A9),
        primaryText: .init(hex: 0x2B4033),
        // Calm sage contrast with clear separation between chrome, cards, and paper.
        secondaryText: .init(hex: 0x45694D),
        mutedText: .init(hex: 0x708E74),
        divider: .init(hex: 0xC3D7AB),
        accent: .init(hex: 0x458FF4),
        selectionFill: .init(hex: 0x458FF4, alpha: 0.12),
        sidebarSelectionPill: .init(hex: 0x458FF4, alpha: 0.12),
        segmentedTrack: .init(hex: 0xD3E5BC),
        segmentedActiveThumb: .init(hex: 0xF6FDE9),
        docTabStripBackground: .init(hex: 0xDFEECB),
        mindMapSubbarBackground: .init(hex: 0xE7F4D4),
        defaultBranchWire: .init(hex: 0x7F9A74),
        crossLinkAccent: .init(hex: 0x249B5C),
        splitHandleIdle: .init(hex: 0xA6BC94),
        subtleSurface: .init(hex: 0xDCEBC7),
        dashedSeparator: .init(hex: 0xB7CCA1),
        statusDanger: .init(hex: 0xC9473E),
        statusWarning: .init(hex: 0xB57E22),
        statusSuccess: .init(hex: 0x2B8F52),
        notebookCoverSpine: .init(hex: 0xB8D194),
        notebookCoverFillTop: .init(hex: 0xEEFBD6),
        notebookCoverFillBottom: .init(hex: 0xDDF0BC),
        libraryFolderBack: .init(hex: 0xC6DDA3),
        libraryFolderFrontTop: .init(hex: 0xE9F8CE),
        libraryFolderFrontBottom: .init(hex: 0xD6EBB4),
        virtualCoverSpine: .init(hex: 0xC0D79B),
        virtualCoverFillTop: .init(hex: 0xF1FCDA),
        virtualCoverFillBottom: .init(hex: 0xE1F2C2),
        virtualCoverBand: .init(hex: 0x458FF4, alpha: 0.28),
        libraryFolderMidPaper: .init(hex: 0xF4FDE2),
        selectionCheckBlue: .init(hex: 0x458FF4),
        libraryShelfBackground: .init(hex: 0xDCEBC7),
        libraryFolderTopLip: .init(hex: 0xF5FFE2, alpha: 0.82)
    )

    public enum WindowChromeTrafficLights {
        public static let closeFill = MarginRGBA(hex: 0xFF5F57)
        public static let closeStroke = MarginRGBA(hex: 0xE0443E)
        public static let minimizeFill = MarginRGBA(hex: 0xFEBC2E)
        public static let minimizeStroke = MarginRGBA(hex: 0xDEA123)
        public static let zoomFill = MarginRGBA(hex: 0x28C840)
        public static let zoomStroke = MarginRGBA(hex: 0x1AAB29)
    }

    @inline(__always)
    public static func palette(for preset: ThemePreset) -> MarginThemePalette {
        switch preset {
        case .lightWhite: return lightWhitePalette
        case .darkBlack: return darkBlackPalette
        case .softGray: return softGrayPalette
        case .warmParchment: return warmParchmentPalette
        case .eyeCareGreen: return eyeCareGreenPalette
        }
    }

    // MARK: - Canonical MarginNote 4 Shortcut Reference Table

    public struct ShortcutEntry: Identifiable, Sendable {
        public let id: String
        public let category: String
        public let keys: String
        public let action: String

        public init(category: String, keys: String, action: String) {
            self.id = "\(category)-\(keys)"
            self.category = category
            self.keys = keys
            self.action = action
        }
    }

    public static let shortcuts: [ShortcutEntry] = [
        .init(category: "主库与全局导航", keys: "⌘1 / ⌘2 / ⌘3", action: "切换主库分区：文档 / 学习集 / 复习卡片组"),
        .init(category: "主库与全局导航", keys: "⌘N / ⇧⌘N", action: "新建学习集 / 新建文件夹"),
        .init(category: "主库与全局导航", keys: "⌘O", action: "导入本地文档与图片"),
        .init(category: "主库与全局导航", keys: "⌘K / ⇧⌘F", action: "全局搜索（文档全文 + 离线 OCR + 脑图卡片）"),
        .init(category: "主库与全局导航", keys: "⌘/", action: "显示或隐藏快捷键指南"),
        .init(category: "学习集工作区", keys: "⌃1 / ⌃2 / ⌃3 / ⌃4", action: "切换视图：脑图分屏 / 阅读 / 纯脑图 / 文档+大纲"),
        .init(category: "学习集工作区", keys: "⌃5 / ⌃6", action: "切换视图：纯大纲 / 当前学习集闪卡复习"),
        .init(category: "学习集工作区", keys: "⌘0 / ⌥⌘I", action: "展开目录缩略图侧栏 / 打开卡片编辑器"),
        .init(category: "学习集工作区", keys: "⇧⌘T", action: "循环切换 5 套原版界面模板（白色/暗黑/灰色/棕褐色/绿色）"),
        .init(category: "学习集工作区", keys: "⌘G / ⌘[ / ⌘]", action: "快速页码跳转 / 阅读位置后退与前进"),
        .init(category: "摘录与离线 OCR", keys: "⌘E", action: "将当前选中文本或框选区域摘录成卡片"),
        .init(category: "摘录与离线 OCR", keys: "⇧⌘O", action: "切换矩形框选离线 Vision OCR 摘录工具"),
        .init(category: "摘录与离线 OCR", keys: "⇧⌘C", action: "划重点 / 设为填空遮罩 (Cloze)"),
        .init(category: "摘录与离线 OCR", keys: "⇧⌘M", action: "开启/关闭荧光笔与卡片重点遮挡回忆模式"),
        .init(category: "脑图与大纲编辑", keys: "Return", action: "新建同级兄弟卡片"),
        .init(category: "脑图与大纲编辑", keys: "Tab / ⌘Return", action: "新建子卡片 / 大纲向下一级缩进"),
        .init(category: "脑图与大纲编辑", keys: "⇧Tab", action: "大纲提升层级"),
        .init(category: "脑图与大纲编辑", keys: "⌘M", action: "合并选中的多张卡片"),
        .init(category: "脑图与大纲编辑", keys: "⇧⌘J / ⌘.", action: "聚焦当前分支 (Focus) / 折叠与展开子树"),
        .init(category: "脑图与大纲编辑", keys: "⌘L", action: "回源定位至文档对应摘录段落"),
        .init(category: "闪卡复习", keys: "Space", action: "翻转卡片正反面 / 逐项揭示填空"),
        .init(category: "闪卡复习", keys: "1 / 2 / 3 / 4", action: "记忆评分：重来 / 困难 / 良好 / 简单")
    ]
}
