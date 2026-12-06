import Foundation
import CoreGraphics

public enum MarginAppVersion {
    public static let current = "3.12.1"
}

// MARK: - Geometry Helpers

public struct CodablePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

public struct CodableRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Optional normalized [0, 1] coordinates relative to page bounds (origin bottom-left in PDF space or top-left when isTopLeftNormalized == true)
    public var isNormalized: Bool

    public init(x: Double, y: Double, width: Double, height: Double, isNormalized: Bool = false) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isNormalized = isNormalized
    }

    public init(_ rect: CGRect, isNormalized: Bool = false) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
        self.isNormalized = isNormalized
    }

    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

// MARK: - Core Enums

public enum ExportFormatKind: String, CaseIterable, Codable, Sendable {
    case markdown
    case anki
    case opml
    case annotatedPDF = "pdf"
    case png
    case svg
    case marginPkg = "pkg"

    public var displayTitle: String {
        switch self {
        case .markdown: return "Markdown 笔记 (.md)"
        case .anki: return "Anki 闪卡包 (.apkg)"
        case .opml: return "OPML 大纲 (.opml)"
        case .annotatedPDF: return "带批注 PDF (.pdf)"
        case .png: return "脑图高清长图 (.png)"
        case .svg: return "脑图矢量图 (.svg)"
        case .marginPkg: return "学习集归档包 (.marginpkg)"
        }
    }
}

/// The rendering family, independent of the original file's container format.
/// Rich text, web and office providers normalize into a searchable PDF and retain
/// the original URL on MarginDocument; existing persisted family values remain valid.
public enum DocumentFormat: String, Codable, CaseIterable, Sendable {
    case pdf
    case epub
    case markdown
    case image
    case media

    public static let mediaFileExtensions: Set<String> = ["mov", "mp3", "mp4", "m4v", "m4a", "wav", "aif", "aiff"]
    public static let nativeFileExtensions: Set<String> = Set([
        "pdf", "epub", "md", "markdown", "txt",
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "gif"
    ]).union(mediaFileExtensions)
    public static let convertibleFileExtensions: Set<String> = [
        "rtf", "rtfd", "html", "htm", "webarchive",
        "docx", "doc", "pptx", "ppt", "xlsx", "xls", "csv",
        "pages", "key", "numbers"
    ]
    public static let supportedFileExtensions = nativeFileExtensions.union(convertibleFileExtensions)
    public static let documentPackageExtensions: Set<String> = ["rtfd", "pages", "key", "numbers"]

    public static func isSupported(_ url: URL) -> Bool {
        supportedFileExtensions.contains(url.pathExtension.lowercased())
    }

    public static func requiresConversion(_ url: URL) -> Bool {
        convertibleFileExtensions.contains(url.pathExtension.lowercased())
    }

    public static func detect(from url: URL) -> DocumentFormat {
        switch url.pathExtension.lowercased() {
        case "epub": return .epub
        case "md", "markdown", "txt": return .markdown
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "gif": return .image
        case let suffix where mediaFileExtensions.contains(suffix): return .media
        default: return .pdf // Normalized family only; provider admission validates extensions.
        }
    }
}

public enum WorkspaceMode: String, Codable, CaseIterable, Sendable {
    case documents
    case studySets
    case review

    public var displayTitle: String {
        switch self {
        case .documents: return "文档"
        case .studySets: return "学习集"
        case .review: return "复习"
        }
    }

    public var iconName: String {
        switch self {
        case .documents: return "folder"
        case .studySets: return "point.3.connected.trianglepath.dotted"
        case .review: return "rectangle.on.rectangle.angled"
        }
    }
}

/// The mounted workspace is independent of the selected library shelf and study layout.
/// Document readers own document IDs directly; opening one does not imply a study set.
public enum ActiveWorkspaceRoute: Equatable, Codable, Sendable {
    case library(section: WorkspaceMode)
    case documentReader(documentID: String)
    case studySet(studySetID: String)
    case reviewDeck(deckID: String)
}

public enum LibraryViewStyle: String, Codable, CaseIterable, Sendable {
    case grid
    case list
}

public enum StudyViewMode: String, Codable, CaseIterable, Sendable {
    case splitDocAndMindMap
    case docOnly
    case mindMapOnly
    case splitDocAndOutline
    case outlineOnly
    case reviewMode

    public var displayTitle: String {
        switch self {
        case .splitDocAndMindMap: return "脑图"
        case .docOnly: return "阅读"
        case .mindMapOnly: return "纯脑图"
        case .splitDocAndOutline: return "大纲分屏"
        case .outlineOnly: return "大纲"
        case .reviewMode: return "复习"
        }
    }
}

public enum SplitOrientation: String, Codable, CaseIterable, Sendable {
    case leftDocRightMap
    case leftMapRightDoc
    case topDocBottomMap
    case topMapBottomDoc

    public var isHorizontalSplit: Bool {
        self == .leftDocRightMap || self == .leftMapRightDoc
    }

    public var displayTitle: String {
        switch self {
        case .leftDocRightMap: return "左文档 · 右脑图"
        case .leftMapRightDoc: return "左脑图 · 右文档"
        case .topDocBottomMap: return "上文档 · 下脑图"
        case .topMapBottomDoc: return "上脑图 · 下文档"
        }
    }
}

