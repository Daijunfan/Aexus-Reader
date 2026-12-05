import Foundation
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import MarginCore
import XmindCore

// MARK: - Three-Tier Level of Detail (`CanvasLODLevel`)

public enum CanvasLODLevel: Int, Comparable, Sendable {
    /// `< 0.24x`: Overview with CoreGraphics dual-band and pastel card blocks.
    case micro = 0
    /// `0.24x ..< 0.42x`: Mid-zoom with a pastel header, title, excerpt preview, and tags.
    case compact = 1
    /// `>= 0.42x`: Detailed cards with themed bodies, cloze, math, images, comments, and tags.
    case highDetail = 2

    public static func < (lhs: CanvasLODLevel, rhs: CanvasLODLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public static func resolve(for zoomScale: CGFloat) -> CanvasLODLevel {
        if zoomScale < 0.24 {
            return .micro
        } else if zoomScale < 0.42 {
            return .compact
        } else {
            return .highDetail
        }
    }

    /// Quantizes continuous zoom `0.1x ... 4.0x` into discrete crisp Retina raster buckets
    /// so continuous trackpad pinch-zoom reuses cached textures without per-frame re-rasterization,
    /// while upgrading resolution at higher zoom so text is razor-sharp up to `4.0x`.
    public static func quantizedRasterScale(zoomScale: CGFloat, backingScale: CGFloat) -> CGFloat {
        let bucket: CGFloat
        if zoomScale < 0.72 {
            bucket = 0.75
        } else if zoomScale <= 1.15 {
            bucket = 1.0
        } else if zoomScale <= 1.85 {
            bucket = 1.75
        } else if zoomScale <= 2.85 {
            bucket = 2.75
        } else {
            bucket = 4.0
        }
        return bucket * max(1.0, min(3.0, backingScale))
    }
}

// MARK: - Sub-Card Hit Zones

public enum MindMapCardHitPart: Equatable, Sendable {
    case body
    case sourcePageBadge
    case childMindMapBadge
    case collapseToggle
    case quickAddChildPort
}

// MARK: - Retina Card Bitmap LRU Cache & 1:1 MarginNote 4 CoreText Rasterizer

public final class MindMapCardBitmapCache {

    /// Retained card textures include their paper shadow so scrolling never
    /// recomputes a Gaussian blur for every visible card on every frame.
    public static let imagePadding: CGFloat = 12

    public struct CacheKey: Hashable {
        public let nodeID: String
        public let contentSignature: Int
        public let theme: ThemePreset
        public let isDark: Bool
        public let lod: CanvasLODLevel
        public let rasterScaleTenths: Int
        public let widthInt: Int
        public let heightInt: Int
        public let recallMasked: Bool

        public init(
            nodeID: String,
            contentSignature: Int,
            theme: ThemePreset,
            lod: CanvasLODLevel,
            rasterScaleTenths: Int,
            widthInt: Int,
            heightInt: Int,
            recallMasked: Bool,
            isDark: Bool? = nil
        ) {
            self.nodeID = nodeID
            self.contentSignature = contentSignature
            self.theme = theme
            self.isDark = isDark ?? MarginTokens.palette(for: theme).isDark
            self.lod = lod
            self.rasterScaleTenths = rasterScaleTenths
            self.widthInt = widthInt
            self.heightInt = heightInt
            self.recallMasked = recallMasked
        }
    }

    private final class LRUNode {
        let key: CacheKey
        let image: CGImage
        let byteCost: Int
        let pendingThumbnailPaths: Set<String>
        weak var prev: LRUNode?
        var next: LRUNode?

        init(key: CacheKey, image: CGImage, byteCost: Int, thumbnailUsage: CardThumbnailUsage) {
            self.key = key
            self.image = image
            self.byteCost = byteCost
            self.pendingThumbnailPaths = thumbnailUsage.pendingPaths
        }
    }

    private struct CardThumbnailUsage {
        var pendingPaths: Set<String> = []
    }

    private struct ThumbnailEntry {
        let image: CGImage
        let byteCost: Int
        var lastAccess: UInt64
    }

    // Card bookkeeping belongs to its drawing context; workers only touch thumbnail
    // state under thumbLock. Interactive cache callbacks are delivered on the main queue.
    private var map: [CacheKey: LRUNode] = [:]
    private var head: LRUNode?
    private var tail: LRUNode?
    private var recordingThumbnailUsage: CardThumbnailUsage?
    let maxCardCount = 1024
    /// Retained card raster bytes, excluding thumbnails and temporary rendering buffers.
    private(set) public var totalByteCost: Int = 0
    /// Successful card rasterizations, retained across cache invalidation for draw diagnostics.
    private(set) var rasterizationCount: UInt64 = 0
    public let maxByteCost: Int
    public let maxThumbnailByteCost: Int

    private let thumbLock = NSLock()
    private let thumbnailQueue = DispatchQueue(label: "com.aexus.marginreader.card-thumbnails", qos: .userInitiated)
    private let maxPendingThumbnails = 64
    private let maxFailedThumbnails = 128
    private var thumbCache: [String: ThumbnailEntry] = [:]
    private var thumbInFlight: [String: UInt64] = [:]
    private var failedThumbnailDeadlines: [String: TimeInterval] = [:]
    private var completedThumbnailPaths: Set<String> = []
    private var thumbnailNotificationScheduled = false
    private var thumbByteCost = 0
    private var thumbAccessSequence: UInt64 = 0
    private var thumbnailGeneration: UInt64 = 0
    public var synchronousDecodeThumbnails: Bool = false
    /// A batch of dependent card entries has already been invalidated before this callback.
    public var onAsyncThumbnailDecoded: (() -> Void)?

    public init(maxByteCost: Int = 96 * 1024 * 1024) {
        let cardBudget = max(32 * 1024 * 1024, maxByteCost)
        self.maxByteCost = cardBudget
        self.maxThumbnailByteCost = min(16 * 1024 * 1024, cardBudget / 4)
    }

    deinit {
        invalidateCardBitmaps()
    }

    public var cachedCardCount: Int { map.count }

    public var totalThumbnailByteCost: Int {
        thumbLock.lock()
        defer { thumbLock.unlock() }
        return thumbByteCost
    }

    /// Invalidates card rasters while retaining decoded thumbnails needed by the next draw.
    public func invalidateCardBitmaps() {
        var current = head
        while let node = current {
            current = node.next
            node.prev = nil
            node.next = nil
        }
        map.removeAll(keepingCapacity: false)
        head = nil
        tail = nil
        totalByteCost = 0
    }

    /// Clears retained images and prevents earlier thumbnail requests from repopulating them.
    public func removeAll() {
        invalidateCardBitmaps()
        thumbLock.lock()
        thumbnailGeneration &+= 1
        thumbCache.removeAll(keepingCapacity: false)
        thumbInFlight.removeAll(keepingCapacity: false)
        failedThumbnailDeadlines.removeAll(keepingCapacity: false)
        completedThumbnailPaths.removeAll(keepingCapacity: false)
        thumbnailNotificationScheduled = false
        thumbByteCost = 0
        thumbAccessSequence = 0
        thumbLock.unlock()
    }

    // MARK: - Content Signature

    public static func validLinkedNodeIDs(for node: MindMapNode, validNodeIDs: Set<String>?) -> [String] {
        guard !node.linkedNodeIDs.isEmpty else { return [] }
        var seen = Set<String>()
        var filtered: [String] = []
        filtered.reserveCapacity(node.linkedNodeIDs.count)
        for id in node.linkedNodeIDs where id != node.id {
            if let validNodeIDs, !validNodeIDs.contains(id) {
                continue
            }
            if seen.insert(id).inserted {
                filtered.append(id)
            }
        }
        return filtered
    }

    public static func signature(
        for node: MindMapNode,
        hiddenDescendantCount: Int,
        isRoot: Bool,
        validNodeIDs: Set<String>? = nil
    ) -> Int {
        var hasher = Hasher()
        hasher.combine(node.title)
        hasher.combine(node.bodyText)
        hasher.combine(node.colorIndex)
        hasher.combine(node.pageIndex)
        hasher.combine(node.documentID)
        hasher.combine(node.imagePath)
        hasher.combine(node.hasChildMindMap)
        hasher.combine(node.isCollapsed)
        hasher.combine(node.mergedExcerptIDs.count)
        hasher.combine(validLinkedNodeIDs(for: node, validNodeIDs: validNodeIDs))
        hasher.combine(node.tags)
        hasher.combine(hiddenDescendantCount)
        hasher.combine(isRoot)
        for c in node.comments {
            hasher.combine(c.id)
            hasher.combine(c.kind)
            hasher.combine(c.content)
            hasher.combine(c.imagePath)
            hasher.combine(c.drawingStrokes.count)
            for stroke in c.drawingStrokes {
                hasher.combine(stroke.count)
                for pt in stroke {
                    hasher.combine(Int((pt.x * 10.0).rounded()))
                    hasher.combine(Int((pt.y * 10.0).rounded()))
                }
            }
        }
        return hasher.finalize()
    }

    // MARK: - O(1) Lookup & Frame-Budgeted Rasterization

    /// Matches the explicit row stride used by renderAndCache, including row padding.
    static func rasterByteCost(cardSize: CGSize, rasterScaleTenths: Int) -> Int? {
        guard let dimensions = rasterDimensions(
            cardSize: cardSize, rasterScaleTenths: rasterScaleTenths
        ) else { return nil }
        return dimensions.bytesPerRow * dimensions.height
    }

