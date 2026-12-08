import SwiftUI
import AppKit

// MARK: - RGBA Value Type (Sendable Theme Values)

public struct AexusRGBA: Codable, Hashable, Sendable {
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

    public func withOpacity(_ newAlpha: Double) -> AexusRGBA {
        AexusRGBA(r: r, g: g, b: b, a: newAlpha)
    }

    public func opacity(_ newAlpha: Double) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a * newAlpha)
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }
}

// MARK: - Unified Shadow Specification (Single Source of Truth Elevation)

public struct AexusShadowSpec: Sendable, Equatable {
    public let color: AexusRGBA
    public let radius: CGFloat
    public let x: CGFloat
    public let y: CGFloat

    public init(color: AexusRGBA, radius: CGFloat, x: CGFloat = 0, y: CGFloat = 0) {
        self.color = color
        self.radius = radius
        self.x = x
        self.y = y
    }

    public static let none = AexusShadowSpec(color: AexusRGBA(hex: 0x000000, alpha: 0.0), radius: 0, x: 0, y: 0)
}

public extension View {
    func readerShadow(_ spec: AexusShadowSpec) -> some View {
        shadow(color: spec.color.color, radius: spec.radius, x: spec.x, y: spec.y)
    }
}

// MARK: - 16 Aexus Reader Highlight & Dual-Band Card Swatches

public struct AexusHighlightSwatch: Identifiable, Sendable {
    public let index: Int
    public let name: String
    public let englishName: String
    /// Primary highlight & swatch dot color (16-color indexed highlight palette)
    public let base: AexusRGBA
    /// Saturated card border / branch wire / active dot ring (`1.0pt` stroke)
    public let cardHeader: AexusRGBA
    /// Pastel header-band & pure-title card fill in Light / Sepia / Green themes
    public let cardTintLight: AexusRGBA
    /// Harmonized deep pastel header-band & pure-title card fill in Dark / Gray themes
    public let cardTintDark: AexusRGBA
    /// Dedicated dual-band top header fill in light modes.
    public let headerBandLight: AexusRGBA
    /// Dedicated dual-band top header fill in dark/charcoal modes
    public let headerBandDark: AexusRGBA
    /// Smooth cubic-bezier branch wire color when branch-colored mode is active
    public let branchWire: AexusRGBA

    public init(
        index: Int,
        name: String,
        englishName: String,
        base: AexusRGBA,
        cardHeader: AexusRGBA,
        cardTintLight: AexusRGBA,
        cardTintDark: AexusRGBA,
        headerBandLight: AexusRGBA? = nil,
        headerBandDark: AexusRGBA? = nil,
        branchWire: AexusRGBA? = nil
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
    public var cardFill: AexusRGBA {
        cardTintLight
    }

    public var pdfHighlightColor: NSColor {
        base.withOpacity(0.36).nsColor
    }

    public func headerFill(isDark: Bool) -> AexusRGBA {
        isDark ? headerBandDark : headerBandLight
    }

    public func pureTitleFill(isDark: Bool) -> AexusRGBA {
        isDark ? cardTintDark : headerBandLight
    }

    public func borderStroke(isDark: Bool) -> AexusRGBA {
        isDark ? base.withOpacity(0.62) : cardHeader.withOpacity(0.72)
    }

    public func clozeMaskFill(isDark: Bool) -> AexusRGBA {
        isDark ? cardHeader.withOpacity(0.24) : base.withOpacity(0.32)
    }
}

// MARK: - Shared Five-Theme UI Palettes

public struct AexusThemePalette: Sendable {
    public let preset: ThemePreset
    public let isDark: Bool
    /// Root backdrop; the library may use its dedicated shelf surface.
    public let windowBackground: AexusRGBA
    /// Full-height navigation surface for the current theme.
    public let sidebarBackground: AexusRGBA
    /// Integrated library and study toolbar surface; geometry lives in AexusTokens.
    public let toolbarBackground: AexusRGBA
    public let floatingBarBackground: AexusRGBA
    public let readerBackdrop: AexusRGBA
    public let readerPageTint: AexusRGBA
    /// Infinite canvas surface; V9 light mode is neutral `#F2F2F2`.
    public let mindMapBackground: AexusRGBA
    public let mindMapGridDot: AexusRGBA
    public let cardBackground: AexusRGBA
    public let cardElevatedBackground: AexusRGBA
    public let cardBorder: AexusRGBA
    public let primaryText: AexusRGBA
    public let secondaryText: AexusRGBA
    public let mutedText: AexusRGBA
    public let divider: AexusRGBA
    public let accent: AexusRGBA
    public let selectionFill: AexusRGBA

