import XCTest
import SwiftUI
@testable import AexusCore

final class ReaderNativeAssetsTests: XCTestCase {
    @MainActor
    func testAllIconKindsHaveValidScalableVectorFallbackWithoutExternalPNGs() {
        // Open-source builds use 100% original SwiftUI vector glyphs with zero third-party bitmap assets.
        XCTAssertFalse(
            ReaderNativeAssets.isAvailable,
            "Open-source bundle must not embed third-party proprietary PNG icon packs"
        )
        XCTAssertGreaterThanOrEqual(ReaderIconKind.allCases.count, 90)
        for kind in ReaderIconKind.allCases {
            let view = ReaderIcon(kind, size: 18)
            XCTAssertEqual(view.kind, kind)
        }
    }

    func testAbsentAssetLookupReturnsNilCleanly() {
        XCTAssertNil(ReaderNativeAssets.image(named: "books"))
        XCTAssertNil(ReaderNativeAssets.image(named: "nonexistent-glyph"))
    }
}
