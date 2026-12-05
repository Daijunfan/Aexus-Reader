import Foundation
import XCTest
@testable import MarginCore

/// Public Store/Catalog behavior: immediate gestures, durable flush, external
/// revision conflicts and explicit disposable-snapshot lifetime policy.
@MainActor
final class V10ZoomPreferencePersistenceTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var retainedStore: MarginWorkspaceStore?

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-zoom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
    }

    override func tearDown() async throws {
        var flushFailure: Error?
        if let store = retainedStore {
            do { try await store.flushPendingPreferences() }
            catch { flushFailure = error }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        retainedStore = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        try await super.tearDown()
        if let flushFailure { throw flushFailure }
    }

    func testRapidBackgroundZoomEditsFlushLatestValuesAndRejectInvalidInput() async throws {
        let store = MarginWorkspaceStore(database: database)
        retainedStore = store
        XCTAssertEqual(store.preferencePersistencePolicy, .background)
        for step in 1...240 {
            store.readerZoomScale = 1 + Double(step) / 240
            store.mindMapZoomScale = 0.5 + Double(step) / 120
        }
        XCTAssertEqual(store.readerZoomScale, 2.0, accuracy: 0.000001)
        XCTAssertEqual(store.mindMapZoomScale, 2.5, accuracy: 0.000001)
        try await store.flushPendingPreferences()

        let reopened = try MarginDatabase(path: database.databasePath)
        let reader = try MarginPreferenceCatalog.get("reader.zoom", in: reopened)
        let map = try MarginPreferenceCatalog.get("map.zoom", in: reopened)
        XCTAssertEqual(reader.value, .number(2.0))
        XCTAssertEqual(map.value, .number(2.5))
        XCTAssertNotNil(reader.revision)
        XCTAssertNotNil(map.revision)

        store.readerZoomScale = .nan
        store.mindMapZoomScale = -1
        XCTAssertEqual(store.readerZoomScale, 2.0, accuracy: 0.000001)
        XCTAssertEqual(store.mindMapZoomScale, 2.5, accuracy: 0.000001)
        try await store.flushPendingPreferences()
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: reopened).revision, reader.revision)
        XCTAssertEqual(try MarginPreferenceCatalog.get("map.zoom", in: reopened).revision, map.revision)
    }

    func testNewerCLIRevisionWinsOverQueuedZoomAndFreshGUIIntentCanFollow() async throws {
        let initial = try MarginPreferenceCatalog.set("reader.zoom", value: "1.25", in: database)
        let store = MarginWorkspaceStore(database: database)
        retainedStore = store
        let cli = try MarginDatabase(path: database.databasePath)

        // No executor yield occurs between the gesture and the independent CLI
        // writes. The GUI capture therefore predates both newer persisted records.
        store.readerZoomScale = 2.0
        store.mindMapZoomScale = 1.5
        let cliReader = try MarginPreferenceCatalog.set("reader.zoom", value: "1.25", in: cli)
        let cliMap = try MarginPreferenceCatalog.set("map.zoom", value: "3.0", in: cli)
        XCTAssertNotEqual(cliReader.revision, initial.revision)
        try await store.flushPendingPreferences()

        let reader = try MarginPreferenceCatalog.get("reader.zoom", in: cli)
        let map = try MarginPreferenceCatalog.get("map.zoom", in: cli)
        XCTAssertEqual(reader.value, .number(1.25))
        XCTAssertEqual(reader.revision, cliReader.revision)
        XCTAssertEqual(map.value, .number(3.0))
        XCTAssertEqual(map.revision, cliMap.revision)

        // A fresh public reload establishes what the user now sees. A subsequent
        // explicit gesture may persist against that version; the old capture may not.
        store.reloadAll()
        XCTAssertEqual(store.readerZoomScale, 1.25, accuracy: 0.000001)
        XCTAssertEqual(store.mindMapZoomScale, 3.0, accuracy: 0.000001)
        store.readerZoomScale = 1.75
        try await store.flushPendingPreferences()
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: cli).value, .number(1.75))
    }

    func testSynchronousSnapshotPolicyPersistsBeforeReturningAndPreservesCLIWinner() throws {
        let store = MarginWorkspaceStore(
            database: database,
            preferencePersistencePolicy: .synchronous
        )
        retainedStore = store
        let observer = try MarginDatabase(path: database.databasePath)
        store.readerZoomScale = 1.8
        store.mindMapZoomScale = 0.75
        // No sleep, flush or run-loop pumping: this policy owns a synchronous
        // temporary database lifetime and must already be durable here.
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: observer).value, .number(1.8))
        XCTAssertEqual(try MarginPreferenceCatalog.get("map.zoom", in: observer).value, .number(0.75))

        let newer = try MarginPreferenceCatalog.set("reader.zoom", value: "1.4", in: observer)
        store.readerZoomScale = 2.0
        let persisted = try MarginPreferenceCatalog.get("reader.zoom", in: observer)
        XCTAssertEqual(persisted.value, .number(1.4))
        XCTAssertEqual(persisted.revision, newer.revision)
        XCTAssertEqual(store.readerZoomScale, 1.4, accuracy: 0.000001)
    }

    func testFailedFirstZoomWriteRestoresDefaultAndFailureStaysScopedUntilRecovery() async throws {
        let store = MarginWorkspaceStore(database: database)
        retainedStore = store
        try database.executeRaw("""
        CREATE TRIGGER v10_reject_reader_zoom BEFORE INSERT ON app_kv
        WHEN NEW.key = 'reader.zoom_scale'
        BEGIN SELECT RAISE(ABORT, 'fixture rejects reader zoom'); END;
        """)

        store.readerZoomScale = 2.0
        do {
            try await store.flushPendingPreferences()
            XCTFail("A failed zoom transaction must fail the real flush barrier")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("reader.zoom"))
        }
        XCTAssertNil(try MarginPreferenceCatalog.get("reader.zoom", in: database).storedValue)
        XCTAssertEqual(store.readerZoomScale, 1.0, accuracy: 0.000001)

        store.mindMapZoomScale = 1.5
        do {
            try await store.flushPendingPreferences()
            XCTFail("A different key's successful write must not erase the reader failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("reader.zoom"))
        }
        XCTAssertEqual(try MarginPreferenceCatalog.get("map.zoom", in: database).value, .number(1.5))

        try database.executeRaw("DROP TRIGGER v10_reject_reader_zoom;")
        store.readerZoomScale = 2.25
        try await store.flushPendingPreferences()
        XCTAssertEqual(try MarginPreferenceCatalog.get("reader.zoom", in: database).value, .number(2.25))
        XCTAssertEqual(try MarginPreferenceCatalog.get("map.zoom", in: database).value, .number(1.5))
    }
}