    private static func rasterDimensions(
        cardSize: CGSize, rasterScaleTenths: Int
    ) -> (width: Int, height: Int, bytesPerRow: Int)? {
        let scale = CGFloat(rasterScaleTenths) / 10.0
        guard scale.isFinite, scale > 0,
              cardSize.width.isFinite, cardSize.width > 0,
              cardSize.height.isFinite, cardSize.height > 0 else { return nil }
        // Clamp before Int conversion; the positive product may overflow to infinity.
        let width = Int(max(16, min(2048, ceil((cardSize.width + imagePadding * 2) * scale))))
        let height = Int(max(16, min(2048, ceil((cardSize.height + imagePadding * 2) * scale))))
        let bytesPerRow = ((width * 4 + 63) / 64) * 64
        return (width: width, height: height, bytesPerRow: bytesPerRow)
    }

    public func cachedImage(for key: CacheKey) -> CGImage? {
        guard let entry = map[key] else { return nil }
        moveToFront(entry)
        return entry.image
    }

    public func renderAndCache(
        key: CacheKey,
        node: MindMapNode,
        cardSize: CGSize,
        palette: MarginThemePalette,
        hiddenDescendantCount: Int,
        isRoot: Bool,
        validNodeIDs: Set<String>? = nil
    ) -> CGImage? {
        let resolvedKey: CacheKey
        if key.theme == palette.preset && key.isDark == palette.isDark {
            resolvedKey = key
        } else {
            resolvedKey = CacheKey(
                nodeID: key.nodeID,
                contentSignature: key.contentSignature,
                theme: palette.preset,
                lod: key.lod,
                rasterScaleTenths: key.rasterScaleTenths,
                widthInt: key.widthInt,
                heightInt: key.heightInt,
                recallMasked: key.recallMasked,
                isDark: palette.isDark
            )
        }

        if let hit = cachedImage(for: resolvedKey) {
            return hit
        }

        guard let dimensions = Self.rasterDimensions(
            cardSize: cardSize, rasterScaleTenths: resolvedKey.rasterScaleTenths
        ) else { return nil }
        let pixelW = dimensions.width
        let pixelH = dimensions.height
        let effectiveScaleX = CGFloat(pixelW) / max(1, cardSize.width + Self.imagePadding * 2)
        let effectiveScaleY = CGFloat(pixelH) / max(1, cardSize.height + Self.imagePadding * 2)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: dimensions.bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(pixelH))
        ctx.scaleBy(x: effectiveScaleX, y: -effectiveScaleY)
        ctx.translateBy(x: Self.imagePadding, y: Self.imagePadding)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let previousThumbnailUsage = recordingThumbnailUsage
        recordingThumbnailUsage = CardThumbnailUsage()
        defer { recordingThumbnailUsage = previousThumbnailUsage }
        let localBounds = CGRect(origin: .zero, size: cardSize)
        if resolvedKey.lod != .micro {
            MN4NodeCardRenderer.drawCardAmbientShadow(
                for: localBounds.insetBy(dx: 0.6, dy: 0.6), in: ctx, palette: palette
            )
        }
        drawCardVectorContent(
            in: ctx,
            bounds: localBounds,
            node: node,
            palette: palette,
            lod: resolvedKey.lod,
            hiddenDescendantCount: hiddenDescendantCount,
            isRoot: isRoot,
            recallMasked: resolvedKey.recallMasked,
            rasterScale: max(2.0, min(4.0, effectiveScaleX)),
            validNodeIDs: validNodeIDs
        )

        guard let cgImage = ctx.makeImage() else { return nil }
        rasterizationCount &+= 1
        let cost = cgImage.bytesPerRow * cgImage.height
        let lruNode = LRUNode(
            key: resolvedKey,
            image: cgImage,
            byteCost: cost,
            thumbnailUsage: recordingThumbnailUsage ?? CardThumbnailUsage()
        )
        insertAtFront(lruNode)
        map[resolvedKey] = lruNode
        totalByteCost += cost
        evictIfNeeded()
        return cgImage
    }

    // MARK: - Shared Header Geometry & Clean Sub-Card Hit Geometry

    public static func headerBadgeRects(
        bounds: CGRect,
        node: MindMapNode
    ) -> (pagePillRect: CGRect?, childMapPillRect: CGRect?) {
        let layout = MN4NodeCardRenderer.computeBadgeLayout(bounds: bounds, node: node, allowDiskRead: false)
        return (layout.pagePillRect, layout.childMapPillRect)
    }

    public static func hitTestPart(
        localPoint: CGPoint,
        cardSize: CGSize,
        node: MindMapNode,
        hiddenDescendantCount: Int
    ) -> MindMapCardHitPart {
        // Collapsed `(N)` badge lives outside the card right/bottom border (`collapsedPortBadgeWorldRect`),
        // so internal card right-edge clicks never accidentally toggle collapse (`01_ANTI_KNOCKOFF_LEDGER.md` LANE_7 #3).
        let badgeLayout = MN4NodeCardRenderer.computeBadgeLayout(
            bounds: CGRect(origin: .zero, size: cardSize),
            node: node,
            hiddenDescendantCount: hiddenDescendantCount,
            allowDiskRead: false
        )
        if let sourceRect = badgeLayout.pagePillRect,
           sourceRect.insetBy(dx: -3.0, dy: -3.0).contains(localPoint) {
            return .sourcePageBadge
        }
        if let childRect = badgeLayout.childMapPillRect,
           childRect.insetBy(dx: -3.0, dy: -3.0).contains(localPoint) {
            return .childMindMapBadge
        }
        return .body
    }

    public static func hitTestPart(
        localPoint: CGPoint,
        cardSize: CGSize,
        node: MindMapNode,
        hasHiddenOrChildren: Bool
    ) -> MindMapCardHitPart {
        hitTestPart(
            localPoint: localPoint,
            cardSize: cardSize,
            node: node,
            hiddenDescendantCount: hasHiddenOrChildren ? 1 : 0
        )
    }

    // MARK: - Batched Micro-LOD Renderer

    public func drawMicroCardsBatch(
        in ctx: CGContext,
        entries: [RTreeSpatialIndex<String>.Entry],
        snapshot: MindMapCanvasSnapshot,
        palette: MarginThemePalette,
        selectedSet: Set<String>,
        focusedID: String?
    ) {
        guard !entries.isEmpty else { return }
        let inset = MN4NodeCardRenderer.cardInset
        var compositeBodyRects: [CGRect] = []
        compositeBodyRects.reserveCapacity(entries.count)
        var titleOnlyByColor = Array(repeating: [CGRect](), count: 16)
        var headerBandByColor = Array(repeating: [CGRect](), count: 16)
        var outlineByColor = Array(repeating: [CGRect](), count: 16)
        var titleSkeletonRects: [CGRect] = []
        var bodySkeletonRects: [CGRect] = []
        titleSkeletonRects.reserveCapacity(entries.count)
        bodySkeletonRects.reserveCapacity(entries.count)

        for entry in entries {
            guard let node = snapshot.nodeByID[entry.id],
                  let rawRect = snapshot.nodeRects[entry.id] else { continue }
            let cardRect = rawRect.insetBy(dx: inset, dy: inset)
            let cIdx = ((node.colorIndex % 16) + 16) % 16
            let kind = MN4NodeCardRenderer.classify(node: node, allowDiskRead: synchronousDecodeThumbnails)
            outlineByColor[cIdx].append(cardRect)

            switch kind {
            case .titleOnly:
                titleOnlyByColor[cIdx].append(cardRect)
                if cardRect.height >= 24 {
                    titleSkeletonRects.append(
                        CGRect(
                            x: cardRect.minX + 10,
                            y: cardRect.midY - 2.5,
                            width: max(18, cardRect.width * 0.66),
                            height: 5.0
                        )
                    )
                }
            case .composite:
                let rawTitle = MN4NodeCardRenderer.cleanTitle(of: node)
                if rawTitle.isEmpty && !node.hasChildMindMap {
                    titleOnlyByColor[cIdx].append(cardRect)
                } else {
                    compositeBodyRects.append(cardRect)
                    let headerH = min(22.0, max(8.0, cardRect.height * 0.30))
                    let headerRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardRect.width, height: headerH)
                    headerBandByColor[cIdx].append(headerRect)
                    if headerH >= 16 {
                        titleSkeletonRects.append(
                            CGRect(x: cardRect.minX + 10, y: cardRect.minY + (headerH - 4.5) * 0.5, width: max(18, cardRect.width * 0.58), height: 4.5)
                        )
                    }
                    if cardRect.height > headerH + 16 {
                        bodySkeletonRects.append(
                            CGRect(x: cardRect.minX + 10, y: headerRect.maxY + 7, width: max(22, cardRect.width * 0.76), height: 4.0)
                        )
                    }
                    if cardRect.height > headerH + 28 {
                        bodySkeletonRects.append(
                            CGRect(x: cardRect.minX + 10, y: headerRect.maxY + 15, width: max(16, cardRect.width * 0.52), height: 4.0)
                        )
                    }
                }
            }
        }