    // Extended Aexus Reader Chrome & Canvas Tokens
    public let sidebarSelectionPill: AexusRGBA
    public let segmentedTrack: AexusRGBA
    public let segmentedActiveThumb: AexusRGBA
    public let docTabStripBackground: AexusRGBA
    public let mindMapSubbarBackground: AexusRGBA
    public let darkFloatingHUD: AexusRGBA
    public let darkFloatingHUDText: AexusRGBA
    public let darkFloatingHUDDivider: AexusRGBA
    public let defaultBranchWire: AexusRGBA
    public let crossLinkAccent: AexusRGBA
    public let splitHandleIdle: AexusRGBA

    // Semantic Surface, Interactive, Cover & Status Tokens (Zero Hardcoded RGB Across All Tracks)
    public let onAccentForeground: AexusRGBA
    /// Dark ink for the amber count badge; accent-button white is too faint on this surface.
    public let onWarningForeground: AexusRGBA
    public let hoverFill: AexusRGBA
    public let pressedFill: AexusRGBA
    public let subtleSurface: AexusRGBA
    public let dashedSeparator: AexusRGBA
    public let statusDanger: AexusRGBA
    public let statusWarning: AexusRGBA
    public let statusSuccess: AexusRGBA
    public let statusInfo: AexusRGBA
    public let darkFloatingHUDHover: AexusRGBA
    public let darkFloatingHUDSecondaryText: AexusRGBA
    public let notebookCoverSpine: AexusRGBA
    public let notebookCoverFillTop: AexusRGBA
    public let notebookCoverFillBottom: AexusRGBA
    public let libraryFolderBack: AexusRGBA
    public let libraryFolderFrontTop: AexusRGBA
    public let libraryFolderFrontBottom: AexusRGBA
    public let libraryFolderTopLip: AexusRGBA
    public let virtualCoverSpine: AexusRGBA
    public let virtualCoverFillTop: AexusRGBA
    public let virtualCoverFillBottom: AexusRGBA
    public let virtualCoverBand: AexusRGBA
    public let notebookSpiralRing: AexusRGBA
    public let libraryFolderMidPaper: AexusRGBA
    public let selectionCheckBlue: AexusRGBA
    /// Main library shelf surface, separated from elevated cards and reader paper.
    public let libraryShelfBackground: AexusRGBA

