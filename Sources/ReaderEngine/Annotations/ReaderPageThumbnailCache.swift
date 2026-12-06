import AppKit
import Combine
import CoreGraphics
import CoreText
import Dispatch
import Foundation
import ImageIO
import MarginCore

// The dispatch sources never touch cache state directly. Their immutable owner
// cancels both sources on release; cache mutations are delivered on MainActor.
private final class ReaderThumbnailResourceMonitor: @unchecked Sendable {
    enum Event: Sendable {
        case memoryPressure
        case memoryRecovered
        case idleSweep
    }

    private let pressureSource: DispatchSourceMemoryPressure
    private let idleTimer: DispatchSourceTimer

    init(deliver: @escaping @Sendable (Event) -> Void) {
        let queue = DispatchQueue(label: "com.aexus.marginreader.thumbnail.lifecycle", qos: .utility)
        pressureSource = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: queue
        )
        idleTimer = DispatchSource.makeTimerSource(queue: queue)
        pressureSource.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = self.pressureSource.data
            // Dispatch may coalesce events; pressure always wins over recovery.
            if flags.contains(.warning) || flags.contains(.critical) {
                deliver(.memoryPressure)
            } else if flags.contains(.normal) {
                deliver(.memoryRecovered)
            }
        }
        idleTimer.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(10))
        idleTimer.setEventHandler { deliver(.idleSweep) }
        pressureSource.resume()
        idleTimer.resume()
    }

    deinit {
        pressureSource.cancel()
        idleTimer.cancel()
    }
}

// MARK: - Bounded Background Page Thumbnails

@MainActor
public final class ReaderPageThumbnailCache: ObservableObject {
    public static let shared = ReaderPageThumbnailCache()

    struct Limits: Sendable {
        var memoryBytes = 32 * 1024 * 1024
        var entryCount = 96
        var concurrentRenders = 2
        var pendingRequests = 48
        var failureCount = 96
        var retryDelay: TimeInterval = 5
        var sourceProbeInterval: TimeInterval = 2
    }

    struct Key: Hashable, Sendable {
        let filePath: String
        let pageIndex: Int
        let theme: ThemePreset
        let preserveImageColors: Bool
    }

    /// A completed bitmap is immutable; no PDF/AppKit document or mutable drawing
    /// context crosses the worker boundary. NSImage wrappers are created on MainActor.
    struct Raster: @unchecked Sendable {
        let image: CGImage
        let sourceRevision: ReaderDocumentSourceRevision?

        init(image: CGImage, sourceRevision: ReaderDocumentSourceRevision? = nil) {
            self.image = image
            self.sourceRevision = sourceRevision
        }
    }

    struct Statistics: Equatable {
        let residentBytes: Int
        let entryCount: Int
        let runningCount: Int
        let pendingCount: Int
        let failureCount: Int
        let sourceProbeCount: Int
        let pendingSourceProbeCount: Int
        let trackedSourceCount: Int
    }

    typealias Renderer = @Sendable (Key) async -> Raster?
    typealias SourceRevisionReader = @Sendable (String) async -> ReaderDocumentSourceRevision

    private struct Entry {
        let image: NSImage
        let cost: Int
        let sourceRevision: ReaderDocumentSourceRevision?
        var lastAccess: UInt64
    }

    private struct Request: Sendable {
        let id: UUID
        let generation: UUID
        let key: Key
    }

    private struct ActiveRender: Sendable {
        let request: Request
        let task: Task<Void, Never>
    }

    private struct SourceObservation {
        let revision: ReaderDocumentSourceRevision
        let checkedAt: TimeInterval
    }

    private struct SourceProbe: Sendable {
        let id: UUID
        let generation: UUID
        let filePath: String
    }

    private struct ActiveSourceProbe: Sendable {
        let request: SourceProbe
        let task: Task<Void, Never>
    }