        ctx.saveGState()
        if !compositeBodyRects.isEmpty {
            ctx.setFillColor(palette.cardBackground.cgColor)
            ctx.fill(compositeBodyRects)
        }
        for cIdx in 0..<16 {
            let swatch = MarginTokens.swatch(cIdx)
            if !titleOnlyByColor[cIdx].isEmpty {
                ctx.setFillColor(MN4NodeCardRenderer.resolvedPureTitleFill(for: swatch, palette: palette).cgColor)
                ctx.fill(titleOnlyByColor[cIdx])
            }
            if !headerBandByColor[cIdx].isEmpty {
                ctx.setFillColor(MN4NodeCardRenderer.resolvedHeaderFill(for: swatch, palette: palette).cgColor)
                ctx.fill(headerBandByColor[cIdx])
            }
        }
        if !titleSkeletonRects.isEmpty {
            ctx.setFillColor(palette.primaryText.withOpacity(0.26).cgColor)
            ctx.fill(titleSkeletonRects)
        }
        if !bodySkeletonRects.isEmpty {
            ctx.setFillColor(palette.secondaryText.withOpacity(0.18).cgColor)
            ctx.fill(bodySkeletonRects)
        }
        ctx.setLineWidth(MarginTokens.Stroke.card)
        for cIdx in 0..<16 where !outlineByColor[cIdx].isEmpty {
            let swatch = MarginTokens.swatch(cIdx)
            ctx.setStrokeColor(MN4NodeCardRenderer.resolvedCardBorder(for: swatch, palette: palette).cgColor)
            let p = CGMutablePath()
            p.addRects(outlineByColor[cIdx])
            ctx.addPath(p)
            ctx.strokePath()
        }

        if !selectedSet.isEmpty || focusedID != nil {
            var ringIDs = selectedSet
            if let fid = focusedID { ringIDs.insert(fid) }
            for rid in ringIDs {
                guard let cardRect = snapshot.nodeRects[rid] else { continue }
                let ringRect = cardRect.insetBy(dx: -1.8, dy: -1.8)
                let ringPath = CGPath(
                    roundedRect: ringRect,
                    cornerWidth: MarginTokens.cardCornerRadius + 1.8,
                    cornerHeight: MarginTokens.cardCornerRadius + 1.8,
                    transform: nil
                )
                ctx.setStrokeColor(palette.accent.cgColor)
                ctx.setLineWidth(selectedSet.contains(rid) ? MarginTokens.Stroke.selection : MarginTokens.Stroke.card)
                ctx.addPath(ringPath)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    // MARK: - 1:1 MarginNote 4 Vector Card Renderer (`.titleOnly` & `.composite`)

    public func drawCardVectorContent(
        in ctx: CGContext,
        bounds: CGRect,
        node: MindMapNode,
        palette: MarginThemePalette,
        lod: CanvasLODLevel,
        hiddenDescendantCount: Int,
        isRoot: Bool,
        recallMasked: Bool = false,
        rasterScale: CGFloat = 2.0,
        validNodeIDs: Set<String>? = nil
    ) {
        let swatch = MarginTokens.swatch(node.colorIndex)
        let inset = MN4NodeCardRenderer.cardInset
        let cardRect = bounds.insetBy(dx: inset, dy: inset)
        let validLinkedCount = Self.validLinkedNodeIDs(for: node, validNodeIDs: validNodeIDs).count
        if lod != .micro { prepareImageMetadata(for: node) }
        let badgeLayout = MN4NodeCardRenderer.computeBadgeLayout(
            bounds: bounds,
            node: node,
            isRoot: isRoot,
            hiddenDescendantCount: hiddenDescendantCount,
            validLinkedCount: validLinkedCount,
            allowDiskRead: synchronousDecodeThumbnails
        )

        if lod == .micro {
            switch badgeLayout.visualKind {
            case .titleOnly:
                ctx.setFillColor(MN4NodeCardRenderer.resolvedPureTitleFill(for: swatch, palette: palette).cgColor)
                ctx.fill(cardRect)
                if cardRect.height >= 24 {
                    ctx.setFillColor(palette.primaryText.withOpacity(0.26).cgColor)
                    ctx.fill(CGRect(x: cardRect.minX + 10, y: cardRect.midY - 2.5, width: cardRect.width * 0.64, height: 5.0))
                }
            case .composite:
                ctx.setFillColor(palette.cardBackground.cgColor)
                ctx.fill(cardRect)
                let hh = min(22.0, max(8.0, cardRect.height * 0.30))
                let hr = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardRect.width, height: hh)
                ctx.setFillColor(MN4NodeCardRenderer.resolvedHeaderFill(for: swatch, palette: palette).cgColor)
                ctx.fill(hr)
                if cardRect.height > hh + 14 {
                    ctx.setFillColor(palette.secondaryText.withOpacity(0.18).cgColor)
                    ctx.fill(CGRect(x: cardRect.minX + 10, y: hr.maxY + 7, width: cardRect.width * 0.72, height: 4.0))
                }
            }
            ctx.setStrokeColor(MN4NodeCardRenderer.resolvedCardBorder(for: swatch, palette: palette).cgColor)
            ctx.setLineWidth(MarginTokens.Stroke.card)
            ctx.stroke(cardRect)
            return
        }

        let radius = MarginTokens.cardCornerRadius
        let clipPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let rawTitle = MN4NodeCardRenderer.cleanTitle(of: node)
        let distinctExcerpt = MN4NodeCardRenderer.cleanDistinctExcerpt(of: node)
        let padX = MN4NodeCardRenderer.horizontalPadding
        let titleFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardTitle, weight: .regular)
        let bodyFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.cardBody, weight: .regular)

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        switch badgeLayout.visualKind {
        case .titleOnly:
            // 1. Pure Title-Only Card: Full soft pastel block (`resolvedPureTitleFill`) + `13pt .semibold` `primaryText` + `12pt × 9pt` padding
            ctx.setFillColor(MN4NodeCardRenderer.resolvedPureTitleFill(for: swatch, palette: palette).cgColor)
            ctx.fill(cardRect)

            drawChildMindMapIndicatorIfNeeded(badgeLayout, palette: palette, in: ctx)

            let displayTitle = rawTitle.isEmpty ? "新建卡片" : rawTitle
            let titleColor = rawTitle.isEmpty ? palette.secondaryText : palette.primaryText
            let maxTitleLines = lod == .compact ? 2 : 3
            let measuredTitleH = measureWrappedClozeAwareTextHeight(
                displayTitle,
                width: badgeLayout.availableTitleWidth,
                font: titleFont,
                textColor: titleColor.nsColor,
                textRGBA: titleColor,
                swatch: swatch,
                palette: palette,
                maxLines: maxTitleLines,
                lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                recallMasked: recallMasked,
                rasterScale: rasterScale
            )
            let titleY = cardRect.minY + max(6.0, (cardRect.height - measuredTitleH) * 0.5)
            _ = drawWrappedClozeAwareText(
                displayTitle,
                in: ctx,
                rect: CGRect(
                    x: cardRect.minX + padX,
                    y: titleY,
                    width: badgeLayout.availableTitleWidth,
                    height: max(18.0, cardRect.height - 8.0)
                ),
                font: titleFont,
                textColor: titleColor.nsColor,
                textRGBA: titleColor,
                swatch: swatch,
                palette: palette,
                maxLines: maxTitleLines,
                lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                recallMasked: recallMasked,
                rasterScale: rasterScale
            )

        case .composite:
            // 2. Dual-Band Composite Card (`swatch.headerFill` + `0.5pt` hairline transition + `palette.cardBackground`)
            let primaryImagePath = MN4NodeCardRenderer.effectivePrimaryImagePath(for: node, allowDiskRead: synchronousDecodeThumbnails)
            let visibleComments = MN4NodeCardRenderer.visibleComments(for: node, allowDiskRead: synchronousDecodeThumbnails)
            let isPureUntitledExcerpt = badgeLayout.headerHeight <= 0.5
                && rawTitle.isEmpty
                && visibleComments.isEmpty
                && primaryImagePath == nil
                && node.tags.isEmpty

            let baseCardFill = isPureUntitledExcerpt
                ? MN4NodeCardRenderer.resolvedPureTitleFill(for: swatch, palette: palette)
                : palette.cardBackground
            ctx.setFillColor(baseCardFill.cgColor)
            ctx.fill(cardRect)

            let headerRect = CGRect(
                x: cardRect.minX,
                y: cardRect.minY,
                width: cardRect.width,
                height: badgeLayout.headerHeight
            )
            if badgeLayout.headerHeight > 0.5 {
                ctx.setFillColor(MN4NodeCardRenderer.resolvedHeaderFill(for: swatch, palette: palette).cgColor)
                ctx.fill(headerRect)

                // Crisp `0.5pt` Retina hairline same-hue transition line
                let headerDivColor = MN4NodeCardRenderer.resolvedHeaderDivider(for: swatch, palette: palette)
                ctx.setStrokeColor(headerDivColor.cgColor)
                ctx.setLineWidth(MarginTokens.Stroke.hairline)
                ctx.move(to: CGPoint(x: cardRect.minX, y: headerRect.maxY))
                ctx.addLine(to: CGPoint(x: cardRect.maxX, y: headerRect.maxY))
                ctx.strokePath()
            }

            drawChildMindMapIndicatorIfNeeded(badgeLayout, palette: palette, in: ctx)

            if rawTitle.isEmpty && badgeLayout.headerHeight > 0.5 {
                // The official macOS excerpt rail carries a quiet ellipsis.
                ctx.setFillColor(palette.secondaryText.withOpacity(0.62).cgColor)
                for index in 0..<3 {
                    let dot = CGRect(
                        x: cardRect.minX + padX + CGFloat(index) * 3.1,
                        y: headerRect.midY - 1.0, width: 2.0, height: 2.0
                    )
                    ctx.fillEllipse(in: dot)
                }
            }

            if !rawTitle.isEmpty {
                let maxHeaderLines = 2
                let measuredH = measureWrappedClozeAwareTextHeight(
                    rawTitle,
                    width: badgeLayout.availableTitleWidth,
                    font: titleFont,
                    textColor: palette.primaryText.nsColor,
                    textRGBA: palette.primaryText,
                    swatch: swatch,
                    palette: palette,
                    maxLines: maxHeaderLines,
                    lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                    recallMasked: recallMasked,
                    rasterScale: rasterScale
                )
                let ty = headerRect.minY + max(5.5, (headerRect.height - measuredH) * 0.5)
                _ = drawWrappedClozeAwareText(
                    rawTitle,
                    in: ctx,
                    rect: CGRect(
                        x: cardRect.minX + padX,
                        y: ty,
                        width: badgeLayout.availableTitleWidth,
                        height: max(16.0, headerRect.height - 6.0)
                    ),
                    font: titleFont,
                    textColor: palette.primaryText.nsColor,
                    textRGBA: palette.primaryText,
                    swatch: swatch,
                    palette: palette,
                    maxLines: maxHeaderLines,
                    lineSpacing: MN4NodeCardRenderer.titleLineSpacing,
                    recallMasked: recallMasked,
                    rasterScale: rasterScale
                )
            }

            let contentX = cardRect.minX + padX
            let contentW = max(72.0, cardRect.width - padX * 2.0)
            var cursorY = (badgeLayout.headerHeight > 0.5 ? headerRect.maxY : cardRect.minY) + MN4NodeCardRenderer.compositeBodyVerticalPadding
            let bottomLimitY = cardRect.maxY - 6.0
            let hasTags = !node.tags.isEmpty
            let tagsReserve: CGFloat = hasTags ? 22.0 : 0.0

            if lod == .compact {
                var drewCompactBody = false
                if !distinctExcerpt.isEmpty && cursorY + 14.0 <= bottomLimitY - tagsReserve {
                    let compactTextRGBA = palette.primaryText.withOpacity(0.92)
                    if recallMasked && !ClozeMarkupProjection.contains(distinctExcerpt) {
                        drawRecallOcclusionBars(
                            in: ctx,
                            rect: CGRect(x: contentX, y: cursorY + 1, width: contentW, height: min(28, bottomLimitY - tagsReserve - cursorY)),
                            swatch: swatch,
                            palette: palette,
                            barCount: 2
                        )
                    } else {
                        let usedH = drawWrappedClozeAwareText(
                            distinctExcerpt,
                            in: ctx,
                            rect: CGRect(x: contentX, y: cursorY, width: contentW, height: max(16, bottomLimitY - tagsReserve - cursorY)),
                            font: bodyFont,
                            textColor: compactTextRGBA.nsColor,
                            textRGBA: compactTextRGBA,
                            swatch: swatch,
                            palette: palette,
                            maxLines: 3,
                            lineSpacing: MN4NodeCardRenderer.bodyLineSpacing,
                            recallMasked: recallMasked,
                            rasterScale: rasterScale
                        )
                        cursorY += usedH
                    }
                    drewCompactBody = true
                }
                if hasTags {
                    if drewCompactBody {
                        cursorY += 5.0
                        drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: cursorY, palette: palette)
                        cursorY += 5.0
                    }
                    drawPlainTagsRow(
                        tags: node.tags,
                        in: ctx,
                        rect: CGRect(x: contentX, y: min(cursorY, cardRect.maxY - 19.5), width: contentW, height: 15.0),
                        palette: palette
                    )
                }
            } else {
                // `.highDetail` 1:1 MarginNote 4 composite body stack
                var drewAboveBlock = false
                let bodyInkRGBA = palette.primaryText

                // A. Excerpt Body (`12pt .regular`, `3.5pt` line spacing, up to 6 natural lines per paragraph, zero premature `...`)
                if !distinctExcerpt.isEmpty && cursorY + 15.0 <= bottomLimitY {
                    if recallMasked && !ClozeMarkupProjection.contains(distinctExcerpt) {
                        let availOcc = max(18.0, bottomLimitY - tagsReserve - cursorY)
                        let occH = min(42.0, availOcc)
                        drawRecallOcclusionBars(
                            in: ctx,
                            rect: CGRect(x: contentX, y: cursorY + 1.5, width: contentW, height: occH),
                            swatch: swatch,
                            palette: palette,
                            barCount: occH >= 32 ? 3 : 2
                        )
                        cursorY += occH
                    } else {
                        let paragraphs = MN4NodeCardRenderer.splitExcerptParagraphs(distinctExcerpt)
                        var remainingLines = 12
                        for (pIdx, para) in paragraphs.prefix(4).enumerated() {
                            guard remainingLines > 0, cursorY + 15.0 <= bottomLimitY else { break }
                            if pIdx > 0 {
                                cursorY += 5.0
                                drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: cursorY, palette: palette)
                                cursorY += 5.5
                            }
                            let maxParaLines = paragraphs.count > 1 ? min(remainingLines, 6) : min(remainingLines, 6)
                            let usedH = drawWrappedClozeAwareText(
                                para,
                                in: ctx,
                                rect: CGRect(x: contentX, y: cursorY, width: contentW, height: max(18.0, bottomLimitY - cursorY)),
                                font: bodyFont,
                                textColor: bodyInkRGBA.nsColor,
                                textRGBA: bodyInkRGBA,
                                swatch: swatch,
                                palette: palette,
                                maxLines: maxParaLines,
                                lineSpacing: MN4NodeCardRenderer.bodyLineSpacing,
                                recallMasked: recallMasked,
                                rasterScale: rasterScale
                            )
                            let approxLinesUsed = max(1, Int(round(usedH / 18.0)))
                            remainingLines = max(0, remainingLines - approxLinesUsed)
                            cursorY += usedH
                        }
                    }
                    drewAboveBlock = true
                }

