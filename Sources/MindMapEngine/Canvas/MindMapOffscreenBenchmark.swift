import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Darwin
import MarginCore

public struct MindMapOffscreenBenchmarkReport: Codable, Sendable {
    public let sampleCount: Int
    public let warmupFrames: Int
    public let viewportWidth: Double
    public let viewportHeight: Double
    public let backingScale: Double
    public let zoomScale: Double
    public let motionEnabled: Bool
    public let totalNodeCount: Int
    public let visibleNodeCount: Int
    public let p50Ms: Double
    public let p95Ms: Double
    public let p99Ms: Double
    public let maxMs: Double
    public let cpuP50Ms: Double?
    public let cpuP95Ms: Double?
    public let cpuP99Ms: Double?
    public let cpuMaxMs: Double?
    public let coldDrawCPUMs: Double?
    public let warmupTotalCPUMs: Double?
    /// Sum of warmup frame durations, including input handling when motion is enabled.
    /// RSS sampling and autorelease-pool cleanup remain outside timing.
    public let warmupTotalMs: Double
    public let coldDrawMs: Double
    public let cacheWarmupComplete: Bool
    public let cachedCardCount: Int
    public let cardByteCost: Int
    public let thumbnailByteCost: Int
    public let measuredRasterizationCount: UInt64
    public let warmupRasterizationCount: UInt64
    public let rssBeforeBytes: UInt64?
    public let rssAfterWarmupBytes: UInt64?
    public let rssAfterSamplesBytes: UInt64?
    public let rssSampledPeakBytes: UInt64?
    public let scope: String
}

private struct MindMapOffscreenBenchmarkFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
public enum MindMapOffscreenBenchmark {
    public static func run(
        store: MarginWorkspaceStore,
        samples: Int = 60,
        viewport: CGSize = CGSize(width: 1320, height: 840),
        warmupFrames: Int = 8,
        zoomScale: CGFloat = 0.75,
        motion: Bool = false,
        preferDenseViewport: Bool = false
    ) throws -> MindMapOffscreenBenchmarkReport {
        guard let application = NSApp, application.activationPolicy() == .prohibited else {
            throw MindMapOffscreenBenchmarkFailure(
                message: "Offscreen rendering requires an already-prohibited application."
            )
        }
        guard (1...10_000).contains(samples), (1...1_000).contains(warmupFrames),
              viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0,
              zoomScale.isFinite, zoomScale > 0 else {
            throw MindMapOffscreenBenchmarkFailure(message: "Invalid render benchmark configuration.")
        }
        guard store.activeStudySet != nil, !store.nodes.isEmpty else {
            throw MindMapOffscreenBenchmarkFailure(message: "A non-empty active study is required.")
        }

        let rssBeforeBytes = currentRSSBytes()
        var rssSampledPeakBytes = rssBeforeBytes
        func sampleRSS() -> UInt64? {
            let bytes = currentRSSBytes()
            if let bytes {
                rssSampledPeakBytes = max(rssSampledPeakBytes ?? bytes, bytes)
            }
            return bytes
        }

        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        guard backingScale.isFinite, backingScale > 0,
              let pixelWidth = Int(exactly: (viewport.width * backingScale).rounded(.up)),
              let pixelHeight = Int(exactly: (viewport.height * backingScale).rounded(.up)),
              pixelWidth > 0, pixelHeight > 0 else {
            throw MindMapOffscreenBenchmarkFailure(message: "Invalid bitmap dimensions or backing scale.")
        }
        let (bytesPerRow, rowOverflow) = pixelWidth.multipliedReportingOverflow(by: 4)
        let (bitmapBytes, sizeOverflow) = bytesPerRow.multipliedReportingOverflow(by: pixelHeight)
        guard !rowOverflow, !sizeOverflow, bitmapBytes > 0, bitmapBytes <= 256 * 1024 * 1024 else {
            throw MindMapOffscreenBenchmarkFailure(message: "The benchmark bitmap exceeds 256 MiB.")
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let bitmap = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: colorSpace, bitmapInfo: bitmapInfo
        ) else {
            throw MindMapOffscreenBenchmarkFailure(message: "Could not allocate the benchmark bitmap.")
        }

        let savedGraphicsContext = NSGraphicsContext.current
        let controller = MindMapCanvasController()
        let canvas = MindMapInfiniteCanvasNSView(frame: CGRect(origin: .zero, size: viewport))
        canvas.publishesZoomToStore = false
        defer {
            canvas.store = nil
            canvas.controller = nil
            canvas.bitmapCache.onAsyncThumbnailDecoded = nil
            canvas.bitmapCache.removeAll()
            NSGraphicsContext.current = savedGraphicsContext
            // The production view holds its controller weakly.
            withExtendedLifetime(controller) {}
        }
        canvas.controller = controller
        canvas.bitmapCache.synchronousDecodeThumbnails = true
        canvas.syncWithStore(store, forceRebuildLayout: true)
        guard let firstNode = canvas.snapshot.visibleNodes.first,
              let anchorRect = canvas.snapshot.nodeRects[firstNode.id],
              anchorRect.midX.isFinite, anchorRect.midY.isFinite else {
            throw MindMapOffscreenBenchmarkFailure(message: "The active study has no visible card to frame.")
        }
        canvas.setZoom(
            zoomScale,
            anchorScreenPoint: CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5)
        )
        var anchor = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
        if preferDenseViewport {
            let worldWidth = viewport.width / canvas.zoomScale
            let worldHeight = viewport.height / canvas.zoomScale
            var bestCount = -1
            // Setup uses the actual production RTree. It is outside timed drawing.
            let candidates = canvas.snapshot.visibleNodes
            let strideCount = max(1, candidates.count / 4096)
            for index in stride(from: 0, to: candidates.count, by: strideCount) {
                guard let rect = canvas.snapshot.nodeRects[candidates[index].id],
                      rect.midX.isFinite, rect.midY.isFinite else { continue }
                let candidate = CGPoint(x: rect.midX, y: rect.midY)
                let viewportRect = CGRect(x: candidate.x - worldWidth * 0.5,
                                          y: candidate.y - worldHeight * 0.5,
                                          width: worldWidth, height: worldHeight)
                let count = canvas.snapshot.nodeSpatialIndex.queryEntries(intersecting: viewportRect).count
                if count > bestCount { bestCount = count; anchor = candidate }
            }
        }
        canvas.panViewportCenter(toWorldPoint: anchor)
        let visibleNodeCount = canvas.snapshot.nodeSpatialIndex.queryEntries(
            intersecting: canvas.visibleWorldRect(marginScreenPts: 0)
        ).count
        guard visibleNodeCount > 0 else {
            throw MindMapOffscreenBenchmarkFailure(message: "The benchmark viewport contains no visible cards.")
        }

