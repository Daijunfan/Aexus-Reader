import Foundation
import XCTest
@testable import MarginCore

/// Public persistence contracts. All fixtures live in a unique temporary directory.
/// This suite deliberately avoids app activation, live user databases and timing assertions.
final class V10DatabaseRegressionTests: XCTestCase {
    private enum ProbeFailure: Error {
        case deliberate
    }

    private func withDatabase(_ body: (MarginDatabase) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
            try withExtendedLifetime(database) {
                try body(database)
            }
        }
    }

    func testNestedRollbackPreservesOuterTransactionAndAllowsFurtherWrites() throws {
        try withDatabase { database in
            let first = StudySet(title: "outer-before")
            let discarded = StudySet(title: "inner-discarded")
            let last = StudySet(title: "outer-after")

            try database.inTransaction {
                try database.upsertStudySet(first)
                XCTAssertThrowsError(try database.inTransaction {
                    try database.upsertStudySet(discarded)
                    throw ProbeFailure.deliberate
                }) { error in
                    XCTAssertTrue(error is ProbeFailure, "The inner body must run before its deliberate rollback.")
                }
                XCTAssertEqual(database.getStudySet(id: first.id)?.title, first.title)
                XCTAssertNil(database.getStudySet(id: discarded.id))
                try database.upsertStudySet(last)
            }

            // A second connection proves that the outer changes were committed.
            let observer = try MarginDatabase(path: database.databasePath)
            XCTAssertEqual(observer.getStudySet(id: first.id)?.title, first.title)
            XCTAssertEqual(observer.getStudySet(id: last.id)?.title, last.title)
            XCTAssertNil(observer.getStudySet(id: discarded.id))
        }
    }

    func testOuterRollbackIncludesSuccessfulNestedTransaction() throws {
        try withDatabase { database in
            let outer = StudySet(title: "outer-discarded")
            let nested = StudySet(title: "inner-discarded-by-outer")
            let recovery = StudySet(title: "next-transaction")

            XCTAssertThrowsError(try database.inTransaction {
                try database.upsertStudySet(outer)
                try database.inTransaction {
                    try database.upsertStudySet(nested)
                }
                throw ProbeFailure.deliberate
            }) { error in
                XCTAssertTrue(error is ProbeFailure, "Nested transactions must complete before the outer rollback.")
            }

            XCTAssertNil(database.getStudySet(id: outer.id))
            XCTAssertNil(database.getStudySet(id: nested.id))
            try database.inTransaction {
                try database.upsertStudySet(recovery)
            }
            let observer = try MarginDatabase(path: database.databasePath)
            XCTAssertNil(observer.getStudySet(id: outer.id))
            XCTAssertNil(observer.getStudySet(id: nested.id))
            XCTAssertEqual(observer.getStudySet(id: recovery.id)?.title, recovery.title)
        }
    }

    func testIndexFailureRollsBackBothNodeUpdateAndNodeInsertion() throws {
        try withDatabase { database in
            let study = StudySet(title: "atomic-index-fixture")
            try database.upsertStudySet(study)
            let original = MindMapNode(
                studySetID: study.id,
                parentID: nil,
                title: "original-title",
                bodyText: "original-body"
            )
            try database.upsertNode(original)

            // Controlled fault injection in this test's disposable database.
            // A successful entity write must never survive a failed index write.
            try database.executeRaw("DROP TABLE margin_fts;")

            var edited = original
            edited.title = "must-not-persist"
            edited.bodyText = "must-not-persist"
            XCTAssertThrowsError(try database.upsertNode(edited))
            let persisted = database.getNode(id: original.id)
            XCTAssertEqual(persisted?.title, original.title)
            XCTAssertEqual(persisted?.bodyText, original.bodyText)

            let inserted = MindMapNode(
                studySetID: study.id,
                parentID: nil,
                title: "failed-insertion"
            )
            XCTAssertThrowsError(try database.upsertNode(inserted))
            XCTAssertNil(database.getNode(id: inserted.id))
        }
    }

    func testSearchTracksNodeReplacementAndDeletion() throws {
        try withDatabase { database in
            let study = StudySet(title: "search-update-fixture")
            try database.upsertStudySet(study)
            var node = MindMapNode(
                studySetID: study.id,
                parentID: nil,
                title: "vtenobsoletelexeme",
                bodyText: "vtenoldbody"
            )
            try database.upsertNode(node)
            XCTAssertEqual(
                Set(database.searchFTS(query: "vtenobsoletelexeme", studySetID: study.id).map(\.entityID)),
                [node.id]
            )

            node.title = "vtenreplacementlexeme"
            node.bodyText = "vtennewbody"
            try database.upsertNode(node)
            XCTAssertFalse(database.searchFTS(query: "vtenobsoletelexeme", studySetID: study.id).contains { $0.entityID == node.id })
            let replacementHits = database.searchFTS(query: "vtenreplacementlexeme", studySetID: study.id)
                .filter { $0.entityID == node.id }
            XCTAssertEqual(replacementHits.count, 1)

            try database.deleteNode(id: node.id)
            XCTAssertNil(database.getNode(id: node.id))
            XCTAssertFalse(database.searchFTS(query: "vtenreplacementlexeme", studySetID: study.id).contains { $0.entityID == node.id })
        }
    }

    func testSearchTreatsSQLWildcardCharactersAsLiteralText() throws {
        try withDatabase { database in
            let study = StudySet(title: "literal-search-fixture")
            try database.upsertStudySet(study)
            let percent = MindMapNode(studySetID: study.id, parentID: nil, title: "literal%marker")
            let underscore = MindMapNode(studySetID: study.id, parentID: nil, title: "literal_marker")
            let slash = MindMapNode(studySetID: study.id, parentID: nil, title: "literal\\marker")
            let plain = MindMapNode(studySetID: study.id, parentID: nil, title: "ordinary marker")
            try database.inTransaction {
                for node in [percent, underscore, slash, plain] {
                    try database.upsertNode(node)
                }
            }

            for (query, expectedID) in [("%", percent.id), ("_", underscore.id), ("\\", slash.id)] {
                let hits = database.searchFTS(query: query, studySetID: study.id, kinds: [.mindMapNode])
                XCTAssertEqual(Set(hits.map(\.entityID)), [expectedID], "Search must match the literal character \(query).")
            }
        }
    }

    func testRepeatedQueriesKeepIDsAndOptionalFiltersIndependent() throws {
        try withDatabase { database in
            let studyA = StudySet(title: "query-fixture-a")
            let studyB = StudySet(title: "query-fixture-b")
            try database.upsertStudySet(studyA)
            try database.upsertStudySet(studyB)
            let nodeA = MindMapNode(studySetID: studyA.id, parentID: nil, title: "vtenbindingprobe")
            let nodeB = MindMapNode(studySetID: studyB.id, parentID: nil, title: "vtenbindingprobe")
            try database.upsertNode(nodeA)
            try database.upsertNode(nodeB)
            database.setSetting("alpha", forKey: "v10-a")
            database.setSetting("beta", forKey: "v10-b")

            for _ in 0..<8 {
                XCTAssertEqual(database.getNode(id: nodeA.id)?.studySetID, studyA.id)
                XCTAssertNil(database.getNode(id: "missing-node"))
                XCTAssertEqual(database.getNode(id: nodeB.id)?.studySetID, studyB.id)
                XCTAssertEqual(Set(database.listNodes(studySetID: studyA.id).map(\.id)), [nodeA.id])
                XCTAssertTrue(database.listNodes(studySetID: "missing-study").isEmpty)
                XCTAssertEqual(Set(database.listNodes(studySetID: studyB.id).map(\.id)), [nodeB.id])

                XCTAssertEqual(
                    Set(database.searchFTS(query: "vtenbindingprobe", studySetID: studyA.id, kinds: [.mindMapNode]).map(\.entityID)),
                    [nodeA.id]
                )
                XCTAssertEqual(
                    Set(database.searchFTS(query: "vtenbindingprobe", studySetID: studyB.id).map(\.entityID)),
                    [nodeB.id]
                )
                XCTAssertTrue(database.searchFTS(query: "vtenbindingprobe", studySetID: "missing-study").isEmpty)
                XCTAssertEqual(
                    Set(database.searchFTS(query: "vtenbindingprobe").map(\.entityID)),
                    [nodeA.id, nodeB.id]
                )
                XCTAssertEqual(database.getSetting(forKey: "v10-a"), "alpha")
                XCTAssertNil(database.getSetting(forKey: "missing-setting"))
                XCTAssertEqual(database.getSetting(forKey: "v10-b"), "beta")
            }

            // The same write path must clear a formerly non-nil relationship.
            let parent = MindMapNode(studySetID: studyB.id, parentID: nil, title: "binding-parent")
            try database.upsertNode(parent)
            var moved = nodeB
            moved.parentID = parent.id
            try database.upsertNode(moved)
            XCTAssertEqual(database.getNode(id: moved.id)?.parentID, parent.id)
            moved.parentID = nil
            try database.upsertNode(moved)
            XCTAssertNil(database.getNode(id: moved.id)?.parentID)
        }
    }
}
