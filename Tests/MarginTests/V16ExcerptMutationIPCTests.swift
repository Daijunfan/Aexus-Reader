import AppKit
import Foundation
import XCTest
@testable import MarginCore

@MainActor
final class V16ExcerptMutationIPCTests: XCTestCase {
    private struct Fixture {
        let db: MarginDatabase
        let store: MarginWorkspaceStore
        let study: StudySet
        let document: MarginDocument
        let otherDocument: MarginDocument
    }
    private struct State: Equatable {
        let excerpts: [Excerpt]
        let nodes: [MindMapNode]
        let cards: [Flashcard]
        let frames: [MindMapFrame]
        let links: [CrossLink]
    }
    private func state(_ f: Fixture) -> State {
        State(excerpts: f.db.listExcerpts(studySetID: f.study.id).sorted { $0.id < $1.id },
              nodes: f.db.listNodes(studySetID: f.study.id).sorted { $0.id < $1.id },
              cards: f.db.listFlashcards(studySetID: f.study.id).sorted { $0.id < $1.id },
              frames: f.db.listFrames(studySetID: f.study.id).sorted { $0.id < $1.id },
              links: f.db.listCrossLinks(studySetID: f.study.id).sorted { $0.id < $1.id })
    }
    @discardableResult
    private func live(_ f: Fixture, _ command: String, id: String? = nil, color: String? = nil,
                      succeeds: Bool = true, file: StaticString = #filePath, line: UInt = #line) -> IPCResponse {
        let request = IPCRequest(action: .setPresentation, excerptID: id,
                                 liveCommand: command, liveArgs: color.map { ["color": $0] })
        let response = f.store.handleIPCRequest(request)
        XCTAssertEqual(response.id, request.id, file: file, line: line)
        XCTAssertEqual(response.ok, succeeds, response.message, file: file, line: line)
        return response
    }

    func testLiveRecolorUpdatesBothCardLinkFormsAndRoundTripsUndo() async throws {
        try await withFixture { f in
            let before = state(f)
            let route = f.store.activeRoute
            XCTAssertNotNil(live(f, "excerpt-recolor", id: "excerpt", color: "9").liveInspection?.undo)
            XCTAssertEqual(f.db.getExcerpt(id: "excerpt")?.colorIndex, 9)
            XCTAssertEqual(f.db.getNode(id: "node")?.colorIndex, 9)
            XCTAssertEqual(f.store.activeColorIndex, 9)
            XCTAssertEqual(f.store.excerpts.first { $0.id == "excerpt" }?.colorIndex, 9)
            XCTAssertEqual(f.store.nodes.first { $0.id == "node" }?.colorIndex, 9)
            for var expected in before.cards {
                if expected.id != "unrelated-card" { expected.colorIndex = 9 }
                XCTAssertEqual(f.db.getFlashcard(id: expected.id), expected, "Scheduling and edited questions must survive.")
            }
            XCTAssertEqual(MarginUndoManager.shared.undoStacks[f.study.id]?.count, 1)
            let after = state(f)
            live(f, "undo"); XCTAssertEqual(state(f), before)
            live(f, "redo"); XCTAssertEqual(state(f), after)
            XCTAssertEqual(f.store.activeRoute, route)
        }
    }

    func testLiveDeleteCleansOrphanNodeButRetainsCardsAndRestoresEverything() async throws {
        try await withFixture { f in
            let before = state(f)
            live(f, "excerpt-delete", id: "excerpt")
            XCTAssertNil(f.db.getExcerpt(id: "excerpt"))
            XCTAssertNil(f.db.getNode(id: "node"))
            XCTAssertNil(f.db.getCrossLink(id: "link"))
            XCTAssertEqual(f.db.getFrame(id: "frame")?.nodeIDs, ["peer"])
            XCTAssertNotNil(f.db.getNode(id: "peer"))
            XCTAssertFalse(f.store.nodes.contains { $0.id == "node" })
            XCTAssertFalse(f.store.excerpts.contains { $0.id == "excerpt" })
            for var expected in before.cards {
                if expected.sourceExcerptID == "excerpt" { expected.sourceExcerptID = nil }
                if expected.sourceNodeID == "node" { expected.sourceNodeID = nil }
                XCTAssertEqual(f.db.getFlashcard(id: expected.id), expected, "Reviewed cards must be detached, not erased.")
            }
            let after = state(f)
            live(f, "undo"); XCTAssertEqual(state(f), before)
            live(f, "redo"); XCTAssertEqual(state(f), after)
        }
    }

