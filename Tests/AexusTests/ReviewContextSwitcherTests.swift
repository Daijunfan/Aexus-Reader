import XCTest
@testable import AexusCore
@testable import ReviewEngine

final class ReviewContextSwitcherTests: XCTestCase {
    func testUnifiedContextTabsHaveConsistentStageLabelsAndDrawerTitles() {
        XCTAssertEqual(
            ReviewRightDrawerTab.allCases.map(\.compactTitle),
            ["卡片", "脑图", "文档", "双栏"]
        )
        XCTAssertEqual(
            ReviewRightDrawerTab.allCases.map(\.title),
            ["原卡片", "脑图位置", "原文对照", "脑图与原文"]
        )
        XCTAssertEqual(
            ReviewRightDrawerTab.allCases.map(\.readerIconKind),
            [.libraryReview, .mindMapTree, .libraryDocuments, .splitTopDocBottomMap]
        )
    }
}
