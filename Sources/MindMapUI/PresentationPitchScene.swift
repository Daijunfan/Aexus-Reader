import SwiftUI
import AppKit
import MindMapCore

enum PitchFocus: String, CaseIterable, Identifiable {
    case branch, topic, map
    var id: Self { self }
    var title: String {
        localizedTitle(chinese: false)
    }
    func localizedTitle(chinese: Bool) -> String {
        switch self {
        case .branch: chinese ? "分支" : "Branch"
        case .topic: chinese ? "主题" : "Topic"
        case .map: chinese ? "全图" : "Whole map"
        }
    }
    var icon: String {
        switch self { case .branch: "point.3.connected.trianglepath.dotted"; case .topic: "scope"; case .map: "rectangle.inset.filled" }
    }
    var next: Self {
        switch self { case .branch: .topic; case .topic: .map; case .map: .branch }
    }
}

enum PitchSlideLayout: String, CaseIterable, Identifiable, Sendable {
    case auto, bulletList, cardGrid, splitImage, mapOverview
    var id: Self { self }
    var title: String {
        localizedTitle(chinese: false)
    }
    func localizedTitle(chinese: Bool) -> String {
        switch self {
        case .auto: chinese ? "自动" : "Auto"
        case .bulletList: chinese ? "列表" : "List"
        case .cardGrid: chinese ? "卡片" : "Cards"
        case .splitImage: chinese ? "分栏" : "Split"
        case .mapOverview: chinese ? "导图" : "Map"
        }
    }
}

enum PitchDeckTheme: String, CaseIterable, Identifiable, Sendable {
    case darkStudio, cleanLight, minimalEditorial, midnightAccent
    var id: Self { self }
    var title: String {
        localizedTitle(chinese: false)
    }
    func localizedTitle(chinese: Bool) -> String {
        switch self {
        case .darkStudio: chinese ? "深邃影院" : "Dark Studio"
        case .cleanLight: chinese ? "简洁浅色" : "Clean Light"
        case .minimalEditorial: chinese ? "极简编辑" : "Minimal Editorial"
        case .midnightAccent: chinese ? "午夜星蓝" : "Midnight Accent"
        }
    }
    var isDark: Bool {
        switch self {
        case .darkStudio, .midnightAccent: true
        case .cleanLight, .minimalEditorial: false
        }
    }
    var stageBackdrop: Color {
        switch self {
        case .darkStudio: Color(red: 0.06, green: 0.07, blue: 0.09)
        case .cleanLight: Color(red: 0.91, green: 0.92, blue: 0.95)
        case .minimalEditorial: Color(red: 0.94, green: 0.92, blue: 0.89)
        case .midnightAccent: Color(red: 0.04, green: 0.07, blue: 0.14)
        }
    }
    var slideBackground: Color {
        switch self {
        case .darkStudio: Color(red: 0.10, green: 0.11, blue: 0.14)
        case .cleanLight: Color.white
        case .minimalEditorial: Color(red: 0.99, green: 0.985, blue: 0.965)
        case .midnightAccent: Color(red: 0.07, green: 0.11, blue: 0.21)
        }
    }
    var cardSurface: Color {
        switch self {
        case .darkStudio: Color.white.opacity(0.06)
        case .cleanLight: Color(red: 0.965, green: 0.97, blue: 0.985)
        case .minimalEditorial: Color(red: 0.955, green: 0.94, blue: 0.91)
        case .midnightAccent: Color(red: 0.12, green: 0.19, blue: 0.34).opacity(0.85)
        }
    }
    var cardBorder: Color {
        switch self {
        case .darkStudio: Color.white.opacity(0.10)
        case .cleanLight: Color.black.opacity(0.08)
        case .minimalEditorial: Color.black.opacity(0.09)
        case .midnightAccent: Color(red: 0.28, green: 0.65, blue: 0.98).opacity(0.24)
        }
    }
    var primaryText: Color {
        switch self {
        case .darkStudio, .midnightAccent: Color(red: 0.95, green: 0.96, blue: 0.98)
        case .cleanLight: Color(red: 0.10, green: 0.12, blue: 0.15)
        case .minimalEditorial: Color(red: 0.13, green: 0.12, blue: 0.10)
        }
    }
    var secondaryText: Color {
        switch self {
        case .darkStudio: Color(red: 0.62, green: 0.66, blue: 0.73)
        case .cleanLight: Color(red: 0.40, green: 0.44, blue: 0.50)
        case .minimalEditorial: Color(red: 0.43, green: 0.40, blue: 0.36)
        case .midnightAccent: Color(red: 0.64, green: 0.74, blue: 0.88)
        }
    }
    var accent: Color {
        switch self {
        case .darkStudio: Color(red: 0.90, green: 0.32, blue: 0.24)
        case .cleanLight: Color(red: 0.17, green: 0.49, blue: 0.91)
        case .minimalEditorial: Color(red: 0.84, green: 0.33, blue: 0.22)
        case .midnightAccent: Color(red: 0.22, green: 0.74, blue: 0.97)
        }
    }
    var titleDesign: Font.Design {
        self == .minimalEditorial ? .serif : .default
    }
}

enum PitchAspectRatio: String, CaseIterable, Identifiable, Sendable {
    case ratio16x9, ratio4x3, fullFit
    var id: Self { self }
    var title: String {
        localizedTitle(chinese: false)
    }
    func localizedTitle(chinese: Bool) -> String {
        switch self {
        case .ratio16x9: "16:9"
        case .ratio4x3: "4:3"
        case .fullFit: chinese ? "铺满" : "Full Fit"
        }
    }
    var numericRatio: CGFloat? {
        switch self {
        case .ratio16x9: 16.0 / 9.0
        case .ratio4x3: 4.0 / 3.0
        case .fullFit: nil
        }
    }
}

struct PitchSlideItem: Identifiable {
    let id: UUID
    let title: String
    let rawTitle: String
    let subitems: [String]
    let rawSubitems: [String]
    let markers: [String]
    let labels: [String]
    let hasTask: Bool
    let taskProgress: Int?
    let image: NSImage?
    let notes: String
}

// MARK: Immutable presentation scene

struct PitchStep {
    let id: UUID
    let title: String
    let rawTitle: String
    let notes: String
    let depth: Int
    let bounds: CGRect
    let focusBounds: CGRect
    /// nil denotes the full map overview.
    let visibleIDs: Set<UUID>?
    let isCover: Bool
    let sheetTitle: String
    let subtitle: String
    let children: [PitchSlideItem]
    let labels: [String]
    let markers: [String]
    let image: NSImage?
    let accentColor: Color
    let recommendedLayout: PitchSlideLayout
}

private struct PitchEquationKey: Hashable {
    let source: String
    let fontSize: CGFloat
}

struct PitchEquation {
    let layout: MathLayout
    let path: Path
    let fontSize: CGFloat
}