public enum ReaderDisplayMode: String, Codable, CaseIterable, Sendable {
    case continuous
    case singlePage
    case twoPage

    public var displayTitle: String {
        switch self {
        case .continuous: return "竖向阅读"
        case .singlePage: return "横向翻页"
        case .twoPage: return "双页翻页"
        }
    }
}

/// Directional automatic linkage; explicit navigation commands remain available in every mode.
public enum StudyLinkMode: String, Codable, CaseIterable, Sendable {
    case both
    case documentToMap
    case mapToDocument
    case none

    public var linksDocumentToMap: Bool { self == .both || self == .documentToMap }
    public var linksMapToDocument: Bool { self == .both || self == .mapToDocument }

    public var displayTitle: String {
        switch self {
        case .both: return "双向联动"
        case .documentToMap: return "文档 → 脑图"
        case .mapToDocument: return "脑图 → 文档"
        case .none: return "关闭联动"
        }
    }
}

public enum ReaderDrawerTab: String, Codable, CaseIterable, Sendable {
    case toc
    case thumbnails
    case bookmarks
    case annotations
    case excerpts

    public var displayTitle: String {
        switch self {
        case .toc: return "目录"
        case .thumbnails: return "缩略图"
        case .bookmarks: return "书签"
        case .excerpts: return "卡片"
        case .annotations: return "标注"
        }
    }

    public var iconName: String {
        switch self {
        case .toc: return "list.bullet.indent"
        case .thumbnails: return "square.grid.2x2"
        case .bookmarks: return "bookmark"
        case .excerpts: return "text.quote"
        case .annotations: return "pencil.tip"
        }
    }
}

public enum ReaderToolMode: String, Codable, CaseIterable, Sendable {
    case selectText
    case extendNote
    case rectExcerpt
    case lassoExcerpt
    case ocrBox
    case pen
    case highlighter
    case eraser
    case shapeRect
    case shapeArrow
    case textbox
    case hand

    public var displayTitle: String {
        switch self {
        case .selectText: return "划词摘录"
        case .extendNote: return "扩展笔记"
        case .rectExcerpt: return "矩形截图摘录"
        case .lassoExcerpt: return "自由套索摘录"
        case .ocrBox: return "框选离线 OCR"
        case .pen: return "钢笔批注"
        case .highlighter: return "荧光涂抹"
        case .eraser: return "橡皮擦"
        case .shapeRect: return "矩形标注"
        case .shapeArrow: return "箭头标注"
        case .textbox: return "文本框"
        case .hand: return "抓手平移"
        }
    }

    public func supports(documentFormat: DocumentFormat?) -> Bool { self != .extendNote || documentFormat == .pdf }

    public var iconName: String {
        switch self {
        case .selectText: return "character.cursor.ibeam"
        case .extendNote: return "square.and.pencil"
        case .rectExcerpt: return "rectangle.dashed"
        case .lassoExcerpt: return "lasso"
        case .ocrBox: return "text.viewfinder"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .shapeRect: return "rectangle"
        case .shapeArrow: return "arrow.up.right"
        case .textbox: return "t.square"
        case .hand: return "hand.raised"
        }
    }
}

public enum MindMapToolMode: String, Codable, CaseIterable, Sendable {
    case select
    case pan
    case lasso
    case connectLink
    case createFrame

    public var displayTitle: String {
        switch self {
        case .select: return "选择与拖拽"
        case .pan: return "平移画布"
        case .lasso: return "套索多选"
        case .connectLink: return "关联连线"
        case .createFrame: return "新建脑图框"
        }
    }

    public var iconName: String {
        switch self {
        case .select: return "cursorarrow"
        case .pan: return "hand.draw"
        case .lasso: return "lasso.badge.sparkles"
        case .connectLink: return "point.topleft.down.curvedto.point.bottomright.up"
        case .createFrame: return "rectangle.3.group"
        }
    }
}

public enum ThemePreset: String, Codable, CaseIterable, Sendable {
    case lightWhite
    case darkBlack
    case softGray
    case warmParchment
    case eyeCareGreen

    public var displayTitle: String {
        switch self {
        case .lightWhite: return "浅色白"
        case .darkBlack: return "深色黑"
        case .softGray: return "柔和灰"
        case .warmParchment: return "暖黄羊皮纸"
        case .eyeCareGreen: return "护眼绿"
        }
    }

    public var englishName: String {
        switch self {
        case .lightWhite: return "Light White"
        case .darkBlack: return "Dark Black"
        case .softGray: return "Soft Gray"
        case .warmParchment: return "Warm Parchment"
        case .eyeCareGreen: return "Eye-Care Green"
        }
    }
}

// MARK: - Domain Entities

public struct CategoryFolder: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var parentID: String?
    public var iconName: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        parentID: String? = nil,
        iconName: String = "folder",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.iconName = iconName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public struct TOCItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var pageIndex: Int
    public var level: Int
    public var children: [TOCItem]

    public init(
        id: String = UUID().uuidString,
        title: String,
        pageIndex: Int,
        level: Int = 0,
        children: [TOCItem] = []
    ) {
        self.id = id
        self.title = title
        self.pageIndex = pageIndex
        self.level = level
        self.children = children
    }
}

