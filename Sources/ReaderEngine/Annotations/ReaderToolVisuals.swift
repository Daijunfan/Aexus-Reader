import SwiftUI
import AppKit
import MarginCore

public typealias MN4CursorShieldNSView = MarginCursorShieldNSView

public extension View {
    func mn4ReaderPointingHand(enabled: Bool = true) -> some View {
        mn4AppKitCursorShield(.pointingHand, enabled: enabled, priority: 20)
    }

    func mn4ReaderArrowCursor(enabled: Bool = true) -> some View {
        mn4AppKitCursorShield(.arrow, enabled: enabled, priority: 10)
    }
}

/// Custom widths can fall inside two preset tolerance ranges. All pen-box
/// presentations use one stable winner, while distant custom widths stay unmarked.
enum ReaderStrokeWidthSelection {
    static func selectedIndex(width: Double, presetWidths: [Double], tolerance: Double) -> Int? {
        guard width.isFinite, tolerance.isFinite, tolerance > 0 else { return nil }
        var selected: Int?
        var nearestDistance = tolerance
        for (index, preset) in presetWidths.enumerated() where preset.isFinite {
            let distance = abs(width - preset)
            if distance < nearestDistance {
                nearestDistance = distance
                selected = index
            }
        }
        return selected
    }
}

/// Clamp a freely dragged pen box by its complete measured bounds, not its center.
enum ReaderPenBoxPlacement {
    static func clampedOffset(
        _ offset: CGSize,
        anchor: CGPoint,
        toolbarSize: CGSize,
        containerSize: CGSize,
        inset: CGFloat
    ) -> CGSize {
        func clampCenter(_ center: CGFloat, content: CGFloat, available: CGFloat) -> CGFloat {
            let length = max(0, available)
            let contentLength = max(0, content)
            guard contentLength < length else { return length * 0.5 }
            let margin = min(max(0, inset), (length - contentLength) * 0.5)
            let lower = margin + contentLength * 0.5
            let upper = length - margin - contentLength * 0.5
            return min(upper, max(lower, center))
        }

        let centerX = clampCenter(
            anchor.x + offset.width,
            content: toolbarSize.width,
            available: containerSize.width
        )
        let centerY = clampCenter(
            anchor.y + offset.height,
            content: toolbarSize.height,
            available: containerSize.height
        )
        return CGSize(width: centerX - anchor.x, height: centerY - anchor.y)
    }
}

// MARK: - Authentic MarginNote 4 Vector Glyph Set (`1.35pt` Crisp Stroke)

public enum MN4ReaderVectorGlyphKind: Sendable {
    case handScroll
    case textExcerpt
    case extendNote
    case rectExcerpt
    case lassoExcerpt
    case visionOCR
    case inkPen
    case highlighter
    case shapeRect
    case shapeArrow
    case eraser
    case fillBorderAndFill
    case fillOnly
    case borderOnly
    case extendMargin
    case autoAddMindMap
    case mergeIntoCard
    case setAsTitle
    case commentBubble
    case copyClip

    public static func forTool(_ mode: ReaderToolMode) -> MN4ReaderVectorGlyphKind {
        switch mode {
        case .hand: return .handScroll
        case .selectText: return .textExcerpt
        case .extendNote: return .extendNote
        case .rectExcerpt: return .rectExcerpt
        case .lassoExcerpt: return .lassoExcerpt
        case .ocrBox: return .visionOCR
        case .pen: return .inkPen
        case .highlighter: return .highlighter
        case .shapeRect: return .shapeRect
        case .shapeArrow: return .shapeArrow
        case .textbox: return .commentBubble
        case .eraser: return .eraser
        }
    }

    public static func forFillStyle(_ style: MN4ExcerptFillStyle) -> MN4ReaderVectorGlyphKind {
        switch style {
        case .borderAndFill: return .fillBorderAndFill
        case .fillOnly: return .fillOnly
        case .borderOnly: return .borderOnly
        }
    }
}

public struct MN4ReaderVectorIcon: View {
    public let kind: MN4ReaderVectorGlyphKind
    public var size: CGFloat = 17.0
    public var lineWidth: CGFloat = 1.60
    public var isSelected: Bool = false

    public init(_ kind: MN4ReaderVectorGlyphKind, size: CGFloat = 17.0, lineWidth: CGFloat = 1.60, isSelected: Bool = false) {
        self.kind = kind
        self.size = size
        self.lineWidth = lineWidth
        self.isSelected = isSelected
    }

    /// The installed reference ships separate filled silhouettes for selected tools.
    /// Tinting the outline PNG blue alone loses that selected-state geometry.
    private var selectedAssetName: String? {
        guard isSelected else { return nil }
        switch kind {
        case .handScroll: return "handup-fill"
        case .textExcerpt: return "textexcerpt-fill"
        case .rectExcerpt: return "excerpt-fill"
        case .lassoExcerpt: return "polygonexcerpt-fill"
        case .inkPen: return "pen-fill"
        case .highlighter: return "highlighter-fill"
        case .eraser: return "eraser-fill"
        default: return nil
        }
    }

    private var unifiedKind: MarginMN4IconKind {
        switch kind {
        case .handScroll: return .handPan
        case .textExcerpt: return .textCursor
        case .rectExcerpt: return .marqueeSelect
        case .lassoExcerpt: return .lassoSelect
        case .visionOCR: return .excerptVisionOCR
        case .inkPen: return .inkPen
        case .highlighter: return .highlighter
        case .shapeRect: return .shapeRect
        case .shapeArrow: return .shapeArrow
        case .eraser: return .eraser
        case .extendNote, .extendMargin: return .extendMargin
        case .autoAddMindMap: return .mindMapTree
        case .mergeIntoCard: return .excerptMergeIntoCard
        case .setAsTitle: return .setAsTitle
        case .commentBubble: return .excerptCommentBubble
        case .copyClip: return .copyClip
        case .fillBorderAndFill: return .fillBorderAndFill
        case .fillOnly: return .fillOnly
        case .borderOnly: return .borderOnly
        }
    }

    public var body: some View {
        if case .extendNote = kind {
            Image(systemName: ReaderToolMode.extendNote.iconName)
                .font(.system(size: size, weight: isSelected ? .semibold : .regular))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if let name = selectedAssetName, let image = MarginMN4NativeAssets.image(named: name) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            MarginMN4Icon(unifiedKind, size: size, lineWidth: lineWidth)
        }
    }
}
