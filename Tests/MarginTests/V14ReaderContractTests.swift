import AppKit
import Foundation
import XCTest
@testable import MarginCore

/// Contracts exercised by the new reader chrome and installed settings/IPC clients.
/// No view or window is created; all stores and records belong to a disposable database.
@MainActor
final class V14ReaderContractTests: XCTestCase {
    private struct Fixture {
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let first: MarginDocument
        let second: MarginDocument
        let study: StudySet
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-reader-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previous { setenv("AEXUS_HEADLESS_TEST", previous, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        var first = MarginDocument(title: "First", filePath: directory.appendingPathComponent("first.pdf").path, pageCount: 12)
        first.currentPage = 2
        let second = MarginDocument(title: "Second", filePath: directory.appendingPathComponent("second.pdf").path, pageCount: 9)
        try database.upsertDocument(first)
        try database.upsertDocument(second)
        let study = StudySet(title: "Explicit study", documentIDs: [first.id], activeDocumentID: first.id)
        try database.upsertStudySet(study)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        do {
            try await body(Fixture(database: database, store: store, first: first, second: second, study: study))
            try await store.flushPendingPreferences()
            try await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        } catch {
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

    func testReaderControlsPersistAndReloadWithoutChangingWorkspaceOwnership() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openDocument(fixture.second)
            let beforeStudies = fixture.database.listStudySets(includeTrashed: true)
            store.readerShowsProgress = false
            store.isReaderImmersive = true
            store.readerShowsAnnotations = false
            store.readerBrightness = 0.55
            store.isLeftDrawerOpen = true
            store.activeDrawerTab = .annotations
            store.isResearchDrawerOpen = false
            store.readerDisplayMode = .singlePage
            store.studyLinkMode = .none
            try await store.flushPendingPreferences()

            let expected: [(String, MarginPreferenceValue)] = [
                ("reader.shows-progress", .boolean(false)),
                ("reader.immersive", .boolean(true)),
                ("reader.shows-annotations", .boolean(false)),
                ("reader.brightness", .number(0.55)),
                ("reader.navigator-visible", .boolean(true)),
                ("reader.navigator-tab", .string("annotations")),
                ("reader.inspector-visible", .boolean(false)),
                ("reader.display-mode", .string("singlePage")),
                ("study.link-mode", .string("none"))
            ]
            for (key, value) in expected {
                XCTAssertEqual(try MarginPreferenceCatalog.get(key, in: fixture.database).value, value, key)
            }
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.second.id))
            XCTAssertNil(store.activeStudySet)
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true), beforeStudies)

