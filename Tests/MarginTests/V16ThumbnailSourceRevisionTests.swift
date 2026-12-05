import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Source identities and decoder completions are controlled independently. Fixtures
/// decode real PNG bytes in memory; no source files, PDF documents or windows are used.
@MainActor
final class V16ThumbnailSourceRevisionTests: XCTestCase {
    private typealias Cache = ReaderPageThumbnailCache
    private typealias Revision = ReaderDocumentSourceRevision

    func testInodeReplacementInvalidatesOnlyChangedPath() async throws {
        let path = "/v16-thumbnail-fixtures/replaced.png"
        let otherPath = "/v16-thumbnail-fixtures/retained.png"
        let oldRaster = try makeRaster(width: 8, height: 8)
        let newRaster = try makeRaster(width: 16, height: 12)
        let otherRaster = try makeRaster(width: 10, height: 10)
        let source = V16ThumbnailSourceFixture(
            revisions: [path: revision(inode: 10), otherPath: revision(inode: 20)],
            rasters: [path: oldRaster, otherPath: otherRaster]
        )
        let clock = V16ThumbnailSourceClock()
        let cache = makeCache(source: source, clock: clock)

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertNil(cache.thumbnail(for: otherPath, pageIndex: 0))
        await waitForIdle(cache)
        let oldImage = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        let retainedImage = try XCTUnwrap(cache.thumbnail(for: otherPath, pageIndex: 0))

        // Equal byte size and modification time: only inode changes.
        await source.replace(path: path, revision: revision(inode: 11), raster: newRaster)
        clock.advance(by: 3)
        XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === oldImage)
        await waitForIdle(cache)
        XCTAssertEqual(cache.statistics.entryCount, 1)
        XCTAssertTrue(cache.thumbnail(for: otherPath, pageIndex: 0) === retainedImage)

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await waitForIdle(cache)
        let replacement = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertFalse(replacement === oldImage)
        XCTAssertEqual(replacement.representations.first?.pixelsWide, 16)
        XCTAssertTrue(cache.thumbnail(for: otherPath, pageIndex: 0) === retainedImage)
        XCTAssertEqual(cache.statistics.failureCount, 0)
        let changedRenders = await source.renderCount(for: path)
        let otherRenders = await source.renderCount(for: otherPath)
        XCTAssertEqual(changedRenders, 2)
        XCTAssertEqual(otherRenders, 1)
    }

    func testUnchangedProbeCoalescesWithoutPublishingOrReplacingBitmap() async throws {
        let path = "/v16-thumbnail-fixtures/unchanged.png"
        let source = V16ThumbnailSourceFixture(
            revisions: [path: revision(inode: 30)],
            rasters: [path: try makeRaster(width: 8, height: 8)]
        )
        defer { Task { await source.releaseAll() } }
        let clock = V16ThumbnailSourceClock()
        let cache = makeCache(source: source, clock: clock)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await waitForIdle(cache)
        let original = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        let publishedRevision = cache.revision
        let residentBytes = cache.statistics.residentBytes

        clock.advance(by: 1)
        for _ in 0..<12 {
            XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === original)
        }
        await waitForIdle(cache)
        let readsBeforeDeadline = await source.revisionReadCount(for: path)
        XCTAssertEqual(readsBeforeDeadline, 2, "Only the render's preflight and postflight read the source.")

        await source.holdNextRevisionRead(for: path)
        clock.advance(by: 2)
        for _ in 0..<12 {
            XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === original)
        }
        let probeStarted = await source.expectRevisionReads(3, for: path)
        await fulfillment(of: [probeStarted], timeout: 5)
        XCTAssertEqual(cache.statistics.sourceProbeCount, 1)
        XCTAssertEqual(cache.statistics.pendingSourceProbeCount, 0)
        let released = await source.releaseRevisionRead(for: path)
        XCTAssertTrue(released)
        await waitForIdle(cache)

        XCTAssertEqual(cache.revision, publishedRevision)
        XCTAssertEqual(cache.statistics.residentBytes, residentBytes)
        XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === original)
        let reads = await source.revisionReadCount(for: path)
        let renders = await source.renderCount(for: path)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(renders, 1)
    }

    func testInvalidatedProbeCannotRemoveNewRenderAndRetainsPhysicalSlot() async throws {
        let path = "/v16-thumbnail-fixtures/probe-race.png"
        let queuedPath = "/v16-thumbnail-fixtures/queued-probe.png"
        let newRaster = try makeRaster(width: 18, height: 12)
        let retainedRaster = try makeRaster(width: 10, height: 10)
        let source = V16ThumbnailSourceFixture(
            revisions: [path: revision(inode: 40), queuedPath: revision(inode: 50)],
            rasters: [path: try makeRaster(width: 8, height: 8), queuedPath: retainedRaster]
        )
        defer { Task { await source.releaseAll() } }
        let clock = V16ThumbnailSourceClock()
        let cache = makeCache(source: source, clock: clock)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertNil(cache.thumbnail(for: queuedPath, pageIndex: 0))
        await waitForIdle(cache)

        await source.holdNextRevisionRead(for: path)
        await source.holdNextRevisionRead(for: queuedPath)
        clock.advance(by: 3)
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 0))
        let oldProbeStarted = await source.expectRevisionReads(3, for: path)
        await fulfillment(of: [oldProbeStarted], timeout: 5)
        XCTAssertNotNil(cache.thumbnail(for: queuedPath, pageIndex: 0))
        XCTAssertEqual(cache.statistics.sourceProbeCount, 1)
        XCTAssertEqual(cache.statistics.pendingSourceProbeCount, 1)

        await source.replace(path: path, revision: revision(inode: 41), raster: newRaster)
        let replacementPublished = expectation(description: "New raster publishes while obsolete probe is blocked")
        let expectedBytes = byteCost(newRaster) + byteCost(retainedRaster)
        let observation = cache.$revision.dropFirst().first { _ in
            cache.statistics.entryCount == 2 && cache.statistics.residentBytes == expectedBytes
        }.sink { _ in replacementPublished.fulfill() }
        defer { observation.cancel() }
        cache.invalidate(filePath: path)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await fulfillment(of: [replacementPublished], timeout: 5)
        let replacement = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertEqual(replacement.representations.first?.pixelsWide, 18)
        XCTAssertEqual(cache.statistics.sourceProbeCount, 1)
        XCTAssertEqual(cache.statistics.pendingSourceProbeCount, 1)
        let queuedReads = await source.revisionReadCount(for: queuedPath)
        XCTAssertEqual(queuedReads, 2, "Cancellation must not open a second physical probe slot.")
        let revisionAfterReplacement = cache.revision

        let releasedOld = await source.releaseRevisionRead(for: path)
        XCTAssertTrue(releasedOld)
        let nextProbeStarted = await source.expectRevisionReads(3, for: queuedPath)
        await fulfillment(of: [nextProbeStarted], timeout: 5)
        XCTAssertEqual(cache.statistics.sourceProbeCount, 1)
        XCTAssertEqual(cache.statistics.pendingSourceProbeCount, 0)
        XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === replacement)
        let releasedNext = await source.releaseRevisionRead(for: queuedPath)
        XCTAssertTrue(releasedNext)
        await waitForIdle(cache)

        XCTAssertEqual(cache.revision, revisionAfterReplacement)
        XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 0) === replacement)
        XCTAssertEqual(cache.statistics.sourceProbeCount, 0)
        XCTAssertEqual(cache.statistics.pendingSourceProbeCount, 0)
        let peakBlockedReads = await source.peakBlockedRevisionReads()
        XCTAssertEqual(peakBlockedReads, 1, "Only the two independent probe reads were armed to block.")
    }

    func testReplacementDuringDecodeIsRetriableWithoutNegativeCache() async throws {
        let path = "/v16-thumbnail-fixtures/decode-race.png"
        let newRaster = try makeRaster(width: 20, height: 12)
        let source = V16ThumbnailSourceFixture(
            revisions: [path: revision(inode: 60)],
            rasters: [path: try makeRaster(width: 8, height: 8)]
        )
        defer { Task { await source.releaseAll() } }
        let clock = V16ThumbnailSourceClock()
        let cache = makeCache(source: source, clock: clock)
        await source.holdNextRender(for: path)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        let decodeStarted = await source.expectRenders(1, for: path)
        await fulfillment(of: [decodeStarted], timeout: 5)
        await source.replace(path: path, revision: revision(inode: 61), raster: newRaster)
        let released = await source.releaseRender(for: path)
        XCTAssertTrue(released)
        await waitForIdle(cache)

        XCTAssertEqual(cache.statistics.entryCount, 0)
        XCTAssertEqual(cache.statistics.failureCount, 0)
        XCTAssertGreaterThan(cache.revision, 0, "Source changes should give visible callers a retry opportunity.")
        // No clock advance: a mistaken negative cache would prevent this retry.
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await waitForIdle(cache)
        let replacement = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertEqual(replacement.representations.first?.pixelsWide, 20)
        XCTAssertEqual(cache.statistics.failureCount, 0)
        let renders = await source.renderCount(for: path)
        XCTAssertEqual(renders, 2)
    }

    func testFirstSourceBaselineRejectsOlderParallelRenderCompletion() async throws {
        let path = "/v16-thumbnail-fixtures/first-baseline.png"
        let newRaster = try makeRaster(width: 22, height: 12)
        let source = V16ThumbnailSourceFixture(
            revisions: [path: revision(inode: 70)],
            rasters: [path: try makeRaster(width: 8, height: 8)]
        )
        defer { Task { await source.releaseAll() } }
        let clock = V16ThumbnailSourceClock()
        let cache = makeCache(source: source, clock: clock)
        await source.holdNextRender(for: path)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        let oldDecodeStarted = await source.expectRenders(1, for: path)
        await fulfillment(of: [oldDecodeStarted], timeout: 5)

        // Capture the old postflight result, but deliver it only after a new page
        // has installed the first source baseline. Both old reads agree.
        await source.holdNextRevisionRead(for: path)
        let releasedDecode = await source.releaseRender(for: path)
        XCTAssertTrue(releasedDecode)
        let oldPostflightStarted = await source.expectRevisionReads(2, for: path)
        await fulfillment(of: [oldPostflightStarted], timeout: 5)
        await source.replace(path: path, revision: revision(inode: 71), raster: newRaster)

        let newBaselinePublished = expectation(description: "New source establishes first baseline")
        let expectedBytes = byteCost(newRaster)
        let observation = cache.$revision.dropFirst().first { _ in
            cache.statistics.entryCount == 1 && cache.statistics.residentBytes == expectedBytes
        }.sink { _ in newBaselinePublished.fulfill() }
        defer { observation.cancel() }
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 1))
        await fulfillment(of: [newBaselinePublished], timeout: 5)
        let current = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 1))
        XCTAssertEqual(current.representations.first?.pixelsWide, 22)
        XCTAssertEqual(cache.statistics.runningCount, 1, "The cancelled old render still occupies its physical slot.")
        let publishedRevision = cache.revision

        let releasedPostflight = await source.releaseRevisionRead(for: path)
        XCTAssertTrue(releasedPostflight)
        await waitForIdle(cache)
        XCTAssertEqual(cache.statistics.runningCount, 0)
        XCTAssertEqual(cache.statistics.entryCount, 1, "The obsolete page must not repopulate the cache.")
        XCTAssertEqual(cache.statistics.failureCount, 0)
        XCTAssertEqual(cache.revision, publishedRevision)
        XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 1) === current)
    }

    func testRejectedFirstBaselinePublishesRetryForRetiredSibling() async throws {
        let oversizedRaster = try makeRaster(width: 256, height: 128)
        XCTAssertGreaterThan(byteCost(oversizedRaster), 64 * 1_024)
        let rejectedRasters: [Cache.Raster?] = [nil, oversizedRaster]

        for (index, rejectedRaster) in rejectedRasters.enumerated() {
            let label = rejectedRaster == nil ? "nil" : "oversized"
            let path = "/v16-thumbnail-fixtures/rejected-baseline-\(index).png"
            let sourceRevision = revision(inode: 80)
            let validRaster = try makeRaster(width: 12, height: 8)
            let initialRasters = rejectedRaster.map { [path: $0] } ?? [:]
            let source = V16ThumbnailSourceFixture(
                revisions: [path: sourceRevision], rasters: initialRasters
            )
            defer { Task { await source.releaseAll() } }
            let clock = V16ThumbnailSourceClock()
            let cache = makeCache(source: source, clock: clock)

            // Page zero captures the rejected result before its postflight is held.
            await source.holdNextRender(for: path)
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
            let rejectedDecodeStarted = await source.expectRenders(1, for: path)
            await fulfillment(of: [rejectedDecodeStarted], timeout: 5)
            await source.holdNextRevisionRead(for: path)
            let releasedRejectedDecode = await source.releaseRender(for: path)
            XCTAssertTrue(releasedRejectedDecode)
            let rejectedPostflightStarted = await source.expectRevisionReads(2, for: path)
            await fulfillment(of: [rejectedPostflightStarted], timeout: 5)

            // Keep the source identity unchanged. A valid sibling has already
            // started when the rejected result installs the first source baseline.
            await source.replace(path: path, revision: sourceRevision, raster: validRaster)
            await source.holdNextRender(for: path)
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 1))
            let siblingDecodeStarted = await source.expectRenders(2, for: path)
            await fulfillment(of: [siblingDecodeStarted], timeout: 5)
            XCTAssertEqual(cache.statistics.runningCount, 2)

            let revisionBeforeRetirement = cache.revision
            let retryPublished = expectation(description: "\(label) baseline publishes sibling retry")
            let retryObservation = cache.$revision.dropFirst().first { _ in
                cache.statistics.entryCount == 0
                    && cache.statistics.failureCount == 1
                    && cache.statistics.runningCount == 1
            }.sink { _ in retryPublished.fulfill() }
            defer { retryObservation.cancel() }
            let releasedRejectedPostflight = await source.releaseRevisionRead(for: path)
            XCTAssertTrue(releasedRejectedPostflight)
            await fulfillment(of: [retryPublished], timeout: 5)
            XCTAssertGreaterThan(cache.revision, revisionBeforeRetirement, label)
            XCTAssertEqual(cache.statistics.entryCount, 0)
            XCTAssertEqual(cache.statistics.failureCount, 1)
            XCTAssertEqual(cache.statistics.runningCount, 1,
                           "The retired sibling must retain its physical slot.")

            // Retry the retired key immediately, while its cancelled renderer is
            // still blocked. Neither a source change nor cooldown expiry can help.
            let bitmapPublished = expectation(description: "\(label) sibling retry stores bitmap")
            let expectedBytes = byteCost(validRaster)
            let bitmapObservation = cache.$revision.dropFirst().first { _ in
                cache.statistics.entryCount == 1 && cache.statistics.residentBytes == expectedBytes
            }.sink { _ in bitmapPublished.fulfill() }
            defer { bitmapObservation.cancel() }
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 1))
            await fulfillment(of: [bitmapPublished], timeout: 5)
            let recovered = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 1))
            XCTAssertEqual(recovered.representations.first?.pixelsWide, 12)
            XCTAssertEqual(cache.statistics.runningCount, 1)
            XCTAssertEqual(cache.statistics.failureCount, 1)
            let revisionAfterRecovery = cache.revision

            let releasedRetiredDecode = await source.releaseRender(for: path)
            XCTAssertTrue(releasedRetiredDecode)
            await waitForIdle(cache)
            XCTAssertEqual(cache.statistics.runningCount, 0)
            XCTAssertEqual(cache.statistics.entryCount, 1)
            XCTAssertEqual(cache.statistics.failureCount, 1)
            XCTAssertEqual(cache.revision, revisionAfterRecovery)
            XCTAssertTrue(cache.thumbnail(for: path, pageIndex: 1) === recovered)

            // The truly failed page keeps its negative-cache delay. Retiring the
            // sibling must neither poison that key nor clear this page's cooldown.
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
            await waitForIdle(cache)
            let renders = await source.renderCount(for: path)
            XCTAssertEqual(renders, 3, label)
            XCTAssertEqual(cache.statistics.residentBytes, expectedBytes)
            XCTAssertEqual(cache.revision, revisionAfterRecovery)
        }
    }

    private func makeCache(source: V16ThumbnailSourceFixture, clock: V16ThumbnailSourceClock) -> Cache {
        var limits = Cache.Limits()
        limits.memoryBytes = 64 * 1_024
        limits.entryCount = 8
        limits.concurrentRenders = 2
        limits.pendingRequests = 8
        limits.retryDelay = 60
        limits.sourceProbeInterval = 2
        return Cache(
            limits: limits,
            renderer: { key in await source.render(key) },
            sourceRevisionReader: { path in await source.readRevision(for: path) },
            now: { clock.now() }
        )
    }

    private func revision(inode: UInt64) -> Revision {
        .present(size: 1_024, modificationTime: 12_345, inode: inode, device: 1)
    }

    private func byteCost(_ raster: Cache.Raster) -> Int {
        raster.image.bytesPerRow * raster.image.height
    }

    private func waitForIdle(_ cache: Cache) async {
        let idle = expectation(description: "Thumbnail render, probe and publication settle")
        let waiter = Task { @MainActor in
            await cache.waitUntilIdle()
            idle.fulfill()
        }
        await fulfillment(of: [idle], timeout: 5)
        waiter.cancel()
    }

    private func makeRaster(width: Int, height: Int) throws -> Cache.Raster {
        let bytes = Data(repeating: 255, count: width * height * 4)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let data = try XCTUnwrap(CFDataCreateMutable(kCFAllocatorDefault, 0))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ))
        return Cache.Raster(image: decoded)
    }
}

