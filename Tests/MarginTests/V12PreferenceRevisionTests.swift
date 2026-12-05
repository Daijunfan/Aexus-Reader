import Foundation
import XCTest
@testable import MarginCore

/// Preference gestures must not masquerade as study-content edits. These tests
/// exercise both durable completion and a repository read overtaken by a gesture.
@MainActor
final class V12PreferenceRevisionTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var retainedStore: MarginWorkspaceStore?
    private var delayedRepository: V12PreferenceSnapshotRepository?

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v12-preference-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
    }

    override func tearDown() async throws {
        if let delayedRepository { await delayedRepository.releaseFirstRead() }
        var flushFailure: Error?
        if let store = retainedStore {
            store.legacyMigrationCompleted = true
            do { try await store.flushPendingPreferences() }
            catch { flushFailure = error }
            // Cancel any pending repository publication before removing its fixture.
            store.reloadAll()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        retainedStore = nil
        delayedRepository = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
        if let flushFailure { throw flushFailure }
    }

    func testZoomBurstAndDurableRefreshPreserveStudyContentRevision() async throws {
        let study = StudySet(title: "Preference-only refresh")
        try database.upsertStudySet(study)
        let store = MarginWorkspaceStore(database: database)
        retainedStore = store
        store.openStudySet(study)
        let contentRevision = store.contentMutationRevision

        for step in 1...240 {
            store.readerZoomScale = 1 + Double(step) / 240
            store.mindMapZoomScale = 0.5 + Double(step) / 120
        }
        XCTAssertEqual(store.readerZoomScale, 2.0, accuracy: 0.000001)
        XCTAssertEqual(store.mindMapZoomScale, 2.5, accuracy: 0.000001)
        XCTAssertEqual(
            store.contentMutationRevision, contentRevision,
            "Zoom samples must not invalidate unrelated study-content layout"
        )

        try await store.flushPendingPreferences()
        // Force the committed preference snapshot through the production apply path.
        store.reloadAll()
        XCTAssertEqual(
            store.contentMutationRevision, contentRevision,
            "Worker completion and an unchanged study snapshot must remain preference-only"
        )
        XCTAssertEqual(store.activeStudySet?.id, study.id)

        let reopened = try MarginDatabase(path: database.databasePath)
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: reopened).value, .number(2.0))
        XCTAssertEqual(try MarginPreferenceCatalog.get("map.zoom", in: reopened).value, .number(2.5))
    }

    func testPendingZoomRejectsAnOlderRepositorySnapshotWithoutContentMutation() async throws {
        let staleFolder = CategoryFolder(name: "This stale folder must never be published")
        let repository = V12PreferenceSnapshotRepository(database: database, staleFolder: staleFolder)
        delayedRepository = repository
        let store = MarginWorkspaceStore(database: database, repository: repository)
        retainedStore = store

        // Model the startup period in which preference draining waits for migration.
        // This makes the test independent of the 20 ms debounce: worker completion
        // must not trigger the replacement read and conceal a missing epoch guard.
        store.legacyMigrationCompleted = false
        // Ignore unrelated process-wide database notifications during this fixture.
        store.suppressDarwinUntilUptimeNs = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        defer {
            store.legacyMigrationCompleted = true
            store.suppressDarwinUntilUptimeNs = 0
        }
        let contentRevision = store.contentMutationRevision
        store.reloadAllInBackground()
        guard try await waitForReads(1, in: repository) else {
            XCTFail("The repository did not capture its delayed first snapshot")
            return
        }

        store.readerZoomScale = 2.0
        XCTAssertNil(store.preferenceWorker)
        XCTAssertEqual(store.pendingPreferenceValues["reader.zoom"], .number(2.0))
        await repository.releaseFirstRead()

        guard try await waitForReads(2, in: repository) else {
            XCTFail("A preference change must reject the captured snapshot and request a fresh read")
            return
        }
        XCTAssertFalse(store.folders.contains { $0.id == staleFolder.id })
        XCTAssertEqual(
            store.contentMutationRevision, contentRevision,
            "Even a transient publication of the stale folder changes the content revision"
        )
        XCTAssertEqual(store.readerZoomScale, 2.0, accuracy: 0.000001)
        XCTAssertNil(try MarginPreferenceCatalog.get("reader.zoom", in: database).storedValue)

        store.legacyMigrationCompleted = true
        try await store.flushPendingPreferences()
        store.reloadAll()
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: database).value, .number(2.0))
        XCTAssertFalse(store.folders.contains { $0.id == staleFolder.id })
        XCTAssertEqual(store.contentMutationRevision, contentRevision)
    }

    private func waitForReads(_ count: Int, in repository: V12PreferenceSnapshotRepository) async throws -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if await repository.loadCount >= count { return true }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }
}

/// Returns a deliberately older first snapshot only when released. Later reads
/// use the real database, making stale-folder publication externally observable.
private actor V12PreferenceSnapshotRepository: WorkspaceRepository {
    private let database: MarginDatabase
    private let staleFolder: CategoryFolder
    private var firstReadContinuation: CheckedContinuation<Void, Never>?
    private var firstReadReleased = false
    private(set) var loadCount = 0

    init(database: MarginDatabase, staleFolder: CategoryFolder) {
        self.database = database
        self.staleFolder = staleFolder
    }

    func loadWorkspace(activeStudySetID: String?) async throws -> MarginWorkspaceSnapshot {
        let snapshot = try MarginWorkspaceRepository.readWorkspace(
            database: database, activeStudySetID: activeStudySetID
        )
        loadCount += 1
        guard loadCount == 1 else { return snapshot }
        let staleSnapshot = MarginWorkspaceSnapshot(
            theme: snapshot.theme,
            reviewAlgorithm: snapshot.reviewAlgorithm,
            folders: snapshot.folders + [staleFolder],
            documents: snapshot.documents,
            studySets: snapshot.studySets,
            flashcards: snapshot.flashcards,
            reviewLogs: snapshot.reviewLogs,
            activeStudySet: snapshot.activeStudySet,
            preferenceRecords: snapshot.preferenceRecords
        )
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if firstReadReleased { continuation.resume() }
            else { firstReadContinuation = continuation }
        }
        try Task.checkCancellation()
        return staleSnapshot
    }

    func releaseFirstRead() {
        firstReadReleased = true
        firstReadContinuation?.resume()
        firstReadContinuation = nil
    }
}