                // B. Cropped Excerpt Image (`primaryImagePath`)
                if let imagePath = primaryImagePath, cursorY + 40.0 <= bottomLimitY - tagsReserve {
                    if drewAboveBlock {
                        cursorY += 5.0
                        drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: cursorY, palette: palette)
                        cursorY += 5.5
                    }
                    let naturalImgH: CGFloat = {
                        if let px = MN4NodeCardRenderer.cachedImagePixelSize(atPath: imagePath, allowDiskRead: synchronousDecodeThumbnails), px.width > 0 {
                            return min(104.0, max(52.0, round(contentW * (px.height / px.width))))
                        }
                        return 82.0
                    }()
                    let imgBoxH = min(naturalImgH, bottomLimitY - tagsReserve - cursorY)
                    let imgRect = CGRect(x: contentX, y: cursorY, width: contentW, height: imgBoxH)
                    let imgClip = CGPath(
                        roundedRect: imgRect,
                        cornerWidth: MarginTokens.Radius.micro,
                        cornerHeight: MarginTokens.Radius.micro,
                        transform: nil
                    )

                    ctx.saveGState()
                    ctx.addPath(imgClip)
                    ctx.clip()
                    ctx.setFillColor(palette.subtleSurface.cgColor)
                    ctx.fill(imgRect)

                    if let thumb = thumbnail(forPath: imagePath) {
                        drawCGImageTopDown(thumb, in: ctx, rect: imgRect.insetBy(dx: 1.5, dy: 1.5))
                    } else {
                        MN4NodeCardRenderer.drawVectorImagePlaceholder(
                            in: ctx,
                            rect: imgRect,
                            color: palette.mutedText.withOpacity(0.65).cgColor
                        )
                    }
                    ctx.restoreGState()

                    ctx.setStrokeColor(palette.divider.cgColor)
                    ctx.setLineWidth(MarginTokens.Stroke.hairline)
                    ctx.addPath(imgClip)
                    ctx.strokePath()

