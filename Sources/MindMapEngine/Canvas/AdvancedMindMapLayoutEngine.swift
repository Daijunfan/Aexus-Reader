import Foundation
import CoreGraphics
import CoreText
import AppKit
import MarginCore
import XmindCore

// MARK: - Layout Primitives & Immutable Snapshot (`MindMapCanvasSnapshot`)

public struct MindMapRoutedConnector: Identifiable, Hashable, Sendable {
    public enum ConnectorKind: String, Hashable, Sendable {
        case cubicBezier
        case taperedBezier
        case verticalElbow
        case frameworkStem
    }

    public let id: String
    public let parentID: String
    public let childID: String
    public let start: CGPoint
    public let control1: CGPoint
    public let control2: CGPoint
    public let end: CGPoint
    public let colorIndex: Int
    public let depth: Int
    public let lineWidth: CGFloat
    public let kind: ConnectorKind

    public var boundingBox: CGRect {
        let minX = min(min(start.x, end.x), min(control1.x, control2.x)) - lineWidth - 4
        let maxX = max(max(start.x, end.x), max(control1.x, control2.x)) + lineWidth + 4
        let minY = min(min(start.y, end.y), min(control1.y, control2.y)) - lineWidth - 4
        let maxY = max(max(start.y, end.y), max(control1.y, control2.y)) + lineWidth + 4
        return CGRect(x: minX, y: minY, width: max(1, maxX - minX), height: max(1, maxY - minY))
    }
}

/// MarginNote 4 classic Framework mode curly brace (`{`) + chapter group box.
public struct MindMapFrameworkGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let parentID: String
    public let braceStart: CGPoint
    public let braceTip: CGPoint
    public let braceTop: CGPoint
    public let braceBottom: CGPoint
    public let containerRect: CGRect
    public let colorIndex: Int
    public let depth: Int
}

public struct MindMapResolvedFrame: Identifiable, Hashable, Sendable {
    public let id: String
    public let frame: MindMapFrame
    public let worldRect: CGRect
    public let headerRect: CGRect
}

public struct MindMapResolvedCrossLink: Identifiable, Hashable, Sendable {
    public let id: String
    public let link: CrossLink
    public let start: CGPoint
    public let control1: CGPoint
    public let control2: CGPoint
    public let end: CGPoint
    public let midPoint: CGPoint
    public let labelPillRect: CGRect
    public let boundingBox: CGRect
}

/// Complete, thread-safe layout & spatial index snapshot for 120Hz rendering and hit-testing.
public struct MindMapCanvasSnapshot: Sendable {
    public let layoutStyle: MindMapLayoutStyle
    public let activeChildMindMapOwnerID: String?
    public let focusedRootNodeID: String?
    public let visibleNodes: [MindMapNode]
    public let nodeByID: [String: MindMapNode]
    public let nodeRects: [String: CGRect]
    public let nodeDepths: [String: Int]
    public let hiddenDescendantCounts: [String: Int]
    public let childIDsByParent: [String: [String]]
    public let connectors: [MindMapRoutedConnector]
    public let frameworkGroups: [MindMapFrameworkGroup]
    public let resolvedFrames: [MindMapResolvedFrame]
    public let resolvedCrossLinks: [MindMapResolvedCrossLink]
    public let nodeSpatialIndex: RTreeSpatialIndex<String>
    public let connectorSpatialIndex: RTreeSpatialIndex<String>
    public let connectorByID: [String: MindMapRoutedConnector]
    public let worldBounds: CGRect

    public static let empty = MindMapCanvasSnapshot(
        layoutStyle: .treeRight,
        activeChildMindMapOwnerID: nil,
        focusedRootNodeID: nil,
        visibleNodes: [],
        nodeByID: [:],
        nodeRects: [:],
        nodeDepths: [:],
        hiddenDescendantCounts: [:],
        childIDsByParent: [:],
        connectors: [],
        frameworkGroups: [],
        resolvedFrames: [],
        resolvedCrossLinks: [],
        nodeSpatialIndex: RTreeSpatialIndex(),
        connectorSpatialIndex: RTreeSpatialIndex(),
        connectorByID: [:],
        worldBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
    )
}

public typealias MindMapLayoutEngine = AdvancedMindMapLayoutEngine

// MARK: - 5-Mode Deterministic MindMap Layout Engine (`AdvancedMindMapLayoutEngine`)

public enum AdvancedMindMapLayoutEngine {

    public static let minCardWidth: CGFloat = 148
    public static let maxCardWidth: CGFloat = 296
    /// Frozen V4 horizontal parent-to-child breathing gap (`01_ANTI_KNOCKOFF_LEDGER.md` LANE_7 #3: `54pt`)
    public static let horizontalTreeGap: CGFloat = 54
    /// Frozen V4 vertical sibling breathing gap (`01_ANTI_KNOCKOFF_LEDGER.md` LANE_7 #3: `18pt`)
    public static let verticalSiblingGap: CGFloat = 18
    public static let rootTreeGapY: CGFloat = 54
    public static let treeDownGapX: CGFloat = 22
    public static let treeDownGapY: CGFloat = 54
    public static let frameworkBraceWidth: CGFloat = 20
    public static let frameworkColumnGap: CGFloat = 48
    public static let frameworkInnerPadding: CGFloat = 14

    /// Compatibility entry for the builtin batch coordinate calculator.
    /// Provider selection belongs to MindMapEngineServices and the GUI snapshot path.
    public static func computeLayout(
        style: MindMapLayoutStyle,
        nodes: [MindMapNode],
        origin: CGPoint = CGPoint(x: 80, y: 120)
    ) -> [MindMapNode] {
        computeBuiltinLayout(style: style, nodes: nodes, origin: origin)
    }

    private struct BuiltinLayoutCacheEntry {
        let style: MindMapLayoutStyle
        let origin: CGPoint
        let nodes: [MindMapNode]
        let laidOut: [MindMapNode]
    }
    private final class BuiltinLayoutCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [BuiltinLayoutCacheEntry] = []

        func lookup(style: MindMapLayoutStyle, origin: CGPoint, nodes: [MindMapNode]) -> [MindMapNode]? {
            lock.lock()
            defer { lock.unlock() }
            for i in stride(from: entries.count - 1, through: 0, by: -1) {
                let e = entries[i]
                if e.style == style && e.origin == origin && e.nodes == nodes {
                    return e.laidOut
                }
            }
            return nil
        }

