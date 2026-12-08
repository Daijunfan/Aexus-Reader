import Foundation
import XCTest
import MindMapCore

final class V17M5ClozeProjectionTests: XCTestCase {
    func testContainsSkipsInvalidTokensAndHonorsOuterBoundaries() {
        let cases: [(String, [Int])] = [
            (#"\{{c1::escaped}} {{c2::}}"#, []),
            ("{{c1::outer {{c2::inner}}", []),
            ("{{c1::outer {{c2::inner}}}} {{C3::真}} {{c4::🙂::hint}}", [3, 4]),
            (#"\\{{c5::visible}} {{c6::unfinished"#, [5])
        ]
        for (source, indices) in cases {
            XCTAssertEqual(ClozeMarkupProjection.contains(source), !indices.isEmpty, source)
            XCTAssertEqual(ClozeMarkupProjection.tokens(in: source).map(\.index), indices, source)
        }
    }

    func testUTF16RangesAtTokenAndTextBoundaries() throws {
        let source = "🙂{{c7::猫}}"
        let token = try XCTUnwrap(ClozeMarkupProjection.tokens(in: source).first)
        let end = source.utf16.count
        XCTAssertEqual(token.range, NSRange(location: 2, length: end - 2))
        XCTAssertEqual(ClozeMarkupProjection.restoring(token, in: source), "🙂猫")
        XCTAssertFalse(ClozeMarkupProjection.intersectsToken(NSRange(location: 0, length: 2), in: source))
        XCTAssertFalse(ClozeMarkupProjection.intersectsToken(NSRange(location: 3, length: 0), in: source))
        XCTAssertTrue(ClozeMarkupProjection.intersectsToken(NSRange(location: end - 1, length: 1), in: source))
        XCTAssertFalse(ClozeMarkupProjection.intersectsToken(NSRange(location: end, length: 0), in: source))
        XCTAssertTrue(ClozeMarkupProjection.intersectsToken(NSRange(location: end, length: 1), in: source))
    }

    func testInvalidRangesAreRejectedBeforeAddingLocationAndLength() {
        let source = "{{c1::a}}"
        for range in [
            NSRange(location: 1, length: Int.max),
            NSRange(location: Int.max - 1, length: 4),
            NSRange(location: NSNotFound, length: 0)
        ] {
            let token = ClozeMarkupProjection.Token(range: range, markup: source, index: 1, answer: "a", hint: nil)
            XCTAssertNil(ClozeMarkupProjection.restoring(token, in: source))
            XCTAssertTrue(ClozeMarkupProjection.intersectsToken(range, in: source))
        }
    }
}