                    cursorY += imgBoxH
                    drewAboveBlock = true
                }

                // C. Comments and formulas share the plain paper body with fine solid dividers.
                if !visibleComments.isEmpty && cursorY + 16.0 <= bottomLimitY - tagsReserve {
                    if drewAboveBlock {
                        cursorY += 5.0
                        drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: cursorY, palette: palette)
                        cursorY += 5.5
                    }

                    for (cIdx, comment) in visibleComments.prefix(3).enumerated() {
                        if cIdx > 0 && cursorY + 16.0 <= bottomLimitY - tagsReserve {
                            cursorY += 4.5
                            drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: cursorY, palette: palette)
                            cursorY += 5.0
                        }
                        let rowH = commentRowHeight(comment, width: contentW)
                        guard cursorY + min(15.0, rowH) <= bottomLimitY - tagsReserve else { break }
                        let availH = max(16.0, bottomLimitY - tagsReserve - cursorY)
                        let rowRect = CGRect(x: contentX, y: cursorY, width: contentW, height: min(rowH + 6.0, availH))
                        let actualUsedH = drawCommentBlockPreview(
                            comment,
                            in: ctx,
                            rect: rowRect,
                            palette: palette,
                            swatch: swatch,
                            recallMasked: recallMasked,
                            rasterScale: rasterScale
                        )
                        cursorY += actualUsedH
                        drewAboveBlock = true
                    }

                    if visibleComments.count > 3 && cursorY + 14.0 <= bottomLimitY - tagsReserve {
                        cursorY += 3.0
                        drawSingleLineText(
                            "… 另有 \(visibleComments.count - 3) 条批注",
                            in: ctx,
                            rect: CGRect(x: contentX, y: cursorY, width: contentW, height: 14.0),
                            font: NSFont.systemFont(ofSize: MarginTokens.FontSize.microNumeric, weight: .regular),
                            color: palette.mutedText.nsColor
                        )
                        cursorY += 14.0
                    }
                }

                // D. Plain blue hashtag footer, matching the reference card anatomy.
                if hasTags {
                    if drewAboveBlock {
                        let sepY = min(cursorY + 5.5, cardRect.maxY - 22.0)
                        drawNotelineSeparator(in: ctx, fromX: contentX, toX: contentX + contentW, y: sepY, palette: palette)
                        cursorY = sepY + 5.0
                    }
                    let tagY = min(cursorY, cardRect.maxY - 19.0)
                    drawPlainTagsRow(
                        tags: node.tags,
                        in: ctx,
                        rect: CGRect(x: contentX, y: tagY, width: contentW, height: 15.0),
                        palette: palette
                    )
                }
            }
        }

        if hiddenDescendantCount > 0, let sourceRect = badgeLayout.pagePillRect {
            // Only show the disclosure chevron when this node actually has collapsed descendants;
            // leaf cards with 0 children stay clean (clicking the card jumps to source directly).
            ctx.setStrokeColor(palette.secondaryText.cgColor)
            ctx.setLineWidth(1.1)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: sourceRect.midX - 1.5, y: sourceRect.midY - 3.0))
            ctx.addLine(to: CGPoint(x: sourceRect.midX + 1.5, y: sourceRect.midY))
            ctx.addLine(to: CGPoint(x: sourceRect.midX - 1.5, y: sourceRect.midY + 3.0))
            ctx.strokePath()
        }

        ctx.restoreGState()

        // Crisp `1.0pt` (`MarginTokens.Stroke.card`) Saturated Swatch Card Border
        strokeMN4CardBorder(in: ctx, path: clipPath, swatch: swatch, palette: palette)
    }

    // MARK: - Clean Native Sub-Component Renderers (Zero Sticker Pills, Zero Nested Boxes)

    private func drawChildMindMapIndicatorIfNeeded(
        _ layout: MN4CardHeaderBadgeLayout,
        palette: MarginThemePalette,
        in ctx: CGContext
    ) {
        guard let iconRect = layout.childMapPillRect else { return }
        let glyphRect = iconRect.insetBy(dx: 2.0, dy: 2.0)
        MN4NodeCardRenderer.drawVectorChildMapGlyph(
            in: ctx,
            rect: glyphRect,
            color: palette.secondaryText.cgColor
        )
    }

    private func drawNotelineSeparator(
        in ctx: CGContext,
        fromX: CGFloat,
        toX: CGFloat,
        y: CGFloat,
        palette: MarginThemePalette
    ) {
        // Official card editor and card anatomy references use a quiet solid hairline.
        ctx.saveGState()
        ctx.setStrokeColor(palette.divider.withOpacity(0.72).cgColor)
        ctx.setLineWidth(MN4NodeCardRenderer.dashedDividerLineWidth)
        ctx.setLineDash(phase: 0, lengths: MN4NodeCardRenderer.dashedDividerPattern)
        let alignedY = round(y * 2.0) / 2.0
        ctx.move(to: CGPoint(x: fromX, y: alignedY))
        ctx.addLine(to: CGPoint(x: toX, y: alignedY))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.restoreGState()
    }

    private func drawPlainTagsRow(
        tags: [String],
        in ctx: CGContext,
        rect: CGRect,
        palette: MarginThemePalette
    ) {
        let formatted = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("#") ? $0 : "#\($0)" }
            .joined(separator: "  ")
        guard !formatted.isEmpty else { return }
        drawSingleLineText(
            formatted,
            in: ctx,
            rect: rect,
            font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .regular),
            color: palette.accent.nsColor,
            alignment: .left
        )
    }

    private func drawRecallOcclusionBars(
        in ctx: CGContext,
        rect: CGRect,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        barCount: Int
    ) {
        let widths: [CGFloat] = [0.94, 0.82, 0.58]
        let barH: CGFloat = 9.5
        let gap: CGFloat = 4.5
        let fill = swatch.clozeMaskFill(isDark: palette.isDark).cgColor
        let border = MN4NodeCardRenderer.resolvedCardBorder(for: swatch, palette: palette).withOpacity(0.42).cgColor

        ctx.saveGState()
        var y = rect.minY
        for i in 0..<max(1, min(3, barCount)) {
            guard y + barH <= rect.maxY + 2 else { break }
            let barRect = CGRect(x: rect.minX, y: y, width: rect.width * widths[i % widths.count], height: barH)
            let p = CGPath(roundedRect: barRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
            ctx.setFillColor(fill)
            ctx.addPath(p)
            ctx.fillPath()
            ctx.setStrokeColor(border)
            ctx.setLineWidth(MarginTokens.Stroke.hairline)
            ctx.addPath(p)
            ctx.strokePath()
            y += barH + gap
        }
        ctx.restoreGState()
    }

    private func strokeMN4CardBorder(
        in ctx: CGContext,
        path: CGPath,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette
    ) {
        ctx.saveGState()
        ctx.setStrokeColor(MN4NodeCardRenderer.resolvedCardBorder(for: swatch, palette: palette).cgColor)
        ctx.setLineWidth(MarginTokens.Stroke.card)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func commentRowHeight(_ comment: CommentBlock, width: CGFloat) -> CGFloat {
        switch comment.kind {
        case .latex:
            return 24.0
        case .drawing:
            return 24.0
        case .image:
            if let p = comment.imagePath, !p.isEmpty {
                if let px = MN4NodeCardRenderer.cachedImagePixelSize(atPath: p, allowDiskRead: synchronousDecodeThumbnails), px.width > 0 {
                    return min(76.0, max(44.0, round(min(96.0, width) * (px.height / px.width))))
                }
                return 50.0
            }
            return 18.0
        case .markdown, .plainText:
            let cleaned = Self.cleanCommentProse(comment.content)
            let commentFont = NSFont.systemFont(ofSize: MarginTokens.FontSize.subbarTitle, weight: .regular)
            let measured = MN4NodeCardRenderer.measureWrappedPlainHeight(
                cleaned,
                width: max(24.0, width - 4.0),
                font: commentFont,
                lineSpacing: MN4NodeCardRenderer.commentLineSpacing,
                maxLines: 4
            )
            let mathExtra = MN4NodeCardRenderer.estimateMathExtra(in: cleaned, maxExtra: 10.0)
            return measured.height + mathExtra
        }
    }

    private static func cleanCommentProse(_ raw: String) -> String {
        raw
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
    }

    @discardableResult
    private func drawCommentBlockPreview(
        _ comment: CommentBlock,
        in ctx: CGContext,
        rect: CGRect,
        palette: MarginThemePalette,
        swatch: MarginHighlightSwatch,
        recallMasked: Bool = false,
        rasterScale: CGFloat = 2.0
    ) -> CGFloat {
        switch comment.kind {
        case .latex:
            // Pure frameless LaTeX equation directly on `palette.cardBackground` (zero colored pill box, zero left bar!)
            let clampedScale = max(2.0, min(4.0, rasterScale))
            let processedCommentLatex = NativeMathRenderer.preprocessClozeInLatex(comment.content, recallMasked: recallMasked)
            let nsImg = NativeMathRenderer.renderImage(
                latex: processedCommentLatex,
                fontSize: MarginTokens.FontSize.cardBody + 0.5,
                rgba: palette.primaryText,
                displayMode: false,
                scale: clampedScale,
                recallMasked: false
            )
            let eqH = min(max(18.0, rect.height), 26.0)
            let eqRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: eqH)
            if let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
               cgImg.width > 8, cgImg.height > 8 {
                drawCGImageLeftAlignedTopDown(cgImg, logicalSize: nsImg.size, in: ctx, rect: eqRect)
            } else {
                let prettyMath = Self.humanizeLatexPreview(processedCommentLatex)
                drawSingleLineText(
                    prettyMath,
                    in: ctx,
                    rect: eqRect,
                    font: NSFont.systemFont(ofSize: MarginTokens.FontSize.subbarTitle, weight: .regular),
                    color: palette.primaryText.nsColor
                )
            }
            return eqH

        case .drawing:
            let boxH = min(24.0, rect.height)
            let strokeBox = CGRect(x: rect.minX, y: rect.minY + 1.0, width: 36.0, height: max(16.0, boxH - 2.0))
            if !comment.drawingStrokes.isEmpty {
                drawMiniStrokes(comment.drawingStrokes, in: ctx, rect: strokeBox, color: palette.primaryText.withOpacity(0.82).cgColor)
            }
            let drawingCaption = comment.content.isEmpty
                ? "手写批注"
                : (recallMasked ? ClozeMarkupProjection.masked(comment.content) : ClozeMarkupProjection.strip(comment.content))
            drawSingleLineText(
                drawingCaption,
                in: ctx,
                rect: CGRect(x: strokeBox.maxX + 6.0, y: rect.minY + (boxH - 14.0) * 0.5, width: max(20.0, rect.width - 42.0), height: 14.0),
                font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .regular),
                color: palette.secondaryText.nsColor
            )
            return boxH

        case .image:
            if let imgPath = comment.imagePath, !imgPath.isEmpty, let thumb = thumbnail(forPath: imgPath) {
                let thumbBox = CGRect(x: rect.minX, y: rect.minY + 1.0, width: min(96.0, rect.width), height: max(18.0, rect.height - 2.0))
                let clip = CGPath(roundedRect: thumbBox, cornerWidth: MarginTokens.Radius.micro, cornerHeight: MarginTokens.Radius.micro, transform: nil)
                ctx.saveGState()
                ctx.addPath(clip)
                ctx.clip()
                ctx.setFillColor(palette.subtleSurface.cgColor)
                ctx.fill(thumbBox)
                drawCGImageTopDown(thumb, in: ctx, rect: thumbBox.insetBy(dx: 1.0, dy: 1.0))
                ctx.restoreGState()
                ctx.setStrokeColor(palette.divider.cgColor)
                ctx.setLineWidth(MarginTokens.Stroke.hairline)
                ctx.addPath(clip)
                ctx.strokePath()
                if !comment.content.isEmpty && rect.width > thumbBox.width + 24.0 {
                    let imgCaption = recallMasked
                        ? ClozeMarkupProjection.masked(comment.content)
                        : ClozeMarkupProjection.strip(comment.content)
                    drawSingleLineText(
                        imgCaption,
                        in: ctx,
                        rect: CGRect(x: thumbBox.maxX + 6.0, y: rect.minY + (thumbBox.height - 14.0) * 0.5, width: rect.width - thumbBox.width - 8.0, height: 14.0),
                        font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .regular),
                        color: palette.secondaryText.nsColor
                    )
                }
                return thumbBox.height + 2.0
            } else {
                let iconBox = CGRect(x: rect.minX, y: rect.minY + 2.0, width: 16.0, height: 14.0)
                MN4NodeCardRenderer.drawVectorImagePlaceholder(in: ctx, rect: iconBox, color: palette.secondaryText.cgColor)
                let fallbackImgCaption = comment.content.isEmpty
                    ? "图片批注"
                    : (recallMasked ? ClozeMarkupProjection.masked(comment.content) : ClozeMarkupProjection.strip(comment.content))
                drawSingleLineText(
                    fallbackImgCaption,
                    in: ctx,
                    rect: CGRect(x: iconBox.maxX + 5.0, y: rect.minY + 1.0, width: max(20.0, rect.width - 22.0), height: 16.0),
                    font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardMeta, weight: .regular),
                    color: palette.secondaryText.nsColor
                )
                return 18.0
            }

        case .markdown, .plainText:
            let cleaned = Self.cleanCommentProse(comment.content)
            let commentInk = palette.primaryText.withOpacity(palette.isDark ? 0.90 : 0.88)
            let textUsedH = drawWrappedClozeAwareText(
                cleaned,
                in: ctx,
                rect: rect,
                font: NSFont.systemFont(ofSize: MarginTokens.FontSize.subbarTitle, weight: .regular),
                textColor: commentInk.nsColor,
                textRGBA: commentInk,
                swatch: swatch,
                palette: palette,
                maxLines: 4,
                lineSpacing: MN4NodeCardRenderer.commentLineSpacing,
                recallMasked: recallMasked,
                rasterScale: rasterScale
            )
            return max(15.0, textUsedH)
        }
    }

    private func drawMiniStrokes(_ strokes: [[CodablePoint]], in ctx: CGContext, rect: CGRect, color: CGColor) {
        var bounds = CGRect.null
        for stroke in strokes {
            for p in stroke {
                let pt = p.cgPoint
                let b = CGRect(origin: pt, size: CGSize(width: 1, height: 1))
                bounds = bounds.isNull ? b : bounds.union(b)
            }
        }
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return }
        let s = min(rect.width / max(1, bounds.width), rect.height / max(1, bounds.height))

        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.15)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in strokes where stroke.count >= 2 {
            let p0 = stroke[0].cgPoint
            ctx.move(to: CGPoint(x: rect.minX + (p0.x - bounds.minX) * s, y: rect.minY + (p0.y - bounds.minY) * s))
            for pt in stroke.dropFirst() {
                let p = pt.cgPoint
                ctx.addLine(to: CGPoint(x: rect.minX + (p.x - bounds.minX) * s, y: rect.minY + (p.y - bounds.minY) * s))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func humanizeLatexPreview(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "$ \n\t"))
        let replacements: [(String, String)] = [
            ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
            ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"),
            ("\\sigma", "σ"), ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Omega", "Ω"),
            ("\\sum", "∑"), ("\\prod", "∏"), ("\\int", "∫"), ("\\infty", "∞"),
            ("\\sqrt", "√"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\neq", "≠"),
            ("\\approx", "≈"), ("\\times", "×"), ("\\cdot", "·"), ("\\rightarrow", "→"),
            ("\\to", "→"), ("\\nabla", "∇"), ("\\partial", "∂"), ("\\in", "∈")
        ]
        for (k, v) in replacements {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s
    }

    // MARK: - CoreText Top-Down Rendering (Cloze + Markdown Bold + Native Inline Math)

    public func drawSingleLineText(
        _ text: String,
        in ctx: CGContext,
        rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: CTTextAlignment = .left
    ) {
        guard !text.isEmpty, rect.width > 2, rect.height > 2 else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let fullLine = CTLineCreateWithAttributedString(attrStr)
        let truncToken = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
        let line = CTLineCreateTruncatedLine(fullLine, Double(rect.width), .end, truncToken) ?? fullLine

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let lineW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))

        let drawX: CGFloat
        switch alignment {
        case .center:
            drawX = rect.minX + max(0, (rect.width - lineW) * 0.5)
        case .right:
            drawX = rect.maxX - lineW
        default:
            drawX = rect.minX
        }
        let baselineY = rect.minY + min(rect.height - descent, (rect.height + ascent - descent) * 0.5)

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static let inlineMathAttachmentKey = NSAttributedString.Key("AexusInlineMathAttachment")

    private final class InlineMathRunMetrics {
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat

        init(width: CGFloat, ascent: CGFloat, descent: CGFloat) {
            self.width = width
            self.ascent = ascent
            self.descent = descent
        }
    }

    private final class InlineMathGlyphAttachment {
        let cgImage: CGImage
        let size: CGSize
        let baselineFromBottom: CGFloat

        init(cgImage: CGImage, size: CGSize, baselineFromBottom: CGFloat) {
            self.cgImage = cgImage
            self.size = size
            self.baselineFromBottom = baselineFromBottom
        }
    }

    private static func makeInlineMathRunDelegate(width: CGFloat, ascent: CGFloat, descent: CGFloat) -> CTRunDelegate? {
        let box = InlineMathRunMetrics(width: width, ascent: ascent, descent: descent)
        let refCon = Unmanaged.passRetained(box).toOpaque()
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateCurrentVersion,
            dealloc: { ptr in
                Unmanaged<InlineMathRunMetrics>.fromOpaque(ptr).release()
            },
            getAscent: { ptr in
                Unmanaged<InlineMathRunMetrics>.fromOpaque(ptr).takeUnretainedValue().ascent
            },
            getDescent: { ptr in
                Unmanaged<InlineMathRunMetrics>.fromOpaque(ptr).takeUnretainedValue().descent
            },
            getWidth: { ptr in
                Unmanaged<InlineMathRunMetrics>.fromOpaque(ptr).takeUnretainedValue().width
            }
        )
        return CTRunDelegateCreate(&callbacks, refCon)
    }

    private func measureWrappedClozeAwareTextHeight(
        _ rawText: String,
        width: CGFloat,
        font: NSFont,
        textColor: NSColor,
        textRGBA: MarginRGBA,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        maxLines: Int,
        lineSpacing: CGFloat,
        recallMasked: Bool,
        rasterScale: CGFloat
    ) -> CGFloat {
        guard !rawText.isEmpty, width > 8 else { return 0 }
        let hasMathDelims = NativeMathInlineTokenizer.containsMathDelimiters(rawText)
        let built = Self.buildClozeAndMathAttributedString(
            rawText: rawText,
            hasMathDelims: hasMathDelims,
            maxInlineWidth: max(32, width - 8),
            maxInlineHeight: 40,
            font: font,
            textColor: textColor,
            textRGBA: textRGBA,
            swatch: swatch,
            palette: palette,
            recallMasked: recallMasked,
            rasterScale: rasterScale
        )
        let attrStr = built.attributedString
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr as CFAttributedString)
        let layoutPath = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 1500), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrStr.length), layoutPath, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return 16 }

        let count = min(maxLines, lines.count)
        var h: CGFloat = 0
        for i in 0..<count {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(lines[i], &ascent, &descent, &leading)
            h += ceil(ascent + descent + max(0, leading))
            if i < count - 1 {
                h += lineSpacing
            }
        }
        return max(15, h)
    }

    @discardableResult
    private func drawWrappedClozeAwareText(
        _ rawText: String,
        in ctx: CGContext,
        rect: CGRect,
        font: NSFont,
        textColor: NSColor,
        textRGBA: MarginRGBA,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        maxLines: Int,
        lineSpacing: CGFloat = 3.5,
        recallMasked: Bool,
        rasterScale: CGFloat = 2.0
    ) -> CGFloat {
        guard !rawText.isEmpty, rect.width > 8, rect.height > 8 else { return 0 }

        let hasMathDelims = NativeMathInlineTokenizer.containsMathDelimiters(rawText)
        let built = Self.buildClozeAndMathAttributedString(
            rawText: rawText,
            hasMathDelims: hasMathDelims,
            maxInlineWidth: max(32, rect.width - 8),
            maxInlineHeight: max(16, min(rect.height - 2, 44)),
            font: font,
            textColor: textColor,
            textRGBA: textRGBA,
            swatch: swatch,
            palette: palette,
            recallMasked: recallMasked,
            rasterScale: rasterScale
        )
        let attrStr = built.attributedString
        let hasInlineMath = built.hasInlineMath
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr as CFAttributedString)
        let layoutPath = CGPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: 1500), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrStr.length), layoutPath, nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return 0 }

        let count = min(maxLines, lines.count)
        let isTruncated = lines.count > maxLines
        var currentY = rect.minY

        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)

        for i in 0..<count {
            var line = lines[i]
            if i == count - 1 && isTruncated {
                let tokenAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
                let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: tokenAttrs))
                if let truncated = CTLineCreateTruncatedLine(line, Double(rect.width - 4), .end, token) {
                    line = truncated
                }
            }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let lineH = ceil(ascent + descent + max(0, leading))
            if currentY + lineH > rect.maxY + 6 && i > 0 { break }

            let baselineY = currentY + ascent
            ctx.textPosition = CGPoint(x: rect.minX, y: baselineY)
            CTLineDraw(line, ctx)

            if hasInlineMath, let runs = CTLineGetGlyphRuns(line) as? [CTRun] {
                for run in runs {
                    guard let dict = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any],
                          let att = dict[Self.inlineMathAttachmentKey] as? InlineMathGlyphAttachment else {
                        continue
                    }
                    let strRange = CTRunGetStringRange(run)
                    let xOff = CTLineGetOffsetForStringIndex(line, strRange.location, nil)
                    let dx = rect.minX + xOff + 1.5
                    let dy = baselineY - (att.size.height - att.baselineFromBottom)
                    ctx.saveGState()
                    ctx.translateBy(x: dx, y: dy + att.size.height)
                    ctx.scaleBy(x: 1.0, y: -1.0)
                    ctx.draw(att.cgImage, in: CGRect(x: 0, y: 0, width: att.size.width, height: att.size.height))
                    ctx.restoreGState()
                }
            }
            currentY += lineH + lineSpacing
        }

        ctx.restoreGState()
        return max(15, currentY - rect.minY - lineSpacing)
    }

    private static let boldMarkdownRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\*\*([^*]+)\*\*"#,
        options: []
    )

    private static func appendStyledPlainOrBold(
        _ text: String,
        into target: NSMutableAttributedString,
        baseFont: NSFont,
        boldFont: NSFont,
        textColor: NSColor
    ) {
        let baseAttrs: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: textColor]
        guard text.contains("**"), let regex = boldMarkdownRegex else {
            target.append(NSAttributedString(string: text, attributes: baseAttrs))
            return
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            target.append(NSAttributedString(string: text, attributes: baseAttrs))
            return
        }
        let boldAttrs: [NSAttributedString.Key: Any] = [.font: boldFont, .foregroundColor: textColor]
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                target.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), attributes: baseAttrs))
            }
            let inner = ns.substring(with: m.range(at: 1))
            target.append(NSAttributedString(string: inner, attributes: boldAttrs))
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            target.append(NSAttributedString(string: ns.substring(from: cursor), attributes: baseAttrs))
        }
    }

    private static func makeClozeAttributedSegment(
        answer: String,
        hint: String?,
        boldFont: NSFont,
        textColor: NSColor,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        recallMasked: Bool
    ) -> NSAttributedString {
        let renderedToken: String
        let bgColor: NSColor
        if recallMasked {
            if let hint, !hint.isEmpty {
                renderedToken = "[\(hint)]"
            } else {
                renderedToken = "[ ••• ]"
            }
            bgColor = swatch.clozeMaskFill(isDark: palette.isDark).nsColor
        } else {
            renderedToken = answer
            bgColor = swatch.base.withOpacity(palette.isDark ? 0.28 : 0.34).nsColor
        }
        let padAttrs: [NSAttributedString.Key: Any] = [
            .font: boldFont,
            .foregroundColor: textColor
        ]
        let clozeAttrs: [NSAttributedString.Key: Any] = [
            .font: boldFont,
            .foregroundColor: textColor,
            .backgroundColor: bgColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: swatch.cardHeader.nsColor
        ]
        let composed = NSMutableAttributedString(string: "\u{200A}", attributes: padAttrs)
        composed.append(NSAttributedString(string: renderedToken, attributes: clozeAttrs))
        composed.append(NSAttributedString(string: "\u{200A}", attributes: padAttrs))
        return composed
    }

    private static func buildClozeAndMathAttributedString(
        rawText: String,
        hasMathDelims: Bool,
        maxInlineWidth: CGFloat,
        maxInlineHeight: CGFloat,
        font: NSFont,
        textColor: NSColor,
        textRGBA: MarginRGBA,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        recallMasked: Bool,
        rasterScale: CGFloat
    ) -> (attributedString: NSAttributedString, hasInlineMath: Bool) {
        if !hasMathDelims {
            return (
                buildClozeAttributedString(
                    rawText: rawText,
                    font: font,
                    textColor: textColor,
                    swatch: swatch,
                    palette: palette,
                    recallMasked: recallMasked
                ),
                false
            )
        }

        let tokens = NativeMathInlineTokenizer.tokenize(rawText, parseInlineCode: false)
        let hasActualMath = tokens.contains {
            if case .math = $0 { return true }
            return false
        }
        guard hasActualMath else {
            return (
                buildClozeAttributedString(
                    rawText: rawText,
                    font: font,
                    textColor: textColor,
                    swatch: swatch,
                    palette: palette,
                    recallMasked: recallMasked
                ),
                false
            )
        }

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let boldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        let clampedScale = max(2.0, min(4.0, rasterScale))
        let result = NSMutableAttributedString()
        var embeddedAnyMath = false

        for tok in tokens {
            switch tok {
            case .plain(let str):
                appendStyledPlainOrBold(str, into: result, baseFont: font, boldFont: boldFont, textColor: textColor)

            case .inlineCode(let code):
                let monoFont = NSFont.monospacedSystemFont(ofSize: max(9.5, font.pointSize - 0.8), weight: .regular)
                result.append(NSAttributedString(string: code, attributes: [.font: monoFont, .foregroundColor: textColor]))

            case .cloze(_, let answer, let hint):
                result.append(
                    makeClozeAttributedSegment(
                        answer: answer,
                        hint: hint,
                        boldFont: boldFont,
                        textColor: textColor,
                        swatch: swatch,
                        palette: palette,
                        recallMasked: recallMasked
                    )
                )

            case .math(let latex, let displayMode):
                let processedLatex = NativeMathRenderer.preprocessClozeInLatex(latex, recallMasked: recallMasked)
                let mathFontPt = font.pointSize + (displayMode ? 1.0 : 0.5)
                let measured = NativeMathRenderer.measure(
                    latex: processedLatex,
                    fontSize: mathFontPt,
                    displayMode: displayMode,
                    recallMasked: false
                )
                let nsImg = NativeMathRenderer.renderImage(
                    latex: processedLatex,
                    fontSize: mathFontPt,
                    rgba: textRGBA,
                    displayMode: displayMode,
                    scale: clampedScale,
                    recallMasked: false
                )
                if let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   cgImg.width > 4, cgImg.height > 4,
                   measured.size.width > 1, measured.size.height > 1 {
                    let s = min(
                        1.0,
                        min(maxInlineWidth / measured.size.width, maxInlineHeight / measured.size.height)
                    )
                    let drawW = max(6, ceil(measured.size.width * s))
                    let drawH = max(10, ceil(measured.size.height * s))
                    let baseFromBot = measured.baselineFromBottom * s
                    let runAscent = max(font.ascender, drawH - baseFromBot + 1.0)
                    let runDescent = max(-font.descender, baseFromBot + 1.0)
                    let attachment = InlineMathGlyphAttachment(
                        cgImage: cgImg,
                        size: CGSize(width: drawW, height: drawH),
                        baselineFromBottom: baseFromBot
                    )
                    var mathAttrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: textColor,
                        inlineMathAttachmentKey: attachment
                    ]
                    if let delegate = makeInlineMathRunDelegate(width: drawW + 3.0, ascent: runAscent, descent: runDescent) {
                        mathAttrs[NSAttributedString.Key(kCTRunDelegateAttributeName as String)] = delegate
                    }
                    result.append(NSAttributedString(string: "\u{FFFC}", attributes: mathAttrs))
                    embeddedAnyMath = true
                } else {
                    result.append(NSAttributedString(string: Self.humanizeLatexPreview(processedLatex), attributes: baseAttrs))
                }
            }
        }
        return (result, embeddedAnyMath)
    }

    private static func buildClozeAttributedString(
        rawText: String,
        font: NSFont,
        textColor: NSColor,
        swatch: MarginHighlightSwatch,
        palette: MarginThemePalette,
        recallMasked: Bool
    ) -> NSAttributedString {
        let normalizedInput = (rawText.contains("\\") || rawText.contains("$"))
            ? Self.humanizeLatexPreview(rawText)
            : rawText
        let boldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        let tokens = ClozeMarkupProjection.tokens(in: normalizedInput)
        guard !tokens.isEmpty else {
            let plainResult = NSMutableAttributedString()
            appendStyledPlainOrBold(normalizedInput, into: plainResult, baseFont: font, boldFont: boldFont, textColor: textColor)
            return plainResult
        }

        let ns = normalizedInput as NSString
        let result = NSMutableAttributedString()
        var cursor = 0

        for token in tokens {
            if token.range.location > cursor {
                let prefix = ns.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
                appendStyledPlainOrBold(prefix, into: result, baseFont: font, boldFont: boldFont, textColor: textColor)
            }
            result.append(
                makeClozeAttributedSegment(
                    answer: token.answer,
                    hint: token.hint,
                    boldFont: boldFont,
                    textColor: textColor,
                    swatch: swatch,
                    palette: palette,
                    recallMasked: recallMasked
                )
            )
            cursor = NSMaxRange(token.range)
        }
        if cursor < ns.length {
            appendStyledPlainOrBold(ns.substring(from: cursor), into: result, baseFont: font, boldFont: boldFont, textColor: textColor)
        }
        return result
    }

    private func drawCGImageLeftAlignedTopDown(_ image: CGImage, logicalSize: CGSize, in ctx: CGContext, rect: CGRect) {
        let logicalW = logicalSize.width > 0 ? logicalSize.width : CGFloat(image.width) * 0.5
        let logicalH = logicalSize.height > 0 ? logicalSize.height : CGFloat(image.height) * 0.5
        guard logicalW > 0, logicalH > 0 else { return }
        let scale = min(1.0, min(rect.width / logicalW, rect.height / logicalH))
        let dw = logicalW * scale
        let dh = logicalH * scale
        let dx = rect.minX
        let dy = rect.minY + (rect.height - dh) * 0.5

        ctx.saveGState()
        ctx.translateBy(x: dx, y: dy + dh)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        ctx.restoreGState()
    }

    private func drawCGImageTopDown(_ image: CGImage, in ctx: CGContext, rect: CGRect) {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0 else { return }
        let scale = min(rect.width / imgW, rect.height / imgH)
        let dw = imgW * scale
        let dh = imgH * scale
        let dx = rect.minX + (rect.width - dw) * 0.5
        let dy = rect.minY + (rect.height - dh) * 0.5

        ctx.saveGState()
        ctx.translateBy(x: dx, y: dy + dh)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        ctx.restoreGState()
    }

    /// Resolve unknown dimensions on the existing bounded thumbnail queue, before
    /// classifying a retained raster. Dependencies also cover completions that race
    /// with this draw, even when the thumbnail itself is already cached.
    private func prepareImageMetadata(for node: MindMapNode) {
        guard !synchronousDecodeThumbnails else { return }
        var paths = Set<String>()
        if let path = node.imagePath, !path.isEmpty { paths.insert(path) }
        for comment in node.comments where comment.kind == .image {
            if let path = comment.imagePath, !path.isEmpty { paths.insert(path) }
        }
        for path in paths {
            guard MN4NodeCardRenderer.cachedImagePixelSize(atPath: path, allowDiskRead: false) == nil else { continue }
            recordingThumbnailUsage?.pendingPaths.insert(path)
            _ = thumbnail(forPath: path, requiresMetadataRefresh: true)
        }
    }

    private static func decodeThumbnailSync(atPath path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 560
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              img.width > 4, img.height > 4 else {
            return nil
        }
        return img
    }

    // The caller holds thumbLock. Costs include the decoded image's row padding.
    private func cacheThumbnail(_ image: CGImage, forPath path: String) {
        let cost = image.bytesPerRow * image.height
        guard cost > 0, cost <= maxThumbnailByteCost else { return }
        if let previous = thumbCache.removeValue(forKey: path) {
            thumbByteCost -= previous.byteCost
        }
        thumbAccessSequence &+= 1
        thumbCache[path] = ThumbnailEntry(image: image, byteCost: cost, lastAccess: thumbAccessSequence)
        thumbByteCost += cost

        while thumbByteCost > maxThumbnailByteCost || thumbCache.count > 256 {
            guard let oldest = thumbCache.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { break }
            thumbCache.removeValue(forKey: oldest.key)
            thumbByteCost -= oldest.value.byteCost
        }
    }

    private func thumbnail(forPath path: String, requiresMetadataRefresh: Bool = false) -> CGImage? {
        // Never nest the image-dimension lock inside thumbLock. A retained thumbnail
        // may outlive its dimension entry and still need a metadata completion.
        let needsMetadata = !synchronousDecodeThumbnails
            && (requiresMetadataRefresh
                || MN4NodeCardRenderer.cachedImagePixelSize(atPath: path, allowDiskRead: false) == nil)
        thumbLock.lock()
        var retainedImage: CGImage?
        if var existing = thumbCache[path] {
            thumbAccessSequence &+= 1
            existing.lastAccess = thumbAccessSequence
            thumbCache[path] = existing
            retainedImage = existing.image
            if !needsMetadata {
                thumbLock.unlock()
                return existing.image
            }
        }
        if let deadline = failedThumbnailDeadlines[path] {
            if deadline > ProcessInfo.processInfo.systemUptime {
                thumbLock.unlock()
                return retainedImage
            }
            failedThumbnailDeadlines.removeValue(forKey: path)
        }
        let generation = thumbnailGeneration
        if synchronousDecodeThumbnails {
            thumbLock.unlock()
            let decoded = autoreleasepool { Self.decodeThumbnailSync(atPath: path) }
            thumbLock.lock()
            guard generation == thumbnailGeneration else {
                thumbLock.unlock()
                return nil
            }
            if let decoded {
                cacheThumbnail(decoded, forPath: path)
            } else {
                recordThumbnailFailureLocked(forPath: path)
            }
            thumbLock.unlock()
            return decoded
        }

        recordingThumbnailUsage?.pendingPaths.insert(path)
        guard thumbInFlight[path] != generation,
              thumbInFlight.count < maxPendingThumbnails else {
            // Entries that could not enter the bounded queue keep this dependency.
            // A completion batch invalidates only those entries so they can retry.
            thumbLock.unlock()
            return retainedImage
        }
        thumbInFlight[path] = generation
        thumbLock.unlock()

        thumbnailQueue.async { [weak self] in
            guard let self else { return }
            self.thumbLock.lock()
            let isCurrentRequest = self.thumbnailGeneration == generation
                && self.thumbInFlight[path] == generation
            self.thumbLock.unlock()
            guard isCurrentRequest else { return }

            let loaded = autoreleasepool { () -> (image: CGImage?, hasMetadata: Bool) in
                let dimensions = MN4NodeCardRenderer.cachedImagePixelSize(atPath: path)
                self.thumbLock.lock()
                let existingImage = self.thumbCache[path]?.image
                self.thumbLock.unlock()
                let image = existingImage ?? Self.decodeThumbnailSync(atPath: path)
                return (image, dimensions != nil)
            }
            self.thumbLock.lock()
            guard self.thumbnailGeneration == generation,
                  self.thumbInFlight[path] == generation else {
                self.thumbLock.unlock()
                return
            }
            self.thumbInFlight.removeValue(forKey: path)
            if let decoded = loaded.image {
                self.cacheThumbnail(decoded, forPath: path)
            }
            if loaded.image != nil && loaded.hasMetadata {
                self.failedThumbnailDeadlines.removeValue(forKey: path)
            } else {
                self.recordThumbnailFailureLocked(forPath: path)
            }
            self.completedThumbnailPaths.insert(path)
            let shouldScheduleNotification = !self.thumbnailNotificationScheduled
            self.thumbnailNotificationScheduled = true
            self.thumbLock.unlock()

            if shouldScheduleNotification {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                    self?.deliverThumbnailCompletionBatch(generation: generation)
                }
            }
        }
        return retainedImage
    }

    // The caller holds thumbLock. Failed paths can be retried by a later raster
    // pass after this cooldown; expiry itself does not schedule a redraw.
    private func recordThumbnailFailureLocked(forPath path: String) {
        failedThumbnailDeadlines[path] = ProcessInfo.processInfo.systemUptime + 2.0
        while failedThumbnailDeadlines.count > maxFailedThumbnails {
            guard let oldest = failedThumbnailDeadlines.min(by: { $0.value < $1.value }) else { break }
            failedThumbnailDeadlines.removeValue(forKey: oldest.key)
        }
    }

    /// Runs on the main queue, the interactive card cache's drawing context.
    private func deliverThumbnailCompletionBatch(generation: UInt64) {
        thumbLock.lock()
        guard thumbnailGeneration == generation else {
            thumbLock.unlock()
            return
        }
        let completed = completedThumbnailPaths
        completedThumbnailPaths.removeAll(keepingCapacity: true)
        thumbnailNotificationScheduled = false
        let availablePaths = Set(thumbCache.keys)
        let inFlightPaths = Set(thumbInFlight.keys)
        let now = ProcessInfo.processInfo.systemUptime
        let retrySuppressedPaths = Set(failedThumbnailDeadlines.filter { $0.value > now }.keys)
        thumbLock.unlock()

        guard !completed.isEmpty else { return }
        // Metadata-only requests use the same bounded queue as image decoding.
        // Check readiness after releasing thumbLock so cache locks never nest.
        let readyPaths = Set(availablePaths.filter {
            MN4NodeCardRenderer.cachedImagePixelSize(atPath: $0, allowDiskRead: false) != nil
        })
        let affectedEntries = map.values.filter { entry in
            // Fully rendered cards stay valid even if their raw image was evicted
            // and decoded again for another card.
            if !entry.pendingThumbnailPaths.isDisjoint(with: completed) { return true }
            return entry.pendingThumbnailPaths.contains { path in
                !readyPaths.contains(path)
                    && !inFlightPaths.contains(path)
                    && !retrySuppressedPaths.contains(path)
            }
        }
        for entry in affectedEntries {
            removeCardEntry(entry)
        }
        onAsyncThumbnailDecoded?()
    }

    private func removeCardEntry(_ entry: LRUNode) {
        map.removeValue(forKey: entry.key)
        totalByteCost -= entry.byteCost
        let previous = entry.prev
        let next = entry.next
        if let previous {
            previous.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = previous
        } else {
            tail = previous
        }
        entry.prev = nil
        entry.next = nil
    }

    private func insertAtFront(_ node: LRUNode) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func moveToFront(_ node: LRUNode) {
        guard head !== node else { return }
        node.prev?.next = node.next
        node.next?.prev = node.prev
        if tail === node {
            tail = node.prev
        }
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
    }

    private func evictIfNeeded() {
        while totalByteCost > maxByteCost || map.count > maxCardCount, let victim = tail {
            removeCardEntry(victim)
        }
    }
}
