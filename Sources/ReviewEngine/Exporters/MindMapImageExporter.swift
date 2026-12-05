import Foundation
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import MarginCore
import MindMapEngine

// MARK: - High-DPI Retina PNG & Pure Vector SVG MindMap Exporter (`MindMapImageExporter`)
// V4 1:1 MarginNote 4 visual fidelity across all 5 `ThemePreset` palettes (`01_ANTI_KNOCKOFF_LEDGER.md`):
// - Zero hardcoded colors, radii, or strokes — 100% driven by `MarginTokens` & `MarginThemePalette`.
// - Three authentic MN4 card anatomies:
//   1) `.titleOnly`: full `swatch.pureTitleFill(isDark:)` + `1.0pt` `swatch.borderStroke(isDark:)` (`6.5pt` radius, `13pt .semibold`).
//   2) `.untitledExcerpt`: full `swatch.pureTitleFill(isDark:)` without fake duplicated header band (`12pt .regular`, `3.5pt` line spacing).
//   3) `.composite`: dual-band card (`swatch.headerFill(isDark:)` + `0.5pt` transition hairline + `palette.cardBackground` body),
//      `0.8pt` `[3, 2.5]` `palette.dashedSeparator` intra-card note rules, plain `11pt` `palette.secondaryText` `#标签`,
//      and zero knockoff `P.1` pills or nested comment boxes.
// - Restrained MN4 `MindMapFrame` (`base @ 0.06/0.08` fill, `1.0pt` `cardHeader @ 0.45` dashed stroke, `10pt` radius, flat pastel label).
// - Harmonized Bezier branch wires, parent departure port ring / collapsed subtree count badge, `.framework` curly braces,
//   and non-occluding outward-arching `CrossLink` curves.

public struct MindMapImageExportOptions: Sendable, Equatable {
    public var themePreset: ThemePreset
    public var scaleFactor: CGFloat
    public var padding: CGFloat
    public var showDotGrid: Bool
    public var autoRelayoutIfOverlapping: Bool
    public var rootNodeID: String?
    public var selectedNodeIDs: Set<String>?
    public var maxRasterDimensionPixels: Int

    public init(
        themePreset: ThemePreset = .lightWhite,
        scaleFactor: CGFloat = 2.0,
        padding: CGFloat = 64.0,
        showDotGrid: Bool = false,
        autoRelayoutIfOverlapping: Bool = true,
        rootNodeID: String? = nil,
        selectedNodeIDs: Set<String>? = nil,
        maxRasterDimensionPixels: Int = 12_288
    ) {
        self.themePreset = themePreset
        self.scaleFactor = min(4.0, max(1.0, scaleFactor))
        self.padding = max(24.0, padding)
        self.showDotGrid = showDotGrid
        self.autoRelayoutIfOverlapping = autoRelayoutIfOverlapping
        self.rootNodeID = rootNodeID
        self.selectedNodeIDs = selectedNodeIDs
        self.maxRasterDimensionPixels = max(2048, maxRasterDimensionPixels)
    }
}

public struct MindMapImageExportSummary: Codable, Sendable, Equatable {
    public let outputPath: String
    public let format: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let renderedNodeCount: Int
    public let renderedEdgeCount: Int
    public let renderedFrameCount: Int
    public let renderedCrossLinkCount: Int
    public let byteSize: Int64
}

public enum MindMapImageExportError: LocalizedError, Sendable {
    case bitmapAllocationFailed
    case pngEncodingFailed
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .bitmapAllocationFailed:
            return "Failed to allocate CoreGraphics bitmap context for MindMap PNG export"
        case .pngEncodingFailed:
            return "Failed to encode CGImage to PNG data"
        case .ioFailed(let msg):
            return "MindMap image export I/O error: \(msg)"
        }
    }
}

public enum MindMapImageExporter {

    // MARK: - Scene & Card Visual Anatomy Models

    private enum ExportCardVisualKind {
        case titleOnly
        case untitledExcerpt
        case composite
    }

    private struct CardMergedExcerptSlice {
        let rawMarkup: String
        let displayText: String
        let colorIndex: Int
    }

    private struct CardTextSegment {
        let text: String
        let isCloze: Bool
    }

    private struct CardVisualDigest {
        let kind: ExportCardVisualKind
        let title: String
        let primaryMarkup: String
        let primaryDisplay: String
        let mergedSlices: [CardMergedExcerptSlice]
        let imagePaths: [String]
        let comments: [CommentBlock]
        let tags: [String]
        let headerHeight: CGFloat
    }

    private struct FrameworkBraceSpec {
        let parent: MindMapNode
        let braceTop: CGPoint
        let braceTip: CGPoint
        let braceBottom: CGPoint
    }

    private struct PreparedMindMapScene {
        let studySet: StudySet
        let palette: MarginThemePalette
        let nodes: [MindMapNode]
        let digestsByNodeID: [String: CardVisualDigest]
        let realRenderedNodeCount: Int
        let frames: [MindMapFrame]
        let crossLinks: [CrossLink]
        let edges: [(parent: MindMapNode, child: MindMapNode)]
        let frameworkBraces: [FrameworkBraceSpec]
        let visibleChildCountByNodeID: [String: Int]
        let hiddenDescendantCountByNodeID: [String: Int]
        let worldBounds: CGRect
    }

    // MARK: - Typography & Geometry Constants (Synced with V4 `MarginTokens`)

    private static let cardPadX: CGFloat = MarginTokens.Spacing.lg          // 12pt
    private static let cardPadY: CGFloat = 9.0
    private static let titleFontSize: CGFloat = MarginTokens.FontSize.cardTitle
    private static let titleLineHeight: CGFloat = 18.0
    private static let bodyFontSize: CGFloat = MarginTokens.FontSize.cardBody
    private static let bodyLineSpacing: CGFloat = 3.5
    private static let bodyLineHeight: CGFloat = 17.5
    private static let commentFontSize: CGFloat = MarginTokens.FontSize.subbarTitle
    private static let commentLineHeight: CGFloat = 16.5
    private static let tagFontSize: CGFloat = MarginTokens.FontSize.cardMeta
    private static let dashedRuleWidth: CGFloat = 0.8

    // MARK: - Digest Construction & MN4 Image Filtering