public struct MarginDocument: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var filePath: String
    /// Preserved original when filePath points to a generated reading cache.
    public var originalFilePath: String?
    /// Explicit fidelity limitations reported by the local format provider.
    public var conversionWarnings: [String]?
    public var coverImagePath: String?
    public var format: DocumentFormat
    public var pageCount: Int
    public var currentPage: Int
    public var readingProgress: Double
    public var fileSize: Int64
    public var folderID: String?
    public var tags: [String]
    public var bookmarks: [Int]
    public var smartCropEnabled: Bool
    public var isPinned: Bool
    public var isTrashed: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var lastOpenedAt: Date?
    public var inkLayers: ReaderInkLayerState?
    public var virtualPDF: VirtualPDFLayout?
    public var pdfReadingFolds: [PDFReadingFold]?
    public var mediaInfo: MediaDocumentInfo?
    public var mediaPositionMilliseconds: Int64?

    public var sourceFileExtension: String {
        URL(fileURLWithPath: originalFilePath ?? filePath).pathExtension.lowercased()
    }

    public var sourceFormatDisplayName: String {
        let ext = sourceFileExtension
        return ext.isEmpty ? format.rawValue.uppercased() : ext.uppercased()
    }

    public var hasConvertedReadingCache: Bool {
        guard let originalFilePath, !originalFilePath.isEmpty else { return false }
        let origExt = URL(fileURLWithPath: originalFilePath).pathExtension.lowercased()
        let readExt = URL(fileURLWithPath: filePath).pathExtension.lowercased()
        return origExt != readExt || !(conversionWarnings?.isEmpty ?? true)
    }

    public init(
        id: String = UUID().uuidString,
        title: String,
        filePath: String,
        coverImagePath: String? = nil,
        format: DocumentFormat = .pdf,
        pageCount: Int = 1,
        currentPage: Int = 0,
        readingProgress: Double = 0.0,
        fileSize: Int64 = 0,
        folderID: String? = nil,
        tags: [String] = [],
        bookmarks: [Int] = [],
        smartCropEnabled: Bool = false,
        isPinned: Bool = false,
        isTrashed: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastOpenedAt: Date? = nil,
        originalFilePath: String? = nil,
        conversionWarnings: [String]? = nil,
        inkLayers: ReaderInkLayerState? = nil,
        virtualPDF: VirtualPDFLayout? = nil,
        pdfReadingFolds: [PDFReadingFold]? = nil,
        mediaInfo: MediaDocumentInfo? = nil,
        mediaPositionMilliseconds: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.filePath = filePath
        self.originalFilePath = originalFilePath
        self.conversionWarnings = conversionWarnings
        self.coverImagePath = coverImagePath
        self.format = format
        self.pageCount = max(1, pageCount)
        self.currentPage = max(0, currentPage)
        self.readingProgress = min(1.0, max(0.0, readingProgress))
        self.fileSize = fileSize
        self.folderID = folderID
        self.tags = tags
        self.bookmarks = bookmarks
        self.smartCropEnabled = smartCropEnabled
        self.isPinned = isPinned
        self.isTrashed = isTrashed
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastOpenedAt = lastOpenedAt
        self.inkLayers = inkLayers
        self.virtualPDF = virtualPDF
        self.pdfReadingFolds = pdfReadingFolds
        self.mediaInfo = mediaInfo
        self.mediaPositionMilliseconds = mediaPositionMilliseconds
    }
}

public struct ClozeSpan: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var clozeIndex: Int
    public var location: Int
    public var length: Int
    public var answerText: String
    public var hint: String?

    public init(
        id: String = UUID().uuidString,
        clozeIndex: Int = 1,
        location: Int,
        length: Int,
        answerText: String,
        hint: String? = nil
    ) {
        self.id = id
        self.clozeIndex = clozeIndex
        self.location = location
        self.length = length
        self.answerText = answerText
        self.hint = hint
    }
}

public enum ExcerptKind: String, Codable, CaseIterable, Sendable {
    case text
    case rectImage
    case lassoImage
    case ocrText
    case mediaClip
}

