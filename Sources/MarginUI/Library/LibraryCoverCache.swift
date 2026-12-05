import SwiftUI
import AppKit
import CoreGraphics
import CoreText
import ImageIO
import PDFKit
import CryptoKit
import Compression
import os
import MarginCore
import XmindCore
import ReaderEngine

// MARK: - Semantic library surfaces shared with the five app themes

struct MN4LibraryTheme {
    let palette: MarginThemePalette

    static func resolvedPaperRGBA(for palette: MarginThemePalette) -> MarginRGBA {
        let base = MarginTokens.readerPaperBackground(for: palette.preset)
        if palette.isDark && base.r > 0.5 {
            return palette.cardElevatedBackground
        }
        return base
    }

    var isLightDefault: Bool { palette.preset == .lightWhite }
    var sidebarBackground: Color { palette.sidebarBackground.color }
    var headerBarBackground: Color { palette.toolbarBackground.color }
    var stageBackground: Color { palette.libraryShelfBackground.color }
    var activeBlue: Color { palette.accent.color }
    var selectedSidebarPill: Color { palette.sidebarSelectionPill.color }
    var hoverSidebarPill: Color { palette.hoverFill.color }
    var sidebarVerticalDivider: Color { palette.divider.color }
    var stageHairline: Color { palette.divider.color }
    var sidebarSectionDivider: Color { palette.divider.color }
    var primaryText: Color { palette.primaryText.color }
    var sidebarRowText: Color { palette.primaryText.color }
    var sidebarIconColor: Color { palette.secondaryText.color }
    var toolbarIconColor: Color { palette.secondaryText.color }
    var secondaryText: Color { palette.secondaryText.color }
    var mutedText: Color { palette.mutedText.color }
    var searchFieldFill: Color { palette.cardBackground.color }
    var searchFieldBorder: Color { palette.cardBorder.color }
    var paperSurface: Color { palette.cardBackground.color }
    var elevatedControlFill: Color { palette.cardElevatedBackground.color }
    var segmentedTrackFill: Color { palette.segmentedTrack.color }
    var segmentedActiveThumbFill: Color { palette.segmentedActiveThumb.color }
    var documentPagePaperFill: Color { Self.resolvedPaperRGBA(for: palette).color }
    var documentThumbnailMultiplyTint: Color { Self.resolvedPaperRGBA(for: palette).color }
    var onAccentText: Color { palette.onAccentForeground.color }
    var countBadgeFill: Color { palette.subtleSurface.color }
    var paperBorder: Color { palette.cardBorder.color }

    static func stableColorSeed(for identifier: String) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(hash % 10007)
    }
}

// MARK: - Cooperative Async Render Concurrency Gate

private actor CoverRenderGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let limit: Int
    private var running = 0
    private var waiters: [Waiter] = []

    init(limit: Int = 3) {
        self.limit = max(1, limit)
    }

    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if running < limit {
            running += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }

    func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().continuation.resume(returning: true)
        } else {
            running = max(0, running - 1)
        }
    }
}

// MARK: - Bounded Cover Thumbnail Cache

public final class LibraryCoverCache: @unchecked Sendable {
    public static let shared = LibraryCoverCache()
    public static let defaultCoverPointSize = CGSize(width: 160, height: 220)

    private enum CoverSourceKind: String, CaseIterable, Sendable {
        case source, fallback
    }

    /// Rendered images are immutable after publication; only cache bookkeeping mutates.
    private struct CoverImage: @unchecked Sendable {
        let image: NSImage
        let sourceKind: CoverSourceKind
    }

    /// Accessed only under lockPtr; the terminal decision is shared by all waiters.
    private final class RequestState: @unchecked Sendable {
        enum Phase: Equatable, Sendable { case active, completed, invalidated }
        var phase: Phase = .active
        var subscriberIDs: Set<UUID> = []
    }

    private struct CoverRequest: Sendable {
        let id = UUID()
        let state = RequestState()
        let documentID: String
        let key: String
        let generation: UUID?
        let epoch: UUID?
        let directory: URL

        func diskURL(for kind: CoverSourceKind) -> URL {
            let identity = "\(key)|\(epoch?.uuidString ?? "initial")|\(generation?.uuidString ?? "initial")"
            let hash = LibraryCoverCache.safeHash(identity)
            return directory.appendingPathComponent("thumb_v12_\(hash)_\(kind.rawValue).png")
        }
    }

    private struct InflightLoad: Sendable {
        let request: CoverRequest
        let task: Task<CoverImage?, Never>
    }

    private struct InflightSubscription: Sendable {
        let load: InflightLoad
        let subscriberID: UUID
    }

    private final class CacheEntry {
        let key: String
        var value: CoverImage
        var costBytes: Int
        var diskURL: URL?
        var prev: CacheEntry?
        var next: CacheEntry?

        init(key: String, value: CoverImage, costBytes: Int, diskURL: URL?) {
            self.key = key
            self.value = value
            self.costBytes = costBytes
            self.diskURL = diskURL
        }
    }

    private let maxCount = 160
    private let maxCostBytes = 32 * 1024 * 1024
    // One lock orders invalidation, task registration and memory publication.
    private let lockPtr: UnsafeMutablePointer<os_unfair_lock>
    private var table: [String: CacheEntry] = [:]
    private var head: CacheEntry?
    private var tail: CacheEntry?
    private var currentCostBytes = 0
    private var inflightTasks: [String: InflightLoad] = [:]
    // Bound invalidation history; active registrations remain valid across epoch rollover.
    private var documentGenerations: [String: UUID] = [:]
    private var cacheEpoch: UUID?
    private let renderGate = CoverRenderGate(limit: 3)

    private init() {
        lockPtr = .allocate(capacity: 1)
        lockPtr.initialize(to: os_unfair_lock())
    }

    deinit {
        // The table retains every entry while the doubly linked ownership cycles are broken.
        for entry in table.values {
            entry.prev = nil
            entry.next = nil
        }
        lockPtr.deinitialize(count: 1)
        lockPtr.deallocate()
    }

    private static var fallbackMediaDirectoryURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("aexus-margin-media", isDirectory: true)
    }

    public static var coversDirectoryURL: URL {
        coversDirectoryURL(in: nil)
    }

    public static func coversDirectoryURL(in mediaDirectoryURL: URL?) -> URL {
        let dir = (mediaDirectoryURL ?? fallbackMediaDirectoryURL).appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cachedValue(forKey key: String, ifCurrent request: CoverRequest? = nil) -> CoverImage? {
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        if let request, !isCurrentLocked(request) { return nil }
        guard let entry = table[key] else { return nil }
        moveToHeadLocked(entry)
        return entry.value
    }

    public func cachedImage(forKey key: String) -> NSImage? {
        cachedValue(forKey: key)?.image
    }

    public func storeImage(_ image: NSImage, forKey key: String) {
        _ = storeCover(CoverImage(image: image, sourceKind: .source), forKey: key)
    }

    private func decodedCostBytes(of image: NSImage) -> Int {
        var total = 0
        // Logical point size can conceal a much larger bitmap or multiple scale representations.
        for representation in image.representations {
            let width = representation.pixelsWide
            let height = representation.pixelsHigh
            guard width > 0, height > 0 else { continue }
            let (rgbaRowBytes, overflow) = width.multipliedReportingOverflow(by: 4)
            guard !overflow else { return maxCostBytes + 1 }
            let rowBytes = max(rgbaRowBytes, (representation as? NSBitmapImageRep)?.bytesPerRow ?? 0)
            guard rowBytes <= maxCostBytes, height <= maxCostBytes / rowBytes else {
                return maxCostBytes + 1
            }
            let cost = rowBytes * height
            guard cost <= maxCostBytes - total else { return maxCostBytes + 1 }
            total += cost
        }
        if total > 0 { return total }
        // Vector-only callers still receive a bounded estimate without forcing rasterization.
        let width = ceil(image.size.width * 2)
        let height = ceil(image.size.height * 2)
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= CGFloat(maxCostBytes / 4), height <= CGFloat(maxCostBytes / 4) else {
            return maxCostBytes + 1
        }
        let rowBytes = Int(width) * 4
        let pixelHeight = Int(height)
        guard pixelHeight <= maxCostBytes / rowBytes else { return maxCostBytes + 1 }
        return rowBytes * pixelHeight
    }

    private func storeCover(
        _ value: CoverImage,
        forKey key: String,
        request: CoverRequest? = nil,
        diskURL: URL? = nil
    ) -> Bool {
        let cost = decodedCostBytes(of: value.image)
        var evicted: [CacheEntry] = []
        var replacedValue: CoverImage?

        os_unfair_lock_lock(lockPtr)
        if let request, !isCurrentLocked(request) {
            os_unfair_lock_unlock(lockPtr)
            return false
        }
        if cost > maxCostBytes {
            // Deliver an oversized result to its caller without flushing the entire LRU for it.
            if let existing = table.removeValue(forKey: key) {
                removeLocked(existing)
                currentCostBytes = max(0, currentCostBytes - existing.costBytes)
                evicted.append(existing)
            }
        } else if let existing = table[key] {
            currentCostBytes -= existing.costBytes
            replacedValue = existing.value
            existing.value = value
            existing.costBytes = cost
            existing.diskURL = diskURL
            currentCostBytes += cost
            moveToHeadLocked(existing)
        } else {
            let entry = CacheEntry(key: key, value: value, costBytes: cost, diskURL: diskURL)
            table[key] = entry
            insertAtHeadLocked(entry)
            currentCostBytes += cost
        }
        while (table.count > maxCount || currentCostBytes > maxCostBytes), let lru = tail {
            removeLocked(lru)
            table.removeValue(forKey: lru.key)
            currentCostBytes = max(0, currentCostBytes - lru.costBytes)
            evicted.append(lru)
        }
        os_unfair_lock_unlock(lockPtr)
        withExtendedLifetime(evicted) {}
        withExtendedLifetime(replacedValue) {}
        return true
    }

    public func invalidate(forDocumentID docID: String) {
        var removed: [CacheEntry] = []
        var cancelled: [InflightLoad] = []
        os_unfair_lock_lock(lockPtr)
        let rollsEpoch = documentGenerations[docID] == nil && documentGenerations.count >= maxCount
        if rollsEpoch {
            cacheEpoch = UUID()
            documentGenerations.removeAll(keepingCapacity: true)
        } else {
            documentGenerations[docID] = UUID()
        }
        let cachedKeys = table.keys.filter { $0.hasPrefix(docID + "|") }
        for key in cachedKeys {
            if let entry = table.removeValue(forKey: key) {
                removeLocked(entry)
                currentCostBytes = max(0, currentCostBytes - entry.costBytes)
                removed.append(entry)
            }
        }
        let loadingKeys = inflightTasks.keys.filter { inflightTasks[$0]?.request.documentID == docID }
        for key in loadingKeys {
            if let load = inflightTasks.removeValue(forKey: key) {
                load.request.state.phase = .invalidated
                cancelled.append(load)
            }
        }
        os_unfair_lock_unlock(lockPtr)

        for load in cancelled { load.task.cancel() }
        let diskURLs = Set(removed.compactMap(\.diskURL) + cancelled.flatMap { load in
            CoverSourceKind.allCases.map { load.request.diskURL(for: $0) }
        })
        if !diskURLs.isEmpty {
            Task.detached(priority: .utility) {
                for url in diskURLs { try? FileManager.default.removeItem(at: url) }
            }
        }
        withExtendedLifetime(removed) {}
    }

    /// Metadata identity keeps a newly indexed EPUB cover separate from its former fallback.
    public static func coverIdentity(for doc: MarginDocument) -> String {
        let fields = [
            doc.format.rawValue, doc.filePath, doc.coverImagePath ?? "",
            String(doc.fileSize), doc.title, String(doc.pageCount)
        ]
        let serialized = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return "\(doc.id)|v9-source-page-1|\(safeHash(serialized))"
    }

    private static func baseCacheKey(for doc: MarginDocument, targetSize: CGSize) -> String {
        "\(coverIdentity(for: doc))|\(Int(targetSize.width))x\(Int(targetSize.height))"
    }

    public static func coverRequestID(
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize
    ) -> String {
        let baseKey = baseCacheKey(for: doc, targetSize: targetSize)
        return theme == .lightWhite ? baseKey : "\(baseKey)|theme:\(theme.rawValue)"
    }

    /// Memory-only lookup. Source photographs share one image and one LRU cost across themes.
    public func cachedCover(
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize
    ) -> NSImage? {
        cachedCoverValue(for: doc, theme: theme, targetSize: targetSize)?.image
    }

    private func cachedCoverValue(
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize,
        ifCurrent request: CoverRequest? = nil
    ) -> CoverImage? {
        let base = cachedValue(forKey: Self.baseCacheKey(for: doc, targetSize: targetSize), ifCurrent: request)
        if theme == .lightWhite || base?.sourceKind == .source { return base }
        return cachedValue(
            forKey: Self.coverRequestID(for: doc, theme: theme, targetSize: targetSize), ifCurrent: request
        )
    }

    /// Synchronous resolution remains available for prohibited-activation offscreen snapshots.
    public func resolveImmediateCover(
        for doc: MarginDocument,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize,
        mediaDirectoryURL: URL? = nil
    ) -> NSImage? {
        let request = makeRequest(
            documentID: doc.id, key: Self.baseCacheKey(for: doc, targetSize: targetSize),
            mediaDirectoryURL: mediaDirectoryURL
        )
        let isHeadless = ProcessInfo.processInfo.environment["AEXUS_HEADLESS_TEST"] == "1"
            || (Thread.isMainThread && MainActor.assumeIsolated { NSApp?.activationPolicy() == .prohibited })
        return renderCoverSync(
            doc: doc, request: request, targetSize: targetSize,
            allowSourceRendering: isHeadless || doc.fileSize < 28 * 1024 * 1024
        )?.image
    }

    /// Only virtual covers need theme rendering; their provenance comes from the base result.
    public func themedCover(
        from baseImage: NSImage,
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize
    ) -> NSImage {
        guard theme != .lightWhite else { return baseImage }
        let request = makeRequest(
            documentID: doc.id, key: Self.coverRequestID(for: doc, theme: theme, targetSize: targetSize),
            mediaDirectoryURL: nil
        )
        guard let base = cachedValue(
            forKey: Self.baseCacheKey(for: doc, targetSize: targetSize), ifCurrent: request
        ), base.image === baseImage, base.sourceKind == .fallback else { return baseImage }
        return renderThemedCover(base, doc: doc, theme: theme, targetSize: targetSize, request: request)?.image ?? baseImage
    }

    private func makeRequest(documentID: String, key: String, mediaDirectoryURL: URL?) -> CoverRequest {
        os_unfair_lock_lock(lockPtr)
        let generation = documentGenerations[documentID]
        let epoch = cacheEpoch
        os_unfair_lock_unlock(lockPtr)
        let directory = (mediaDirectoryURL ?? Self.fallbackMediaDirectoryURL).appendingPathComponent("Covers", isDirectory: true)
        return CoverRequest(documentID: documentID, key: key, generation: generation, epoch: epoch, directory: directory)
    }

    private func isCurrentLocked(_ request: CoverRequest) -> Bool {
        guard request.state.phase == .active else { return false }
        // Registered work survives history rollover; document invalidation removes this identity.
        if inflightTasks[request.key]?.request.id == request.id { return true }
        return cacheEpoch == request.epoch && documentGenerations[request.documentID] == request.generation
    }

    private func isCurrent(_ request: CoverRequest) -> Bool {
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        return isCurrentLocked(request)
    }

    private func hasCurrentDiskIdentity(_ request: CoverRequest) -> Bool {
        let diskURLs = CoverSourceKind.allCases.map { request.diskURL(for: $0) }
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        if cacheEpoch == request.epoch && documentGenerations[request.documentID] == request.generation {
            return true
        }
        // Registered work and cached images can outlive an unrelated history rollover.
        if let replacement = inflightTasks[request.key]?.request,
           replacement.epoch == request.epoch, replacement.generation == request.generation {
            return true
        }
        if let cachedURL = table[request.key]?.diskURL { return diskURLs.contains(cachedURL) }
        return false
    }

    private func lookupOrCreateInflightTask(
        documentID: String,
        key: String,
        mediaDirectoryURL: URL?,
        parent: CoverRequest?,
        factory: (CoverRequest) -> Task<CoverImage?, Never>
    ) -> InflightSubscription? {
        let directory = (mediaDirectoryURL ?? Self.fallbackMediaDirectoryURL).appendingPathComponent("Covers", isDirectory: true)
        let subscriberID = UUID()
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        if let parent {
            guard parent.documentID == documentID, parent.state.phase == .active,
                  inflightTasks[parent.key]?.request.id == parent.id else { return nil }
        }
        if let existing = inflightTasks[key] {
            existing.request.state.subscriberIDs.insert(subscriberID)
            return InflightSubscription(load: existing, subscriberID: subscriberID)
        }
        // Registration and its first subscriber become visible together.
        let request = CoverRequest(
            documentID: documentID, key: key, generation: documentGenerations[documentID],
            epoch: cacheEpoch, directory: directory
        )
        request.state.subscriberIDs.insert(subscriberID)
        let created = InflightLoad(request: request, task: factory(request))
        inflightTasks[key] = created
        return InflightSubscription(load: created, subscriberID: subscriberID)
    }

    private func cancelSubscription(_ subscription: InflightSubscription) {
        let load = subscription.load
        os_unfair_lock_lock(lockPtr)
        load.request.state.subscriberIDs.remove(subscription.subscriberID)
        let shouldCancel = load.request.state.phase == .active
            && load.request.state.subscriberIDs.isEmpty
            && inflightTasks[load.request.key]?.request.id == load.request.id
        if shouldCancel {
            load.request.state.phase = .invalidated
            inflightTasks.removeValue(forKey: load.request.key)
        }
        os_unfair_lock_unlock(lockPtr)
        // Cancellation may invoke another subscription's handler; never do it under lockPtr.
        if shouldCancel { load.task.cancel() }
    }

    private func finishInflightTask(_ subscription: InflightSubscription) -> Bool {
        let request = subscription.load.request
        os_unfair_lock_lock(lockPtr)
        defer { os_unfair_lock_unlock(lockPtr) }
        guard request.state.subscriberIDs.remove(subscription.subscriberID) != nil else { return false }
        switch request.state.phase {
        case .invalidated:
            return false
        case .completed:
            // Other waiters share this terminal decision after the first removes the registration.
            return true
        case .active:
            guard inflightTasks[request.key]?.request.id == request.id else {
                request.state.phase = .invalidated
                return false
            }
            request.state.phase = .completed
            inflightTasks.removeValue(forKey: request.key)
            return true
        }
    }

    private func completedValue(_ subscription: InflightSubscription) async -> CoverImage? {
        await withTaskCancellationHandler {
            let result = await subscription.load.task.value
            let accepted = finishInflightTask(subscription)
            guard !Task.isCancelled, accepted else { return nil }
            return result
        } onCancel: {
            // Recycled shelf cells release only their own interest in a shared render.
            self.cancelSubscription(subscription)
        }
    }

    private func loadCoverValue(
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize,
        mediaDirectoryURL: URL?,
        parent: CoverRequest? = nil
    ) async -> CoverImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = cachedCoverValue(
            for: doc, theme: theme, targetSize: targetSize, ifCurrent: parent
        ) { return cached }
        let key = Self.coverRequestID(for: doc, theme: theme, targetSize: targetSize)
        guard let load = lookupOrCreateInflightTask(
            documentID: doc.id, key: key, mediaDirectoryURL: mediaDirectoryURL, parent: parent,
            factory: { request in
                Task.detached(priority: .utility) { [weak self] () -> CoverImage? in
                    guard let self else { return nil }
                    if theme != .lightWhite {
                        // The parent stays registered across both cached and asynchronous base lookup.
                        guard let base = await self.loadCoverValue(
                            for: doc, theme: .lightWhite, targetSize: targetSize,
                            mediaDirectoryURL: mediaDirectoryURL, parent: request
                        ), !Task.isCancelled, self.isCurrent(request) else { return nil }
                        if base.sourceKind == .source { return base }
                        guard await self.renderGate.acquire() else { return nil }
                        let result = autoreleasepool {
                            self.renderThemedCover(
                                base, doc: doc, theme: theme, targetSize: targetSize, request: request
                            )
                        }
                        await self.renderGate.release()
                        return result
                    }
                    // White is the base key: render directly instead of awaiting our own task.
                    guard await self.renderGate.acquire() else { return nil }
                    let result = autoreleasepool {
                        self.renderCoverSync(doc: doc, request: request, targetSize: targetSize)
                    }
                    await self.renderGate.release()
                    return result
                }
            }
        ) else { return nil }
        return await completedValue(load)
    }

    public func loadOrRenderCover(
        for doc: MarginDocument,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize,
        mediaDirectoryURL: URL? = nil
    ) async -> NSImage? {
        await loadCoverValue(
            for: doc, theme: .lightWhite, targetSize: targetSize, mediaDirectoryURL: mediaDirectoryURL
        )?.image
    }

    public func loadThemedCover(
        for doc: MarginDocument,
        theme: ThemePreset,
        targetSize: CGSize = LibraryCoverCache.defaultCoverPointSize,
        mediaDirectoryURL: URL? = nil
    ) async -> NSImage? {
        await loadCoverValue(
            for: doc, theme: theme, targetSize: targetSize, mediaDirectoryURL: mediaDirectoryURL
        )?.image
    }

    private func renderThemedCover(
        _ base: CoverImage, doc: MarginDocument, theme: ThemePreset, targetSize: CGSize, request: CoverRequest
    ) -> CoverImage? {
        guard !Task.isCancelled, isCurrent(request) else { return nil }
        if let cached = cachedValue(forKey: request.key, ifCurrent: request) { return cached }
        guard let image = Self.renderStylizedFallbackCover(
            seedKey: "\(doc.id)|\(doc.title)",
            title: doc.title, subtitle: Self.fallbackCoverSubtitle(for: doc),
            format: doc.format, theme: theme, pointSize: targetSize, scale: 2
        ) else { return base }
        let result = CoverImage(image: image, sourceKind: .fallback)
        return storeCover(result, forKey: request.key, request: request) ? result : nil
    }

    private func renderCoverSync(
        doc: MarginDocument, request: CoverRequest, targetSize: CGSize, allowSourceRendering: Bool = true
    ) -> CoverImage? {
        guard !Task.isCancelled, isCurrent(request) else { return nil }
        if let cached = cachedValue(forKey: request.key, ifCurrent: request) { return cached }
        let maxThumbPx = max(targetSize.width, targetSize.height) * 2.5
        // The filename preserves provenance without opening the source PDF/EPUB again.
        for kind in CoverSourceKind.allCases {
            let url = request.diskURL(for: kind)
            if FileManager.default.fileExists(atPath: url.path),
               let image = Self.downsampleImage(at: url, maxPixelSize: maxThumbPx) {
                let result = CoverImage(image: image, sourceKind: kind)
                return storeCover(result, forKey: request.key, request: request, diskURL: url) ? result : nil
            }
        }
        if let explicitCover = Self.validExplicitCoverPath(for: doc),
           let image = Self.downsampleImage(at: URL(fileURLWithPath: explicitCover), maxPixelSize: maxThumbPx) {
            let result = CoverImage(image: image, sourceKind: .source)
            return storeCover(result, forKey: request.key, request: request) ? result : nil
        }
        guard allowSourceRendering, !Task.isCancelled, isCurrent(request),
              let result = Self.renderSourceCover(for: doc, pointSize: targetSize, scale: 2) else { return nil }
        let url = request.diskURL(for: result.sourceKind)
        guard storeCover(result, forKey: request.key, request: request, diskURL: url),
              !Task.isCancelled, isCurrent(request) else { return nil }
        try? FileManager.default.createDirectory(at: request.directory, withIntermediateDirectories: true)
        Self.persistPNG(result.image, to: url)
        guard !Task.isCancelled, isCurrent(request) else {
            // A cancelled subscriber may immediately be replaced by a new request for the
            // same disk key. Only document invalidation makes that file obsolete.
            if !hasCurrentDiskIdentity(request) {
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        }
        return result
    }


    // MARK: - Intrusive LRU Helpers (Caller Holds Lock)

    private func insertAtHeadLocked(_ entry: CacheEntry) {
        entry.prev = nil
        entry.next = head
        head?.prev = entry
        head = entry
        if tail == nil {
            tail = entry
        }
    }

    private func removeLocked(_ entry: CacheEntry) {
        let p = entry.prev
        let n = entry.next
        if let p { p.next = n } else { head = n }
        if let n { n.prev = p } else { tail = p }
        entry.prev = nil
        entry.next = nil
    }

    private func moveToHeadLocked(_ entry: CacheEntry) {
        guard head !== entry else { return }
        removeLocked(entry)
        insertAtHeadLocked(entry)
    }

    // MARK: - Format-Specific High-DPI Cover Renderers

    private static func safeHash(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(128, Int(maxPixelSize))
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: CGFloat(cgImg.width) * 0.5, height: CGFloat(cgImg.height) * 0.5))
    }

    private static func persistPNG(_ image: NSImage, to url: URL) {
        guard !Task.isCancelled,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let data = rep.representation(using: .png, properties: [:]), !Task.isCancelled {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func renderSourceCover(for doc: MarginDocument, pointSize: CGSize, scale: CGFloat) -> CoverImage? {
        let sourceURL = URL(fileURLWithPath: doc.filePath)
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            let image: NSImage?
            let maxPixelSize = max(pointSize.width, pointSize.height) * scale * 1.25
            switch doc.format {
            case .pdf:
                image = renderPDFPageCover(url: sourceURL, pointSize: pointSize, scale: scale)
            case .image:
                image = downsampleImage(at: sourceURL, maxPixelSize: maxPixelSize)
            case .epub:
                image = extractEPUBCoverImage(url: sourceURL, maxPixelSize: maxPixelSize)
            case .markdown:
                let preview = (try? String(contentsOf: sourceURL, encoding: .utf8)) ?? ""
                image = renderMarkdownCover(title: doc.title, markdownText: preview, pointSize: pointSize, scale: scale)
            case .media:
                image = nil
            }
            if let image { return CoverImage(image: image, sourceKind: .source) }
        }
        return renderStylizedFallbackCover(
            seedKey: "\(doc.id)|\(doc.title)",
            title: doc.title, subtitle: fallbackCoverSubtitle(for: doc),
            format: doc.format, pointSize: pointSize, scale: scale
        ).map { CoverImage(image: $0, sourceKind: .fallback) }
    }

    private static func renderPDFPageCover(url: URL, pointSize: CGSize, scale: CGFloat) -> NSImage? {
        guard let pdf = CGPDFDocument(url as CFURL), let page = pdf.page(at: 1) else { return nil }
        let crop = page.getBoxRect(.cropBox)
        let box: CGPDFBox = crop.width > 1 && crop.height > 1 ? .cropBox : .mediaBox
        let source = page.getBoxRect(box)
        guard source.width > 1, source.height > 1 else { return nil }

        // Keep the true first-page proportions, including rotated landscape PDFs.
        // Drawing the vector page directly avoids a PDFKit-thumbnail resampling pass.
        let rotated = abs(page.rotationAngle) % 180 == 90
        let pageWidth = rotated ? source.height : source.width
        let pageHeight = rotated ? source.width : source.height
        let fit = min(pointSize.width / pageWidth, pointSize.height / pageHeight)
        let imageSize = NSSize(width: pageWidth * fit, height: pageHeight * fit)
        let renderScale = max(2, scale)
        let pixelW = max(1, Int(ceil(imageSize.width * renderScale)))
        let pixelH = max(1, Int(ceil(imageSize.height * renderScale)))
        guard let ctx = CGContext(
            data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let bounds = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        ctx.setFillColor(MarginRGBA(hex: 0xFFFFFF).cgColor)
        ctx.fill(bounds)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.concatenate(page.getDrawingTransform(box, rect: bounds, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: imageSize)
    }

    private static func extractEPUBCoverImage(url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let archiveData = try? Data(contentsOf: url, options: .mappedIfSafe),
              archiveData.count > 30 else { return nil }

        let entries = scanZipEntries(in: archiveData)
        guard !entries.isEmpty else { return nil }

        let imageExts: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
        var bestEntry: ZipEntrySlice? = nil

        if let containerEntry = entries.first(where: { $0.name.lowercased() == "meta-inf/container.xml" }),
           let containerData = inflateEntry(containerEntry, from: archiveData),
           let containerXML = String(data: containerData, encoding: .utf8),
           let opfPath = firstRegexGroup(pattern: #"full-path\s*=\s*"([^"]+)""#, in: containerXML),
           let opfEntry = entries.first(where: { $0.name.caseInsensitiveCompare(opfPath) == .orderedSame }),
           let opfData = inflateEntry(opfEntry, from: archiveData),
           let opfXML = String(data: opfData, encoding: .utf8) {
            let opfDir = (opfPath as NSString).deletingLastPathComponent
            if let coverHref = firstRegexGroup(pattern: #"<item[^>]+properties\s*=\s*"[^"]*cover-image[^"]*"[^>]+href\s*=\s*"([^"]+)""#, in: opfXML)
                ?? firstRegexGroup(pattern: #"<item[^>]+href\s*=\s*"([^"]+)"[^>]+properties\s*=\s*"[^"]*cover-image[^"]*""#, in: opfXML)
                ?? firstRegexGroup(pattern: #"<item[^>]+id\s*=\s*"[^"]*cover[^"]*"[^>]+href\s*=\s*"([^"]+\.(?:jpg|jpeg|png|webp))""#, in: opfXML) {
                let resolved = opfDir.isEmpty ? coverHref : (opfDir as NSString).appendingPathComponent(coverHref)
                let decoded = resolved.removingPercentEncoding ?? resolved
                bestEntry = entries.first { $0.name.caseInsensitiveCompare(decoded) == .orderedSame }
            }
        }

        if bestEntry == nil {
            bestEntry = entries.first { entry in
                let ext = (entry.name as NSString).pathExtension.lowercased()
                return imageExts.contains(ext) && entry.name.lowercased().contains("cover")
            } ?? entries.first { entry in
                let ext = (entry.name as NSString).pathExtension.lowercased()
                return imageExts.contains(ext) && entry.uncompressedSize > 4096
            }
        }

        guard let chosen = bestEntry,
              let imgData = inflateEntry(chosen, from: archiveData) else { return nil }

        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(imgData as CFData, srcOpts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(128, Int(maxPixelSize))
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: CGFloat(cgImg.width) * 0.5, height: CGFloat(cgImg.height) * 0.5))
    }

    private struct ZipEntrySlice {
        let name: String
        let method: UInt16
        let compressedOffset: Int
        let compressedSize: Int
        let uncompressedSize: Int
    }

    private static func scanZipEntries(in data: Data) -> [ZipEntrySlice] {
        let count = data.count
        let searchStart = max(0, count - 65557)
        var eocdOffset = -1
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var i = count - 22
            while i >= searchStart {
                if base[i] == 0x50 && base[i + 1] == 0x4B && base[i + 2] == 0x05 && base[i + 3] == 0x06 {
                    eocdOffset = i
                    break
                }
                i -= 1
            }
        }
        guard eocdOffset >= 0, eocdOffset + 22 <= count else { return [] }

        func readU16(_ offset: Int) -> UInt16 {
            guard offset + 2 <= count else { return 0 }
            return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        }
        func readU32(_ offset: Int) -> Int {
            guard offset + 4 <= count else { return 0 }
            let b0 = Int(data[offset])
            let b1 = Int(data[offset + 1]) << 8
            let b2 = Int(data[offset + 2]) << 16
            let b3 = Int(data[offset + 3]) << 24
            return b0 | b1 | b2 | b3
        }

        let totalEntries = Int(readU16(eocdOffset + 10))
        var cdPos = readU32(eocdOffset + 16)
        var results: [ZipEntrySlice] = []
        results.reserveCapacity(min(totalEntries, 512))

        for _ in 0..<min(totalEntries, 2000) {
            guard cdPos + 46 <= count else { break }
            guard data[cdPos] == 0x50, data[cdPos + 1] == 0x4B, data[cdPos + 2] == 0x01, data[cdPos + 3] == 0x02 else { break }
            let method = readU16(cdPos + 10)
            let compSize = readU32(cdPos + 20)
            let uncompSize = readU32(cdPos + 24)
            let nameLen = Int(readU16(cdPos + 28))
            let extraLen = Int(readU16(cdPos + 30))
            let commentLen = Int(readU16(cdPos + 32))
            let localHeaderOffset = readU32(cdPos + 42)

            if cdPos + 46 + nameLen <= count,
               localHeaderOffset >= 0, localHeaderOffset + 30 <= count {
                let nameData = data.subdata(in: (cdPos + 46)..<(cdPos + 46 + nameLen))
                let name = String(data: nameData, encoding: .utf8) ?? ""
                let localNameLen = Int(readU16(localHeaderOffset + 26))
                let localExtraLen = Int(readU16(localHeaderOffset + 28))
                let payloadOffset = localHeaderOffset + 30 + localNameLen + localExtraLen
                if payloadOffset >= 0 && payloadOffset + compSize <= count && compSize >= 0 && uncompSize <= 24 * 1024 * 1024 {
                    results.append(ZipEntrySlice(
                        name: name,
                        method: method,
                        compressedOffset: payloadOffset,
                        compressedSize: compSize,
                        uncompressedSize: uncompSize
                    ))
                }
            }
            cdPos += 46 + nameLen + extraLen + commentLen
        }
        return results
    }

    private static func inflateEntry(_ entry: ZipEntrySlice, from archive: Data) -> Data? {
        guard entry.compressedSize > 0 else { return Data() }
        let slice = archive.subdata(in: entry.compressedOffset..<(entry.compressedOffset + entry.compressedSize))
        if entry.method == 0 {
            return slice
        }
        guard entry.method == 8, entry.uncompressedSize > 0 else { return nil }
        let dstCapacity = max(entry.uncompressedSize + 64, 4096)
        var dst = Data(count: dstCapacity)
        let decodedBytes: Int = slice.withUnsafeBytes { srcRaw in
            dst.withUnsafeMutableBytes { dstRaw in
                guard let srcPtr = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstPtr = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(dstPtr, dstCapacity, srcPtr, slice.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decodedBytes > 0 else { return nil }
        dst.count = decodedBytes
        return dst
    }

    private static func firstRegexGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1 else { return nil }
        let r = m.range(at: 1)
        return r.location != NSNotFound ? ns.substring(with: r) : nil
    }

    /// Clean unlined editorial paper miniature for Markdown documents (zero top colored stripe, zero heavy gray border).
    private static func renderMarkdownCover(title: String, markdownText: String, pointSize: CGSize, scale: CGFloat) -> NSImage? {
        let pixelW = max(64, Int(pointSize.width * scale))
        let pixelH = max(84, Int(pointSize.height * scale))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.scaleBy(x: scale, y: scale)
        let w = pointSize.width
        let h = pointSize.height
        let lightPalette = MarginTokens.palette(for: .lightWhite)

        // Preserve the document's original paper colors in library previews.
        ctx.setFillColor(MarginTokens.readerPaperBackground(for: .lightWhite).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Clean editorial document heading block
        drawCoreTextBlock(
            in: ctx,
            text: title,
            rect: CGRect(x: 14, y: h - 52, width: w - 26, height: 34),
            font: CTFontCreateWithName("PingFangSC-Semibold" as CFString, 10.5, nil),
            color: MarginTokens.readerPaperInk(for: .lightWhite).cgColor,
            lineSpacing: 2.2
        )

        // Delicate hairline editorial rule below title
        ctx.setStrokeColor(lightPalette.divider.withOpacity(0.75).cgColor)
        ctx.setLineWidth(MarginTokens.Stroke.hairline)
        ctx.move(to: CGPoint(x: 14, y: h - 57))
        ctx.addLine(to: CGPoint(x: w - 14, y: h - 57))
        ctx.strokePath()

        let cleanedLines = markdownText
            .components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                while s.hasPrefix("#") || s.hasPrefix(">") || s.hasPrefix("-") || s.hasPrefix("*") {
                    s.removeFirst()
                    s = s.trimmingCharacters(in: .whitespaces)
                }
                return s.replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: "`", with: "")
                    .replacingOccurrences(of: "$$", with: "")
                    .replacingOccurrences(of: "$", with: "")
                    .replacingOccurrences(of: "\\%", with: "%")
                    .replacingOccurrences(of: "\\_", with: "_")
                    .replacingOccurrences(of: "\\mathcal", with: "")
                    .replacingOccurrences(of: "\\mathbb", with: "")
                    .replacingOccurrences(of: "\\mathrm", with: "")
                    .replacingOccurrences(of: "\\mathbf", with: "")
                    .replacingOccurrences(of: "\\operatorname", with: "")
                    .replacingOccurrences(of: "\\text", with: "")
                    .replacingOccurrences(of: "\\left", with: "")
                    .replacingOccurrences(of: "\\right", with: "")
                    .replacingOccurrences(of: "\\cong", with: "≅")
                    .replacingOccurrences(of: "\\dashv", with: "⊣")
                    .replacingOccurrences(of: "\\circ", with: "∘")
                    .replacingOccurrences(of: "\\hookrightarrow", with: "↪")
                    .replacingOccurrences(of: "\\leftarrow", with: "←")
                    .replacingOccurrences(of: "\\rightarrow", with: "→")
                    .replacingOccurrences(of: "\\implies", with: "⇒")
                    .replacingOccurrences(of: "\\cdot", with: "·")
                    .replacingOccurrences(of: "\\times", with: "×")
                    .replacingOccurrences(of: "\\approx", with: "≈")
                    .replacingOccurrences(of: "\\le", with: "≤")
                    .replacingOccurrences(of: "\\ge", with: "≥")
                    .replacingOccurrences(of: "\\neq", with: "≠")
                    .replacingOccurrences(of: "\\to", with: "→")
                    .replacingOccurrences(of: "\\land", with: "∧")
                    .replacingOccurrences(of: "\\lor", with: "∨")
                    .replacingOccurrences(of: "\\neg", with: "¬")
                    .replacingOccurrences(of: "\\top", with: "⊤")
                    .replacingOccurrences(of: "\\inf", with: "inf")
                    .replacingOccurrences(of: "\\in", with: "∈")
                    .replacingOccurrences(of: "\\frac", with: "")
                    .replacingOccurrences(of: "{", with: "")
                    .replacingOccurrences(of: "}", with: "")
                    .replacingOccurrences(of: "\\", with: "")
            }
            .filter { !$0.isEmpty && $0 != title }
        let bodyClean = cleanedLines.joined(separator: "\n")
        let excerpt = String((bodyClean.isEmpty ? title : bodyClean).prefix(280))

        drawCoreTextBlock(
            in: ctx,
            text: excerpt,
            rect: CGRect(x: 14, y: 18, width: w - 26, height: h - 82),
            font: CTFontCreateWithName("PingFangSC-Regular" as CFString, 7.5, nil),
            color: lightPalette.secondaryText.cgColor,
            lineSpacing: 2.8
        )

        // Quiet printed folio numeral at page foot
        drawCoreTextBlock(
            in: ctx,
            text: "1",
            rect: CGRect(x: w * 0.5 - 10, y: 5, width: 20, height: 10),
            font: CTFontCreateWithName("Helvetica" as CFString, 6.5, nil),
            color: lightPalette.mutedText.withOpacity(0.65).cgColor,
            lineSpacing: 1.0,
            alignment: .center
        )

        guard let cgImg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImg, size: NSSize(width: w, height: h))
    }

    private static func fallbackCoverSubtitle(for doc: MarginDocument) -> String {
        switch doc.format {
        case .pdf, .markdown:
            return "\(max(1, doc.pageCount)) 页"
        case .epub:
            return "\(max(1, doc.pageCount)) 章"
        case .image:
            return "图片文档"
        case .media:
            return doc.readingExtentLabel
        }
    }

    private static func validExplicitCoverPath(for doc: MarginDocument) -> String? {
        guard let explicitCover = doc.coverImagePath,
              !explicitCover.isEmpty,
              FileManager.default.fileExists(atPath: explicitCover) else {
            return nil
        }
        switch doc.format {
        case .markdown:
            return nil
        case .epub:
            let fileName = (explicitCover as NSString).lastPathComponent
            return fileName.hasPrefix("epub_cover_") ? explicitCover : nil
        case .pdf, .image, .media:
            return explicitCover
        }
    }

    /// Neutral bound-paper fallback derived from the installed 132 × 180 MN4 asset:
    /// broad left spine, blue right elastic, one top rule and two short lower rules.
    /// Metadata is drawn by the library card, not repeated as an invented book jacket.
    private static func renderStylizedFallbackCover(
        seedKey: String = "",
        title: String,
        subtitle: String,
        format: DocumentFormat,
        theme: ThemePreset = .lightWhite,
        pointSize: CGSize,
        scale: CGFloat
    ) -> NSImage? {
        let renderScale = max(2, scale)
        let targetW = pointSize.width > 0 ? pointSize.width : 132
        let targetH = pointSize.height > 0 ? pointSize.height : 180
        let pixelW = max(1, Int(ceil(targetW * renderScale)))
        let pixelH = max(1, Int(ceil(targetH * renderScale)))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: CGFloat(pixelW) / 132, y: CGFloat(pixelH) / 180)
        let palette = MarginTokens.palette(for: theme)
        let body = CGRect(x: 0, y: 0, width: 132, height: 178)
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [palette.virtualCoverFillTop.cgColor, palette.virtualCoverFillBottom.cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.saveGState()
            ctx.clip(to: body)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 178), end: .zero, options: [])
            ctx.restoreGState()
        }
        ctx.setFillColor(palette.virtualCoverSpine.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 26, height: 178))
        ctx.setFillColor(palette.primaryText.withOpacity(0.07).cgColor)
        ctx.fill(CGRect(x: 125, y: 0, width: 7, height: 178))
        ctx.setFillColor(palette.accent.cgColor)
        ctx.fill(CGRect(x: 106, y: 0, width: 8, height: 180))
        ctx.setStrokeColor(palette.virtualCoverSpine.withOpacity(0.8).cgColor)
        ctx.setLineWidth(1.5)
        for line in [(40.0, 106.0, 133.0), (60.0, 92.0, 49.0), (60.0, 92.0, 31.0)] {
            ctx.move(to: CGPoint(x: line.0, y: line.2))
            ctx.addLine(to: CGPoint(x: line.1, y: line.2))
        }
        ctx.strokePath()
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: targetW, height: targetH))
    }

    private static func drawCoreTextBlock(
        in ctx: CGContext,
        text: String,
        rect: CGRect,
        font: CTFont,
        color: CGColor,
        lineSpacing: CGFloat,
        alignment: CTTextAlignment = .natural
    ) {
        var spacing = lineSpacing
        var align = alignment
        let paragraphStyle = withUnsafePointer(to: &spacing) { spacingPtr in
            withUnsafePointer(to: &align) { alignPtr in
                let settings = [
                    CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: spacingPtr),
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignPtr)
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
            kCTParagraphStyleAttributeName: paragraphStyle
        ]
        guard let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return }
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        ctx.saveGState()
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Bound-paper fallback (exact MN4 proportions verified against virtualcover@2x)

