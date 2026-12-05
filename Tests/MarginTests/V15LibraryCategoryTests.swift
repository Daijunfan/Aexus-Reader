import XCTest
import Foundation
import AppKit
@testable import MarginCore
@testable import MarginUI
@testable import ReviewEngine

final class V15LibraryCategoryTests: XCTestCase {
    func testEmptyHierarchyPersistsAcrossDatabaseConnections() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Learning", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "  #Empty topic  ", parent: "Learning", in: database)
            let reopened = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
            let categories = try MarginLibraryCategoryCatalog.list(in: reopened)
            XCTAssertEqual(categories.count, 2)
            XCTAssertEqual(categories.first(where: { $0.name == "Empty_topic" })?.parentName, "Learning")
            XCTAssertTrue(database.listDocuments().isEmpty)
            XCTAssertTrue(database.listStudySets().isEmpty)
        }
    }

    func testCycleRejectionAndReparentingPreserveWholeTree() throws {
        try withCategoryDatabase { database, _ in
            _ = try MarginLibraryCategoryCatalog.create(name: "Parent", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Child", parent: "Parent", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Grandchild", parent: "Child", in: database)
            let before = database.getSetting(forKey: MarginLibraryCategoryCatalog.storageKey)
            XCTAssertThrowsError(try MarginLibraryCategoryCatalog.move("Parent", toParent: "Grandchild", in: database))
            XCTAssertEqual(database.getSetting(forKey: MarginLibraryCategoryCatalog.storageKey), before)
            _ = try MarginLibraryCategoryCatalog.move("Child", toParent: nil, in: database)
            let categories = try MarginLibraryCategoryCatalog.list(in: database)
            XCTAssertNil(categories.first(where: { $0.name == "Child" })?.parentName)
            XCTAssertEqual(MarginLibraryCategoryCatalog.descendantNames(of: "Child", in: categories), Set(["Child", "Grandchild"]))
            XCTAssertEqual(MarginLibraryCategoryCatalog.descendantNames(of: "Parent", in: categories), Set(["Parent"]))
        }
    }

    func testRenameUpdatesChildrenAndActiveTrashedStudyAndReviewAssignments() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Old", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Child", parent: "Old", in: database)
            let source = directory.appendingPathComponent("source.md")
            let bytes = Data("# Original document\n".utf8)
            try bytes.write(to: source)
            let document = MarginDocument(id: "doc", title: "Document", filePath: source.path, format: .markdown, tags: ["Old", "untouched"], isTrashed: true)
            try database.upsertDocument(document)
            let studySet = StudySet(id: "study", title: "Study", documentIDs: [document.id], tags: ["Old"])
            try database.upsertStudySet(studySet)
            let card = Flashcard(id: "card", studySetID: studySet.id, frontTitle: "Title", frontPrompt: "Question", backContent: "Answer", tags: ["Old"], reps: 4)
            try database.upsertFlashcard(card)
            _ = try MarginLibraryCategoryCatalog.rename("Old", to: "New", in: database)
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: document.id)).tags), Set(["New", "untouched"]))
            XCTAssertEqual(try XCTUnwrap(database.getStudySet(id: studySet.id)).tags, ["New"])
            let savedCard = try XCTUnwrap(database.listFlashcards(studySetID: studySet.id).first)
            XCTAssertEqual(savedCard.tags, ["New"])
            XCTAssertEqual(savedCard.reps, 4)
            XCTAssertEqual(try MarginLibraryCategoryCatalog.list(in: database).first(where: { $0.name == "Child" })?.parentName, "New")
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }

    func testDeletingParentPromotesChildrenAndPreservesItems() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Root", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Parent", parent: "Root", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Child", parent: "Parent", in: database)
            let document = MarginDocument(id: "doc", title: "Document", filePath: directory.appendingPathComponent("doc.md").path, format: .markdown, tags: ["Parent", "Child", "other"])
            try database.upsertDocument(document)
            let removed = try MarginLibraryCategoryCatalog.delete("Parent", in: database)
            XCTAssertEqual(removed, Set(["Parent"]))
            let categories = try MarginLibraryCategoryCatalog.list(in: database)
            XCTAssertEqual(categories.first(where: { $0.name == "Child" })?.parentName, "Root")
            XCTAssertFalse(categories.contains(where: { $0.name == "Parent" }))
            XCTAssertEqual(Set(try XCTUnwrap(database.getDocument(id: document.id)).tags), Set(["Child", "other"]))
            XCTAssertEqual(database.listDocuments().count, 1)
        }
    }

    func testRecursiveDeletionOnlyRemovesBranchAssignments() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Parent", in: database)
            _ = try MarginLibraryCategoryCatalog.create(name: "Child", parent: "Parent", in: database)
            let document = MarginDocument(id: "doc", title: "Document", filePath: directory.appendingPathComponent("doc.md").path, format: .markdown, tags: ["Parent", "Child", "other"])
            try database.upsertDocument(document)
            XCTAssertEqual(try MarginLibraryCategoryCatalog.delete("Parent", includingChildren: true, in: database), Set(["Parent", "Child"]))
            XCTAssertEqual(try XCTUnwrap(database.getDocument(id: document.id)).tags, ["other"])
            XCTAssertEqual(try MarginLibraryCategoryCatalog.list(in: database).map(\.name), ["other"])
        }
    }

    func testCatalogWriteFailureRollsBackRenamedItemTags() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Original", in: database)
            let document = MarginDocument(id: "doc", title: "Document", filePath: directory.appendingPathComponent("doc.md").path, format: .markdown, tags: ["Original"])
            try database.upsertDocument(document)
            let originalCatalog = database.getSetting(forKey: MarginLibraryCategoryCatalog.storageKey)
            try database.executeRaw("""
                CREATE TRIGGER reject_v15_category_write BEFORE INSERT ON app_kv
                WHEN NEW.key = 'library.category-catalog.v1'
                BEGIN SELECT RAISE(ABORT, 'category catalog write rejected'); END;
                """)
            XCTAssertThrowsError(try MarginLibraryCategoryCatalog.rename("Original", to: "Renamed", in: database))
            XCTAssertEqual(try XCTUnwrap(database.getDocument(id: document.id)).tags, ["Original"])
            XCTAssertEqual(database.getSetting(forKey: MarginLibraryCategoryCatalog.storageKey), originalCatalog)
        }
    }

    func testMalformedCatalogIsNeverSilentlyOverwritten() throws {
        try withCategoryDatabase { database, _ in
            let malformed = "{broken catalog"
            database.setSetting(malformed, forKey: MarginLibraryCategoryCatalog.storageKey)
            XCTAssertThrowsError(try MarginLibraryCategoryCatalog.create(name: "New", in: database))
            XCTAssertEqual(database.getSetting(forKey: MarginLibraryCategoryCatalog.storageKey), malformed)
        }
    }

    func testAllCategoriesRemainReachableBeyondSixteenRows() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.register((1...24).map { "Category-\($0)" }, in: database)
            let otherConnection = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
            _ = try MarginLibraryCategoryCatalog.create(name: "From-other-connection", in: otherConnection)
            _ = try MarginLibraryCategoryCatalog.create(name: "Last", in: database)
            let outline = MarginLibraryCategoryCatalog.outline(try MarginLibraryCategoryCatalog.list(in: database))
            XCTAssertEqual(outline.count, 26)
            XCTAssertEqual(Set(outline.map(\.id)).count, 26)
            XCTAssertTrue(outline.contains(where: { $0.category.name == "From-other-connection" }))
        }
    }

    @MainActor
    func testUncheckingLastNativeAssignmentKeepsEmptyCategory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v15-category-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let database = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
        let scope = MarginDocumentIndexingScope(executionPolicy: .synchronous)
        let store = MarginWorkspaceStore(database: database, indexingScope: scope, preferencePersistencePolicy: .synchronous)
        do {
            let document = MarginDocument(id: "doc", title: "Document", filePath: directory.appendingPathComponent("doc.md").path, format: .markdown, tags: ["Only-assignment"])
            try database.upsertDocument(document)
            try LibraryCategoryAssignmentWriter.apply(["Only-assignment": false], to: .document(document), store: store)
            XCTAssertTrue(try XCTUnwrap(database.getDocument(id: document.id)).tags.isEmpty)
            XCTAssertTrue(try MarginLibraryCategoryCatalog.list(in: database).contains(where: { $0.name == "Only-assignment" }))
            try await store.flushPendingPreferences()
            try await store.flushPendingReaderProgress()
            await scope.closeAndJoin(cancelPending: false)
        } catch {
            await scope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

    func testRenamedAndDeletedCategoryCannotReturnWhenSourceCardsRefresh() throws {
        try withCategoryDatabase { database, directory in
            _ = try MarginLibraryCategoryCatalog.create(name: "Old", in: database)
            let document = MarginDocument(id: "source-doc", title: "Source", filePath: directory.appendingPathComponent("source.md").path, format: .markdown)
            try database.upsertDocument(document)
            let study = StudySet(id: "source-study", title: "Source study", documentIDs: [document.id])
            try database.upsertStudySet(study)
            let excerpt = Excerpt(id: "source-excerpt", studySetID: study.id, documentID: document.id, pageIndex: 0, text: "Source answer", tags: ["Old", "Keep"])
            let standalone = Excerpt(id: "standalone-excerpt", studySetID: "", documentID: document.id, pageIndex: 0, text: "Standalone note", tags: ["Old", "Keep"])
            try database.upsertExcerpt(excerpt)
            try database.upsertExcerpt(standalone)
            let node = MindMapNode(id: "source-node", studySetID: study.id, title: "Source question", bodyText: "Source answer", excerptID: excerpt.id, documentID: document.id, tags: ["Old", "Keep"])
            try database.upsertNode(node)
            let nodeCard = Flashcard(id: "node-card", studySetID: study.id, sourceNodeID: node.id, sourceExcerptID: excerpt.id, frontTitle: "Question", frontPrompt: "Question", backContent: "Answer", tags: ["Old", "Keep"], reps: 7)
            let excerptCard = Flashcard(id: "excerpt-card", studySetID: study.id, sourceExcerptID: excerpt.id, frontTitle: "Question", frontPrompt: "Question", backContent: "Answer", tags: ["Old", "Keep"], reps: 3)
            try database.upsertFlashcard(nodeCard)
            try database.upsertFlashcard(excerptCard)
            let ids: Set<String> = [nodeCard.id, excerptCard.id]

            _ = try MarginLibraryCategoryCatalog.rename("Old", to: "Renamed", in: database)
            let renamedRefresh = try FlashcardDeckGenerator.refreshExistingCards(cardIDs: ids, in: database)
            XCTAssertEqual(renamedRefresh.skippedCount, 0)
            XCTAssertEqual(Set(try XCTUnwrap(database.getNode(id: node.id)).tags), Set(["Renamed", "Keep"]))
            XCTAssertEqual(Set(try XCTUnwrap(database.getExcerpt(id: excerpt.id)).tags), Set(["Renamed", "Keep"]))
            XCTAssertEqual(Set(try XCTUnwrap(database.getExcerpt(id: standalone.id)).tags), Set(["Renamed", "Keep"]))
            for id in ids {
                XCTAssertEqual(Set(try XCTUnwrap(database.getFlashcard(id: id)).tags), Set(["Renamed", "Keep"]))
            }

            _ = try MarginLibraryCategoryCatalog.delete("Renamed", in: database)
            let deletedRefresh = try FlashcardDeckGenerator.refreshExistingCards(cardIDs: ids, in: database)
            XCTAssertEqual(deletedRefresh.skippedCount, 0)
            XCTAssertEqual(try XCTUnwrap(database.getNode(id: node.id)).tags, ["Keep"])
            XCTAssertEqual(try XCTUnwrap(database.getExcerpt(id: excerpt.id)).tags, ["Keep"])
            XCTAssertEqual(try XCTUnwrap(database.getExcerpt(id: standalone.id)).tags, ["Keep"])
            for id in ids { XCTAssertEqual(try XCTUnwrap(database.getFlashcard(id: id)).tags, ["Keep"]) }
            XCTAssertEqual(try XCTUnwrap(database.getFlashcard(id: nodeCard.id)).reps, 7)
            XCTAssertEqual(try XCTUnwrap(database.getFlashcard(id: excerptCard.id)).reps, 3)
            XCTAssertFalse(try MarginLibraryCategoryCatalog.list(in: database).contains { ["Old", "Renamed"].contains($0.name) })
        }
    }

    private func withCategoryDatabase(_ operation: (MarginDatabase, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v15-category-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("workspace.sqlite").path)
        try operation(database, directory)
    }
}