    private let limits: Limits
    private let renderer: Renderer
    private let sourceRevisionReader: SourceRevisionReader?
    private let now: @Sendable () -> TimeInterval
    private var entries: [Key: Entry] = [:]
    private var residentBytes = 0
    private var accessSequence: UInt64 = 0
    private var pending: [Request] = []
    private var active: [UUID: ActiveRender] = [:]
    private var currentRequests: [Key: UUID] = [:]
    private var failures: [Key: TimeInterval] = [:]
    private var generation = UUID()
    private var publicationTask: Task<Void, Never>?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var resourceMonitor: ReaderThumbnailResourceMonitor?
    private var lastLookupAt: TimeInterval = 0
    private var isMemoryPressureSuspended = false
    private var sourceObservations: [String: SourceObservation] = [:]
    private var pendingSourceProbes: [SourceProbe] = []
    private var currentSourceProbes: [String: UUID] = [:]
    private var activeSourceProbe: ActiveSourceProbe?

    @Published public private(set) var revision: UInt64 = 0

    private convenience init() {
        self.init(limits: Limits(), renderer: { key in
            Self.renderThumbnail(for: key)
        }, sourceRevisionReader: { filePath in
            ReaderDocumentSourceRevision.read(filePath: filePath)
        })
        // Only the production singleton observes process-wide resource events.
        // Injected schedulers keep their explicit clock and deterministic lifetime.
        resourceMonitor = ReaderThumbnailResourceMonitor { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleResourceEvent(event)
            }
        }
    }

    /// Internal injection keeps the scheduler testable without PDF files, windows
    /// or real disk work; the shared instance always uses the production renderer.
    init(
        limits: Limits,
        renderer: @escaping Renderer,
        sourceRevisionReader: SourceRevisionReader? = nil,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        var bounded = limits
        bounded.memoryBytes = max(1, limits.memoryBytes)
        bounded.entryCount = max(1, limits.entryCount)
        bounded.concurrentRenders = max(1, min(4, limits.concurrentRenders))
        bounded.pendingRequests = max(1, limits.pendingRequests)
        bounded.failureCount = max(1, limits.failureCount)
        bounded.retryDelay = limits.retryDelay.isFinite ? max(0, limits.retryDelay) : 5
        bounded.sourceProbeInterval = limits.sourceProbeInterval.isFinite
            ? max(0.25, limits.sourceProbeInterval) : 2
        self.limits = bounded
        self.renderer = renderer
        self.sourceRevisionReader = sourceRevisionReader
        self.now = now
        self.lastLookupAt = now()
    }

    deinit {
        publicationTask?.cancel()
        activeSourceProbe?.task.cancel()
        for render in active.values { render.task.cancel() }
        for waiter in idleWaiters { waiter.resume() }
    }

    private func handleResourceEvent(_ event: ReaderThumbnailResourceMonitor.Event) {
        switch event {
        case .memoryPressure:
            isMemoryPressureSuspended = true
            generation = UUID()
            publicationTask?.cancel()
            publicationTask = nil
            entries.removeAll(keepingCapacity: false)
            residentBytes = 0
            failures.removeAll(keepingCapacity: false)
            pending.removeAll(keepingCapacity: false)
            currentRequests.removeAll(keepingCapacity: false)
            cancelAllSourceProbes()
            // Cancelled ImageIO/CoreGraphics work still occupies a physical slot
            // until complete(_:raster:) runs. Its old generation cannot repopulate.
            for render in active.values { render.task.cancel() }
            // Do not publish here: a redraw would immediately request the same
            // images while the system is asking us to release them.
        case .memoryRecovered:
            guard isMemoryPressureSuspended else { return }
            isMemoryPressureSuspended = false
            schedulePublication()
        case .idleSweep:
            guard isIdle, now() - lastLookupAt >= 60 else { return }
            entries.removeAll(keepingCapacity: false)
            residentBytes = 0
            failures.removeAll(keepingCapacity: false)
            cancelAllSourceProbes()
            // Existing visible NSImage values remain valid; cache eviction needs
            // no redraw and the next actual lookup repopulates on demand.
        }
        resumeIdleWaitersIfNeeded()
    }

    public func thumbnail(
        for filePath: String,
        pageIndex: Int,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true
    ) -> NSImage? {
        guard !filePath.isEmpty, pageIndex >= 0 else { return nil }
        // Markdown is one reflowing document, even if old metadata says otherwise.
        if pageIndex != 0, DocumentFormat.detect(from: URL(fileURLWithPath: filePath)) == .markdown {
            return nil
        }
        lastLookupAt = now()
        let key = Key(
            filePath: filePath,
            pageIndex: pageIndex,
            theme: theme,
            preserveImageColors: theme == .lightWhite ? true : preserveImageColors
        )
        if var entry = entries[key] {
            accessSequence &+= 1
            entry.lastAccess = accessSequence
            entries[key] = entry
            requestSourceProbeIfNeeded(for: filePath)
            return entry.image
        }
        if failures[key] != nil { requestSourceProbeIfNeeded(for: filePath) }
        requestIfNeeded(key)
        // The caller draws theme-colored paper until the correct bitmap is ready.
        return nil
    }

    /// Synchronously decodes and caches a thumbnail when missing (used in headless/snapshot
    /// surfaces so first-paint thumbnail grids never display blank white placeholder boxes).
    public func thumbnailSynchronousIfNeeded(
        for filePath: String,
        pageIndex: Int,
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true
    ) -> NSImage? {
        guard !filePath.isEmpty, pageIndex >= 0 else { return nil }
        if pageIndex != 0, DocumentFormat.detect(from: URL(fileURLWithPath: filePath)) == .markdown {
            return nil
        }
        lastLookupAt = now()
        let key = Key(
            filePath: filePath,
            pageIndex: pageIndex,
            theme: theme,
            preserveImageColors: theme == .lightWhite ? true : preserveImageColors
        )
        if var entry = entries[key] {
            accessSequence &+= 1
            entry.lastAccess = accessSequence
            entries[key] = entry
            return entry.image
        }
        let before = ReaderDocumentSourceRevision.read(filePath: filePath)
        guard let rendered = Self.renderThumbnail(for: key) else {
            rememberFailure(key)
            return nil
        }
        let after = ReaderDocumentSourceRevision.read(filePath: filePath)
        guard before == after, case .present = after else {
            return nil
        }
        let raster = Raster(image: rendered.image, sourceRevision: after)
        rememberSourceRevision(after, for: filePath)
        if store(raster, for: key) {
            failures.removeValue(forKey: key)
            return entries[key]?.image
        }
        return nil
    }

    /// Enqueues background renders for a bounded batch of visible pages so switching to
    /// the Thumbnails or Bookmarks tab displays bitmaps immediately without waiting.
    public func prefetch(
        filePath: String,
        pageIndices: [Int],
        theme: ThemePreset = .lightWhite,
        preserveImageColors: Bool = true
    ) {
        guard !filePath.isEmpty, !isMemoryPressureSuspended else { return }
        let isMarkdown = DocumentFormat.detect(from: URL(fileURLWithPath: filePath)) == .markdown
        for pageIndex in pageIndices where pageIndex >= 0 {
            if isMarkdown && pageIndex != 0 { continue }
            let key = Key(
                filePath: filePath,
                pageIndex: pageIndex,
                theme: theme,
                preserveImageColors: theme == .lightWhite ? true : preserveImageColors
            )
            if entries[key] == nil {
                requestIfNeeded(key)
            }
        }
    }

    /// Explicit invalidation also retires an older source probe for this path.
    /// No filesystem work runs on the main actor or on every cache hit.
    public func invalidate(filePath: String) {
        sourceObservations.removeValue(forKey: filePath)
        invalidateRenderedSource(filePath: filePath)
    }

    private func invalidateRenderedSource(filePath: String) {
        let keys = entries.keys.filter { $0.filePath == filePath }
        for key in keys {
            if let removed = entries.removeValue(forKey: key) { residentBytes -= removed.cost }
        }
        failures = failures.filter { $0.key.filePath != filePath }
        schedulePublication()
        cancelRequests(for: filePath)
    }

    /// Offscreen work can be discarded while completed bitmaps remain reusable.
    public func cancelRequests(for filePath: String) {
        pending.removeAll { $0.key.filePath == filePath }
        currentRequests = currentRequests.filter { $0.key.filePath != filePath }
        for render in active.values where render.request.key.filePath == filePath {
            render.task.cancel()
        }
        cancelSourceProbe(for: filePath)
        drainPending()
        resumeIdleWaitersIfNeeded()
    }

    /// Cancelled decoders and probes retain their physical slots until return.
    public func purge() {
        generation = UUID()
        entries.removeAll(keepingCapacity: true)
        residentBytes = 0
        failures.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        currentRequests.removeAll(keepingCapacity: true)
        cancelAllSourceProbes()
        for render in active.values { render.task.cancel() }
        schedulePublication()
        resumeIdleWaitersIfNeeded()
    }

    var statistics: Statistics {
        Statistics(
            residentBytes: residentBytes,
            entryCount: entries.count,
            runningCount: active.count,
            pendingCount: pending.count,
            failureCount: failures.count,
            sourceProbeCount: activeSourceProbe == nil ? 0 : 1,
            pendingSourceProbeCount: pendingSourceProbes.count,
            trackedSourceCount: sourceObservations.count
        )
    }

    /// Includes physical probes and the coalesced UI publication.
    func waitUntilIdle() async {
        guard !isIdle else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private var isIdle: Bool {
        active.isEmpty && pending.isEmpty && publicationTask == nil
            && activeSourceProbe == nil && pendingSourceProbes.isEmpty
    }

    private func requestIfNeeded(_ key: Key) {
        guard !isMemoryPressureSuspended, currentRequests[key] == nil else { return }
        if let retryAfter = failures[key] {
            guard now() >= retryAfter else { return }
            failures.removeValue(forKey: key)
        }
        if pending.count >= limits.pendingRequests {
            let dropped = pending.removeFirst()
            if currentRequests[dropped.key] == dropped.id {
                currentRequests.removeValue(forKey: dropped.key)
            }
        }
        let request = Request(id: UUID(), generation: generation, key: key)
        pending.append(request)
        currentRequests[key] = request.id
        drainPending()
    }

    private func drainPending() {
        guard !isMemoryPressureSuspended else { return }
        while active.count < limits.concurrentRenders, !pending.isEmpty {
            let request = pending.removeFirst()
            guard currentRequests[request.key] == request.id,
                  request.generation == generation else { continue }
            let renderer = self.renderer
            let sourceReader = sourceRevisionReader
            let task: Task<Void, Never> = Task.detached(priority: .utility) { [weak self, renderer, sourceReader] in
                var raster: Raster?
                var sourceRevision: ReaderDocumentSourceRevision?
                var sourceChanged = false
                if !Task.isCancelled {
                    let before = await sourceReader?(request.key.filePath)
                    if !Task.isCancelled {
                        raster = await renderer(request.key)
                        if let sourceReader, !Task.isCancelled {
                            let after = await sourceReader(request.key.filePath)
                            sourceRevision = after
                            sourceChanged = before != after
                            if !sourceChanged, case .present = after, let rendered = raster {
                                raster = Raster(image: rendered.image, sourceRevision: after)
                            } else {
                                raster = nil
                            }
                        }
                    }
                }
                // Explicit cancellation is checked again through the request UUID.
                await self?.complete(
                    request, raster: raster,
                    sourceRevision: sourceRevision, sourceChanged: sourceChanged
                )
            }
            active[request.id] = ActiveRender(request: request, task: task)
        }
    }

    private func complete(
        _ request: Request,
        raster: Raster?,
        sourceRevision: ReaderDocumentSourceRevision?,
        sourceChanged: Bool
    ) {
        guard active.removeValue(forKey: request.id) != nil else { return }
        if currentRequests[request.key] == request.id, request.generation == generation {
            currentRequests.removeValue(forKey: request.key)
            let filePath = request.key.filePath
            if sourceChanged {
                // A replacement during decoding is retriable, not a negative-cache
                // failure. A single publication lets visible cells request the new source.
                invalidateRenderedSource(filePath: filePath)
                if let sourceRevision { rememberSourceRevision(sourceRevision, for: filePath) }
            } else {
                if let observed = sourceRevision ?? raster?.sourceRevision {
                    let oldRevision = sourceObservations[filePath]?.revision
                    let hasStaleEntries = entries.contains {
                        $0.key.filePath == filePath
                            && $0.value.sourceRevision.map { $0 != observed } == true
                    }
                    if (oldRevision != nil && oldRevision != observed) || hasStaleEntries {
                        invalidateRenderedSource(filePath: filePath)
                    } else {
                        if oldRevision == nil {
                            // Initial parallel decodes may straddle a replacement.
                            // Retire other already-started samples before establishing
                            // the first baseline; queued work has not read its source yet.
                            retireActiveRenders(for: filePath)
                        }
                        // A probe that began before this completed decode must not
                        // overwrite the newly validated baseline when it returns late.
                        cancelSourceProbe(for: filePath)
                    }
                    rememberSourceRevision(observed, for: filePath)
                }
                if let raster, store(raster, for: request.key) {
                    failures.removeValue(forKey: request.key)
                    schedulePublication()
                } else {
                    rememberFailure(request.key)
                }
            }
        }
        drainPending()
        resumeIdleWaitersIfNeeded()
    }

    private func store(_ raster: Raster, for key: Key) -> Bool {
        let (cost, overflow) = raster.image.bytesPerRow.multipliedReportingOverflow(by: raster.image.height)
        guard !overflow, cost > 0, cost <= limits.memoryBytes else { return false }
        if let existing = entries.removeValue(forKey: key) { residentBytes -= existing.cost }
        while entries.count >= limits.entryCount || residentBytes > limits.memoryBytes - cost {
            guard let oldest = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess }) else { break }
            entries.removeValue(forKey: oldest.key)
            residentBytes -= oldest.value.cost
        }
        accessSequence &+= 1
        // Keep explicit physical pixels at 2x, including in a windowless process.
        let logicalSize = NSSize(width: CGFloat(raster.image.width) / 2, height: CGFloat(raster.image.height) / 2)
        let bitmap = NSBitmapImageRep(cgImage: raster.image)
        bitmap.size = logicalSize
        let image = NSImage(size: logicalSize)
        image.addRepresentation(bitmap)
        entries[key] = Entry(
            image: image, cost: cost, sourceRevision: raster.sourceRevision,
            lastAccess: accessSequence
        )
        residentBytes += cost
        return true
    }

    private func rememberFailure(_ key: Key) {
        failures[key] = now() + limits.retryDelay
        if failures.count > limits.failureCount,
           let oldest = failures.min(by: { $0.value < $1.value }) {
            failures.removeValue(forKey: oldest.key)
        }
    }

    // MARK: - Independently bounded source validation

    private func rememberSourceRevision(_ revision: ReaderDocumentSourceRevision, for filePath: String) {
        sourceObservations[filePath] = SourceObservation(revision: revision, checkedAt: now())
        // Entry provenance remains on each bitmap even if this separate time index
        // evicts a path, so independent LRU eviction cannot hide a replacement.
        while sourceObservations.count > limits.entryCount {
            guard let oldest = sourceObservations.min(by: { $0.value.checkedAt < $1.value.checkedAt }) else { break }
            sourceObservations.removeValue(forKey: oldest.key)
        }
    }

    private func requestSourceProbeIfNeeded(for filePath: String) {
        guard sourceRevisionReader != nil, !isMemoryPressureSuspended,
              currentSourceProbes[filePath] == nil else { return }
        if let observed = sourceObservations[filePath],
           now() - observed.checkedAt < limits.sourceProbeInterval { return }
        if pendingSourceProbes.count >= limits.pendingRequests {
            let dropped = pendingSourceProbes.removeFirst()
            if currentSourceProbes[dropped.filePath] == dropped.id {
                currentSourceProbes.removeValue(forKey: dropped.filePath)
            }
        }
        let request = SourceProbe(id: UUID(), generation: generation, filePath: filePath)
        pendingSourceProbes.append(request)
        currentSourceProbes[filePath] = request.id
        drainSourceProbes()
    }

    private func drainSourceProbes() {
        guard !isMemoryPressureSuspended, activeSourceProbe == nil,
              let reader = sourceRevisionReader else { return }
        while !pendingSourceProbes.isEmpty {
            let request = pendingSourceProbes.removeFirst()
            guard currentSourceProbes[request.filePath] == request.id,
                  request.generation == generation else { continue }
            let task: Task<Void, Never> = Task.detached(priority: .utility) { [weak self, reader] in
                let revision = await reader(request.filePath)
                await self?.completeSourceProbe(request, revision: revision)
            }
            activeSourceProbe = ActiveSourceProbe(request: request, task: task)
            return
        }
    }

    private func completeSourceProbe(_ request: SourceProbe, revision: ReaderDocumentSourceRevision) {
        guard activeSourceProbe?.request.id == request.id else { return }
        activeSourceProbe = nil
        if currentSourceProbes[request.filePath] == request.id, request.generation == generation {
            currentSourceProbes.removeValue(forKey: request.filePath)
            let previous = sourceObservations[request.filePath]?.revision
            let hasStaleEntries = entries.contains {
                $0.key.filePath == request.filePath
                    && $0.value.sourceRevision.map { $0 != revision } == true
            }
            let hasUnversionedFailure = previous == nil
                && failures.keys.contains { $0.filePath == request.filePath }
            if (previous != nil && previous != revision) || hasStaleEntries || hasUnversionedFailure {
                invalidateRenderedSource(filePath: request.filePath)
            } else if previous == nil {
                // Entries and source observations can be evicted independently
                // while a probe is in flight. Its first baseline retires older samples.
                retireActiveRenders(for: request.filePath)
            }
            rememberSourceRevision(revision, for: request.filePath)
            // An unchanged source does not publish, evict or touch bitmap LRU order.
        }
        drainSourceProbes()
        resumeIdleWaitersIfNeeded()
    }

    private func retireActiveRenders(for filePath: String) {
        var retiredCurrentRequest = false
        for render in active.values where render.request.key.filePath == filePath {
            if currentRequests[render.request.key] == render.request.id {
                currentRequests.removeValue(forKey: render.request.key)
                retiredCurrentRequest = true
            }
            render.task.cancel()
        }
        // The first baseline can come from a failed render. Its retired siblings
        // still need a retry opportunity, independently of bitmap admission.
        if retiredCurrentRequest { schedulePublication() }
    }

    private func cancelSourceProbe(for filePath: String) {
        pendingSourceProbes.removeAll { $0.filePath == filePath }
        currentSourceProbes.removeValue(forKey: filePath)
        if activeSourceProbe?.request.filePath == filePath {
            activeSourceProbe?.task.cancel()
        }
        // Keep a cancelled probe in its physical slot until completion.
        drainSourceProbes()
    }

    private func cancelAllSourceProbes() {
        pendingSourceProbes.removeAll(keepingCapacity: false)
        currentSourceProbes.removeAll(keepingCapacity: false)
        sourceObservations.removeAll(keepingCapacity: false)
        activeSourceProbe?.task.cancel()
    }

    private func schedulePublication() {
        guard publicationTask == nil else { return }
        publicationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 16_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.publicationTask = nil
            self.revision &+= 1
            self.resumeIdleWaitersIfNeeded()
        }
    }

    private func resumeIdleWaitersIfNeeded() {
        guard isIdle, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - Worker-owned source decoding and rasterization

    nonisolated private static func renderThumbnail(for key: Key) -> Raster? {
        autoreleasepool {
            guard !Task.isCancelled else { return nil }
            let url = URL(fileURLWithPath: key.filePath)
            let format = DocumentFormat.detect(from: url)
            let raw: CGImage?
            if format == .image {
                raw = renderImageThumbnail(at: url, pageIndex: key.pageIndex)
            } else if format == .epub {
                guard let book = NativeEPUBParser.parseBook(at: url),
                      key.pageIndex < book.sections.count else { return nil }
                let section = book.sections[key.pageIndex]
                raw = renderTextCardThumbnail(
                    badge: "EPUB · 节 \(key.pageIndex + 1)",
                    title: section.title,
                    body: String(section.plainText.prefix(260)),
                    theme: key.theme
                )
            } else if format == .markdown {
                guard key.pageIndex == 0,
                      let text = readBoundedTextPreview(at: url),
                      !Task.isCancelled else { return nil }
                // This is a bounded sample of the one continuous document,
                // not a second pagination scheme independent of the live reader.
                let previewLines = String(text.prefix(8_192)).components(separatedBy: .newlines)
                let slice = previewLines.prefix(26).joined(separator: "\n")
                let heading = previewLines
                    .first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") })?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                    ?? url.deletingPathExtension().lastPathComponent
                raw = renderTextCardThumbnail(
                    badge: "Markdown",
                    title: heading,
                    body: String(slice.prefix(260)),
                    theme: key.theme
                )
            } else if format == .pdf {
                raw = renderPDFThumbnail(at: url, pageIndex: key.pageIndex)
            } else {
                return nil
            }
            guard let raw, !Task.isCancelled else { return nil }
            // Native text already uses the theme's paper and ink. Recolor only
            // PDF/image content; full-bleed photos preserve the live reader policy.
            let shouldFilter = key.theme != .lightWhite && (format == .pdf || format == .image) && (
                format == .pdf
                    || PDFThemeFilterPipeline.shouldFilterStandaloneImage(
                        raw, for: key.theme, preserveImageColors: key.preserveImageColors
                    )
            )
            let themed = shouldFilter
                ? PDFThemeFilterPipeline.filteredCGImage(
                    raw, for: key.theme, preserveImageColors: key.preserveImageColors
                )
                : raw
            guard !Task.isCancelled else { return nil }
            return Raster(image: themed)
        }
    }

    /// Read a bounded byte prefix instead of decoding the complete Markdown file.
    /// Encoding detection receives only this buffer and cannot fall back to disk.
    nonisolated static func readBoundedTextPreview(at url: URL, maximumBytes: Int = 32_768) -> String? {
        guard !Task.isCancelled, maximumBytes > 0 else { return nil }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = min(65_536, maximumBytes)
            let data = try handle.read(upToCount: limit) ?? Data()
            guard !Task.isCancelled else { return nil }
            return decodeTextPreviewPrefix(data, mayBeTruncated: data.count == limit)
        } catch {
            return nil
        }
    }

    nonisolated static func decodeTextPreviewPrefix(_ data: Data, mayBeTruncated: Bool) -> String? {
        guard !data.isEmpty else { return "" }
        let bytes = Data(data.prefix(65_536))
        let encoding: String.Encoding?
        let offset: Int
        let unitSize: Int
        if bytes.starts(with: [0xff, 0xfe, 0x00, 0x00]) {
            encoding = .utf32LittleEndian; offset = 4; unitSize = 4
        } else if bytes.starts(with: [0x00, 0x00, 0xfe, 0xff]) {
            encoding = .utf32BigEndian; offset = 4; unitSize = 4
        } else if bytes.starts(with: [0xff, 0xfe]) {
            encoding = .utf16LittleEndian; offset = 2; unitSize = 2
        } else if bytes.starts(with: [0xfe, 0xff]) {
            encoding = .utf16BigEndian; offset = 2; unitSize = 2
        } else {
            encoding = nil
            offset = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            unitSize = 1
        }
        let payload = Data(bytes.dropFirst(offset))
        let isPrefix = mayBeTruncated || data.count > bytes.count
        if let encoding {
            let completeCount = payload.count - payload.count % unitSize
            let aligned = Data(payload.prefix(completeCount))
            if let text = String(data: aligned, encoding: encoding) { return text }
            // A UTF-16 prefix can end between a surrogate pair.
            if isPrefix, unitSize == 2, aligned.count >= 2 {
                return String(data: Data(aligned.dropLast(2)), encoding: encoding)
            }
            return nil
        }
        let tailBudget = isPrefix ? min(3, payload.count) : 0
        for tail in 0...tailBudget {
            if let text = String(data: Data(payload.dropLast(tail)), encoding: .utf8) {
                return text
            }
        }
        var converted: NSString?
        let detected = NSString.stringEncoding(
            for: payload, encodingOptions: nil,
            convertedString: &converted, usedLossyConversion: nil
        )
        guard detected != 0 else { return nil }
        return converted.map { $0 as String }
    }

    nonisolated private static func renderImageThumbnail(at url: URL, pageIndex: Int) -> CGImage? {
        guard pageIndex >= 0,
              let source = CGImageSourceCreateWithURL(
                url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary
              ), pageIndex < CGImageSourceGetCount(source) else { return nil }
        // Excerpt previews span a full 212pt drawer column; keep at least 2x
        // horizontal detail while still decoding only a bounded thumbnail.
        var maximumPixelSize = 512
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, pageIndex, nil) as? [CFString: Any],
           let sourceWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let sourceHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
           sourceWidth.isFinite, sourceHeight.isFinite, sourceWidth > 0, sourceHeight > 0 {
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let swapsAxes = (5...8).contains(orientation)
            let width = swapsAxes ? sourceHeight : sourceWidth
            let height = swapsAxes ? sourceWidth : sourceHeight
            let scale = min(1, min(512 / width, 456 / height))
            maximumPixelSize = max(1, min(512, Int(ceil(max(width, height) * scale))))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, pageIndex, options as CFDictionary)
    }

    nonisolated private static func renderPDFThumbnail(at url: URL, pageIndex: Int) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL),
              pageIndex >= 0, pageIndex < document.numberOfPages,
              let page = document.page(at: pageIndex + 1) else { return nil }
        let box = page.getBoxRect(.cropBox).standardized
        guard box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite,
              box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
        let rotation = ((page.rotationAngle % 360) + 360) % 360
        let swapsAxes = rotation == 90 || rotation == 270
        let logicalWidth = swapsAxes ? box.height : box.width
        let logicalHeight = swapsAxes ? box.width : box.height
        let scale = min(336 / logicalWidth, 456 / logicalHeight)
        guard scale.isFinite, scale > 0 else { return nil }
        let width = max(1, min(336, Int(ceil(logicalWidth * scale))))
        let height = max(1, min(456, Int(ceil(logicalHeight * scale))))
        guard !Task.isCancelled,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(MarginTokens.readerPaperBackground(for: .lightWhite).cgColor)
        context.fill(bounds)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        withExtendedLifetime(document) { context.drawPDFPage(page) }
        return context.makeImage()
    }

    nonisolated private static func renderTextCardThumbnail(
        badge: String, title: String, body: String, theme: ThemePreset
    ) -> CGImage? {
        let width = 336
        let height = 456
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        let basePalette = MarginTokens.palette(for: theme)
        let backingScale: CGFloat = 2
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.setFillColor(MarginTokens.readerPaperBackground(for: theme).cgColor)
        ctx.fill(bounds)
        ctx.setStrokeColor(basePalette.divider.cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: 22, y: CGFloat(height - 52)))
        ctx.addLine(to: CGPoint(x: CGFloat(width - 22), y: CGFloat(height - 52)))
        ctx.strokePath()

        let para = NSMutableParagraphStyle()
        para.lineSpacing = MarginTokens.Spacing.xxs
        let composed = NSMutableAttributedString()
        composed.append(NSAttributedString(string: "\(badge)\n", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: MarginTokens.FontSize.microNumeric * backingScale, weight: .medium),
            .foregroundColor: basePalette.accent.nsColor
        ]))
        composed.append(NSAttributedString(string: "\(title.isEmpty ? "章节预览" : title)\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardTitle * backingScale, weight: .semibold),
            .foregroundColor: MarginTokens.readerPaperInk(for: theme).nsColor,
            .paragraphStyle: para
        ]))
        composed.append(NSAttributedString(string: body, attributes: [
            .font: NSFont.systemFont(ofSize: MarginTokens.FontSize.cardBody * backingScale, weight: .regular),
            .foregroundColor: MarginTokens.readerPaperInk(for: theme).nsColor,
            .paragraphStyle: para
        ]))

        let framesetter = CTFramesetterCreateWithAttributedString(composed as CFAttributedString)
        let framePath = CGPath(rect: bounds.insetBy(dx: 22, dy: 20), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, composed.length), framePath, nil)
        CTFrameDraw(ctFrame, ctx)
        return ctx.makeImage()
    }
}
