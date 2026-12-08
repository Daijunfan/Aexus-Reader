import XCTest
import Foundation
import CoreGraphics
@testable import MindMapCanvas

/// Production viewport-index checks against CoreGraphics, independent of the
/// tree's packing, node capacity or traversal order. Manager executes these.
final class V5SpatialIndexTests: XCTestCase {
    private func normalized(_ rect: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
              rect.minX.isFinite, rect.minY.isFinite,
              rect.maxX.isFinite, rect.maxY.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        return rect.standardized
    }

    private func referenceBounds<Key: Hashable>(_ entries: [(Key, CGRect)]) -> [Key: CGRect] {
        var bounds: [Key: CGRect] = [:]
        for (key, rect) in entries {
            // An invalid later entry must not erase the last valid geometry.
            if let rect = normalized(rect) { bounds[key] = rect }
        }
        return bounds
    }

    private func referenceQuery<Key: Hashable>(_ rect: CGRect, in bounds: [Key: CGRect]) -> Set<Key> {
        guard let rect = normalized(rect), !rect.isEmpty else { return [] }
        var matches = Set<Key>()
        for (key, candidate) in bounds where candidate.intersects(rect) {
            matches.insert(key)
        }
        return matches
    }

    private func assertQueries<Key: Hashable>(_ entries: [(Key, CGRect)], _ queries: [CGRect],
                                             file: StaticString = #filePath, line: UInt = #line) {
        let index = CanvasSpatialIndex<Key>(entries)
        let reference = referenceBounds(entries)
        for (number, query) in queries.enumerated() {
            let expected = referenceQuery(query, in: reference)
            XCTAssertEqual(index.query(query), expected, "Query \(number): \(query)", file: file, line: line)
            XCTAssertEqual(index.query(query), expected, "Repeated query \(number) mutated the index",
                           file: file, line: line)
        }
    }

    func testSixThousandDeterministicRectanglesMatchBruteForceAcrossViewports() {
        // Enough leaves to require several levels with any 8...16 fan-out.
        // Uneven sizes and fractional offsets exercise overlapping tree bounds.
        var entries: [(Int, CGRect)] = []
        entries.reserveCapacity(6_144)
        for key in 0..<6_144 {
            let x = CGFloat(key % 96) * 47 - 2_300 + CGFloat((key * 17) % 11) / 8
            let y = CGFloat(key / 96) * 61 - 1_900 + CGFloat((key * 23) % 17) / 8
            let width = CGFloat(13 + (key * 7) % 211) + 0.25
            let height = CGFloat(9 + (key * 13) % 137) + 0.5
            entries.append((key, CGRect(x: x, y: y, width: width, height: height)))
        }
        var queries = [
            CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000),
            CGRect(x: 100_000, y: 100_000, width: 50, height: 50),
            CGRect(x: -100_000, y: -100_000, width: 50, height: 50),
            CGRect(x: -2_300, y: -1_900, width: 0.125, height: 0.125),
            CGRect(x: -300, y: -2_500, width: 1, height: 5_000)
        ]
        for sample in 0..<160 {
            let x = CGFloat((sample * 977) % 8_003) - 4_000.25
            let y = CGFloat((sample * 613) % 7_001) - 3_500.5
            let width = CGFloat(1 + (sample * 37) % 601) + 0.125
            let height = CGFloat(1 + (sample * 71) % 809) + 0.25
            queries.append(CGRect(x: x, y: y, width: width, height: height))
        }
        assertQueries(entries, queries)