        func store(style: MindMapLayoutStyle, origin: CGPoint, nodes: [MindMapNode], laidOut: [MindMapNode]) {
            lock.lock()
            defer { lock.unlock() }
            if entries.count >= 4 {
                entries.removeFirst()
            }
            entries.append(BuiltinLayoutCacheEntry(style: style, origin: origin, nodes: nodes, laidOut: laidOut))
        }
    }
    private static let builtinLayoutCache = BuiltinLayoutCache()

    /// Builtin-only fallback for layout strategies; never consults the provider registry.
    public static func computeBuiltinLayout(
        style: MindMapLayoutStyle,
        nodes: [MindMapNode],
        origin: CGPoint = CGPoint(x: 80, y: 120)
    ) -> [MindMapNode] {
        guard !nodes.isEmpty else { return [] }
        if style == .freeform { return nodes }
        if let cached = builtinLayoutCache.lookup(style: style, origin: origin, nodes: nodes) {
            return cached
        }
        let snapshot = buildLayoutSnapshot(
            nodes: nodes,
            frames: [],
            crossLinks: [],
            layoutStyle: style,
            originOffset: origin,
            useRegisteredLayoutStrategies: false,
            includeRenderArtifacts: false
        )
        let laidOut = nodes.map { node in
            var copy = node
            if let r = snapshot.nodeRects[node.id] {
                copy.x = Double(r.origin.x)
                copy.y = Double(r.origin.y)
                copy.width = Double(r.size.width)
                copy.height = Double(r.size.height)
            }
            return copy
        }
        builtinLayoutCache.store(style: style, origin: origin, nodes: nodes, laidOut: laidOut)
        return laidOut
    }

    private static let cachedTitleFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardTitle, weight: .semibold)
    private static let cachedBodyFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardBody, weight: .regular)
    private static let cachedCommentFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.subbarTitle, weight: .regular)

    private struct CardMeasureKey: Hashable {
        let title: String
        let bodyText: String
        let widthBucket: Int
        let isRoot: Bool
        let hasChildMap: Bool
        let hasSource: Bool
        let hasTags: Bool
        let imagePath: String
        let commentsFingerprint: Int
    }

    private final class CardMeasureCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: [CardMeasureKey: CGSize] = Dictionary(minimumCapacity: 4096)
        private var previous: [CardMeasureKey: CGSize] = [:]
        private let limit = 8192

        func get(_ key: CardMeasureKey) -> CGSize? {
            lock.lock()
            let val = getLocked(key)
            lock.unlock()
            return val
        }

        func set(_ size: CGSize, for key: CardMeasureKey) {
            lock.lock()
            setLocked(size, for: key)
            lock.unlock()
        }

        func measureBatch(
            nodes: [MindMapNode],
            rootIDSet: Set<String>
        ) -> [String: CGSize] {
            var measured: [String: CGSize] = Dictionary(minimumCapacity: nodes.count)
            var misses: [(node: MindMapNode, isRoot: Bool, hasChildMap: Bool, hasSource: Bool, key: CardMeasureKey)] = []

            lock.lock()
            for n in nodes {
                let isRoot = rootIDSet.contains(n.id)
                let hasChildMap = n.hasChildMindMap
                let hasSource = n.documentID != nil || n.excerptID != nil || !n.mergedExcerptIDs.isEmpty
                let key = AdvancedMindMapLayoutEngine.makeCardMeasureKey(
                    for: n,
                    isRoot: isRoot,
                    hasChildMap: hasChildMap,
                    hasSource: hasSource
                )
                if let hit = getLocked(key) {
                    measured[n.id] = hit
                } else {
                    misses.append((n, isRoot, hasChildMap, hasSource, key))
                }
            }
            lock.unlock()

            guard !misses.isEmpty else { return measured }
            var computed: [(id: String, key: CardMeasureKey, size: CGSize)] = []
            computed.reserveCapacity(misses.count)
            for item in misses {
                let sz = AdvancedMindMapLayoutEngine.computeUncachedCardSize(
                    for: item.node,
                    isRoot: item.isRoot,
                    hasChildMap: item.hasChildMap,
                    hasSource: item.hasSource
                )
                measured[item.node.id] = sz
                computed.append((item.node.id, item.key, sz))
            }

            lock.lock()
            for entry in computed {
                setLocked(entry.size, for: entry.key)
            }
            lock.unlock()
            return measured
        }

        private func getLocked(_ key: CardMeasureKey) -> CGSize? {
            if let hit = current[key] { return hit }
            if let hit = previous[key] {
                setLocked(hit, for: key)
                return hit
            }
            return nil
        }

        private func setLocked(_ size: CGSize, for key: CardMeasureKey) {
            if current.count >= limit {
                previous = current
                current.removeAll(keepingCapacity: true)
            }
            current[key] = size
        }
    }

    private static let cardMeasureCache = CardMeasureCache()

    @inline(__always)
    private static func makeCardMeasureKey(
        for node: MindMapNode,
        isRoot: Bool,
        hasChildMap: Bool,
        hasSource: Bool
    ) -> CardMeasureKey {
        let commentsFingerprint: Int
        if node.comments.isEmpty {
            commentsFingerprint = 0
        } else {
            var commentHasher = Hasher()
            commentHasher.combine(node.comments.count)
            for c in node.comments {
                commentHasher.combine(c.kind)
                commentHasher.combine(c.content)
                commentHasher.combine(c.imagePath)
            }
            commentsFingerprint = commentHasher.finalize()
        }
        return CardMeasureKey(
            title: node.title,
            bodyText: node.bodyText,
            widthBucket: Int((node.width * 10.0).rounded()),
            isRoot: isRoot,
            hasChildMap: hasChildMap,
            hasSource: hasSource,
            hasTags: !node.tags.isEmpty,
            imagePath: node.imagePath ?? "",
            commentsFingerprint: commentsFingerprint
        )
    }

    /// Computes 1:1 MarginNote 4 card geometry using exact CoreText `CTFramesetter` metrics synchronized
    /// with `MN4NodeCardRenderer` & `MindMapCardBitmapCache`:
    /// - `.titleOnly`: Full-pastel card (`12pt × 9pt` padding, `13pt .semibold` title).
    /// - `.composite`: Dual-band card (`13pt .semibold` header + `12pt .regular` body up to 6 lines/para + `0.8pt` dashed separators + plain `11pt` `#tags`).
    public static func measureCardSize(for node: MindMapNode, isRoot: Bool = false) -> CGSize {
        let hasChildMap = node.hasChildMindMap
        let hasSource = node.documentID != nil || node.excerptID != nil || !node.mergedExcerptIDs.isEmpty
        let cacheKey = makeCardMeasureKey(for: node, isRoot: isRoot, hasChildMap: hasChildMap, hasSource: hasSource)
        if let cached = cardMeasureCache.get(cacheKey) {
            return cached
        }
        let computed = computeUncachedCardSize(for: node, isRoot: isRoot, hasChildMap: hasChildMap, hasSource: hasSource)
        cardMeasureCache.set(computed, for: cacheKey)
        return computed
    }

    private static func computeUncachedCardSize(
        for node: MindMapNode,
        isRoot: Bool,
        hasChildMap: Bool,
        hasSource: Bool
    ) -> CGSize {
        let kind = MN4NodeCardRenderer.classify(node: node)
        let rawTitle = MN4NodeCardRenderer.cleanTitle(of: node)
        let insetTotal = MN4NodeCardRenderer.cardInset * 2.0
        let padX = MN4NodeCardRenderer.horizontalPadding
        let titleFont = cachedTitleFont
        let bodyFont = cachedBodyFont
        let commentFont = cachedCommentFont
        let childIconReserve: CGFloat = hasChildMap || hasSource ? 20.0 : 0.0

        switch kind {
        case .titleOnly:
            let displayTitle = rawTitle.isEmpty ? "新建卡片" : rawTitle
            let singleMetrics = MN4NodeCardRenderer.measureSingleLineMetrics(displayTitle, font: titleFont)
            let singleLineW = singleMetrics.width

            let width: CGFloat
            if node.width > 252.0 {
                width = min(maxCardWidth, CGFloat(node.width))
            } else {
                let desiredW = singleLineW + padX * 2.0 + insetTotal + childIconReserve + 4.0
                width = max(isRoot ? 156.0 : 140.0, min(isRoot ? 264.0 : 244.0, ceil(desiredW)))
            }

            let availTitleW = max(56.0, width - insetTotal - padX * 2.0 - childIconReserve - 2.0)
            let measuredHeight: CGFloat
            if !displayTitle.utf8.contains(0x0A) && singleMetrics.rawWidth <= availTitleW - 2.0 {
                measuredHeight = singleMetrics.lineHeight
            } else {
                measuredHeight = MN4NodeCardRenderer.measureWrappedPlainHeight(
                    displayTitle,
                    width: availTitleW,
                    font: titleFont,
                    lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                    maxLines: 3
                ).height
            }
            let mathExtra = estimateInlineMathExtraHeight(in: rawTitle, maxExtra: 14.0)
            let height = max(
                36.0,
                min(96.0, ceil(measuredHeight + MN4NodeCardRenderer.pureTitleVerticalPadding * 2.0 + insetTotal + mathExtra))
            )
            return CGSize(width: ceil(width), height: height)

        case .composite:
            let baseWidth = max(238.0, min(maxCardWidth, CGFloat(node.width)))
            let width: CGFloat = isRoot ? max(baseWidth, 252.0) : baseWidth
            let contentWidth = max(140.0, width - insetTotal - padX * 2.0)
            let availTitleW = max(56.0, contentWidth - childIconReserve - 2.0)

            let primaryImagePath = MN4NodeCardRenderer.effectivePrimaryImagePath(for: node)
            let visibleComments = MN4NodeCardRenderer.visibleComments(for: node)

            let headerH: CGFloat
            if !rawTitle.isEmpty {
                let measuredTitle = MN4NodeCardRenderer.measureWrappedPlainHeight(
                    rawTitle,
                    width: availTitleW,
                    font: titleFont,
                    lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                    maxLines: 2
                )
                let mathExtra = estimateInlineMathExtraHeight(in: rawTitle, maxExtra: 14.0)
                headerH = ceil(measuredTitle.height + MN4NodeCardRenderer.compositeHeaderVerticalPadding * 2.0 + mathExtra)
            } else if hasChildMap {
                headerH = 24.0
            } else {
                // Keep the measured height aligned with the excerpt title rail.
                headerH = 12.0
            }

            var bodyH: CGFloat = MN4NodeCardRenderer.compositeBodyVerticalPadding
            var drewAbove = false

            // Measure with conservative `-8pt` width margin so `.semibold` cloze/bold tokens never wrap onto an unbudgeted line
            let safeMeasureWidth = max(120.0, contentWidth - 8.0)

            let distinctExcerpt = MN4NodeCardRenderer.cleanDistinctExcerpt(of: node)
            if !distinctExcerpt.isEmpty {
                let paragraphs = MN4NodeCardRenderer.splitExcerptParagraphs(distinctExcerpt)
                var remainingLines = 16
                for (pIdx, para) in paragraphs.prefix(5).enumerated() {
                    guard remainingLines > 0 else { break }
                    if pIdx > 0 {
                        bodyH += 10.5
                    }
                    let maxParaLines = paragraphs.count == 1 ? min(remainingLines, 7) : min(remainingLines, 6)
                    let measuredPara = MN4NodeCardRenderer.measureWrappedPlainHeight(
                        para,
                        width: safeMeasureWidth,
                        font: bodyFont,
                        lineSpacing: MN4NodeCardRenderer.bodyLineSpacing,
                        maxLines: maxParaLines
                    )
                    bodyH += measuredPara.height
                    remainingLines = max(0, remainingLines - measuredPara.lineCount)
                }
                bodyH += estimateInlineMathExtraHeight(in: distinctExcerpt, maxExtra: 22.0)
                drewAbove = true
            }

            if let imgPath = primaryImagePath {
                if drewAbove { bodyH += 10.5 }
                if let px = MN4NodeCardRenderer.cachedImagePixelSize(atPath: imgPath), px.width > 0 {
                    bodyH += min(104.0, max(52.0, round(contentWidth * (px.height / px.width))))
                } else {
                    bodyH += 82.0
                }
                drewAbove = true
            }

            if !visibleComments.isEmpty {
                if drewAbove { bodyH += 10.5 }
                for (cIdx, c) in visibleComments.prefix(3).enumerated() {
                    if cIdx > 0 { bodyH += 9.5 }
                    switch c.kind {
                    case .latex:
                        bodyH += 25.0
                    case .drawing:
                        bodyH += 24.0
                    case .image:
                        if let p = c.imagePath, !p.isEmpty,
                           let px = MN4NodeCardRenderer.cachedImagePixelSize(atPath: p), px.width > 0 {
                            let ch = min(76.0, max(44.0, round(min(96.0, contentWidth) * (px.height / px.width))))
                            bodyH += ch + 2.0
                        } else {
                            bodyH += ((c.imagePath?.isEmpty == false) ? 50.0 : 18.0)
                        }
                    case .markdown, .plainText:
                        let cleaned = c.content
                            .replacingOccurrences(of: "\r\n", with: "\n")
                            .split(separator: "\n", omittingEmptySubsequences: true)
                            .map { line -> String in
                                var s = line.trimmingCharacters(in: .whitespaces)
                                if s.hasPrefix("> ") {
                                    s = String(s.dropFirst(2))
                                } else if s.hasPrefix("- ") {
                                    s = "• " + String(s.dropFirst(2))
                                }
                                return s
                            }
                            .joined(separator: "\n")
                        let measuredComment = MN4NodeCardRenderer.measureWrappedPlainHeight(
                            cleaned,
                            width: safeMeasureWidth,
                            font: commentFont,
                            lineSpacing: MN4NodeCardRenderer.commentLineSpacing,
                            maxLines: 4
                        )
                        let mathExtra = estimateInlineMathExtraHeight(in: cleaned, maxExtra: 10.0)
                        bodyH += measuredComment.height + mathExtra
                    }
                }
                if visibleComments.count > 3 {
                    bodyH += 17.0
                }
                drewAbove = true
            }

            if !node.tags.isEmpty {
                if drewAbove {
                    bodyH += 10.5
                }
                bodyH += 15.0
            }

            bodyH += MN4NodeCardRenderer.compositeBodyVerticalPadding + 6.0
            let clampedHeight = max(44.0, min(460.0, ceil(headerH + bodyH + insetTotal)))
            return CGSize(width: ceil(width), height: clampedHeight)
        }
    }

    // MARK: - Ancestor / Descendant Hierarchy Guards & Safe Merge Resolution

    private static func effectiveAncestorID(of node: MindMapNode?) -> String? {
        guard let node else { return nil }
        let candidate = node.parentID ?? node.childMindMapOwnerID
        return (candidate == node.id) ? nil : candidate
    }

    /// Returns `true` if `candidateDescendantID` lies strictly inside `ancestorID`'s descendant or child-mindmap subtree.
    public static func isDescendant(
        _ candidateDescendantID: String,
        of ancestorID: String,
        in nodes: [MindMapNode]
    ) -> Bool {
        guard candidateDescendantID != ancestorID else { return false }
        let nodeByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var cursor: String? = effectiveAncestorID(of: nodeByID[candidateDescendantID])
        var visited = Set<String>([candidateDescendantID])
        var depthGuard = 0
        while let current = cursor, depthGuard < 512 {
            if current == ancestorID {
                return true
            }
            if !visited.insert(current).inserted {
                break
            }
            cursor = effectiveAncestorID(of: nodeByID[current])
            depthGuard += 1
        }
        return false
    }

    /// Resolves a cycle-safe merge plan that never merges an ancestor (or Child MindMap owner) node into one of its own descendants/members.
    public static func resolveSafeMergePlan(
        selectedIDs: [String],
        preferredTargetID: String?,
        in nodes: [MindMapNode]
    ) -> (targetID: String, sourceIDs: [String])? {
        let nodeByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var orderedUnique: [String] = []
        var seen = Set<String>()
        for id in selectedIDs where nodeByID[id] != nil && seen.insert(id).inserted {
            orderedUnique.append(id)
        }
        guard orderedUnique.count >= 2 else { return nil }
        let selectedSet = Set(orderedUnique)

        func hasSelectedAncestor(_ id: String) -> Bool {
            var cur = effectiveAncestorID(of: nodeByID[id])
            var visited = Set<String>([id])
            var steps = 0
            while let pid = cur, steps < 512 {
                if selectedSet.contains(pid) { return true }
                if !visited.insert(pid).inserted { break }
                cur = effectiveAncestorID(of: nodeByID[pid])
                steps += 1
            }
            return false
        }

        func treeDepth(_ id: String) -> Int {
            var d = 0
            var cur = effectiveAncestorID(of: nodeByID[id])
            var visited = Set<String>([id])
            while let pid = cur, d < 512 {
                if !visited.insert(pid).inserted { break }
                d += 1
                cur = effectiveAncestorID(of: nodeByID[pid])
            }
            return d
        }

        let targetID: String
        if let pref = preferredTargetID,
           selectedSet.contains(pref),
           !hasSelectedAncestor(pref) {
            targetID = pref
        } else {
            let nonDescendants = orderedUnique.filter { !hasSelectedAncestor($0) }
            let pool = nonDescendants.isEmpty ? orderedUnique : nonDescendants
            targetID = pool.min { a, b in
                let da = treeDepth(a)
                let db = treeDepth(b)
                if da != db { return da < db }
                return (orderedUnique.firstIndex(of: a) ?? 0) < (orderedUnique.firstIndex(of: b) ?? 0)
            } ?? orderedUnique[0]
        }

        let safeSources = orderedUnique.filter { srcID in
            srcID != targetID && !isDescendant(targetID, of: srcID, in: nodes)
        }
        guard !safeSources.isEmpty else { return nil }
        return (targetID: targetID, sourceIDs: safeSources)
    }

    public static func visualCharacterUnits(_ text: String) -> Int {
        var normalized = ClozeMarkupProjection.strip(text)
        if normalized.contains("**") {
            normalized = normalized.replacingOccurrences(of: "**", with: "")
        }
        if normalized.contains("__") {
            normalized = normalized.replacingOccurrences(of: "__", with: "")
        }
        if normalized.contains("`") {
            normalized = normalized.replacingOccurrences(of: "`", with: "")
        }
        var units = 0
        for scalar in normalized.unicodeScalars {
            if scalar.value >= 0x2E80 {
                units += 2
            } else if scalar == "\n" {
                units += 18
            } else {
                units += 1
            }
        }
        return max(1, units / 2 + (units % 2))
    }

    private static func estimateInlineMathExtraHeight(in text: String, maxExtra: CGFloat) -> CGFloat {
        guard NativeMathInlineTokenizer.containsMathDelimiters(text) else { return 0 }
        let tokens = NativeMathInlineTokenizer.tokenize(text, parseInlineCode: false)
        var extra: CGFloat = 0
        for tok in tokens {
            if case .math(let latex, let displayMode) = tok {
                if displayMode || latex.contains("\\begin{") || latex.contains("\\sum") || latex.contains("\\int") {
                    extra = max(extra, maxExtra)
                } else if latex.contains("\\frac") || latex.contains("\\sqrt") || latex.contains("\\widehat") || latex.contains("\\overline") {
                    extra = max(extra, min(maxExtra, 12))
                } else {
                    extra = max(extra, min(maxExtra, 6))
                }
            }
        }
        return extra
    }

    // MARK: - Main Snapshot Builder

    public static func buildSnapshot(
        nodes: [MindMapNode],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        layoutStyle: MindMapLayoutStyle,
        activeChildMindMapOwnerID: String? = nil,
        focusedRootNodeID: String? = nil,
        dragOverrides: [String: CGPoint] = [:],
        frameRectOverrides: [String: CGRect] = [:],
        originOffset: CGPoint = CGPoint(x: 80, y: 80),
        useRegisteredLayoutStrategies: Bool = true
    ) -> MindMapCanvasSnapshot {
        buildLayoutSnapshot(
            nodes: nodes,
            frames: frames,
            crossLinks: crossLinks,
            layoutStyle: layoutStyle,
            activeChildMindMapOwnerID: activeChildMindMapOwnerID,
            focusedRootNodeID: focusedRootNodeID,
            dragOverrides: dragOverrides,
            frameRectOverrides: frameRectOverrides,
            originOffset: originOffset,
            useRegisteredLayoutStrategies: useRegisteredLayoutStrategies,
            includeRenderArtifacts: true
        )
    }

    private static func buildLayoutSnapshot(
        nodes: [MindMapNode],
        frames: [MindMapFrame],
        crossLinks: [CrossLink],
        layoutStyle: MindMapLayoutStyle,
        activeChildMindMapOwnerID: String? = nil,
        focusedRootNodeID: String? = nil,
        dragOverrides: [String: CGPoint] = [:],
        frameRectOverrides: [String: CGRect] = [:],
        originOffset: CGPoint = CGPoint(x: 80, y: 80),
        useRegisteredLayoutStrategies: Bool = true,
        includeRenderArtifacts: Bool = true
    ) -> MindMapCanvasSnapshot {
        guard !nodes.isEmpty else {
            return .empty
        }

        let rawScopedNodes: [MindMapNode]
        if let ownerID = activeChildMindMapOwnerID {
            rawScopedNodes = nodes.filter { $0.id == ownerID || $0.childMindMapOwnerID == ownerID }
        } else if nodes.contains(where: { $0.childMindMapOwnerID != nil }) {
            rawScopedNodes = nodes.filter { $0.childMindMapOwnerID == nil }
        } else {
            rawScopedNodes = nodes
        }

        let scopedNodes: [MindMapNode]
        if rawScopedNodes.contains(where: { !$0.linkedNodeIDs.isEmpty }) {
            let allStudySetNodeIDs = Set(nodes.map(\.id))
            scopedNodes = rawScopedNodes.map { raw in
                guard !raw.linkedNodeIDs.isEmpty else { return raw }
                var copy = raw
                copy.linkedNodeIDs = MindMapCardBitmapCache.validLinkedNodeIDs(for: raw, validNodeIDs: allStudySetNodeIDs)
                return copy
            }
        } else {
            scopedNodes = rawScopedNodes
        }

        guard !scopedNodes.isEmpty else {
            return MindMapCanvasSnapshot(
                layoutStyle: layoutStyle,
                activeChildMindMapOwnerID: activeChildMindMapOwnerID,
                focusedRootNodeID: focusedRootNodeID,
                visibleNodes: [],
                nodeByID: [:],
                nodeRects: [:],
                nodeDepths: [:],
                hiddenDescendantCounts: [:],
                childIDsByParent: [:],
                connectors: [],
                frameworkGroups: [],
                resolvedFrames: [],
                resolvedCrossLinks: [],
                nodeSpatialIndex: RTreeSpatialIndex(),
                connectorSpatialIndex: RTreeSpatialIndex(),
                connectorByID: [:],
                worldBounds: CGRect(x: 0, y: 0, width: 800, height: 600)
            )
        }

        var fullNodeByID: [String: MindMapNode] = [:]
        fullNodeByID.reserveCapacity(scopedNodes.count)
        for n in scopedNodes { fullNodeByID[n.id] = n }

        var allChildrenByParent: [String: [MindMapNode]] = [:]
        var rootCandidates: [MindMapNode] = []

        for node in scopedNodes {
            if let pid = node.parentID,
               pid != node.id,
               fullNodeByID[pid] != nil,
               !(activeChildMindMapOwnerID != nil && node.id == activeChildMindMapOwnerID) {
                allChildrenByParent[pid, default: []].append(node)
            } else {
                rootCandidates.append(node)
            }
        }

        let nodeComparator: (MindMapNode, MindMapNode) -> Bool = { a, b in
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id < b.id
        }
        rootCandidates.sort(by: nodeComparator)
        for key in allChildrenByParent.keys {
            allChildrenByParent[key]?.sort(by: nodeComparator)
        }

        if let focusID = focusedRootNodeID, let focusNode = fullNodeByID[focusID] {
            rootCandidates = [focusNode]
        }

        var visibleNodes: [MindMapNode] = []
        visibleNodes.reserveCapacity(scopedNodes.count)
        var visibleNodeSet = Set<String>()
        var nodeDepths: [String: Int] = [:]
        var hiddenCounts: [String: Int] = [:]
        var visibleChildrenByParent: [String: [String]] = [:]

        func countAllDescendants(of id: String, visited: inout Set<String>) -> Int {
            guard !visited.contains(id) else { return 0 }
            visited.insert(id)
            guard let kids = allChildrenByParent[id], !kids.isEmpty else { return 0 }
            var total = kids.count
            for k in kids {
                total += countAllDescendants(of: k.id, visited: &visited)
            }
            return total
        }

        func visitVisible(_ node: MindMapNode, depth: Int) {
            guard !visibleNodeSet.contains(node.id) else { return }
            visibleNodeSet.insert(node.id)
            visibleNodes.append(node)
            nodeDepths[node.id] = depth

            let kids = allChildrenByParent[node.id] ?? []
            if node.isCollapsed && !kids.isEmpty {
                var visited = Set<String>()
                hiddenCounts[node.id] = countAllDescendants(of: node.id, visited: &visited)
                visibleChildrenByParent[node.id] = []
                return
            }
            if node.hasChildMindMap && activeChildMindMapOwnerID != node.id && !kids.isEmpty {
                var visited = Set<String>()
                hiddenCounts[node.id] = countAllDescendants(of: node.id, visited: &visited)
                visibleChildrenByParent[node.id] = []
                return
            }

            var vKids: [String] = []
            vKids.reserveCapacity(kids.count)
            for child in kids where !visibleNodeSet.contains(child.id) {
                vKids.append(child.id)
                visitVisible(child, depth: depth + 1)
            }
            visibleChildrenByParent[node.id] = vKids
        }

        for root in rootCandidates {
            visitVisible(root, depth: 0)
        }

        if focusedRootNodeID == nil && visibleNodes.count < scopedNodes.count {
            var suppressedByCollapse = Set<String>()
            func markHiddenSubtree(_ id: String) {
                for k in allChildrenByParent[id] ?? [] where !suppressedByCollapse.contains(k.id) {
                    suppressedByCollapse.insert(k.id)
                    markHiddenSubtree(k.id)
                }
            }
            for n in visibleNodes where (n.isCollapsed || (n.hasChildMindMap && activeChildMindMapOwnerID != n.id)) {
                markHiddenSubtree(n.id)
            }
            for n in scopedNodes where !visibleNodeSet.contains(n.id) && !suppressedByCollapse.contains(n.id) {
                rootCandidates.append(n)
                visitVisible(n, depth: 0)
            }
        }

        var visibleByID: [String: MindMapNode] = [:]
        visibleByID.reserveCapacity(visibleNodes.count)
        let rootIDSet = Set(rootCandidates.map(\.id))
        for n in visibleNodes {
            visibleByID[n.id] = n
        }
        let measuredSizes = cardMeasureCache.measureBatch(nodes: visibleNodes, rootIDSet: rootIDSet)

        var crossLinkedPairs = Set<String>()
        if !crossLinks.isEmpty {
            for l in crossLinks where l.sourceNodeID != l.targetNodeID {
                crossLinkedPairs.insert("\(l.sourceNodeID)|\(l.targetNodeID)")
                crossLinkedPairs.insert("\(l.targetNodeID)|\(l.sourceNodeID)")
            }
        }

        var directFrameIDsByNode: [String: Set<String>] = [:]
        if !frames.isEmpty {
            for f in frames {
                for nid in f.nodeIDs where visibleByID[nid] != nil {
                    directFrameIDsByNode[nid, default: []].insert(f.id)
                }
            }
        }
        var subtreeFrameIDsByNode: [String: Set<String>] = [:]
        if !directFrameIDsByNode.isEmpty {
            func collectSubtreeFrames(_ id: String) -> Set<String> {
                if let cached = subtreeFrameIDsByNode[id] { return cached }
                var acc = directFrameIDsByNode[id] ?? []
                for kid in visibleChildrenByParent[id] ?? [] {
                    acc.formUnion(collectSubtreeFrames(kid))
                }
                subtreeFrameIDsByNode[id] = acc
                return acc
            }
            for r in rootCandidates {
                _ = collectSubtreeFrames(r.id)
            }
        }

        var nodeRects: [String: CGRect] = [:]
        nodeRects.reserveCapacity(visibleNodes.count)
        var connectors: [MindMapRoutedConnector] = []
        var frameworkGroups: [MindMapFrameworkGroup] = []

        switch layoutStyle {
        case .treeRight:
            layoutTreeRight(
                roots: rootCandidates.map(\.id),
                childrenByParent: visibleChildrenByParent,
                nodeByID: visibleByID,
                sizes: measuredSizes,
                depths: nodeDepths,
                subtreeFrames: subtreeFrameIDsByNode,
                crossLinkedPairs: crossLinkedPairs,
                origin: originOffset,
                buildConnectors: includeRenderArtifacts,
                nodeRects: &nodeRects,
                connectors: &connectors
            )

        case .framework:
            layoutFramework(
                roots: rootCandidates.map(\.id),
                childrenByParent: visibleChildrenByParent,
                nodeByID: visibleByID,
                sizes: measuredSizes,
                depths: nodeDepths,
                subtreeFrames: subtreeFrameIDsByNode,
                origin: originOffset,
                nodeRects: &nodeRects,
                connectors: &connectors,
                frameworkGroups: &frameworkGroups
            )

        case .treeDown:
            layoutTreeDown(
                roots: rootCandidates.map(\.id),
                childrenByParent: visibleChildrenByParent,
                nodeByID: visibleByID,
                sizes: measuredSizes,
                depths: nodeDepths,
                subtreeFrames: subtreeFrameIDsByNode,
                origin: originOffset,
                nodeRects: &nodeRects,
                connectors: &connectors
            )

        case .radial:
            layoutRadial(
                roots: rootCandidates.map(\.id),
                childrenByParent: visibleChildrenByParent,
                nodeByID: visibleByID,
                sizes: measuredSizes,
                depths: nodeDepths,
                origin: originOffset,
                nodeRects: &nodeRects,
                connectors: &connectors
            )

        case .freeform:
            layoutFreeform(
                roots: rootCandidates.map(\.id),
                visibleNodes: visibleNodes,
                childrenByParent: visibleChildrenByParent,
                nodeByID: visibleByID,
                sizes: measuredSizes,
                depths: nodeDepths,
                subtreeFrames: subtreeFrameIDsByNode,
                resolveMultiRootOverlaps: dragOverrides.isEmpty && frameRectOverrides.isEmpty,
                nodeRects: &nodeRects,
                connectors: &connectors
            )
        }

        let registeredPositionOverrides = useRegisteredLayoutStrategies
            ? MindMapRegisteredLayoutGeometry.positionOverrides(
                style: layoutStyle,
                visibleNodes: visibleNodes,
                childrenByParent: visibleChildrenByParent,
                nodeRects: nodeRects,
                origin: originOffset
            )
            : nil
        // Explicit interaction coordinates always win over provider coordinates.
        var positionOverrides = dragOverrides
        if let registeredPositionOverrides {
            for (id, point) in registeredPositionOverrides where positionOverrides[id] == nil {
                positionOverrides[id] = point
            }
        }
        let usesCustomCoordinates = registeredPositionOverrides != nil && !positionOverrides.isEmpty
        var customFrameworkGeometryIsValid = true
        if !positionOverrides.isEmpty {
            for (nid, pt) in positionOverrides {
                if var rect = nodeRects[nid] {
                    rect.origin = pt
                    nodeRects[nid] = rect
                }
            }
            connectors = rebuildConnectorsForCurrentRects(
                connectors: connectors,
                nodeRects: nodeRects,
                layoutStyle: layoutStyle
            )
            if usesCustomCoordinates && layoutStyle == .framework {
                if let rebuilt = MindMapRegisteredLayoutGeometry.rebuildFramework(
                    groups: frameworkGroups,
                    connectors: connectors,
                    nodeRects: nodeRects,
                    childrenByParent: visibleChildrenByParent
                ) {
                    frameworkGroups = rebuilt.groups
                    connectors = rebuilt.connectors
                } else {
                    customFrameworkGeometryIsValid = false
                }
            }
        }

        guard includeRenderArtifacts else {
            return MindMapCanvasSnapshot(
                layoutStyle: layoutStyle,
                activeChildMindMapOwnerID: activeChildMindMapOwnerID,
                focusedRootNodeID: focusedRootNodeID,
                visibleNodes: visibleNodes,
                nodeByID: visibleByID,
                nodeRects: nodeRects,
                nodeDepths: nodeDepths,
                hiddenDescendantCounts: hiddenCounts,
                childIDsByParent: visibleChildrenByParent,
                connectors: [],
                frameworkGroups: [],
                resolvedFrames: [],
                resolvedCrossLinks: [],
                nodeSpatialIndex: RTreeSpatialIndex(),
                connectorSpatialIndex: RTreeSpatialIndex(),
                connectorByID: [:],
                worldBounds: .zero
            )
        }

        let isScopedCanvas = (activeChildMindMapOwnerID != nil) || (focusedRootNodeID != nil)
        let canvasScopeNodeIDs: Set<String> = {
            guard !frames.isEmpty else { return [] }
            guard isScopedCanvas else { return Set(scopedNodes.map(\.id)) }
            var allowed = Set<String>()
            var stack = rootCandidates.map(\.id)
            while let cur = stack.popLast() {
                if allowed.insert(cur).inserted {
                    if let kids = allChildrenByParent[cur] {
                        stack.append(contentsOf: kids.map(\.id))
                    }
                }
            }
            return allowed
        }()

        // 1. MindMapFrames (`10pt` rounded dashed container + compact flat pastel header tag strictly above member cards)
        var resolvedFrames: [MindMapResolvedFrame] = []
        if !frames.isEmpty {
            let allNodesByID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let frameHeaderFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .medium)
            resolvedFrames.reserveCapacity(frames.count)

            for frame in frames {
                let effectiveOwnerID: String? = {
                    if let explicitOwner = frame.childMindMapOwnerID {
                        return explicitOwner
                    }
                    guard !frame.nodeIDs.isEmpty else { return nil }
                    var inferredSubOwner: String? = nil
                    for nid in frame.nodeIDs {
                        guard let member = allNodesByID[nid], let mOwner = member.childMindMapOwnerID else {
                            return nil
                        }
                        if let existing = inferredSubOwner {
                            if existing != mOwner { return nil }
                        } else {
                            inferredSubOwner = mOwner
                        }
                    }
                    return inferredSubOwner
                }()

                guard effectiveOwnerID == activeChildMindMapOwnerID else { continue }
                if frame.nodeIDs.isEmpty {
                    guard focusedRootNodeID == nil else { continue }
                } else {
                    guard frame.nodeIDs.allSatisfy({ canvasScopeNodeIDs.contains($0) }) else { continue }
                }

                var unionBox: CGRect = .null
                for nid in frame.nodeIDs {
                    if let r = nodeRects[nid] {
                        unionBox = unionBox.isNull ? r : unionBox.union(r)
                    }
                }
                if !frame.nodeIDs.isEmpty && unionBox.isNull && frameRectOverrides[frame.id] == nil {
                    continue
                }
                let baseRect: CGRect
                if let overriddenRect = frameRectOverrides[frame.id] {
                    baseRect = overriddenRect
                } else if !unionBox.isNull {
                    baseRect = CGRect(
                        x: round(unionBox.minX - 14),
                        y: round(unionBox.minY - 36),
                        width: max(round(unionBox.width + 28), 172),
                        height: max(round(unionBox.height + 50), 84)
                    )
                } else {
                    let explicit = frame.rect.cgRect
                    baseRect = explicit.width > 20 && explicit.height > 20
                        ? explicit
                        : CGRect(x: 40, y: 40, width: 320, height: 200)
                }
                let trimmedFrameTitle = frame.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let titleText = trimmedFrameTitle.isEmpty ? MarginMN4Strings.MindMap.summaryFrame : trimmedFrameTitle
                let pillH: CGFloat = 20.0
                let exactTitleW = MN4NodeCardRenderer.measureSingleLineWidth(titleText, font: frameHeaderFont)
                let pillW = min(max(48, baseRect.width - 20), max(56, exactTitleW + MarginTokens.Spacing.sm * 2.0 + 4.0))
                let rawHeaderY = baseRect.minY + 8.0
                let safeHeaderY = unionBox.isNull ? rawHeaderY : min(rawHeaderY, unionBox.minY - pillH - 8.0)
                let headerRect = CGRect(x: baseRect.minX + 10.0, y: safeHeaderY, width: pillW, height: pillH)
                resolvedFrames.append(MindMapResolvedFrame(id: frame.id, frame: frame, worldRect: baseRect, headerRect: headerRect))
            }
        }

        // 2. Obstacle-Aware Outward-Arching CrossLinks (`M6_M7_round2.md` #1: >= +68pt outward C-arc & universal label anti-collision)
        var resolvedLinks: [MindMapResolvedCrossLink] = []
        if !crossLinks.isEmpty {
        let crossLinkLabelFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.microNumeric, weight: .medium)
        let obstacleRects: [CGRect] = Array(nodeRects.values) + resolvedFrames.map(\.headerRect)
        resolvedLinks.reserveCapacity(crossLinks.count)
        var rightArcLaneCount = 0
        var leftArcLaneCount = 0

        for link in crossLinks {
            guard let srcRect = nodeRects[link.sourceNodeID],
                  let dstRect = nodeRects[link.targetNodeID],
                  link.sourceNodeID != link.targetNodeID else { continue }

            let labelText = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let pillWidth: CGFloat = labelText.isEmpty
                ? 24.0
                : min(200.0, max(44.0, MN4NodeCardRenderer.measureSingleLineWidth(labelText, font: crossLinkLabelFont) + MarginTokens.Spacing.xs * 2.0 + 6.0))
            let pillHeight: CGFloat = 18.0

            let rawOffset = link.controlOffset.cgPoint
            let isUneditedDefaultOffset = hypot(rawOffset.x, rawOffset.y) < 0.5
                || (abs(rawOffset.x) < 0.5 && abs(rawOffset.y - (-40.0)) < 0.5)
            let userOffset = isUneditedDefaultOffset ? CGPoint.zero : rawOffset

            let maxPairWidth = max(srcRect.width, dstRect.width)
            let horizontalProjectionOverlaps = abs(srcRect.midX - dstRect.midX) < maxPairWidth * 0.80
            let columnCenterX = (srcRect.midX + dstRect.midX) * 0.5
            let fullSpanMinY = min(srcRect.minY, dstRect.minY) - 10.0
            let fullSpanMaxY = max(srcRect.maxY, dstRect.maxY) + 10.0

            var sameColumnMaxX = max(srcRect.maxX, dstRect.maxX)
            var sameColumnMinX = min(srcRect.minX, dstRect.minX)
            for (otherID, otherRect) in nodeRects where otherID != link.sourceNodeID && otherID != link.targetNodeID {
                if otherRect.maxY > fullSpanMinY && otherRect.minY < fullSpanMaxY
                    && abs(otherRect.midX - columnCenterX) < max(otherRect.width, maxPairWidth) * 0.80 {
                    sameColumnMaxX = max(sameColumnMaxX, otherRect.maxX)
                    sameColumnMinX = min(sameColumnMinX, otherRect.minX)
                }
            }

            var startPt: CGPoint
            var endPt: CGPoint
            var c1: CGPoint
            var c2: CGPoint
            var midBezier: CGPoint
            let bowsLeft = horizontalProjectionOverlaps && userOffset.x < -40.0
            let bowsRight = horizontalProjectionOverlaps && !bowsLeft

            if bowsRight {
                // Mandatory `M6_M7_round2.md` #1: anchor on right outer edge midpoints `(maxX, midY)`
                // and bow Bezier control points outward >= +78pt (> +68pt) into open right canvas!
                startPt = CGPoint(x: srcRect.maxX, y: srcRect.midY)
                endPt = CGPoint(x: dstRect.maxX, y: dstRect.midY)
                let laneIndex = rightArcLaneCount
                rightArcLaneCount += 1

                let minControlOutward = max(78.0, (pillWidth * 0.5 + 20.0) / 0.75)
                    + CGFloat(laneIndex) * 40.0
                    + max(0.0, userOffset.x - 78.0)
                let ctrlX = sameColumnMaxX + minControlOutward
                let dy = endPt.y - startPt.y
                c1 = CGPoint(x: ctrlX, y: startPt.y + dy * 0.24 + userOffset.y * 0.25)
                c2 = CGPoint(x: ctrlX, y: startPt.y + dy * 0.76 + userOffset.y * 0.25)
                midBezier = CGPoint(
                    x: 0.125 * startPt.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * endPt.x,
                    y: 0.125 * startPt.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * endPt.y
                )
            } else if bowsLeft {
                startPt = CGPoint(x: srcRect.minX, y: srcRect.midY)
                endPt = CGPoint(x: dstRect.minX, y: dstRect.midY)
                let laneIndex = leftArcLaneCount
                leftArcLaneCount += 1

                let minControlOutward = max(78.0, (pillWidth * 0.5 + 20.0) / 0.75)
                    + CGFloat(laneIndex) * 40.0
                    + max(0.0, (-userOffset.x) - 78.0)
                let ctrlX = sameColumnMinX - minControlOutward
                let dy = endPt.y - startPt.y
                c1 = CGPoint(x: ctrlX, y: startPt.y + dy * 0.24 + userOffset.y * 0.25)
                c2 = CGPoint(x: ctrlX, y: startPt.y + dy * 0.76 + userOffset.y * 0.25)
                midBezier = CGPoint(
                    x: 0.125 * startPt.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * endPt.x,
                    y: 0.125 * startPt.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * endPt.y
                )
            } else {
                // Cross-column / general pair: evaluate both outward normal directions & pick collision-free arc
                let srcCenter = CGPoint(x: srcRect.midX, y: srcRect.midY)
                let dstCenter = CGPoint(x: dstRect.midX, y: dstRect.midY)
                startPt = rectPortPoint(rect: srcRect, toward: dstCenter)
                endPt = rectPortPoint(rect: dstRect, toward: srcCenter)

                let dx = endPt.x - startPt.x
                let dy = endPt.y - startPt.y
                let dist = max(40.0, hypot(dx, dy))
                let baseNormalX = -dy / dist
                let baseNormalY = dx / dist
                let midLinear = CGPoint(x: (startPt.x + endPt.x) * 0.5, y: (startPt.y + endPt.y) * 0.5)
                let arcMag = min(115.0, max(52.0, dist * 0.26))

                func overlapPenalty(for candidateMid: CGPoint) -> CGFloat {
                    let testPill = CGRect(
                        x: candidateMid.x - pillWidth * 0.5 - 6.0,
                        y: candidateMid.y - pillHeight * 0.5 - 5.0,
                        width: pillWidth + 12.0,
                        height: pillHeight + 10.0
                    )
                    var penalty: CGFloat = 0
                    for r in obstacleRects where r.intersects(testPill) {
                        let inter = r.intersection(testPill)
                        penalty += inter.width * inter.height + 500.0
                    }
                    return penalty
                }

                let apexPlus: CGPoint
                if hypot(userOffset.x, userOffset.y) >= 1.0 {
                    apexPlus = CGPoint(
                        x: midLinear.x + baseNormalX * arcMag + userOffset.x,
                        y: midLinear.y + baseNormalY * arcMag + userOffset.y
                    )
                } else {
                    let candA = CGPoint(x: midLinear.x + baseNormalX * arcMag, y: midLinear.y + baseNormalY * arcMag)
                    let candB = CGPoint(x: midLinear.x - baseNormalX * arcMag, y: midLinear.y - baseNormalY * arcMag)
                    let penA = overlapPenalty(for: CGPoint(x: (midLinear.x + candA.x) * 0.5, y: (midLinear.y + candA.y) * 0.5)) + (candA.y > midLinear.y ? 10.0 : 0.0)
                    let penB = overlapPenalty(for: CGPoint(x: (midLinear.x + candB.x) * 0.5, y: (midLinear.y + candB.y) * 0.5)) + (candB.y > midLinear.y ? 10.0 : 0.0)
                    apexPlus = penA <= penB ? candA : candB
                }

                c1 = CGPoint(x: (startPt.x + apexPlus.x * 2.0) / 3.0, y: (startPt.y + apexPlus.y * 2.0) / 3.0)
                c2 = CGPoint(x: (endPt.x + apexPlus.x * 2.0) / 3.0, y: (endPt.y + apexPlus.y * 2.0) / 3.0)
                midBezier = CGPoint(
                    x: 0.125 * startPt.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * endPt.x,
                    y: 0.125 * startPt.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * endPt.y
                )
            }

            // Unconditional multi-pass label anti-collision push-out (guarantees zero overlap with ANY visible node or frame header)
            var pillRect = CGRect(
                x: midBezier.x - pillWidth * 0.5,
                y: midBezier.y - pillHeight * 0.5,
                width: pillWidth,
                height: pillHeight
            )
            for _ in 0..<14 {
                let paddedPill = pillRect.insetBy(dx: -6.0, dy: -5.0)
                guard let hitBox = obstacleRects.first(where: { $0.intersects(paddedPill) }) else {
                    break
                }
                let pushRight = (hitBox.maxX + 10.0) - pillRect.minX
                let pushLeft = pillRect.maxX - (hitBox.minX - 10.0)
                let pushUp = pillRect.maxY - (hitBox.minY - 8.0)
                let pushDown = (hitBox.maxY + 8.0) - pillRect.minY

                let delta: CGPoint
                if bowsRight {
                    if hitBox.midX <= sameColumnMaxX + 18.0 {
                        delta = CGPoint(x: max(4.0, pushRight), y: 0)
                    } else if min(pushUp, pushDown) <= pushRight + 12.0 {
                        delta = pushUp <= pushDown
                            ? CGPoint(x: 0, y: -max(4.0, pushUp))
                            : CGPoint(x: 0, y: max(4.0, pushDown))
                    } else {
                        delta = CGPoint(x: max(4.0, pushRight), y: 0)
                    }
                } else if bowsLeft {
                    if hitBox.midX >= sameColumnMinX - 18.0 {
                        delta = CGPoint(x: -max(4.0, pushLeft), y: 0)
                    } else if min(pushUp, pushDown) <= pushLeft + 12.0 {
                        delta = pushUp <= pushDown
                            ? CGPoint(x: 0, y: -max(4.0, pushUp))
                            : CGPoint(x: 0, y: max(4.0, pushDown))
                    } else {
                        delta = CGPoint(x: -max(4.0, pushLeft), y: 0)
                    }
                } else {
                    let candidates: [(CGFloat, CGPoint)] = [
                        (pushRight, CGPoint(x: max(4.0, pushRight), y: 0)),
                        (pushLeft, CGPoint(x: -max(4.0, pushLeft), y: 0)),
                        (pushUp, CGPoint(x: 0, y: -max(4.0, pushUp))),
                        (pushDown, CGPoint(x: 0, y: max(4.0, pushDown)))
                    ]
                    delta = candidates.min(by: { $0.0 < $1.0 })?.1 ?? CGPoint(x: max(4.0, pushRight), y: 0)
                }

                pillRect = pillRect.offsetBy(dx: delta.x, dy: delta.y)
                midBezier = CGPoint(x: pillRect.midX, y: pillRect.midY)
                c1 = CGPoint(x: c1.x + delta.x * 1.333, y: c1.y + delta.y * 1.333)
                c2 = CGPoint(x: c2.x + delta.x * 1.333, y: c2.y + delta.y * 1.333)
            }

            let bbox = CGRect(
                x: min(min(startPt.x, endPt.x), min(c1.x, c2.x)) - 24,
                y: min(min(startPt.y, endPt.y), min(c1.y, c2.y)) - 24,
                width: max(max(startPt.x, endPt.x), max(c1.x, c2.x)) - min(min(startPt.x, endPt.x), min(c1.x, c2.x)) + 48,
                height: max(max(startPt.y, endPt.y), max(c1.y, c2.y)) - min(min(startPt.y, endPt.y), min(c1.y, c2.y)) + 48
            ).union(pillRect.insetBy(dx: -8, dy: -8))

            resolvedLinks.append(
                MindMapResolvedCrossLink(
                    id: link.id,
                    link: link,
                    start: startPt,
                    control1: c1,
                    control2: c2,
                    end: endPt,
                    midPoint: midBezier,
                    labelPillRect: pillRect,
                    boundingBox: bbox
                )
            )
        }
        }

        var nodeEntries: [RTreeSpatialIndex<String>.Entry] = []
        nodeEntries.reserveCapacity(visibleNodes.count)
        var worldBounds: CGRect = .null
        // Keep depth/order bands disjoint even when a map exceeds 10,000 nodes.
        let zStride = max(1, visibleNodes.count)

        for (order, node) in visibleNodes.enumerated() {
            if let rect = nodeRects[node.id] {
                let z = (nodeDepths[node.id] ?? 0) * zStride + order
                nodeEntries.append(.init(id: node.id, rect: rect, zIndex: z))
                var unionTarget = rect
                if let hidden = hiddenCounts[node.id], hidden > 0 {
                    let badgeRect = MN4NodeCardRenderer.collapsedPortBadgeWorldRect(
                        for: rect,
                        count: hidden,
                        layoutStyle: layoutStyle
                    )
                    unionTarget = unionTarget.union(badgeRect)
                }
                worldBounds = worldBounds.isNull ? unionTarget : worldBounds.union(unionTarget)
            }
        }
        for rf in resolvedFrames {
            worldBounds = worldBounds.isNull ? rf.worldRect.union(rf.headerRect) : worldBounds.union(rf.worldRect).union(rf.headerRect)
        }
        for rl in resolvedLinks {
            worldBounds = worldBounds.isNull ? rl.boundingBox : worldBounds.union(rl.boundingBox)
        }
        if usesCustomCoordinates {
            for group in frameworkGroups {
                let extent = MindMapRegisteredLayoutGeometry.bounds(of: group)
                worldBounds = worldBounds.isNull ? extent : worldBounds.union(extent)
            }
        }
        if worldBounds.isNull {
            worldBounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        } else {
            worldBounds = worldBounds.insetBy(dx: -120, dy: -120)
        }

        if usesCustomCoordinates && (!customFrameworkGeometryIsValid
            || !MindMapRegisteredLayoutGeometry.isFiniteGeometry(
                nodeRects: nodeRects,
                connectors: connectors,
                groups: frameworkGroups,
                frames: resolvedFrames,
                links: resolvedLinks,
                worldBounds: worldBounds
            )) {
            // One bounded fallback preserves scope and drag state without reentering a provider.
            return buildSnapshot(
                nodes: nodes,
                frames: frames,
                crossLinks: crossLinks,
                layoutStyle: layoutStyle,
                activeChildMindMapOwnerID: activeChildMindMapOwnerID,
                focusedRootNodeID: focusedRootNodeID,
                dragOverrides: dragOverrides,
                frameRectOverrides: frameRectOverrides,
                originOffset: originOffset,
                useRegisteredLayoutStrategies: false
            )
        }

        var connEntries: [RTreeSpatialIndex<String>.Entry] = []
        connEntries.reserveCapacity(connectors.count)
        var connByID: [String: MindMapRoutedConnector] = [:]
        connByID.reserveCapacity(connectors.count)
        for (idx, conn) in connectors.enumerated() {
            connEntries.append(.init(id: conn.id, rect: conn.boundingBox, zIndex: idx))
            connByID[conn.id] = conn
        }

        return MindMapCanvasSnapshot(
            layoutStyle: layoutStyle,
            activeChildMindMapOwnerID: activeChildMindMapOwnerID,
            focusedRootNodeID: focusedRootNodeID,
            visibleNodes: visibleNodes,
            nodeByID: visibleByID,
            nodeRects: nodeRects,
            nodeDepths: nodeDepths,
            hiddenDescendantCounts: hiddenCounts,
            childIDsByParent: visibleChildrenByParent,
            connectors: connectors,
            frameworkGroups: frameworkGroups,
            resolvedFrames: resolvedFrames,
            resolvedCrossLinks: resolvedLinks,
            nodeSpatialIndex: RTreeSpatialIndex(entries: nodeEntries, maxNodeCapacity: 16),
            connectorSpatialIndex: RTreeSpatialIndex(entries: connEntries, maxNodeCapacity: 16),
            connectorByID: connByID,
            worldBounds: worldBounds
        )
    }

    private static func frameVerticalBoundaryClearance(
        prevID: String,
        currentID: String,
        subtreeFrames: [String: Set<String>]
    ) -> CGFloat {
        guard !subtreeFrames.isEmpty else { return 0 }
        let prevSet = subtreeFrames[prevID] ?? []
        let curSet = subtreeFrames[currentID] ?? []
        var extra: CGFloat = 0
        if !curSet.subtracting(prevSet).isEmpty {
            extra += 46
        }
        if !prevSet.subtracting(curSet).isEmpty {
            extra += 26
        }
        return extra
    }

    private static func frameHorizontalBoundaryClearance(
        prevID: String,
        currentID: String,
        subtreeFrames: [String: Set<String>]
    ) -> CGFloat {
        guard !subtreeFrames.isEmpty else { return 0 }
        let prevSet = subtreeFrames[prevID] ?? []
        let curSet = subtreeFrames[currentID] ?? []
        if !curSet.subtracting(prevSet).isEmpty || !prevSet.subtracting(curSet).isEmpty {
            return 28
        }
        return 0
    }

    // MARK: - Layout 1: `treeRight`

    private static func layoutTreeRight(
        roots: [String],
        childrenByParent: [String: [String]],
        nodeByID: [String: MindMapNode],
        sizes: [String: CGSize],
        depths: [String: Int],
        subtreeFrames: [String: Set<String>],
        crossLinkedPairs: Set<String> = [],
        origin: CGPoint,
        buildConnectors: Bool = true,
        nodeRects: inout [String: CGRect],
        connectors: inout [MindMapRoutedConnector]
    ) {
        var subtreeHeights: [String: CGFloat] = [:]

        func siblingExtraGap(_ prevID: String, _ curID: String) -> CGFloat {
            _ = crossLinkedPairs
            return frameVerticalBoundaryClearance(
                prevID: prevID,
                currentID: curID,
                subtreeFrames: subtreeFrames
            )
        }

        func computeSubtreeHeight(_ id: String) -> CGFloat {
            let ownH = sizes[id]?.height ?? 84
            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else {
                subtreeHeights[id] = ownH
                return ownH
            }
            var childrenTotal: CGFloat = 0
            for (i, kid) in kids.enumerated() {
                if i > 0 {
                    childrenTotal += verticalSiblingGap + siblingExtraGap(kids[i - 1], kid)
                }
                childrenTotal += computeSubtreeHeight(kid)
            }
            let h = max(ownH, childrenTotal)
            subtreeHeights[id] = h
            return h
        }

        for r in roots { _ = computeSubtreeHeight(r) }

        func placeSubtree(_ id: String, leftX: CGFloat, topY: CGFloat) {
            let sz = sizes[id] ?? CGSize(width: 244, height: 84)
            let subH = subtreeHeights[id] ?? sz.height
            let nodeY = topY + (subH - sz.height) * 0.5
            let myRect = CGRect(x: round(leftX), y: round(nodeY), width: sz.width, height: sz.height)
            nodeRects[id] = myRect

            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else { return }

            var childrenSpan: CGFloat = 0
            for (i, k) in kids.enumerated() {
                if i > 0 {
                    childrenSpan += verticalSiblingGap + siblingExtraGap(kids[i - 1], k)
                }
                childrenSpan += subtreeHeights[k] ?? 84
            }

            var childCursorY = topY + (subH - childrenSpan) * 0.5
            let childX = leftX + sz.width + horizontalTreeGap
            let parentDepth = depths[id] ?? 0

            for (i, kid) in kids.enumerated() {
                if i > 0 {
                    childCursorY += siblingExtraGap(kids[i - 1], kid)
                }
                let kSubH = subtreeHeights[kid] ?? 84
                placeSubtree(kid, leftX: childX, topY: childCursorY)
                if buildConnectors, let childRect = nodeRects[kid], let childNode = nodeByID[kid] {
                    let start = MN4NodeCardRenderer.branchDepartureWorldPoint(for: myRect, layoutStyle: .treeRight)
                    let end = CGPoint(x: childRect.minX, y: childRect.midY)
                    let midX = start.x + (end.x - start.x) * 0.48
                    let parentWireColor = nodeByID[id]?.colorIndex ?? childNode.colorIndex
                    connectors.append(
                        MindMapRoutedConnector(
                            id: "\(id)->\(kid)",
                            parentID: id,
                            childID: kid,
                            start: start,
                            control1: CGPoint(x: midX, y: start.y),
                            control2: CGPoint(x: midX, y: end.y),
                            end: end,
                            colorIndex: parentWireColor,
                            depth: parentDepth + 1,
                            lineWidth: parentDepth == 0 ? 1.55 : 1.40,
                            kind: .cubicBezier
                        )
                    )
                }
                childCursorY += kSubH + verticalSiblingGap
            }
        }

        var cursorY: CGFloat = origin.y
        for (i, rootID) in roots.enumerated() {
            if i > 0 {
                cursorY += frameVerticalBoundaryClearance(
                    prevID: roots[i - 1],
                    currentID: rootID,
                    subtreeFrames: subtreeFrames
                )
            }
            placeSubtree(rootID, leftX: origin.x, topY: cursorY)
            cursorY += (subtreeHeights[rootID] ?? 100) + rootTreeGapY
        }
    }

    // MARK: - Layout 2: `framework` (Curly-Brace `{` + Container Box)

    private static func layoutFramework(
        roots: [String],
        childrenByParent: [String: [String]],
        nodeByID: [String: MindMapNode],
        sizes: [String: CGSize],
        depths: [String: Int],
        subtreeFrames: [String: Set<String>],
        origin: CGPoint,
        nodeRects: inout [String: CGRect],
        connectors: inout [MindMapRoutedConnector],
        frameworkGroups: inout [MindMapFrameworkGroup]
    ) {
        var boxSizes: [String: CGSize] = [:]

        func computeFrameworkSize(_ id: String) -> CGSize {
            let own = sizes[id] ?? CGSize(width: 244, height: 84)
            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else {
                boxSizes[id] = own
                return own
            }

            let firstHasFrame = !(subtreeFrames[kids[0]] ?? []).isEmpty
            var maxChildW: CGFloat = 0
            var childrenTotalH: CGFloat = frameworkInnerPadding * 2 + (firstHasFrame ? 40 : 0)
            for (i, kid) in kids.enumerated() {
                if i > 0 {
                    childrenTotalH += verticalSiblingGap + frameVerticalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: kid,
                        subtreeFrames: subtreeFrames
                    )
                }
                let ksz = computeFrameworkSize(kid)
                maxChildW = max(maxChildW, ksz.width)
                childrenTotalH += ksz.height
            }

            let totalW = own.width + frameworkColumnGap + maxChildW + frameworkInnerPadding * 2
            let totalH = max(own.height, childrenTotalH)
            let result = CGSize(width: totalW, height: totalH)
            boxSizes[id] = result
            return result
        }

        for r in roots { _ = computeFrameworkSize(r) }

        func placeFramework(_ id: String, leftX: CGFloat, topY: CGFloat) {
            let own = sizes[id] ?? CGSize(width: 244, height: 84)
            let total = boxSizes[id] ?? own
            let myY = topY + (total.height - own.height) * 0.5
            let myRect = CGRect(x: round(leftX), y: round(myY), width: own.width, height: own.height)
            nodeRects[id] = myRect

            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else { return }

            let firstHasFrame = !(subtreeFrames[kids[0]] ?? []).isEmpty
            var childrenStackH: CGFloat = firstHasFrame ? 40 : 0
            var maxKidW: CGFloat = 0
            for (i, k) in kids.enumerated() {
                if i > 0 {
                    childrenStackH += verticalSiblingGap + frameVerticalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: k,
                        subtreeFrames: subtreeFrames
                    )
                }
                let ksz = boxSizes[k] ?? CGSize(width: 244, height: 84)
                childrenStackH += ksz.height
                maxKidW = max(maxKidW, ksz.width)
            }

            let containerH = childrenStackH + frameworkInnerPadding * 2
            let containerY = topY + (total.height - containerH) * 0.5
            let containerX = leftX + own.width + frameworkColumnGap
            let containerRect = CGRect(
                x: round(containerX),
                y: round(containerY),
                width: round(maxKidW + frameworkInnerPadding * 2),
                height: round(containerH)
            )

            var childY = containerY + frameworkInnerPadding + (firstHasFrame ? 40 : 0)
            for (i, kid) in kids.enumerated() {
                if i > 0 {
                    childY += frameVerticalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: kid,
                        subtreeFrames: subtreeFrames
                    )
                }
                let ksz = boxSizes[kid] ?? CGSize(width: 244, height: 84)
                placeFramework(kid, leftX: containerX + frameworkInnerPadding, topY: childY)
                childY += ksz.height + verticalSiblingGap
            }

            let firstChildRect = nodeRects[kids.first ?? id] ?? containerRect
            let lastChildRect = nodeRects[kids.last ?? id] ?? containerRect
            let braceTopY = min(containerRect.minY + 10, firstChildRect.midY - 8)
            let braceBotY = max(containerRect.maxY - 10, lastChildRect.midY + 8)
            let parentNode = nodeByID[id]
            let colorIdx = parentNode?.colorIndex ?? 7
            let depth = depths[id] ?? 0

            let stemOrigin = MN4NodeCardRenderer.branchDepartureWorldPoint(for: myRect, layoutStyle: .framework)
            let braceTip = CGPoint(x: containerRect.minX - frameworkBraceWidth, y: myRect.midY)
            frameworkGroups.append(
                MindMapFrameworkGroup(
                    id: "fw-\(id)",
                    parentID: id,
                    braceStart: stemOrigin,
                    braceTip: braceTip,
                    braceTop: CGPoint(x: containerRect.minX - 4, y: braceTopY),
                    braceBottom: CGPoint(x: containerRect.minX - 4, y: braceBotY),
                    containerRect: containerRect,
                    colorIndex: colorIdx,
                    depth: depth
                )
            )

            connectors.append(
                MindMapRoutedConnector(
                    id: "\(id)->fw-brace",
                    parentID: id,
                    childID: kids[0],
                    start: stemOrigin,
                    control1: CGPoint(x: (stemOrigin.x + braceTip.x) * 0.5, y: stemOrigin.y),
                    control2: CGPoint(x: (stemOrigin.x + braceTip.x) * 0.5, y: braceTip.y),
                    end: braceTip,
                    colorIndex: colorIdx,
                    depth: depth + 1,
                    lineWidth: 1.50,
                    kind: .frameworkStem
                )
            )
        }

        var cursorY: CGFloat = origin.y
        for (i, rootID) in roots.enumerated() {
            if i > 0 {
                cursorY += frameVerticalBoundaryClearance(
                    prevID: roots[i - 1],
                    currentID: rootID,
                    subtreeFrames: subtreeFrames
                )
            }
            placeFramework(rootID, leftX: origin.x, topY: cursorY)
            cursorY += (boxSizes[rootID]?.height ?? 100) + rootTreeGapY
        }
    }

    // MARK: - Layout 3: `treeDown`

    private static func layoutTreeDown(
        roots: [String],
        childrenByParent: [String: [String]],
        nodeByID: [String: MindMapNode],
        sizes: [String: CGSize],
        depths: [String: Int],
        subtreeFrames: [String: Set<String>],
        origin: CGPoint,
        nodeRects: inout [String: CGRect],
        connectors: inout [MindMapRoutedConnector]
    ) {
        var subtreeWidths: [String: CGFloat] = [:]

        func computeSubtreeWidth(_ id: String) -> CGFloat {
            let ownW = sizes[id]?.width ?? 244
            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else {
                subtreeWidths[id] = ownW
                return ownW
            }
            var totalW: CGFloat = 0
            for (i, k) in kids.enumerated() {
                if i > 0 {
                    totalW += treeDownGapX + frameHorizontalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: k,
                        subtreeFrames: subtreeFrames
                    )
                }
                totalW += computeSubtreeWidth(k)
            }
            let w = max(ownW, totalW)
            subtreeWidths[id] = w
            return w
        }

        for r in roots { _ = computeSubtreeWidth(r) }

        func placeDown(_ id: String, leftX: CGFloat, topY: CGFloat) {
            let sz = sizes[id] ?? CGSize(width: 244, height: 84)
            let subW = subtreeWidths[id] ?? sz.width
            let myX = leftX + (subW - sz.width) * 0.5
            let myRect = CGRect(x: round(myX), y: round(topY), width: sz.width, height: sz.height)
            nodeRects[id] = myRect

            let kids = childrenByParent[id] ?? []
            guard !kids.isEmpty else { return }

            var kidsTotalW: CGFloat = 0
            for (i, k) in kids.enumerated() {
                if i > 0 {
                    kidsTotalW += treeDownGapX + frameHorizontalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: k,
                        subtreeFrames: subtreeFrames
                    )
                }
                kidsTotalW += subtreeWidths[k] ?? 244
            }

            var childX = leftX + (subW - kidsTotalW) * 0.5
            let myFrames = subtreeFrames[id] ?? []
            let anyKidStartsFrame = kids.contains { !(subtreeFrames[$0]?.subtracting(myFrames).isEmpty ?? true) }
            let childY = topY + sz.height + treeDownGapY + (anyKidStartsFrame ? 28 : 0)
            let parentDepth = depths[id] ?? 0

            for (i, kid) in kids.enumerated() {
                if i > 0 {
                    childX += frameHorizontalBoundaryClearance(
                        prevID: kids[i - 1],
                        currentID: kid,
                        subtreeFrames: subtreeFrames
                    )
                }
                let kSubW = subtreeWidths[kid] ?? 244
                placeDown(kid, leftX: childX, topY: childY)
                if let childRect = nodeRects[kid], let childNode = nodeByID[kid] {
                    let start = MN4NodeCardRenderer.branchDepartureWorldPoint(for: myRect, layoutStyle: .treeDown)
                    let end = CGPoint(x: childRect.midX, y: childRect.minY)
                    let midY = start.y + (end.y - start.y) * 0.5
                    let parentWireColor = nodeByID[id]?.colorIndex ?? childNode.colorIndex
                    connectors.append(
                        MindMapRoutedConnector(
                            id: "\(id)->\(kid)",
                            parentID: id,
                            childID: kid,
                            start: start,
                            control1: CGPoint(x: start.x, y: midY),
                            control2: CGPoint(x: end.x, y: midY),
                            end: end,
                            colorIndex: parentWireColor,
                            depth: parentDepth + 1,
                            lineWidth: parentDepth == 0 ? 1.55 : 1.40,
                            kind: .cubicBezier
                        )
                    )
                }
                childX += kSubW + treeDownGapX
            }
        }

        var cursorX: CGFloat = origin.x
        for rootID in roots {
            placeDown(rootID, leftX: cursorX, topY: origin.y)
            cursorX += (subtreeWidths[rootID] ?? 300) + 84
        }
    }

    // MARK: - Layout 4: `radial`

    private static func layoutRadial(
        roots: [String],
        childrenByParent: [String: [String]],
        nodeByID: [String: MindMapNode],
        sizes: [String: CGSize],
        depths: [String: Int],
        origin: CGPoint,
        nodeRects: inout [String: CGRect],
        connectors: inout [MindMapRoutedConnector]
    ) {
        let baseCenterX: CGFloat = max(520, origin.x + 440)
        let baseCenterY: CGFloat = max(420, origin.y + 340)
        var prevTreeMaxX: CGFloat? = nil

        for rootID in roots {
            var treeNodes: [String] = []
            var localDepth: [String: Int] = [:]
            var visited = Set<String>([rootID])
            var queue: [String] = [rootID]
            localDepth[rootID] = 0
            var maxLocalDepth = 0
            var qHead = 0

            while qHead < queue.count {
                let cur = queue[qHead]
                qHead += 1
                treeNodes.append(cur)
                let curD = localDepth[cur] ?? 0
                if curD > maxLocalDepth { maxLocalDepth = curD }
                for kid in (childrenByParent[cur] ?? []) where !visited.contains(kid) {
                    visited.insert(kid)
                    localDepth[kid] = curD + 1
                    queue.append(kid)
                }
            }

            var radialWeights: [String: CGFloat] = [:]
            for u in treeNodes.reversed() {
                let sz = sizes[u] ?? CGSize(width: 244, height: 84)
                let ownExtent = hypot(sz.width, sz.height) + 26.0
                let kids = childrenByParent[u] ?? []
                if kids.isEmpty {
                    radialWeights[u] = max(220.0, ownExtent)
                } else {
                    let sumKids = kids.reduce(CGFloat(0)) { $0 + (radialWeights[$1] ?? 220.0) }
                    radialWeights[u] = max(ownExtent, sumKids)
                }
            }

            var angleStartByID: [String: CGFloat] = [rootID: -.pi * 0.5]
            var angleSpanByID: [String: CGFloat] = [rootID: .pi * 2.0]
            var midAngleByID: [String: CGFloat] = [rootID: -.pi * 0.5]

            for u in treeNodes {
                let kids = childrenByParent[u] ?? []
                guard !kids.isEmpty else { continue }
                let pStart = angleStartByID[u] ?? (-.pi * 0.5)
                let pSpan = angleSpanByID[u] ?? (.pi * 2.0)
                let totalW = max(1.0, kids.reduce(CGFloat(0)) { $0 + (radialWeights[$1] ?? 220.0) })
                var curAngle = pStart
                for kid in kids {
                    let w = radialWeights[kid] ?? 220.0
                    let sliceSpan = pSpan * (w / totalW)
                    angleStartByID[kid] = curAngle
                    angleSpanByID[kid] = sliceSpan
                    midAngleByID[kid] = curAngle + sliceSpan * 0.5
                    curAngle += sliceSpan
                }
            }

            var nodesByDepth: [[String]] = Array(repeating: [], count: maxLocalDepth + 1)
            for u in treeNodes {
                let d = localDepth[u] ?? 0
                nodesByDepth[d].append(u)
            }

            var ringRadii: [CGFloat] = Array(repeating: 0, count: maxLocalDepth + 1)
            let crossRingGap: CGFloat = 36.0
            let sameRingGap: CGFloat = 22.0

            if maxLocalDepth >= 1 {
                for d in 1...maxLocalDepth {
                    let prevNodes = nodesByDepth[d - 1]
                    let curNodes = nodesByDepth[d]
                    guard !curNodes.isEmpty else {
                        ringRadii[d] = ringRadii[d - 1] + 300.0
                        continue
                    }

                    let maxPrevHalfDiag = prevNodes.reduce(CGFloat(0)) { acc, nid in
                        let sz = sizes[nid] ?? CGSize(width: 244, height: 84)
                        return max(acc, 0.5 * hypot(sz.width, sz.height))
                    }
                    let maxCurHalfDiag = curNodes.reduce(CGFloat(0)) { acc, nid in
                        let sz = sizes[nid] ?? CGSize(width: 244, height: 84)
                        return max(acc, 0.5 * hypot(sz.width, sz.height))
                    }

                    var requiredR = max(
                        d == 1 ? 310.0 : (ringRadii[d - 1] + 285.0),
                        ringRadii[d - 1] + maxPrevHalfDiag + maxCurHalfDiag + crossRingGap
                    )

                    if curNodes.count >= 2 {
                        let sortedD = curNodes.sorted { (midAngleByID[$0] ?? 0) < (midAngleByID[$1] ?? 0) }
                        let m = sortedD.count
                        let sumCircumference = sortedD.reduce(CGFloat(0)) { acc, nid in
                            let sz = sizes[nid] ?? CGSize(width: 244, height: 84)
                            return acc + hypot(sz.width, sz.height) + sameRingGap
                        }
                        requiredR = max(requiredR, sumCircumference / (2.0 * .pi))

                        if m <= 128 {
                            for i in 0..<m {
                                let idA = sortedD[i]
                                let szA = sizes[idA] ?? CGSize(width: 244, height: 84)
                                let a = midAngleByID[idA] ?? 0
                                let ca = cos(a), sa = sin(a)
                                for j in (i + 1)..<m {
                                    let idB = sortedD[j]
                                    let szB = sizes[idB] ?? CGSize(width: 244, height: 84)
                                    let b = midAngleByID[idB] ?? 0
                                    let dc = abs(ca - cos(b))
                                    let ds = abs(sa - sin(b))
                                    let rx = dc > 1e-4 ? (0.5 * (szA.width + szB.width) + sameRingGap) / dc : .greatestFiniteMagnitude
                                    let ry = ds > 1e-4 ? (0.5 * (szA.height + szB.height) + sameRingGap) / ds : .greatestFiniteMagnitude
                                    let pairMinR = min(rx, ry)
                                    if pairMinR.isFinite {
                                        requiredR = max(requiredR, pairMinR)
                                    } else {
                                        requiredR = max(requiredR, ringRadii[d - 1] + hypot(szA.width, szA.height) + hypot(szB.width, szB.height) + sameRingGap)
                                    }
                                }
                            }
                        } else {
                            let window = min(m - 1, 24)
                            for i in 0..<m {
                                let idA = sortedD[i]
                                let szA = sizes[idA] ?? CGSize(width: 244, height: 84)
                                let a = midAngleByID[idA] ?? 0
                                let ca = cos(a), sa = sin(a)
                                for step in 1...window {
                                    let idB = sortedD[(i + step) % m]
                                    let szB = sizes[idB] ?? CGSize(width: 244, height: 84)
                                    let b = midAngleByID[idB] ?? 0
                                    let dc = abs(ca - cos(b))
                                    let ds = abs(sa - sin(b))
                                    let rx = dc > 1e-4 ? (0.5 * (szA.width + szB.width) + sameRingGap) / dc : .greatestFiniteMagnitude
                                    let ry = ds > 1e-4 ? (0.5 * (szA.height + szB.height) + sameRingGap) / ds : .greatestFiniteMagnitude
                                    let pairMinR = min(rx, ry)
                                    if pairMinR.isFinite {
                                        requiredR = max(requiredR, pairMinR)
                                    }
                                }
                            }
                        }
                    }

                    ringRadii[d] = ceil(requiredR)
                }
            }

            var localRects: [String: CGRect] = [:]
            localRects.reserveCapacity(treeNodes.count)
            for u in treeNodes {
                let d = localDepth[u] ?? 0
                let sz = sizes[u] ?? (d == 0 ? CGSize(width: 252, height: 92) : CGSize(width: 244, height: 84))
                if d == 0 {
                    localRects[u] = CGRect(
                        x: round(-sz.width * 0.5),
                        y: round(-sz.height * 0.5),
                        width: sz.width,
                        height: sz.height
                    )
                } else {
                    let theta = midAngleByID[u] ?? 0
                    let r = ringRadii[d]
                    let cx = cos(theta) * r
                    let cy = sin(theta) * r
                    localRects[u] = CGRect(
                        x: round(cx - sz.width * 0.5),
                        y: round(cy - sz.height * 0.5),
                        width: sz.width,
                        height: sz.height
                    )
                }
            }

            if treeNodes.count >= 2 && treeNodes.count <= 512 {
                for _ in 0..<8 {
                    var movedAny = false
                    for i in 0..<treeNodes.count {
                        let idA = treeNodes[i]
                        guard let rA = localRects[idA] else { continue }
                        for j in (i + 1)..<treeNodes.count {
                            let idB = treeNodes[j]
                            guard var rB = localRects[idB] else { continue }
                            if rA.insetBy(dx: -4, dy: -4).intersects(rB) {
                                let theta = midAngleByID[idB] ?? atan2(rB.midY, rB.midX)
                                let ux = abs(cos(theta)) < 1e-4 && abs(sin(theta)) < 1e-4 ? 1.0 : cos(theta)
                                let uy = abs(cos(theta)) < 1e-4 && abs(sin(theta)) < 1e-4 ? 0.0 : sin(theta)
                                var step: CGFloat = 12
                                while step <= 4096 && rA.insetBy(dx: -4, dy: -4).intersects(
                                    rB.offsetBy(dx: round(ux * step), dy: round(uy * step))
                                ) {
                                    step += 12
                                }
                                rB.origin.x = round(rB.origin.x + ux * step)
                                rB.origin.y = round(rB.origin.y + uy * step)
                                localRects[idB] = rB
                                movedAny = true
                            }
                        }
                    }
                    if !movedAny { break }
                }
            }

            var localBounds = CGRect.null
            for r in localRects.values {
                localBounds = localBounds.isNull ? r : localBounds.union(r)
            }
            let centerX: CGFloat
            if let prevMax = prevTreeMaxX {
                centerX = round(prevMax + 120.0 - localBounds.minX)
            } else {
                centerX = baseCenterX
            }
            let centerY = baseCenterY
            prevTreeMaxX = centerX + localBounds.maxX

            for u in treeNodes {
                if let lr = localRects[u] {
                    nodeRects[u] = CGRect(
                        x: round(lr.origin.x + centerX),
                        y: round(lr.origin.y + centerY),
                        width: lr.size.width,
                        height: lr.size.height
                    )
                }
            }

            for u in treeNodes {
                guard let myRect = nodeRects[u] else { continue }
                let parentDepth = depths[u] ?? (localDepth[u] ?? 0)
                for kid in (childrenByParent[u] ?? []) {
                    guard let kRect = nodeRects[kid], let childNode = nodeByID[kid] else { continue }
                    let pCenter = CGPoint(x: myRect.midX, y: myRect.midY)
                    let kCenter = CGPoint(x: kRect.midX, y: kRect.midY)
                    let start = rectPortPoint(rect: myRect, toward: kCenter)
                    let end = rectPortPoint(rect: kRect, toward: pCenter)
                    let c1 = CGPoint(x: start.x + (end.x - start.x) * 0.42, y: start.y + (end.y - start.y) * 0.18)
                    let c2 = CGPoint(x: start.x + (end.x - start.x) * 0.68, y: end.y - (end.y - start.y) * 0.18)
                    connectors.append(
                        MindMapRoutedConnector(
                            id: "\(u)->\(kid)",
                            parentID: u,
                            childID: kid,
                            start: start,
                            control1: c1,
                            control2: c2,
                            end: end,
                            colorIndex: childNode.colorIndex,
                            depth: parentDepth + 1,
                            lineWidth: parentDepth == 0 ? 1.55 : 1.40,
                            kind: .cubicBezier
                        )
                    )
                }
            }
        }
    }

    // MARK: - Layout 5: `freeform`

    private static func layoutFreeform(
        roots: [String],
        visibleNodes: [MindMapNode],
        childrenByParent: [String: [String]],
        nodeByID: [String: MindMapNode],
        sizes: [String: CGSize],
        depths: [String: Int],
        subtreeFrames: [String: Set<String>],
        resolveMultiRootOverlaps: Bool,
        nodeRects: inout [String: CGRect],
        connectors: inout [MindMapRoutedConnector]
    ) {
        for node in visibleNodes {
            let sz = sizes[node.id] ?? CGSize(width: 244, height: 84)
            nodeRects[node.id] = CGRect(
                x: round(CGFloat(node.x)),
                y: round(CGFloat(node.y)),
                width: sz.width,
                height: sz.height
            )
        }

        if resolveMultiRootOverlaps && roots.count > 1 {
            var rootMembers: [[String]] = []
            var rootBounds: [CGRect] = []
            for rID in roots {
                var members: [String] = []
                var visited = Set<String>([rID])
                var stack: [String] = [rID]
                var box = CGRect.null
                while let cur = stack.popLast() {
                    members.append(cur)
                    if let r = nodeRects[cur] {
                        box = box.isNull ? r : box.union(r)
                    }
                    for kid in childrenByParent[cur] ?? [] where visited.insert(kid).inserted {
                        stack.append(kid)
                    }
                }
                if !box.isNull {
                    let hasFrame = !(subtreeFrames[rID] ?? []).isEmpty
                    if hasFrame {
                        box = CGRect(
                            x: box.minX - 14,
                            y: box.minY - 36,
                            width: box.width + 28,
                            height: box.height + 50
                        )
                    }
                    rootMembers.append(members)
                    rootBounds.append(box)
                }
            }
            if rootBounds.count > 1 {
                let order = rootBounds.indices.sorted {
                    if abs(rootBounds[$0].minY - rootBounds[$1].minY) > 1.0 {
                        return rootBounds[$0].minY < rootBounds[$1].minY
                    }
                    return rootBounds[$0].minX < rootBounds[$1].minX
                }
                for pos in 1..<order.count {
                    let curIdx = order[pos]
                    var curBox = rootBounds[curIdx]
                    var shiftY: CGFloat = 0
                    for prevPos in 0..<pos {
                        let prevBox = rootBounds[order[prevPos]]
                        let horizOverlap = min(curBox.maxX, prevBox.maxX) - max(curBox.minX, prevBox.minX) > -16.0
                        if horizOverlap && curBox.minY < prevBox.maxY + 24.0 && curBox.maxY > prevBox.minY - 24.0 {
                            let needed = (prevBox.maxY + 24.0) - curBox.minY
                            if needed > shiftY {
                                shiftY = needed
                            }
                        }
                    }
                    if shiftY > 0.5 {
                        let roundedShift = ceil(shiftY)
                        curBox.origin.y += roundedShift
                        rootBounds[curIdx] = curBox
                        for nid in rootMembers[curIdx] {
                            if var nr = nodeRects[nid] {
                                nr.origin.y += roundedShift
                                nodeRects[nid] = nr
                            }
                        }
                    }
                }
            }
        }

        for (pid, kids) in childrenByParent {
            guard let pRect = nodeRects[pid] else { continue }
            let pDepth = depths[pid] ?? 0
            for kid in kids {
                guard let cRect = nodeRects[kid], let cNode = nodeByID[kid] else { continue }
                let pCenter = CGPoint(x: pRect.midX, y: pRect.midY)
                let cCenter = CGPoint(x: cRect.midX, y: cRect.midY)
                let start = rectPortPoint(rect: pRect, toward: cCenter)
                let end = rectPortPoint(rect: cRect, toward: pCenter)
                let dx = end.x - start.x
                let dy = end.y - start.y
                let c1: CGPoint
                let c2: CGPoint
                if abs(dx) >= abs(dy) {
                    c1 = CGPoint(x: start.x + dx * 0.45, y: start.y)
                    c2 = CGPoint(x: start.x + dx * 0.55, y: end.y)
                } else {
                    c1 = CGPoint(x: start.x, y: start.y + dy * 0.45)
                    c2 = CGPoint(x: end.x, y: start.y + dy * 0.55)
                }
                connectors.append(
                    MindMapRoutedConnector(
                        id: "\(pid)->\(kid)",
                        parentID: pid,
                        childID: kid,
                        start: start,
                        control1: c1,
                        control2: c2,
                        end: end,
                        colorIndex: cNode.colorIndex,
                        depth: pDepth + 1,
                        lineWidth: 1.50,
                        kind: .cubicBezier
                    )
                )
            }
        }
    }

    // MARK: - Connector Re-routing & Port Helpers

    private static func rebuildConnectorsForCurrentRects(
        connectors: [MindMapRoutedConnector],
        nodeRects: [String: CGRect],
        layoutStyle: MindMapLayoutStyle
    ) -> [MindMapRoutedConnector] {
        connectors.map { conn in
            guard conn.kind != .frameworkStem,
                  let pRect = nodeRects[conn.parentID],
                  let cRect = nodeRects[conn.childID] else {
                return conn
            }
            let start: CGPoint
            let end: CGPoint
            let c1: CGPoint
            let c2: CGPoint

            switch layoutStyle {
            case .treeDown:
                start = MN4NodeCardRenderer.branchDepartureWorldPoint(for: pRect, layoutStyle: .treeDown)
                end = CGPoint(x: cRect.midX, y: cRect.minY)
                let midY = (start.y + end.y) * 0.5
                c1 = CGPoint(x: start.x, y: midY)
                c2 = CGPoint(x: end.x, y: midY)
            case .radial, .freeform:
                start = rectPortPoint(rect: pRect, toward: CGPoint(x: cRect.midX, y: cRect.midY))
                end = rectPortPoint(rect: cRect, toward: CGPoint(x: pRect.midX, y: pRect.midY))
                c1 = CGPoint(x: start.x + (end.x - start.x) * 0.45, y: start.y)
                c2 = CGPoint(x: start.x + (end.x - start.x) * 0.55, y: end.y)
            case .treeRight, .framework:
                start = MN4NodeCardRenderer.branchDepartureWorldPoint(for: pRect, layoutStyle: layoutStyle)
                end = CGPoint(x: cRect.minX, y: cRect.midY)
                let midX = start.x + (end.x - start.x) * 0.48
                c1 = CGPoint(x: midX, y: start.y)
                c2 = CGPoint(x: midX, y: end.y)
            }

            return MindMapRoutedConnector(
                id: conn.id,
                parentID: conn.parentID,
                childID: conn.childID,
                start: start,
                control1: c1,
                control2: c2,
                end: end,
                colorIndex: conn.colorIndex,
                depth: conn.depth,
                lineWidth: conn.lineWidth,
                kind: conn.kind
            )
        }
    }

    public static func rectPortPoint(rect: CGRect, toward target: CGPoint) -> CGPoint {
        let cx = rect.midX
        let cy = rect.midY
        let dx = target.x - cx
        let dy = target.y - cy
        guard abs(dx) > 0.001 || abs(dy) > 0.001 else {
            return CGPoint(x: rect.maxX, y: cy)
        }
        let hw = max(1, rect.width * 0.5)
        let hh = max(1, rect.height * 0.5)
        let tx = abs(dx) > 0.001 ? hw / abs(dx) : .greatestFiniteMagnitude
        let ty = abs(dy) > 0.001 ? hh / abs(dy) : .greatestFiniteMagnitude
        let t = min(tx, ty)
        return CGPoint(x: cx + dx * t, y: cy + dy * t)
    }
}