@MainActor
public struct MN4VirtualBookCoverView: View {
    public let title: String
    public let format: DocumentFormat
    public let palette: MarginThemePalette
    public var cornerRadius: CGFloat
    public var seedKey: String?

    public init(
        title: String,
        format: DocumentFormat = .pdf,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.Radius.cover,
        seedKey: String? = nil
    ) {
        self.title = title
        self.format = format
        self.palette = palette
        self.cornerRadius = cornerRadius
        self.seedKey = seedKey
    }

    public var body: some View {
        if let image = MarginMN4NativeAssets.image(named: "virtualcover") {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .accessibilityLabel(title)
        } else {
            vectorCover
        }
    }

    private var vectorCover: some View {
        Canvas { context, size in
            let sx = size.width / 132
            let sy = size.height / 180
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy)
            }
            context.fill(Path(rect(0, 2, 132, 178)), with: .linearGradient(
                Gradient(colors: [palette.virtualCoverFillTop.color, palette.virtualCoverFillBottom.color]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.fill(Path(rect(0, 2, 26, 178)), with: .color(palette.virtualCoverSpine.color))
            context.fill(Path(rect(125, 2, 7, 178)), with: .color(palette.primaryText.opacity(0.07)))
            context.fill(Path(rect(106, 0, 8, 180)), with: .color(palette.accent.color))
            var rules = Path()
            for line in [(40.0, 106.0, 47.0), (60.0, 92.0, 131.0), (60.0, 92.0, 149.0)] {
                rules.move(to: CGPoint(x: line.0 * sx, y: line.2 * sy))
                rules.addLine(to: CGPoint(x: line.1 * sx, y: line.2 * sy))
            }
            context.stroke(rules, with: .color(palette.virtualCoverSpine.opacity(0.8)), lineWidth: max(0.5, 1.5 * sx))
        }
        .accessibilityLabel(title)
    }
}

// MARK: - Original, sharp first-page previews (no simulated binding over real content)

@MainActor
struct LibraryDocumentCoverView: View {
    let document: MarginDocument
    let palette: MarginThemePalette
    var cornerRadius: CGFloat = 0.75
    var mediaDirectoryURL: URL? = nil