    func testDeletePreservesParentChildMapAndSharedExcerptNodes() async throws {
        for reason in ["child", "child-map", "shared-excerpt", "merged-excerpt"] {
            try await withFixture { f in
                if reason == "child" || reason == "child-map" {
                    var peer = try XCTUnwrap(f.db.getNode(id: "peer"))
                    if reason == "child" { peer.parentID = "node" }
                    else { peer.childMindMapOwnerID = "node" }
                    try f.db.upsertNode(peer)
                } else {
                    let extra = Excerpt(id: "extra", studySetID: f.study.id, documentID: f.document.id,
                        pageIndex: 0, text: "Another source", linkedNodeID: reason == "shared-excerpt" ? "node" : nil)
                    try f.db.upsertExcerpt(extra)
                    if reason == "merged-excerpt" {
                        var node = try XCTUnwrap(f.db.getNode(id: "node"))
                        node.mergedExcerptIDs = [extra.id]
                        try f.db.upsertNode(node)
                    }
                }
                f.store.reloadActiveStudySetContents(for: f.study)
                let before = state(f)
                live(f, "excerpt-delete", id: "excerpt")
                let survivingNode = try XCTUnwrap(f.db.getNode(id: "node"), reason)
                if reason == "merged-excerpt" {
                    XCTAssertEqual(survivingNode.excerptID, "extra", "Deleting primary excerpt must promote surviving merged excerpt")
                    XCTAssertTrue(survivingNode.mergedExcerptIDs.isEmpty, "Promoted merged excerpt must be removed from mergedExcerptIDs")
                    XCTAssertEqual(f.db.getExcerpt(id: "extra")?.linkedNodeID, "node", "Promoted excerpt must maintain symmetric linkedNodeID")
                } else {
                    XCTAssertNil(survivingNode.excerptID, reason)
                }
                XCTAssertEqual(f.db.getFlashcard(id: "node-card")?.sourceNodeID, "node", reason)
                XCTAssertNil(f.db.getFlashcard(id: "excerpt-card")?.sourceExcerptID)
                XCTAssertNotNil(f.db.getCrossLink(id: "link"), reason)
                XCTAssertEqual(f.db.getFrame(id: "frame")?.nodeIDs, ["node", "peer"])
                let after = state(f)
                live(f, "undo"); XCTAssertEqual(state(f), before, reason)
                live(f, "redo"); XCTAssertEqual(state(f), after, reason)
            }
        }
    }