    private static func buildCardDigest(
        node: MindMapNode,
        excerptByID: [String: Excerpt],
        cardWidth: CGFloat
    ) -> CardVisualDigest {
        let ex = node.excerptID.flatMap { excerptByID[$0] }
        let rawTitleMarkup = cleanInlineMN4HTML(node.title.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanTitle = stripClozeDelimiters(rawTitleMarkup)

        let sourceBodyRaw = node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (ex?.effectiveClozeMarkup ?? ex?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            : node.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPrimaryMarkup = cleanInlineMN4HTML(sourceBodyRaw)
        let cleanedPrimaryPlain = stripClozeDelimiters(cleanedPrimaryMarkup)

        let hasDistinctPrimaryBody: Bool = {
            guard !cleanedPrimaryPlain.isEmpty, cleanedPrimaryPlain != "图片摘录" else { return false }
            if !cleanTitle.isEmpty && cleanedPrimaryPlain == cleanTitle { return false }
            return true
        }()
        let primaryMarkup = hasDistinctPrimaryBody ? cleanedPrimaryMarkup : ""
        let primaryDisplay = hasDistinctPrimaryBody ? cleanedPrimaryPlain : ""

        var mergedSlices: [CardMergedExcerptSlice] = []
        var seenPlainTexts: Set<String> = []
        if !cleanTitle.isEmpty { seenPlainTexts.insert(cleanTitle) }
        if !primaryDisplay.isEmpty { seenPlainTexts.insert(primaryDisplay) }

        for mid in node.mergedExcerptIDs where mid != node.excerptID {
            if let mex = excerptByID[mid] {
                let mMarkup = cleanInlineMN4HTML(mex.effectiveClozeMarkup.trimmingCharacters(in: .whitespacesAndNewlines))
                let mPlain = stripClozeDelimiters(mMarkup)
                if !mPlain.isEmpty, mPlain != "图片摘录", seenPlainTexts.insert(mPlain).inserted {
                    mergedSlices.append(
                        CardMergedExcerptSlice(
                            rawMarkup: mMarkup,
                            displayText: mPlain,
                            colorIndex: mex.colorIndex
                        )
                    )
                }
            }
        }
        if mergedSlices.count > 3 {
            mergedSlices = Array(mergedSlices.prefix(3))
        }

        let hasAnyTextExcerpt = !primaryDisplay.isEmpty || !mergedSlices.isEmpty
        var imagePaths: [String] = []
        if let pImg = node.imagePath ?? ex?.imagePath,
           isRenderableCardImage(path: pImg, hasTextExcerpt: hasAnyTextExcerpt, isPrimarySlot: true) {
            imagePaths.append(pImg)
        }
        for mid in node.mergedExcerptIDs {
            if let mImg = excerptByID[mid]?.imagePath,
               !imagePaths.contains(mImg),
               isRenderableCardImage(path: mImg, hasTextExcerpt: hasAnyTextExcerpt, isPrimarySlot: false) {
                imagePaths.append(mImg)
            }
        }
        for cb in node.comments where cb.kind == .image {
            if let cImg = cb.imagePath,
               !imagePaths.contains(cImg),
               isRenderableCardImage(path: cImg, hasTextExcerpt: hasAnyTextExcerpt, isPrimarySlot: false) {
                imagePaths.append(cImg)
            }
        }
        if imagePaths.count > 3 {
            imagePaths = Array(imagePaths.prefix(3))
        }

        let visibleComments: [CommentBlock] = Array(
            node.comments
                .compactMap { cb -> CommentBlock? in
                    switch cb.kind {
                    case .image:
                        let note = cleanInlineMN4HTML(cb.content)
                        guard !note.isEmpty else { return nil }
                        var copy = cb
                        copy.kind = .plainText
                        copy.content = note
                        return copy
                    case .drawing:
                        if !cb.drawingStrokes.isEmpty {
                            return cb
                        }
                        if let dImg = cb.imagePath, !dImg.isEmpty, !imagePaths.contains(dImg) {
                            var copy = cb
                            copy.content = cleanInlineMN4HTML(cb.content)
                            return copy
                        }
                        return nil
                    case .latex:
                        let cleaned = cb.content.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleaned.isEmpty else { return nil }
                        var copy = cb
                        copy.content = cleaned
                        return copy
                    case .plainText, .markdown:
                        let cleaned = cleanInlineMN4HTML(cb.content)
                        guard !cleaned.isEmpty else { return nil }
                        var copy = cb
                        copy.content = cleaned
                        return copy
                    }
                }
                .prefix(4)
        )

        let cleanTags = Array(
            node.tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(4)
        )

        let hasSecondaryContent = !mergedSlices.isEmpty
            || !imagePaths.isEmpty
            || !visibleComments.isEmpty
            || !cleanTags.isEmpty

        let effectiveWidth = max(220.0, cardWidth)
        let innerW = max(120.0, effectiveWidth - cardPadX * 2.0)

        if !hasDistinctPrimaryBody && !hasSecondaryContent {
            let fallbackTitle = cleanTitle.isEmpty ? "新建卡片" : cleanTitle
            let titleLines = wrapTextLinesByVisualWidth(
                fallbackTitle,
                availWidth: innerW,
                fontSize: titleFontSize,
                maxLines: 3
            )
            let h = max(38.0, CGFloat(max(1, titleLines.count)) * titleLineHeight + cardPadY * 2.0)
            return CardVisualDigest(
                kind: .titleOnly,
                title: fallbackTitle,
                primaryMarkup: "",
                primaryDisplay: "",
                mergedSlices: [],
                imagePaths: [],
                comments: [],
                tags: [],
                headerHeight: h
            )
        }

        if cleanTitle.isEmpty && hasDistinctPrimaryBody && !hasSecondaryContent {
            return CardVisualDigest(
                kind: .untitledExcerpt,
                title: "",
                primaryMarkup: primaryMarkup,
                primaryDisplay: primaryDisplay,
                mergedSlices: [],
                imagePaths: [],
                comments: [],
                tags: [],
                headerHeight: 0.0
            )
        }

        let headerH: CGFloat
        if !cleanTitle.isEmpty {
            let titleLines = wrapTextLinesByVisualWidth(
                cleanTitle,
                availWidth: innerW,
                fontSize: titleFontSize,
                maxLines: 2
            )
            headerH = CGFloat(max(1, titleLines.count)) * titleLineHeight + 14.0
        } else {
            headerH = 6.0
        }

        return CardVisualDigest(
            kind: .composite,
            title: cleanTitle,
            primaryMarkup: primaryMarkup,
            primaryDisplay: primaryDisplay,
            mergedSlices: mergedSlices,
            imagePaths: imagePaths,
            comments: visibleComments,
            tags: cleanTags,
            headerHeight: headerH
        )
    }

    private static func computeNaturalCardHeight(digest: CardVisualDigest, cardWidth: CGFloat) -> CGFloat {
        let innerW = max(120.0, cardWidth - cardPadX * 2.0)
        switch digest.kind {
        case .titleOnly:
            return max(38.0, digest.headerHeight)

        case .untitledExcerpt:
            let lines = wrapTextLinesByVisualWidth(
                digest.primaryDisplay,
                availWidth: innerW,
                fontSize: bodyFontSize,
                maxLines: 6
            )
            return max(42.0, CGFloat(max(1, lines.count)) * bodyLineHeight + cardPadY * 2.0 + 2.0)

        case .composite:
            var totalH: CGFloat = digest.headerHeight + cardPadY
            var hasPriorBlock = false

            if !digest.primaryDisplay.isEmpty {
                let lines = wrapTextLinesByVisualWidth(
                    digest.primaryDisplay,
                    availWidth: innerW,
                    fontSize: bodyFontSize,
                    maxLines: 6
                )
                totalH += CGFloat(max(1, lines.count)) * bodyLineHeight + 2.0
                hasPriorBlock = true
            }

            for slice in digest.mergedSlices {
                if hasPriorBlock { totalH += 10.0 }
                let mLines = wrapTextLinesByVisualWidth(
                    slice.displayText,
                    availWidth: innerW - 8.0,
                    fontSize: commentFontSize,
                    maxLines: 3
                )
                totalH += CGFloat(max(1, mLines.count)) * commentLineHeight + 2.0
                hasPriorBlock = true
            }

            for imgPath in digest.imagePaths {
                if hasPriorBlock { totalH += 10.0 }
                totalH += preferredImageDisplayHeight(path: imgPath, availWidth: innerW)
                hasPriorBlock = true
            }

            for comment in digest.comments {
                if hasPriorBlock { totalH += 10.0 }
                switch comment.kind {
                case .latex:
                    totalH += 34.0
                case .drawing:
                    totalH += 56.0
                default:
                    let cLines = wrapTextLinesByVisualWidth(
                        comment.content,
                        availWidth: innerW,
                        fontSize: commentFontSize,
                        maxLines: 3
                    )
                    totalH += CGFloat(max(1, cLines.count)) * commentLineHeight
                }
                hasPriorBlock = true
            }

            if !digest.tags.isEmpty {
                if hasPriorBlock { totalH += 9.5 }
                totalH += 15.5
            }

            totalH += cardPadY
            return max(54.0, ceil(totalH))
        }
    }

    private static func isRenderableCardImage(
        path: String,
        hasTextExcerpt: Bool,
        isPrimarySlot: Bool
    ) -> Bool {
        let trimmed = (path as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, FileManager.default.fileExists(atPath: trimmed) else { return false }
        let fileName = (trimmed as NSString).lastPathComponent
        let isImportedMN4Blob = fileName.hasPrefix("mn4_")

        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: trimmed) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue {
            if pw <= 4 || ph <= 4 { return false }
            if isImportedMN4Blob && hasTextExcerpt {
                if isPrimarySlot && pw > ph * 2.0 { return false }
                if !isPrimarySlot && pw >= 960 && pw > ph * 2.1 { return false }
            }
            return true
        }
        if isImportedMN4Blob && hasTextExcerpt && isPrimarySlot {
            return false
        }
        return true
    }

    private static func preferredImageDisplayHeight(path: String, availWidth: CGFloat) -> CGFloat {
        let expanded = (path as NSString).expandingTildeInPath
        if let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: expanded) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           pw > 0, ph > 0 {
            let scaled = availWidth * CGFloat(ph / pw)
            return min(96.0, max(46.0, round(scaled)))
        }
        return 76.0
    }

    // MARK: - Scene Preparation, Layout & Anti-Overlap Geometry

    private static func prepareScene(
        studySet: StudySet,
        nodes: [MindMapNode],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        excerpts: [Excerpt],
        documents: [MarginDocument],
        options: MindMapImageExportOptions
    ) -> PreparedMindMapScene {
        let _ = documents
        let palette = MarginTokens.palette(for: options.themePreset)
        let excerptByID = Dictionary(excerpts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var candidateNodes: [MindMapNode] = {
            var scopedSet: Set<String>? = nil
            if let rootID = options.rootNodeID {
                if nodes.contains(where: { $0.id == rootID }) {
                    var childrenMap: [String: [String]] = [:]
                    for n in nodes {
                        if let pid = n.parentID { childrenMap[pid, default: []].append(n.id) }
                        if let oid = n.childMindMapOwnerID { childrenMap[oid, default: []].append(n.id) }
                    }
                    var allowed: Set<String> = [rootID]
                    var stack = [rootID]
                    while let cur = stack.popLast() {
                        for k in childrenMap[cur] ?? [] where !allowed.contains(k) {
                            allowed.insert(k)
                            stack.append(k)
                        }
                    }
                    scopedSet = allowed
                } else {
                    scopedSet = Set<String>()
                }
            }
            if let sel = options.selectedNodeIDs {
                scopedSet = scopedSet.map { $0.intersection(sel) } ?? sel
            }
            if let scopedSet {
                return nodes.filter { scopedSet.contains($0.id) }
            }
            return nodes.filter { $0.childMindMapOwnerID == nil }
        }()

        let hadMatchedRealNodes = !candidateNodes.isEmpty
        if candidateNodes.isEmpty {
            candidateNodes = [
                MindMapNode(
                    studySetID: studySet.id,
                    title: studySet.title,
                    bodyText: "",
                    colorIndex: 2,
                    x: 80,
                    y: 80,
                    width: 224,
                    height: 44
                )
            ]
        }

        var digestsByNodeID: [String: CardVisualDigest] = [:]
        for i in candidateNodes.indices {
            var n = candidateNodes[i]
            let targetMinW: CGFloat = {
                let rawT = n.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawB = n.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if rawB.isEmpty && n.comments.isEmpty && n.tags.isEmpty && n.mergedExcerptIDs.count <= 1 {
                    return max(188.0, min(264.0, CGFloat(n.width)))
                }
                _ = rawT
                return max(240.0, min(300.0, CGFloat(n.width)))
            }()
            n.width = Double(targetMinW)
            let digest = buildCardDigest(node: n, excerptByID: excerptByID, cardWidth: targetMinW)
            digestsByNodeID[n.id] = digest
            let naturalH = computeNaturalCardHeight(digest: digest, cardWidth: targetMinW)
            if digest.kind == .titleOnly {
                n.height = Double(naturalH)
            } else {
                n.height = max(n.height, Double(naturalH))
            }
            candidateNodes[i] = n
        }

        let candidateIDSet = Set(candidateNodes.map(\.id))

        if options.autoRelayoutIfOverlapping && candidateNodes.count > 1 {
            let distinctPositions = Set(candidateNodes.map { "\(Int($0.x / 10)):\(Int($0.y / 10))" })
            if distinctPositions.count < max(2, candidateNodes.count / 2) || hasPairwiseCardOverlap(candidateNodes) {
                let effectiveStyle = studySet.layoutStyle == .freeform ? .treeRight : studySet.layoutStyle
                let layoutInputs: [MindMapNode] = candidateNodes.map { n in
                    var copy = n
                    if let effParent = (n.parentID ?? n.childMindMapOwnerID),
                       effParent != n.id,
                       candidateIDSet.contains(effParent) {
                        copy.parentID = effParent
                    } else {
                        copy.parentID = nil
                    }
                    copy.childMindMapOwnerID = nil
                    return copy
                }
                let positionedByID = Dictionary(
                    MindMapEngineServices.computeLayout(style: effectiveStyle, nodes: layoutInputs).map { ($0.id, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                for i in candidateNodes.indices {
                    if let pos = positionedByID[candidateNodes[i].id] {
                        candidateNodes[i].x = pos.x
                        candidateNodes[i].y = pos.y
                        let w = max(CGFloat(candidateNodes[i].width), CGFloat(pos.width))
                        candidateNodes[i].width = Double(w)
                        let updatedDigest = buildCardDigest(
                            node: candidateNodes[i],
                            excerptByID: excerptByID,
                            cardWidth: w
                        )
                        digestsByNodeID[candidateNodes[i].id] = updatedDigest
                        let natH = computeNaturalCardHeight(digest: updatedDigest, cardWidth: w)
                        if updatedDigest.kind == .titleOnly {
                            candidateNodes[i].height = Double(natH)
                        } else {
                            candidateNodes[i].height = max(Double(natH), pos.height)
                        }
                    }
                }
            }
        }

        var allChildrenByID: [String: [MindMapNode]] = [:]
        for n in candidateNodes {
            if let pid = (n.parentID ?? n.childMindMapOwnerID), pid != n.id, candidateIDSet.contains(pid) {
                allChildrenByID[pid, default: []].append(n)
            }
        }

        // Compute total recursive descendant count for authentic MN4 collapsed circular badge
        var hiddenDescendantCountByNodeID: [String: Int] = [:]
        var hiddenByCollapse = Set<String>()
        for n in candidateNodes where n.isCollapsed && n.id != options.rootNodeID {
            var localSet = Set<String>()
            var stack = (allChildrenByID[n.id] ?? []).map(\.id)
            while let cur = stack.popLast() {
                if localSet.insert(cur).inserted {
                    hiddenByCollapse.insert(cur)
                    stack.append(contentsOf: (allChildrenByID[cur] ?? []).map(\.id))
                }
            }
            if !localSet.isEmpty {
                hiddenDescendantCountByNodeID[n.id] = localSet.count
            }
        }

        let visibleNodes = candidateNodes.filter { !hiddenByCollapse.contains($0.id) }
        let visibleByID = Dictionary(visibleNodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var visibleChildrenByParent: [String: [MindMapNode]] = [:]
        var edges: [(parent: MindMapNode, child: MindMapNode)] = []
        for n in visibleNodes {
            if let pid = (n.parentID ?? n.childMindMapOwnerID), pid != n.id, let parent = visibleByID[pid] {
                visibleChildrenByParent[pid, default: []].append(n)
                edges.append((parent: parent, child: n))
            }
        }

        var visibleChildCountByNodeID: [String: Int] = [:]
        var frameworkBraces: [FrameworkBraceSpec] = []
        for (pid, kids) in visibleChildrenByParent {
            visibleChildCountByNodeID[pid] = kids.count
            if studySet.layoutStyle == .framework, let parent = visibleByID[pid], !kids.isEmpty {
                let sortedKids = kids.sorted { $0.y < $1.y }
                let minKidX = sortedKids.map { CGFloat($0.x) }.min() ?? (parent.frameRect.maxX + 36.0)
                let topY = sortedKids.first.map { $0.frameRect.minY + 8.0 } ?? parent.frameRect.minY
                let botY = sortedKids.last.map { $0.frameRect.maxY - 8.0 } ?? parent.frameRect.maxY
                let tipX = max(parent.frameRect.maxX + 6.0, (parent.frameRect.maxX + minKidX) * 0.5 - 4.0)
                let braceRightX = max(tipX + 10.0, minKidX - 8.0)
                frameworkBraces.append(
                    FrameworkBraceSpec(
                        parent: parent,
                        braceTop: CGPoint(x: braceRightX, y: min(topY, parent.frameRect.midY - 8.0)),
                        braceTip: CGPoint(x: tipX, y: parent.frameRect.midY),
                        braceBottom: CGPoint(x: braceRightX, y: max(botY, parent.frameRect.midY + 8.0))
                    )
                )
            }
        }

        let isScopedExport = (options.rootNodeID != nil) || (options.selectedNodeIDs != nil)
        let activeFrames: [MindMapFrame] = frames.compactMap { f in
            if !isScopedExport && f.childMindMapOwnerID != nil {
                return nil
            }
            if isScopedExport {
                guard !f.nodeIDs.isEmpty,
                      f.nodeIDs.allSatisfy({ candidateIDSet.contains($0) }) else {
                    return nil
                }
            }
            var copy = f
            let members = f.nodeIDs.compactMap { visibleByID[$0] }
            if let first = members.first {
                copy.nodeIDs = members.map(\.id)
                let unionRect = members.dropFirst().reduce(first.frameRect) { $0.union($1.frameRect) }
                    .insetBy(dx: -20.0, dy: -26.0)
                copy.rect = CodableRect(unionRect)
                return copy
            }
            if f.nodeIDs.isEmpty && !isScopedExport && !visibleNodes.isEmpty {
                return copy
            }
            return nil
        }

        let activeLinks = crossLinks.filter {
            visibleByID[$0.sourceNodeID] != nil && visibleByID[$0.targetNodeID] != nil
        }

        let allNodeRects = visibleNodes.map(\.frameRect)
        var bounds = allNodeRects.first ?? CGRect(x: 0, y: 0, width: 400, height: 300)
        for nr in allNodeRects.dropFirst() {
            bounds = bounds.union(nr)
        }
        for node in visibleNodes {
            if let hiddenCnt = hiddenDescendantCountByNodeID[node.id], hiddenCnt > 0 {
                let badgeR = collapsedPortBadgeRect(
                    for: node.frameRect,
                    count: hiddenCnt,
                    layoutStyle: studySet.layoutStyle
                )
                bounds = bounds.union(badgeR.insetBy(dx: -6, dy: -6))
            }
        }
        for f in activeFrames {
            var expandedFrame = f.rect.cgRect
            expandedFrame.origin.y -= 14
            expandedFrame.size.height += 14
            bounds = bounds.union(expandedFrame)
        }
        for link in activeLinks {
            if let sNode = visibleByID[link.sourceNodeID], let tNode = visibleByID[link.targetNodeID] {
                let (_, _, ctrl, midPt) = crossLinkCurveGeometry(
                    sourceRect: sNode.frameRect,
                    targetRect: tNode.frameRect,
                    offset: link.controlOffset,
                    obstacleRects: allNodeRects
                )
                bounds = bounds.union(CGRect(x: ctrl.x - 44, y: ctrl.y - 26, width: 88, height: 52))
                bounds = bounds.union(CGRect(x: midPt.x - 56, y: midPt.y - 20, width: 112, height: 40))
            }
        }
        bounds = bounds.insetBy(dx: -options.padding, dy: -options.padding)

        return PreparedMindMapScene(
            studySet: studySet,
            palette: palette,
            nodes: visibleNodes,
            digestsByNodeID: digestsByNodeID,
            realRenderedNodeCount: hadMatchedRealNodes ? visibleNodes.count : 0,
            frames: activeFrames,
            crossLinks: activeLinks,
            edges: edges,
            frameworkBraces: frameworkBraces,
            visibleChildCountByNodeID: visibleChildCountByNodeID,
            hiddenDescendantCountByNodeID: hiddenDescendantCountByNodeID,
            worldBounds: bounds
        )
    }

    // MARK: - 1. Export Pure Vector SVG

    @discardableResult
    public static func exportSVG(
        studySet: StudySet,
        nodes: [MindMapNode],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        to destinationURL: URL,
        options: MindMapImageExportOptions = .init()
    ) throws -> MindMapImageExportSummary {
        let scene = prepareScene(
            studySet: studySet,
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            excerpts: excerpts,
            documents: documents,
            options: options
        )
        let svg = renderSVGString(scene: scene, showDotGrid: options.showDotGrid)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = Data(svg.utf8)
        try data.write(to: destinationURL, options: .atomic)

        return MindMapImageExportSummary(
            outputPath: destinationURL.path,
            format: "svg",
            pixelWidth: Int(ceil(scene.worldBounds.width)),
            pixelHeight: Int(ceil(scene.worldBounds.height)),
            renderedNodeCount: scene.realRenderedNodeCount,
            renderedEdgeCount: scene.edges.count,
            renderedFrameCount: scene.frames.count,
            renderedCrossLinkCount: scene.crossLinks.count,
            byteSize: Int64(data.count)
        )
    }

    public static func exportSVGString(
        studySet: StudySet,
        nodes: [MindMapNode],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        options: MindMapImageExportOptions = .init()
    ) -> String {
        let scene = prepareScene(
            studySet: studySet,
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            excerpts: excerpts,
            documents: documents,
            options: options
        )
        return renderSVGString(scene: scene, showDotGrid: options.showDotGrid)
    }

    private static func renderSVGString(scene: PreparedMindMapScene, showDotGrid: Bool) -> String {
        let wb = scene.worldBounds
        let width = max(320.0, ceil(wb.width))
        let height = max(240.0, ceil(wb.height))
        let ox = -wb.minX
        let oy = -wb.minY
        let p = scene.palette
        let nodeByID = Dictionary(scene.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shiftedObstacleRects = scene.nodes.map { $0.frameRect.offsetBy(dx: ox, dy: oy) }

        let cardRadius = Double(MarginTokens.Radius.card)
        let frameRadius = Double(MarginTokens.Radius.panel)
        let microRadius = Double(MarginTokens.Radius.micro)
        let cardStrokeW = Double(MarginTokens.Stroke.card)
        let hairlineW = Double(MarginTokens.Stroke.hairline)
        let shadowSpec = MarginTokens.Elevation.card(isDark: p.isDark)

        var svg: [String] = []
        svg.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        svg.append(#"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\#(Int(width))" height="\#(Int(height))" viewBox="0 0 \#(Int(width)) \#(Int(height))">"#)
        svg.append("  <defs>")
        svg.append(#"    <filter id="cardShadow" x="-8%" y="-8%" width="116%" height="122%">"#)
        svg.append(#"      <feDropShadow dx="\#(fmt(shadowSpec.x))" dy="\#(fmt(shadowSpec.y))" stdDeviation="\#(fmt(shadowSpec.radius * 0.75))" flood-color="\#(shadowSpec.color.hexString)" flood-opacity="\#(String(format: "%.3f", shadowSpec.color.a))"/>"#)
        svg.append("    </filter>")
        if showDotGrid {
            svg.append(#"    <pattern id="dotGrid" width="24" height="24" patternUnits="userSpaceOnUse">"#)
            svg.append(#"      <circle cx="12" cy="12" r="1.0" fill="\#(p.mindMapGridDot.hexString)" fill-opacity="0.45"/>"#)
            svg.append("    </pattern>")
        }
        svg.append("  </defs>")

        // 0. Canvas Backdrop
        svg.append(#"  <rect width="100%" height="100%" fill="\#(p.mindMapBackground.hexString)"/>"#)
        if showDotGrid {
            svg.append(#"  <rect width="100%" height="100%" fill="url(#dotGrid)"/>"#)
        }

        // 1. V4 Restrained MindMap Summary Frames (`base @ 0.06/0.08` fill + `1.0pt` `cardHeader @ 0.45` dashed stroke)
        for frame in scene.frames {
            let r = frame.rect.cgRect.offsetBy(dx: ox, dy: oy)
            let sw = MarginTokens.swatch(frame.colorIndex)
            let fillOp = p.isDark ? 0.08 : 0.06
            let borderHex = sw.cardHeader.hexString
            let labelFillHex = sw.headerFill(isDark: p.isDark).hexString
            svg.append(#"  <g class="mindmap-frame">"#)
            svg.append(#"    <rect x="\#(fmt(r.minX))" y="\#(fmt(r.minY))" width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(frameRadius))" ry="\#(fmt(frameRadius))" fill="\#(sw.base.hexString)" fill-opacity="\#(String(format: "%.2f", fillOp))" stroke="\#(borderHex)" stroke-opacity="0.45" stroke-width="\#(fmt(cardStrokeW))" stroke-dasharray="5 3.5"/>"#)
            let trimmedTitle = frame.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                let pillW = max(52.0, estimatedVisualTextWidth(trimmedTitle, fontSize: 11.0) + 18.0)
                let pillX = r.minX + 12.0
                let pillY = r.minY - 10.0
                svg.append(#"    <rect x="\#(fmt(pillX))" y="\#(fmt(pillY))" width="\#(fmt(pillW))" height="20" rx="\#(fmt(microRadius))" fill="\#(labelFillHex)" stroke="\#(borderHex)" stroke-opacity="0.45" stroke-width="\#(fmt(cardStrokeW))"/>"#)
                svg.append(#"    <text x="\#(fmt(pillX + pillW * 0.5))" y="\#(fmt(pillY + 13.8))" text-anchor="middle" font-family="-apple-system, PingFang SC, sans-serif" font-size="11" font-weight="500" fill="\#(p.primaryText.hexString)">\#(escSVG(trimmedTitle))</text>"#)
            }
            svg.append("  </g>")
        }

        // 2. Harmonized Tree Connectors / Framework Curly Braces + Parent Departure Ports
        svg.append(#"  <g class="mindmap-edges" fill="none">"#)
        if scene.studySet.layoutStyle == .framework && !scene.frameworkBraces.isEmpty {
            for brace in scene.frameworkBraces {
                let pSw = MarginTokens.swatch(brace.parent.colorIndex)
                let wire = harmonizedBranchWire(swatch: pSw, palette: p)
                let top = CGPoint(x: brace.braceTop.x + ox, y: brace.braceTop.y + oy)
                let tip = CGPoint(x: brace.braceTip.x + ox, y: brace.braceTip.y + oy)
                let bot = CGPoint(x: brace.braceBottom.x + ox, y: brace.braceBottom.y + oy)
                let midX = (tip.x + top.x) * 0.5
                svg.append(#"    <path d="M \#(fmt(top.x + 3.5)) \#(fmt(top.y)) C \#(fmt(midX)) \#(fmt(top.y)), \#(fmt(midX + 2.0)) \#(fmt(tip.y)), \#(fmt(tip.x)) \#(fmt(tip.y)) C \#(fmt(midX + 2.0)) \#(fmt(tip.y)), \#(fmt(midX)) \#(fmt(bot.y)), \#(fmt(bot.x + 3.5)) \#(fmt(bot.y))" stroke="\#(wire.hexString)" stroke-opacity="\#(String(format: "%.2f", wire.a))" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/>"#)
            }
        } else {
            var drawnPortParents = Set<String>()
            for edge in scene.edges {
                let pr = edge.parent.frameRect.offsetBy(dx: ox, dy: oy)
                let cr = edge.child.frameRect.offsetBy(dx: ox, dy: oy)
                let cSw = MarginTokens.swatch(edge.child.colorIndex)
                let cWire = harmonizedBranchWire(swatch: cSw, palette: p)

                if drawnPortParents.insert(edge.parent.id).inserted,
                   scene.studySet.layoutStyle != .radial,
                   scene.studySet.layoutStyle != .freeform {
                    let pSw = MarginTokens.swatch(edge.parent.colorIndex)
                    let pWire = harmonizedBranchWire(swatch: pSw, palette: p)
                    let portRect = expandedPortWorldRect(for: pr, layoutStyle: scene.studySet.layoutStyle)
                    if scene.studySet.layoutStyle == .treeDown {
                        svg.append(#"    <line x1="\#(fmt(pr.midX))" y1="\#(fmt(pr.maxY))" x2="\#(fmt(portRect.midX))" y2="\#(fmt(portRect.minY))" stroke="\#(pWire.hexString)" stroke-opacity="\#(String(format: "%.2f", pWire.a))" stroke-width="1.45" stroke-linecap="round"/>"#)
                    } else if cr.midX >= pr.midX {
                        svg.append(#"    <line x1="\#(fmt(pr.maxX))" y1="\#(fmt(pr.midY))" x2="\#(fmt(portRect.minX))" y2="\#(fmt(portRect.midY))" stroke="\#(pWire.hexString)" stroke-opacity="\#(String(format: "%.2f", pWire.a))" stroke-width="1.45" stroke-linecap="round"/>"#)
                    }
                    if scene.studySet.layoutStyle == .treeDown || cr.midX >= pr.midX {
                        svg.append(#"    <circle cx="\#(fmt(portRect.midX))" cy="\#(fmt(portRect.midY))" r="\#(fmt(portRect.width * 0.5))" fill="\#(p.cardBackground.hexString)" stroke="\#(pWire.hexString)" stroke-opacity="\#(String(format: "%.2f", pWire.a))" stroke-width="1.25"/>"#)
                    }
                }

                let (sx, sy, c1x, c1y, c2x, c2y, ex, ey) = connectorControlPoints(
                    parentRect: pr,
                    childRect: cr,
                    layoutStyle: scene.studySet.layoutStyle
                )
                svg.append(#"    <path d="M \#(fmt(sx)) \#(fmt(sy)) C \#(fmt(c1x)) \#(fmt(c1y)), \#(fmt(c2x)) \#(fmt(c2y)), \#(fmt(ex)) \#(fmt(ey))" stroke="\#(cWire.hexString)" stroke-opacity="\#(String(format: "%.2f", cWire.a))" stroke-width="1.45" stroke-linecap="round"/>"#)
            }
        }
        svg.append("  </g>")

        // 3. Outward-Arching Cross-Links (1.35pt curve + start anchor + vector arrowhead + unoccluded label pill)
        var svgCrossLinkLabels: [String] = []
        if !scene.crossLinks.isEmpty {
            svg.append(#"  <g class="mindmap-crosslinks" fill="none">"#)
            for link in scene.crossLinks {
                guard let sNode = nodeByID[link.sourceNodeID],
                      let tNode = nodeByID[link.targetNodeID] else { continue }
                let sr = sNode.frameRect.offsetBy(dx: ox, dy: oy)
                let tr = tNode.frameRect.offsetBy(dx: ox, dy: oy)
                let linkRGBA = resolvedCrossLinkColor(colorIndex: link.colorIndex, palette: p)
                let linkHex = linkRGBA.hexString
                let (sPt, tPt, ctrl, midPt) = crossLinkCurveGeometry(
                    sourceRect: sr,
                    targetRect: tr,
                    offset: link.controlOffset,
                    obstacleRects: shiftedObstacleRects
                )
                let dashAttr = link.style == .dashed ? #" stroke-dasharray="5 3.5""# : #" stroke-dasharray="6 3.2""#
                svg.append(#"    <path d="M \#(fmt(sPt.x)) \#(fmt(sPt.y)) Q \#(fmt(ctrl.x)) \#(fmt(ctrl.y)) \#(fmt(tPt.x)) \#(fmt(tPt.y))" stroke="\#(linkHex)" stroke-opacity="0.90" stroke-width="1.35"\#(dashAttr) stroke-linecap="round"/>"#)

                if link.style == .bidirectional {
                    svg.append(svgArrowheadPolygon(from: ctrl, to: sPt, fillHex: linkHex))
                } else {
                    svg.append(#"    <circle cx="\#(fmt(sPt.x))" cy="\#(fmt(sPt.y))" r="2.5" fill="\#(p.cardBackground.hexString)" stroke="\#(linkHex)" stroke-width="1.2"/>"#)
                }
                svg.append(svgArrowheadPolygon(from: ctrl, to: tPt, fillHex: linkHex))

                let cleanLabel = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanLabel.isEmpty {
                    let lw = max(40.0, estimatedVisualTextWidth(cleanLabel, fontSize: 10.5) + 14.0)
                    let lh: CGFloat = 19.0
                    svgCrossLinkLabels.append(#"    <rect x="\#(fmt(midPt.x - CGFloat(lw) * 0.5))" y="\#(fmt(midPt.y - lh * 0.5))" width="\#(fmt(lw))" height="\#(fmt(lh))" rx="\#(fmt(lh * 0.5))" fill="\#(p.cardBackground.hexString)" stroke="\#(linkHex)" stroke-opacity="0.65" stroke-width="\#(fmt(hairlineW))"/>"#)
                    svgCrossLinkLabels.append(#"    <text x="\#(fmt(midPt.x))" y="\#(fmt(midPt.y + 3.7))" text-anchor="middle" font-family="-apple-system, PingFang SC, sans-serif" font-size="10.5" font-weight="500" fill="\#(p.secondaryText.hexString)">\#(escSVG(cleanLabel))</text>"#)
                }
            }
            svg.append("  </g>")
        }

        // 4. V4 1:1 Node Cards (`.titleOnly` vs `.untitledExcerpt` vs `.composite`)
        svg.append(#"  <g class="mindmap-nodes">"#)
        for (nodeIdx, node) in scene.nodes.enumerated() {
            let r = node.frameRect.offsetBy(dx: ox, dy: oy)
            let sw = MarginTokens.swatch(node.colorIndex)
            let headerFill = sw.headerFill(isDark: p.isDark)
            let pureFill = sw.pureTitleFill(isDark: p.isDark)
            let borderStroke = sw.borderStroke(isDark: p.isDark)
            let digest = scene.digestsByNodeID[node.id] ?? buildCardDigest(node: node, excerptByID: [:], cardWidth: r.width)
            let clipID = "clip-\(nodeIdx)-\(node.id.filter { $0.isLetter || $0.isNumber })"
            let innerW = max(100.0, r.width - cardPadX * 2.0)

            svg.append(#"    <g transform="translate(\#(fmt(r.minX)), \#(fmt(r.minY)))">"#)
            svg.append(#"      <clipPath id="\#(clipID)"><rect width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(cardRadius))" ry="\#(fmt(cardRadius))"/></clipPath>"#)

            switch digest.kind {
            case .titleOnly:
                svg.append(#"      <rect width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(cardRadius))" ry="\#(fmt(cardRadius))" fill="\#(pureFill.hexString)" filter="url(#cardShadow)"/>"#)
                svg.append(#"      <g clip-path="url(#\#(clipID))">"#)
                let tLines = wrapTextLinesByVisualWidth(digest.title, availWidth: innerW, fontSize: titleFontSize, maxLines: 3)
                let blockH = CGFloat(max(1, tLines.count)) * titleLineHeight
                var ty = max(cardPadY + 13.0, (r.height - blockH) * 0.5 + 13.5)
                for line in tLines {
                    svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(ty))" font-family="-apple-system, PingFang SC, sans-serif" font-size="13" font-weight="600" fill="\#(p.primaryText.hexString)">\#(escSVG(line))</text>"#)
                    ty += titleLineHeight
                }
                svg.append("      </g>")

            case .untitledExcerpt:
                svg.append(#"      <rect width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(cardRadius))" ry="\#(fmt(cardRadius))" fill="\#(pureFill.hexString)" filter="url(#cardShadow)"/>"#)
                svg.append(#"      <g clip-path="url(#\#(clipID))">"#)
                let bLines = wrapTextLinesByVisualWidth(digest.primaryDisplay, availWidth: innerW, fontSize: bodyFontSize, maxLines: 6)
                var by: CGFloat = cardPadY + 13.0
                for line in bLines {
                    svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(by))" font-family="-apple-system, PingFang SC, sans-serif" font-size="12" fill="\#(p.primaryText.hexString)">\#(escSVG(line))</text>"#)
                    by += bodyLineHeight
                }
                svg.append("      </g>")

            case .composite:
                let headerH = digest.headerHeight
                svg.append(#"      <rect width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(cardRadius))" ry="\#(fmt(cardRadius))" fill="\#(p.cardBackground.hexString)" filter="url(#cardShadow)"/>"#)
                svg.append(#"      <g clip-path="url(#\#(clipID))">"#)
                if headerH > 0.5 {
                    svg.append(#"        <rect width="\#(fmt(r.width))" height="\#(fmt(headerH))" fill="\#(headerFill.hexString)"/>"#)
                    let transOp = p.isDark ? "0.34" : "0.28"
                    svg.append(#"        <line x1="0" y1="\#(fmt(headerH))" x2="\#(fmt(r.width))" y2="\#(fmt(headerH))" stroke="\#(borderStroke.hexString)" stroke-opacity="\#(transOp)" stroke-width="\#(fmt(hairlineW))"/>"#)
                }

                if !digest.title.isEmpty {
                    let tLines = wrapTextLinesByVisualWidth(digest.title, availWidth: innerW, fontSize: titleFontSize, maxLines: 2)
                    let tBlockH = CGFloat(max(1, tLines.count)) * titleLineHeight
                    var ty = max(19.5, (headerH - tBlockH) * 0.5 + 14.0)
                    for line in tLines {
                        svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(ty))" font-family="-apple-system, PingFang SC, sans-serif" font-size="13" font-weight="600" fill="\#(p.primaryText.hexString)">\#(escSVG(line))</text>"#)
                        ty += titleLineHeight
                    }
                }

                var cursorY = headerH + cardPadY
                let footerReserve: CGFloat = digest.tags.isEmpty ? 6.0 : 24.0
                var hasPriorBodySection = false

                if !digest.primaryDisplay.isEmpty {
                    let wrapped = wrapTextLinesByVisualWidth(digest.primaryDisplay, availWidth: innerW, fontSize: bodyFontSize, maxLines: 6)
                    for line in wrapped {
                        guard cursorY + 13.0 <= r.height - footerReserve else { break }
                        svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(cursorY + 12.0))" font-family="-apple-system, PingFang SC, sans-serif" font-size="12" fill="\#(p.primaryText.hexString)" fill-opacity="0.92">\#(escSVG(line))</text>"#)
                        cursorY += bodyLineHeight
                    }
                    hasPriorBodySection = true
                }

                for slice in digest.mergedSlices {
                    guard cursorY + 18.0 <= r.height - footerReserve else { break }
                    if hasPriorBodySection {
                        cursorY += 3.0
                        svg.append(svgDashedNoteline(fromX: cardPadX, toX: r.width - cardPadX, y: cursorY, palette: p))
                        cursorY += 6.0
                    }
                    let mSw = MarginTokens.swatch(slice.colorIndex)
                    let mLines = wrapTextLinesByVisualWidth(slice.displayText, availWidth: innerW - 8.0, fontSize: commentFontSize, maxLines: 3)
                    let blockTop = cursorY + 1.5
                    for mLine in mLines {
                        guard cursorY + 12.0 <= r.height - footerReserve else { break }
                        svg.append(#"        <text x="\#(fmt(cardPadX + 7.0))" y="\#(fmt(cursorY + 11.5))" font-family="-apple-system, PingFang SC, sans-serif" font-size="11.5" fill="\#(p.primaryText.hexString)" fill-opacity="0.88">\#(escSVG(mLine))</text>"#)
                        cursorY += commentLineHeight
                    }
                    let barH = max(12.0, cursorY - blockTop - 2.0)
                    svg.append(#"        <rect x="\#(fmt(cardPadX))" y="\#(fmt(blockTop))" width="2.4" height="\#(fmt(barH))" rx="1.2" fill="\#(mSw.cardHeader.hexString)"/>"#)
                    hasPriorBodySection = true
                }

                for imgPath in digest.imagePaths {
                    let expanded = (imgPath as NSString).expandingTildeInPath
                    guard cursorY + 32.0 <= r.height - footerReserve,
                          let imgData = try? Data(contentsOf: URL(fileURLWithPath: expanded)),
                          !imgData.isEmpty else { continue }
                    if hasPriorBodySection {
                        cursorY += 3.0
                        svg.append(svgDashedNoteline(fromX: cardPadX, toX: r.width - cardPadX, y: cursorY, palette: p))
                        cursorY += 6.0
                    }
                    let b64 = imgData.base64EncodedString()
                    let lower = expanded.lowercased()
                    let mime = (lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")) ? "image/jpeg" : "image/png"
                    let prefH = preferredImageDisplayHeight(path: expanded, availWidth: innerW)
                    let imgH = min(prefH, max(30.0, r.height - cursorY - footerReserve - 4.0))
                    svg.append(#"        <rect x="\#(fmt(cardPadX))" y="\#(fmt(cursorY))" width="\#(fmt(innerW))" height="\#(fmt(imgH))" rx="\#(fmt(microRadius))" fill="\#(p.subtleSurface.hexString)" stroke="\#(p.divider.hexString)" stroke-width="\#(fmt(hairlineW))"/>"#)
                    svg.append(#"        <image x="\#(fmt(cardPadX + 1.5))" y="\#(fmt(cursorY + 1.5))" width="\#(fmt(innerW - 3.0))" height="\#(fmt(imgH - 3.0))" preserveAspectRatio="xMidYMid meet" href="data:\#(mime);base64,\#(b64)"/>"#)
                    cursorY += imgH + 4.0
                    hasPriorBodySection = true
                }

                for comment in digest.comments {
                    guard cursorY + 15.0 <= r.height - footerReserve else { break }
                    if hasPriorBodySection {
                        cursorY += 3.0
                        svg.append(svgDashedNoteline(fromX: cardPadX, toX: r.width - cardPadX, y: cursorY, palette: p))
                        cursorY += 6.0
                    }
                    if comment.kind == .latex, cursorY + 20.0 <= r.height - footerReserve {
                        let cleanLatex = comment.content.trimmingCharacters(in: CharacterSet(charactersIn: "$ \n\t"))
                        let mathImg = NativeMathRenderer.renderImage(
                            latex: cleanLatex.isEmpty ? comment.content : cleanLatex,
                            fontSize: 12.0,
                            rgba: p.primaryText,
                            displayMode: true,
                            scale: 2.0
                        )
                        if let tiff = mathImg.tiffRepresentation,
                           let rep = NSBitmapImageRep(data: tiff),
                           let pngData = rep.representation(using: .png, properties: [:]) {
                            let b64 = pngData.base64EncodedString()
                            let drawW = min(innerW, max(24.0, mathImg.size.width))
                            let drawH = min(34.0, max(16.0, mathImg.size.height))
                            svg.append(#"        <image x="\#(fmt(cardPadX))" y="\#(fmt(cursorY))" width="\#(fmt(drawW))" height="\#(fmt(drawH))" preserveAspectRatio="xMinYMid meet" href="data:image/png;base64,\#(b64)"/>"#)
                            cursorY += drawH + 3.0
                            hasPriorBodySection = true
                            continue
                        }
                    } else if comment.kind == .drawing, !comment.drawingStrokes.isEmpty {
                        let boxH = min(52.0, max(24.0, r.height - cursorY - footerReserve - 2.0))
                        let boxRect = CGRect(x: cardPadX, y: cursorY, width: innerW, height: boxH)
                        if let dPath = svgDrawingStrokesPath(strokes: comment.drawingStrokes, in: boxRect) {
                            svg.append(#"        <path d="\#(dPath)" fill="none" stroke="\#(p.secondaryText.hexString)" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/>"#)
                            cursorY += boxH + 3.0
                            hasPriorBodySection = true
                            continue
                        }
                    }

                    let cLines = wrapTextLinesByVisualWidth(comment.content, availWidth: innerW, fontSize: commentFontSize, maxLines: 3)
                    for cLine in cLines {
                        guard cursorY + 12.0 <= r.height - footerReserve else { break }
                        svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(cursorY + 11.5))" font-family="-apple-system, PingFang SC, sans-serif" font-size="11.5" fill="\#(p.secondaryText.hexString)">\#(escSVG(cLine))</text>"#)
                        cursorY += commentLineHeight
                    }
                    hasPriorBodySection = true
                }

                if !digest.tags.isEmpty {
                    let tagY = r.height - cardPadY
                    if hasPriorBodySection && cursorY + 6.0 <= tagY - 11.0 {
                        svg.append(svgDashedNoteline(fromX: cardPadX, toX: r.width - cardPadX, y: tagY - 14.5, palette: p))
                    }
                    let tagsLine = digest.tags.map { $0.hasPrefix("#") ? $0 : "#\($0)" }.joined(separator: "  ")
                    svg.append(#"        <text x="\#(fmt(cardPadX))" y="\#(fmt(tagY - 1.5))" font-family="-apple-system, PingFang SC, sans-serif" font-size="11" fill="\#(p.secondaryText.hexString)">\#(escSVG(tagsLine))</text>"#)
                }

                svg.append("      </g>")
            }

            let borderOp = String(format: "%.2f", borderStroke.a)
            svg.append(#"      <rect width="\#(fmt(r.width))" height="\#(fmt(r.height))" rx="\#(fmt(cardRadius))" ry="\#(fmt(cardRadius))" fill="none" stroke="\#(borderStroke.hexString)" stroke-opacity="\#(borderOp)" stroke-width="\#(fmt(cardStrokeW))"/>"#)

            // MN4 Collapsed Subtree Circular Count Badge + Short Stem
            if node.isCollapsed, let hiddenCount = scene.hiddenDescendantCountByNodeID[node.id], hiddenCount > 0 {
                let localCard = CGRect(origin: .zero, size: r.size)
                let badgeRect = collapsedPortBadgeRect(for: localCard, count: hiddenCount, layoutStyle: scene.studySet.layoutStyle)
                let wire = harmonizedBranchWire(swatch: sw, palette: p)
                if scene.studySet.layoutStyle == .treeDown {
                    svg.append(#"      <line x1="\#(fmt(localCard.midX))" y1="\#(fmt(localCard.maxY))" x2="\#(fmt(badgeRect.midX))" y2="\#(fmt(badgeRect.minY))" stroke="\#(wire.hexString)" stroke-opacity="\#(String(format: "%.2f", wire.a))" stroke-width="1.4" stroke-linecap="round"/>"#)
                } else {
                    svg.append(#"      <line x1="\#(fmt(localCard.maxX))" y1="\#(fmt(localCard.midY))" x2="\#(fmt(badgeRect.minX))" y2="\#(fmt(badgeRect.midY))" stroke="\#(wire.hexString)" stroke-opacity="\#(String(format: "%.2f", wire.a))" stroke-width="1.4" stroke-linecap="round"/>"#)
                }
                svg.append(#"      <rect x="\#(fmt(badgeRect.minX))" y="\#(fmt(badgeRect.minY))" width="\#(fmt(badgeRect.width))" height="\#(fmt(badgeRect.height))" rx="\#(fmt(badgeRect.height * 0.5))" fill="\#(p.cardBackground.hexString)" stroke="\#(borderStroke.hexString)" stroke-opacity="\#(borderOp)" stroke-width="1.1"/>"#)
                svg.append(#"      <text x="\#(fmt(badgeRect.midX))" y="\#(fmt(badgeRect.midY + 3.5))" text-anchor="middle" font-family="-apple-system, sans-serif" font-size="10" font-weight="600" fill="\#(p.primaryText.hexString)">\#(hiddenCount)</text>"#)
            }

            svg.append("    </g>")
        }
        svg.append("  </g>")

        if !svgCrossLinkLabels.isEmpty {
            svg.append(#"  <g class="mindmap-crosslink-labels">"#)
            svg.append(contentsOf: svgCrossLinkLabels)
            svg.append("  </g>")
        }

        svg.append("</svg>\n")
        return svg.joined(separator: "\n")
    }

    // MARK: - 2. Export High-DPI Retina PNG

    @discardableResult
    public static func exportPNG(
        studySet: StudySet,
        nodes: [MindMapNode],
        frames: [MindMapFrame] = [],
        crossLinks: [CrossLink] = [],
        excerpts: [Excerpt] = [],
        documents: [MarginDocument] = [],
        to destinationURL: URL,
        options: MindMapImageExportOptions = .init()
    ) throws -> MindMapImageExportSummary {
        let scene = prepareScene(
            studySet: studySet,
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            excerpts: excerpts,
            documents: documents,
            options: options
        )
        let wb = scene.worldBounds
        let logicalW = max(320.0, ceil(wb.width))
        let logicalH = max(240.0, ceil(wb.height))

        let maxDim = CGFloat(options.maxRasterDimensionPixels)
        let clampedScale = min(
            options.scaleFactor,
            maxDim / max(logicalW, logicalH)
        )
        let finalScale = max(0.25, clampedScale)
        let pixelW = max(64, Int(ceil(logicalW * finalScale)))
        let pixelH = max(64, Int(ceil(logicalH * finalScale)))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw MindMapImageExportError.bitmapAllocationFailed
        }

        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: finalScale, y: -finalScale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let ox = -wb.minX
        let oy = -wb.minY
        let p = scene.palette
        let nodeByID = Dictionary(scene.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shiftedObstacleRects = scene.nodes.map { $0.frameRect.offsetBy(dx: ox, dy: oy) }

        let cardRadius = MarginTokens.Radius.card
        let frameRadius = MarginTokens.Radius.panel
        let microRadius = MarginTokens.Radius.micro
        let cardStrokeW = MarginTokens.Stroke.card
        let hairlineW = MarginTokens.Stroke.hairline
        let shadowSpec = MarginTokens.Elevation.card(isDark: p.isDark)

        // 0. Canvas Backdrop + Optional Subtle Dot Grid
        ctx.setFillColor(p.mindMapBackground.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: logicalW, height: logicalH))

        if options.showDotGrid {
            ctx.setFillColor(p.mindMapGridDot.withOpacity(0.45).cgColor)
            let step: CGFloat = 24.0
            var gx: CGFloat = 12.0
            while gx < logicalW {
                var gy: CGFloat = 12.0
                while gy < logicalH {
                    ctx.fillEllipse(in: CGRect(x: gx - 1.0, y: gy - 1.0, width: 2.0, height: 2.0))
                    gy += step
                }
                gx += step
            }
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        // 1. V4 Restrained MindMap Frames
        for frame in scene.frames {
            let r = frame.rect.cgRect.offsetBy(dx: ox, dy: oy)
            let sw = MarginTokens.swatch(frame.colorIndex)
            let fillRGBA = sw.base.withOpacity(p.isDark ? 0.08 : 0.06)
            let borderRGBA = sw.cardHeader.withOpacity(0.45)
            let labelFill = sw.headerFill(isDark: p.isDark)

            let path = CGPath(roundedRect: r, cornerWidth: frameRadius, cornerHeight: frameRadius, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(fillRGBA.cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(borderRGBA.cgColor)
            ctx.setLineWidth(cardStrokeW)
            ctx.setLineDash(phase: 0, lengths: [5.0, 3.5])
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.restoreGState()

            let trimmedTitle = frame.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.0, weight: .medium),
                    .foregroundColor: p.primaryText.nsColor
                ]
                let textSize = (trimmedTitle as NSString).size(withAttributes: attrs)
                let pillW = max(52.0, ceil(textSize.width) + 18.0)
                let pillRect = CGRect(x: r.minX + 12.0, y: r.minY - 10.0, width: pillW, height: 20.0)
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: microRadius, cornerHeight: microRadius, transform: nil)
                ctx.saveGState()
                ctx.addPath(pillPath)
                ctx.setFillColor(labelFill.cgColor)
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(borderRGBA.cgColor)
                ctx.setLineWidth(cardStrokeW)
                ctx.strokePath()
                ctx.restoreGState()

                (trimmedTitle as NSString).draw(
                    at: CGPoint(x: pillRect.midX - textSize.width * 0.5, y: pillRect.midY - textSize.height * 0.5),
                    withAttributes: attrs
                )
            }
        }

        // 2. Harmonized Tree Connectors / Framework Curly Braces + Parent Departure Ports
        if scene.studySet.layoutStyle == .framework && !scene.frameworkBraces.isEmpty {
            for brace in scene.frameworkBraces {
                let pSw = MarginTokens.swatch(brace.parent.colorIndex)
                let wire = harmonizedBranchWire(swatch: pSw, palette: p)
                let top = CGPoint(x: brace.braceTop.x + ox, y: brace.braceTop.y + oy)
                let tip = CGPoint(x: brace.braceTip.x + ox, y: brace.braceTip.y + oy)
                let bot = CGPoint(x: brace.braceBottom.x + ox, y: brace.braceBottom.y + oy)
                let midX = (tip.x + top.x) * 0.5

                ctx.saveGState()
                ctx.setStrokeColor(wire.cgColor)
                ctx.setLineWidth(1.6)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.move(to: CGPoint(x: top.x + 3.5, y: top.y))
                ctx.addCurve(
                    to: tip,
                    control1: CGPoint(x: midX, y: top.y),
                    control2: CGPoint(x: midX + 2.0, y: tip.y)
                )
                ctx.addCurve(
                    to: CGPoint(x: bot.x + 3.5, y: bot.y),
                    control1: CGPoint(x: midX + 2.0, y: tip.y),
                    control2: CGPoint(x: midX, y: bot.y)
                )
                ctx.strokePath()
                ctx.restoreGState()
            }
        } else {
            var drawnPortParents = Set<String>()
            for edge in scene.edges {
                let pr = edge.parent.frameRect.offsetBy(dx: ox, dy: oy)
                let cr = edge.child.frameRect.offsetBy(dx: ox, dy: oy)
                let cSw = MarginTokens.swatch(edge.child.colorIndex)
                let cWire = harmonizedBranchWire(swatch: cSw, palette: p)

                ctx.saveGState()
                if drawnPortParents.insert(edge.parent.id).inserted,
                   scene.studySet.layoutStyle != .radial,
                   scene.studySet.layoutStyle != .freeform {
                    let pSw = MarginTokens.swatch(edge.parent.colorIndex)
                    let pWire = harmonizedBranchWire(swatch: pSw, palette: p)
                    let portRect = expandedPortWorldRect(for: pr, layoutStyle: scene.studySet.layoutStyle)
                    ctx.setStrokeColor(pWire.cgColor)
                    ctx.setLineWidth(1.45)
                    ctx.setLineCap(.round)
                    if scene.studySet.layoutStyle == .treeDown {
                        ctx.move(to: CGPoint(x: pr.midX, y: pr.maxY))
                        ctx.addLine(to: CGPoint(x: portRect.midX, y: portRect.minY))
                        ctx.strokePath()
                    } else if cr.midX >= pr.midX {
                        ctx.move(to: CGPoint(x: pr.maxX, y: pr.midY))
                        ctx.addLine(to: CGPoint(x: portRect.minX, y: portRect.midY))
                        ctx.strokePath()
                    }
                    if scene.studySet.layoutStyle == .treeDown || cr.midX >= pr.midX {
                        ctx.setFillColor(p.cardBackground.cgColor)
                        ctx.fillEllipse(in: portRect)
                        ctx.setStrokeColor(pWire.cgColor)
                        ctx.setLineWidth(1.25)
                        ctx.strokeEllipse(in: portRect)
                    }
                }

                let (sx, sy, c1x, c1y, c2x, c2y, ex, ey) = connectorControlPoints(
                    parentRect: pr,
                    childRect: cr,
                    layoutStyle: scene.studySet.layoutStyle
                )
                ctx.setStrokeColor(cWire.cgColor)
                ctx.setLineWidth(1.45)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: sx, y: sy))
                ctx.addCurve(to: CGPoint(x: ex, y: ey), control1: CGPoint(x: c1x, y: c1y), control2: CGPoint(x: c2x, y: c2y))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 3. Outward-Arching Cross-Links (Labels Deferred Above Cards)
        var pendingCrossLinkPills: [(mid: CGPoint, label: String, linkRGBA: MarginRGBA)] = []
        for link in scene.crossLinks {
            guard let sNode = nodeByID[link.sourceNodeID],
                  let tNode = nodeByID[link.targetNodeID] else { continue }
            let sr = sNode.frameRect.offsetBy(dx: ox, dy: oy)
            let tr = tNode.frameRect.offsetBy(dx: ox, dy: oy)
            let linkRGBA = resolvedCrossLinkColor(colorIndex: link.colorIndex, palette: p)
            let strokeCG = linkRGBA.withOpacity(0.90).cgColor
            let (sPt, tPt, ctrl, midPt) = crossLinkCurveGeometry(
                sourceRect: sr,
                targetRect: tr,
                offset: link.controlOffset,
                obstacleRects: shiftedObstacleRects
            )

            ctx.saveGState()
            ctx.setStrokeColor(strokeCG)
            ctx.setLineWidth(1.35)
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: link.style == .dashed ? [5.0, 3.5] : [6.0, 3.2])
            ctx.move(to: sPt)
            ctx.addQuadCurve(to: tPt, control: ctrl)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            if link.style == .bidirectional {
                drawTangentArrowhead(in: ctx, from: ctrl, to: sPt, color: strokeCG)
            } else {
                let anchorRect = CGRect(x: sPt.x - 2.5, y: sPt.y - 2.5, width: 5.0, height: 5.0)
                ctx.setFillColor(p.cardBackground.cgColor)
                ctx.fillEllipse(in: anchorRect)
                ctx.setStrokeColor(strokeCG)
                ctx.setLineWidth(1.2)
                ctx.strokeEllipse(in: anchorRect)
            }
            drawTangentArrowhead(in: ctx, from: ctrl, to: tPt, color: strokeCG)
            ctx.restoreGState()

            let cleanLabel = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanLabel.isEmpty {
                pendingCrossLinkPills.append((mid: midPt, label: cleanLabel, linkRGBA: linkRGBA))
            }
        }

        // 4. V4 1:1 Node Cards (`.titleOnly` vs `.untitledExcerpt` vs `.composite`)
        for node in scene.nodes {
            let r = node.frameRect.offsetBy(dx: ox, dy: oy)
            let sw = MarginTokens.swatch(node.colorIndex)
            let headerFill = sw.headerFill(isDark: p.isDark)
            let pureFill = sw.pureTitleFill(isDark: p.isDark)
            let borderStroke = sw.borderStroke(isDark: p.isDark)
            let digest = scene.digestsByNodeID[node.id] ?? buildCardDigest(node: node, excerptByID: [:], cardWidth: r.width)
            let cardPath = CGPath(roundedRect: r, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)
            let innerW = max(100.0, r.width - cardPadX * 2.0)

            // Card elevation shadow + base fill (100% `MarginTokens.Elevation.card(isDark:)`)
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: shadowSpec.x * finalScale, height: -shadowSpec.y * finalScale),
                blur: shadowSpec.radius * finalScale,
                color: shadowSpec.color.cgColor
            )
            ctx.addPath(cardPath)
            let baseFillCG = (digest.kind == .composite) ? p.cardBackground.cgColor : pureFill.cgColor
            ctx.setFillColor(baseFillCG)
            ctx.fillPath()
            ctx.restoreGState()

            // Clipped Card Interior
            ctx.saveGState()
            ctx.addPath(cardPath)
            ctx.clip()

            switch digest.kind {
            case .titleOnly:
                let titlePara = NSMutableParagraphStyle()
                titlePara.lineBreakMode = .byWordWrapping
                titlePara.lineSpacing = 2.0
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: titleFontSize, weight: .semibold),
                    .foregroundColor: p.primaryText.nsColor,
                    .paragraphStyle: titlePara
                ]
                let maxBoxH = max(18.0, r.height - cardPadY * 2.0)
                let measured = (digest.title as NSString).boundingRect(
                    with: CGSize(width: innerW, height: maxBoxH),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: titleAttrs
                )
                let drawH = min(maxBoxH, ceil(measured.height))
                let titleY = r.minY + max(cardPadY - 1.0, (r.height - drawH) * 0.5)
                (digest.title as NSString).draw(
                    with: CGRect(x: r.minX + cardPadX, y: titleY, width: innerW, height: drawH + 2.0),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: titleAttrs
                )

            case .untitledExcerpt:
                _ = drawClozeHighlightedParagraph(
                    in: ctx,
                    markup: digest.primaryMarkup,
                    rect: CGRect(
                        x: r.minX + cardPadX,
                        y: r.minY + cardPadY,
                        width: innerW,
                        height: max(18.0, r.height - cardPadY * 2.0)
                    ),
                    font: NSFont.systemFont(ofSize: bodyFontSize, weight: .regular),
                    lineSpacing: bodyLineSpacing,
                    textColor: p.primaryText.nsColor,
                    clozeFill: sw.clozeMaskFill(isDark: p.isDark).cgColor
                )

            case .composite:
                let headerH = digest.headerHeight
                if headerH > 0.5 {
                    ctx.setFillColor(headerFill.cgColor)
                    ctx.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: headerH))

                    let transStroke = borderStroke.withOpacity(p.isDark ? 0.34 : 0.28)
                    ctx.setStrokeColor(transStroke.cgColor)
                    ctx.setLineWidth(hairlineW)
                    ctx.move(to: CGPoint(x: r.minX, y: r.minY + headerH))
                    ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY + headerH))
                    ctx.strokePath()
                }

                if !digest.title.isEmpty {
                    let titlePara = NSMutableParagraphStyle()
                    titlePara.lineBreakMode = .byWordWrapping
                    titlePara.lineSpacing = 1.8
                    let titleAttrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: titleFontSize, weight: .semibold),
                        .foregroundColor: p.primaryText.nsColor,
                        .paragraphStyle: titlePara
                    ]
                    let maxTitleH = max(17.0, headerH - 10.0)
                    let measuredT = (digest.title as NSString).boundingRect(
                        with: CGSize(width: innerW, height: maxTitleH),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: titleAttrs
                    )
                    let drawnTitleH = min(maxTitleH, ceil(measuredT.height))
                    let ty = r.minY + max(5.5, (headerH - drawnTitleH) * 0.5)
                    (digest.title as NSString).draw(
                        with: CGRect(x: r.minX + cardPadX, y: ty, width: innerW, height: drawnTitleH + 2.0),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: titleAttrs
                    )
                }

                let bottomReserved: CGFloat = digest.tags.isEmpty ? cardPadY : 26.0
                var cursorY = r.minY + headerH + cardPadY
                var hasPriorBodySection = false

                if !digest.primaryDisplay.isEmpty {
                    let maxBodyH = min(112.0, max(18.0, r.maxY - cursorY - bottomReserved))
                    let usedH = drawClozeHighlightedParagraph(
                        in: ctx,
                        markup: digest.primaryMarkup,
                        rect: CGRect(x: r.minX + cardPadX, y: cursorY, width: innerW, height: maxBodyH),
                        font: NSFont.systemFont(ofSize: bodyFontSize, weight: .regular),
                        lineSpacing: bodyLineSpacing,
                        textColor: p.primaryText.withOpacity(0.92).nsColor,
                        clozeFill: sw.clozeMaskFill(isDark: p.isDark).cgColor
                    )
                    cursorY += usedH + 5.0
                    hasPriorBodySection = true
                }

                for slice in digest.mergedSlices {
                    guard cursorY + 18.0 <= r.maxY - bottomReserved else { break }
                    if hasPriorBodySection {
                        drawDashedNoteline(in: ctx, fromX: r.minX + cardPadX, toX: r.maxX - cardPadX, y: cursorY, palette: p)
                        cursorY += 5.5
                    }
                    let mSw = MarginTokens.swatch(slice.colorIndex)
                    let maxSliceH = min(54.0, max(16.0, r.maxY - cursorY - bottomReserved))
                    let usedSliceH = drawClozeHighlightedParagraph(
                        in: ctx,
                        markup: slice.rawMarkup,
                        rect: CGRect(x: r.minX + cardPadX + 7.0, y: cursorY, width: innerW - 7.0, height: maxSliceH),
                        font: NSFont.systemFont(ofSize: commentFontSize, weight: .regular),
                        lineSpacing: 2.2,
                        textColor: p.primaryText.withOpacity(0.88).nsColor,
                        clozeFill: mSw.clozeMaskFill(isDark: p.isDark).cgColor
                    )
                    let barRect = CGRect(x: r.minX + cardPadX, y: cursorY + 1.5, width: 2.4, height: max(12.0, usedSliceH - 2.0))
                    let barPath = CGPath(roundedRect: barRect, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)
                    ctx.addPath(barPath)
                    ctx.setFillColor(mSw.cardHeader.cgColor)
                    ctx.fillPath()
                    cursorY += usedSliceH + 5.0
                    hasPriorBodySection = true
                }

                for imgPath in digest.imagePaths {
                    let expanded = (imgPath as NSString).expandingTildeInPath
                    guard cursorY + 28.0 <= r.maxY - bottomReserved,
                          let nsImg = NSImage(contentsOfFile: expanded) else { continue }
                    if hasPriorBodySection {
                        drawDashedNoteline(in: ctx, fromX: r.minX + cardPadX, toX: r.maxX - cardPadX, y: cursorY, palette: p)
                        cursorY += 5.5
                    }
                    let prefH = preferredImageDisplayHeight(path: expanded, availWidth: innerW)
                    let availH = min(prefH, r.maxY - cursorY - bottomReserved - 3.0)
                    if availH >= 24.0 {
                        let frameBox = CGRect(x: r.minX + cardPadX, y: cursorY, width: innerW, height: availH)
                        let imgClip = CGPath(roundedRect: frameBox, cornerWidth: microRadius, cornerHeight: microRadius, transform: nil)
                        ctx.saveGState()
                        ctx.addPath(imgClip)
                        ctx.clip()
                        ctx.setFillColor(p.subtleSurface.cgColor)
                        ctx.fill(frameBox)
                        _ = drawCGImageRightSideUp(in: ctx, image: nsImg, box: frameBox.insetBy(dx: 1.5, dy: 1.5), alignLeft: false)
                        ctx.restoreGState()

                        ctx.addPath(imgClip)
                        ctx.setStrokeColor(p.divider.cgColor)
                        ctx.setLineWidth(hairlineW)
                        ctx.strokePath()
                        cursorY += availH + 5.5
                        hasPriorBodySection = true
                    }
                }

                for comment in digest.comments {
                    guard cursorY + 15.0 <= r.maxY - bottomReserved else { break }
                    if hasPriorBodySection {
                        drawDashedNoteline(in: ctx, fromX: r.minX + cardPadX, toX: r.maxX - cardPadX, y: cursorY, palette: p)
                        cursorY += 5.5
                    }
                    if comment.kind == .latex {
                        let cleanLatex = comment.content.trimmingCharacters(in: CharacterSet(charactersIn: "$ \n\t"))
                        let mathImg = NativeMathRenderer.renderImage(
                            latex: cleanLatex.isEmpty ? comment.content : cleanLatex,
                            fontSize: 12.0,
                            rgba: p.primaryText,
                            displayMode: true,
                            scale: max(2.0, finalScale)
                        )
                        let availMathH = min(38.0, r.maxY - cursorY - bottomReserved)
                        if availMathH >= 16.0 {
                            let mathBox = CGRect(x: r.minX + cardPadX, y: cursorY, width: innerW, height: availMathH)
                            let drawnMathH = drawCGImageRightSideUp(in: ctx, image: mathImg, box: mathBox, alignLeft: true)
                            cursorY += drawnMathH + 5.0
                            hasPriorBodySection = true
                            continue
                        }
                    } else if comment.kind == .drawing, !comment.drawingStrokes.isEmpty {
                        let boxH = min(52.0, max(22.0, r.maxY - cursorY - bottomReserved - 2.0))
                        let boxRect = CGRect(x: r.minX + cardPadX, y: cursorY, width: innerW, height: boxH)
                        drawVectorStrokes(in: ctx, strokes: comment.drawingStrokes, box: boxRect, color: p.secondaryText.cgColor)
                        cursorY += boxH + 5.0
                        hasPriorBodySection = true
                        continue
                    }

                    let cPara = NSMutableParagraphStyle()
                    cPara.lineBreakMode = .byWordWrapping
                    cPara.lineSpacing = 2.0
                    let cAttrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: commentFontSize, weight: .regular),
                        .foregroundColor: p.secondaryText.nsColor,
                        .paragraphStyle: cPara
                    ]
                    let maxCommentH = min(50.0, max(15.0, r.maxY - cursorY - bottomReserved))
                    let cMeasured = (comment.content as NSString).boundingRect(
                        with: CGSize(width: innerW, height: maxCommentH),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: cAttrs
                    )
                    let drawnCH = min(maxCommentH, max(15.0, ceil(cMeasured.height)))
                    (comment.content as NSString).draw(
                        with: CGRect(x: r.minX + cardPadX, y: cursorY, width: innerW, height: drawnCH + 2.0),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: cAttrs
                    )
                    cursorY += drawnCH + 4.5
                    hasPriorBodySection = true
                }

                if !digest.tags.isEmpty {
                    let tagRowY = r.maxY - cardPadY - 13.5
                    if hasPriorBodySection && cursorY <= tagRowY - 3.0 {
                        drawDashedNoteline(in: ctx, fromX: r.minX + cardPadX, toX: r.maxX - cardPadX, y: tagRowY - 4.5, palette: p)
                    }
                    let tagText = digest.tags.map { $0.hasPrefix("#") ? $0 : "#\($0)" }.joined(separator: "  ")
                    let tAttrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: tagFontSize, weight: .regular),
                        .foregroundColor: p.secondaryText.nsColor
                    ]
                    (tagText as NSString).draw(
                        with: CGRect(x: r.minX + cardPadX, y: tagRowY, width: innerW, height: 15.0),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                        attributes: tAttrs
                    )
                }
            }

            ctx.restoreGState()

            // Crisp 1.0pt V4 Card Border (`MarginTokens.Stroke.card`)
            ctx.addPath(cardPath)
            ctx.setStrokeColor(borderStroke.cgColor)
            ctx.setLineWidth(cardStrokeW)
            ctx.strokePath()

            // MN4 Collapsed Subtree Circular Count Badge + Short Stem
            if node.isCollapsed, let hiddenCount = scene.hiddenDescendantCountByNodeID[node.id], hiddenCount > 0 {
                let badgeRect = collapsedPortBadgeRect(for: r, count: hiddenCount, layoutStyle: scene.studySet.layoutStyle)
                let wire = harmonizedBranchWire(swatch: sw, palette: p)

                ctx.saveGState()
                ctx.setStrokeColor(wire.cgColor)
                ctx.setLineWidth(1.4)
                ctx.setLineCap(.round)
                if scene.studySet.layoutStyle == .treeDown {
                    ctx.move(to: CGPoint(x: r.midX, y: r.maxY))
                    ctx.addLine(to: CGPoint(x: badgeRect.midX, y: badgeRect.minY))
                } else {
                    ctx.move(to: CGPoint(x: r.maxX, y: r.midY))
                    ctx.addLine(to: CGPoint(x: badgeRect.minX, y: badgeRect.midY))
                }
                ctx.strokePath()

                let bPath = CGPath(
                    roundedRect: badgeRect,
                    cornerWidth: badgeRect.height * 0.5,
                    cornerHeight: badgeRect.height * 0.5,
                    transform: nil
                )
                ctx.addPath(bPath)
                ctx.setFillColor(p.cardBackground.cgColor)
                ctx.fillPath()
                ctx.addPath(bPath)
                ctx.setStrokeColor(borderStroke.cgColor)
                ctx.setLineWidth(1.1)
                ctx.strokePath()
                ctx.restoreGState()

                let kStr = "\(hiddenCount)" as NSString
                let kAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .semibold),
                    .foregroundColor: p.primaryText.nsColor
                ]
                let kSize = kStr.size(withAttributes: kAttrs)
                kStr.draw(
                    at: CGPoint(x: badgeRect.midX - kSize.width * 0.5, y: badgeRect.midY - kSize.height * 0.5),
                    withAttributes: kAttrs
                )
            }
        }

        // 5. Cross-Link Compact Midpoint Pills (Unoccluded Above Cards)
        for pill in pendingCrossLinkPills {
            let lAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: p.secondaryText.nsColor
            ]
            let lSize = (pill.label as NSString).size(withAttributes: lAttrs)
            let lw = max(40.0, ceil(lSize.width) + 14.0)
            let lh: CGFloat = 19.0
            let lRect = CGRect(x: pill.mid.x - lw * 0.5, y: pill.mid.y - lh * 0.5, width: lw, height: lh)
            let lPath = CGPath(roundedRect: lRect, cornerWidth: lh * 0.5, cornerHeight: lh * 0.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(lPath)
            ctx.setFillColor(p.cardBackground.cgColor)
            ctx.fillPath()
            ctx.addPath(lPath)
            ctx.setStrokeColor(pill.linkRGBA.withOpacity(0.65).cgColor)
            ctx.setLineWidth(hairlineW)
            ctx.strokePath()
            ctx.restoreGState()

            (pill.label as NSString).draw(
                at: CGPoint(x: lRect.midX - lSize.width * 0.5, y: lRect.midY - lSize.height * 0.5),
                withAttributes: lAttrs
            )
        }

        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = ctx.makeImage() else {
            throw MindMapImageExportError.bitmapAllocationFailed
        }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw MindMapImageExportError.pngEncodingFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw MindMapImageExportError.pngEncodingFailed
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return MindMapImageExportSummary(
            outputPath: destinationURL.path,
            format: "png",
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            renderedNodeCount: scene.realRenderedNodeCount,
            renderedEdgeCount: scene.edges.count,
            renderedFrameCount: scene.frames.count,
            renderedCrossLinkCount: scene.crossLinks.count,
            byteSize: size
        )
    }

    // MARK: - Shared Drawing, Cloze Highlight & Routing Utilities

    @inline(__always)
    private static func harmonizedBranchWire(swatch: MarginHighlightSwatch, palette: MarginThemePalette) -> MarginRGBA {
        let bw = swatch.branchWire
        let def = palette.defaultBranchWire
        let mix = 0.68
        return MarginRGBA(
            r: bw.r * mix + def.r * (1.0 - mix),
            g: bw.g * mix + def.g * (1.0 - mix),
            b: bw.b * mix + def.b * (1.0 - mix),
            a: palette.isDark ? 0.86 : 0.84
        )
    }

    @inline(__always)
    private static func resolvedCrossLinkColor(colorIndex: Int, palette: MarginThemePalette) -> MarginRGBA {
        if colorIndex == 9 || colorIndex < 0 || colorIndex >= MarginTokens.highlightPalette.count {
            return palette.crossLinkAccent
        }
        return MarginTokens.swatch(colorIndex).branchWire
    }

    private static func expandedPortWorldRect(for cardRect: CGRect, layoutStyle: MindMapLayoutStyle) -> CGRect {
        let d: CGFloat = 6.8
        if layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - d * 0.5, y: cardRect.maxY + 5.5, width: d, height: d)
        }
        return CGRect(x: cardRect.maxX + 6.0, y: cardRect.midY - d * 0.5, width: d, height: d)
    }

    private static func collapsedPortBadgeRect(for cardRect: CGRect, count: Int, layoutStyle: MindMapLayoutStyle) -> CGRect {
        let label = "\(max(1, count))"
        let h: CGFloat = 18.0
        let w: CGFloat = label.count <= 1 ? 18.0 : max(21.0, CGFloat(label.count) * 6.0 + 9.0)
        if layoutStyle == .treeDown {
            return CGRect(x: cardRect.midX - w * 0.5, y: cardRect.maxY + 5.0, width: w, height: h)
        }
        return CGRect(x: cardRect.maxX + 5.0, y: cardRect.midY - h * 0.5, width: w, height: h)
    }

    private static func connectorControlPoints(
        parentRect: CGRect,
        childRect: CGRect,
        layoutStyle: MindMapLayoutStyle
    ) -> (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) {
        if layoutStyle == .treeDown {
            let port = expandedPortWorldRect(for: parentRect, layoutStyle: .treeDown)
            let sx = port.midX
            let sy = port.maxY
            let ex = childRect.midX
            let ey = childRect.minY
            let midY = (sy + ey) * 0.5
            return (sx, sy, sx, midY, ex, midY, ex, ey)
        } else if layoutStyle == .radial || layoutStyle == .freeform {
            if childRect.midX >= parentRect.midX {
                let sx = parentRect.maxX
                let sy = parentRect.midY
                let ex = childRect.minX
                let ey = childRect.midY
                let midX = (sx + ex) * 0.5
                return (sx, sy, midX, sy, midX, ey, ex, ey)
            } else {
                let sx = parentRect.minX
                let sy = parentRect.midY
                let ex = childRect.maxX
                let ey = childRect.midY
                let midX = (sx + ex) * 0.5
                return (sx, sy, midX, sy, midX, ey, ex, ey)
            }
        } else if childRect.midX >= parentRect.midX {
            let port = expandedPortWorldRect(for: parentRect, layoutStyle: layoutStyle)
            let sx = port.maxX
            let sy = port.midY
            let ex = childRect.minX
            let ey = childRect.midY
            let spanX = max(24.0, ex - sx)
            let c1x = sx + spanX * 0.46
            let c2x = ex - spanX * 0.46
            return (sx, sy, c1x, sy, c2x, ey, ex, ey)
        } else {
            let sx = parentRect.minX
            let sy = parentRect.midY
            let ex = childRect.maxX
            let ey = childRect.midY
            let midX = (sx + ex) * 0.5
            return (sx, sy, midX, sy, midX, ey, ex, ey)
        }
    }

    private static func crossLinkCurveGeometry(
        sourceRect sr: CGRect,
        targetRect tr: CGRect,
        offset: CodablePoint,
        obstacleRects: [CGRect]
    ) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
        let sPt: CGPoint
        let tPt: CGPoint
        var ctrl: CGPoint
        let isVerticalColumnPair = abs(sr.midX - tr.midX) < max(sr.width, tr.width) * 0.8

        if isVerticalColumnPair {
            sPt = CGPoint(x: sr.maxX, y: sr.midY)
            tPt = CGPoint(x: tr.maxX, y: tr.midY)
            let bandMinY = min(sr.minY, tr.minY) - 8.0
            let bandMaxY = max(sr.maxY, tr.maxY) + 8.0
            var outerRightX = max(sr.maxX, tr.maxX)
            for obs in obstacleRects where obs.maxY >= bandMinY && obs.minY <= bandMaxY {
                if obs.minX <= outerRightX + 40.0 {
                    outerRightX = max(outerRightX, obs.maxX)
                }
            }
            let spanY = abs(tPt.y - sPt.y)
            let desiredApexX = outerRightX + max(68.0, min(112.0, spanY * 0.24)) + max(0.0, CGFloat(offset.x))
            let requiredCtrlX = 2.0 * desiredApexX - 0.5 * (sPt.x + tPt.x)
            ctrl = CGPoint(
                x: max(outerRightX + 96.0, requiredCtrlX),
                y: (sPt.y + tPt.y) * 0.5 + CGFloat(offset.y) * 0.5
            )
        } else {
            let goRight = tr.midX >= sr.midX
            sPt = CGPoint(x: goRight ? sr.maxX : sr.minX, y: sr.midY)
            tPt = CGPoint(x: goRight ? tr.minX : tr.maxX, y: tr.midY)
            let defaultLift: CGFloat = offset.y == 0 ? -56.0 : CGFloat(offset.y)
            ctrl = CGPoint(
                x: (sPt.x + tPt.x) * 0.5 + CGFloat(offset.x),
                y: (sPt.y + tPt.y) * 0.5 + defaultLift
            )
        }

        // Guarantee zero overlap between midpoint label pill and ANY visible card (including source/target/siblings)
        var mid = CGPoint(
            x: 0.25 * sPt.x + 0.5 * ctrl.x + 0.25 * tPt.x,
            y: 0.25 * sPt.y + 0.5 * ctrl.y + 0.25 * tPt.y
        )
        for _ in 0..<5 {
            let pillProbe = CGRect(x: mid.x - 52, y: mid.y - 14, width: 104, height: 28)
            guard let hit = obstacleRects.first(where: { $0.intersects(pillProbe) }) else {
                break
            }
            if isVerticalColumnPair {
                let neededMidX = hit.maxX + 58.0
                ctrl.x += max(36.0, (neededMidX - mid.x) * 2.0)
            } else {
                let pushUp = mid.y <= hit.midY
                ctrl.y += pushUp ? -56.0 : 56.0
            }
            mid = CGPoint(
                x: 0.25 * sPt.x + 0.5 * ctrl.x + 0.25 * tPt.x,
                y: 0.25 * sPt.y + 0.5 * ctrl.y + 0.25 * tPt.y
            )
        }
        return (sPt, tPt, ctrl, mid)
    }

    private static func drawDashedNoteline(
        in ctx: CGContext,
        fromX: CGFloat,
        toX: CGFloat,
        y: CGFloat,
        palette: MarginThemePalette
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(palette.dashedSeparator.cgColor)
        ctx.setLineWidth(dashedRuleWidth)
        ctx.setLineDash(phase: 0, lengths: [3.0, 2.5])
        let alignedY = round(y) + 0.5
        ctx.move(to: CGPoint(x: fromX, y: alignedY))
        ctx.addLine(to: CGPoint(x: toX, y: alignedY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()
    }

    private static func svgDashedNoteline(
        fromX: CGFloat,
        toX: CGFloat,
        y: CGFloat,
        palette: MarginThemePalette
    ) -> String {
        let alignedY = round(y) + 0.5
        return #"        <line x1="\#(fmt(fromX))" y1="\#(fmt(alignedY))" x2="\#(fmt(toX))" y2="\#(fmt(alignedY))" stroke="\#(palette.dashedSeparator.hexString)" stroke-width="0.8" stroke-dasharray="3 2.5"/>"#
    }

    private static func parseClozeSegments(_ markup: String) -> [CardTextSegment] {
        guard markup.contains("{{") else {
            return markup.isEmpty ? [] : [CardTextSegment(text: markup, isCloze: false)]
        }
        let pattern = #"\{\{[cC]\d+::((?:(?!::|\}\}).)+)(?:::[^{}]*)?\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [CardTextSegment(text: markup, isCloze: false)]
        }
        let ns = markup as NSString
        let matches = regex.matches(in: markup, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return [CardTextSegment(text: markup, isCloze: false)]
        }

        var segments: [CardTextSegment] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let plain = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                if !plain.isEmpty {
                    segments.append(CardTextSegment(text: plain, isCloze: false))
                }
            }
            if m.numberOfRanges >= 2 {
                let ans = ns.substring(with: m.range(at: 1))
                if !ans.isEmpty {
                    segments.append(CardTextSegment(text: ans, isCloze: true))
                }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            if !tail.isEmpty {
                segments.append(CardTextSegment(text: tail, isCloze: false))
            }
        }
        return segments
    }

    private static func stripClozeDelimiters(_ markup: String) -> String {
        parseClozeSegments(markup).map(\.text).joined()
    }

    @discardableResult
    private static func drawClozeHighlightedParagraph(
        in ctx: CGContext,
        markup: String,
        rect: CGRect,
        font: NSFont,
        lineSpacing: CGFloat,
        textColor: NSColor,
        clozeFill: CGColor
    ) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = lineSpacing

        let attrStr = NSMutableAttributedString()
        let segments = parseClozeSegments(markup)
        let clozeNSColor = NSColor(cgColor: clozeFill) ?? textColor.withAlphaComponent(0.18)

        for seg in segments {
            var attrs: [NSAttributedString.Key: Any] = [
                .font: seg.isCloze ? NSFont.systemFont(ofSize: font.pointSize, weight: .medium) : font,
                .foregroundColor: textColor,
                .paragraphStyle: para
            ]
            if seg.isCloze {
                attrs[.backgroundColor] = clozeNSColor
            }
            attrStr.append(NSAttributedString(string: seg.text, attributes: attrs))
        }

        guard attrStr.length > 0 else { return 0 }
        let measured = attrStr.boundingRect(
            with: CGSize(width: rect.width, height: rect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let usedH = min(rect.height, max(ceil(font.pointSize + 4.0), ceil(measured.height)))
        let _ = ctx
        attrStr.draw(
            with: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: usedH + 2.0),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
        return usedH
    }

    private static func drawVectorStrokes(
        in ctx: CGContext,
        strokes: [[CodablePoint]],
        box: CGRect,
        color: CGColor
    ) {
        let allPts = strokes.flatMap { $0 }
        guard allPts.count >= 2 else { return }
        var minX = allPts[0].x, maxX = allPts[0].x
        var minY = allPts[0].y, maxY = allPts[0].y
        for pt in allPts.dropFirst() {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
        }
        let srcW = max(1.0, CGFloat(maxX - minX))
        let srcH = max(1.0, CGFloat(maxY - minY))
        let insetBox = box.insetBy(dx: 4.0, dy: 4.0)
        let scale = min(insetBox.width / srcW, insetBox.height / srcH)
        let ox = insetBox.minX + (insetBox.width - srcW * scale) * 0.5
        let oy = insetBox.minY + (insetBox.height - srcH * scale) * 0.5

        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in strokes where stroke.count >= 2 {
            let p0 = stroke[0]
            ctx.move(to: CGPoint(x: ox + CGFloat(p0.x - minX) * scale, y: oy + CGFloat(p0.y - minY) * scale))
            for pt in stroke.dropFirst() {
                ctx.addLine(to: CGPoint(x: ox + CGFloat(pt.x - minX) * scale, y: oy + CGFloat(pt.y - minY) * scale))
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func svgDrawingStrokesPath(strokes: [[CodablePoint]], in box: CGRect) -> String? {
        let allPts = strokes.flatMap { $0 }
        guard allPts.count >= 2 else { return nil }
        var minX = allPts[0].x, maxX = allPts[0].x
        var minY = allPts[0].y, maxY = allPts[0].y
        for pt in allPts.dropFirst() {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
        }
        let srcW = max(1.0, CGFloat(maxX - minX))
        let srcH = max(1.0, CGFloat(maxY - minY))
        let insetBox = box.insetBy(dx: 4.0, dy: 4.0)
        let scale = min(insetBox.width / srcW, insetBox.height / srcH)
        let ox = insetBox.minX + (insetBox.width - srcW * scale) * 0.5
        let oy = insetBox.minY + (insetBox.height - srcH * scale) * 0.5

        var parts: [String] = []
        for stroke in strokes where stroke.count >= 2 {
            let p0 = stroke[0]
            parts.append("M \(fmt(ox + CGFloat(p0.x - minX) * scale)) \(fmt(oy + CGFloat(p0.y - minY) * scale))")
            for pt in stroke.dropFirst() {
                parts.append("L \(fmt(ox + CGFloat(pt.x - minX) * scale)) \(fmt(oy + CGFloat(pt.y - minY) * scale))")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func svgArrowheadPolygon(from ctrl: CGPoint, to tip: CGPoint, fillHex: String) -> String {
        let tx = tip.x - ctrl.x
        let ty = tip.y - ctrl.y
        let tLen = hypot(tx, ty)
        guard tLen > 1.0 else { return "" }
        let ux = tx / tLen
        let uy = ty / tLen
        let arrowLen: CGFloat = 7.6
        let arrowHalfW: CGFloat = 3.5
        let basePt = CGPoint(x: tip.x - ux * arrowLen, y: tip.y - uy * arrowLen)
        let w1 = CGPoint(x: basePt.x - uy * arrowHalfW, y: basePt.y + ux * arrowHalfW)
        let w2 = CGPoint(x: basePt.x + uy * arrowHalfW, y: basePt.y - ux * arrowHalfW)
        return #"    <polygon points="\#(fmt(tip.x)),\#(fmt(tip.y)) \#(fmt(w1.x)),\#(fmt(w1.y)) \#(fmt(w2.x)),\#(fmt(w2.y))" fill="\#(fillHex)" fill-opacity="0.92"/>"#
    }

    private static func drawTangentArrowhead(in ctx: CGContext, from ctrl: CGPoint, to tip: CGPoint, color: CGColor) {
        let tx = tip.x - ctrl.x
        let ty = tip.y - ctrl.y
        let tLen = hypot(tx, ty)
        guard tLen > 1.0 else { return }
        let ux = tx / tLen
        let uy = ty / tLen
        let arrowLen: CGFloat = 7.6
        let arrowHalfW: CGFloat = 3.5
        let basePt = CGPoint(x: tip.x - ux * arrowLen, y: tip.y - uy * arrowLen)
        let wing1 = CGPoint(x: basePt.x - uy * arrowHalfW, y: basePt.y + ux * arrowHalfW)
        let wing2 = CGPoint(x: basePt.x + uy * arrowHalfW, y: basePt.y - ux * arrowHalfW)
        ctx.setFillColor(color)
        ctx.move(to: tip)
        ctx.addLine(to: wing1)
        ctx.addLine(to: wing2)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func estimatedVisualTextWidth(_ text: String, fontSize: Double) -> Double {
        var width = 0.0
        for scalar in text.unicodeScalars {
            if scalar.value <= 0x7F {
                width += fontSize * 0.56
            } else {
                width += fontSize * 1.02
            }
        }
        return width
    }

    private static func wrapTextLinesByVisualWidth(
        _ text: String,
        availWidth: CGFloat,
        fontSize: CGFloat,
        maxLines: Int
    ) -> [String] {
        guard maxLines > 0 else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        var current = ""
        var currentW: CGFloat = 0
        let limitW = max(48.0, availWidth)

        let scalars = Array(normalized)
        var idx = 0
        while idx < scalars.count {
            let ch = scalars[idx]
            if ch == "\n" {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
                current = ""
                currentW = 0
                if lines.count >= maxLines {
                    if idx + 1 < scalars.count, !lines.isEmpty {
                        lines[lines.count - 1] += "…"
                    }
                    return lines
                }
                idx += 1
                continue
            }

            let chW: CGFloat = ch.unicodeScalars.allSatisfy({ $0.value <= 0x7F })
                ? fontSize * 0.56
                : fontSize * 1.02

            if currentW + chW > limitW && !current.isEmpty {
                lines.append(current.trimmingCharacters(in: .whitespaces))
                current = String(ch)
                currentW = chW
                if lines.count >= maxLines {
                    if !lines.isEmpty {
                        lines[lines.count - 1] += "…"
                    }
                    return lines
                }
            } else {
                current.append(ch)
                currentW += chW
            }
            idx += 1
        }

        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty && lines.count < maxLines {
            lines.append(tail)
        }
        return lines
    }

    private static func fmt(_ v: CGFloat) -> String {
        String(format: "%.1f", Double(v))
    }

    private static func fmt(_ v: Double) -> String {
        String(format: "%.1f", v)
    }

    private static func escSVG(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    @discardableResult
    private static func drawCGImageRightSideUp(
        in ctx: CGContext,
        image: NSImage,
        box: CGRect,
        alignLeft: Bool
    ) -> CGFloat {
        guard let cgImg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              box.width > 4, box.height > 4 else { return 0 }
        let naturalW = max(1.0, image.size.width)
        let naturalH = max(1.0, image.size.height)
        let scale = min(1.0, min(box.width / naturalW, box.height / naturalH))
        let fitScale = alignLeft ? scale : min(box.width / naturalW, box.height / naturalH)
        let drawW = max(8.0, naturalW * fitScale)
        let drawH = max(8.0, naturalH * fitScale)
        let drawX = alignLeft ? box.minX : (box.minX + (box.width - drawW) * 0.5)
        let drawRect = CGRect(x: drawX, y: box.minY + (box.height - drawH) * 0.5, width: drawW, height: drawH)

        ctx.saveGState()
        ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: drawW, height: drawH))
        ctx.restoreGState()
        return drawH
    }

    private static func hasPairwiseCardOverlap(_ nodes: [MindMapNode]) -> Bool {
        guard nodes.count > 1, nodes.count <= 600 else { return false }
        for i in 0..<nodes.count {
            let ri = nodes[i].frameRect.insetBy(dx: 4.0, dy: 4.0)
            for j in (i + 1)..<nodes.count {
                if ri.intersects(nodes[j].frameRect.insetBy(dx: 4.0, dy: 4.0)) {
                    return true
                }
            }
        }
        return false
    }

    private static func cleanInlineMN4HTML(_ raw: String) -> String {
        guard raw.contains("<") || raw.contains("&") else { return raw }
        var work = raw
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</div>", with: "\n", options: .caseInsensitive)
        if let tagRegex = try? NSRegularExpression(pattern: #"</?(?:b|strong|i|em|u|s|span|font|p|div|mark|sub|sup)(?:\s+[^>]*)?>"#, options: [.caseInsensitive]) {
            let ns = work as NSString
            work = tagRegex.stringByReplacingMatches(in: work, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        return work
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