    @State private var resolvedImage: (requestID: String, image: NSImage)? = nil

    private var requestID: String {
        LibraryCoverCache.coverRequestID(for: document, theme: palette.preset)
    }

    private func currentImage(isHeadless: Bool) -> NSImage? {
        if let resolvedImage, resolvedImage.requestID == requestID { return resolvedImage.image }
        let cache = LibraryCoverCache.shared
        if let cached = cache.cachedCover(for: document, theme: palette.preset) { return cached }
        guard isHeadless,
              let base = cache.resolveImmediateCover(for: document, mediaDirectoryURL: mediaDirectoryURL) else { return nil }
        return cache.themedCover(from: base, for: document, theme: palette.preset)
    }

    var body: some View {
        let isHeadless = LibraryImportExportCoordinator.isHeadlessEnvironment
        let image = currentImage(isHeadless: isHeadless)
        let requestedID = requestID
        let requestedDocument = document
        let requestedTheme = palette.preset
        let requestedMediaDirectory = mediaDirectoryURL

        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.24 : 0.10), radius: 2, x: 0, y: 1)
            } else {
                MN4VirtualBookCoverView(
                    title: document.title, format: document.format,
                    palette: palette, cornerRadius: cornerRadius,
                    seedKey: "\(document.id)|\(document.title)"
                )
                .aspectRatio(LibraryTypographicCoverTokens.baseWidth / LibraryTypographicCoverTokens.baseHeight, contentMode: .fit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: requestedID) {
            guard !isHeadless else { return }
            if resolvedImage?.requestID != requestedID { resolvedImage = nil }
            let loaded = await LibraryCoverCache.shared.loadThemedCover(
                for: requestedDocument, theme: requestedTheme,
                mediaDirectoryURL: requestedMediaDirectory
            )
            guard !Task.isCancelled, let loaded else { return }
            resolvedImage = (requestID: requestedID, image: loaded)
        }
    }
}

