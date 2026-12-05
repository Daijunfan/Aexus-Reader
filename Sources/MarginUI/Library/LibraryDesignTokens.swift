import SwiftUI
import MarginCore

// MARK: - Library Design Tokens (Single Source of Truth backed by MarginTokens)

enum LibraryCardTokens {
    // Shared card & cover radii (exact MN4 Mac book-card geometry)
    static let cardCornerRadius: CGFloat = 2.0
    static let coverCornerRadius: CGFloat = 1.0
    static let microChipCornerRadius: CGFloat = MarginTokens.Radius.micro
    static let folderWellCornerRadius: CGFloat = MarginTokens.Radius.control

    // Document & Folder card unified MN4 shelf dimensions (160 × 200pt)
    static let shelfCardHeight: CGFloat = 200
    static let studySetCardHeight: CGFloat = 176
    static let documentCoverStageHeight: CGFloat = 140
    static let documentCoverWidth: CGFloat = 92
    static let documentCoverHeight: CGFloat = 120
    static let documentCoverTopPadding: CGFloat = 10
    static let folderIconWidth: CGFloat = 80
    static let folderIconHeight: CGFloat = 74
    static let cardTitleHeight: CGFloat = 38
    static let studySetTitleHeight: CGFloat = 42
    static let cardFooterHeight: CGFloat = 22
    static let cardInnerHorizontalPadding: CGFloat = 9

    // Study-set cover stage (exact MN4 112pt mosaic contact preview)
    static let studySetStageHeight: CGFloat = 112

    // Review deck card dimensions (exact MN4 190pt column width, 108pt 3-card stack)
    static let reviewDeckCardWidth: CGFloat = 190
    static let reviewDeckCoverHeight: CGFloat = 108
    static let reviewDeckTitleHeight: CGFloat = 40
    static let reviewDeckFooterHeight: CGFloat = 22
}

// MARK: - Library Chrome Tokens (Exact MN4 Mac Toolbar & Sidebar Proportions)

enum LibraryChromeTokens {
    // Action bar (exact MN4 50pt quiet row)
    static let actionBarHeight: CGFloat = 50
    static let controlHeight: CGFloat = 30
    static let clusterSpacing: CGFloat = 12
    static let primaryButtonMinWidth: CGFloat = 74
    static let primaryButtonMinHeight: CGFloat = 34
    static let primaryButtonHorizontalPadding: CGFloat = 8
    static let toolbarDividerHeight: CGFloat = 14

    // Exact MarginNote 4 Mac sidebar scale
    static let sidebarWidth: CGFloat = 280
    static let sidebarSectionHeaderFontSize: CGFloat = 15.0
    static let sidebarSectionHeaderHeight: CGFloat = 30
    static let sidebarSectionLeadingPadding: CGFloat = 22
    static let sidebarSectionTopGap: CGFloat = 24
    static let sidebarSectionBottomGap: CGFloat = 0
    static let sidebarPrimaryRowHeight: CGFloat = 40
    static let sidebarRowHeight: CGFloat = 40
    static let sidebarTagRowHeight: CGFloat = 32
    static let sidebarRowSpacing: CGFloat = 0
    static let sidebarRowFontSize: CGFloat = 15.0
    static let sidebarSubRowFontSize: CGFloat = 14.0
    static let sidebarIconSize: CGFloat = 16.5
    static let sidebarCompactIconSize: CGFloat = 15.0
    static let sidebarIconSlotSize: CGFloat = 18
    static let sidebarPillOuterInset: CGFloat = 0
    static let sidebarPillInnerPadding: CGFloat = 20
    static let sidebarNestedBaseIndent: CGFloat = 32
    static let sidebarNestedStepIndent: CGFloat = 14
    static let sidebarRowCornerRadius: CGFloat = 0
}

// MARK: - Apple Books-Grade Typographic Cover Tokens (L3)

enum LibraryTypographicCoverTokens {
    struct BookClothPalette: Sendable {
        let topFill: MarginRGBA
        let bottomFill: MarginRGBA
        let spineFill: MarginRGBA
        let spineGroove: MarginRGBA
        let spineHighlight: MarginRGBA
        let eyebrowInk: MarginRGBA
        let titleInk: MarginRGBA
        let subtitleInk: MarginRGBA
        let ruleInk: MarginRGBA
    }

