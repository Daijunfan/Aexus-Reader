import AppKit
import Foundation
import XCTest
@testable import MarginCore

/// Product-level routing regressions. These tests never construct or activate a window.
final class V13WorkspaceRouteTests: XCTestCase {
    private struct Fixture {
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let document: MarginDocument
        let otherDocument: MarginDocument
        let study: StudySet
        let root: MindMapNode
    }

    @MainActor
    private func withFixture(
        _ body: @MainActor (Fixture) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v13-routes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        var document = MarginDocument(
            title: "Document already in a study",
            filePath: directory.appendingPathComponent("first.pdf").path,
            pageCount: 8
        )
        document.currentPage = 2
        let otherDocument = MarginDocument(
            title: "Independent document",
            filePath: directory.appendingPathComponent("second.pdf").path,
            pageCount: 6
        )
        try database.upsertDocument(document)
        try database.upsertDocument(otherDocument)
        let study = StudySet(title: "Explicit study", documentIDs: [document.id], activeDocumentID: document.id)
        try database.upsertStudySet(study)
        let root = MindMapNode(studySetID: study.id, parentID: nil, title: "Root")
        try database.upsertNode(root)
        let store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        let fixture = Fixture(
            database: database, store: store, document: document,
            otherDocument: otherDocument, study: study, root: root
        )
        do {
            try await body(fixture)
            try await store.flushPendingReaderProgress()
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        } catch {
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
            throw error
        }
    }

    @MainActor
    func testOpeningDocumentNeverCreatesOrReusesStudyWorkspace() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let initialStudies = fixture.database.listStudySets(includeTrashed: true)
            let initialNodes = fixture.database.listNodes(studySetID: fixture.study.id)
            XCTAssertEqual(store.activeRoute, .library(section: .documents))