    func testWrongOwnersAndInvalidColorsCannotMutateOrConsumeAnotherOwnersUndo() async throws {
        try await withFixture { f in
            let foreignStudy = StudySet(title: "Foreign", documentIDs: [f.document.id], activeDocumentID: f.document.id)
            try f.db.upsertStudySet(foreignStudy)
            try f.db.upsertExcerpt(Excerpt(id: "foreign", studySetID: foreignStudy.id, documentID: f.document.id, pageIndex: 0, text: "Foreign"))
            for (id, documentID) in [("local-a", f.document.id), ("local-b", f.otherDocument.id)] {
                try f.db.upsertExcerpt(Excerpt(id: id, studySetID: "", documentID: documentID, pageIndex: 0, text: id, colorIndex: 2))
            }
            let before = state(f)
            let foreignBefore = f.db.getExcerpt(id: "foreign")
            for id in ["foreign", "local-a", "missing"] {
                live(f, "excerpt-recolor", id: id, color: "9", succeeds: false)
                live(f, "excerpt-delete", id: id, succeeds: false)
            }
            for color in ["-1", "16", "not-a-number"] {
                live(f, "excerpt-recolor", id: "excerpt", color: color, succeeds: false)
            }
            XCTAssertEqual(state(f), before)
            XCTAssertEqual(f.db.getExcerpt(id: "foreign"), foreignBefore)
            XCTAssertEqual(MarginUndoManager.shared.undoStacks[f.study.id]?.count ?? 0, 0)
            f.store.openDocument(f.document)
            let originalLocal = try XCTUnwrap(f.db.getExcerpt(id: "local-a"))
            live(f, "excerpt-recolor", id: "local-a", color: "9")
            for id in ["excerpt", "local-b"] {
                live(f, "excerpt-delete", id: id, succeeds: false)
                live(f, "excerpt-recolor", id: id, color: "6", succeeds: false)
            }
            f.store.openDocument(f.otherDocument)
            live(f, "undo", succeeds: false)
            XCTAssertEqual(f.db.getExcerpt(id: "local-a")?.colorIndex, 9)
            XCTAssertEqual(MarginUndoManager.shared.undoStacks[MarginUndoManager.documentOwnerKey(f.document.id)]?.count, 1)
            f.store.openDocument(f.document)
            live(f, "undo")
            XCTAssertEqual(f.db.getExcerpt(id: "local-a"), originalLocal)
            XCTAssertEqual(state(f), before)
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aexus-v16-excerpt-ipc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let db = try MarginDatabase(path: directory.appendingPathComponent("test.sqlite").path)
        let document = MarginDocument(title: "A", filePath: directory.appendingPathComponent("a.pdf").path, pageCount: 4)
        let otherDocument = MarginDocument(title: "B", filePath: directory.appendingPathComponent("b.pdf").path, pageCount: 4)
        try db.upsertDocument(document); try db.upsertDocument(otherDocument)
        let study = StudySet(title: "Owner", documentIDs: [document.id], activeDocumentID: document.id)
        try db.upsertStudySet(study)
        try db.upsertExcerpt(Excerpt(id: "excerpt", studySetID: study.id, documentID: document.id,
            pageIndex: 0, text: "Retain this source text", rects: [CodableRect(x: 0.1, y: 0.2, width: 0.3, height: 0.04)],
            colorIndex: 2, linkedNodeID: "node", commentText: "Retain this comment"))
        try db.upsertNode(MindMapNode(id: "node", studySetID: study.id, title: "Linked node",
            excerptID: "excerpt", documentID: document.id, colorIndex: 2))
        try db.upsertNode(MindMapNode(id: "peer", studySetID: study.id, title: "Unrelated peer"))
        try db.upsertFrame(MindMapFrame(id: "frame", studySetID: study.id, title: "Frame",
            nodeIDs: ["node", "peer"], rect: CodableRect(x: 0, y: 0, width: 400, height: 300)))
        try db.upsertCrossLink(CrossLink(id: "link", studySetID: study.id, sourceNodeID: "node", targetNodeID: "peer"))
        let sources: [(String, String?, String?)] = [("excerpt-card", nil, "excerpt"), ("node-card", "node", nil), ("unrelated-card", "peer", nil)]
        for (id, nodeID, excerptID) in sources {
            try db.upsertFlashcard(Flashcard(id: id, studySetID: study.id, sourceNodeID: nodeID, sourceExcerptID: excerptID,
                documentID: document.id, pageIndex: 0, frontTitle: "Edited question", frontPrompt: "Custom prompt",
                backContent: "Keep answer", colorIndex: 2, stability: 12, difficulty: 4, reps: 7, state: .review,
                dueAt: Date(timeIntervalSince1970: 1_800_000_000), lastReviewedAt: Date(timeIntervalSince1970: 1_700_000_000),
                isQuestionManuallyEdited: true))
        }
        let store = MarginWorkspaceStore(database: db, preferencePersistencePolicy: .synchronous)
        store.openStudySet(study)
        let history = MarginUndoManager.shared
        history.clearHistory(forStudySetID: study.id)
        defer {
            history.clearHistory(forStudySetID: study.id)
            history.clearHistory(forDocumentID: document.id)
            history.clearHistory(forDocumentID: otherDocument.id)
        }
        var failure: Error?
        do { try body(Fixture(db: db, store: store, study: study, document: document, otherDocument: otherDocument)) }
        catch { failure = error }
        do { try await store.flushPendingPreferences(); try await store.flushPendingReaderProgress() }
        catch { if failure == nil { failure = error } }
        await store.documentIndexingScope.closeAndJoin(cancelPending: true)
        if let failure { throw failure }
    }
}
