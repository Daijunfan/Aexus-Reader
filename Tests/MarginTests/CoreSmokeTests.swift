import XCTest
@testable import MarginCore
@testable import MindMapEngine
@testable import ReviewEngine

final class CoreSmokeTests: XCTestCase {
    func testSQLiteWALAndFTS5RoundTrip() throws {
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("margin_smoke_\(UUID().uuidString).sqlite").path
        let db = try MarginDatabase(path: tmpPath)
        let ss = StudySet(title: "范畴论与机器学习精读")
        try db.upsertStudySet(ss)
        let root = MindMapNode(
            studySetID: ss.id,
            parentID: nil,
            title: "核心根节点"
        )
        let child = MindMapNode(
            studySetID: ss.id,
            parentID: root.id,
            title: "伴随函子与变分推断",
            bodyText: "重点挖空：{{c1::Adjoint Functor}} 构成自由与遗忘构造的对偶性",
            tags: ["数学", "范畴论"]
        )
        try db.upsertNode(root)
        try db.upsertNode(child)
        let hits = db.searchFTS(query: "伴随函子", studySetID: ss.id)
        XCTAssertFalse(hits.isEmpty)
        let cards = try ReviewEngineServices.generateFlashcards(studySetID: ss.id, database: db)
        XCTAssertEqual(cards.count, 1)
        let (rated, _) = ReviewEngineServices.scheduleReview(card: cards[0], rating: .good, algorithm: .fsrs)
        XCTAssertGreaterThan(rated.stability, 0.5)
    }

    func testImportRealMarginNote4BundleIfPresent() throws {
        let mnSampleURL = URL(fileURLWithPath: "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/引导：你的第一个实验(2026-03-10-21-38-26).marginnotes")
        guard FileManager.default.fileExists(atPath: mnSampleURL.path) else { return }
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mn4_import_\(UUID().uuidString).sqlite").path
        let db = try MarginDatabase(path: tmpPath)
        let importedSS = try MarginNote4Importer.importMarginNotesFile(from: mnSampleURL, into: db)
        let importedNodes = db.listNodes(studySetID: importedSS.id)
        XCTAssertGreaterThan(importedNodes.count, 20, "Expected real MarginNote 4 sample cards to be imported")
    }
}