    public init(
        preset: ThemePreset,
        isDark: Bool,
        windowBackground: AexusRGBA,
        sidebarBackground: AexusRGBA,
        toolbarBackground: AexusRGBA,
        floatingBarBackground: AexusRGBA,
        readerBackdrop: AexusRGBA,
        readerPageTint: AexusRGBA,
        mindMapBackground: AexusRGBA,
        mindMapGridDot: AexusRGBA,
        cardBackground: AexusRGBA,
        cardElevatedBackground: AexusRGBA,
        cardBorder: AexusRGBA,
        primaryText: AexusRGBA,
        secondaryText: AexusRGBA,
        mutedText: AexusRGBA,
        divider: AexusRGBA,
        accent: AexusRGBA,
        selectionFill: AexusRGBA,
        sidebarSelectionPill: AexusRGBA? = nil,
        segmentedTrack: AexusRGBA? = nil,
        segmentedActiveThumb: AexusRGBA? = nil,
        docTabStripBackground: AexusRGBA? = nil,
        mindMapSubbarBackground: AexusRGBA? = nil,
        darkFloatingHUD: AexusRGBA? = nil,
        darkFloatingHUDText: AexusRGBA? = nil,
        darkFloatingHUDDivider: AexusRGBA? = nil,
        defaultBranchWire: AexusRGBA? = nil,
        crossLinkAccent: AexusRGBA? = nil,
        splitHandleIdle: AexusRGBA? = nil,
        onAccentForeground: AexusRGBA? = nil,
        hoverFill: AexusRGBA? = nil,
        pressedFill: AexusRGBA? = nil,
        subtleSurface: AexusRGBA? = nil,
        dashedSeparator: AexusRGBA? = nil,
        statusDanger: AexusRGBA? = nil,
        statusWarning: AexusRGBA? = nil,
        statusSuccess: AexusRGBA? = nil,
        statusInfo: AexusRGBA? = nil,
        darkFloatingHUDHover: AexusRGBA? = nil,
        darkFloatingHUDSecondaryText: AexusRGBA? = nil,
        notebookCoverSpine: AexusRGBA? = nil,
        notebookCoverFillTop: AexusRGBA? = nil,
        notebookCoverFillBottom: AexusRGBA? = nil,
        libraryFolderBack: AexusRGBA? = nil,
        libraryFolderFrontTop: AexusRGBA? = nil,
        libraryFolderFrontBottom: AexusRGBA? = nil,
        virtualCoverSpine: AexusRGBA? = nil,
        virtualCoverFillTop: AexusRGBA? = nil,
        virtualCoverFillBottom: AexusRGBA? = nil,
        virtualCoverBand: AexusRGBA? = nil,
        notebookSpiralRing: AexusRGBA? = nil,
        libraryFolderMidPaper: AexusRGBA? = nil,
        selectionCheckBlue: AexusRGBA? = nil,
        libraryShelfBackground: AexusRGBA? = nil,
        libraryFolderTopLip: AexusRGBA? = nil,
        onWarningForeground: AexusRGBA? = nil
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
        self.darkFloatingHUD = darkFloatingHUD ?? AexusRGBA(hex: 0x333333, alpha: 0.98)
        self.darkFloatingHUDText = darkFloatingHUDText ?? AexusRGBA(hex: 0xFFFFFF)
        self.darkFloatingHUDDivider = darkFloatingHUDDivider ?? AexusRGBA(hex: 0x5C5C5C)
        self.defaultBranchWire = defaultBranchWire ?? secondaryText.withOpacity(0.62)
        self.crossLinkAccent = crossLinkAccent ?? (isDark ? AexusRGBA(hex: 0x48BF7A) : AexusRGBA(hex: 0x2B995A))
        self.splitHandleIdle = splitHandleIdle ?? secondaryText.withOpacity(0.45)

        self.onAccentForeground = onAccentForeground ?? AexusRGBA(hex: 0xFFFFFF)
        self.onWarningForeground = onWarningForeground ?? AexusRGBA(hex: 0x1C1C1E)
        self.hoverFill = hoverFill ?? primaryText.withOpacity(isDark ? 0.085 : 0.06)
        self.pressedFill = pressedFill ?? primaryText.withOpacity(isDark ? 0.14 : 0.10)
        self.subtleSurface = subtleSurface ?? cardElevatedBackground
        self.dashedSeparator = dashedSeparator ?? divider
        self.statusDanger = statusDanger ?? (isDark ? AexusRGBA(hex: 0xEE6B66) : AexusRGBA(hex: 0xD94842))
        self.statusWarning = statusWarning ?? (isDark ? AexusRGBA(hex: 0xD9A443) : AexusRGBA(hex: 0xC08A2E))
        self.statusSuccess = statusSuccess ?? (isDark ? AexusRGBA(hex: 0x48BF7A) : AexusRGBA(hex: 0x299657))
        self.statusInfo = statusInfo ?? accent
        self.darkFloatingHUDHover = darkFloatingHUDHover ?? AexusRGBA(hex: 0x474747)
        self.darkFloatingHUDSecondaryText = darkFloatingHUDSecondaryText ?? AexusRGBA(hex: 0xD8D8D8)
        self.notebookCoverSpine = notebookCoverSpine ?? (isDark ? AexusRGBA(hex: 0x3B4F66) : AexusRGBA(hex: 0x9FB2C5))
        self.notebookCoverFillTop = notebookCoverFillTop ?? (isDark ? AexusRGBA(hex: 0x2E445E) : AexusRGBA(hex: 0xA6D2F3))
        self.notebookCoverFillBottom = notebookCoverFillBottom ?? (isDark ? AexusRGBA(hex: 0x25374D) : AexusRGBA(hex: 0xC3E1F8))
        self.libraryFolderBack = libraryFolderBack ?? (isDark ? AexusRGBA(hex: 0x3A4E66) : AexusRGBA(hex: 0x8FAAC4))
        self.libraryFolderFrontTop = libraryFolderFrontTop ?? (isDark ? AexusRGBA(hex: 0x48607C) : AexusRGBA(hex: 0xA6BDD4))
        self.libraryFolderFrontBottom = libraryFolderFrontBottom ?? (isDark ? AexusRGBA(hex: 0x3D526B) : AexusRGBA(hex: 0xC4D7E6))
        self.libraryFolderTopLip = libraryFolderTopLip ?? AexusRGBA(hex: 0xFFFFFF, alpha: isDark ? 0.25 : 0.42)
        self.virtualCoverSpine = virtualCoverSpine ?? (isDark ? AexusRGBA(hex: 0x3E4956) : AexusRGBA(hex: 0xC6D6E2))
        self.virtualCoverFillTop = virtualCoverFillTop ?? (isDark ? AexusRGBA(hex: 0x313A45) : AexusRGBA(hex: 0xCFDCE5))
        self.virtualCoverFillBottom = virtualCoverFillBottom ?? (isDark ? AexusRGBA(hex: 0x29313B) : AexusRGBA(hex: 0xDCE5EC))
        self.virtualCoverBand = virtualCoverBand ?? (isDark ? AexusRGBA(hex: 0x429CF0) : AexusRGBA(hex: 0x4EB7F4))
        self.notebookSpiralRing = notebookSpiralRing ?? (isDark ? AexusRGBA(hex: 0x949CA8) : AexusRGBA(hex: 0xB8BDC7))
        self.libraryFolderMidPaper = libraryFolderMidPaper ?? (isDark ? AexusRGBA(hex: 0x7E8C9B) : AexusRGBA(hex: 0xE1E8ED))
        self.selectionCheckBlue = selectionCheckBlue ?? accent
        self.libraryShelfBackground = libraryShelfBackground ?? windowBackground
    }