struct PitchNode {
    let id: UUID
    let title: String
    let rect: CGRect
    let depth: Int
    let isRoot: Bool
    let fill: Color
    let border: Color
    let outline: Color
    let connection: Color
    let text: Color
    let fontSize: CGFloat
    let fontName: String?
    let shape: String
    let outlinePath: Path
    let isPlain: Bool
    let isUnderline: Bool
    let borderWidth: CGFloat
    let borderDash: [CGFloat]
    let image: NSImage?
    let imageRect: CGRect?
    let titleRect: CGRect
    let labelText: String
    let labelRect: CGRect?
    let equation: PitchEquation?
    let equationOrigin: CGPoint
    let sticker: String?
    let markers: [String]
    let task: TaskInfo?
    let collapsed: Bool
    let hasChildren: Bool
    let descendantCount: Int
    let callout: String?
    let hasNotes: Bool
    let hasLink: Bool
    let style: TopicStyle
}

struct PitchLine {
    let parent: UUID
    let child: UUID
    let path: Path
    let bounds: CGRect
    let color: Color
    let width: CGFloat
    let dashed: Bool
    let filled: Bool
    let arrow: Path?
    let title: String?
    let labelRect: CGRect?
}

/// A native scene retains decorations independently from parent–child edges.
/// Decorations must not disappear on a focus slide when their owner is active.
struct PitchDecoration {
    let owners: Set<UUID>
    let path: Path
    let bounds: CGRect
    let color: Color
    let width: CGFloat
    let fill: Color?
    let dash: [CGFloat]
    let title: String?
    let labelRect: CGRect?
    var labelFontSize: CGFloat = 12
    var labelFontWeight: Font.Weight = .medium
}

/// Bounded spatial index: huge edges stay in a separate list, and overview
/// uses a sequential scan rather than expanding a massive grid query.
struct PitchSpatialIndex {
    private struct Cell: Hashable { let x: Int; let y: Int }
    private let rects: [CGRect]
    private let cells: [Cell: [Int]]
    private let broad: [Int]
    private let cellSize: CGFloat = 320

    init(_ rects: [CGRect]) {
        self.rects = rects
        var cells: [Cell: [Int]] = [:], broad: [Int] = []
        let unit: CGFloat = 320
        for (index, rect) in rects.enumerated() {
            guard !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
                  rect.maxX.isFinite, rect.maxY.isFinite,
                  max(abs(rect.minX), abs(rect.maxX), abs(rect.minY), abs(rect.maxY)) < 1e11 else { continue }
            let x0 = Int(floor(rect.minX/unit)), x1 = Int(floor(rect.maxX/unit))
            let y0 = Int(floor(rect.minY/unit)), y1 = Int(floor(rect.maxY/unit))
            if x1-x0 > 16 || y1-y0 > 16 || (x1-x0+1)*(y1-y0+1) > 64 {
                broad.append(index)
            } else {
                for y in y0...y1 { for x in x0...x1 { cells[Cell(x:x,y:y), default:[]].append(index) } }
            }
        }
        self.cells = cells
        self.broad = broad
    }

    func visible(in rect: CGRect) -> [Int] {
        guard !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite,
              max(abs(rect.minX), abs(rect.maxX), abs(rect.minY), abs(rect.maxY)) < 1e11 else { return [] }
        let x0 = Int(floor(rect.minX/cellSize)), x1 = Int(floor(rect.maxX/cellSize))
        let y0 = Int(floor(rect.minY/cellSize)), y1 = Int(floor(rect.maxY/cellSize))
        if x1-x0 > 128 || y1-y0 > 128 || (x1-x0+1)*(y1-y0+1) > max(128,cells.count*2) {
            return rects.indices.filter { rects[$0].intersects(rect) }
        }
        var hits = Set<Int>()
        for y in y0...y1 {
            for x in x0...x1 {
                for index in cells[Cell(x:x,y:y)] ?? [] where rects[index].intersects(rect) { hits.insert(index) }
            }
        }
        for index in broad where rects[index].intersects(rect) { hits.insert(index) }
        return hits.sorted()
    }
}

struct PitchScene {
    let title: String
    let nodes: [PitchNode]
    let markerIDs: [String]
    let stickerIDs: [String]
    let lines: [PitchLine]
    let decorations: [PitchDecoration]
    let decorationEmphasisKeys: [PitchEmphasis.Element]
    let steps: [PitchStep]
    private let stepIndices: [UUID: Int]
    let background: Color
    let foreground: Color
    let bounds: CGRect
    let nodeIndex: PitchSpatialIndex
    let lineIndex: PitchSpatialIndex
    let decorationIndex: PitchSpatialIndex

    static func localizedSheetTitle(_ title: String, chinese: Bool) -> String {
        guard chinese else { return title }
        switch title {
        case "Mixed structures": return "混合结构"
        case "Welcome": return "欢迎"
        case "Main Map": return "主导图"
        default: return title
        }
    }

