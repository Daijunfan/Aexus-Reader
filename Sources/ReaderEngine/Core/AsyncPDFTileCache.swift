import Foundation
import CoreGraphics
import AppKit
import ImageIO
import os
import MarginCore

// MARK: - Multi-Resolution PDF Tile & Thumbnail Cache

public struct PDFTileKey: Hashable, Sendable {
    public let filePath: String
    public let pageIndex: Int
    /// Quantized logical scale bucket: 50, 100, 200 or 300 percent.
    public let scalePercent: Int
    /// The actual raster multiplier, including backing scale and raster limits.
    public private(set) var rasterScale: CGFloat
    public let tileX: Int
    public let tileY: Int
    public let tileGrid: Int
    public let cropSignature: Int
    public let theme: ThemePreset
    public let preserveImageColors: Bool

    public init(
        filePath: String,
        pageIndex: Int,
        scale: CGFloat,
        backingScale: CGFloat = 2.0,
        tileX: Int = 0,
        tileY: Int = 0,
        tileGrid: Int = 1,
        cropRect: CGRect? = nil,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true
    ) {
        self.filePath = filePath
        self.pageIndex = pageIndex
        let bucket: Int
        if scale < 0.75 {
            bucket = 50
        } else if scale < 1.35 {
            bucket = 100
        } else if scale < 2.35 {
            bucket = 200
        } else {
            bucket = 300
        }
        self.scalePercent = bucket
        self.rasterScale = Self.resolvedRasterScale(scalePercent: bucket, backingScale: backingScale)
        self.tileX = tileX
        self.tileY = tileY
        self.tileGrid = max(1, tileGrid)
        if let r = cropRect {
            var hasher = Hasher()
            hasher.combine(r.origin.x.rounded())
            hasher.combine(r.origin.y.rounded())
            hasher.combine(r.size.width.rounded())
            hasher.combine(r.size.height.rounded())
            self.cropSignature = hasher.finalize()
        } else {
            self.cropSignature = 0
        }
        self.theme = theme
        self.preserveImageColors = preserveImageColors
    }

    fileprivate func applyingBackingScale(_ backingScale: CGFloat) -> PDFTileKey {
        var key = self
        key.rasterScale = Self.resolvedRasterScale(scalePercent: scalePercent, backingScale: backingScale)
        return key
    }

    private static func resolvedRasterScale(scalePercent: Int, backingScale: CGFloat) -> CGFloat {
        let validBackingScale = backingScale.isFinite && backingScale > 0 ? backingScale : 2.0
        return min(4.0, max(0.35, (CGFloat(scalePercent) / 100.0) * validBackingScale))
    }
}

/// Async tile and page bitmap cache with background document handles isolated
/// from the main-thread PDFView and bitmap bookkeeping protected by a short lock.
public final class AsyncPDFTileCache: @unchecked Sendable {
    public static let shared = AsyncPDFTileCache()

    private final class CacheEntry {
        let key: PDFTileKey
        let image: CGImage
        let costBytes: Int
        weak var prev: CacheEntry?
        var next: CacheEntry?

        init(key: PDFTileKey, image: CGImage) {
            self.key = key
            self.image = image
            self.costBytes = max(1024, image.bytesPerRow * image.height)
        }
    }

    private typealias RenderCompletion = @Sendable (CGImage?) -> Void

    private struct PendingRender {
        let token: UUID
        var callbacks: [RenderCompletion]
    }

    private final class DocumentLane {
        let lock = NSLock()
        var documents: [String: CGPDFDocument] = [:]
        var documentOrder: [String] = []
    }

    private var lock = os_unfair_lock_s()
    private var entries: [PDFTileKey: CacheEntry] = [:]
    private var head: CacheEntry?
    private var tail: CacheEntry?
    private var totalCostBytes: Int = 0
    private let maxCostBytes: Int
    // Bound entry metadata even when many small thumbnails fit in the byte budget.
    private let maxEntryCount = 256
    private var pendingRenders: [PDFTileKey: PendingRender] = [:]