public struct Excerpt: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var documentID: String
    public var pageIndex: Int
    public var kind: ExcerptKind
    public var text: String
    public var ocrText: String?
    public var imagePath: String?
    public var rects: [CodableRect]
    public var colorIndex: Int
    public var clozeSpans: [ClozeSpan]
    public var linkedNodeID: String?
    public var tags: [String]
    public var isEmphasis: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// Freeform reader notes persist even when an excerpt has no linked mind-map node.
    /// Optional storage preserves decoding of payloads created before document-local notes.
    public var commentText: String?
    public var textGeometryAnchor: ReaderTextGeometryAnchor?
    public var mediaRange: MediaTimeRange?
    public var attachedNotebookAnchor: AttachedNotebookAnchor?

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        documentID: String,
        pageIndex: Int,
        kind: ExcerptKind = .text,
        text: String,
        ocrText: String? = nil,
        imagePath: String? = nil,
        rects: [CodableRect] = [],
        colorIndex: Int = 0,
        clozeSpans: [ClozeSpan] = [],
        linkedNodeID: String? = nil,
        tags: [String] = [],
        isEmphasis: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        commentText: String? = nil,
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        mediaRange: MediaTimeRange? = nil,
        attachedNotebookAnchor: AttachedNotebookAnchor? = nil
    ) {
        self.id = id
        self.studySetID = studySetID
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.kind = kind
        self.text = text
        self.ocrText = ocrText
        self.imagePath = imagePath
        self.rects = rects
        self.colorIndex = max(0, min(15, colorIndex))
        self.clozeSpans = clozeSpans
        self.linkedNodeID = linkedNodeID
        self.tags = tags
        self.isEmphasis = isEmphasis
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.commentText = commentText
        self.textGeometryAnchor = textGeometryAnchor
        self.mediaRange = mediaRange
        self.attachedNotebookAnchor = attachedNotebookAnchor
    }

    /// Returns text with `{{c1::answer}}` markers rendered or parsed (supporting hybrid inline `{{cN::...}}` + `clozeSpans`)
    public var effectiveClozeMarkup: String {
        guard !clozeSpans.isEmpty else { return text }
        let ns = text as NSString
        let hasInlineCloze = text.contains("{{")
        var existingTokenRanges: [NSRange] = []
        if hasInlineCloze, let regex = try? NSRegularExpression(pattern: #"\{\{[^{}]+\}\}"#) {
            existingTokenRanges = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        var appliedRanges: [NSRange] = existingTokenRanges
        var validSpans: [(range: NSRange, span: ClozeSpan)] = []
        for span in clozeSpans.sorted(by: {
            if $0.location != $1.location { return $0.location > $1.location }
            return $0.clozeIndex > $1.clozeIndex
        }) {
            let range = NSRange(location: span.location, length: span.length)
            guard range.location >= 0, range.length > 0, range.location + range.length <= ns.length else { continue }
            if appliedRanges.contains(where: { NSIntersectionRange($0, range).length > 0 }) { continue }
            if hasInlineCloze && ns.substring(with: range) != span.answerText { continue }
            appliedRanges.append(range)
            validSpans.append((range, span))
        }
        guard !validSpans.isEmpty else { return text }
        var result = text
        for (range, span) in validSpans.sorted(by: { $0.range.location > $1.range.location }) {
            let hintPart = (span.hint?.isEmpty == false) ? "::\(span.hint!)" : ""
            let token = "{{c\(span.clozeIndex)::\(span.answerText)\(hintPart)}}"
            result = (result as NSString).replacingCharacters(in: range, with: token)
        }
        return result
    }
}

public enum AnnotationKind: String, Codable, CaseIterable, Sendable {
    case inkPen
    case highlighterStroke
    case rect
    case ellipse
    case arrow
    case line
    case textbox
}

public struct PageAnnotation: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var documentID: String
    public var pageIndex: Int
    public var kind: AnnotationKind
    public var points: [CodablePoint]
    public var rect: CodableRect
    public var colorIndex: Int
    public var lineWidth: Double
    public var opacity: Double
    public var linkedNodeID: String?
    public var createdAt: Date
    public var textGeometryAnchor: ReaderTextGeometryAnchor?
    public var textContent: String?
    public var inkLayerID: String?
    public var attachedNotebookAnchor: AttachedNotebookAnchor?

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        documentID: String,
        pageIndex: Int,
        kind: AnnotationKind,
        points: [CodablePoint] = [],
        rect: CodableRect = CodableRect(x: 0, y: 0, width: 0, height: 0),
        colorIndex: Int = 0,
        lineWidth: Double = 2.5,
        opacity: Double = 1.0,
        linkedNodeID: String? = nil,
        createdAt: Date = Date(),
        textGeometryAnchor: ReaderTextGeometryAnchor? = nil,
        textContent: String? = nil,
        inkLayerID: String? = nil,
        attachedNotebookAnchor: AttachedNotebookAnchor? = nil
    ) {
        self.id = id
        self.studySetID = studySetID
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.kind = kind
        self.points = points
        self.rect = rect
        self.colorIndex = max(0, min(15, colorIndex))
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.linkedNodeID = linkedNodeID
        self.createdAt = createdAt
        self.textGeometryAnchor = textGeometryAnchor
        self.textContent = textContent
        self.inkLayerID = inkLayerID
        self.attachedNotebookAnchor = attachedNotebookAnchor
    }
}

public typealias CommentKind = CommentBlockKind

public enum CommentBlockKind: String, Codable, CaseIterable, Sendable {
    case plainText
    case markdown
    case latex
    case image
    case drawing

    public var displayTitle: String {
        switch self {
        case .plainText: return "文本"
        case .markdown: return "Markdown"
        case .latex: return "公式"
        case .image: return "图片"
        case .drawing: return "手绘"
        }
    }
}