    init(sheet: Sheet, deckTheme: PitchDeckTheme? = nil, localizedChinese: Bool = false) {
        title = sheet.title
        let rawTheme = ThemePalette.lookup(sheet.theme)
        let bgTrimmed = sheet.options.background?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let hasCustomNonWhiteBG = bgTrimmed != nil && bgTrimmed != "" && bgTrimmed != "#FFFFFF" && bgTrimmed != "#FFF"
        let useDarkAdapted = (deckTheme?.isDark == true) && !rawTheme.isDark && !hasCustomNonWhiteBG
        let theme = useDarkAdapted ? rawTheme.darkAdapted() : rawTheme
        if deckTheme?.isDark == true && !hasCustomNonWhiteBG {
            background = deckTheme?.slideBackground ?? Self.parseColor(theme.canvas) ?? Color(red: 0.10, green: 0.11, blue: 0.14)
        } else {
            background = (hasCustomNonWhiteBG ? Self.parseColor(sheet.options.background) : nil)
                ?? Self.parseColor(theme.canvas)
                ?? deckTheme?.slideBackground
                ?? Color(nsColor: .windowBackgroundColor)
        }
        let layout = MindLayout.compute(sheet)
        let frames = layout.frames
        let palette = theme.branches.compactMap(Self.parseColor)
        let fallback = Color.accentColor
        let base = background
        let paper = NSColor(base).usingColorSpace(.sRGB)
        let dark = (deckTheme?.isDark == true && !hasCustomNonWhiteBG)
            || (paper.map { $0.redComponent*0.2126 + $0.greenComponent*0.7152 + $0.blueComponent*0.0722 < 0.4 } ?? theme.isDark)
        let rootColor = Self.parseColor(theme.root) ?? fallback
        let rootText = Self.parseColor(theme.rootText) ?? .white
        let topicText = Self.parseColor(theme.topicText) ?? Color(nsColor: .labelColor)
        foreground = topicText
        let solidMainTopics = theme.usesSolidMainTopics
        let rootFrame = frames[sheet.root.id] ?? CGRect(x: -90, y: -24, width: 180, height: 48)
        func countDescendants(_ topic: Topic) -> Int {
            var total = 0
            var pending = topic.children
            while let next = pending.popLast() {
                total += 1
                pending.append(contentsOf: next.children)
            }
            return total
        }
        var result: [PitchNode] = []
        var lookup: [UUID: PitchNode] = [:]
        var equationCache: [PitchEquationKey: PitchEquation] = [:]
        var topics: [(topic: Topic, depth: Int, branch: Int)] = []
        var stack: [(Topic, Int, Int, String)] = []
        for (index, floating) in sheet.floating.enumerated().reversed() {
            stack.append((floating, 0, index + 1, ""))
        }
        stack.append((sheet.root, 0, 0, ""))
        while let (topic, depth, branch, number) = stack.popLast() {
            guard let rect = frames[topic.id] ?? (topic.id == sheet.root.id ? rootFrame : nil),
                  rect.width.isFinite, rect.height.isFinite, rect.midX.isFinite, rect.midY.isFinite else { continue }
            let accent = palette.isEmpty ? fallback : palette[(sheet.options.rainbow ? branch : 0) % palette.count]
            let isRoot = topic.id == sheet.root.id
            let baseFill = Self.parseColor(topic.style.fill)
                ?? (isRoot ? rootColor : depth == 1 ? accent.opacity(solidMainTopics ? 1 : (dark ? 0.22 : 0.17)) : base)
            let fillOpacity = topic.style.fillOpacity.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } ?? 1
            let fill = baseFill.opacity(fillOpacity)
            let explicitBorder = Self.parseColor(topic.style.border)
            let border = explicitBorder ?? (isRoot ? baseFill : accent)
            // Node outlines follow Canvas's alpha hierarchy. Connectors keep
            // their original branch color, independent of the root's base fill.
            let outline = topic.style.border != nil ? border : Color(nsColor:
                NSColor(border).withAlphaComponent(isRoot ? 0.30 : depth == 1 ? 0.90 : 0.65))
            let connection = Self.parseColor(topic.style.branchColor) ?? explicitBorder ?? accent
            let rawShape = topic.style.shape.trimmingCharacters(in: .whitespacesAndNewlines)
            let shape: String
            if !rawShape.isEmpty && rawShape.lowercased() != "rounded" {
                shape = Self.canonicalShape(rawShape)
            } else if isRoot {
                shape = Self.canonicalShape(theme.rootShape)
            } else if depth == 1 {
                shape = Self.canonicalShape(theme.mainShape)
            } else {
                shape = Self.canonicalShape(theme.subtopicShape)
            }
            let plain = shape.contains("none") || shape.contains("underline") || shape == "bracket"
            let preferLightInk = (isRoot || (depth == 1 && solidMainTopics && topic.style.fill == nil)) && !plain
            let text = Self.parseColor(topic.style.textColor) ?? Self.automaticTextColor(
                preferLightInk ? rootText : topicText, on: plain ? base : fill, paper: base,
                adjust: topic.style.fill != nil || topic.style.fillOpacity != nil || sheet.options.background != nil || useDarkAdapted)
            // Pitch shares the editor's title metrics, including larger authored
            // type. Camera zoom provides emphasis without changing document styling.
            let requestedFont = topic.style.fontSize ?? (isRoot ? 22 : 15)
            let font = requestedFont.isFinite ? min(144, max(8, requestedFont)) : 15
            let imageRect = topic.imageDisplayRect(in: rect.insetBy(dx: 8, dy: 8))
            let equation = Self.makeEquation(topic, root: isRoot, cache: &equationCache)
            let paddingY: CGFloat = isRoot ? 14 : 9
            let labelHeight: CGFloat = topic.labels.isEmpty ? 0 : 19
            let equationOrigin = equation.map {
                CGPoint(x: rect.midX - $0.layout.size.width / 2,
                        y: rect.maxY - paddingY - labelHeight - $0.layout.size.height)
            } ?? .zero
            let paddingX: CGFloat = isRoot ? 24 : 15
            let labelRect: CGRect? = topic.labels.isEmpty ? nil
                : CGRect(x: rect.minX + paddingX, y: rect.maxY - paddingY - 16,
                         width: max(1, rect.width - paddingX * 2), height: 16)
            // Media, title, formula and labels occupy separate rows. All row
            // geometry and vector outlines are immutable during camera animation.
            var titleRect = rect.insetBy(dx: paddingX, dy: paddingY)
            titleRect.size.height -= labelHeight
            if let equation { titleRect.size.height -= equation.layout.size.height + 8 }
            if let imageSize = topic.imageDisplaySize {
                let rowHeight = imageSize.height + TopicMedia.imageSpacing
                titleRect.origin.y += rowHeight
                titleRect.size.height -= rowHeight
            }
            titleRect.size.height = max(0, titleRect.size.height)
            let displayTitle = number.isEmpty ? topic.title : number + "  " + topic.title
            let cleanSticker = topic.sticker?.trimmingCharacters(in: .whitespacesAndNewlines)
            let item = PitchNode(id: topic.id, title: displayTitle, rect: rect, depth: depth, isRoot: isRoot,
                                 fill: fill, border: border, outline: outline, connection: connection, text: text,
                                 fontSize: CGFloat(font),
                                 fontName: topic.style.fontName, shape: shape,
                                 outlinePath: Self.nodePath(shape, in: rect, depth: depth),
                                 isPlain: plain, isUnderline: shape.contains("underline"),
                                 borderWidth: CGFloat(topic.style.borderWidth ?? (depth <= 1 ? 1.2 : 0.8)),
                                 borderDash: Self.borderDash(topic.style.borderDash),
                                 image: topic.image.flatMap(NSImage.init(data:)), imageRect: imageRect,
                                 titleRect: titleRect, labelText: topic.labels.joined(separator: "  ·  "),
                                 labelRect: labelRect, equation: equation, equationOrigin: equationOrigin,
                                 sticker: (cleanSticker?.isEmpty == false) ? cleanSticker : nil,
                                 markers: topic.markers, task: topic.task, collapsed: topic.collapsed,
                                 hasChildren: !topic.children.isEmpty,
                                 descendantCount: topic.collapsed ? countDescendants(topic) : 0,
                                 callout: topic.callout,
                                 hasNotes: !topic.notes.isEmpty, hasLink: topic.link != nil, style: topic.style)
            result.append(item)
            lookup[topic.id] = item
            topics.append((topic, depth, branch))
            if !topic.collapsed {
                for (index, child) in topic.children.enumerated().reversed() {
                    let childNumber = sheet.options.numbering
                        ? (number.isEmpty ? String(index + 1) : number + "." + String(index + 1))
                        : ""
                    stack.append((child, depth + 1, depth == 0 ? index : branch, childNumber))
                }
            }
        }

        let geometry = StructureGeometry.compute(sheet, layout: layout)
        let annotations = AnnotationLayout.compute(sheet, layout: layout)
        let topicLookup = topics.reduce(into: [UUID: Topic]()) { $0[$1.topic.id] = $1.topic }
        var allBounds = rootFrame.union(annotations.bounds)
        for item in result { allBounds = allBounds.union(item.rect) }

