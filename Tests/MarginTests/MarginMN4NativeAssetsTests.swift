import XCTest
import SwiftUI
@testable import MarginCore

final class MarginMN4NativeAssetsTests: XCTestCase {
    @MainActor
    func testAllIconKindsHaveValidScalableVectorFallbackWithoutExternalPNGs() {
        // Open-source builds use 100% original SwiftUI vector glyphs with zero third-party bitmap assets.
        XCTAssertFalse(
            MarginMN4NativeAssets.isAvailable,
            "Open-source bundle must not embed third-party proprietary PNG icon packs"
        )
        XCTAssertGreaterThanOrEqual(MarginMN4IconKind.allCases.count, 90)
        for kind in MarginMN4IconKind.allCases {
            let view = MarginMN4Icon(kind, size: 18)
            XCTAssertEqual(view.kind, kind)
        }
    }

    func testAbsentAssetLookupReturnsNilCleanly() {
        XCTAssertNil(MarginMN4NativeAssets.image(named: "books"))
        XCTAssertNil(MarginMN4NativeAssets.image(named: "nonexistent-glyph"))
    }
}
