import AppKit
import Foundation
import XCTest
@testable import MarginCore

/// Exercises user actions against a workspace whose cached owner became unavailable.
/// Direct database edits and the following UI action deliberately have no intervening
/// suspension point: deferred reload notifications must not conceal stale-write bugs.
final class V13StaleWorkspaceMutationTests: XCTestCase {
    private struct Fixture {
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let document: MarginDocument
        let otherDocument: MarginDocument
        let study: StudySet
        let socketPath: String
    }

    @MainActor
    private func withFixture(
        publishesIPCStatus: Bool = false,
        _ body: @MainActor (Fixture) throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v13-stale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let databasePath = directory.appendingPathComponent("fixture.sqlite").path
        let socketPath = directory.appendingPathComponent("fixture.sock").path
        let environment = [
            "AEXUS_HEADLESS_TEST": "1",
            "AEXUS_MARGIN_DB": databasePath,
            "AEXUS_MARGIN_SOCK": socketPath
        ]
        let previousEnvironment = environment.keys.reduce(into: [String: String]()) { values, key in
            if let value = getenv(key) { values[key] = String(cString: value) }
        }
        for (key, value) in environment { setenv(key, value, 1) }
        defer {
            for key in environment.keys {
                if let value = previousEnvironment[key] { setenv(key, value, 1) }
                else { unsetenv(key) }
            }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)

        let database = try MarginDatabase(path: databasePath)
        let document = MarginDocument(
            title: "Active reference", filePath: directory.appendingPathComponent("first.pdf").path,
            pageCount: 8
        )
        let otherDocument = MarginDocument(
            title: "Second reference", filePath: directory.appendingPathComponent("second.pdf").path,
            pageCount: 5
        )
        try database.upsertDocument(document)
        try database.upsertDocument(otherDocument)
        let study = StudySet(
            title: "Live study", documentIDs: [document.id, otherDocument.id],
            activeDocumentID: document.id, splitRatio: 0.54, viewMode: .splitDocAndMindMap
        )
        try database.upsertStudySet(study)
        try database.upsertNode(MindMapNode(studySetID: study.id, parentID: nil, title: "Root"))

        // The internal designated initializer permits the real cache publication path
        // with an isolated database. Never obtain MarginWorkspaceStore.shared here.
        let store: MarginWorkspaceStore
        if publishesIPCStatus {
            store = MarginWorkspaceStore(
                database: database, isDefaultStore: true,
                preferencePersistencePolicy: .synchronous
            )
        } else {
            store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        }
        let fixture = Fixture(
            database: database, store: store, document: document,
            otherDocument: otherDocument, study: study, socketPath: socketPath
        )
        var failure: Error?
        do { try body(fixture) } catch { failure = error }
        do { try await store.flushPendingReaderProgress() }
        catch { if failure == nil { failure = error } }
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        if let failure { throw failure }
    }

    @MainActor
    private func trashStudyInDatabase(_ fixture: Fixture) throws -> StudySet {
        var study = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
        study.isTrashed = true
        try fixture.database.upsertStudySet(study)
        // upsertStudySet stamps updatedAt; compare against the actual persisted
        // baseline, retaining exact date and every content/ownership assertion.
        return try XCTUnwrap(fixture.database.getStudySet(id: study.id))
    }

    @MainActor
    private func trashDocumentInDatabase(_ document: MarginDocument, fixture: Fixture) throws {
        var current = try XCTUnwrap(fixture.database.getDocument(id: document.id))
        current.isTrashed = true
        try fixture.database.upsertDocument(current)
    }

    @MainActor
    private func assertRejectedExcerpt(
        _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line
    ) {
        let previousExcerpts = fixture.database.listExcerpts(studySetID: fixture.study.id)
        let previousNodes = fixture.database.listNodes(studySetID: fixture.study.id)
        let (draft, node) = fixture.store.createExcerpt(
            documentID: fixture.document.id, pageIndex: 2,
            text: "A stale selection must not create persisted records", autoAddNode: true
        )
        XCTAssertNil(node, "Rejected persistence must not report a created mind-map card.", file: file, line: line)
        XCTAssertNil(fixture.database.getExcerpt(id: draft.id), file: file, line: line)
        XCTAssertEqual(
            fixture.database.listExcerpts(studySetID: fixture.study.id), previousExcerpts,
            "A rejected write must retain existing notes without adding orphans.", file: file, line: line
        )
        XCTAssertEqual(
            fixture.database.listNodes(studySetID: fixture.study.id), previousNodes,
            "A rejected write must not add, remove, or rewrite cards.", file: file, line: line
        )
    }