    /// Semantic popover surface token (aliases cardElevatedBackground for uniform 5-theme popover chrome).
    public var popoverBackground: AexusRGBA { cardElevatedBackground }

    // MARK: - V7 Exact Spec Semantic Aliases (5-Theme Single Source of Truth)
    public var windowBg: AexusRGBA { windowBackground }
    public var canvasBg: AexusRGBA { windowBackground }
    public var sidebarBg: AexusRGBA { sidebarBackground }
    public var toolbarBg: AexusRGBA { toolbarBackground }
    public var surfaceElevated: AexusRGBA { cardElevatedBackground }
    public var bookPageBg: AexusRGBA { AexusTokens.readerPaperBackground(for: preset) }
    public var hairlineDivider: AexusRGBA { divider }
    public var accentTint: AexusRGBA { accent }
    public var sidebarActivePill: AexusRGBA { sidebarSelectionPill }

    /// Restrained editorial linen/paper StudySet hardcover palettes across light and dark polarities (zero gaudy poster blocks).
    public func studySetCoverPalette(index: Int) -> (
        spine: AexusRGBA,
        topFill: AexusRGBA,
        bottomFill: AexusRGBA,
        plateBorder: AexusRGBA
    ) {
        let slot = ((index % 5) + 5) % 5
        if isDark {
            switch slot {
            case 0: // Mist Slate Linen
                return (AexusRGBA(hex: 0x353A46), AexusRGBA(hex: 0x2B2F38), AexusRGBA(hex: 0x24272F), AexusRGBA(hex: 0x454C5C, alpha: 0.55))
            case 1: // Warm Stone Linen
                return (AexusRGBA(hex: 0x423B35), AexusRGBA(hex: 0x332E2A), AexusRGBA(hex: 0x2A2623), AexusRGBA(hex: 0x544B44, alpha: 0.55))
            case 2: // Sage Charcoal Linen
                return (AexusRGBA(hex: 0x323E38), AexusRGBA(hex: 0x27312C), AexusRGBA(hex: 0x212925), AexusRGBA(hex: 0x42524A, alpha: 0.55))
            case 3: // Dusk Indigo Linen
                return (AexusRGBA(hex: 0x393848), AexusRGBA(hex: 0x2D2C3A), AexusRGBA(hex: 0x252430), AexusRGBA(hex: 0x4B4A60, alpha: 0.55))
            default: // Graphite Linen
                return (AexusRGBA(hex: 0x3A3D42), AexusRGBA(hex: 0x2E3035), AexusRGBA(hex: 0x26282C), AexusRGBA(hex: 0x4C5057, alpha: 0.55))
            }
        } else {
            switch slot {
            case 0: // Cool Linen Paper
                return (AexusRGBA(hex: 0xCFD7E3), AexusRGBA(hex: 0xFAFBFD), AexusRGBA(hex: 0xEFF2F7), AexusRGBA(hex: 0xC6CFDC, alpha: 0.65))
            case 1: // Warm Ivory Linen
                return (AexusRGBA(hex: 0xD8CFC2), AexusRGBA(hex: 0xFCFBF8), AexusRGBA(hex: 0xF3EFE8), AexusRGBA(hex: 0xCFC5B7, alpha: 0.65))
            case 2: // Mist Sage Linen
                return (AexusRGBA(hex: 0xC9D8CE), AexusRGBA(hex: 0xF8FBF9), AexusRGBA(hex: 0xEDF4EF), AexusRGBA(hex: 0xBFCFC4, alpha: 0.65))
            case 3: // Pale Periwinkle Linen
                return (AexusRGBA(hex: 0xD1D2E4), AexusRGBA(hex: 0xFAFAFD), AexusRGBA(hex: 0xEFEFF7), AexusRGBA(hex: 0xC5C6DA, alpha: 0.65))
            default: // Soft Dove Linen
                return (AexusRGBA(hex: 0xD3D6DC), AexusRGBA(hex: 0xFBFBFD), AexusRGBA(hex: 0xF1F2F5), AexusRGBA(hex: 0xC8CCD4, alpha: 0.65))
            }
        }
    }
}

public enum AexusTokens {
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
    public static let readerMarginPreFilterDivider: AexusRGBA = AexusRGBA(r: 0.78, g: 0.77, b: 0.74, a: 0.65)
    public static let readerMarginPreFilterFill: AexusRGBA = AexusRGBA(r: 0.96, g: 0.96, b: 0.95, a: 0.35)
    // Native controls and primary tools share a 32pt row, centered at 16pt.
    public static let topToolbarHeight: CGFloat = 32
    // Both panes share one subbar height so their document/canvas origins stay aligned.
    public static let docTabBarHeight: CGFloat = 34
    public static let mindMapSubToolbarHeight: CGFloat = docTabBarHeight
    /// Shared bottom rail height across TOC drawer footer and mind map sheet bar.
    public static let readerBottomRailHeight: CGFloat = 34
    /// Bottom clearance reserved for floating overlays above the transparent floating progress rail.
    public static let readerFloatingProgressClearance: CGFloat = 54
    /// High-legibility matte pill fill for the centered floating page badge above the progress rail.
    /// Tuned so dense body text underneath never bleeds through the white digits across all 5 themes.
    public static func readerFloatingRailBadgeFill(isDark: Bool, isHovered: Bool) -> AexusRGBA {
        if isDark {
            return AexusRGBA(hex: isHovered ? 0x54575F : 0x3D3F46, alpha: isHovered ? 0.98 : 0.95)
        }
        return AexusRGBA(hex: isHovered ? 0x5F636B : 0x6E727A, alpha: isHovered ? 0.98 : 0.95)
    }
    /// Crisp 0.5pt hairline border for the floating page badge pill.
    public static func readerFloatingRailBadgeBorder(isDark: Bool) -> AexusRGBA {
        isDark
            ? AexusRGBA(hex: 0xFFFFFF, alpha: 0.16)
            : AexusRGBA(hex: 0x000000, alpha: 0.12)
    }
    /// Circular fill for the far-left / far-right view-history buttons on the floating progress rail.
    public static func readerFloatingRailCircleFill(isDark: Bool, isEnabled: Bool, isHovered: Bool) -> AexusRGBA {
        if isEnabled {
            if isDark {
                return AexusRGBA(hex: isHovered ? 0x6C6F78 : 0x565961, alpha: 0.92)
            }
            return AexusRGBA(hex: isHovered ? 0x5A5F68 : 0x737882, alpha: 0.88)
        }
        return isDark
            ? AexusRGBA(hex: 0x3A3C42, alpha: 0.62)
            : AexusRGBA(hex: 0xC6C8CD, alpha: 0.68)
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
    public static let onAccentForeground: AexusRGBA = AexusRGBA(hex: 0xFFFFFF)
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
        /// Standard card & active input border (`1.0pt`)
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
        public static let none: AexusShadowSpec = .none

        public static func subtleControl(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.22 : 0.045),
                radius: 1.5,
                x: 0,
                y: 0.75
            )
        }

