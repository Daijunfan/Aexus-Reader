import AppKit
import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class V15FirstOpenReaderTests: XCTestCase {
    private func withDatabase(_ body: (MarginDatabase, MarginDocument) async throws -> Void) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v15-first-open-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(title: "First document", filePath: directory.appendingPathComponent("document.pdf").path, pageCount: 4)
        try database.upsertDocument(document)
        try await body(database, document)
    }

    func testFreshDocumentShowsContentsAndProgressWithoutMountingResearchBrowser() async throws {
        try await withDatabase { database, document in
            let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            store.openDocument(document)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: document.id))
            XCTAssertTrue(store.isLeftDrawerOpen)
            XCTAssertEqual(store.activeDrawerTab, .toc)
            XCTAssertTrue(store.readerShowsProgress)
            XCTAssertFalse(store.isResearchDrawerOpen)
            XCTAssertFalse(store.isReaderImmersive)
            XCTAssertNil(store.activeStudySet)
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
    }

    func testExplicitSavedVisibilitySurvivesRestartAndDocumentOpening() async throws {
        try await withDatabase { database, document in
            let first = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            first.isLeftDrawerOpen = false
            first.readerShowsProgress = false
            first.isResearchDrawerOpen = true
            try await first.flushPendingPreferences()
            await first.documentIndexingScope.closeAndJoin(cancelPending: true)
            let reopened = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            reopened.openDocument(document)
            XCTAssertFalse(reopened.isLeftDrawerOpen)
            XCTAssertFalse(reopened.readerShowsProgress)
            XCTAssertTrue(reopened.isResearchDrawerOpen)
            await reopened.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
    }

    func testResetRestoresProductionDefaultsWithoutCreatingAStudySet() async throws {
        try await withDatabase { database, document in
            _ = try MarginPreferenceCatalog.set("reader.navigator-visible", value: "false", in: database)
            _ = try MarginPreferenceCatalog.set("reader.inspector-visible", value: "true", in: database)
            _ = try MarginPreferenceCatalog.set("reader.shows-progress", value: "false", in: database)
            _ = try MarginPreferenceCatalog.reset(["reader.navigator-visible", "reader.inspector-visible", "reader.shows-progress"], in: database)
            let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
            store.openDocument(document)
            XCTAssertTrue(store.isLeftDrawerOpen)
            XCTAssertTrue(store.readerShowsProgress)
            XCTAssertFalse(store.isResearchDrawerOpen)
            XCTAssertTrue(database.listStudySets(includeTrashed: true).isEmpty)
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
    }
}