// MARK: - Empty study-set spiral notebook (installed 138 × 176 asset proportions)

@MainActor
public struct MN4NotebookCoverView: View {
    public let title: String
    public let colorSeed: Int
    public let palette: MarginThemePalette
    public var cornerRadius: CGFloat

    public init(
        title: String = "",
        colorSeed: Int = 0,
        palette: MarginThemePalette,
        cornerRadius: CGFloat = MarginTokens.Radius.cover
    ) {
        self.title = title
        self.colorSeed = colorSeed
        self.palette = palette
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        if let image = MarginMN4NativeAssets.image(named: "notebookcover") {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .accessibilityLabel(title.isEmpty ? "空白学习集" : title)
        } else {
            vectorCover
        }
    }

    private var vectorCover: some View {
        Canvas { context, size in
            let sx = size.width / 138
            let sy = size.height / 176
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy)
            }
            let cover = Path(roundedRect: rect(6, 0, 130, 176), cornerRadius: max(1, 3 * sx))
            context.fill(cover, with: .color(palette.cardBackground.color))
            context.fill(cover, with: .linearGradient(
                Gradient(colors: [palette.accent.opacity(palette.isDark ? 0.38 : 0.46),
                                  palette.accent.opacity(palette.isDark ? 0.28 : 0.34)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.fill(Path(rect(6, 0, 8, 176)), with: .color(palette.primaryText.opacity(0.12)))
            for y in stride(from: 8.0, through: 164.0, by: 13.0) {
                context.fill(Path(roundedRect: rect(0, y - 1, 13, 3), cornerRadius: max(0.5, sx)),
                             with: .color(palette.secondaryText.opacity(0.72)))
            }
            context.fill(Path(rect(38, 26, 72, 24)), with: .color(palette.onAccentForeground.opacity(0.26)))
            context.fill(Path(rect(78, 128, 32, 8)), with: .color(palette.onAccentForeground.opacity(0.26)))
            context.fill(Path(rect(78, 144, 32, 8)), with: .color(palette.onAccentForeground.opacity(0.26)))
        }
        .accessibilityLabel(title.isEmpty ? "空白学习集" : title)
    }
}

struct LibraryMiniNodePreview: Sendable, Equatable {
    let id: String
    let parentID: String?
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let colorIndex: Int
    var title: String = ""
    var bodyText: String = ""
}

/// A contact sheet of actual linked documents and actual mind-map positions.
/// Empty sets alone receive the small spiral-book fallback.
struct LibraryStudySetMosaicCoverView: View {
    let studySet: StudySet
    let linkedDocuments: [MarginDocument]
    let nodeCount: Int
    var dueCount: Int = 0
    var previewNodes: [LibraryMiniNodePreview] = []
    var coverPaletteIndex: Int? = nil
    let palette: MarginThemePalette
    var mediaDirectoryURL: URL? = nil

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let height = max(1, geometry.size.height)
            HStack(spacing: 3) {
                if let document = linkedDocuments.first {
                    LibraryDocumentCoverView(
                        document: document, palette: palette, cornerRadius: 0.5,
                        mediaDirectoryURL: mediaDirectoryURL
                    )
                    .frame(width: previewNodes.isEmpty ? width : width * 0.44, height: height)
                }
                if !previewNodes.isEmpty {
                    LibraryMindMapContactPreview(nodes: previewNodes, palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if linkedDocuments.isEmpty && previewNodes.isEmpty {
                    MN4NotebookCoverView(
                        title: studySet.title, colorSeed: coverPaletteIndex ?? 0, palette: palette
                    )
                    .aspectRatio(138.0 / 176.0, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: width, height: height)
            .clipped()
        }
    }
}

private struct LibraryMindMapContactPreview: View {
    let nodes: [LibraryMiniNodePreview]
    let palette: MarginThemePalette

    var body: some View {
        Canvas { context, size in
            let valid = nodes.filter {
                $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite
                    && $0.width > 0 && $0.height > 0
            }
            guard !valid.isEmpty else { return }
            let minX = valid.map(\.x).min() ?? 0
            let minY = valid.map(\.y).min() ?? 0
            let maxX = valid.map { $0.x + $0.width }.max() ?? 1
            let maxY = valid.map { $0.y + $0.height }.max() ?? 1
            let scale = min(max(1, size.width - 5) / max(1, maxX - minX),
                            max(1, size.height - 5) / max(1, maxY - minY))
            let originX = (size.width - (maxX - minX) * scale) * 0.5
            let originY = (size.height - (maxY - minY) * scale) * 0.5
            var rects: [String: CGRect] = [:]
            for node in valid {
                rects[node.id] = CGRect(
                    x: originX + (node.x - minX) * scale,
                    y: originY + (node.y - minY) * scale,
                    width: max(2, node.width * scale),
                    height: max(2, node.height * scale)
                )
            }
            for node in valid {
                guard let parentID = node.parentID,
                      let source = rects[parentID], let target = rects[node.id] else { continue }
                var wire = Path()
                wire.move(to: CGPoint(x: source.maxX, y: source.midY))
                let bridge = (target.minX - source.maxX) * 0.5
                wire.addCurve(
                    to: CGPoint(x: target.minX, y: target.midY),
                    control1: CGPoint(x: source.maxX + bridge, y: source.midY),
                    control2: CGPoint(x: target.minX - bridge, y: target.midY)
                )
                context.stroke(wire, with: .color(palette.defaultBranchWire.opacity(0.7)), lineWidth: 0.45)
            }
            for node in valid {
                guard let rect = rects[node.id] else { continue }
                let swatch = MarginTokens.swatch(node.colorIndex)
                let shape = Path(roundedRect: rect, cornerRadius: min(1.6, rect.width * 0.04))
                context.fill(shape, with: .color(palette.cardBackground.color))
                context.stroke(shape, with: .color(swatch.cardHeader.opacity(0.6)), lineWidth: 0.4)
                var cardContext = context
                cardContext.clip(to: shape)
                let bandHeight = max(2, min(rect.height * 0.26, 8))
                cardContext.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bandHeight)),
                                 with: .color(swatch.headerFill(isDark: palette.isDark).color))
                let cleanTitle = ClozeMarkupProjection.strip(node.title)
                if !cleanTitle.isEmpty {
                    cardContext.draw(
                        Text(cleanTitle).font(.system(size: max(1.8, min(5, bandHeight * 0.65))))
                            .foregroundColor(palette.primaryText.color),
                        in: CGRect(x: rect.minX + 1, y: rect.minY, width: max(1, rect.width - 2), height: bandHeight)
                    )
                }
                let cleanBody = ClozeMarkupProjection.strip(node.bodyText)
                if !cleanBody.isEmpty && rect.height > bandHeight + 3 {
                    cardContext.draw(
                        Text(String(cleanBody.prefix(220)))
                            .font(.system(size: max(1.6, min(4.5, rect.width * 0.07))))
                            .foregroundColor(palette.primaryText.color),
                        in: CGRect(x: rect.minX + 1, y: rect.minY + bandHeight + 1,
                                   width: max(1, rect.width - 2), height: rect.height - bandHeight - 2)
                    )
                }
            }
        }
        .background(palette.cardBackground.color)
        .allowsHitTesting(false)
    }
}

// MARK: - Folder silhouette from the installed 160 × 148 paper-stack asset

@MainActor
public struct MN4BigFolderCoverView: View {
    public let itemCount: Int
    public let palette: MarginThemePalette
    public var isDropTargeted: Bool

