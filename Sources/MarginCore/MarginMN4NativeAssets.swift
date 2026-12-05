import AppKit
import SwiftUI

/// Clean-room icon asset registry. All UI chrome renders through native SwiftUI
/// vector paths and SF Symbols (`MarginMN4IconView`), with no bundled third-party
/// bitmap icon packs.
public enum MarginMN4NativeAssets {
    public static func image(named name: String) -> NSImage? {
        nil
    }

    public static var isAvailable: Bool { false }
}

public struct MarginMN4NativeGlyph: View {
    public let name: String
    public var size: CGFloat
    public var template: Bool

    public init(name: String, size: CGFloat = 18, template: Bool = true) {
        self.name = name
        self.size = size
        self.template = template
    }

    public var body: some View {
        if let image = MarginMN4NativeAssets.image(named: name) {
            Image(nsImage: image)
                .renderingMode(template ? .template : .original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }
}

extension MarginMN4IconKind {
    /// Mappings use the existing control's semantic role and named native source
    /// image. Composite split-orientation controls retain their scalable vectors.
    var nativeAssetName: String? {
        switch self {
        case .libraryDocuments: return "books"
        case .libraryStudySets: return "notebooks"
        case .libraryAddStudySet: return "addbook"
        case .libraryMindMap, .mindMapTree, .studySegmentMindMap: return "mindmap0mini"
        case .libraryReview: return "review30"
        case .studySegmentReview: return "review2"
        case .libraryAddReview: return "reviewadd"
        case .libraryFolder: return "folder30"
        case .libraryFolderOpen: return "folder2"
        case .libraryFolderPlus: return "newfolder"
        case .libraryTag: return "tag"
        case .libraryTrash: return "trashcan"
        case .libraryGuide: return "manual"
        case .librarySettings: return "settings"
        case .studySegmentReader: return "read_mode"
        case .sidebarToggleWithMenu: return "sidebar"
        case .toolboxPenAndExcerpt: return "tools"
        case .excerptCreateCard: return "addtomap"
        case .excerptMergeIntoCard: return "merge"
        case .excerptClozeBracket: return "reviewcloze"
        case .excerptCommentBubble: return "comment"
        case .excerptVisionOCR: return "ocr"
        case .excerptRecallMask: return "hide"
        case .excerptJumpSource: return "referdoc"
        case .mindMapAddChild: return "addchild50"
        case .mindMapAddSibling: return "addsibling50"
        case .mindMapChildMapPortal: return "forwardtopic50"
        case .mindMapFocusTarget: return "focus"
        case .mindMapSummaryFrame: return "mapsummary"
        case .mindMapCrossLinkArc: return "link-line"
        case .outlineHierarchy: return nil // outliner64 is an opaque export logo, not a template glyph.
        case .gridView: return "thumbnail"
        case .colorPalette: return "color"
        case .listView: return "shelflist"
        case .menuBars: return "menu"
        case .sortArrows: return "sort"
        case .filterFunnel: return "filterline"
        case .importDocument: return "addfile"
        case .exportShare: return "share"
        case .plus: return "plus"
        case .minus: return "minus50"
        case .closeCross: return "close"
        case .checkmark: return "checkmark50"
        case .selectionCircleOff: return "selectmark0"
        case .selectionCircleOn: return "selectmark"
        case .ellipsis: return "more"
        case .ellipsisCircle: return "other"
        case .chevronLeft: return "back50"
        case .chevronRight: return "forward50"
        case .chevronUp, .chevronDown: return "downarrow30"
        case .search: return "search36"
        case .documentSearch: return "searchin"
        case .readerPageFinder: return "contents2"
        case .readerContents: return "bookcontents"
        case .bookmark: return "bookmark"
        case .bookmarkFilled: return nil // bookmark32 is the native open-book glyph.
        case .pin: return "pin"
        case .star: return "star"
        case .infoCircle: return "info"
        case .helpMark: return "helpmark"
        case .refresh: return "refresh"
        case .play: return "play50"
        case .renamePencil: return "rename50"
        case .handPan: return "handup-line"
        case .textCursor: return "textexcerpt-line"
        case .marqueeSelect: return "rectangle_select"
        case .lassoSelect: return "lasso50"
        case .inkPen: return "pen-line"
        case .highlighter: return "highlighter-line"
        case .eraser: return "eraser-line"
        case .cropTrim: return "crop"
        case .copyClip: return "copyclipboard"
        case .setAsTitle: return "header"
        case .autoLayout: return "structured"
        case .homeHouse: return "shelf"
        case .collapseDiagonalArrows: return "compress"
        case .singleDocument: return "doc50"
        case .layoutTreeRight: return "mindmap0mini"
        case .layoutFramework: return "mindmap2mini"
        case .layoutTreeDown: return "mindmap1mini"
        case .layoutRadial: return "mindmap3mini"
        case .layoutFreeform: return "mindmap7mini"
        case .shapeRect: return "box50"
        case .shapeArrow: return "arrowoneway"
        case .extendMargin: return "extend"
        case .commandKey: return "shortcut"
        case .imagePhoto: return "image"
        case .fillBorderAndFill: return "fillborder50"
        case .fillOnly: return "fill50"
        case .borderOnly: return "border50"
        case .splitLeftMapRightDoc, .splitLeftDocRightMap,
             .splitTopDocBottomMap, .splitTopMapBottomDoc: return nil
        }
    }
}
