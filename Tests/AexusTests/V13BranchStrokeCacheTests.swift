import XCTest
import CoreGraphics
@testable import MindMapEngine

@MainActor
final class V13BranchStrokeCacheTests: XCTestCase {
    private func connector(_ id: String, endY: CGFloat = 180) -> MindMapRoutedConnector {
        MindMapRoutedConnector(id: id, parentID: "p", childID: id,
            start: CGPoint(x: 0, y: 0), control1: CGPoint(x: 80, y: 0),
            control2: CGPoint(x: 80, y: endY), end: CGPoint(x: 160, y: endY),
            colorIndex: 0, depth: 1, lineWidth: 2, kind: .cubicBezier)
    }

    func testWarmCameraDrawReusesStrokeAndGeometryChangeInvalidates() {
        let cache = MindMapBranchStrokeCache()
        let first = cache.path(for: connector("a"), highlighted: false)
        let again = cache.path(for: connector("a"), highlighted: false)
        XCTAssertTrue(first === again)
        XCTAssertEqual(cache.generationCount, 1)
        let changed = cache.path(for: connector("a", endY: 360), highlighted: false)
        XCTAssertGreaterThan(changed.boundingBoxOfPath.maxY, first.boundingBoxOfPath.maxY)
        XCTAssertEqual(cache.generationCount, 2)
        XCTAssertEqual(cache.count, 1)
    }

    func testHighlightWidthHasIndependentGeometryAndLRUEvictsOldest() {
        let cache = MindMapBranchStrokeCache(maxCount: 2)
        let regular = cache.path(for: connector("a"), highlighted: false)
        let highlighted = cache.path(for: connector("a"), highlighted: true)
        XCTAssertGreaterThan(highlighted.boundingBoxOfPath.width, regular.boundingBoxOfPath.width)
        _ = cache.path(for: connector("a"), highlighted: false)
        _ = cache.path(for: connector("b"), highlighted: false)
        XCTAssertEqual(cache.count, 2)
        let generation = cache.generationCount
        _ = cache.path(for: connector("a"), highlighted: false)
        XCTAssertEqual(cache.generationCount, generation)
        _ = cache.path(for: connector("a"), highlighted: true)
        XCTAssertEqual(cache.generationCount, generation + 1)
    }

    func testByteBudgetAndClearReleaseRetainedPaths() {
        let cache = MindMapBranchStrokeCache(maxByteCost: 8_192, maxCount: 100)
        for i in 0..<100 {
            _ = cache.path(for: connector(String(i), endY: CGFloat(i * 10)), highlighted: false)
            XCTAssertLessThanOrEqual(cache.byteCost, 8_192)
        }
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.byteCost, 0)
        let disabled = MindMapBranchStrokeCache(maxByteCost: 0)
        XCTAssertFalse(disabled.path(for: connector("x"), highlighted: false).isEmpty)
        XCTAssertEqual(disabled.count, 0)
    }
}