public struct CommentBlock: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var kind: CommentBlockKind
    public var content: String
    public var imagePath: String?
    public var drawingStrokes: [[CodablePoint]]
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        kind: CommentBlockKind = .plainText,
        content: String = "",
        imagePath: String? = nil,
        drawingStrokes: [[CodablePoint]] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.content = content
        self.imagePath = imagePath
        self.drawingStrokes = drawingStrokes
        self.createdAt = createdAt
    }
}

public enum MindMapLayoutStyle: String, Codable, CaseIterable, Sendable {
    case treeRight
    case framework
    case treeDown
    case radial
    case freeform

    public var displayTitle: String {
        switch self {
        case .treeRight: return "树状脑图"
        case .framework: return "框架大纲"
        case .treeDown: return "纵向架构"
        case .radial: return "放射发散"
        case .freeform: return "自由画布"
        }
    }

    public var iconName: String {
        switch self {
        case .treeRight: return "point.3.connected.trianglepath.dotted"
        case .framework: return "rectangle.split.2x1"
        case .treeDown: return "flowchart"
        case .radial: return "circle.hexagongrid"
        case .freeform: return "square.on.square.dashed"
        }
    }

    public var mn4IconKind: MarginMN4IconKind {
        switch self {
        case .treeRight: return .layoutTreeRight
        case .framework: return .layoutFramework
        case .treeDown: return .layoutTreeDown
        case .radial: return .layoutRadial
        case .freeform: return .layoutFreeform
        }
    }
}

public struct MindMapNode: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var parentID: String?
    /// Non-nil when this node starts or belongs to a dedicated Child MindMap sub-canvas
    public var childMindMapOwnerID: String?
    public var hasChildMindMap: Bool
    public var title: String
    public var bodyText: String
    public var excerptID: String?
    public var mergedExcerptIDs: [String]
    public var documentID: String?
    public var pageIndex: Int?
    public var highlightRect: CodableRect?
    public var imagePath: String?
    public var comments: [CommentBlock]
    public var tags: [String]
    public var colorIndex: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var isCollapsed: Bool
    public var sortOrder: Int
    public var linkedNodeIDs: [String]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        parentID: String? = nil,
        childMindMapOwnerID: String? = nil,
        hasChildMindMap: Bool = false,
        title: String,
        bodyText: String = "",
        excerptID: String? = nil,
        mergedExcerptIDs: [String] = [],
        documentID: String? = nil,
        pageIndex: Int? = nil,
        highlightRect: CodableRect? = nil,
        imagePath: String? = nil,
        comments: [CommentBlock] = [],
        tags: [String] = [],
        colorIndex: Int = 0,
        x: Double = 80,
        y: Double = 80,
        width: Double = 236,
        height: Double = 92,
        isCollapsed: Bool = false,
        sortOrder: Int = 0,
        linkedNodeIDs: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.studySetID = studySetID
        self.parentID = parentID
        self.childMindMapOwnerID = childMindMapOwnerID
        self.hasChildMindMap = hasChildMindMap
        self.title = title
        self.bodyText = bodyText
        self.excerptID = excerptID
        self.mergedExcerptIDs = mergedExcerptIDs
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.highlightRect = highlightRect
        self.imagePath = imagePath
        self.comments = comments
        self.tags = tags
        self.colorIndex = max(0, min(15, colorIndex))
        self.x = x
        self.y = y
        self.width = max(140, width)
        self.height = max(54, height)
        self.isCollapsed = isCollapsed
        self.sortOrder = sortOrder
        self.linkedNodeIDs = linkedNodeIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var frameRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

public struct MindMapFrame: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var childMindMapOwnerID: String?
    public var title: String
    public var nodeIDs: [String]
    public var rect: CodableRect
    public var colorIndex: Int
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        childMindMapOwnerID: String? = nil,
        title: String,
        nodeIDs: [String] = [],
        rect: CodableRect,
        colorIndex: Int = 7,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.studySetID = studySetID
        self.childMindMapOwnerID = childMindMapOwnerID
        self.title = title
        self.nodeIDs = nodeIDs
        self.rect = rect
        self.colorIndex = max(0, min(15, colorIndex))
        self.createdAt = createdAt
    }
}

public enum CrossLinkStyle: String, Codable, CaseIterable, Sendable {
    case curvedArrow
    case bidirectional
    case dashed
}

public struct CrossLink: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var sourceNodeID: String
    public var targetNodeID: String
    public var label: String
    public var colorIndex: Int
    public var style: CrossLinkStyle
    public var controlOffset: CodablePoint
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        sourceNodeID: String,
        targetNodeID: String,
        label: String = "",
        colorIndex: Int = 8,
        style: CrossLinkStyle = .curvedArrow,
        controlOffset: CodablePoint = CodablePoint(x: 0, y: -40),
        createdAt: Date = Date()
    ) {
        self.id = id
        self.studySetID = studySetID
        self.sourceNodeID = sourceNodeID
        self.targetNodeID = targetNodeID
        self.label = label
        self.colorIndex = max(0, min(15, colorIndex))
        self.style = style
        self.controlOffset = controlOffset
        self.createdAt = createdAt
    }
}

