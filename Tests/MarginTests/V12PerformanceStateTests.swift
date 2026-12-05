import Combine
import Foundation
import XCTest
@testable import MarginCore

/// Exercises the production progress path with isolated databases and explicit flush barriers.
/// No sleeps, renderer startup or run-loop timing assumptions are needed.
@MainActor
final class V12PerformanceStateTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var retainedStore: MarginWorkspaceStore?

    private let primaryID = "v12-progress-primary"
    private let secondaryID = "v12-progress-secondary"
    private let studySetID = "v12-progress-study"
    private let originalOpenedAt = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v12-progress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)

        // Only persisted metadata is needed; no PDF view or native app is constructed.
        for id in [primaryID, secondaryID] {
            let document = MarginDocument(
                id: id,
                title: id,
                filePath: directory.appendingPathComponent("\(id).pdf").path,
                format: .pdf,
                pageCount: 64,
                currentPage: 0,
                readingProgress: 1.0 / 64.0,
                tags: ["fixture"],
                bookmarks: [1],
                lastOpenedAt: originalOpenedAt
            )
            try database.upsertDocument(document)
        }
        try database.upsertStudySet(StudySet(
            id: studySetID,
            title: "Reading progress fixture",
            documentIDs: [primaryID, secondaryID],
            activeDocumentID: primaryID
        ))
    }

    override func tearDown() async throws {
        var flushFailure: Error?
        if let store = retainedStore {
            do { try await store.flushPendingReaderProgress() }
            catch { flushFailure = error }
            do { try await store.flushPendingPreferences() }
            catch { if flushFailure == nil { flushFailure = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        retainedStore = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
        if let flushFailure { throw flushFailure }
    }

    private func makeStore() throws -> MarginWorkspaceStore {
        let store = MarginWorkspaceStore(database: database)
        retainedStore = store
        store.openStudySet(try XCTUnwrap(database.getStudySet(id: studySetID)))
        return store
    }

    func testPassiveProgressCoalescesAndDuplicatePagesDoNotPublish() async throws {
        let store = try makeStore()
        let revision = store.contentMutationRevision
        var publications = 0
        let observation = store.objectWillChange.sink { _ in publications += 1 }
        defer { observation.cancel() }

        for _ in 0..<100 {
            store.recordReaderProgress(documentID: primaryID, pageIndex: 0)
        }
        XCTAssertEqual(publications, 0, "Repeated visible-page notifications must not invalidate the workspace")
        XCTAssertEqual(store.readerProgressDiagnostics.acceptedEvents, 0)
        XCTAssertEqual(store.readerProgressDiagnostics.duplicateEvents, 100)

        // This entire burst stays on the main actor until the explicit flush below.
        for page in 1...24 {
            store.recordReaderProgress(documentID: primaryID, pageIndex: page)
        }
        let publicationsBeforeDuplicates = publications
        for _ in 0..<64 {
            store.recordReaderProgress(documentID: primaryID, pageIndex: 24)
        }
        XCTAssertEqual(publications, publicationsBeforeDuplicates)
        XCTAssertEqual(store.readerProgressDiagnostics.acceptedEvents, 24)
        XCTAssertEqual(store.readerProgressDiagnostics.duplicateEvents, 164)
        XCTAssertEqual(store.readerProgressDiagnostics.pendingDocuments, 1)
        XCTAssertEqual(store.readerProgressDiagnostics.completedBatches, 0)
        XCTAssertEqual(store.activePageIndex, 24)
        XCTAssertEqual(store.readerPageIndex(for: primaryID), 24)
        XCTAssertEqual(database.getDocument(id: primaryID)?.currentPage, 0)
        XCTAssertEqual(store.contentMutationRevision, revision)

        try await store.flushPendingReaderProgress()

        let persisted = try XCTUnwrap(database.getDocument(id: primaryID))
        XCTAssertEqual(persisted.currentPage, 24)
        XCTAssertEqual(persisted.readingProgress, 25.0 / 64.0, accuracy: 0.000001)
        XCTAssertEqual(store.activeDocument?.currentPage, 24)
        XCTAssertEqual(store.readerProgressDiagnostics.completedBatches, 1)
        XCTAssertEqual(store.readerProgressDiagnostics.pendingDocuments, 0)
        XCTAssertEqual(store.contentMutationRevision, revision, "Scrolling must not become a content edit")
    }

    func testPendingProgressSurvivesMetadataEditsAndSynchronousReload() async throws {
        let store = try makeStore()
        store.recordReaderProgress(documentID: primaryID, pageIndex: 11)

        let writer = try MarginDatabase(path: database.databasePath)
        var edited = try XCTUnwrap(writer.getDocument(id: primaryID))
        edited.title = "Renamed while scrolling"
        edited.tags = ["updated", "preserve"]
        edited.bookmarks = [3, 8, 21]
        edited.smartCropEnabled = true
        edited.isPinned = true
        // The time is deliberately newer than the queued event: event ordering uses tokens.
        edited.lastOpenedAt = Date(timeIntervalSince1970: 4_000_000_000)
        try writer.upsertDocument(edited)
        let metadata = try XCTUnwrap(writer.getDocument(id: primaryID))

        store.reloadAll()
        XCTAssertEqual(store.activePageIndex, 11)
        XCTAssertEqual(store.readerPageIndex(for: primaryID), 11)
        XCTAssertEqual(store.activeDocument?.currentPage, 11)
        XCTAssertEqual(store.activeDocument?.title, metadata.title)
        XCTAssertEqual(store.activeDocument?.bookmarks, metadata.bookmarks)
        XCTAssertEqual(store.mountedDocuments.first(where: { $0.id == primaryID })?.currentPage, 11)
        XCTAssertEqual(writer.getDocument(id: primaryID)?.currentPage, 0, "Reload must overlay pending state without forcing disk writes")
        let revisionAfterReload = store.contentMutationRevision

        try await store.flushPendingReaderProgress()

        var expected = metadata
        expected.currentPage = 11
        expected.readingProgress = 12.0 / 64.0
        let persisted = try XCTUnwrap(writer.getDocument(id: primaryID))
        XCTAssertEqual(persisted, expected, "Only reading fields may change; all concurrent metadata must survive")
        XCTAssertEqual(store.activeDocument?.bookmarks, metadata.bookmarks)
        XCTAssertEqual(store.contentMutationRevision, revisionAfterReload)
    }

    func testExplicitNavigationSupersedesPendingProgressAndSecondaryStaysIndependent() async throws {
        let store = try makeStore()
        let revision = store.contentMutationRevision
        store.recordReaderProgress(documentID: primaryID, pageIndex: 9)
        let primaryBeforeSecondary = store.activeDocument

        store.recordReaderProgress(documentID: secondaryID, pageIndex: 7)
        XCTAssertEqual(store.activeDocument, primaryBeforeSecondary)
        XCTAssertEqual(store.activePageIndex, 9)
        XCTAssertEqual(store.readerPageIndex(for: secondaryID), 7)
        XCTAssertEqual(store.mountedDocuments.first(where: { $0.id == secondaryID })?.currentPage, 7)

        // This synchronous navigation must invalidate the older queued primary page 9.
        store.updateDocumentProgress(documentID: primaryID, pageIndex: 3)
        XCTAssertEqual(database.getDocument(id: primaryID)?.currentPage, 3)
        XCTAssertEqual(store.activeDocument?.currentPage, 3)
        XCTAssertEqual(store.activePageIndex, 3)
        XCTAssertEqual(store.readerProgressDiagnostics.pendingDocuments, 1)

        try await store.flushPendingReaderProgress()

        XCTAssertEqual(database.getDocument(id: primaryID)?.currentPage, 3)
        XCTAssertEqual(database.getDocument(id: secondaryID)?.currentPage, 7)
        XCTAssertEqual(store.activeDocument?.id, primaryID)
        XCTAssertEqual(store.activeDocument?.currentPage, 3)
        XCTAssertEqual(store.activePageIndex, 3)
        XCTAssertEqual(store.readerProgressDiagnostics.pendingDocuments, 0)
        XCTAssertEqual(store.contentMutationRevision, revision)
    }

    func testCommitGateRejectsOldSamplesAndFinishingOldWorkKeepsNewTokens() throws {
        let gate = MarginReaderProgressCommitGate()
        let old = MarginReaderProgressSample(documentID: primaryID, pageIndex: 17)
        let latest = MarginReaderProgressSample(documentID: primaryID, pageIndex: 4)
        let other = MarginReaderProgressSample(documentID: secondaryID, pageIndex: 6)
        gate.register(old)
        gate.register(other)
        gate.register(latest)

        let before = try XCTUnwrap(database.getDocument(id: primaryID))
        let rejected = try database.updateDocumentReadingProgress(
            documentID: primaryID,
            pageIndex: old.pageIndex,
            lastOpenedAt: old.recordedAt,
            ifCurrent: { gate.isCurrent(old) }
        )
        XCTAssertNil(rejected)
        XCTAssertEqual(database.getDocument(id: primaryID), before)

        gate.finish(old)
        XCTAssertTrue(gate.isCurrent(latest), "Completion of superseded work must not erase the new token")
        XCTAssertTrue(gate.isCurrent(other), "Documents have independent commit tokens")
        let saved = try XCTUnwrap(try database.updateDocumentReadingProgress(
            documentID: primaryID,
            pageIndex: latest.pageIndex,
            lastOpenedAt: latest.recordedAt,
            ifCurrent: { gate.isCurrent(latest) }
        ))
        XCTAssertEqual(saved.currentPage, 4)
        gate.finish(latest)
        XCTAssertFalse(gate.isCurrent(latest))
        XCTAssertTrue(gate.isCurrent(other))
        gate.finish(other)
        XCTAssertFalse(gate.isCurrent(other))
    }

    func testNarrowDatabasePatchPreservesContentAndNeverRecreatesDeletedRows() throws {
        try database.upsertDocumentPageText(
            documentID: primaryID,
            documentTitle: "Independent index title",
            pageIndex: 2,
            rawText: "V12ProgressSentinel searchable content"
        )
        let indexedBefore = stableIndexedHits()
        XCTAssertEqual(indexedBefore.count, 1)
        let before = try XCTUnwrap(database.getDocument(id: primaryID))
        try database.executeRaw("""
        CREATE TRIGGER v12_reject_content_timestamp_update BEFORE UPDATE OF updated_at ON documents
        BEGIN SELECT RAISE(ABORT, 'progress must not change content updated_at'); END;
        CREATE TRIGGER v12_reject_document_replacement BEFORE INSERT ON documents
        BEGIN SELECT RAISE(ABORT, 'progress must not replace or create documents'); END;
        """)

        let firstOpenedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try XCTUnwrap(try database.updateDocumentReadingProgress(
            documentID: primaryID, pageIndex: Int.max, lastOpenedAt: firstOpenedAt
        ))
        var expected = before
        expected.currentPage = 63
        expected.readingProgress = 1
        expected.lastOpenedAt = firstOpenedAt
        XCTAssertEqual(first, expected)
        XCTAssertEqual(database.getDocument(id: primaryID), expected)

        // A coalesced excursion back to the persisted page must still save its newer read time.
        let laterOpenedAt = Date(timeIntervalSince1970: 1_800_000_010)
        let revisited = try XCTUnwrap(try database.updateDocumentReadingProgress(
            documentID: primaryID, pageIndex: 63, lastOpenedAt: laterOpenedAt
        ))
        expected.lastOpenedAt = laterOpenedAt
        XCTAssertEqual(revisited, expected)
        XCTAssertEqual(database.getDocument(id: primaryID), expected)
        XCTAssertEqual(stableIndexedHits(), indexedBefore, "Reading progress must preserve the searchable index")

        try database.executeRaw("""
        CREATE TRIGGER v12_reject_duplicate_progress_update BEFORE UPDATE OF payload_json ON documents
        BEGIN SELECT RAISE(ABORT, 'identical progress must not write'); END;
        """)
        let unchanged = try database.updateDocumentReadingProgress(
            documentID: primaryID, pageIndex: 63, lastOpenedAt: laterOpenedAt
        )
        XCTAssertEqual(unchanged, expected)
        XCTAssertNil(try database.updateDocumentReadingProgress(
            documentID: primaryID, pageIndex: 5, ifCurrent: { false }
        ))
        XCTAssertEqual(database.getDocument(id: primaryID), expected)
        XCTAssertNil(try database.updateDocumentReadingProgress(documentID: "missing", pageIndex: 1))
        XCTAssertNil(database.getDocument(id: "missing"))

        try database.deleteDocumentPermanently(id: primaryID)
        XCTAssertNil(try database.updateDocumentReadingProgress(documentID: primaryID, pageIndex: 8))
        XCTAssertNil(database.getDocument(id: primaryID))
    }

    func testStaleMetadataCopyKeepsNewerPersistedProgress() throws {
        var stale = try XCTUnwrap(database.getDocument(id: primaryID))
        let readingTime = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try database.updateDocumentReadingProgress(
            documentID: primaryID, pageIndex: 13, lastOpenedAt: readingTime
        )
        stale.title = "New title from an earlier metadata snapshot"
        stale.tags = ["new-tag"]
        stale.bookmarks = [2, 13]
        try database.upsertDocument(stale)

        let merged = try XCTUnwrap(database.getDocument(id: primaryID))
        XCTAssertEqual(merged.title, stale.title)
        XCTAssertEqual(merged.tags, stale.tags)
        XCTAssertEqual(merged.bookmarks, stale.bookmarks)
        XCTAssertEqual(merged.currentPage, 13)
        XCTAssertEqual(merged.readingProgress, 14.0 / 64.0, accuracy: 0.000001)
        XCTAssertEqual(merged.lastOpenedAt, readingTime)

        // Fresh explicit reading intent can still replace the previous position.
        var explicit = merged
        explicit.currentPage = 2
        explicit.readingProgress = 3.0 / 64.0
        explicit.lastOpenedAt = Date(timeIntervalSince1970: 1_800_000_020)
        try database.upsertDocument(explicit)
        let latest = try XCTUnwrap(database.getDocument(id: primaryID))
        XCTAssertEqual(latest.currentPage, 2)
        XCTAssertEqual(latest.readingProgress, 3.0 / 64.0, accuracy: 0.000001)
        XCTAssertEqual(latest.lastOpenedAt, explicit.lastOpenedAt)
    }

    func testProgressClampsCorruptAndExtremePageCountsWithoutOverflow() throws {
        var corrupt = try XCTUnwrap(database.getDocument(id: primaryID))
        corrupt.pageCount = Int.min
        corrupt.currentPage = Int.max
        corrupt.readingProgress = 0
        try database.upsertDocument(corrupt)
        let repairedPosition = try XCTUnwrap(try database.updateDocumentReadingProgress(
            documentID: primaryID,
            pageIndex: Int.min,
            lastOpenedAt: Date(timeIntervalSince1970: 1_800_000_000)
        ))
        XCTAssertEqual(repairedPosition.currentPage, 0)
        XCTAssertEqual(repairedPosition.readingProgress, 1)
        XCTAssertEqual(repairedPosition.pageCount, Int.min, "The reading patch must not rewrite document metadata")

        var enormous = try XCTUnwrap(database.getDocument(id: primaryID))
        enormous.pageCount = Int.max
        enormous.currentPage = 0
        enormous.readingProgress = 0
        try database.upsertDocument(enormous)
        let lastPage = try XCTUnwrap(try database.updateDocumentReadingProgress(
            documentID: primaryID,
            pageIndex: Int.max,
            lastOpenedAt: Date(timeIntervalSince1970: 1_800_000_010)
        ))
        XCTAssertEqual(lastPage.currentPage, Int.max - 1)
        XCTAssertEqual(lastPage.readingProgress, 1)
        XCTAssertEqual(lastPage.pageCount, Int.max)
    }

    func testChangeNotificationNameIsCanonicalAndIsolatedPerDatabase() throws {
        let same = try MarginDatabase(path: database.databasePath)
        let aliasDirectory = directory.appendingPathComponent("path-alias", isDirectory: true)
        try FileManager.default.createDirectory(at: aliasDirectory, withIntermediateDirectories: true)
        let alias = try MarginDatabase(path: aliasDirectory.path + "/../fixture.sqlite")
        let isolated = try MarginDatabase(path: directory.appendingPathComponent("isolated.sqlite").path)

        XCTAssertEqual(database.changeNotificationName, same.changeNotificationName)
        XCTAssertEqual(database.changeNotificationName, alias.changeNotificationName)
        XCTAssertNotEqual(database.changeNotificationName, isolated.changeNotificationName)
        XCTAssertNotEqual(database.changeNotificationName, MarginDatabase.darwinChangeNotification)
        XCTAssertNotEqual(isolated.changeNotificationName, MarginDatabase.darwinChangeNotification)
    }

    func testSmartCropOnlyChangesItsFieldAndKeepsPendingReadingPosition() async throws {
        let store = try makeStore()
        let before = try XCTUnwrap(database.getDocument(id: primaryID))
        let revision = store.contentMutationRevision
        store.recordReaderProgress(documentID: primaryID, pageIndex: 9)

        let accepted = await store.updateDocumentSmartCrop(documentID: primaryID, enabled: true)
        XCTAssertTrue(accepted)
        XCTAssertEqual(store.readerPageIndex(for: primaryID), 9)
        XCTAssertEqual(store.activePageIndex, 9)
        XCTAssertEqual(store.activeDocument?.currentPage, 9)
        XCTAssertEqual(store.activeDocument?.smartCropEnabled, true)
        XCTAssertEqual(store.activeDocument?.title, before.title)
        XCTAssertEqual(store.activeDocument?.bookmarks, before.bookmarks)
        XCTAssertEqual(store.contentMutationRevision, revision)

        try await store.flushPendingReaderProgress()
        let persisted = try XCTUnwrap(database.getDocument(id: primaryID))
        var expected = before
        expected.currentPage = 9
        expected.readingProgress = 10.0 / 64.0
        expected.lastOpenedAt = persisted.lastOpenedAt
        expected.smartCropEnabled = true
        XCTAssertEqual(persisted, expected)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(persisted.lastOpenedAt), originalOpenedAt)
        XCTAssertEqual(store.contentMutationRevision, revision)

        let missingAccepted = await store.updateDocumentSmartCrop(documentID: "missing", enabled: true)
        XCTAssertFalse(missingAccepted)
        XCTAssertNil(database.getDocument(id: "missing"))
    }

    func testNavigationUsesFreshStudySetsAndNeverRevivesTrashedOrDeletedIDs() throws {
        let store = try makeStore()
        let staleStudySet = try XCTUnwrap(store.activeStudySet)
        let document = try XCTUnwrap(store.activeDocument)
        store.closeStudySet()
        let writer = try MarginDatabase(path: database.databasePath)
        var trashed = try XCTUnwrap(writer.getStudySet(id: staleStudySet.id))
        trashed.isTrashed = true
        trashed.title = "Trashed through another connection"
        try writer.upsertStudySet(trashed)

        // No actor suspension lets a notification refresh erase the stale cache.
        XCTAssertEqual(store.studySets.first(where: { $0.id == staleStudySet.id })?.isTrashed, false)
        store.openStudySet(staleStudySet)
        XCTAssertNil(store.activeStudySet)
        let beforeRead = writer.listStudySets(includeTrashed: true)
        store.openDocument(document)
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
        XCTAssertNil(store.activeStudySet)
        XCTAssertFalse(store.isMindMapVisible)
        XCTAssertEqual(writer.listStudySets(includeTrashed: true), beforeRead)
        XCTAssertEqual(writer.getStudySet(id: staleStudySet.id)?.isTrashed, true)
        XCTAssertEqual(writer.getStudySet(id: staleStudySet.id)?.title, trashed.title)

        // Only an explicit creation is permitted to add a replacement learning set.
        let replacement = store.createStudySet(
            title: "Explicit replacement", documentIDs: [document.id], openImmediately: false
        )
        store.closeStudySet()
        try writer.deleteStudySetPermanently(id: replacement.id)
        XCTAssertTrue(store.studySets.contains(where: { $0.id == replacement.id }))
        store.openStudySet(replacement)
        XCTAssertNil(store.activeStudySet)
        let afterDeletion = writer.listStudySets(includeTrashed: true)
        store.openDocument(document)
        XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
        XCTAssertNil(store.activeStudySet)
        XCTAssertEqual(writer.listStudySets(includeTrashed: true), afterDeletion)
        XCTAssertNil(writer.getStudySet(id: replacement.id))
        XCTAssertEqual(writer.getStudySet(id: staleStudySet.id)?.isTrashed, true)
    }

    func testFolderRenameKeepsFreshParentAndSortWithoutRecreatingDeletedFolder() throws {
        let parent = CategoryFolder(id: "v12-new-parent", name: "New parent")
        let original = CategoryFolder(
            id: "v12-renamed-folder", name: "Original", sortOrder: 2,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try database.upsertFolder(parent)
        try database.upsertFolder(original)
        let store = try makeStore()
        let writer = try MarginDatabase(path: database.databasePath)
        var fresh = try XCTUnwrap(writer.getFolder(id: original.id))
        fresh.parentID = parent.id
        fresh.sortOrder = 47
        fresh.iconName = "tray.full"
        try writer.upsertFolder(fresh)

        store.renameFolder(id: original.id, newName: "Only the name changes")
        var expected = fresh
        expected.name = "Only the name changes"
        XCTAssertEqual(writer.getFolder(id: original.id), expected)
        XCTAssertEqual(store.folders.first(where: { $0.id == original.id }), expected)

        try writer.deleteFolder(id: original.id)
        store.renameFolder(id: original.id, newName: "Must not recreate")
        XCTAssertNil(writer.getFolder(id: original.id))
    }

    private func stableIndexedHits() -> [SearchHit] {
        database.searchFTS(
            query: "V12ProgressSentinel", documentID: primaryID, kinds: [.documentPage]
        ).map { hit in
            var stable = hit
            // Search result identity is ephemeral; compare the actual indexed content.
            stable.id = ""
            return stable
        }.sorted { $0.entityID < $1.entityID }
    }
}