    @MainActor
    func testDeletedStudyRejectsCachedLayoutWrite() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            try fixture.database.deleteStudySetPermanently(id: fixture.study.id)
            fixture.store.updateActiveStudySet {
                $0.viewMode = .mindMapOnly
                $0.splitRatio = 0.73
            }
            XCTAssertNil(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertTrue(fixture.database.listNodes(studySetID: fixture.study.id).isEmpty)
        }
    }

    @MainActor
    func testTrashedStudyRejectsCachedLayoutWriteWithoutUntrashing() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            let trashed = try self.trashStudyInDatabase(fixture)
            fixture.store.updateActiveStudySet {
                $0.viewMode = .mindMapOnly
                $0.splitRatio = 0.73
            }
            XCTAssertEqual(
                fixture.database.getStudySet(id: fixture.study.id), trashed,
                "A stale layout callback must not restore or modify a trashed owner."
            )
        }
    }

    @MainActor
    func testDeletedStudyRejectsCachedMountedTabWrite() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            XCTAssertEqual(fixture.store.activeDocument?.id, fixture.document.id)
            try fixture.database.deleteStudySetPermanently(id: fixture.study.id)
            fixture.store.selectMountedDocument(fixture.otherDocument.id)
            XCTAssertNil(fixture.database.getStudySet(id: fixture.study.id))
        }
    }

    @MainActor
    func testTrashedStudyRejectsCachedMountedTabWriteWithoutUntrashing() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            let trashed = try self.trashStudyInDatabase(fixture)
            fixture.store.selectMountedDocument(fixture.otherDocument.id)
            XCTAssertEqual(
                fixture.database.getStudySet(id: fixture.study.id), trashed,
                "Selecting another cached reference must not restore a trashed study."
            )
        }
    }

    @MainActor
    func testDeletedStudyRejectsExcerptWithoutOrphanRecords() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            try fixture.database.deleteStudySetPermanently(id: fixture.study.id)
            self.assertRejectedExcerpt(fixture)
            XCTAssertNil(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertTrue(fixture.database.listExcerpts(studySetID: fixture.study.id).isEmpty)
            XCTAssertTrue(fixture.database.listNodes(studySetID: fixture.study.id).isEmpty)
        }
    }

    @MainActor
    func testTrashedStudyRejectsExcerptAndPreservesExistingNotes() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            let (existingExcerpt, existingNode) = fixture.store.createExcerpt(
                documentID: fixture.document.id, pageIndex: 1,
                text: "A note that must survive a rejected stale action", autoAddNode: true
            )
            _ = try XCTUnwrap(existingNode)
            XCTAssertTrue(fixture.store.updateExcerptComment(
                excerptID: existingExcerpt.id, comment: "Keep this saved comment"
            ))
            let savedNote = try XCTUnwrap(fixture.database.getExcerpt(id: existingExcerpt.id))
            let trashed = try self.trashStudyInDatabase(fixture)
            XCTAssertFalse(fixture.store.updateExcerptComment(
                excerptID: existingExcerpt.id, comment: "A stale editor must not replace the saved note"
            ))
            XCTAssertEqual(fixture.database.getExcerpt(id: existingExcerpt.id), savedNote)
            self.assertRejectedExcerpt(fixture)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), trashed)
            XCTAssertEqual(fixture.database.getExcerpt(id: existingExcerpt.id), savedNote)
        }
    }

    @MainActor
    func testDeletedSourceDocumentRejectsStudyExcerpt() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            try fixture.database.deleteDocumentPermanently(id: fixture.document.id)
            let survivingStudy = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertFalse(survivingStudy.documentIDs.contains(fixture.document.id))
            self.assertRejectedExcerpt(fixture)
            XCTAssertNil(fixture.database.getDocument(id: fixture.document.id))
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), survivingStudy)
        }
    }

    @MainActor
    func testTrashedSourceDocumentRejectsStudyExcerpt() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            try self.trashDocumentInDatabase(fixture.document, fixture: fixture)
            self.assertRejectedExcerpt(fixture)
            XCTAssertEqual(fixture.database.getDocument(id: fixture.document.id)?.isTrashed, true)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs, fixture.study.documentIDs)
        }
    }

    @MainActor
    func testRemovedSourceMembershipRejectsStudyExcerpt() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            var current = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
            current.documentIDs = [fixture.otherDocument.id]
            current.activeDocumentID = fixture.otherDocument.id
            try fixture.database.upsertStudySet(current)
            let persisted = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertEqual(persisted.documentIDs, [fixture.otherDocument.id])
            XCTAssertEqual(persisted.activeDocumentID, fixture.otherDocument.id)
            self.assertRejectedExcerpt(fixture)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), persisted)
            XCTAssertNotNil(fixture.database.getDocument(id: fixture.document.id))
        }
    }

    @MainActor
    func testTrashingActiveReferenceUnmountsItAndPreservesRestorableAssociation() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openStudySet(fixture.study)
            store.moveDocumentToTrash(fixture.document.id)
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertEqual(store.mountedDocuments.map(\.id), [fixture.otherDocument.id])
            XCTAssertEqual(store.activeDocument?.id, fixture.otherDocument.id)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs, fixture.study.documentIDs)
            XCTAssertEqual(fixture.database.getDocument(id: fixture.document.id)?.isTrashed, true)

            store.moveDocumentToTrash(fixture.document.id, isTrashed: false)
            XCTAssertEqual(Set(store.mountedDocuments.map(\.id)), Set(fixture.study.documentIDs))
            XCTAssertFalse(store.mountedDocuments.contains { $0.isTrashed })
        }
    }

    @MainActor
    func testOpeningStudySkipsTrashedActiveReference() async throws {
        try await withFixture { fixture in
            try self.trashDocumentInDatabase(fixture.document, fixture: fixture)
            // The library cache still contains the live document model here.
            // Opening the study must consult its current persisted availability.
            fixture.store.openStudySet(fixture.study)
            XCTAssertEqual(fixture.store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertEqual(fixture.store.mountedDocuments.map(\.id), [fixture.otherDocument.id])
            XCTAssertEqual(fixture.store.activeDocument?.id, fixture.otherDocument.id)
            XCTAssertTrue(fixture.store.isMindMapVisible)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs, fixture.study.documentIDs)
        }
    }

    @MainActor
    func testReviewReloadUnmountsAllTrashedReferencesWithoutLosingDeck() async throws {
        try await withFixture { fixture in
            fixture.store.openReviewDeck(deckID: fixture.study.id)
            try self.trashDocumentInDatabase(fixture.document, fixture: fixture)
            try self.trashDocumentInDatabase(fixture.otherDocument, fixture: fixture)
            fixture.store.reloadAll()
            XCTAssertEqual(fixture.store.activeRoute, .reviewDeck(deckID: fixture.study.id))
            XCTAssertEqual(fixture.store.activeReviewDeckID, fixture.study.id)
            XCTAssertEqual(fixture.store.activeStudySet?.id, fixture.study.id)
            XCTAssertTrue(fixture.store.mountedDocuments.isEmpty)
            XCTAssertNil(fixture.store.activeDocument)
            XCTAssertEqual(fixture.store.activePageIndex, 0)
            XCTAssertFalse(fixture.store.isMindMapVisible)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs, fixture.study.documentIDs)
        }
    }

    @MainActor
    func testDeletedStudyRejectsDirectNodeCreation() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            let cachedParent = try XCTUnwrap(fixture.store.nodes.first)
            try fixture.database.deleteStudySetPermanently(id: fixture.study.id)
            let created = fixture.store.createNode(
                title: "Do not create an orphan card", parentID: cachedParent.id
            )
            XCTAssertNil(created, "A rejected direct map action must not report a new card.")
            XCTAssertNil(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertTrue(fixture.database.listNodes(studySetID: fixture.study.id).isEmpty)
            XCTAssertNil(fixture.database.getNode(id: cachedParent.id))
        }
    }

    @MainActor
    func testTrashedStudyRejectsDirectNodeCreationWithoutUnfoldingParent() async throws {
        try await withFixture { fixture in
            var parent = try XCTUnwrap(fixture.database.listNodes(studySetID: fixture.study.id).first)
            parent.isCollapsed = true
            try fixture.database.upsertNode(parent)
            fixture.store.openStudySet(fixture.study)
            XCTAssertTrue(fixture.store.nodes.first { $0.id == parent.id }?.isCollapsed == true)
            let trashed = try self.trashStudyInDatabase(fixture)
            let preservedNodes = fixture.database.listNodes(studySetID: fixture.study.id)

            let created = fixture.store.createNode(
                title: "Do not edit a trashed map", parentID: parent.id
            )
            XCTAssertNil(created)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), trashed)
            XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id), preservedNodes)
            XCTAssertEqual(fixture.database.getNode(id: parent.id)?.isCollapsed, true)
        }
    }

    @MainActor
    func testDeletedNodeCannotBeRecreatedByStaleUpdate() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            var staleNode = try XCTUnwrap(fixture.store.nodes.first)
            try fixture.database.deleteNode(id: staleNode.id)
            let owner = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
            let preservedNodes = fixture.database.listNodes(studySetID: fixture.study.id)
            staleNode.title = "A delayed editor save must not resurrect this card"
            staleNode.bodyText = "Unsaved stale content"
            fixture.store.updateNode(staleNode)

            XCTAssertNil(fixture.database.getNode(id: staleNode.id))
            XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id), preservedNodes)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), owner)
        }
    }

    @MainActor
    func testDeletedStudyRejectsStaleNodeUpdate() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            var staleNode = try XCTUnwrap(fixture.store.nodes.first)
            try fixture.database.deleteStudySetPermanently(id: fixture.study.id)
            staleNode.title = "A deleted owner must not receive a card"
            fixture.store.updateNode(staleNode)

            XCTAssertNil(fixture.database.getStudySet(id: fixture.study.id))
            XCTAssertNil(fixture.database.getNode(id: staleNode.id))
            XCTAssertTrue(fixture.database.listNodes(studySetID: fixture.study.id).isEmpty)
        }
    }

    @MainActor
    func testTrashedStudyRejectsStaleNodeUpdateAndPreservesCard() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            var staleNode = try XCTUnwrap(fixture.store.nodes.first)
            let trashed = try self.trashStudyInDatabase(fixture)
            let preservedNodes = fixture.database.listNodes(studySetID: fixture.study.id)
            staleNode.title = "A stale editor must not change the trashed card"
            staleNode.bodyText = "Discarded replacement text"
            fixture.store.updateNode(staleNode)

            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id), trashed)
            XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id), preservedNodes)
        }
    }

    @MainActor
    func testSuccessfulUIExcerptPublishesFreshCachedVisibleNodeCount() async throws {
        try await withFixture(publishesIPCStatus: true) { fixture in
            let store = fixture.store
            store.openStudySet(fixture.study)
            let initialCount = store.visibleMindMapNodes.count
            let before = try XCTUnwrap(MarginIPCStatusCache.shared.snapshot(
                forRequestID: "before-ui-create", socketPath: fixture.socketPath
            ))
            XCTAssertEqual(before.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertEqual(before.visibleNodeCount, initialCount)
            XCTAssertEqual(before.isMindMapVisible, true)

            for offset in 1...2 {
                let (excerpt, node) = store.createExcerpt(
                    documentID: fixture.document.id, pageIndex: offset,
                    text: "Successful UI card \(offset)", autoAddNode: true
                )
                let created = try XCTUnwrap(node)
                XCTAssertNotNil(fixture.database.getExcerpt(id: excerpt.id))
                XCTAssertTrue(store.nodes.contains { $0.id == created.id })
                XCTAssertEqual(store.visibleMindMapNodes.count, initialCount + offset)

                // The socket server answers status from this cache. Calling the store's
                // status handler here would recompute the count and mask this regression.
                let cached = try XCTUnwrap(MarginIPCStatusCache.shared.snapshot(
                    forRequestID: "after-ui-create-\(offset)", socketPath: fixture.socketPath
                ))
                XCTAssertEqual(cached.visibleNodeCount, initialCount + offset)
                XCTAssertEqual(cached.focusedNodeID, created.id)
                XCTAssertEqual(cached.activeRoute, .studySet(studySetID: fixture.study.id))
                XCTAssertEqual(cached.isMindMapVisible, true)
            }

            let directNode = try XCTUnwrap(store.createNode(title: "Direct map creation"))
            XCTAssertTrue(store.nodes.contains { $0.id == directNode.id })
            let afterDirectCreate = try XCTUnwrap(MarginIPCStatusCache.shared.snapshot(
                forRequestID: "after-direct-node", socketPath: fixture.socketPath
            ))
            XCTAssertEqual(afterDirectCreate.visibleNodeCount, initialCount + 3)

            store.openDocument(fixture.document)
            let reader = try XCTUnwrap(MarginIPCStatusCache.shared.snapshot(
                forRequestID: "after-reader-navigation", socketPath: fixture.socketPath
            ))
            XCTAssertEqual(reader.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertEqual(reader.visibleNodeCount, 0)
            XCTAssertEqual(reader.isMindMapVisible, false)
        }
    }
}
