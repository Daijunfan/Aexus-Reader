import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import MarginCore
@testable import ReaderEngine

/// Scheduler and residency tests use injected renderers and immutable in-memory
/// bitmaps. They create no files, PDF documents, application instances or windows.
@MainActor
final class V12PageThumbnailCacheTests: XCTestCase {
    private typealias Cache = ReaderPageThumbnailCache

    func testAdmissionCoalescesDuplicatesBoundsWorkAndRecoversDroppedRequests() async throws {
        let raster = try makeRaster()
        let gate = V12ThumbnailRenderGate()
        let cache = Cache(
            limits: makeLimits(concurrentRenders: 2, pendingRequests: 2),
            renderer: { key in await gate.render(key) }
        )
        let path = "/v12-thumbnail-fixtures/admission.pdf"

        for page in 0..<5 {
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: page))
        }
        for _ in 0..<20 {
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 4))
        }
        XCTAssertEqual(cache.statistics.runningCount, 2)
        XCTAssertEqual(cache.statistics.pendingCount, 2)

        let twoStarts = await gate.expectStarted(2)
        await fulfillment(of: [twoStarts], timeout: 5)
        let firstRequests = await gate.requestedKeys()
        XCTAssertEqual(Set(firstRequests.map(\.pageIndex)), Set([0, 1]))
        XCTAssertEqual(firstRequests.count, 2)

        // Pending page 2 was the oldest overflow victim. Draining must render
        // the retained requests once, without resurrecting the dropped request.
        await gate.drain(with: raster)
        await cache.waitUntilIdle()
        let completedRequests = await gate.requestedKeys()
        XCTAssertEqual(Set(completedRequests.map(\.pageIndex)), Set([0, 1, 3, 4]))
        XCTAssertEqual(completedRequests.count, 4)
        XCTAssertEqual(cache.statistics.runningCount, 0)
        XCTAssertEqual(cache.statistics.pendingCount, 0)
        let peakConcurrency = await gate.peakConcurrency()
        XCTAssertLessThanOrEqual(peakConcurrency, 2)

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 2))
        await cache.waitUntilIdle()
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 2))
        let retriedRequests = await gate.requestedKeys()
        XCTAssertEqual(retriedRequests.filter { $0.pageIndex == 2 }.count, 1)
        XCTAssertEqual(retriedRequests.count, 5)
    }

    func testFailedRequestsUseCooldownBoundedNegativeEntriesAndPurgeRecovery() async {
        let clock = V12ThumbnailClock(initialTime: 100)
        let gate = V12ThumbnailRenderGate()
        await gate.drain(with: nil)
        let cache = Cache(
            limits: makeLimits(failureCount: 2, retryDelay: 10),
            renderer: { key in await gate.render(key) },
            now: { clock.now() }
        )
        let path = "/v12-thumbnail-fixtures/failure.pdf"

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await cache.waitUntilIdle()
        for _ in 0..<20 {
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        }
        clock.advance(by: 9)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await cache.waitUntilIdle()
        let duringCooldown = await gate.requestedKeys()
        XCTAssertEqual(duringCooldown.count, 1)
        XCTAssertEqual(cache.statistics.failureCount, 1)
        XCTAssertEqual(cache.statistics.entryCount, 0)

        clock.advance(by: 2)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        await cache.waitUntilIdle()
        let afterCooldown = await gate.requestedKeys()
        XCTAssertEqual(afterCooldown.count, 2)

        for page in 1...2 {
            clock.advance(by: 1)
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: page))
            await cache.waitUntilIdle()
            XCTAssertLessThanOrEqual(cache.statistics.failureCount, 2)
        }
        XCTAssertEqual(cache.statistics.failureCount, 2)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 2))
        await cache.waitUntilIdle()
        let beforePurge = await gate.requestedKeys()
        XCTAssertEqual(beforePurge.count, 4)
        XCTAssertEqual(cache.revision, 0, "Failed renders must not publish a successful thumbnail")

        cache.purge()
        XCTAssertEqual(cache.statistics.failureCount, 0)
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 2))
        await cache.waitUntilIdle()
        let afterPurge = await gate.requestedKeys()
        XCTAssertEqual(afterPurge.count, 5)
        XCTAssertEqual(afterPurge.filter { $0.pageIndex == 2 }.count, 2)
        XCTAssertEqual(cache.statistics.entryCount, 0)
        XCTAssertGreaterThan(cache.revision, 0,
                             "Explicit purge must refresh observers even without resident images")
    }

    func testCountLimitEvictsLeastRecentlyUsedImage() async throws {
        let raster = try makeRaster()
        let cache = Cache(
            limits: makeLimits(entryCount: 2),
            renderer: { _ in raster }
        )
        let path = "/v12-thumbnail-fixtures/lru.pdf"

        for page in 0...1 {
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: page))
            await cache.waitUntilIdle()
        }
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 2))
        await cache.waitUntilIdle()

        XCTAssertEqual(cache.statistics.entryCount, 2)
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 0),
                        "A cache hit must refresh recency before the next insertion")
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 2))
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 1),
                     "The untouched older entry must be evicted")
        await cache.waitUntilIdle()
    }

    func testByteBudgetIsExactAndOversizedImagesDoNotEvictFittingEntries() async throws {
        let small = try makeRaster(width: 8, height: 8)
        let oversized = try makeRaster(width: 24, height: 24)
        let cache = Cache(
            limits: makeLimits(memoryBytes: 512, entryCount: 10),
            renderer: { key in key.pageIndex == 2 ? oversized : small }
        )
        let path = "/v12-thumbnail-fixtures/byte-budget.pdf"

        for page in 0...1 {
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: page))
            await cache.waitUntilIdle()
        }
        XCTAssertEqual(cache.statistics.residentBytes, 512)
        XCTAssertEqual(cache.statistics.entryCount, 2)

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 2))
        await cache.waitUntilIdle()
        XCTAssertEqual(cache.statistics.residentBytes, 512)
        XCTAssertEqual(cache.statistics.entryCount, 2)
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 1))
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 0))

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 3))
        await cache.waitUntilIdle()
        XCTAssertEqual(cache.statistics.residentBytes, 512)
        XCTAssertEqual(cache.statistics.entryCount, 2)
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertNotNil(cache.thumbnail(for: path, pageIndex: 3))
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 1))
        await cache.waitUntilIdle()
        XCTAssertLessThanOrEqual(cache.statistics.residentBytes, 512)
    }

    func testRepeatedPurgeKeepsPhysicalSlotAndRejectsStaleSameKeyResult() async throws {
        let oldRaster = try makeRaster(width: 8, height: 8)
        let newRaster = try makeRaster(width: 16, height: 12)
        let gate = V12ThumbnailRenderGate()
        let cache = Cache(
            limits: makeLimits(concurrentRenders: 1, pendingRequests: 1),
            renderer: { key in await gate.render(key) }
        )
        let path = "/v12-thumbnail-fixtures/generation.pdf"

        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
        let firstStart = await gate.expectStarted(1)
        await fulfillment(of: [firstStart], timeout: 5)

        // The renderer deliberately ignores cancellation while blocked. Purges
        // must invalidate its result without pretending its physical slot is free.
        for _ in 0..<6 {
            cache.purge()
            XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0))
            XCTAssertEqual(cache.statistics.runningCount, 1)
            XCTAssertEqual(cache.statistics.pendingCount, 1)
        }
        let beforeOldCompletion = await gate.requestedKeys()
        XCTAssertEqual(beforeOldCompletion.count, 1)

        let releasedOld = await gate.complete(at: 0, with: oldRaster)
        XCTAssertTrue(releasedOld)
        let secondStart = await gate.expectStarted(2)
        await fulfillment(of: [secondStart], timeout: 5)
        XCTAssertEqual(cache.statistics.entryCount, 0)
        XCTAssertEqual(cache.statistics.residentBytes, 0)
        XCTAssertEqual(cache.statistics.runningCount, 1)
        XCTAssertEqual(cache.statistics.pendingCount, 0)
        // Explicit purge also publishes a refresh. Reject the old render through
        // cache state while its replacement is blocked, without timing that refresh.
        XCTAssertNil(cache.thumbnail(for: path, pageIndex: 0),
                     "An obsolete completion must not satisfy or erase the replacement request")

        await gate.drain(with: newRaster)
        await cache.waitUntilIdle()
        let image = try XCTUnwrap(cache.thumbnail(for: path, pageIndex: 0))
        XCTAssertEqual(image.representations.first?.pixelsWide, 16)
        XCTAssertEqual(image.representations.first?.pixelsHigh, 12)
        XCTAssertEqual(cache.statistics.entryCount, 1)
        let allRequests = await gate.requestedKeys()
        XCTAssertEqual(allRequests.count, 2)
        let peakConcurrency = await gate.peakConcurrency()
        XCTAssertEqual(peakConcurrency, 1)
    }

    func testThemeKeysStayIndependentAndInvalidationPreservesOtherFiles() async throws {
        let raster = try makeRaster()
        let gate = V12ThumbnailRenderGate()
        await gate.drain(with: raster)
        let cache = Cache(
            limits: makeLimits(),
            renderer: { key in await gate.render(key) }
        )
        let changedPath = "/v12-thumbnail-fixtures/replaced.pdf"
        let unchangedPath = "/v12-thumbnail-fixtures/retained.pdf"

        XCTAssertNil(cache.thumbnail(for: changedPath, pageIndex: 0, preserveImageColors: false))
        await cache.waitUntilIdle()
        XCTAssertNotNil(cache.thumbnail(for: changedPath, pageIndex: 0, preserveImageColors: true),
                        "Light-white image preservation flags must share the same render")

        XCTAssertNil(cache.thumbnail(for: changedPath, pageIndex: 0,
                                     theme: .darkBlack, preserveImageColors: false),
                     "A white or differently filtered bitmap cannot satisfy a dark-theme request")
        await cache.waitUntilIdle()
        XCTAssertNil(cache.thumbnail(for: changedPath, pageIndex: 0,
                                     theme: .darkBlack, preserveImageColors: true))
        await cache.waitUntilIdle()
        XCTAssertNil(cache.thumbnail(for: unchangedPath, pageIndex: 0))
        await cache.waitUntilIdle()
        XCTAssertEqual(cache.statistics.entryCount, 4)

        cache.invalidate(filePath: changedPath)
        XCTAssertEqual(cache.statistics.entryCount, 1)
        XCTAssertNotNil(cache.thumbnail(for: unchangedPath, pageIndex: 0))
        XCTAssertNil(cache.thumbnail(for: changedPath, pageIndex: 0))
        await cache.waitUntilIdle()

        let requests = await gate.requestedKeys()
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests.filter { $0.filePath == unchangedPath }.count, 1)
        XCTAssertEqual(requests.filter {
            $0.filePath == changedPath && $0.theme == .lightWhite
        }.count, 2)
        XCTAssertEqual(requests.filter {
            $0.filePath == changedPath && $0.theme == .darkBlack
        }.count, 2)
    }

    private func makeLimits(
        memoryBytes: Int = 4_096,
        entryCount: Int = 8,
        concurrentRenders: Int = 2,
        pendingRequests: Int = 8,
        failureCount: Int = 4,
        retryDelay: TimeInterval = 10
    ) -> Cache.Limits {
        var limits = Cache.Limits()
        limits.memoryBytes = memoryBytes
        limits.entryCount = entryCount
        limits.concurrentRenders = concurrentRenders
        limits.pendingRequests = pendingRequests
        limits.failureCount = failureCount
        limits.retryDelay = retryDelay
        return limits
    }

    private func makeRaster(width: Int = 8, height: Int = 8) throws -> Cache.Raster {
        let data = Data(repeating: 255, count: width * height * 4)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        return Cache.Raster(image: image)
    }
}