        // Repacking unique keys in the opposite input order must not change hits.
        let reversed = CanvasSpatialIndex<Int>(Array(entries.reversed()))
        let reference = referenceBounds(entries)
        for query in queries {
            XCTAssertEqual(reversed.query(query), referenceQuery(query, in: reference),
                           "Input order changed logical viewport results")
        }
    }

    func testLongHorizontalAndVerticalEdgesMatchBruteForce() {
        var entries: [(Int, CGRect)] = []
        entries.reserveCapacity(3_072)
        for item in 0..<1_536 {
            let offset = CGFloat(item) * 1.75 - 1_300.25
            let horizontalThickness: CGFloat = item.isMultiple(of: 13) ? 0 : 0.25
            let verticalThickness: CGFloat = item.isMultiple(of: 17) ? 0 : 0.125
            entries.append((item * 2, CGRect(x: -1_000_000, y: offset,
                                             width: 2_000_000, height: horizontalThickness)))
            entries.append((item * 2 + 1, CGRect(x: offset, y: -1_000_000,
                                                 width: verticalThickness, height: 2_000_000)))
        }
        var queries = [
            CGRect(x: -0.5, y: -0.5, width: 1, height: 1),
            CGRect(x: 999_999.75, y: -500, width: 0.5, height: 100),
            CGRect(x: -1_000_000.25, y: 100, width: 0.5, height: 100),
            CGRect(x: 100, y: 999_999.75, width: 100, height: 0.5),
            CGRect(x: -500, y: -1_000_000.25, width: 100, height: 0.5),
            CGRect(x: 1_000_001, y: 1_000_001, width: 10, height: 10),
            CGRect(x: -2_000_000, y: -2_000_000, width: 4_000_000, height: 4_000_000)
        ]
        for sample in 0..<48 {
            let coordinate = CGFloat(sample * 53) - 1_400
            queries.append(CGRect(x: coordinate, y: coordinate - 0.125, width: 1.25, height: 3.5))
        }
        assertQueries(entries, queries)
    }

    func testExactContactsAndDegenerateBoundsUseCoreGraphicsIntersection() {
        let degenerate: [(Int, CGRect)] = [
            (0, CGRect(x: 5, y: 2, width: 0, height: 6)),
            (1, CGRect(x: 2, y: 5, width: 6, height: 0)),
            (2, CGRect(x: 5, y: 5, width: 0, height: 0)),
            (3, CGRect(x: 10, y: 0, width: 0, height: 10)),
            (4, CGRect(x: 0, y: 10, width: 10, height: 0)),
            (5, CGRect(x: -10, y: -10, width: 0, height: 0))
        ]
        let edge: CGFloat = 10
        let queries = [
            CGRect(x: 0, y: 0, width: 10, height: 10),
            CGRect(x: 10, y: 2, width: 1, height: 1),
            CGRect(x: 2, y: 10, width: 1, height: 1),
            CGRect(x: 10, y: 10, width: 1, height: 1),
            CGRect(x: -1, y: 2, width: 1, height: 1),
            CGRect(x: 2, y: -1, width: 1, height: 1),
            CGRect(x: 4, y: 4, width: 2, height: 2),
            CGRect(x: edge.nextDown, y: 2, width: edge.ulp * 2, height: 1),
            CGRect(x: edge.nextUp, y: 2, width: edge.ulp * 2, height: 1),
            CGRect(x: -11, y: -11, width: 2, height: 2),
            CGRect(x: 5, y: 0, width: 0, height: 10),
            CGRect(x: 0, y: 5, width: 10, height: 0),
            .zero
        ]
        // Do not assume whether touching/zero-area leaves count as intersects:
        // CoreGraphics is the oracle, including when every leaf is degenerate.
        assertQueries(degenerate, queries)
        assertQueries(degenerate + [
            (100, CGRect(x: 0, y: 0, width: 10, height: 10)),
            (101, CGRect(x: 10, y: 0, width: 10, height: 10)),
            (102, CGRect(x: 0, y: 10, width: 10, height: 10))
        ], queries)
    }

    func testHugeFiniteCoordinatesAndOverflowingAggregateExtent() {
        let far = CGFloat.greatestFiniteMagnitude * 0.75
        let span = CGFloat.greatestFiniteMagnitude / 32
        var entries: [(Int, CGRect)] = [
            (0, CGRect(x: far, y: far, width: span, height: span)),
            (1, CGRect(x: -far, y: -far, width: span, height: span)),
            (2, CGRect(x: far, y: -far, width: span, height: span)),
            (3, CGRect(x: -far, y: far, width: span, height: span))
        ]
        // A bounding box enclosing both extreme signs cannot have finite width;
        // finite leaves must remain discoverable through such internal bounds.
        for item in 0..<640 {
            let x = CGFloat(item % 32) * 97 - 1_600
            let y = CGFloat(item / 32) * 83 - 900
            entries.append((item + 4, CGRect(x: x, y: y, width: 37, height: 29)))
        }
        let queries = [
            CGRect(x: far, y: far, width: span / 2, height: span / 2),
            CGRect(x: -far, y: -far, width: span / 2, height: span / 2),
            CGRect(x: far, y: -far, width: span / 2, height: span / 2),
            CGRect(x: -far, y: far, width: span / 2, height: span / 2),
            CGRect(x: -far, y: -far, width: far, height: far),
            CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000),
            CGRect(x: 1_000_000_000_000, y: -1_000_000_000_000, width: 1_000, height: 1_000)
        ]
        XCTAssertEqual(referenceBounds(entries).count, entries.count,
                       "Extreme-coordinate fixtures must themselves be finite")
        assertQueries(entries, queries)
    }

    func testRepeatedKeysUseLastValidRectangle() {
        let entries: [(String, CGRect)] = [
            ("moves", CGRect(x: 0, y: 0, width: 10, height: 10)),
            ("keeps-valid", CGRect(x: -100, y: -100, width: 10, height: 10)),
            ("degenerate-wins", CGRect(x: 100, y: 100, width: 10, height: 10)),
            ("invalid-first", .null),
            ("moves", CGRect(x: 10_000, y: 10_000, width: 10, height: 10)),
            ("keeps-valid", CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)),
            ("degenerate-wins", CGRect(x: 200, y: 200, width: 0, height: 10)),
            ("invalid-first", CGRect(x: -10_000, y: -10_000, width: 20, height: 20)),
            ("moves", .infinite),
            ("keeps-valid", .null)
        ]
        let queries = [
            CGRect(x: -1, y: -1, width: 12, height: 12),
            CGRect(x: 9_999, y: 9_999, width: 12, height: 12),
            CGRect(x: -101, y: -101, width: 12, height: 12),
            CGRect(x: 99, y: 99, width: 12, height: 12),
            CGRect(x: 199, y: 199, width: 2, height: 12),
            CGRect(x: -10_001, y: -10_001, width: 22, height: 22),
            CGRect(x: -20_000, y: -20_000, width: 40_000, height: 40_000)
        ]
        assertQueries(entries, queries)
    }

    func testEmptyIndexAndMalformedEntriesOrQueries() {
        let overflow = CGFloat.greatestFiniteMagnitude * 0.75
        let malformed: [CGRect] = [
            .null, .infinite,
            CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: CGFloat.nan, width: 1, height: 1),
            CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1),
            CGRect(x: 0, y: -CGFloat.infinity, width: 1, height: 1),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 1),
            CGRect(x: 0, y: 0, width: 1, height: CGFloat.nan),
            CGRect(x: overflow, y: 0, width: overflow, height: 1),
            CGRect(x: 0, y: overflow, width: 1, height: overflow)
        ]
        let ordinary = CGRect(x: -10, y: -10, width: 20, height: 20)
        let queries = [ordinary, .zero,
                       CGRect(x: 0, y: 0, width: 0, height: 20),
                       CGRect(x: 0, y: 0, width: 20, height: 0)] + malformed
        assertQueries([(Int, CGRect)](), queries)

        let invalidEntries = malformed.enumerated().map { ($0.offset, $0.element) }
        XCTAssertTrue(referenceBounds(invalidEntries).isEmpty,
                      "Malformed fixtures should fail the finite-bounds contract")
        assertQueries(invalidEntries, queries)
        assertQueries(invalidEntries + [(100, ordinary)], queries)
    }

    func testNegativeDimensionsPreserveStandardizedGeometry() {
        let entries: [(Int, CGRect)] = [
            (0, CGRect(x: -20, y: -30, width: 10, height: 15)),
            (1, CGRect(x: 30, y: 40, width: -10, height: 20)),
            (2, CGRect(x: 40, y: 30, width: 20, height: -10)),
            (3, CGRect(x: -10, y: -20, width: -30, height: -40))
        ]
        let queries = [
            CGRect(x: -100, y: -100, width: 200, height: 200),
            CGRect(x: 21, y: 41, width: 1, height: 1),
            CGRect(x: 41, y: 21, width: 1, height: 1),
            CGRect(x: -39, y: -59, width: 1, height: 1),
            CGRect(x: 100, y: 100, width: 1, height: 1)
        ]
        assertQueries(entries, queries)
    }

    func testCoincidentRectanglesKeepDistinctKeys() {
        let bounds = CGRect(x: -3.5, y: 7.25, width: 50, height: 30)
        let entries = (0..<513).map { ($0, bounds) }
        assertQueries(entries, [
            CGRect(x: 0, y: 10, width: 1, height: 1),
            CGRect(x: -3.5, y: 7.25, width: 50, height: 30),
            CGRect(x: 100, y: 100, width: 1, height: 1)
        ])
    }
}