            let reopened = MarginWorkspaceStore(database: fixture.database, preferencePersistencePolicy: .synchronous)
            XCTAssertFalse(reopened.readerShowsProgress)
            XCTAssertTrue(reopened.isReaderImmersive)
            XCTAssertFalse(reopened.readerShowsAnnotations)
            XCTAssertEqual(reopened.readerBrightness, 0.55, accuracy: 0.000_001)
            XCTAssertTrue(reopened.isLeftDrawerOpen)
            XCTAssertEqual(reopened.activeDrawerTab, .annotations)
            XCTAssertFalse(reopened.isResearchDrawerOpen)
            XCTAssertEqual(reopened.readerDisplayMode, .singlePage)
            XCTAssertEqual(reopened.studyLinkMode, .none)
            await reopened.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
    }

    func testNewBrightnessGestureCannotOverwriteNewerCLICommit() async throws {
        try await withFixture { fixture in
            fixture.store.readerBrightness = 0.7
            let guiBaseline = try MarginPreferenceCatalog.get("reader.brightness", in: fixture.database)
            let cliDatabase = try MarginDatabase(path: fixture.database.databasePath)
            let cliCommit = try MarginPreferenceCatalog.set("reader.brightness", value: "0.9", in: cliDatabase)
            XCTAssertNotEqual(guiBaseline.revision, cliCommit.revision)

            // The GUI still holds its earlier baseline when its next slider event arrives.
            fixture.store.readerBrightness = 0.5
            let actual = try MarginPreferenceCatalog.get("reader.brightness", in: fixture.database)
            XCTAssertEqual(actual.value, .number(0.9))
            XCTAssertEqual(actual.revision, cliCommit.revision)
            XCTAssertEqual(fixture.store.readerBrightness, 0.9, accuracy: 0.000_001)
        }
    }

    func testInvalidReaderPreferenceBatchIsAtomicAndPreservesRevisions() async throws {
        try await withFixture { fixture in
            let brightness = try MarginPreferenceCatalog.set("reader.brightness", value: "0.6", in: fixture.database)
            let progress = try MarginPreferenceCatalog.set("reader.shows-progress", value: "true", in: fixture.database)
            for invalid in ["NaN", "inf", "-inf", "0.249", "1.001", "not-a-number"] {
                XCTAssertThrowsError(try MarginPreferenceCatalog.set("reader.brightness", value: invalid, in: fixture.database), invalid)
            }
            XCTAssertThrowsError(try MarginPreferenceCatalog.persistPreferenceChanges(
                ["reader.brightness": .number(2.0), "reader.shows-progress": .boolean(false)],
                expected: ["reader.brightness": brightness, "reader.shows-progress": progress],
                in: fixture.database
            ))
            let persistedBrightness = try MarginPreferenceCatalog.get("reader.brightness", in: fixture.database)
            let persistedProgress = try MarginPreferenceCatalog.get("reader.shows-progress", in: fixture.database)
            XCTAssertEqual(persistedBrightness.value, brightness.value)
            XCTAssertEqual(persistedBrightness.revision, brightness.revision)
            XCTAssertEqual(persistedProgress.value, progress.value)
            XCTAssertEqual(persistedProgress.revision, progress.revision)
            XCTAssertThrowsError(try MarginPreferenceCatalog.set("reader.navigator-tab", value: "unknown-tab", in: fixture.database))
        }
    }

    func testProgressHistoryTraversesVisitedLocationsInsteadOfAdjacentPages() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openDocument(fixture.first)
            store.recordReaderProgress(documentID: fixture.first.id, pageIndex: 6)
            XCTAssertFalse(store.canNavigateReadingBack, "Ordinary scrolling must not manufacture a jump for every page.")

            store.recordReadingJump(fromDocID: fixture.first.id, fromPage: 6)
            store.updateDocumentProgress(documentID: fixture.first.id, pageIndex: 1)
            store.navigateReadingBack()
            XCTAssertEqual(store.activePageIndex, 6, "The footer arrow returns to the visited view, not page zero.")
            XCTAssertTrue(store.canNavigateReadingForward)
            store.navigateReadingForward()
            XCTAssertEqual(store.activePageIndex, 1, "Forward history is not next-page navigation.")
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.first.id))
            XCTAssertNil(store.activeStudySet)
        }
    }

    func testHistoryCannotOpenAnotherStudyDocumentOrLeaveReviewAndLibrary() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openStudySet(fixture.study)
            store.updateDocumentProgress(documentID: fixture.first.id, pageIndex: 5)
            store.recordReadingJump(fromDocID: fixture.second.id, fromPage: 4)
            store.navigateReadingBack()
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertEqual(store.activeDocument?.id, fixture.first.id)
            XCTAssertEqual(store.activePageIndex, 5, "History outside this study is skipped, not silently attached.")
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs, [fixture.first.id])

            store.openReviewDeck(deckID: fixture.study.id)
            let reviewRoute = store.activeRoute
            store.recordReadingJump(fromDocID: fixture.first.id, fromPage: 1)
            store.navigateReadingBack()
            store.navigateReadingForward()
            XCTAssertEqual(store.activeRoute, reviewRoute)
            XCTAssertFalse(store.canNavigateReadingBack)
            XCTAssertFalse(store.canNavigateReadingForward)

            store.openLibrary(section: .documents)
            store.navigateReadingBack()
            store.navigateReadingForward()
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
        }
    }

    func testSplitIPCUsesCanonicalBoundsAndDoesNotInferStudyFromReader() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openStudySet(fixture.study)
            for (requested, expected) in [(-20.0, 0.16), (20.0, 0.84), (0.31, 0.31)] {
                let response = store.handleIPCRequest(IPCRequest(action: .setSplitOrientation, splitRatio: requested))
                XCTAssertTrue(response.ok, response.message)
                let mounted = try XCTUnwrap(store.activeStudySet)
                let persisted = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
                XCTAssertEqual(mounted.splitRatio, expected, accuracy: 0.000_001)
                XCTAssertEqual(persisted.splitRatio, expected, accuracy: 0.000_001)
            }
            for nonfinite in [Double.nan, Double.infinity, -Double.infinity] {
                _ = store.handleIPCRequest(IPCRequest(action: .setSplitOrientation, splitRatio: nonfinite))
                XCTAssertEqual(try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id)).splitRatio, 0.31, accuracy: 0.000_001)
            }
            store.openDocument(fixture.first)
            let response = store.handleIPCRequest(IPCRequest(action: .setSplitOrientation, splitRatio: 0.5))
            XCTAssertFalse(response.ok, "A reader document's study association must not imply a mounted study.")
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.first.id))
            XCTAssertEqual(try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id)).splitRatio, 0.31, accuracy: 0.000_001)
        }
    }

    func testHistoricalDrawerAndPageModeValuesRemainDecodable() throws {
        // These strings are persisted in SQLite and sent by older installed CLI clients.
        for raw in ["toc", "thumbnails", "bookmarks", "excerpts", "annotations"] {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(ReaderDrawerTab.self, from: data)
            XCTAssertEqual(decoded.rawValue, raw)
            XCTAssertEqual(try JSONEncoder().encode(decoded), data)
        }
        for raw in ["continuous", "singlePage", "twoPage"] {
            let data = try JSONEncoder().encode(raw)
            XCTAssertEqual(try JSONDecoder().decode(ReaderDisplayMode.self, from: data).rawValue, raw)
        }
    }
}