/// Each invocation receives its own ordinal so a pre-purge request and its
/// replacement can be released independently even when their cache keys match.
private actor V12ThumbnailRenderGate {
    private typealias Key = ReaderPageThumbnailCache.Key
    private typealias Raster = ReaderPageThumbnailCache.Raster

    private var keys: [Key] = []
    private var blocked: [Int: CheckedContinuation<Raster?, Never>] = [:]
    private var startWaiters: [Int: [XCTestExpectation]] = [:]
    private var autoCompletes = false
    private var automaticResult: Raster?
    private var activeCount = 0
    private var maximumActiveCount = 0

    func render(_ key: ReaderPageThumbnailCache.Key) async -> ReaderPageThumbnailCache.Raster? {
        let ordinal = keys.count
        keys.append(key)
        activeCount += 1
        maximumActiveCount = max(maximumActiveCount, activeCount)
        if autoCompletes {
            activeCount -= 1
            fulfillStartWaiters()
            return automaticResult
        }
        return await withCheckedContinuation { continuation in
            blocked[ordinal] = continuation
            fulfillStartWaiters()
        }
    }

    func expectStarted(_ count: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "Thumbnail renderer started \(count) requests")
        if keys.count >= count {
            expectation.fulfill()
        } else {
            startWaiters[count, default: []].append(expectation)
        }
        return expectation
    }

    func complete(at ordinal: Int, with raster: ReaderPageThumbnailCache.Raster?) -> Bool {
        guard let continuation = blocked.removeValue(forKey: ordinal) else { return false }
        activeCount -= 1
        continuation.resume(returning: raster)
        return true
    }

    func drain(with raster: ReaderPageThumbnailCache.Raster?) {
        autoCompletes = true
        automaticResult = raster
        let continuations = Array(blocked.values)
        blocked.removeAll()
        activeCount -= continuations.count
        for continuation in continuations {
            continuation.resume(returning: raster)
        }
    }

    func requestedKeys() -> [ReaderPageThumbnailCache.Key] { keys }
    func peakConcurrency() -> Int { maximumActiveCount }

    private func fulfillStartWaiters() {
        let readyCounts = startWaiters.keys.filter { $0 <= keys.count }
        for count in readyCounts {
            let waiters = startWaiters.removeValue(forKey: count) ?? []
            for waiter in waiters { waiter.fulfill() }
        }
    }
}

/// Only this small clock crosses the Sendable renderer/test boundary as mutable
/// state; its lock avoids actor hops in the cache's synchronous retry check.
private final class V12ThumbnailClock: @unchecked Sendable {
    private let lock = NSLock()
    private var currentTime: TimeInterval

    init(initialTime: TimeInterval) {
        currentTime = initialTime
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return currentTime
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        currentTime += interval
        lock.unlock()
    }
}
