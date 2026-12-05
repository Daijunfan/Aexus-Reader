import XCTest
import MarginUI

final class V10SnapshotCatalogTests: XCTestCase {
    func testCatalogIdentifiersAreUniqueAcrossAvailabilityStates() {
        let identifiers = HeadlessSnapshotCatalog.entries.map(\.scene)
        XCTAssertEqual(
            identifiers.count, Set(identifiers).count,
            "A scene must not appear as both renderable and unsupported."
        )
    }

    func testCatalogMatchesRegisteredScenesWithoutUnsupportedOverlap() {
        let entries = HeadlessSnapshotCatalog.entries
        let renderable = Set(entries.filter { $0.availability == "renderable" }.map(\.scene))
        let unsupported = Set(entries.filter { $0.availability == "unsupported" }.map(\.scene))
        let registered = Set(HeadlessSnapshotScene.allCases.map(\.rawValue))

        XCTAssertEqual(renderable, registered)
        XCTAssertTrue(
            renderable.isDisjoint(with: unsupported),
            "Registered scenes must remain selectable by name, not only through --scene all."
        )
        XCTAssertEqual(
            entries.count, renderable.count + unsupported.count,
            "Every catalog entry must have exactly one known availability state."
        )
    }

    func testNativeMenusExposeRealCallSitesWithoutClaimingCapturedThemes() {
        let native = HeadlessSnapshotCatalog.entries.filter { $0.kind == "native-presentation" }
        let requiredFamilies = [
            "reader-toc-context-menu", "reader-bookmark-context-menu", "reader-excerpt-context-menu",
            "review-browser-card-context-menu", "review-card-context-menu", "review-deck-context-menu",
            "card-tag-context-menu", "card-excerpt-context-menu", "card-comment-context-menu"
        ]
        for id in requiredFamilies {
            guard let entry = native.first(where: { $0.scene == id }) else {
                XCTFail("Missing live native context-menu family: \(id)")
                continue
            }
            XCTAssertEqual(entry.availability, "unsupported")
            XCTAssertFalse(entry.presentationSites.isEmpty)
            XCTAssertTrue(entry.themes.isEmpty, "An unrendered native menu has no passed theme captures.")
        }
        XCTAssertTrue(native.allSatisfy { !$0.presentationSites.isEmpty })
    }

}