        public static func card(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.26 : 0.05),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func cover(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.18 : 0.06),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func floatingHUD(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.44 : 0.16),
                radius: 10.0,
                x: 0,
                y: 3.5
            )
        }

        /// Subtle elevation shadow separating the floating page badge pill from underlying dense paper text.
        public static func readerFloatingRailBadge(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.34 : 0.14),
                radius: 3.0,
                x: 0,
                y: 1.0
            )
        }

        public static func popover(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.48 : 0.16),
                radius: 16.0,
                x: 0,
                y: 6.0
            )
        }

        /// Subtle physical sheet elevation for PDF, EPUB, and Markdown pages over the reader backdrop.
        public static func readerPaper(isDark: Bool) -> AexusShadowSpec {
            AexusShadowSpec(
                color: AexusRGBA(hex: 0x000000, alpha: isDark ? 0.42 : 0.11),
                radius: isDark ? 12.0 : 8.0,
                x: 0,
                y: isDark ? 3.0 : 2.0
            )
        }

        /// Canonical dimmed backdrop scrim behind centered modal sheets and dialogs.
        public static func modalScrim(isDark: Bool) -> AexusRGBA {
            AexusRGBA(hex: 0x000000, alpha: isDark ? 0.48 : 0.24)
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

    // MARK: - Typography Scale (Tabular Numerals & Aexus Reader Optical Hierarchy)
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
        public static let deleteTint = AexusRGBA(hex: 0xFF6B6B)
        public static let linkTint = AexusRGBA(hex: 0x6EB5FF)
    }

    // MARK: - Review Stage and Rating Semantics
    // V9 frozen review targets, calibrated for readability across all 5 themes.
    // The review stage keeps its charcoal surround across themes; card paper stays themed.
    public enum Review {
        public static let stageBackground = AexusRGBA(hex: 0x3E3E3E)
        public static let toolbarBackground = AexusRGBA(hex: 0x4C4C4C)
        public static let stageForeground = AexusRGBA(hex: 0xFFFFFF)
        // FSRS rating semantic colors: 重来=red, 困难=orange/amber, 良好=green, 简单=blue
        public static let again = AexusRGBA(hex: 0xE54D4D)
        public static let hard = AexusRGBA(hex: 0xF0922B)
        public static let good = AexusRGBA(hex: 0x3BB273)
        public static let easy = AexusRGBA(hex: 0x3B82F6)
        public static let ratingForeground = AexusRGBA(hex: 0xFFFFFF)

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
    // Five reading theme surfaces calibrated for high legibility across light and dark modes.
    public static func readerPaperBackground(for preset: ThemePreset) -> AexusRGBA {
        switch preset {
        case .lightWhite:    return AexusRGBA(hex: 0xFFFFFF)
        // Elevated dark charcoal paper (prevents #000000 halation & black-hole cutout on dark backdrop).
        case .darkBlack:     return AexusRGBA(hex: 0x222224)
        case .softGray:      return AexusRGBA(hex: 0x4C4B4E)
        case .warmParchment: return AexusRGBA(hex: 0xF8F2E2)
        // Calm bright sage paper clearly separated from recessed sage chrome and backdrop.
        case .eyeCareGreen:  return AexusRGBA(hex: 0xF1FBE2)
        }
    }

    public static func readerPaperInk(for preset: ThemePreset) -> AexusRGBA {
        switch preset {
        case .lightWhite:    return AexusRGBA(hex: 0x1C1D20)
        case .darkBlack:     return AexusRGBA(hex: 0xDCDCE0)
        case .softGray:      return AexusRGBA(hex: 0xDFDFE2)
        // In light themes, dark glyph cores remain dark.
        // Tint the paper rather than lifting the document's black endpoint into brown or green.
        case .warmParchment: return AexusRGBA(hex: 0x000000)
        case .eyeCareGreen:  return AexusRGBA(hex: 0x000000)
        }
    }

    /// Selection ring calibrated for crisp selection visibility across all themes.
    public static let swatchSelectionRing = AexusRGBA(hex: 0xFF80FF)

    /// Aexus Reader 6 quick swatches (`0` Light Yellow, `1` Light Green, `2` Light Blue, `3` Light Pink, `15` Light Purple, `8` Amber Orange)
    public static let quickExcerptSwatchIndices: [Int] = [0, 1, 2, 3, 15, 8]

    // MARK: - 16-Color Indexed Highlight Palette
    // Existing excerpt color indices are retained; V9 changes chrome and paper, not stored highlight semantics.
    public static let highlightPalette: [AexusHighlightSwatch] = [
        // 0 (`0`): Light Yellow (#FFFFAA — Yellow 1)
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
        // 1 (`1`): Light Green (#BEFFBE — Mint Green 2)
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
        // 2 (`2`): Light Blue (#ADD2FF — Sky Blue 3)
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
        // 3 (`3`): Light Pink (#FFAABE — Sakura Pink 4)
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
        // 4 (`4`): Bright Yellow (#FFFF00 — Gold Yellow 5)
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
        // 5 (`5`): Bright Green (#00FF00 — Sprout Green 6)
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
        // 6 (`6`): Bright Cyan (#00BEFF — Cyan 7)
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
        // 7 (`7`): Coral Red (#FF0000 — Red 8)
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
        // 8 (`8`): Amber Orange (#FF8000 — Orange 9)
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
        // 9 (`9`): Pine Emerald (#008040 — Forest Green 10)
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
        // 10 (`a`): Royal Cobalt (#003EB3 — Indigo Blue 11)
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
        // 11 (`b`): Crimson Wine (#CF1B11 — Crimson 12)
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
        // 12 (`c`): Pure Ivory White (#FFFFFF — White 13)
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
        // 13 (`d`): Mist Silver (#DADADA — Gray 14)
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
        // 14 (`e`): Slate Gray (#B4B4B4 — Slate 15)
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
        // 15 (`f`): Lilac Purple (#C39DE0 — Aexus Reader Lilac Purple 16)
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

    public static func swatch(_ index: Int) -> AexusHighlightSwatch {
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
    ) -> AexusRGBA {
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
            return AexusRGBA(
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
    public static func themePickerSwatch(for preset: ThemePreset) -> (fill: AexusRGBA, border: AexusRGBA) {
        switch preset {
        case .lightWhite:
            return (AexusRGBA(hex: 0xFFFFFF), AexusRGBA(hex: 0xC8CDD6))
        case .warmParchment:
            return (AexusRGBA(hex: 0xF5EBD6), AexusRGBA(hex: 0xCBBCA0))
        case .softGray:
            return (AexusRGBA(hex: 0xD3D7DC), AexusRGBA(hex: 0xA2A8B2))
        case .darkBlack:
            return (AexusRGBA(hex: 0x222428), AexusRGBA(hex: 0x4E535E))
        case .eyeCareGreen:
            return (AexusRGBA(hex: 0xCFE3C4), AexusRGBA(hex: 0x99B58C))
        }
    }

    // MARK: - V9 Theme Palettes (Frozen Targets + Documented Web / Asset Evidence)
    // Paper colors above are measured; panel shades are semantic adaptations of those families.
    // Light shelf/sidebar/selection/accent follow the Manager's frozen macOS reference targets.
    // Neutral chrome palette: secondaryText #606367, mutedText #747378, settings #F1F2F4 / #E0E0E0.

    /// 1. 白色 — frozen macOS shelf #F2F2F2, white sidebar, blue #458FF4 selection.
    private static let lightWhitePalette = AexusThemePalette(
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
    private static let darkBlackPalette = AexusThemePalette(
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
    private static let softGrayPalette = AexusThemePalette(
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
        // Readability adaptation: 7.09:1 contrast on the #555457 card surface.
        primaryText: .init(hex: 0xF8F8FA),
        // Small metadata also appears on the lighter elevated popover surface.
        secondaryText: .init(hex: 0xD0CFD3),
        mutedText: .init(hex: 0xAAA9AD),
        divider: .init(hex: 0x666569),
        // High-contrast soft-gray active blue so selected TOC/filter/page-jump labels stay crisp on #555457/#4C4B4E.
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
    private static let warmParchmentPalette = AexusThemePalette(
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
    private static let eyeCareGreenPalette = AexusThemePalette(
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
        public static let closeFill = AexusRGBA(hex: 0xFF5F57)
        public static let closeStroke = AexusRGBA(hex: 0xE0443E)
        public static let minimizeFill = AexusRGBA(hex: 0xFEBC2E)
        public static let minimizeStroke = AexusRGBA(hex: 0xDEA123)
        public static let zoomFill = AexusRGBA(hex: 0x28C840)
        public static let zoomStroke = AexusRGBA(hex: 0x1AAB29)
    }

    @inline(__always)
    public static func palette(for preset: ThemePreset) -> AexusThemePalette {
        switch preset {
        case .lightWhite: return lightWhitePalette
        case .darkBlack: return darkBlackPalette
        case .softGray: return softGrayPalette
        case .warmParchment: return warmParchmentPalette
        case .eyeCareGreen: return eyeCareGreenPalette
        }
    }

    // MARK: - Aexus Reader Shortcut Reference Table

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
        .init(category: "学习集工作区", keys: "⇧⌘T", action: "循环切换 5 套护眼主题（白色/暗黑/灰色/棕褐色/绿色）"),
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