        bitmap.translateBy(x: 0, y: CGFloat(pixelHeight))
        bitmap.scaleBy(x: backingScale, y: -backingScale)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        let motionCycleEvents: [[NSEvent]]
        if motion {
            motionCycleEvents = try makeMotionEvents(viewport: viewport, zoomScale: canvas.zoomScale)
        } else {
            motionCycleEvents = []
        }
        var motionFrameIndex = 0
        func drawFrame(applyMotion: Bool = false) -> (ms: Double, cpuMs: Double?, rasterizations: UInt64, needsContinuation: Bool) {
            autoreleasepool {
                canvas.needsContinuationRasterPass = false
                let previousRasters = canvas.bitmapCache.rasterizationCount
                bitmap.saveGState()
                defer { bitmap.restoreGState() }
                let cpuStart = currentThreadCPUSeconds()
                let start = CACurrentMediaTime()
                if applyMotion, !motionCycleEvents.isEmpty {
                    // Reverse both event signs and order after 30 frames so the
                    // camera returns along the same bounded path without resets.
                    let direction = (motionFrameIndex / 30) % motionCycleEvents.count
                    for event in motionCycleEvents[direction] {
                        canvas.scrollWheel(with: event)
                    }
                    motionFrameIndex += 1
                }
                canvas.draw(canvas.bounds)
                bitmap.flush()
                let elapsed = (CACurrentMediaTime() - start) * 1000.0
                let cpuEnd = currentThreadCPUSeconds()
                let cpuMs: Double?
                if let cpuStart, let cpuEnd, cpuEnd >= cpuStart {
                    cpuMs = (cpuEnd - cpuStart) * 1000.0
                } else {
                    cpuMs = nil
                }
                return (elapsed, cpuMs, canvas.bitmapCache.rasterizationCount &- previousRasters,
                        canvas.needsContinuationRasterPass)
            }
        }