public struct StudySet: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var documentIDs: [String]
    public var activeDocumentID: String?
    public var layoutStyle: MindMapLayoutStyle
    public var splitOrientation: SplitOrientation
    public var splitRatio: Double
    public var viewMode: StudyViewMode
    public var autoAddToMindMap: Bool
    public var autoInsertAsChild: Bool
    public var autoOCR: Bool
    public var folderID: String?
    public var tags: [String]
    public var isPinned: Bool
    public var isTrashed: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var inkLayersByDocument: [String: ReaderInkLayerState]?
    public var attachedNotebooks: [AttachedPDFNotebook]?

    public init(
        id: String = UUID().uuidString,
        title: String,
        documentIDs: [String] = [],
        activeDocumentID: String? = nil,
        layoutStyle: MindMapLayoutStyle = .treeRight,
        splitOrientation: SplitOrientation = .leftMapRightDoc,
        splitRatio: Double = 0.54,
        viewMode: StudyViewMode = .splitDocAndMindMap,
        autoAddToMindMap: Bool = true,
        autoInsertAsChild: Bool = true,
        autoOCR: Bool = false,
        folderID: String? = nil,
        tags: [String] = [],
        isPinned: Bool = false,
        isTrashed: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        inkLayersByDocument: [String: ReaderInkLayerState]? = nil,
        attachedNotebooks: [AttachedPDFNotebook]? = nil
    ) {
        self.id = id
        self.title = title
        self.documentIDs = documentIDs
        self.activeDocumentID = activeDocumentID ?? documentIDs.first
        self.layoutStyle = layoutStyle
        self.splitOrientation = splitOrientation
        self.splitRatio = min(0.84, max(0.16, splitRatio))
        self.viewMode = viewMode
        self.autoAddToMindMap = autoAddToMindMap
        self.autoInsertAsChild = autoInsertAsChild
        self.autoOCR = autoOCR
        self.folderID = folderID
        self.tags = tags
        self.isPinned = isPinned
        self.isTrashed = isTrashed
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.inkLayersByDocument = inkLayersByDocument
        self.attachedNotebooks = attachedNotebooks
    }
}

// MARK: - Spaced Repetition & Flashcards

public enum FlashcardQuestionMode: String, Codable, CaseIterable, Sendable {
    case cloze
    case titleToContent
    case excerptToComment
    case frontBack

    public var displayTitle: String {
        switch self {
        case .cloze: return "挖空渐进揭示"
        case .titleToContent: return "标题答内容"
        case .excerptToComment: return "摘录答批注"
        case .frontBack: return "经典正反卡"
        }
    }
}

public enum ReviewAlgorithm: String, Codable, CaseIterable, Sendable {
    case fsrs
    case sm2

    public var displayTitle: String {
        switch self {
        case .fsrs: return "FSRS v5 现代算法"
        case .sm2: return "经典 SM-2 算法"
        }
    }
}

public enum ReviewRating: Int, Codable, CaseIterable, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var displayTitle: String {
        switch self {
        case .again: return "重来"
        case .hard: return "困难"
        case .good: return "良好"
        case .easy: return "简单"
        }
    }

    public var shortcutKey: String {
        "\(rawValue)"
    }
}

public enum FlashcardState: Int, Codable, CaseIterable, Sendable {
    case new = 0
    case learning = 1
    case review = 2
    case relearning = 3

    public var displayTitle: String {
        switch self {
        case .new: return "新卡片"
        case .learning: return "学习中"
        case .review: return "复习中"
        case .relearning: return "重学中"
        }
    }
}

public struct Flashcard: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var studySetID: String
    public var deckName: String
    public var sourceNodeID: String?
    public var sourceExcerptID: String?
    public var documentID: String?
    public var pageIndex: Int?
    public var highlightRect: CodableRect?
    public var questionMode: FlashcardQuestionMode
    public var frontTitle: String
    public var frontPrompt: String
    public var backContent: String
    public var clozeMarkup: String
    /// Explicit review-front edits survive source refresh and deck regeneration.
    /// Optional storage keeps payloads written before provenance tracking readable.
    public var isQuestionManuallyEdited: Bool?
    public var imagePath: String?
    public var tags: [String]
    public var colorIndex: Int
    // FSRS parameters
    public var stability: Double
    public var difficulty: Double
    public var elapsedDays: Double
    public var scheduledDays: Double
    public var reps: Int
    public var lapses: Int
    public var state: FlashcardState
    // SM-2 compatibility parameters
    public var sm2EaseFactor: Double
    public var sm2Interval: Double
    public var dueAt: Date
    public var lastReviewedAt: Date?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        studySetID: String,
        deckName: String = "默认卡片组",
        sourceNodeID: String? = nil,
        sourceExcerptID: String? = nil,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        highlightRect: CodableRect? = nil,
        questionMode: FlashcardQuestionMode = .titleToContent,
        frontTitle: String,
        frontPrompt: String,
        backContent: String,
        clozeMarkup: String = "",
        imagePath: String? = nil,
        tags: [String] = [],
        colorIndex: Int = 0,
        stability: Double = 0.0,
        difficulty: Double = 5.0,
        elapsedDays: Double = 0.0,
        scheduledDays: Double = 0.0,
        reps: Int = 0,
        lapses: Int = 0,
        state: FlashcardState = .new,
        sm2EaseFactor: Double = 2.5,
        sm2Interval: Double = 0.0,
        dueAt: Date = Date(),
        lastReviewedAt: Date? = nil,
        createdAt: Date = Date(),
        isQuestionManuallyEdited: Bool? = nil
    ) {
        self.id = id
        self.studySetID = studySetID
        self.deckName = deckName
        self.sourceNodeID = sourceNodeID
        self.sourceExcerptID = sourceExcerptID
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.highlightRect = highlightRect
        self.questionMode = questionMode
        self.frontTitle = frontTitle
        self.frontPrompt = frontPrompt
        self.backContent = backContent
        self.clozeMarkup = clozeMarkup
        self.isQuestionManuallyEdited = isQuestionManuallyEdited
        self.imagePath = imagePath
        self.tags = tags
        self.colorIndex = max(0, min(15, colorIndex))
        self.stability = stability
        self.difficulty = difficulty
        self.elapsedDays = elapsedDays
        self.scheduledDays = scheduledDays
        self.reps = reps
        self.lapses = lapses
        self.state = state
        self.sm2EaseFactor = sm2EaseFactor
        self.sm2Interval = sm2Interval
        self.dueAt = dueAt
        self.lastReviewedAt = lastReviewedAt
        self.createdAt = createdAt
    }
}

