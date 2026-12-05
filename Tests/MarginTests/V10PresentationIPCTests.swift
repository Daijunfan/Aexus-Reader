import AppKit
import Combine
import Foundation
import XCTest
@testable import MarginCore

/// Validates the public IPC-to-store request contract without constructing a SwiftUI surface.
final class V10PresentationIPCTests: XCTestCase {
    private struct Fixture {
        let database: MarginDatabase
        let store: MarginWorkspaceStore
        let document: MarginDocument
        let study: StudySet
        let node: MindMapNode
    }

    @MainActor
    private func withFixture(
        mode: StudyViewMode = .splitDocAndMindMap,
        _ body: @MainActor (Fixture) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v10-presentation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let previousHeadless = getenv("AEXUS_HEADLESS_TEST").map { String(cString: $0) }
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        defer {
            if let previousHeadless { setenv("AEXUS_HEADLESS_TEST", previousHeadless, 1) }
            else { unsetenv("AEXUS_HEADLESS_TEST") }
        }
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)

        let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        let document = MarginDocument(
            title: "Presentation fixture",
            filePath: directory.appendingPathComponent("metadata-only.pdf").path,
            pageCount: 3
        )
        try database.upsertDocument(document)
        var study = StudySet(title: "Presentation study")
        study.documentIDs = [document.id]
        study.activeDocumentID = document.id
        study.viewMode = mode
        try database.upsertStudySet(study)
        var node = MindMapNode(studySetID: study.id, parentID: nil, title: "Presentation card")
        node.documentID = document.id
        try database.upsertNode(node)