        var connections: [PitchLine] = []
        var groupBounds: [UUID: CGRect] = [:]
        var calloutBounds: [UUID: CGRect] = [:]
        var groupAnnotationBounds: [UUID: CGRect] = [:]
        for edge in geometry.connections {
            guard let b = lookup[edge.child], lookup[edge.parent] != nil, edge.points.count >= 2 else { continue }
            let style = b.style
            let width = CGFloat(style.lineWidth.isFinite ? min(16, max(0.7,style.lineWidth)) : 2)
            // For non-cubic semantic paths the structural topology takes precedence
            // over a cosmetic line style. Tapering is supported on all paths.
            let cubic = edge.kind == .cubic && edge.points.count == 4
            let samples = Self.sample(edge.points, cubic: cubic)
            let path: Path
            if style.tapered {
                path = Self.tapered(samples, width: width)
            } else if cubic && !edge.isStructural && style.handDrawn {
                path = Self.handDrawn(samples)
            } else if cubic && !edge.isStructural && style.lineStyle.lowercased().contains("straight") {
                path = Self.path([edge.points[0],edge.points[3]])
            } else if cubic && !edge.isStructural && ["elbow","orthogonal","angle"].contains(where: { style.lineStyle.lowercased().contains($0) }) {
                let a = edge.points[0], z = edge.points[3]
                if abs(a.x-z.x) >= abs(a.y-z.y)*0.72 {
                    let x = (a.x+z.x)/2
                    path = Self.path([a,CGPoint(x:x,y:a.y),CGPoint(x:x,y:z.y),z])
                } else {
                    let y = (a.y+z.y)/2
                    path = Self.path([a,CGPoint(x:a.x,y:y),CGPoint(x:z.x,y:y),z])
                }
            } else {
                path = Path(edge.path)
            }
            let extent = path.boundingRect.insetBy(dx: -max(4,width), dy: -max(4,width))
            connections.append(PitchLine(parent: edge.parent, child: edge.child, path: path,
                                         bounds: extent, color: b.connection, width: width,
                                         dashed: style.lineStyle.lowercased().contains("dash"),
                                         filled: style.tapered, arrow: nil, title:nil,labelRect:nil))
            allBounds = allBounds.union(extent)
            groupBounds[edge.parent] = (groupBounds[edge.parent] ?? .null).union(extent)
        }

        var adornments: [PitchDecoration] = []
        // Render cells/headers, axes, ticks, braces and buses from the same Core
        // contract as MapCanvas and MindMapExport; no substitute Bézier branches.
        for d in geometry.decorations {
            let color = d.owner == sheet.root.id ? topicText : (lookup[d.owner]?.border ?? topicText)
            let path: Path
            let width: CGFloat
            let fill: Color?
            let opacity: Double
            switch d.kind {
            case .matrixCell:
                path = d.rect.map { Path($0) } ?? Path(d.path)
                width = 0.8; fill = color.opacity(dark ? 0.065 : 0.038); opacity = 0.24
            case .matrixHeader:
                path = d.rect.map { Path($0) } ?? Path(d.path)
                width = 0.8; fill = color.opacity(dark ? 0.18 : 0.10); opacity = 0.45
            case .spine:
                path = Self.path(d.points); width = 2.6; fill = nil; opacity = 0.90
            case .axis:
                path = Self.path(d.points); width = 2.6; fill = nil; opacity = 0.90
            case .tick:
                path = Self.path(d.points); width = 1.4; fill = nil; opacity = 0.72
            case .bracket:
                path = Self.path(d.points); width = 1.8; fill = nil; opacity = 0.72
            case .bus:
                path = Self.path(d.points); width = 1.8; fill = nil; opacity = 0.72
            @unknown default:
                path = Self.path(d.points); width = 1.6; fill = nil; opacity = 1
            }
            guard !path.isEmpty else { continue }
            var extent = path.boundingRect.insetBy(dx:-4,dy:-4)
            let labelRect: CGRect?
            if let title = d.title, !title.isEmpty {
                if let rect = d.rect {
                    labelRect = rect.insetBy(dx:4,dy:2)
                } else if let end = d.points.last {
                    labelRect = CGRect(x:end.x-70,y:end.y-22,width:140,height:20)
                } else { labelRect = nil }
            } else { labelRect = nil }
            if let labelRect { extent = extent.union(labelRect) }
            adornments.append(PitchDecoration(owners:[d.owner],path:path,bounds:extent,
                                              color:color.opacity(opacity),width:width,fill:fill,
                                              dash:[],title:d.title,labelRect:labelRect))
            allBounds = allBounds.union(extent)
            groupBounds[d.owner] = (groupBounds[d.owner] ?? .null).union(extent)
        }

        // Shared placements reserve readable annotation rows without moving topics.
        // Bubble tails and text metrics are cached with the scene, never during paint.
        for node in result {
            guard let callout = node.callout, let bubble = annotations.callouts[node.id] else { continue }
            let path = Self.calloutPath(body: bubble, topic: node.rect)
            let extent = path.boundingRect.union(bubble).insetBy(dx: -3, dy: -3)
            let inset = AnnotationLayout.calloutTextInset
            adornments.append(PitchDecoration(owners: [node.id], path: path, bounds: extent,
                                              color: node.border.opacity(0.7), width: 1, fill: base,
                                              dash: [], title: callout,
                                              labelRect: bubble.insetBy(dx: inset.width, dy: inset.height),
                                              labelFontSize: AnnotationLayout.calloutFontSize,
                                              labelFontWeight: .regular))
            allBounds = allBounds.union(extent)
            groupBounds[node.id] = (groupBounds[node.id] ?? .null).union(extent)
            calloutBounds[node.id] = extent
        }

