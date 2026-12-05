import Foundation

public struct ThemePalette: Sendable, Equatable {
    public let id: String
    public let name: String
    public let canvas: String
    public let root: String
    public let rootText: String
    public let topicText: String
    public let branches: [String]
    public let rootShape: String
    public let mainShape: String
    public let subtopicShape: String
    public let defaultTapered: Bool
    public let defaultShadow: Bool
    public let boundaryColor: String
    public let relationshipColor: String
    public let summaryColor: String
    public let calloutFill: String
    public let calloutText: String
    public let isDark: Bool

    public init(
        id: String,
        name: String,
        canvas: String,
        root: String,
        rootText: String,
        topicText: String,
        branches: [String],
        rootShape: String = "rounded",
        mainShape: String = "rounded",
        subtopicShape: String = "rounded",
        defaultTapered: Bool = true,
        defaultShadow: Bool = false,
        boundaryColor: String = "#5B8DEF",
        relationshipColor: String = "#E64833",
        summaryColor: String = "#64748B",
        calloutFill: String = "#FFF8DC",
        calloutText: String = "#2B2D33",
        isDark: Bool = false
    ) {
        self.id = id
        self.name = name
        self.canvas = canvas
        self.root = root
        self.rootText = rootText
        self.topicText = topicText
        self.branches = branches
        self.rootShape = rootShape
        self.mainShape = mainShape
        self.subtopicShape = subtopicShape
        self.defaultTapered = defaultTapered
        self.defaultShadow = defaultShadow
        self.boundaryColor = boundaryColor
        self.relationshipColor = relationshipColor
        self.summaryColor = summaryColor
        self.calloutFill = calloutFill
        self.calloutText = calloutText
        self.isDark = isDark
    }

    /// Classic uses the filled rainbow main topics of the desktop starter map.
    public var usesSolidMainTopics: Bool { id == "classic" }

    /// Returns a cohesive dark-canvas variant for light themes in Dark Mode.
    /// Already-dark themes are returned unchanged.
    public func darkAdapted() -> ThemePalette {
        guard !isDark else { return self }
        let darkCanvas = "#1B1C20"
        let adaptedRoot = "#2D3648"
        let adaptedRootText = "#F8FAFC"
        let adaptedBranches = branches.map { Self.ensureDarkCanvasVisibility($0, fallback: "#8A95A8") }
        let adaptedBoundary = Self.ensureDarkCanvasVisibility(boundaryColor, fallback: "#6B9BFF")
        let adaptedRelationship = Self.ensureDarkCanvasVisibility(relationshipColor, fallback: "#F27461")
        let adaptedSummary = Self.ensureDarkCanvasVisibility(summaryColor, fallback: "#94A3B8")
        return ThemePalette(
            id: id,
            name: name,
            canvas: darkCanvas,
            root: adaptedRoot,
            rootText: adaptedRootText,
            topicText: "#ECEEF2",
            branches: adaptedBranches,
            rootShape: rootShape,
            mainShape: mainShape,
            subtopicShape: subtopicShape,
            defaultTapered: defaultTapered,
            defaultShadow: defaultShadow,
            boundaryColor: adaptedBoundary,
            relationshipColor: adaptedRelationship,
            summaryColor: adaptedSummary,
            calloutFill: "#2E3340",
            calloutText: "#F2F4F8",
            isDark: true
        )
    }

    /// Linearizes an sRGB channel (`0...1`) per WCAG 2.1.
    private static func srgbToLinear(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    /// WCAG 2.1 relative luminance for sRGB components in `0...1`.
    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        0.2126 * srgbToLinear(r) + 0.7152 * srgbToLinear(g) + 0.0722 * srgbToLinear(b)
    }