        var durations: [Double] = []
        var cpuDurations: [Double] = []
        durations.reserveCapacity(samples)
        cpuDurations.reserveCapacity(samples)
        _ = sampleRSS()
        let cold = drawFrame()
        _ = sampleRSS()
        var lastWarmup = cold
        var warmupTotalMs = 0.0
        var warmupTotalCPUMs: Double? = 0
        var warmupRasterizationCount: UInt64 = 0
        var rssAfterWarmupBytes: UInt64? = nil
        for _ in 0..<warmupFrames {
            lastWarmup = drawFrame(applyMotion: motion)
            warmupTotalMs += lastWarmup.ms
            if let totalCPU = warmupTotalCPUMs, let frameCPU = lastWarmup.cpuMs {
                warmupTotalCPUMs = totalCPU + frameCPU
            } else {
                warmupTotalCPUMs = nil
            }
            warmupRasterizationCount &+= lastWarmup.rasterizations
            rssAfterWarmupBytes = sampleRSS()
        }
        var cacheWarmupComplete = lastWarmup.rasterizations == 0 && !lastWarmup.needsContinuation
        var measuredRasterizationCount: UInt64 = 0
        var rssAfterSamplesBytes: UInt64? = nil
        for _ in 0..<samples {
            let frame = drawFrame(applyMotion: motion)
            durations.append(frame.ms)
            if let cpuMs = frame.cpuMs { cpuDurations.append(cpuMs) }
            measuredRasterizationCount &+= frame.rasterizations
            cacheWarmupComplete = cacheWarmupComplete && frame.rasterizations == 0 && !frame.needsContinuation
            rssAfterSamplesBytes = sampleRSS()
        }
        let sorted = durations.sorted()
        let cpuSorted = cpuDurations.count == samples ? cpuDurations.sorted() : []
        var drawingScope: String
        if motion {
            drawingScope = "Production Canvas.scrollWheel pixel-pan and Command-wheel zoom handling, "
                + "Canvas.draw and bitmap flush elapsed wall time on the CPU draw path; "
                + "30 forward motion frames followed by 30 inverse frames. Events are dispatched "
                + "directly to the offscreen canvas, never posted globally. Event construction is "
                + "excluded from timing. Cold draw is stationary. visibleNodeCount describes the "
                + "initial viewport; zoomScale describes the final camera. "
        } else {
            drawingScope = "Production Canvas.draw and bitmap flush elapsed wall time on the CPU draw path; "
                + "fixed offscreen viewport; "
        }
        drawingScope += preferDenseViewport
            ? "Camera setup selects the densest sampled node-centered viewport using the production RTree. "
            : "Camera setup centers the first visible card. "
        drawingScope += "visibleNodeCount counts initial actual-viewport intersections without prefetch margins; it is not a minimum across motion samples. Camera search and layout are excluded. "
        return MindMapOffscreenBenchmarkReport(
            sampleCount: samples, warmupFrames: warmupFrames,
            viewportWidth: Double(viewport.width), viewportHeight: Double(viewport.height),
            backingScale: Double(backingScale), zoomScale: Double(canvas.zoomScale),
            motionEnabled: motion,
            totalNodeCount: store.nodes.count, visibleNodeCount: visibleNodeCount,
            p50Ms: percentile(sorted, fraction: 0.50), p95Ms: percentile(sorted, fraction: 0.95),
            p99Ms: percentile(sorted, fraction: 0.99), maxMs: sorted[sorted.count - 1],
            cpuP50Ms: cpuSorted.isEmpty ? nil : percentile(cpuSorted, fraction: 0.50),
            cpuP95Ms: cpuSorted.isEmpty ? nil : percentile(cpuSorted, fraction: 0.95),
            cpuP99Ms: cpuSorted.isEmpty ? nil : percentile(cpuSorted, fraction: 0.99),
            cpuMaxMs: cpuSorted.last, coldDrawCPUMs: cold.cpuMs, warmupTotalCPUMs: warmupTotalCPUMs,
            warmupTotalMs: warmupTotalMs, coldDrawMs: cold.ms,
            cacheWarmupComplete: cacheWarmupComplete, cachedCardCount: canvas.bitmapCache.cachedCardCount,
            cardByteCost: canvas.bitmapCache.totalByteCost,
            thumbnailByteCost: canvas.bitmapCache.totalThumbnailByteCost,
            measuredRasterizationCount: measuredRasterizationCount,
            warmupRasterizationCount: warmupRasterizationCount,
            rssBeforeBytes: rssBeforeBytes, rssAfterWarmupBytes: rssAfterWarmupBytes,
            rssAfterSamplesBytes: rssAfterSamplesBytes, rssSampledPeakBytes: rssSampledPeakBytes,
            scope: drawingScope + "Nearest-rank percentiles. Setup/layout excluded. "
                + "Cold means an empty local card cache, not process cold. "
                + "Warmup requires no new card rasters or continuation in its final frame and all samples. "
                + "RSS is process-wide and sampled outside timing before cleanup; sampled peak is not "
                + "the process high-water mark. cpu* uses CLOCK_THREAD_CPUTIME_ID for the drawing thread "
                + "only, including clock bookkeeping, excluding other threads. No window compositor or "
                + "physical refresh-rate claim."
        )
    }

    /// Builds only four in-memory events. They are never posted to the application
    /// or the global event stream, and no window or first responder is involved.
    private static func makeMotionEvents(viewport: CGSize, zoomScale: CGFloat) throws -> [[NSEvent]] {
        let center = CGPoint(x: viewport.width * 0.5, y: viewport.height * 0.5)
        let primaryScreenTop = NSScreen.screens.first?.frame.maxY ?? viewport.height
        let eventLocation = CGPoint(x: center.x, y: primaryScreenTop - center.y)

        func scrollEvent(horizontal: Int32, vertical: Int32, flags: CGEventFlags) throws -> NSEvent {
            guard let cgEvent = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: vertical,
                wheel2: horizontal,
                wheel3: 0
            ) else {
                throw MindMapOffscreenBenchmarkFailure(message: "Could not construct an offscreen scroll event.")
            }
            cgEvent.location = eventLocation
            cgEvent.flags = flags
            guard let event = NSEvent(cgEvent: cgEvent),
                  event.type == .scrollWheel,
                  event.hasPreciseScrollingDeltas else {
                throw MindMapOffscreenBenchmarkFailure(message: "Precise offscreen scroll events are unavailable.")
            }
            return event
        }

        let panForward = try scrollEvent(horizontal: 8, vertical: 4, flags: [])
        let panBackward = try scrollEvent(horizontal: -8, vertical: -4, flags: [])
        let zoomPositive = try scrollEvent(horizontal: 0, vertical: 1, flags: .maskCommand)
        let zoomNegative = try scrollEvent(horizontal: 0, vertical: -1, flags: .maskCommand)
        // Start away from the nearest zoom limit so the inverse path is not clipped.
        let zoomForward = zoomScale <= 1 ? zoomPositive : zoomNegative
        let zoomBackward = zoomScale <= 1 ? zoomNegative : zoomPositive
        return [[panForward, zoomForward], [zoomBackward, panBackward]]
    }

    private static func percentile(_ sorted: [Double], fraction: Double) -> Double {
        let rank = Int((Double(sorted.count) * fraction).rounded(.up)) - 1
        return sorted[max(0, min(sorted.count - 1, rank))]
    }

    private static func currentThreadCPUSeconds() -> Double? {
        var timestamp = timespec()
        guard Darwin.clock_gettime(CLOCK_THREAD_CPUTIME_ID, &timestamp) == 0,
              timestamp.tv_sec >= 0, timestamp.tv_nsec >= 0, timestamp.tv_nsec < 1_000_000_000 else {
            return nil
        }
        return Double(timestamp.tv_sec) + Double(timestamp.tv_nsec) / 1_000_000_000.0
    }

    private static func currentRSSBytes() -> UInt64? {
        let rssMiB = MarginTelemetryService.currentMemoryUsageMB().rssMB
        guard rssMiB.isFinite, rssMiB > 0 else { return nil }
        return UInt64(exactly: rssMiB * 1_048_576.0)
    }
}