        // Boundary/summary groups cover complete visible subtrees. Text rectangles
        // come exclusively from Core; missing entries must not resurrect hidden labels.
        func subtree(_ ids: [UUID]) -> (CGRect,Set<UUID>) {
            var pending = ids, seen = Set<UUID>(), rect = CGRect.null
            while let id = pending.popLast() {
                guard let node = lookup[id], seen.insert(id).inserted else { continue }
                rect = rect.union(node.rect)
                if let topic = topicLookup[id], !topic.collapsed { pending.append(contentsOf:topic.children.map(\.id)) }
            }
            return (rect,seen)
        }
        for boundary in sheet.boundaries {
            let (box, owners) = subtree(boundary.topics)
            guard !box.isNull else { continue }
            let rect = box.insetBy(dx:-14,dy:-14)
            let label = annotations.boundaryLabels[boundary.id]
            let extent = (label.map { rect.union($0) } ?? rect).insetBy(dx:-3,dy:-3)
            let color = Self.parseColor("#8490A9") ?? topicText
            let dash: [CGFloat]
            switch boundary.lineStyle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "solid": dash = []
            case "dotted": dash = [1, 4]
            default: dash = [6, 4]
            }
            adornments.append(PitchDecoration(owners:owners,path:Path(roundedRect:rect,cornerRadius:14),
                                              bounds:extent,color:color.opacity(0.85),
                                              width:1.5,fill:color.opacity(0.08),dash:dash,
                                              title:boundary.title,labelRect:label,
                                              labelFontSize:AnnotationLayout.boundaryFontSize))
            allBounds = allBounds.union(extent)
            for owner in owners {
                groupAnnotationBounds[owner] = (groupAnnotationBounds[owner] ?? .null).union(extent)
            }
        }
        for summary in sheet.summaries {
            let (box,owners) = subtree(summary.topics)
            guard !box.isNull else { continue }
            let left = box.midX < rootFrame.midX
            let sign: CGFloat = left ? -1 : 1
            let x = (left ? box.minX : box.maxX)+15*sign, outer = x+12*sign
            let top = box.minY, bottom = box.maxY, y = box.midY
            let tip = CGPoint(x:outer+12*sign,y:y)
            var brace = Path()
            brace.move(to:CGPoint(x:x,y:top))
            brace.addQuadCurve(to:CGPoint(x:outer,y:top+10),control:CGPoint(x:outer,y:top))
            brace.addLine(to:CGPoint(x:outer,y:y-8))
            brace.addQuadCurve(to:tip,control:CGPoint(x:outer,y:y))
            brace.addQuadCurve(to:CGPoint(x:outer,y:y+8),control:CGPoint(x:outer,y:y))
            brace.addLine(to:CGPoint(x:outer,y:bottom-10))
            brace.addQuadCurve(to:CGPoint(x:x,y:bottom),control:CGPoint(x:outer,y:bottom))
            let rawLabel = annotations.summaryLabels[summary.id]
            let label = rawLabel.map { rect -> CGRect in
                let gap: CGFloat = 8
                if sign > 0 && rect.minX < tip.x + gap {
                    return rect.offsetBy(dx: (tip.x + gap) - rect.minX, dy: 0)
                } else if sign < 0 && rect.maxX > tip.x - gap {
                    return rect.offsetBy(dx: (tip.x - gap) - rect.maxX, dy: 0)
                }
                return rect
            }
            if let label {
                let end = Self.nearestPoint(in: label.insetBy(dx: -3, dy: 0), to: tip)
                if hypot(end.x - tip.x, end.y - tip.y) > 2 {
                    brace.move(to: tip)
                    brace.addLine(to: CGPoint(x: end.x - 2 * sign, y: end.y))
                }
            }
            var extent = brace.boundingRect
            if let label { extent = extent.union(label) }
            extent = extent.insetBy(dx:-3,dy:-3)
            adornments.append(PitchDecoration(owners:owners,path:brace,bounds:extent,
                                              color:topicText.opacity(0.75),width:1.7,fill:nil,dash:[],
                                              title:summary.title,labelRect:label,
                                              labelFontSize:AnnotationLayout.summaryFontSize))
            allBounds = allBounds.union(extent)
            for owner in owners {
                groupAnnotationBounds[owner] = (groupAnnotationBounds[owner] ?? .null).union(extent)
            }
        }
        let relationshipNodeIndex = PitchSpatialIndex(result.map(\.rect))
        let occupied = result.map(\.rect) + Array(annotations.callouts.values)
            + Array(annotations.boundaryLabels.values) + Array(annotations.summaryLabels.values)
        let labelIndex = PitchSpatialIndex(occupied)
        var occupiedBounds = result.reduce(annotations.bounds) { $0.union($1.rect) }
        var placedRelationshipLabels: [CGRect] = []
        func clearLabel(_ rect: CGRect) -> Bool {
            let padded = rect.insetBy(dx:-5,dy:-4)
            return labelIndex.visible(in:padded).isEmpty
                && !placedRelationshipLabels.contains { $0.intersects(padded) }
        }
        func placeRelationshipLabel(_ size: CGSize, on points: [CGPoint]) -> CGRect? {
            let samples = Self.sample(points,cubic:true)
            guard samples.count > 21 else { return nil }
            let candidates = [12,9,15,6,18,3,21]
            let dy = size.height+8, dx = size.width/2+12
            let offsets = [CGPoint.zero, CGPoint(x:0,y:-dy), CGPoint(x:0,y:dy),
                           CGPoint(x:-dx,y:0), CGPoint(x:dx,y:0),
                           CGPoint(x:0,y:-dy*2), CGPoint(x:0,y:dy*2)]
            // Prefer another clear position on the curve before shifting away.
            for offset in offsets {
                for i in candidates {
                    let point = samples[i]
                    let rect = CGRect(x:point.x-size.width/2+offset.x,y:point.y-size.height/2+offset.y,
                                      width:size.width,height:size.height)
                    if clearLabel(rect) { return rect }
                }
            }
            let mid = samples[12]
            let preferred = CGRect(x:mid.x-size.width/2,y:mid.y-size.height/2,
                                   width:size.width,height:size.height)
            let outer = [
                CGRect(x:occupiedBounds.maxX+12,y:preferred.minY,width:size.width,height:size.height),
                CGRect(x:occupiedBounds.minX-size.width-12,y:preferred.minY,width:size.width,height:size.height),
                CGRect(x:preferred.minX,y:occupiedBounds.minY-size.height-12,width:size.width,height:size.height),
                CGRect(x:preferred.minX,y:occupiedBounds.maxY+12,width:size.width,height:size.height)
            ]
            var best: CGRect?, distance = CGFloat.infinity
            for rect in outer where clearLabel(rect) {
                let next = hypot(rect.midX-mid.x,rect.midY-mid.y)
                if next < distance { best = rect; distance = next }
            }
            return best
        }
        for relation in sheet.relationships {
            guard let a = lookup[relation.source], let b = lookup[relation.target] else { continue }
            let text = NSAttributedString(string:relation.title,
                                          attributes:[.font:NSFont.systemFont(ofSize:12,weight:.medium)])
            let measured = text.boundingRect(with:CGSize(width:216,height:CGFloat.greatestFiniteMagnitude),
                                             options:[.usesLineFragmentOrigin,.usesFontLeading])
            let labelSize = CGSize(width:min(230,max(52,ceil(measured.width)+14)),
                                   height:max(24,ceil(measured.height)+10))
            var points = Self.relationshipPoints(from:a.rect,to:b.rect) { candidate in
                let samples = Self.sample(candidate,cubic:true)
                let bounds = Self.path(candidate,cubic:true).boundingRect.insetBy(dx:-5,dy:-5)
                var score = 0
                for index in relationshipNodeIndex.visible(in:bounds) {
                    let node = result[index]
                    guard node.id != a.id, node.id != b.id else { continue }
                    let rect = node.rect.insetBy(dx:-5,dy:-5)
                    score += samples.dropFirst().dropLast().filter { rect.contains($0) }.count*2
                }
                if !relation.title.isEmpty {
                    let mid = samples[12]
                    let label = CGRect(x:mid.x-labelSize.width/2,y:mid.y-labelSize.height/2,
                                       width:labelSize.width,height:labelSize.height)
                    let padded = label.insetBy(dx:-5,dy:-4)
                    let prior = placedRelationshipLabels.reduce(0) { $0 + ($1.intersects(padded) ? 1 : 0) }
                    score += (labelIndex.visible(in:padded).count+prior)*15
                }
                return score
            }
            guard points.count == 4 else { continue }
            // Match Canvas/Export: select automatic anchors, then retain each
            // authored control independently without changing its coordinates.
            if let p = relation.control1, p.x.isFinite, p.y.isFinite { points[1] = p }
            if let p = relation.control2, p.x.isFinite, p.y.isFinite { points[2] = p }
            let path = Self.path(points,cubic:true)
            let tip = points[3], c = points[2], angle = atan2(tip.y-c.y,tip.x-c.x)
            let arrow = Self.path([CGPoint(x:tip.x-9*cos(angle-0.48),y:tip.y-9*sin(angle-0.48)),
                                   tip,CGPoint(x:tip.x-9*cos(angle+0.48),y:tip.y-9*sin(angle+0.48))])
            let label = relation.title.isEmpty ? nil : placeRelationshipLabel(labelSize,on:points)
            var extent = path.boundingRect.union(arrow.boundingRect).insetBy(dx:-5,dy:-5)
            if let label {
                extent = extent.union(label)
                placedRelationshipLabels.append(label)
                occupiedBounds = occupiedBounds.union(label)
            }
            connections.append(PitchLine(parent:a.id,child:b.id,path:path,bounds:extent,
                                         color:Self.parseColor("#A281C8") ?? topicText,width:1.8,dashed:true,
                                         filled:false,arrow:arrow,title:relation.title,labelRect:label))
            allBounds = allBounds.union(extent)
        }

        func makeSlideItems(for topic: Topic) -> [PitchSlideItem] {
            topic.children.map { child in
                let childNode = lookup[child.id]
                let subitems = child.children.prefix(4).map { $0.displayTitle.isEmpty ? "Untitled" : $0.displayTitle }
                let rawSubitems = child.children.prefix(4).map { $0.title.isEmpty ? "Untitled" : $0.title }
                return PitchSlideItem(
                    id: child.id,
                    title: child.displayTitle.isEmpty ? "Untitled" : child.displayTitle,
                    rawTitle: child.title.isEmpty ? "Untitled" : child.title,
                    subitems: subitems,
                    rawSubitems: rawSubitems,
                    markers: child.markers,
                    labels: child.labels,
                    hasTask: child.task != nil,
                    taskProgress: child.derivedTaskProgress ?? child.task?.progress,
                    image: childNode?.image,
                    notes: child.notes
                )
            }
        }

        func recommendedSlideLayout(for topic: Topic, items: [PitchSlideItem], heroImage: NSImage?, isCover: Bool) -> PitchSlideLayout {
            if isCover { return .auto }
            if heroImage != nil { return .splitImage }
            if items.count >= 2 && items.count <= 6 {
                let branchesWithSubs = items.filter { !$0.subitems.isEmpty }.count
                if branchesWithSubs >= 2 || (items.count >= 3 && items.allSatisfy { $0.title.count <= 48 }) {
                    return .cardGrid
                }
            }
            return .bulletList
        }

        let displaySheetTitle = Self.localizedSheetTitle(sheet.title, chinese: localizedChinese)
        let rootSlideItems = makeSlideItems(for: sheet.root)
        let rootHeroImage = lookup[sheet.root.id]?.image ?? rootSlideItems.compactMap(\.image).first
        let rootSubtitle: String = {
            let countLabel = localizedChinese
                ? "\(topics.count) 个主题"
                : "\(topics.count) topic\(topics.count == 1 ? "" : "s")"
            let parts = [
                displaySheetTitle.isEmpty ? nil : displaySheetTitle,
                countLabel
            ].compactMap { $0 }
            return parts.joined(separator: "  ·  ")
        }()

        var stageSteps: [PitchStep] = [
            PitchStep(
                id: sheet.root.id,
                title: sheet.root.displayTitle,
                rawTitle: sheet.root.title,
                notes: sheet.root.notes,
                depth: 0,
                bounds: allBounds,
                focusBounds: rootFrame.union(calloutBounds[sheet.root.id] ?? .null),
                visibleIDs: nil,
                isCover: true,
                sheetTitle: displaySheetTitle,
                subtitle: rootSubtitle,
                children: rootSlideItems,
                labels: sheet.root.labels,
                markers: sheet.root.markers,
                image: rootHeroImage,
                accentColor: lookup[sheet.root.id]?.border ?? rootColor,
                recommendedLayout: .auto
            )
        ]
        for (topic, depth, _) in topics where topic.id != sheet.root.id {
            guard let item = lookup[topic.id] else { continue }
            var extent = item.rect.union(groupBounds[topic.id] ?? .null)
                .union(groupAnnotationBounds[topic.id] ?? .null)
            var visible: Set<UUID> = [topic.id]
            if !topic.collapsed {
                for child in topic.children {
                    if let node = lookup[child.id] {
                        visible.insert(child.id)
                        extent = extent.union(node.rect).union(calloutBounds[child.id] ?? .null)
                            .union(groupAnnotationBounds[child.id] ?? .null)
                    }
                }
            }
            let focusBounds = item.rect.union(calloutBounds[topic.id] ?? .null)
            let slideItems = makeSlideItems(for: topic)
            let heroImage = item.image ?? slideItems.compactMap(\.image).first
            let subtitle = topic.labels.isEmpty
                ? (topic.children.isEmpty ? displaySheetTitle : (localizedChinese ? "\(topic.children.count) 个要点" : "\(topic.children.count) key point\(topic.children.count == 1 ? "" : "s")"))
                : topic.labels.joined(separator: "  ·  ")
            stageSteps.append(PitchStep(
                id: topic.id,
                title: topic.displayTitle,
                rawTitle: topic.title,
                notes: topic.notes,
                depth: depth,
                bounds: extent,
                focusBounds: focusBounds,
                visibleIDs: visible,
                isCover: false,
                sheetTitle: displaySheetTitle,
                subtitle: subtitle,
                children: slideItems,
                labels: topic.labels,
                markers: topic.markers,
                image: heroImage,
                accentColor: item.connection,
                recommendedLayout: recommendedSlideLayout(for: topic, items: slideItems, heroImage: heroImage, isCover: false)
            ))
        }
        nodes = result
        markerIDs = Array(Set(result.flatMap(\.markers))).sorted()
        stickerIDs = Array(Set(result.compactMap(\.sticker))).sorted()
        lines = connections
        decorations = adornments
        decorationEmphasisKeys = adornments.map { .decoration(.init($0.owners)) }
        steps = stageSteps
        var indices: [UUID: Int] = [:]
        indices.reserveCapacity(stageSteps.count)
        for (index, step) in stageSteps.enumerated() where indices[step.id] == nil {
            indices[step.id] = index
        }
        stepIndices = indices
        bounds = allBounds
        nodeIndex = PitchSpatialIndex(result.map { $0.rect.insetBy(dx:-16,dy:-16) })
        lineIndex = PitchSpatialIndex(connections.map(\.bounds))
        decorationIndex = PitchSpatialIndex(adornments.map(\.bounds))
    }

    /// Immutable topic geometry is created once per scene, never per camera frame.
    private static func nodePath(_ name: String, in rect: CGRect, depth: Int) -> Path {
        if name.contains("underline") {
            var underline = Path()
            underline.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            underline.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            return underline
        }
        let shape: Path
        switch name {
        case "ellipse", "oval", "circle": shape = Path(ellipseIn: rect)
        case "rect", "rectangle", "square": shape = Path(rect)
        case "pill", "capsule": shape = Path(roundedRect:rect,cornerRadius:rect.height/2)
        case "diamond", "rhombus":
            var diamond = Path()
            diamond.move(to: CGPoint(x: rect.midX, y: rect.minY))
            diamond.addLine(to:CGPoint(x:rect.maxX,y:rect.midY))
            diamond.addLine(to:CGPoint(x:rect.midX,y:rect.maxY))
            diamond.addLine(to:CGPoint(x:rect.minX,y:rect.midY))
            diamond.closeSubpath()
            shape = diamond
        case "parallelogram", "hexagon":
            let r = rect
            let cut = min(r.width * 0.18, r.height * 0.45)
            let points: [CGPoint] = name == "hexagon"
                ? [CGPoint(x:r.minX+cut,y:r.minY), CGPoint(x:r.maxX-cut,y:r.minY),
                   CGPoint(x:r.maxX,y:r.midY), CGPoint(x:r.maxX-cut,y:r.maxY),
                   CGPoint(x:r.minX+cut,y:r.maxY), CGPoint(x:r.minX,y:r.midY)]
                : [CGPoint(x:r.minX+cut,y:r.minY), CGPoint(x:r.maxX,y:r.minY),
                   CGPoint(x:r.maxX-cut,y:r.maxY), CGPoint(x:r.minX,y:r.maxY)]
            var polygon = Path()
            polygon.addLines(points)
            polygon.closeSubpath()
            shape = polygon
        case "bracket":
            let r = rect
            let cut = min(9, r.width * 0.15)
            var bracket = Path()
            bracket.addLines([CGPoint(x:r.minX+cut,y:r.minY),CGPoint(x:r.minX,y:r.minY),
                              CGPoint(x:r.minX,y:r.maxY),CGPoint(x:r.minX+cut,y:r.maxY)])
            bracket.move(to:CGPoint(x:r.maxX-cut,y:r.minY))
            bracket.addLines([CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX,y:r.maxY),
                              CGPoint(x:r.maxX-cut,y:r.maxY)])
            shape = bracket
        case "callout":
            let r = rect
            let tail = min(9,r.height * 0.24)
            let box = CGRect(x:r.minX,y:r.minY,width:r.width,height:r.height-tail)
            var callout = Path(roundedRect:box,cornerRadius:min(7,r.height*0.18))
            let x = r.minX+min(18,r.width*0.28)
            callout.addLines([CGPoint(x:x,y:box.maxY),CGPoint(x:x,y:r.maxY),
                              CGPoint(x:x+tail*1.5,y:box.maxY)])
            callout.closeSubpath()
            shape = callout
        case "cloud":
            let r = rect
            func point(_ x: CGFloat,_ y: CGFloat) -> CGPoint {
                CGPoint(x:r.minX+x*r.width,y:r.minY+y*r.height)
            }
            var cloud = Path()
            cloud.move(to:point(0.09,0.68))
            cloud.addCurve(to:point(0.15,0.21),control1:point(-0.02,0.68),control2:point(-0.02,0.21))
            cloud.addCurve(to:point(0.38,0.12),control1:point(0.13,-0.01),control2:point(0.31,-0.03))
            cloud.addCurve(to:point(0.65,0.12),control1:point(0.43,-0.02),control2:point(0.58,-0.03))
            cloud.addCurve(to:point(0.87,0.21),control1:point(0.72,-0.03),control2:point(0.89,0.01))
            cloud.addCurve(to:point(0.92,0.69),control1:point(1.04,0.20),control2:point(1.03,0.62))
            cloud.addCurve(to:point(0.68,0.89),control1:point(0.96,0.91),control2:point(0.78,1.01))
            cloud.addCurve(to:point(0.40,0.89),control1:point(0.62,1.03),control2:point(0.45,1.02))
            cloud.addCurve(to:point(0.09,0.68),control1:point(0.31,1.02),control2:point(0.09,0.98))
            cloud.closeSubpath()
            shape = cloud
        default:
            shape = Path(roundedRect: rect,
                         cornerRadius: min(rect.height / 2, depth <= 1 ? 12 : 7))
        }
        return shape
    }

    private static func borderDash(_ value: String?) -> [CGFloat] {
        switch value?.lowercased() {
        case "dashed": [5, 3]
        case "dotted": [1, 3]
        default: []
        }
    }

    func index(of topicID: UUID) -> Int? { stepIndices[topicID] }

    private static func makeEquation(_ topic: Topic, root: Bool,
                                     cache: inout [PitchEquationKey: PitchEquation]) -> PitchEquation? {
        guard let source = topic.equation,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Match MindLayout's metrics, independently of the smaller title font.
        let requested = topic.style.fontSize ?? (root ? 22 : 15)
        let fontSize = CGFloat(requested.isFinite ? min(144, max(8, requested)) : 15)
        let key = PitchEquationKey(source: source, fontSize: fontSize)
        let equation: PitchEquation
        if let cached = cache[key] {
            equation = cached
        } else {
            let layout = MathTypesetter.layout(source, fontSize: fontSize)
            equation = PitchEquation(layout: layout, path: Path(MathTypesetter.path(layout)), fontSize: fontSize)
            cache[key] = equation
        }
        return equation.layout.isEmpty ? nil : equation
    }

    private static func nearestPoint(in rect: CGRect, to point: CGPoint) -> CGPoint {
        CGPoint(x: min(rect.maxX, max(rect.minX, point.x)),
                y: min(rect.maxY, max(rect.minY, point.y)))
    }

    private static func calloutPath(body: CGRect, topic: CGRect) -> Path {
        let center = CGPoint(x: body.midX, y: body.midY)
        let tip = nearestPoint(in: topic, to: center)
        let horizontalGap = max(topic.minX-body.maxX, body.minX-topic.maxX)
        let verticalGap = max(topic.minY-body.maxY, body.minY-topic.maxY)
        let horizontal = horizontalGap > 0 && (verticalGap <= 0 || horizontalGap > verticalGap)
        let width = horizontal ? body.height : body.width
        let height = horizontal ? body.width : body.height
        // Build one rounded outline with its tail on the bottom, then rotate it
        // onto the body edge facing the owning topic. Text stays in world space.
        let transform: CGAffineTransform
        if horizontal {
            transform = topic.midX >= body.midX
                ? CGAffineTransform(a:0,b:-1,c:1,d:0,tx:body.minX,ty:body.maxY)
                : CGAffineTransform(a:0,b:1,c:-1,d:0,tx:body.maxX,ty:body.minY)
        } else {
            transform = topic.midY >= body.midY
                ? CGAffineTransform(translationX:body.minX,y:body.minY)
                : CGAffineTransform(a:-1,b:0,c:0,d:-1,tx:body.maxX,ty:body.maxY)
        }
        let end = tip.applying(transform.inverted())
        let radius = min(7, min(width,height)/2)
        let half = min(6, max(0,(width-radius*2)/2))
        let anchor = min(width-radius-half, max(radius+half,end.x))
        var outline = Path()
        outline.move(to:CGPoint(x:radius,y:0))
        outline.addLine(to:CGPoint(x:width-radius,y:0))
        outline.addQuadCurve(to:CGPoint(x:width,y:radius),control:CGPoint(x:width,y:0))
        outline.addLine(to:CGPoint(x:width,y:height-radius))
        outline.addQuadCurve(to:CGPoint(x:width-radius,y:height),control:CGPoint(x:width,y:height))
        outline.addLine(to:CGPoint(x:anchor+half,y:height))
        outline.addLine(to:end)
        outline.addLine(to:CGPoint(x:anchor-half,y:height))
        outline.addLine(to:CGPoint(x:radius,y:height))
        outline.addQuadCurve(to:CGPoint(x:0,y:height-radius),control:CGPoint(x:0,y:height))
        outline.addLine(to:CGPoint(x:0,y:radius))
        outline.addQuadCurve(to:CGPoint(x:radius,y:0),control:.zero)
        outline.closeSubpath()
        return outline.applying(transform)
    }

    private static func path(_ points: [CGPoint], cubic: Bool = false) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        p.move(to:first)
        if cubic && points.count == 4 {
            p.addCurve(to:points[3],control1:points[1],control2:points[2])
        } else if points.count > 1 {
            for point in points.dropFirst() { p.addLine(to:point) }
        }
        return p
    }

    private static func sample(_ points: [CGPoint], cubic: Bool) -> [CGPoint] {
        guard cubic, points.count == 4 else { return points }
        let a = points[0], b = points[1], c = points[2], d = points[3]
        return (0...24).map { i in
            let t = CGFloat(i)/24, u = 1-t
            return CGPoint(x:u*u*u*a.x+3*u*u*t*b.x+3*u*t*t*c.x+t*t*t*d.x,
                           y:u*u*u*a.y+3*u*u*t*b.y+3*u*t*t*c.y+t*t*t*d.y)
        }
    }

    private static func handDrawn(_ points: [CGPoint]) -> Path {
        let samples = points.enumerated().map { index,point in
            let t = CGFloat(index)/CGFloat(max(1,points.count-1))
            return CGPoint(x:point.x,y:point.y+sin(t*16 * .pi)*sin(t * .pi)*0.9)
        }
        return path(samples)
    }

    private static func tapered(_ points: [CGPoint], width: CGFloat) -> Path {
        guard points.count >= 2 else { return path(points) }
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in points.indices {
            let p = points[i], a = points[max(0,i-1)], b = points[min(points.count-1,i+1)]
            let dx = b.x-a.x, dy = b.y-a.y, length = max(0.001,hypot(dx,dy))
            let t = CGFloat(i)/CGFloat(points.count-1)
            let half = width*(2-1.35*t)/2
            left.append(CGPoint(x:p.x-dy/length*half,y:p.y+dx/length*half))
            right.append(CGPoint(x:p.x+dy/length*half,y:p.y-dx/length*half))
        }
        var p = path(left+right.reversed())
        p.closeSubpath()
        return p
    }

    private static func relationshipPoints(from parent: CGRect, to child: CGRect,
                                           penalty: ([CGPoint]) -> Int) -> [CGPoint] {
        let vertical = abs(parent.midY-child.midY) >= abs(parent.midX-child.midX)
        let length = hypot(parent.midX-child.midX,parent.midY-child.midY)
        let reach = max(36,min(140,length*0.42))
        var alternatives: [[CGPoint]] = []
        for multiplier: CGFloat in [1,1.45,2] {
            for sign: CGFloat in [-1,1] {
                let offset = reach*multiplier
                if vertical {
                    let a = CGPoint(x:sign > 0 ? parent.maxX : parent.minX,y:parent.midY)
                    let b = CGPoint(x:sign > 0 ? child.maxX : child.minX,y:child.midY)
                    let edge = sign > 0 ? max(a.x,b.x)+offset : min(a.x,b.x)-offset
                    alternatives.append([a,CGPoint(x:edge,y:a.y),CGPoint(x:edge,y:b.y),b])
                } else {
                    let a = CGPoint(x:parent.midX,y:sign > 0 ? parent.maxY : parent.minY)
                    let b = CGPoint(x:child.midX,y:sign > 0 ? child.maxY : child.minY)
                    let edge = sign > 0 ? max(a.y,b.y)+offset : min(a.y,b.y)-offset
                    alternatives.append([a,CGPoint(x:a.x,y:edge),CGPoint(x:b.x,y:edge),b])
                }
            }
        }
        guard var best = alternatives.first else { return [] }
        var score = penalty(best)
        for candidate in alternatives.dropFirst() {
            let next = penalty(candidate)
            if next < score { best = candidate; score = next }
        }
        return best
    }

    private static func canonicalShape(_ value: String) -> String {
        switch value.lowercased() {
        case "plain", "text": return "none"
        case "line": return "underline"
        default: return value.lowercased()
        }
    }

    /// Resolve automatic ink once when the immutable scene changes. The
    /// composited surface includes both an RGBA fill and its fillOpacity.
    private static func automaticTextColor(_ preferred: Color, on fill: Color,
                                           paper: Color, adjust: Bool) -> Color {
        guard adjust,
              let surface = NSColor(fill).usingColorSpace(.sRGB),
              let background = NSColor(paper).usingColorSpace(.sRGB),
              let foreground = NSColor(preferred).usingColorSpace(.sRGB) else { return preferred }
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func luminance(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGFloat {
            0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let alpha = surface.alphaComponent
        let surfaceLight = luminance(
            surface.redComponent * alpha + background.redComponent * (1 - alpha),
            surface.greenComponent * alpha + background.greenComponent * (1 - alpha),
            surface.blueComponent * alpha + background.blueComponent * (1 - alpha))
        let textLight = luminance(foreground.redComponent, foreground.greenComponent, foreground.blueComponent)
        guard (max(surfaceLight, textLight) + 0.05) / (min(surfaceLight, textLight) + 0.05) < 4.5 else {
            return preferred
        }
        let dark = parseColor("#172033") ?? .black
        return (surfaceLight + 0.05) / 0.05 >= 1.05 / (surfaceLight + 0.05) ? dark : .white
    }

    private static func parseColor(_ value: String?) -> Color? {
        guard let value else { return nil }
        var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 || hex.count == 4 {
            hex = hex.map { String(repeating: String($0), count: 2) }.joined()
        }
        guard hex.count == 6 || hex.count == 8, let n = UInt64(hex, radix: 16) else { return nil }
        let rgb = hex.count == 8 ? n >> 8 : n
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255,
                     opacity: hex.count == 8 ? Double(n & 255) / 255 : 1)
    }
}