    static let baseWidth: CGFloat = 132
    static let baseHeight: CGFloat = 180
    static let spineWidth: CGFloat = 10.5
    static let spineGrooveWidth: CGFloat = 1.0
    static let spineHighlightWidth: CGFloat = 0.75
    static let faceLeadingInset: CGFloat = 19.0
    static let faceTrailingInset: CGFloat = 11.0
    static let eyebrowFontSize: CGFloat = 7.0
    static let titleFontSize: CGFloat = 12.5
    static let subtitleFontSize: CGFloat = 8.0
    static let decorativeRuleWidth: CGFloat = 26.0
    static let decorativeRuleHeight: CGFloat = 1.0

    private static let lightPalettes: [BookClothPalette] = [
        // 0. Slate Navy
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x3A4E68),
            bottomFill: MarginRGBA(hex: 0x2B3B50),
            spineFill: MarginRGBA(hex: 0x243245),
            spineGroove: MarginRGBA(hex: 0x16202E, alpha: 0.55),
            spineHighlight: MarginRGBA(hex: 0xFFFFFF, alpha: 0.20),
            eyebrowInk: MarginRGBA(hex: 0xB8CBE0, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xF7F9FC),
            subtitleInk: MarginRGBA(hex: 0xC6D5E6, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0x9FB7D0, alpha: 0.50)
        ),
        // 1. Warm Terracotta
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x9B5A47),
            bottomFill: MarginRGBA(hex: 0x7E4535),
            spineFill: MarginRGBA(hex: 0x6D3A2C),
            spineGroove: MarginRGBA(hex: 0x4A241A, alpha: 0.55),
            spineHighlight: MarginRGBA(hex: 0xFFF2EB, alpha: 0.22),
            eyebrowInk: MarginRGBA(hex: 0xF0D2C6, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xFDF8F5),
            subtitleInk: MarginRGBA(hex: 0xECD1C6, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0xE2B9A8, alpha: 0.50)
        ),
        // 2. Sage Forest
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x476857),
            bottomFill: MarginRGBA(hex: 0x365244),
            spineFill: MarginRGBA(hex: 0x2D4539),
            spineGroove: MarginRGBA(hex: 0x1B2B23, alpha: 0.55),
            spineHighlight: MarginRGBA(hex: 0xF0FAF4, alpha: 0.20),
            eyebrowInk: MarginRGBA(hex: 0xC4DCD0, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xF6FBF8),
            subtitleInk: MarginRGBA(hex: 0xC8DED2, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0xA4C4B4, alpha: 0.50)
        ),
        // 3. Dusty Plum
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x634E6B),
            bottomFill: MarginRGBA(hex: 0x4E3C56),
            spineFill: MarginRGBA(hex: 0x423249),
            spineGroove: MarginRGBA(hex: 0x2B1F30, alpha: 0.55),
            spineHighlight: MarginRGBA(hex: 0xFAF2FC, alpha: 0.20),
            eyebrowInk: MarginRGBA(hex: 0xD9CBE0, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xFBF8FC),
            subtitleInk: MarginRGBA(hex: 0xD7C7DE, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0xBFA8C9, alpha: 0.50)
        ),
        // 4. Ochre Sand (warm ivory paper jacket with dark espresso ink)
        BookClothPalette(
            topFill: MarginRGBA(hex: 0xE7DEC8),
            bottomFill: MarginRGBA(hex: 0xD8CCB2),
            spineFill: MarginRGBA(hex: 0xCBBDA0),
            spineGroove: MarginRGBA(hex: 0x8F8063, alpha: 0.42),
            spineHighlight: MarginRGBA(hex: 0xFFFDF8, alpha: 0.48),
            eyebrowInk: MarginRGBA(hex: 0x7A684C),
            titleInk: MarginRGBA(hex: 0x2E261B),
            subtitleInk: MarginRGBA(hex: 0x6B5B43),
            ruleInk: MarginRGBA(hex: 0x9E8B6C, alpha: 0.55)
        ),
        // 5. Charcoal Ink
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x434852),
            bottomFill: MarginRGBA(hex: 0x333740),
            spineFill: MarginRGBA(hex: 0x2A2D35),
            spineGroove: MarginRGBA(hex: 0x181A1F, alpha: 0.58),
            spineHighlight: MarginRGBA(hex: 0xFFFFFF, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xC2C8D4, alpha: 0.85),
            titleInk: MarginRGBA(hex: 0xF5F6F8),
            subtitleInk: MarginRGBA(hex: 0xC5CBD6, alpha: 0.82),
            ruleInk: MarginRGBA(hex: 0x9DA5B4, alpha: 0.48)
        )
    ]

    private static let darkPalettes: [BookClothPalette] = [
        // 0. Slate Navy (slightly lifted for crisp dark-mode separation)
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x364A63),
            bottomFill: MarginRGBA(hex: 0x263548),
            spineFill: MarginRGBA(hex: 0x1F2C3D),
            spineGroove: MarginRGBA(hex: 0x101722, alpha: 0.65),
            spineHighlight: MarginRGBA(hex: 0xFFFFFF, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xB4CAE0, alpha: 0.90),
            titleInk: MarginRGBA(hex: 0xF5F8FC),
            subtitleInk: MarginRGBA(hex: 0xC1D1E3, alpha: 0.86),
            ruleInk: MarginRGBA(hex: 0x9AB4CE, alpha: 0.48)
        ),
        // 1. Warm Terracotta
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x8C503F),
            bottomFill: MarginRGBA(hex: 0x6E3C2F),
            spineFill: MarginRGBA(hex: 0x5E3125),
            spineGroove: MarginRGBA(hex: 0x381B13, alpha: 0.65),
            spineHighlight: MarginRGBA(hex: 0xFFF2EB, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xECCBC0, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xFCF7F4),
            subtitleInk: MarginRGBA(hex: 0xE6C6BA, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0xDBAFA0, alpha: 0.48)
        ),
        // 2. Sage Forest
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x3F5E4E),
            bottomFill: MarginRGBA(hex: 0x2E473A),
            spineFill: MarginRGBA(hex: 0x253B30),
            spineGroove: MarginRGBA(hex: 0x14221B, alpha: 0.65),
            spineHighlight: MarginRGBA(hex: 0xF0FAF4, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xBDD8CA, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xF4FAF7),
            subtitleInk: MarginRGBA(hex: 0xC1D9CC, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0x9BBDA9, alpha: 0.48)
        ),
        // 3. Dusty Plum
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x5B4763),
            bottomFill: MarginRGBA(hex: 0x45344C),
            spineFill: MarginRGBA(hex: 0x392A40),
            spineGroove: MarginRGBA(hex: 0x211726, alpha: 0.65),
            spineHighlight: MarginRGBA(hex: 0xFAF2FC, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xD5C5DC, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xFAF6FC),
            subtitleInk: MarginRGBA(hex: 0xD2C1DA, alpha: 0.85),
            ruleInk: MarginRGBA(hex: 0xB7A0C2, alpha: 0.48)
        ),
        // 4. Warm Sand Bronze
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x6E5D46),
            bottomFill: MarginRGBA(hex: 0x564835),
            spineFill: MarginRGBA(hex: 0x493D2C),
            spineGroove: MarginRGBA(hex: 0x2B2318, alpha: 0.65),
            spineHighlight: MarginRGBA(hex: 0xFFF8EB, alpha: 0.18),
            eyebrowInk: MarginRGBA(hex: 0xE3D4BC, alpha: 0.88),
            titleInk: MarginRGBA(hex: 0xFCF9F2),
            subtitleInk: MarginRGBA(hex: 0xDDD0B8, alpha: 0.84),
            ruleInk: MarginRGBA(hex: 0xC7B699, alpha: 0.48)
        ),
        // 5. Charcoal Ink
        BookClothPalette(
            topFill: MarginRGBA(hex: 0x3C414B),
            bottomFill: MarginRGBA(hex: 0x2C3038),
            spineFill: MarginRGBA(hex: 0x23262D),
            spineGroove: MarginRGBA(hex: 0x121418, alpha: 0.68),
            spineHighlight: MarginRGBA(hex: 0xFFFFFF, alpha: 0.16),
            eyebrowInk: MarginRGBA(hex: 0xBDC4D0, alpha: 0.86),
            titleInk: MarginRGBA(hex: 0xF3F5F8),
            subtitleInk: MarginRGBA(hex: 0xC0C6D2, alpha: 0.82),
            ruleInk: MarginRGBA(hex: 0x969EAD, alpha: 0.46)
        )
    ]

    static func palette(seedKey: String, isDark: Bool) -> BookClothPalette {
        let list = isDark ? darkPalettes : lightPalettes
        let index = MN4LibraryTheme.stableColorSeed(for: seedKey) % list.count
        return list[index]
    }

    static func eyebrowLabel(for format: DocumentFormat) -> String {
        switch format {
        case .epub: return "EPUB"
        case .markdown: return "MARKDOWN"
        case .pdf: return "PDF"
        case .image: return "IMAGE"
        case .media: return "MEDIA"
        }
    }
}