            store.openStudySet(fixture.study)
            XCTAssertTrue(store.isMindMapVisible)
            store.openDocument(fixture.document)

            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertTrue(store.isDocumentReaderVisible)
            XCTAssertFalse(store.isLibraryVisible)
            XCTAssertFalse(store.isMindMapVisible)
            XCTAssertNil(store.activeStudySet)
            XCTAssertNil(store.activeReviewDeckID)
            XCTAssertTrue(store.nodes.isEmpty)
            XCTAssertEqual(store.activePageIndex, 2)
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true), initialStudies)
            XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id), initialNodes)

            store.openLibrary(section: .documents)
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
            XCTAssertTrue(store.isLibraryVisible)
            XCTAssertFalse(store.isMindMapVisible)
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true), initialStudies)
        }
    }

    @available(*, deprecated, message: "Verifies legacy compatibility entry point")
    @MainActor
    func testLegacyQuickOpenIsOnlyAReaderCompatibilityEntry() async throws {
        try await withFixture { fixture in
            let count = fixture.database.listStudySets(includeTrashed: true).count
            fixture.store.openDocumentInQuickStudySet(fixture.otherDocument)
            XCTAssertEqual(fixture.store.activeRoute, .documentReader(documentID: fixture.otherDocument.id))
            XCTAssertFalse(fixture.store.isMindMapVisible)
            XCTAssertNil(fixture.store.activeStudySet)
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true).count, count)
        }
    }

    @MainActor
    func testReaderTabsSwitchCloseAndPersistTheirOwnProgress() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openDocument(fixture.document)
            store.recordReaderProgress(documentID: fixture.document.id, pageIndex: 5)
            store.openDocument(fixture.otherDocument)
            XCTAssertEqual(store.openReaderDocuments.map(\.id), [fixture.document.id, fixture.otherDocument.id])
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.otherDocument.id))
            store.selectReaderDocument(fixture.document.id)
            XCTAssertEqual(store.activeDocument?.id, fixture.document.id)
            XCTAssertEqual(store.activePageIndex, 5)
            XCTAssertFalse(store.isMindMapVisible)
            store.closeReaderDocument(fixture.otherDocument.id)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            try await store.flushPendingReaderProgress()
            XCTAssertEqual(fixture.database.getDocument(id: fixture.document.id)?.currentPage, 5)
            store.closeReaderDocument(fixture.document.id)
            XCTAssertTrue(store.openReaderDocuments.isEmpty)
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
            XCTAssertNil(store.activeDocument)
        }
    }

    @MainActor
    func testLibrarySectionCompatibilityCannotOverrideAnOpenReaderRoute() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            store.openDocument(fixture.document)
            store.workspaceMode = .review
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            store.openLibrary(section: .studySets)
            XCTAssertEqual(store.activeRoute, .library(section: .studySets))
            store.workspaceMode = .review
            XCTAssertEqual(store.activeRoute, .library(section: .review))
        }
    }

    @MainActor
    func testDocumentHighlightPersistsWithoutAnyStudyOrNodeSideEffects() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let studyCount = fixture.database.listStudySets(includeTrashed: true).count
            let nodeCount = fixture.database.listNodes(studySetID: fixture.study.id).count
            store.openDocument(fixture.otherDocument)
            // Even a stale caller requesting automatic insertion cannot create a map in reader mode.
            let (excerpt, node) = store.createExcerpt(
                documentID: fixture.otherDocument.id, pageIndex: 3,
                text: "A standalone highlight with a precise source anchor",
                autoAddNode: true
            )
            XCTAssertNil(node)
            XCTAssertNil(excerpt.linkedNodeID)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.otherDocument.id))
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true).count, studyCount)
            XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id).count, nodeCount)
            XCTAssertTrue(store.excerpts.contains { $0.id == excerpt.id })

            store.openLibrary(section: .documents)
            store.openDocument(fixture.otherDocument)
            let restored = try XCTUnwrap(store.excerpts.first { $0.id == excerpt.id })
            XCTAssertEqual(restored.documentID, fixture.otherDocument.id)
            XCTAssertEqual(restored.pageIndex, 3)
            XCTAssertEqual(restored.text, excerpt.text)
            XCTAssertFalse(store.isMindMapVisible)

            // Repository refreshes must preserve standalone reader ownership and highlights.
            store.reloadAll()
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.otherDocument.id))
            XCTAssertTrue(store.excerpts.contains { $0.id == excerpt.id })
            XCTAssertNil(store.activeStudySet)
        }
    }

    @MainActor
    func testExplicitAttachEntersStudyAndAllowsAnchoredMapExcerpt() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let initialStudyCount = fixture.database.listStudySets(includeTrashed: true).count
            store.openDocument(fixture.otherDocument)
            store.addDocumentToStudySet(documentID: fixture.otherDocument.id, studySetID: fixture.study.id)
            XCTAssertEqual(store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertTrue(store.isMindMapVisible)
            XCTAssertEqual(store.activeDocument?.id, fixture.otherDocument.id)
            XCTAssertTrue(fixture.database.getStudySet(id: fixture.study.id)?.documentIDs.contains(fixture.otherDocument.id) == true)
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true).count, initialStudyCount)
            let (excerpt, node) = store.createExcerpt(
                documentID: fixture.otherDocument.id, pageIndex: 2,
                text: "An explicitly requested study excerpt", autoAddNode: true
            )
            let card = try XCTUnwrap(node)
            XCTAssertEqual(card.studySetID, fixture.study.id)
            XCTAssertEqual(card.documentID, fixture.otherDocument.id)
            XCTAssertEqual(card.pageIndex, 2)
            XCTAssertEqual(card.excerptID, excerpt.id)
            XCTAssertEqual(excerpt.linkedNodeID, card.id)
            store.closeStudySet()
            XCTAssertEqual(store.activeRoute, .library(section: .studySets))
        }
    }

    @MainActor
    func testReviewHasIndependentRouteAndReturnsToReviewLibrary() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let persistedLayout = fixture.database.getStudySet(id: fixture.study.id)?.viewMode
            store.openReviewDeck(deckID: fixture.study.id)
            XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
            XCTAssertEqual(store.activeReviewDeckID, fixture.study.id)
            XCTAssertFalse(store.isDocumentReaderVisible)
            XCTAssertFalse(store.isLibraryVisible)
            XCTAssertFalse(store.isMindMapVisible)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.viewMode, persistedLayout,
                           "Review navigation must not replace the saved study layout.")
            store.closeStudySet()
            XCTAssertEqual(store.activeRoute, .library(section: .review))
            XCTAssertNil(store.activeReviewDeckID)
        }
    }

    @MainActor
    func testIPCOpenDocumentBypassesExistingStudyAssociation() async throws {
        try await withFixture { fixture in
            fixture.store.openStudySet(fixture.study)
            let response = fixture.store.handleIPCRequest(IPCRequest(
                action: .openDocument, documentID: fixture.document.id
            ))
            XCTAssertTrue(response.ok, response.message)
            XCTAssertEqual(fixture.store.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertEqual(response.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertEqual(response.isMindMapVisible, false)
            XCTAssertEqual(response.visibleNodeCount, 0)
            XCTAssertNil(fixture.store.activeStudySet)
        }
    }

    @MainActor
    func testDocumentPresentationAndDismissalKeepPureReaderOwnership() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let studyCount = fixture.database.listStudySets(includeTrashed: true).count
            let opened = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, documentID: fixture.document.id,
                presentation: .readerPenBox, isPresented: true
            ))
            XCTAssertTrue(opened.ok, opened.message)
            XCTAssertEqual(opened.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertEqual(opened.isMindMapVisible, false)
            XCTAssertNil(store.uiPresentationRequest?.studySetID)
            XCTAssertEqual(store.uiPresentationRequest?.documentID, fixture.document.id)
            let closed = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, documentID: fixture.document.id,
                presentation: .readerPenBox, isPresented: false
            ))
            XCTAssertTrue(closed.ok, closed.message)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            let appearance = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .appearance, isPresented: true
            ))
            XCTAssertTrue(appearance.ok, appearance.message)
            XCTAssertNil(store.uiPresentationRequest?.studySetID)
            let pending = store.uiPresentationRequest
            let rejected = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .libraryFilter, isPresented: false
            ))
            XCTAssertFalse(rejected.ok, "A reader must not be mistaken for a library because activeStudySet is nil.")
            XCTAssertEqual(store.uiPresentationRequest, pending)
            XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
            XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true).count, studyCount)
        }
    }

    @MainActor
    func testReviewPresentationsUseDeckWithoutMutatingStudyLayout() async throws {
        try await withFixture { fixture in
            let store = fixture.store
            let originalLayout = fixture.database.getStudySet(id: fixture.study.id)?.viewMode
            let response = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, studySetID: fixture.study.id,
                presentation: .reviewStatistics, isPresented: true
            ))
            XCTAssertTrue(response.ok, response.message)
            XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
            XCTAssertEqual(response.activeReviewDeckID, fixture.study.id)
            XCTAssertEqual(store.uiPresentationRequest?.studySetID, fixture.study.id)
            XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.viewMode, originalLayout)
            let pending = store.uiPresentationRequest
            let appearance = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .appearance, isPresented: true
            ))
            XCTAssertFalse(appearance.ok, "Unsupported review presentations must not be acknowledged as displayed.")
            XCTAssertEqual(store.uiPresentationRequest, pending)
            let search = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, searchQuery: "context", presentation: .omniSearch, isPresented: true
            ))
            XCTAssertTrue(search.ok, search.message)
            XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
            XCTAssertTrue(store.isOmniSearchPresented)
            let dismissed = store.handleIPCRequest(IPCRequest(
                action: .setPresentation, studySetID: fixture.study.id,
                presentation: .reviewStatistics, isPresented: false
            ))
            XCTAssertTrue(dismissed.ok, dismissed.message)
            XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
        }
    }

    @MainActor
    func testIPCOpenReviewDeckReportsIndependentRoute() async throws {
        try await withFixture { fixture in
            let response = fixture.store.handleIPCRequest(IPCRequest(
                action: .openReviewDeck, studySetID: fixture.study.id
            ))
            XCTAssertTrue(response.ok, response.message)
            XCTAssertEqual(response.activeRoute, .reviewDeck(deckID: fixture.study.id))
            XCTAssertEqual(response.activeReviewDeckID, fixture.study.id)
            XCTAssertEqual(response.isMindMapVisible, false)
            XCTAssertEqual(response.visibleNodeCount, 0)
            XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        }
    }

    func testIPCResponseRemainsWireCompatibleAndRoundTripsNewRoute() throws {
        let oldData = Data(#"{"id":"legacy","ok":true,"message":"ok","pid":42}"#.utf8)
        let legacy = try JSONDecoder().decode(IPCResponse.self, from: oldData)
        XCTAssertNil(legacy.activeRoute)
        XCTAssertNil(legacy.activeReviewDeckID)
        XCTAssertNil(legacy.isMindMapVisible)
        XCTAssertNil(legacy.openReaderDocumentIDs)
        let modern = IPCResponse(
            id: "modern", ok: true, message: "Review",
            visibleNodeCount: 0, activeRoute: .reviewDeck(deckID: "deck"),
            activeReviewDeckID: "deck", isMindMapVisible: false,
            openReaderDocumentIDs: ["reader-document"], pid: 42
        )
        let decoded = try JSONDecoder().decode(IPCResponse.self, from: JSONEncoder().encode(modern))
        XCTAssertEqual(decoded.activeRoute, .reviewDeck(deckID: "deck"))
        XCTAssertEqual(decoded.activeReviewDeckID, "deck")
        XCTAssertEqual(decoded.isMindMapVisible, false)
        XCTAssertEqual(decoded.openReaderDocumentIDs, ["reader-document"])
        XCTAssertEqual(decoded.visibleNodeCount, 0)
    }
}