public struct ReviewLog: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var cardID: String
    public var studySetID: String
    public var rating: ReviewRating
    public var algorithm: ReviewAlgorithm
    public var stateBefore: FlashcardState
    public var stabilityBefore: Double
    public var stabilityAfter: Double
    public var difficultyBefore: Double
    public var difficultyAfter: Double
    public var scheduledDays: Double
    public var durationMs: Int
    public var reviewedAt: Date

    public var stateAfter: FlashcardState {
        if rating == .again {
            return stateBefore == .new ? .learning : .relearning
        }
        return scheduledDays >= 1.0 ? .review : .learning
    }

    public init(
        id: String = UUID().uuidString,
        cardID: String,
        studySetID: String,
        rating: ReviewRating,
        algorithm: ReviewAlgorithm = .fsrs,
        stateBefore: FlashcardState,
        stabilityBefore: Double,
        stabilityAfter: Double,
        difficultyBefore: Double,
        difficultyAfter: Double,
        scheduledDays: Double,
        durationMs: Int = 1500,
        reviewedAt: Date = Date()
    ) {
        self.id = id
        self.cardID = cardID
        self.studySetID = studySetID
        self.rating = rating
        self.algorithm = algorithm
        self.stateBefore = stateBefore
        self.stabilityBefore = stabilityBefore
        self.stabilityAfter = stabilityAfter
        self.difficultyBefore = difficultyBefore
        self.difficultyAfter = difficultyAfter
        self.scheduledDays = scheduledDays
        self.durationMs = durationMs
        self.reviewedAt = reviewedAt
    }
}

// MARK: - Search, Filter & Jump Models

public enum SearchHitKind: String, Codable, CaseIterable, Sendable {
    case documentPage
    case ocrText
    case excerpt
    case mindMapNode
    case comment
    case flashcard

    public var displayTitle: String {
        switch self {
        case .documentPage: return "文档原文"
        case .ocrText: return "离线 OCR"
        case .excerpt: return "摘录"
        case .mindMapNode: return "脑图卡片"
        case .comment: return "卡片评论"
        case .flashcard: return "复习闪卡"
        }
    }
}

public struct SearchHit: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var kind: SearchHitKind
    public var entityID: String
    public var studySetID: String?
    public var documentID: String?
    public var pageIndex: Int?
    public var title: String
    public var snippet: String
    public var tags: [String]
    public var score: Double

    public init(
        id: String = UUID().uuidString,
        kind: SearchHitKind,
        entityID: String,
        studySetID: String? = nil,
        documentID: String? = nil,
        pageIndex: Int? = nil,
        title: String,
        snippet: String,
        tags: [String] = [],
        score: Double = 1.0
    ) {
        self.id = id
        self.kind = kind
        self.entityID = entityID
        self.studySetID = studySetID
        self.documentID = documentID
        self.pageIndex = pageIndex
        self.title = title
        self.snippet = snippet
        self.tags = tags
        self.score = score
    }
}

public struct MindMapFilterCriteria: Codable, Hashable, Sendable {
    public var colorIndices: Set<Int>
    public var tags: Set<String>
    public var documentIDs: Set<String>
    public var onlyWithComments: Bool
    public var onlyWithCloze: Bool
    public var searchText: String

    public init(
        colorIndices: Set<Int> = [],
        tags: Set<String> = [],
        documentIDs: Set<String> = [],
        onlyWithComments: Bool = false,
        onlyWithCloze: Bool = false,
        searchText: String = ""
    ) {
        self.colorIndices = colorIndices
        self.tags = tags
        self.documentIDs = documentIDs
        self.onlyWithComments = onlyWithComments
        self.onlyWithCloze = onlyWithCloze
        self.searchText = searchText
    }

