import Foundation
import XCTest
@testable import MarginCore

/// Exercises production store/linkage behavior against isolated persisted documents and cards.
@MainActor
final class V14AutomaticLinkTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var store: MarginWorkspaceStore!

    private let documentID = "v14-link-document"
    private let studyID = "v14-link-study"
    private let otherStudyID = "v14-link-other-study"
    private let rootID = "v14-link-root"
    private let targetID = "v14-link-target"
    private let collapsedParentID = "v14-link-collapsed"
    private let collapsedChildID = "v14-link-collapsed-child"
    private let childMapOwnerID = "v14-link-child-map-owner"
    private let childMapNodeID = "v14-link-child-map-node"
    private let foreignNodeID = "v14-link-foreign"

    private struct HistoryLocation: Equatable {
        let documentID: String
        let pageIndex: Int
    }

    /// Deliberately excludes focus/selection/centering, the only allowed automatic changes.
    private struct NavigationState: Equatable {
        let route: ActiveWorkspaceRoute
        let study: StudySet?
        let document: MarginDocument?
        let pageIndex: Int
        let back: [HistoryLocation]
        let forward: [HistoryLocation]
        let childMapOwner: String?
        let branchFocus: String?
        let filters: MindMapFilterCriteria
        let pulse: PulseJumpRequest?
        let contentRevision: UInt64
    }

    private struct CompleteInteractionState: Equatable {
        let navigation: NavigationState
        let focusedNodeID: String?
        let selectedNodeIDs: Set<String>
        let centerTrigger: UUID
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-automatic-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        try database.upsertDocument(MarginDocument(
            id: documentID, title: "Linked source", filePath: directory.appendingPathComponent("source.pdf").path,
            pageCount: 8
        ))
        for id in [studyID, otherStudyID] {
            var study = StudySet(id: id, title: id, documentIDs: [documentID], activeDocumentID: documentID)
            study.viewMode = .splitDocAndMindMap
            study.splitOrientation = .leftDocRightMap
            study.splitRatio = 0.46
            try database.upsertStudySet(study)
        }
        try database.upsertNode(MindMapNode(id: rootID, studySetID: studyID, title: "Root"))
        try database.upsertNode(MindMapNode(
            id: targetID, studySetID: studyID, parentID: rootID,
            title: "Visible source card", documentID: documentID, pageIndex: 3
        ))
        var collapsed = MindMapNode(
            id: collapsedParentID, studySetID: studyID, parentID: rootID, title: "Collapsed branch"
        )
        collapsed.isCollapsed = true
        try database.upsertNode(collapsed)
        try database.upsertNode(MindMapNode(
            id: collapsedChildID, studySetID: studyID, parentID: collapsedParentID,
            title: "Hidden below collapse", documentID: documentID, pageIndex: 4
        ))
        try database.upsertNode(MindMapNode(
            id: childMapOwnerID, studySetID: studyID, parentID: rootID, title: "Child map owner"
        ))
        var childMapNode = MindMapNode(
            id: childMapNodeID, studySetID: studyID,
            title: "Hidden child-map card", documentID: documentID, pageIndex: 5
        )
        childMapNode.childMindMapOwnerID = childMapOwnerID
        try database.upsertNode(childMapNode)
        try database.upsertNode(MindMapNode(
            id: foreignNodeID, studySetID: otherStudyID,
            title: "Another study's card", documentID: documentID, pageIndex: 6
        ))
        store = MarginWorkspaceStore(database: database, preferencePersistencePolicy: .synchronous)
        store.openStudySet(try XCTUnwrap(database.getStudySet(id: studyID)))
        store.studyLinkMode = .both
        store.focusedNodeID = rootID
        store.selectedNodeIDs = [rootID]
    }

    override func tearDown() async throws {
        var failure: Error?
        if let store {
            do { try await store.flushPendingReaderProgress() } catch { failure = error }
            do { try await store.flushPendingPreferences() } catch { if failure == nil { failure = error } }
            await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        store = nil
        database = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        try await super.tearDown()
        if let failure { throw failure }
    }

    private func navigationState() -> NavigationState {
        NavigationState(
            route: store.activeRoute, study: store.activeStudySet, document: store.activeDocument,
            pageIndex: store.activePageIndex,
            back: store.readingBackStack.map { HistoryLocation(documentID: $0.documentID, pageIndex: $0.pageIndex) },
            forward: store.readingForwardStack.map { HistoryLocation(documentID: $0.documentID, pageIndex: $0.pageIndex) },
            childMapOwner: store.activeChildMindMapOwnerID, branchFocus: store.focusedBranchNodeID,
            filters: store.filterCriteria, pulse: store.latestPulseJump,
            contentRevision: store.contentMutationRevision
        )
    }

    private func interactionState() -> CompleteInteractionState {
        CompleteInteractionState(
            navigation: navigationState(), focusedNodeID: store.focusedNodeID,
            selectedNodeIDs: store.selectedNodeIDs, centerTrigger: store.mindMapCenterTrigger
        )
    }

    func testAllFourLinkModesHaveDirectionalBehaviorWithoutNavigation() throws {
        let cases: [(StudyLinkMode, Bool)] = [
            (.both, true), (.documentToMap, true), (.mapToDocument, false), (.none, false)
        ]
        XCTAssertTrue(store.visibleMindMapNodes.contains { $0.id == targetID })
        for (mode, expected) in cases {
            store.studyLinkMode = mode
            store.focusedNodeID = rootID
            store.selectedNodeIDs = [rootID]
            let before = interactionState()
            XCTAssertEqual(store.focusLinkedMindMapNodeGently(targetID), expected, mode.rawValue)
            XCTAssertEqual(navigationState(), before.navigation, mode.rawValue)
            if expected {
                XCTAssertEqual(store.focusedNodeID, targetID, mode.rawValue)
                XCTAssertEqual(store.selectedNodeIDs, Set([targetID]), mode.rawValue)
                XCTAssertNotEqual(store.mindMapCenterTrigger, before.centerTrigger, mode.rawValue)
            } else {
                XCTAssertEqual(interactionState(), before, mode.rawValue)
            }
        }
    }

    func testSinglePaneLayoutsAreNeverRewrittenAndSplitOutlineSyncsSelection() throws {
        let singlePaneLayouts: [StudyViewMode] = [.docOnly, .mindMapOnly, .outlineOnly]
        for layout in singlePaneLayouts {
            store.updateActiveStudySet { $0.viewMode = layout }
            let before = interactionState()
            XCTAssertFalse(store.focusLinkedMindMapNodeGently(targetID), layout.rawValue)
            XCTAssertEqual(interactionState(), before, layout.rawValue)
            XCTAssertEqual(database.getStudySet(id: studyID)?.viewMode, layout, layout.rawValue)
        }

        // Split Document + Outline must gently focus the linked Outline row without rewriting viewMode
        store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
        store.focusedNodeID = rootID
        store.selectedNodeIDs = [rootID]
        let beforeOutline = interactionState()
        XCTAssertTrue(store.focusLinkedMindMapNodeGently(targetID), "splitDocAndOutline should sync Outline selection")
        XCTAssertEqual(store.focusedNodeID, targetID)
        XCTAssertEqual(store.selectedNodeIDs, Set([targetID]))
        XCTAssertNotEqual(store.mindMapCenterTrigger, beforeOutline.centerTrigger)
        XCTAssertEqual(navigationState(), beforeOutline.navigation)
        XCTAssertEqual(database.getStudySet(id: studyID)?.viewMode, .splitDocAndOutline)
    }

    func testVisibleSplitFocusPreservesLayoutHistoryAndDocumentProgress() throws {
        store.updateActiveStudySet {
            $0.splitOrientation = .topDocBottomMap
            $0.splitRatio = 0.37
        }
        store.focusedBranchNodeID = rootID
        store.updateDocumentProgress(documentID: documentID, pageIndex: 3)
        store.readingBackStack = [ReaderHistoryEntry(documentID: documentID, pageIndex: 0), ReaderHistoryEntry(documentID: documentID, pageIndex: 2)]
        store.readingForwardStack = [ReaderHistoryEntry(documentID: documentID, pageIndex: 6)]
        store.latestPulseJump = PulseJumpRequest(studySetID: studyID, documentID: documentID, pageIndex: 3)
        let before = navigationState()
        let storedStudy = database.getStudySet(id: studyID)
        let storedDocument = database.getDocument(id: documentID)
        let centerBefore = store.mindMapCenterTrigger

        XCTAssertTrue(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertEqual(store.focusedNodeID, targetID)
        XCTAssertEqual(store.selectedNodeIDs, Set([targetID]))
        XCTAssertNotEqual(store.mindMapCenterTrigger, centerBefore)
        XCTAssertEqual(navigationState(), before)
        XCTAssertEqual(database.getStudySet(id: studyID), storedStudy)
        XCTAssertEqual(database.getDocument(id: documentID), storedDocument)

        // Repeated source activation must still request a center after manual canvas panning.
        let centered = store.mindMapCenterTrigger
        XCTAssertTrue(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertNotEqual(store.mindMapCenterTrigger, centered)
        XCTAssertEqual(navigationState(), before)
    }

    func testCollapsedChildMapFilteredForeignAndMissingNodesAreRejected() throws {
        XCTAssertNotNil(database.getNode(id: foreignNodeID))
        for nodeID in [collapsedChildID, childMapNodeID, foreignNodeID, "missing-node"] {
            let before = interactionState()
            XCTAssertFalse(store.focusLinkedMindMapNodeGently(nodeID), nodeID)
            XCTAssertEqual(interactionState(), before, nodeID)
        }
        XCTAssertEqual(database.getNode(id: collapsedParentID)?.isCollapsed, true)
        XCTAssertNil(store.activeChildMindMapOwnerID)

        var filters = store.filterCriteria
        filters.searchText = "a query that matches no fixture card"
        store.filterCriteria = filters
        let filtered = interactionState()
        XCTAssertFalse(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertEqual(interactionState(), filtered)
    }

    func testStandaloneLibraryAndReviewRoutesCannotAutoNavigateToAStudy() throws {
        store.openDocument(try XCTUnwrap(database.getDocument(id: documentID)))
        var before = interactionState()
        XCTAssertFalse(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertEqual(interactionState(), before)

        store.openLibrary(section: .documents)
        before = interactionState()
        XCTAssertFalse(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertEqual(interactionState(), before)

        store.openReviewDeck(deckID: studyID)
        before = interactionState()
        XCTAssertFalse(store.focusLinkedMindMapNodeGently(targetID))
        XCTAssertEqual(interactionState(), before)
    }
}