/// Deliberately ignores cancellation while a gate is held, like an in-flight
/// synchronous decoder/stat. Each read captures its version before suspension.
private actor V16ThumbnailSourceFixture {
    private typealias Cache = ReaderPageThumbnailCache
    private typealias Revision = ReaderDocumentSourceRevision
    private struct Waiter {
        let path: String
        let count: Int
        let expectation: XCTestExpectation
    }
    private struct HeldRevision {
        let value: Revision
        let continuation: CheckedContinuation<Revision, Never>
    }
    private struct HeldRaster {
        let value: Cache.Raster?
        let continuation: CheckedContinuation<Cache.Raster?, Never>
    }

    private var revisions: [String: Revision]
    private var rasters: [String: Cache.Raster]
    private var revisionReads: [String: Int] = [:]
    private var renderCalls: [String: Int] = [:]
    private var nextHeldReads: Set<String> = []
    private var nextHeldRenders: Set<String> = []
    private var heldReads: [String: HeldRevision] = [:]
    private var heldRenders: [String: HeldRaster] = [:]
    private var revisionWaiters: [Waiter] = []
    private var renderWaiters: [Waiter] = []
    private var maximumBlockedReads = 0

    init(revisions: [String: ReaderDocumentSourceRevision], rasters: [String: ReaderPageThumbnailCache.Raster]) {
        self.revisions = revisions
        self.rasters = rasters
    }

    func replace(path: String, revision: ReaderDocumentSourceRevision, raster: ReaderPageThumbnailCache.Raster) {
        revisions[path] = revision
        rasters[path] = raster
    }

    func holdNextRevisionRead(for path: String) { nextHeldReads.insert(path) }
    func holdNextRender(for path: String) { nextHeldRenders.insert(path) }

    func readRevision(for path: String) async -> ReaderDocumentSourceRevision {
        revisionReads[path, default: 0] += 1
        let value = revisions[path] ?? .missing
        if nextHeldReads.remove(path) != nil {
            return await withCheckedContinuation { continuation in
                heldReads[path] = HeldRevision(value: value, continuation: continuation)
                maximumBlockedReads = max(maximumBlockedReads, heldReads.count)
                fulfillRevisionWaiters()
            }
        }
        fulfillRevisionWaiters()
        return value
    }

    func render(_ key: ReaderPageThumbnailCache.Key) async -> ReaderPageThumbnailCache.Raster? {
        let path = key.filePath
        renderCalls[path, default: 0] += 1
        let value = rasters[path]
        if nextHeldRenders.remove(path) != nil {
            return await withCheckedContinuation { continuation in
                heldRenders[path] = HeldRaster(value: value, continuation: continuation)
                fulfillRenderWaiters()
            }
        }
        fulfillRenderWaiters()
        return value
    }

    func releaseRevisionRead(for path: String) -> Bool {
        guard let held = heldReads.removeValue(forKey: path) else { return false }
        held.continuation.resume(returning: held.value)
        return true
    }

    func releaseRender(for path: String) -> Bool {
        guard let held = heldRenders.removeValue(forKey: path) else { return false }
        held.continuation.resume(returning: held.value)
        return true
    }

    func releaseAll() {
        nextHeldReads.removeAll()
        nextHeldRenders.removeAll()
        let reads = Array(heldReads.values)
        let renders = Array(heldRenders.values)
        heldReads.removeAll()
        heldRenders.removeAll()
        for held in reads { held.continuation.resume(returning: held.value) }
        for held in renders { held.continuation.resume(returning: held.value) }
    }

    func revisionReadCount(for path: String) -> Int { revisionReads[path, default: 0] }
    func renderCount(for path: String) -> Int { renderCalls[path, default: 0] }
    func peakBlockedRevisionReads() -> Int { maximumBlockedReads }

    func expectRevisionReads(_ count: Int, for path: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "Source revision read \(count) for \(path)")
        if revisionReads[path, default: 0] >= count {
            expectation.fulfill()
        } else {
            revisionWaiters.append(Waiter(path: path, count: count, expectation: expectation))
        }
        return expectation
    }

    func expectRenders(_ count: Int, for path: String) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "Raster render \(count) for \(path)")
        if renderCalls[path, default: 0] >= count {
            expectation.fulfill()
        } else {
            renderWaiters.append(Waiter(path: path, count: count, expectation: expectation))
        }
        return expectation
    }

    private func fulfillRevisionWaiters() {
        var remaining: [Waiter] = []
        for waiter in revisionWaiters {
            if revisionReads[waiter.path, default: 0] >= waiter.count {
                waiter.expectation.fulfill()
            } else {
                remaining.append(waiter)
            }
        }
        revisionWaiters = remaining
    }

    private func fulfillRenderWaiters() {
        var remaining: [Waiter] = []
        for waiter in renderWaiters {
            if renderCalls[waiter.path, default: 0] >= waiter.count {
                waiter.expectation.fulfill()
            } else {
                remaining.append(waiter)
            }
        }
        renderWaiters = remaining
    }
}

private final class V16ThumbnailSourceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 100

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        time += interval
        lock.unlock()
    }
}