    /// WCAG 2.1 contrast ratio (`1.0...21.0`) between two hex colors.
    public static func contrastRatio(foregroundHex: String, backgroundHex: String) -> Double {
        guard let fg = parseHex(foregroundHex), let bg = parseHex(backgroundHex) else { return 1.0 }
        let l1 = relativeLuminance(r: fg.r, g: fg.g, b: fg.b)
        let l2 = relativeLuminance(r: bg.r, g: bg.g, b: bg.b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Returns high-contrast foreground text hex (`#17171B` or `#FFFFFF`, falling back to
    /// `#000000` only in the narrow mid-luminance band where `#17171B` dips below 4.5:1)
    /// guaranteeing WCAG 2.1 AA (`>= 4.5:1`) for any background hex.
    public static func contrastingTextHex(for backgroundHex: String) -> String {
        guard let rgb = parseHex(backgroundHex) else { return "#17171B" }
        let bgL = relativeLuminance(r: rgb.r, g: rgb.g, b: rgb.b)
        let darkL = relativeLuminance(r: 23.0 / 255.0, g: 23.0 / 255.0, b: 27.0 / 255.0)
        let darkContrast = (max(bgL, darkL) + 0.05) / (min(bgL, darkL) + 0.05)
        let whiteContrast = 1.05 / (bgL + 0.05)
        if max(darkContrast, whiteContrast) >= 4.5 {
            return darkContrast >= whiteContrast ? "#17171B" : "#FFFFFF"
        }
        let blackContrast = (bgL + 0.05) / 0.05
        return blackContrast >= whiteContrast ? "#000000" : "#FFFFFF"
    }

    private static func parseHex(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b)
    }

    private static func formatHex(r: Double, g: Double, b: Double) -> String {
        let ri = max(0, min(255, Int((r * 255.0).rounded())))
        let gi = max(0, min(255, Int((g * 255.0).rounded())))
        let bi = max(0, min(255, Int((b * 255.0).rounded())))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    /// Lifts very dark colors so strokes and fills stay legible on #1B1C20.
    private static func ensureDarkCanvasVisibility(_ hex: String, fallback: String) -> String {
        guard let rgb = parseHex(hex) else { return fallback }
        let luminance = 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b
        guard luminance < 0.34 else { return hex }
        let lift = min(0.55, 0.38 - luminance + 0.18)
        return formatHex(
            r: rgb.r + (1.0 - rgb.r) * lift,
            g: rgb.g + (1.0 - rgb.g) * lift,
            b: rgb.b + (1.0 - rgb.b) * lift
        )
    }

    public static let all: [ThemePalette] = [
        .init(
            id: "aurora", name: "Aurora", canvas: "#F8F9FC", root: "#25334D", rootText: "#FFFFFF", topicText: "#25334D",
            branches: ["#F18A82", "#F2BA66", "#78BDA2", "#6FADE0", "#A596DF", "#DA91BC"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#6FADE0", relationshipColor: "#E06D68", summaryColor: "#7C8AA5",
            calloutFill: "#FFF6E5", calloutText: "#25334D", isDark: false
        ),
        .init(
            id: "classic", name: "Classic", canvas: "#FFFFFF", root: "#05052E", rootText: "#FFFFFF", topicText: "#17171B",
            branches: ["#FF453A", "#FFA344", "#F5D51B", "#00BF88", "#468BFA", "#9870DB"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#468BFA", relationshipColor: "#FF453A", summaryColor: "#6B7280",
            calloutFill: "#FFF8DC", calloutText: "#17171B", isDark: false
        ),
        .init(
            id: "midnight", name: "Midnight", canvas: "#191D27", root: "#5269C7", rootText: "#FFFFFF", topicText: "#E8ECF6",
            branches: ["#7D9DF6", "#64C5B3", "#E2AB76", "#BD98E9", "#EE94AD", "#A0BACD"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#7D9DF6", relationshipColor: "#EE94AD", summaryColor: "#9AA7C0",
            calloutFill: "#2A3142", calloutText: "#E8ECF6", isDark: true
        ),
        .init(
            id: "paper", name: "Paper", canvas: "#FAF8F1", root: "#55463A", rootText: "#FFFFFF", topicText: "#413A32",
            branches: ["#C78160", "#B29A55", "#7B9872", "#6E9CA7", "#A18DAD", "#B78D90"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: false, defaultShadow: false,
            boundaryColor: "#8C7B6B", relationshipColor: "#C78160", summaryColor: "#7D7063",
            calloutFill: "#F2EBDC", calloutText: "#413A32", isDark: false
        ),
        .init(
            id: "ocean", name: "Ocean", canvas: "#F2F8FD", root: "#214A76", rootText: "#FFFFFF", topicText: "#163B5C",
            branches: ["#397AC4", "#2195AA", "#48A597", "#788FD6", "#527DB4", "#86ADC8"],
            rootShape: "pill", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#397AC4", relationshipColor: "#2195AA", summaryColor: "#527DB4",
            calloutFill: "#E5F2FC", calloutText: "#163B5C", isDark: false
        ),
        .init(
            id: "forest", name: "Forest", canvas: "#F5F8F2", root: "#2D5B42", rootText: "#FFFFFF", topicText: "#2B4935",
            branches: ["#5D906B", "#87A966", "#B0A35D", "#549B95", "#78946A", "#A78869"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: false,
            boundaryColor: "#5D906B", relationshipColor: "#A78869", summaryColor: "#6C826E",
            calloutFill: "#EAF2E4", calloutText: "#2B4935", isDark: false
        ),
        .init(
            id: "lavender", name: "Lavender", canvas: "#FAF7FF", root: "#6354A6", rootText: "#FFFFFF", topicText: "#433666",
            branches: ["#8B75CC", "#B47FBD", "#D68DA5", "#7C99CE", "#76B1AA", "#C09B75"],
            rootShape: "pill", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#8B75CC", relationshipColor: "#D68DA5", summaryColor: "#7F73A6",
            calloutFill: "#F2ECFC", calloutText: "#433666", isDark: false
        ),
        .init(
            id: "monochrome", name: "Monochrome", canvas: "#FFFFFF", root: "#252525", rootText: "#FFFFFF", topicText: "#303030",
            branches: ["#555555", "#777777", "#999999", "#444444", "#666666", "#888888"],
            rootShape: "rect", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: false, defaultShadow: false,
            boundaryColor: "#666666", relationshipColor: "#333333", summaryColor: "#555555",
            calloutFill: "#F2F3F5", calloutText: "#252525", isDark: false
        ),
        .init(
            id: "sunset", name: "Sunset", canvas: "#FFF8F4", root: "#9E463F", rootText: "#FFFFFF", topicText: "#613A39",
            branches: ["#D66C63", "#E29A57", "#CB7C94", "#A382C1", "#CA936B", "#80A9A2"],
            rootShape: "pill", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#D66C63", relationshipColor: "#E29A57", summaryColor: "#A66A67",
            calloutFill: "#FFF0E6", calloutText: "#613A39", isDark: false
        ),
        .init(
            id: "morandi", name: "Morandi", canvas: "#F5F2ED", root: "#7B8584", rootText: "#FFFFFF", topicText: "#4B5354",
            branches: ["#B9A4A1", "#C6B699", "#A0B0A2", "#99A9B9", "#B3A4B9", "#D0ADA0"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: false, defaultShadow: false,
            boundaryColor: "#99A9B9", relationshipColor: "#B9A4A1", summaryColor: "#858F8E",
            calloutFill: "#ECE8E1", calloutText: "#4B5354", isDark: false
        ),
        .init(
            id: "academic", name: "Academic", canvas: "#F5F7FA", root: "#243C73", rootText: "#FFFFFF", topicText: "#263C63",
            branches: ["#3A67A6", "#5D8DCD", "#8AA9C6", "#5975AD", "#7D90B0", "#527E94"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: false, defaultShadow: false,
            boundaryColor: "#3A67A6", relationshipColor: "#243C73", summaryColor: "#5975AD",
            calloutFill: "#E9EFF8", calloutText: "#263C63", isDark: false
        ),
        .init(
            id: "candy", name: "Candy", canvas: "#FFFAFD", root: "#BD5D93", rootText: "#FFFFFF", topicText: "#674368",
            branches: ["#F3A3BF", "#F7C77A", "#90D5BE", "#9BC8F2", "#C6B2F5", "#F0B1A8"],
            rootShape: "pill", mainShape: "pill", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#BD5D93", relationshipColor: "#F3A3BF", summaryColor: "#A67EA6",
            calloutFill: "#FFF0F6", calloutText: "#674368", isDark: false
        ),
        .init(
            id: "snowbrush", name: "Snowbrush", canvas: "#FFFFFF", root: "#383D47", rootText: "#FFFFFF", topicText: "#293341",
            branches: ["#E95F59", "#F2AC4C", "#69B785", "#55A3DD", "#9F83D8", "#E488AE"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#55A3DD", relationshipColor: "#E95F59", summaryColor: "#7B8494",
            calloutFill: "#FFF8E1", calloutText: "#293341", isDark: false
        ),
        .init(
            id: "neon", name: "Night Neon", canvas: "#141823", root: "#363D54", rootText: "#F6F8FF", topicText: "#E8EBFA",
            branches: ["#F87CB8", "#FFD46B", "#76E8B5", "#69C7F6", "#AD98FF", "#F9A78C"],
            rootShape: "pill", mainShape: "rounded", subtopicShape: "rounded",
            defaultTapered: true, defaultShadow: true,
            boundaryColor: "#69C7F6", relationshipColor: "#F87CB8", summaryColor: "#AD98FF",
            calloutFill: "#252B3D", calloutText: "#F6F8FF", isDark: true
        ),
        .init(
            id: "graphite", name: "Graphite", canvas: "#202327", root: "#D3D8DF", rootText: "#212327", topicText: "#F0F2F4",
            branches: ["#E5A16F", "#9BC6A8", "#80A9D5", "#B2A4D7", "#CF9BB4", "#D5C28A"],
            rootShape: "rounded", mainShape: "rounded", subtopicShape: "underline",
            defaultTapered: false, defaultShadow: false,
            boundaryColor: "#80A9D5", relationshipColor: "#E5A16F", summaryColor: "#A3ACB8",
            calloutFill: "#2D3138", calloutText: "#F0F2F4", isDark: true
        )
    ]

    /// Strict lookup for commands and editable inputs; unknown names remain invalid.
    public static func named(_ value: String) -> ThemePalette? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.first {
            $0.id.caseInsensitiveCompare(name) == .orderedSame ||
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    public static func lookup(_ value: String) -> ThemePalette {
        named(value) ?? all[0]
    }
}

public extension Sheet {
    /// Apply the shared palette while preserving intentional topic overrides.
    /// A custom canvas background is reset so the chosen palette is visible.
    mutating func applyTheme(_ palette: ThemePalette) {
        theme = palette.id
        options.background = nil
    }
}
