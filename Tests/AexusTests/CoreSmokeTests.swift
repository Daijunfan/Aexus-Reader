import XCTest
@testable import AexusCore
@testable import MindMapEngine
@testable import ReviewEngine

final class CoreSmokeTests: XCTestCase {
    func testSQLiteWALAndFTS5RoundTrip() throws {
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("margin_smoke_\(UUID().uuidString).sqlite").path
        let db = try AexusDatabase(path: tmpPath)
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
        let samplePath = ProcessInfo.processInfo.environment["AEXUS_EXTERNAL_MARGINNOTES_SAMPLE"] ?? ""
        guard !samplePath.isEmpty, FileManager.default.fileExists(atPath: samplePath) else { return }
        let mnSampleURL = URL(fileURLWithPath: samplePath)
        let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mn4_import_\(UUID().uuidString).sqlite").path
        let db = try AexusDatabase(path: tmpPath)
        let importedSS = try AexusNotesArchiveImporter.importMarginNotesFile(from: mnSampleURL, into: db)
        let importedNodes = db.listNodes(studySetID: importedSS.id)
        XCTAssertGreaterThan(importedNodes.count, 20, "Expected .marginnotes sample cards to be imported")
    }
}