    /// Each lane owns its mutable document dictionary; no shared Array element writes.
    private let renderQueues: [DispatchQueue]
    private let documentLanes: [DocumentLane]
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var idleReclamationTimer: DispatchSourceTimer?
    private var lastAccessUptime = DispatchTime.now().uptimeNanoseconds

    // Cache lookup counters
    private var hitCount: Int = 0
    private var missCount: Int = 0

    public init(maxCostMegabytes: Int = 64, laneCount: Int = 2) {
        let bytesPerMegabyte = 1024 * 1024
        self.maxCostBytes = min(Int.max / bytesPerMegabyte, max(8, maxCostMegabytes)) * bytesPerMegabyte
        let lanes = max(1, min(4, laneCount))
        var queues: [DispatchQueue] = []
        var documentLanes: [DocumentLane] = []
        for idx in 0..<lanes {
            queues.append(DispatchQueue(label: "com.aexus.marginreader.pdftile.lane.\(idx)", qos: .userInitiated))
            documentLanes.append(DocumentLane())
        }
        self.renderQueues = queues
        self.documentLanes = documentLanes
        setupMemoryPressureHandler()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(10))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            os_unfair_lock_lock(&self.lock)
            let idle = DispatchTime.now().uptimeNanoseconds &- self.lastAccessUptime
            let hasPending = !self.pendingRenders.isEmpty
            os_unfair_lock_unlock(&self.lock)
            if !hasPending, idle > 60_000_000_000 {
                self.purgeAll()
            } else if !hasPending, idle > 30_000_000_000 {
                self.trimToCost(min(self.maxCostBytes, 16 * 1024 * 1024))
            }
        }
        idleReclamationTimer = timer
        timer.resume()
    }

    deinit {
        memoryPressureSource?.cancel()
        idleReclamationTimer?.cancel()
    }

    private func setupMemoryPressureHandler() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self, let event = self.memoryPressureSource?.data else { return }
            if event.contains(.critical) {
                self.purgeAll()
            } else {
                self.trimToCost(self.maxCostBytes / 2)
            }
        }
        self.memoryPressureSource = source
        source.resume()
    }

    // MARK: - O(1) Synchronous Lookup

    public func cachedImage(for key: PDFTileKey) -> CGImage? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return cachedImageLocked(for: key)
    }

    private func cachedImageLocked(for key: PDFTileKey) -> CGImage? {
        lastAccessUptime = DispatchTime.now().uptimeNanoseconds
        guard let entry = entries[key] else {
            missCount += 1
            return nil
        }
        hitCount += 1
        moveToFrontLocked(entry)
        return entry.image
    }

    public var cacheStats: (hits: Int, misses: Int, entryCount: Int, totalBytes: Int) {
        os_unfair_lock_lock(&lock)
        let stats = (hitCount, missCount, entries.count, totalCostBytes)
        os_unfair_lock_unlock(&lock)
        return stats
    }

    // MARK: - Asynchronous Rasterization Outside Lock

    /// Compatibility entry point for callers that supply backing scale separately.
    public func renderTileAsync(
        key: PDFTileKey,
        cropRect: CGRect? = nil,
        backingScale: CGFloat,
        completion: (@Sendable (CGImage?) -> Void)? = nil
    ) {
        renderTileAsync(
            key: key.applyingBackingScale(backingScale),
            cropRect: cropRect,
            completion: completion
        )
    }

    /// Renders at the exact raster scale carried by the cache key.
    public func renderTileAsync(
        key: PDFTileKey,
        cropRect: CGRect? = nil,
        completion: (@Sendable (CGImage?) -> Void)? = nil
    ) {
        os_unfair_lock_lock(&lock)
        if let hit = cachedImageLocked(for: key) {
            os_unfair_lock_unlock(&lock)
            completion?(hit)
            return
        }
        if pendingRenders[key] != nil {
            if let completion {
                pendingRenders[key]?.callbacks.append(completion)
            }
            os_unfair_lock_unlock(&lock)
            return
        }
        guard pendingRenders.count < 48 else {
            os_unfair_lock_unlock(&lock)
            completion?(nil)
            return
        }
        let requestToken = UUID()
        pendingRenders[key] = PendingRender(
            token: requestToken,
            callbacks: completion.map { [$0] } ?? []
        )
        os_unfair_lock_unlock(&lock)

        let laneSeed = UInt(bitPattern: key.pageIndex &+ key.tileX &+ key.tileY)
        let lane = Int(laneSeed % UInt(renderQueues.count))
        renderQueues[lane].async { [weak self] in
            guard let self else { return }
            let rendered = autoreleasepool {
                self.rasterizePageTileOnLane(
                    lane: lane,
                    key: key,
                    cropRect: cropRect,
                    requestToken: requestToken
                )
            }

            var evicted: [CGImage] = []
            os_unfair_lock_lock(&self.lock)
            // A purge may already have cancelled this request and enqueued the same key again.
            guard self.pendingRenders[key]?.token == requestToken else {
                os_unfair_lock_unlock(&self.lock)
                return
            }
            let callbacks = self.pendingRenders.removeValue(forKey: key)?.callbacks ?? []
            if let rendered {
                self.insertLocked(key: key, image: rendered, evictedOut: &evicted)
            }
            os_unfair_lock_unlock(&self.lock)

            withExtendedLifetime(evicted) {}
            for callback in callbacks {
                callback(rendered)
            }
        }
    }

    private func isCurrentRequest(key: PDFTileKey, token: UUID) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return pendingRenders[key]?.token == token
    }

    /// Prefetches nearby pages around `centerPage` for explicit tile/thumbnail consumers.
    public func prefetchWindow(
        filePath: String,
        centerPage: Int,
        pageCount: Int,
        radius: Int = 3,
        scale: CGFloat = 1.0,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        cropProvider: (@Sendable (Int) -> CGRect?)? = nil
    ) {
        guard centerPage >= 0, centerPage < pageCount, radius >= 0 else { return }
        func prefetch(_ page: Int) {
            let crop = cropProvider?(page)
            // Cap whole-page prefetch bucket at 1.0x logical (which renders at 2.0x Retina pixels via backingScale=2.0, ~7.5MB/page)
            let prefetchLogicalScale = min(1.25, max(0.5, scale))
            let key = PDFTileKey(
                filePath: filePath,
                pageIndex: page,
                scale: prefetchLogicalScale,
                cropRect: crop,
                theme: theme,
                preserveImageColors: preserveImageColors
            )
            if cachedImage(for: key) == nil {
                renderTileAsync(key: key, cropRect: crop, backingScale: 2.0, completion: nil)
            }
        }

        prefetch(centerPage)
        // Bound each distance before doing index arithmetic, and stream pages in caller order.
        let forward = min(radius, pageCount - 1 - centerPage)
        let backward = min(radius, centerPage)
        let reach = max(forward, backward)
        guard reach > 0 else { return }
        for offset in 1...reach {
            if offset <= forward { prefetch(centerPage + offset) }
            if offset <= backward { prefetch(centerPage - offset) }
        }
    }

    /// High-DPI async 5-theme thumbnail helper for side-drawer grids and preview cards
    public func renderThumbnail(
        filePath: String,
        pageIndex: Int,
        maxDimension: CGFloat = 280,
        cropRect: CGRect? = nil,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true,
        completion: @escaping @Sendable (NSImage?) -> Void
    ) {
        let key = PDFTileKey(
            filePath: filePath,
            pageIndex: pageIndex,
            scale: 0.5,
            backingScale: max(1.0, maxDimension / 240.0),
            cropRect: cropRect,
            theme: theme,
            preserveImageColors: preserveImageColors
        )
        renderTileAsync(key: key, cropRect: cropRect) { cgImage in
            guard let cgImage else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
            DispatchQueue.main.async {
                completion(nsImage)
            }
        }
    }

    /// Evicts other themes and cancels their queued or in-progress renders.
    public func purgeIfThemeChanged(_ theme: ThemePreset) {
        let callbacks = purgeCachedEntries { $0.theme != theme }
        for callback in callbacks { callback(nil) }
    }

    public func purgeDocument(filePath: String) {
        let callbacks = purgeCachedEntries { $0.filePath == filePath }
        for lane in documentLanes {
            lane.lock.lock()
            lane.documents.removeValue(forKey: filePath)
            lane.documentOrder.removeAll { $0 == filePath }
            lane.lock.unlock()
        }
        for callback in callbacks { callback(nil) }
    }

    public func purgeAll() {
        let callbacks = purgeCachedEntries { _ in true }
        for lane in documentLanes {
            lane.lock.lock()
            lane.documents.removeAll()
            lane.documentOrder.removeAll()
            lane.lock.unlock()
        }
        for callback in callbacks { callback(nil) }
    }

    /// Removes callbacks under the same lock as entries, then lets the caller deliver
    /// cancellation outside all cache/document locks. Old workers cannot consume a new token.
    private func purgeCachedEntries(matching shouldPurge: (PDFTileKey) -> Bool) -> [RenderCompletion] {
        var evicted: [CGImage] = []
        var callbacks: [RenderCompletion] = []
        os_unfair_lock_lock(&lock)
        for key in entries.keys.filter(shouldPurge) {
            if let entry = entries.removeValue(forKey: key) {
                unlinkLocked(entry)
                totalCostBytes -= entry.costBytes
                evicted.append(entry.image)
            }
        }
        for key in pendingRenders.keys.filter(shouldPurge) {
            if let request = pendingRenders.removeValue(forKey: key) {
                callbacks.append(contentsOf: request.callbacks)
            }
        }
        os_unfair_lock_unlock(&lock)
        withExtendedLifetime(evicted) {}
        return callbacks
    }

    private func trimToCost(_ targetBytes: Int) {
        var evicted: [CGImage] = []
        os_unfair_lock_lock(&lock)
        while totalCostBytes > targetBytes, let oldest = tail {
            entries.removeValue(forKey: oldest.key)
            unlinkLocked(oldest)
            totalCostBytes -= oldest.costBytes
            evicted.append(oldest.image)
        }
        os_unfair_lock_unlock(&lock)
        withExtendedLifetime(evicted) {}
    }

    // MARK: - Isolated Worker Rasterization

    private func obtainLaneDocument(lane: Int, key: PDFTileKey, requestToken: UUID) -> CGPDFDocument? {
        let documentLane = documentLanes[lane]
        guard isCurrentRequest(key: key, token: requestToken) else { return nil }
        documentLane.lock.lock()
        if let existing = documentLane.documents[key.filePath] {
            documentLane.documentOrder.removeAll { $0 == key.filePath }
            documentLane.documentOrder.append(key.filePath)
            documentLane.lock.unlock()
            return existing
        }
        documentLane.lock.unlock()

        // File parsing stays outside the lock: main-thread close/purge cannot wait on disk I/O.
        let url = URL(fileURLWithPath: key.filePath) as CFURL
        guard let doc = CGPDFDocument(url) else { return nil }
        documentLane.lock.lock()
        defer { documentLane.lock.unlock() }
        guard isCurrentRequest(key: key, token: requestToken) else { return nil }
        while documentLane.documentOrder.count >= 4 {
            documentLane.documents.removeValue(forKey: documentLane.documentOrder.removeFirst())
        }
        documentLane.documents[key.filePath] = doc
        documentLane.documentOrder.append(key.filePath)
        return doc
    }

    private func rasterizePageTileOnLane(
        lane: Int,
        key: PDFTileKey,
        cropRect: CGRect?,
        requestToken: UUID
    ) -> CGImage? {
        guard let doc = obtainLaneDocument(lane: lane, key: key, requestToken: requestToken),
              key.pageIndex >= 0, key.pageIndex < doc.numberOfPages,
              let page = doc.page(at: key.pageIndex + 1) else {
            return nil
        }

        let mediaBox = page.getBoxRect(.mediaBox)
        let effectiveBox = cropRect ?? page.getBoxRect(.cropBox)
        let validBox = effectiveBox.width > 8 && effectiveBox.height > 8 ? effectiveBox : mediaBox
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let isQuarterTurn = (rotation == 90 || rotation == 270)

        let grid = CGFloat(max(1, key.tileGrid))
        let tileW = validBox.width / grid
        let tileH = validBox.height / grid
        let subRect = CGRect(
            x: validBox.minX + CGFloat(key.tileX) * tileW,
            y: validBox.minY + CGFloat(key.tileY) * tileH,
            width: tileW,
            height: tileH
        )

        let displayW = (key.tileGrid == 1 && cropRect == nil && isQuarterTurn) ? subRect.height : subRect.width
        let displayH = (key.tileGrid == 1 && cropRect == nil && isQuarterTurn) ? subRect.width : subRect.height

        guard subRect.minX.isFinite, subRect.minY.isFinite, subRect.maxX.isFinite, subRect.maxY.isFinite,
              displayW.isFinite, displayH.isFinite, displayW > 0, displayH > 0 else { return nil }
        let pixelW = Int(min(3072, max(48, (displayW * key.rasterScale).rounded())))
        let pixelH = Int(min(3072, max(48, (displayH * key.rasterScale).rounded())))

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
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let destRect = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        let basePaper = MarginTokens.readerPaperBackground(for: .lightWhite)
        ctx.setFillColor(basePaper.cgColor)
        ctx.fill(destRect)

        ctx.saveGState()
        if key.tileGrid == 1 && cropRect == nil && rotation != 0 {
            let transform = page.getDrawingTransform(.cropBox, rect: destRect, rotate: 0, preserveAspectRatio: true)
            ctx.concatenate(transform)
            ctx.drawPDFPage(page)
        } else {
            let scaleX = CGFloat(pixelW) / subRect.width
            let scaleY = CGFloat(pixelH) / subRect.height
            ctx.scaleBy(x: scaleX, y: scaleY)
            ctx.translateBy(x: -subRect.minX, y: -subRect.minY)
            ctx.drawPDFPage(page)
        }
        ctx.restoreGState()

        guard let rawImage = ctx.makeImage() else { return nil }
        guard key.theme != .lightWhite else { return rawImage }
        return PDFThemeFilterPipeline.filteredCGImage(
            rawImage,
            for: key.theme,
            preserveImageColors: key.preserveImageColors
        )
    }

    // MARK: - Doubly-Linked LRU Helpers (Must Hold `lock`)

    private func insertLocked(key: PDFTileKey, image: CGImage, evictedOut: inout [CGImage]) {
        // Oversized results can be delivered to their consumer without violating the LRU budget.
        guard image.bytesPerRow * image.height <= maxCostBytes else { return }
        if let existing = entries.removeValue(forKey: key) {
            unlinkLocked(existing)
            totalCostBytes -= existing.costBytes
            evictedOut.append(existing.image)
        }
        let entry = CacheEntry(key: key, image: image)
        entries[key] = entry
        pushFrontLocked(entry)
        totalCostBytes += entry.costBytes

        while (totalCostBytes > maxCostBytes || entries.count > maxEntryCount),
              let oldest = tail, oldest !== entry {
            entries.removeValue(forKey: oldest.key)
            unlinkLocked(oldest)
            totalCostBytes -= oldest.costBytes
            evictedOut.append(oldest.image)
        }
    }

    private func moveToFrontLocked(_ entry: CacheEntry) {
        guard head !== entry else { return }
        unlinkLocked(entry)
        pushFrontLocked(entry)
    }

    private func pushFrontLocked(_ entry: CacheEntry) {
        entry.prev = nil
        entry.next = head
        head?.prev = entry
        head = entry
        if tail == nil {
            tail = entry
        }
    }

    private func unlinkLocked(_ entry: CacheEntry) {
        let p = entry.prev
        let n = entry.next
        if let p {
            p.next = n
        } else {
            head = n
        }
        if let n {
            n.prev = p
        } else {
            tail = p
        }
        entry.prev = nil
        entry.next = nil
    }
}