    public init(
        itemCount: Int = 0,
        palette: MarginThemePalette,
        isDropTargeted: Bool = false
    ) {
        self.itemCount = itemCount
        self.palette = palette
        self.isDropTargeted = isDropTargeted
    }

    public var body: some View {
        if let image = MarginMN4NativeAssets.image(named: "bigfolder") {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .overlay {
                    if isDropTargeted {
                        Image(nsImage: image)
                            .renderingMode(.template)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .foregroundStyle(palette.accent.color.opacity(0.22))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("文件夹，\(itemCount) 项")
        } else {
            vectorCover
        }
    }

    private var vectorCover: some View {
        Canvas { context, size in
            let sx = size.width / 160
            let sy = size.height / 148
            func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
                var path = Path()
                guard let first = points.first else { return path }
                path.move(to: CGPoint(x: first.0 * sx, y: first.1 * sy))
                for point in points.dropFirst() {
                    path.addLine(to: CGPoint(x: point.0 * sx, y: point.1 * sy))
                }
                path.closeSubpath()
                return path
            }
            func mixed(_ base: MarginRGBA, with tint: MarginRGBA, amount: Double) -> MarginRGBA {
                MarginRGBA(
                    r: base.r + (tint.r - base.r) * amount,
                    g: base.g + (tint.g - base.g) * amount,
                    b: base.b + (tint.b - base.b) * amount
                )
            }
            // The source folder is blue-gray with a dark mouth, not a white surface.
            // Mix semantic colors so its paper layers stay readable in all five themes.
            let blueGrayInk = mixed(palette.accent, with: palette.secondaryText, amount: 0.68)
            let backColor = mixed(palette.libraryFolderBack, with: blueGrayInk, amount: palette.isDark ? 0.30 : 0.50)
            let frontTop = mixed(palette.libraryFolderFrontTop, with: blueGrayInk, amount: palette.isDark ? 0.35 : 0.55)
            let frontBottom = mixed(palette.libraryFolderFrontBottom, with: blueGrayInk, amount: palette.isDark ? 0.20 : 0.22)
            let mouthColor = mixed(backColor, with: blueGrayInk, amount: 0.55)
            let back = polygon([(9, 0), (150, 0), (145, 64), (14, 64)])
            context.fill(back, with: .color(backColor.color))
            for (inset, top, opacity) in [(23.0, 12.0, 0.65), (20.0, 18.0, 0.82), (17.0, 26.0, 1.0)] {
                let sheet = polygon([(inset, top), (160 - inset, top), (143, 65), (17, 65)])
                context.fill(sheet, with: .color(palette.libraryFolderMidPaper.opacity(opacity)))
            }
            let front = polygon([(0, 36), (63, 36), (75, 48), (160, 48), (153, 148), (7, 148)])
            context.fill(front, with: .linearGradient(
                Gradient(colors: [frontTop.color, frontBottom.color]),
                startPoint: CGPoint(x: 0, y: 36 * sy), endPoint: CGPoint(x: 0, y: size.height)
            ))
            let lip = polygon([(0, 36), (63, 36), (75, 48), (160, 48), (159.4, 56), (0.8, 56)])
            context.fill(lip, with: .color(mouthColor.color))
            if isDropTargeted {
                context.stroke(front, with: .color(palette.accent.color), lineWidth: 1.4)
            }
        }
        .accessibilityLabel("文件夹，\(itemCount) 项")
    }
}

struct LibraryFolderCoverGraphicView: View {
    let itemCount: Int
    let palette: MarginThemePalette
    var isDropTargeted: Bool = false

    var body: some View {
        MN4BigFolderCoverView(itemCount: itemCount, palette: palette, isDropTargeted: isDropTargeted)
    }
}