    public var isActive: Bool {
        !colorIndices.isEmpty || !tags.isEmpty || !documentIDs.isEmpty ||
        onlyWithComments || onlyWithCloze || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func matchesDocument(of node: MindMapNode, through sourceIDs: Set<String>) -> Bool {
        documentIDs.isEmpty || node.documentID.map(documentIDs.contains) == true
            || node.excerptID.map(sourceIDs.contains) == true || node.mergedExcerptIDs.contains(where: sourceIDs.contains)
    }

    public func matches(
        node: MindMapNode,
        excerpt: Excerpt? = nil,
        additionalExcerpts: [Excerpt] = [],
        documentSourceIDs: Set<String> = []
    ) -> Bool {
        if !colorIndices.isEmpty && !colorIndices.contains(node.colorIndex) {
            return false
        }
        if !tags.isEmpty && tags.isDisjoint(with: Set(node.tags)) {
            return false
        }
        guard matchesDocument(of: node, through: documentSourceIDs) else { return false }
        if onlyWithComments && node.comments.isEmpty {
            return false
        }
        if onlyWithCloze {
            let hasNodeCloze = node.title.contains("{{c") || node.title.contains("{{C")
                || node.bodyText.contains("{{c") || node.bodyText.contains("{{C")
            let hasExcerptCloze = (excerpt?.clozeSpans.isEmpty == false)
                || (excerpt?.text.contains("{{c") == true)
                || (excerpt?.text.contains("{{C") == true)
            if !hasNodeCloze && !hasExcerptCloze { return false }
        }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !trimmed.isEmpty {
            var pieces = [node.title, node.bodyText]
            pieces.append(contentsOf: node.comments.map(\.content))
            pieces.append(contentsOf: node.tags)
            // Source text can remain outside the card body, especially for OCR
            // and merged excerpts. Include each source once without changing
            // the existing node-comment or primary-excerpt cloze filters.
            let sourceExcerpts = (excerpt.map { [$0] } ?? []) + additionalExcerpts
            var includedExcerptIDs = Set<String>()
            for source in sourceExcerpts where includedExcerptIDs.insert(source.id).inserted {
                pieces.append(source.text)
                if let ocrText = source.ocrText { pieces.append(ocrText) }
                if let commentText = source.commentText { pieces.append(commentText) }
            }
            let hay = pieces.joined(separator: " ").lowercased()
            if !hay.contains(trimmed) { return false }
        }
        return true
    }
}

public struct PulseJumpRequest: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var studySetID: String?
    public var documentID: String
    public var pageIndex: Int
    public var highlightRect: CodableRect?
    public var excerptID: String?
    public var nodeID: String?
    public var searchKeyword: String?
    public var viewportAnchor: ReaderViewportAnchor?
    public var mediaRange: MediaTimeRange?
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        studySetID: String? = nil,
        documentID: String,
        pageIndex: Int,
        highlightRect: CodableRect? = nil,
        excerptID: String? = nil,
        nodeID: String? = nil,
        searchKeyword: String? = nil,
        viewportAnchor: ReaderViewportAnchor? = nil,
        mediaRange: MediaTimeRange? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.studySetID = studySetID
        self.documentID = documentID
        self.pageIndex = max(0, pageIndex)
        self.highlightRect = highlightRect
        self.excerptID = excerptID
        self.nodeID = nodeID
        self.searchKeyword = searchKeyword
        self.viewportAnchor = viewportAnchor
        self.mediaRange = mediaRange
        self.timestamp = timestamp
    }
}

// MARK: - Portable .marginpkg Manifest

public struct MarginPackageBundle: Codable, Sendable {
    public var formatVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var studySet: StudySet
    public var documents: [MarginDocument]
    public var excerpts: [Excerpt]
    public var annotations: [PageAnnotation]
    public var nodes: [MindMapNode]
    public var frames: [MindMapFrame]
    public var crossLinks: [CrossLink]
    public var flashcards: [Flashcard]
    public var reviewLogs: [ReviewLog]
    public var xmindWorkbook: Data?
    public var pdfExtendedNotes: [PDFExtendedNote]?
    public var virtualExcerptSync: VirtualExcerptSyncArchive?

    public init(
        formatVersion: Int = 1,
        exportedAt: Date = Date(),
        appVersion: String = "1.0.0",
        studySet: StudySet,
        documents: [MarginDocument],
        excerpts: [Excerpt],
        annotations: [PageAnnotation],
        nodes: [MindMapNode],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        flashcards: [Flashcard],
        reviewLogs: [ReviewLog],
        xmindWorkbook: Data? = nil,
        pdfExtendedNotes: [PDFExtendedNote]? = nil,
        virtualExcerptSync: VirtualExcerptSyncArchive? = nil
    ) {
        self.formatVersion = formatVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.studySet = studySet
        self.documents = documents
        self.excerpts = excerpts
        self.annotations = annotations
        self.nodes = nodes
        self.frames = frames
        self.crossLinks = crossLinks
        self.flashcards = flashcards
        self.reviewLogs = reviewLogs
        self.xmindWorkbook = xmindWorkbook
        self.pdfExtendedNotes = pdfExtendedNotes
        self.virtualExcerptSync = virtualExcerptSync
    }
}