        let store = MarginWorkspaceStore(database: database)
        try body(Fixture(database: database, store: store, document: document, study: study, node: node))
    }

    @MainActor
    private func assertRejected(
        _ requests: [IPCRequest],
        by store: MarginWorkspaceStore,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let previousRequest = store.uiPresentationRequest
        let previousRoute = store.activeRoute
        let previousStudyID = store.activeStudySet?.id
        let previousDocumentID = store.activeDocument?.id
        let previousMode = store.workspaceMode
        for request in requests {
            let response = store.handleIPCRequest(request)
            XCTAssertFalse(response.ok, "Invalid presentation request was accepted: \(request)", file: file, line: line)
            XCTAssertEqual(response.id, request.id, file: file, line: line)
            XCTAssertFalse(response.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file: file, line: line)
            XCTAssertEqual(store.uiPresentationRequest, previousRequest, "Failure must not replace the observable request.", file: file, line: line)
            XCTAssertEqual(store.activeRoute, previousRoute, "Failure must not navigate to another workspace owner.", file: file, line: line)
            XCTAssertEqual(store.activeStudySet?.id, previousStudyID, file: file, line: line)
            XCTAssertEqual(store.activeDocument?.id, previousDocumentID, file: file, line: line)
            XCTAssertEqual(store.workspaceMode, previousMode, file: file, line: line)
        }
    }

    @MainActor
    func testPresentationAndDismissalPublishRequestsWithoutVisibleWindows() throws {
        try withFixture { fixture in
            let store = fixture.store
            let visibleBefore = Set(NSApplication.shared.windows.filter(\.isVisible).map(\.windowNumber))
            var observed: [MarginUIPresentationRequest] = []
            let observation = store.$uiPresentationRequest.compactMap { $0 }.sink { observed.append($0) }
            defer { observation.cancel() }

            let present = IPCRequest(action: .setPresentation, presentation: .appearance, isPresented: true)
            let presentResponse = store.handleIPCRequest(present)
            XCTAssertTrue(presentResponse.ok, presentResponse.message)
            XCTAssertEqual(presentResponse.id, present.id)
            let shown = try XCTUnwrap(store.uiPresentationRequest)
            XCTAssertEqual(shown.surface, .appearance)
            XCTAssertTrue(shown.isPresented)

            let dismiss = IPCRequest(action: .setPresentation, presentation: .appearance, isPresented: false)
            let dismissResponse = store.handleIPCRequest(dismiss)
            XCTAssertTrue(dismissResponse.ok, dismissResponse.message)
            XCTAssertEqual(dismissResponse.id, dismiss.id)
            let hidden = try XCTUnwrap(store.uiPresentationRequest)
            XCTAssertEqual(hidden.surface, .appearance)
            XCTAssertFalse(hidden.isPresented)
            XCTAssertNotEqual(shown.id, hidden.id)
            XCTAssertEqual(observed.map(\.isPresented), [true, false])
            XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
            XCTAssertEqual(Set(NSApplication.shared.windows.filter(\.isVisible).map(\.windowNumber)), visibleBefore)
        }
    }

    @MainActor
    func testRepeatedIPCRequestCreatesFreshPresentationIdentity() throws {
        try withFixture { fixture in
            let request = IPCRequest(id: "repeated-wire-request", action: .setPresentation, presentation: .appearance, isPresented: true)
            let firstResponse = fixture.store.handleIPCRequest(request)
            XCTAssertTrue(firstResponse.ok, firstResponse.message)
            let first = try XCTUnwrap(fixture.store.uiPresentationRequest)

            let secondResponse = fixture.store.handleIPCRequest(request)
            XCTAssertTrue(secondResponse.ok, secondResponse.message)
            let second = try XCTUnwrap(fixture.store.uiPresentationRequest)
            XCTAssertEqual(firstResponse.id, secondResponse.id)
            XCTAssertNotEqual(first.id, second.id, "A repeated action must remain observable even when its wire request ID is reused.")
            XCTAssertEqual(first.surface, second.surface)
            XCTAssertEqual(first.isPresented, second.isPresented)

            let unsupported = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .librarySort, isPresented: true
            ))
            XCTAssertFalse(unsupported.ok, "Native sort menus must not claim a live presentation owner.")
            XCTAssertTrue(unsupported.message.localizedCaseInsensitiveContains("unsupported"), unsupported.message)
            XCTAssertEqual(fixture.store.uiPresentationRequest, second, "Rejected native-menu requests must preserve the current queued surface.")
        }
    }

    @MainActor
    func testOmniSearchQueuesOpenAndCloseWithSearchText() throws {
        try withFixture { fixture in
            let response = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation,
                searchQuery: "presentation query",
                presentation: .omniSearch,
                isPresented: true
            ))
            XCTAssertTrue(response.ok, response.message)
            XCTAssertTrue(fixture.store.isOmniSearchPresented)
            XCTAssertEqual(fixture.store.omniSearchQuery, "presentation query")
            XCTAssertEqual(fixture.store.uiPresentationRequest?.surface, .omniSearch)
            XCTAssertEqual(fixture.store.uiPresentationRequest?.isPresented, true)

            let closed = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .omniSearch, isPresented: false
            ))
            XCTAssertTrue(closed.ok, closed.message)
            XCTAssertFalse(fixture.store.isOmniSearchPresented)
            XCTAssertEqual(fixture.store.uiPresentationRequest?.isPresented, false)
        }
    }

    @MainActor
    func testMissingOrInvalidDocumentTargetsDoNotReplaceRequest() throws {
        try withFixture { fixture in
            let seeded = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation, presentation: .appearance, isPresented: true
            ))
            XCTAssertTrue(seeded.ok, seeded.message)

            var trashed = MarginDocument(title: "Trashed document", filePath: "unused-fixture.pdf")
            trashed.isTrashed = true
            try fixture.database.upsertDocument(trashed)
            assertRejected([
                IPCRequest(action: .setPresentation, presentation: .libraryDocumentInfo, isPresented: true),
                IPCRequest(action: .setPresentation, documentID: "missing-document", presentation: .libraryDocumentInfo, isPresented: true),
                IPCRequest(action: .setPresentation, documentID: "   ", presentation: .libraryDocumentInfo, isPresented: true),
                IPCRequest(action: .setPresentation, documentID: trashed.id, presentation: .libraryDocumentInfo, isPresented: true),
                IPCRequest(action: .setPresentation, isPresented: true),
                IPCRequest(action: .setPresentation, presentation: .appearance)
            ], by: fixture.store)

            let valid = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation,
                documentID: fixture.document.id,
                presentation: .libraryDocumentInfo,
                isPresented: true
            ))
            XCTAssertTrue(valid.ok, valid.message)
            XCTAssertEqual(fixture.store.uiPresentationRequest?.documentID, fixture.document.id)
        }
    }

    @MainActor
    func testMissingInvalidAndConflictingNodeTargetsFailExplicitly() throws {
        try withFixture { fixture in
            let otherStudy = StudySet(title: "Other study")
            try fixture.database.upsertStudySet(otherStudy)
            assertRejected([
                IPCRequest(action: .setPresentation, studySetID: fixture.study.id, presentation: .cardEditor, isPresented: true),
                IPCRequest(action: .setPresentation, nodeID: "missing-node", presentation: .cardEditor, isPresented: true),
                IPCRequest(action: .setPresentation, nodeID: "   ", presentation: .cardEditor, isPresented: true),
                IPCRequest(action: .setPresentation, studySetID: otherStudy.id, nodeID: fixture.node.id, presentation: .cardEditor, isPresented: true),
                IPCRequest(action: .setPresentation, nodeID: fixture.node.id, presentation: .appearance, isPresented: true)
            ], by: fixture.store)
        }
    }

    @MainActor
    func testCardEditorInfersStudyAndQueuesTargetInMapMode() throws {
        try withFixture(mode: .docOnly) { fixture in
            let response = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation,
                nodeID: fixture.node.id,
                presentation: .cardEditor,
                isPresented: true
            ))
            XCTAssertTrue(response.ok, response.message)
            let queued = try XCTUnwrap(fixture.store.uiPresentationRequest)
            XCTAssertEqual(queued.surface, .cardEditor)
            XCTAssertEqual(queued.nodeID, fixture.node.id)
            XCTAssertEqual(queued.studySetID, fixture.study.id)
            XCTAssertTrue(queued.isPresented)
            XCTAssertEqual(fixture.store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertTrue(fixture.store.isMindMapVisible)
            XCTAssertEqual(fixture.store.activeStudySet?.id, fixture.study.id)
            XCTAssertEqual(fixture.store.activeStudySet?.viewMode, .mindMapOnly)
            XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        }
    }

    @MainActor
    func testReaderPenBoxQueuesDocumentAndDismissesInMountedReaderMode() throws {
        try withFixture(mode: .mindMapOnly) { fixture in
            let response = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation,
                studySetID: fixture.study.id,
                presentation: .readerPenBox,
                isPresented: true
            ))
            XCTAssertTrue(response.ok, response.message)
            let opened = try XCTUnwrap(fixture.store.uiPresentationRequest)
            XCTAssertEqual(opened.documentID, fixture.document.id)
            XCTAssertEqual(opened.studySetID, fixture.study.id)
            XCTAssertEqual(fixture.store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertTrue(fixture.store.isMindMapVisible)
            XCTAssertEqual(fixture.store.activeStudySet?.viewMode, .splitDocAndMindMap)
            XCTAssertEqual(fixture.store.activeDocument?.id, fixture.document.id)

            let closed = fixture.store.handleIPCRequest(IPCRequest(
                action: .setPresentation,
                studySetID: fixture.study.id,
                documentID: fixture.document.id,
                presentation: .readerPenBox,
                isPresented: false
            ))
            XCTAssertTrue(closed.ok, closed.message)
            let dismissed = try XCTUnwrap(fixture.store.uiPresentationRequest)
            XCTAssertFalse(dismissed.isPresented)
            XCTAssertNotEqual(opened.id, dismissed.id)
            XCTAssertEqual(fixture.store.activeRoute, .studySet(studySetID: fixture.study.id))
            XCTAssertEqual(fixture.store.activeStudySet?.viewMode, .splitDocAndMindMap)
        }
    }

    @MainActor
    func testDocumentOnlyPresentationDoesNotReuseLinkedStudyContext() throws {
        try withFixture(mode: .mindMapOnly) { fixture in
            let store = fixture.store
            let persistedStudySets = fixture.database.listStudySets(includeTrashed: true)
            let persistedNodes = fixture.database.listNodes(studySetID: fixture.study.id)

            for surface in [MarginUIPresentationSurface.appearance, .readerPenBox] {
                store.openLibrary(section: .documents)
                let response = store.handleIPCRequest(IPCRequest(
                    action: .setPresentation,
                    documentID: fixture.document.id,
                    presentation: surface,
                    isPresented: true
                ))
                XCTAssertTrue(response.ok, response.message)
                let opened = try XCTUnwrap(store.uiPresentationRequest)
                XCTAssertEqual(opened.surface, surface)
                XCTAssertEqual(opened.documentID, fixture.document.id)
                XCTAssertNil(opened.studySetID)
                XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
                XCTAssertEqual(store.activeDocument?.id, fixture.document.id)
                XCTAssertNil(store.activeStudySet)
                XCTAssertFalse(store.isMindMapVisible)
                XCTAssertTrue(store.nodes.isEmpty)
                XCTAssertEqual(store.openReaderDocuments.map(\.id), [fixture.document.id])
                XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true), persistedStudySets)
                XCTAssertEqual(fixture.database.listNodes(studySetID: fixture.study.id), persistedNodes)

                // Being linked to a study does not make that study the mounted owner.
                assertRejected([
                    IPCRequest(
                        action: .setPresentation,
                        studySetID: fixture.study.id,
                        documentID: fixture.document.id,
                        presentation: surface,
                        isPresented: false
                    )
                ], by: store)

                let closed = store.handleIPCRequest(IPCRequest(
                    action: .setPresentation,
                    documentID: fixture.document.id,
                    presentation: surface,
                    isPresented: false
                ))
                XCTAssertTrue(closed.ok, closed.message)
                let dismissed = try XCTUnwrap(store.uiPresentationRequest)
                XCTAssertFalse(dismissed.isPresented)
                XCTAssertNotEqual(opened.id, dismissed.id)
                XCTAssertNil(dismissed.studySetID)
                XCTAssertEqual(store.activeRoute, .documentReader(documentID: fixture.document.id))
                XCTAssertEqual(fixture.database.listStudySets(includeTrashed: true), persistedStudySets)
            }
        }
    }

    @MainActor
    func testReviewPresentationsOwnIndependentRouteWithoutChangingStudyLayout() throws {
        try withFixture(mode: .outlineOnly) { fixture in
            let store = fixture.store
            let original = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))

            for surface in [MarginUIPresentationSurface.reviewSettings, .reviewStatistics, .reviewExport] {
                store.openLibrary(section: .review)
                let response = store.handleIPCRequest(IPCRequest(
                    action: .setPresentation,
                    studySetID: fixture.study.id,
                    presentation: surface,
                    isPresented: true
                ))
                XCTAssertTrue(response.ok, response.message)
                let opened = try XCTUnwrap(store.uiPresentationRequest)
                XCTAssertEqual(opened.surface, surface)
                XCTAssertEqual(opened.studySetID, fixture.study.id)
                XCTAssertNil(opened.documentID)
                XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
                XCTAssertEqual(store.activeReviewDeckID, fixture.study.id)
                XCTAssertFalse(store.isMindMapVisible)
                XCTAssertFalse(store.isDocumentReaderVisible)
                XCTAssertEqual(store.activeStudySet?.viewMode, original.viewMode)
                let persisted = try XCTUnwrap(fixture.database.getStudySet(id: fixture.study.id))
                XCTAssertEqual(persisted.viewMode, original.viewMode)
                XCTAssertEqual(persisted.splitOrientation, original.splitOrientation)
                XCTAssertEqual(persisted.layoutStyle, original.layoutStyle)

                // Review may load source data, but it does not mount study/reader popovers.
                assertRejected([
                    IPCRequest(action: .setPresentation, presentation: .appearance, isPresented: true),
                    IPCRequest(action: .setPresentation, studySetID: fixture.study.id,
                               documentID: fixture.document.id, presentation: .readerPenBox, isPresented: false),
                    IPCRequest(action: .setPresentation, studySetID: fixture.study.id,
                               nodeID: fixture.node.id, presentation: .cardEditor, isPresented: false)
                ], by: store)

                let closed = store.handleIPCRequest(IPCRequest(
                    action: .setPresentation,
                    studySetID: fixture.study.id,
                    presentation: surface,
                    isPresented: false
                ))
                XCTAssertTrue(closed.ok, closed.message)
                let dismissed = try XCTUnwrap(store.uiPresentationRequest)
                XCTAssertFalse(dismissed.isPresented)
                XCTAssertNotEqual(opened.id, dismissed.id)
                XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: fixture.study.id))
                XCTAssertEqual(fixture.database.getStudySet(id: fixture.study.id)?.viewMode, original.viewMode)
            }
        }
    }

    @MainActor
    func testMissingReaderContextAndUnmountedDismissalDoNotNavigate() throws {
        try withFixture { fixture in
            let emptyStudy = StudySet(title: "No document context")
            try fixture.database.upsertStudySet(emptyStudy)
            assertRejected([
                IPCRequest(action: .setPresentation, presentation: .readerPenBox, isPresented: true),
                IPCRequest(action: .setPresentation, studySetID: emptyStudy.id, presentation: .readerPenBox, isPresented: true),
                IPCRequest(action: .setPresentation, studySetID: fixture.study.id, documentID: fixture.document.id, presentation: .readerPenBox, isPresented: false),
                IPCRequest(action: .setPresentation, studySetID: fixture.study.id, nodeID: fixture.node.id, presentation: .cardEditor, isPresented: false)
            ], by: fixture.store)
            XCTAssertNil(fixture.store.activeStudySet)
        }
    }
}
