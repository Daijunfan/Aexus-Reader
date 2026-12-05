import Foundation
import XCTest
@testable import MarginCore

/// Manager executes this suite; fixture databases never touch the user's library.
final class V15StudySetMergeTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private var document: MarginDocument!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v15-merge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("merge.sqlite").path)
        document = MarginDocument(id: "merge-doc", title: "Shared source", filePath: directory.appendingPathComponent("source.pdf").path, pageCount: 10)
        try database.upsertDocument(document)
    }

    override func tearDownWithError() throws {
        database = nil
        document = nil
        if let directory { try FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    @discardableResult
    private func seed(_ id: String, tags: [String] = []) throws -> StudySet {
        let study = StudySet(id: id, title: id, documentIDs: [document.id], tags: tags)
        try database.upsertStudySet(study)
        let media = directory.appendingPathComponent(id + ".png")
        try Data([0xA1, 0xE0, 0x55]).write(to: media)
        let root = MindMapNode(
            id: id + "-root", studySetID: id, hasChildMindMap: true,
            title: id + " root", imagePath: media.path,
            comments: [CommentBlock(id: id + "-comment", kind: .image, content: "Original comment", imagePath: media.path)]
        )
        let child = MindMapNode(
            id: id + "-child", studySetID: id, parentID: root.id,
            childMindMapOwnerID: root.id, title: id + " child",
            excerptID: id + "-excerpt", mergedExcerptIDs: [id + "-excerpt"],
            documentID: document.id, pageIndex: 2, linkedNodeIDs: [root.id]
        )
        try database.upsertNode(root)
        try database.upsertNode(child)
        try database.upsertExcerpt(Excerpt(
            id: id + "-excerpt", studySetID: id, documentID: document.id, pageIndex: 2,
            text: "answer", imagePath: media.path,
            clozeSpans: [ClozeSpan(id: id + "-cloze", location: 0, length: 6, answerText: "answer")],
            linkedNodeID: child.id, commentText: "Preserve source note"
        ))
        try database.upsertAnnotation(PageAnnotation(
            id: id + "-ink", studySetID: id, documentID: document.id, pageIndex: 2,
            kind: .inkPen, points: [CodablePoint(x: 0.1, y: 0.2), CodablePoint(x: 0.2, y: 0.4)],
            linkedNodeID: child.id
        ))
        try database.upsertFrame(MindMapFrame(
            id: id + "-frame", studySetID: id, childMindMapOwnerID: root.id,
            title: "Frame", nodeIDs: [child.id], rect: CodableRect(x: 0, y: 0, width: 100, height: 100)
        ))
        try database.upsertCrossLink(CrossLink(
            id: id + "-link", studySetID: id, sourceNodeID: root.id, targetNodeID: child.id, label: "Association"
        ))
        try database.upsertFlashcard(Flashcard(
            id: id + "-card", studySetID: id, deckName: "Preserved deck",
            sourceNodeID: child.id, sourceExcerptID: id + "-excerpt", documentID: document.id, pageIndex: 2,
            frontTitle: "Question", frontPrompt: "Prompt", backContent: "Answer", imagePath: media.path,
            stability: 12.5, difficulty: 4.2, scheduledDays: 13, reps: 7, lapses: 1, state: .review,
            dueAt: Date(timeIntervalSince1970: 1_900_000_000), lastReviewedAt: Date(timeIntervalSince1970: 1_899_000_000)
        ))
        try database.insertReviewLog(ReviewLog(
            id: id + "-log", cardID: id + "-card", studySetID: id, rating: .good,
            stateBefore: .review, stabilityBefore: 10, stabilityAfter: 12.5,
            difficultyBefore: 4.5, difficultyAfter: 4.2, scheduledDays: 13,
            reviewedAt: Date(timeIntervalSince1970: 1_899_000_000)
        ))
        return try XCTUnwrap(database.getStudySet(id: id))
    }

    func testMergeRemapsCompleteGraphAndPreservesSourcesAndMedia() throws {
        let first = try seed("merge-a", tags: ["shared", "alpha"])
        let second = try seed("merge-b", tags: ["shared", "beta"])
        let originalNodes = database.listNodes(studySetID: first.id)
        let originalCards = database.listFlashcards(studySetID: first.id)
        let originalLogs = database.listReviewLogs(studySetID: first.id)
        let result = try MarginStudySetMergeService.merge(sourceStudySetIDs: [first.id, second.id], title: "Combined", in: database)
        let target = result.studySet
        XCTAssertEqual(target.title, "Combined")
        XCTAssertEqual(target.documentIDs, [document.id])
        XCTAssertEqual(target.tags, ["shared", "alpha", "beta"])
        XCTAssertEqual(result.nodeCount, 4)
        XCTAssertEqual(result.excerptCount, 2)
        XCTAssertEqual(result.annotationCount, 2)
        XCTAssertEqual(result.frameCount, 2)
        XCTAssertEqual(result.crossLinkCount, 2)
        XCTAssertEqual(result.flashcardCount, 2)
        XCTAssertEqual(result.reviewLogCount, 2)
        XCTAssertEqual(result.omittedInvalidReferenceCount, 0)
        XCTAssertNotEqual(target.id, first.id)
        XCTAssertNotEqual(target.id, second.id)

        let nodes = database.listNodes(studySetID: target.id)
        let nodeIDs = Set(nodes.map(\.id))
        let excerpts = database.listExcerpts(studySetID: target.id)
        let excerptIDs = Set(excerpts.map(\.id))
        let cards = database.listFlashcards(studySetID: target.id)
        let cardIDs = Set(cards.map(\.id))
        XCTAssertEqual(nodeIDs.count, 4)
        XCTAssertTrue(nodeIDs.isDisjoint(with: Set(originalNodes.map(\.id))))
        for node in nodes {
            if let parent = node.parentID { XCTAssertTrue(nodeIDs.contains(parent)) }
            if let owner = node.childMindMapOwnerID { XCTAssertTrue(nodeIDs.contains(owner)) }
            if let excerpt = node.excerptID { XCTAssertTrue(excerptIDs.contains(excerpt)) }
            XCTAssertTrue(Set(node.mergedExcerptIDs).isSubset(of: excerptIDs))
            XCTAssertTrue(Set(node.linkedNodeIDs).isSubset(of: nodeIDs))
            for comment in node.comments {
                XCTAssertFalse(comment.id.hasSuffix("-comment"))
                XCTAssertEqual(comment.content, "Original comment")
                XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(comment.imagePath)))
            }
        }
        for excerpt in excerpts {
            XCTAssertTrue(nodeIDs.contains(try XCTUnwrap(excerpt.linkedNodeID)))
            XCTAssertEqual(excerpt.commentText, "Preserve source note")
            XCTAssertFalse(excerpt.clozeSpans[0].id.hasSuffix("-cloze"))
        }
        for annotation in database.listAnnotations(studySetID: target.id) {
            XCTAssertTrue(nodeIDs.contains(try XCTUnwrap(annotation.linkedNodeID)))
        }
        for frame in database.listFrames(studySetID: target.id) {
            XCTAssertTrue(nodeIDs.contains(try XCTUnwrap(frame.childMindMapOwnerID)))
            XCTAssertTrue(Set(frame.nodeIDs).isSubset(of: nodeIDs))
            XCTAssertEqual(frame.rect.y, 0, "Child-map coordinates stay local to their scope.")
        }
        for link in database.listCrossLinks(studySetID: target.id) {
            XCTAssertTrue(nodeIDs.contains(link.sourceNodeID))
            XCTAssertTrue(nodeIDs.contains(link.targetNodeID))
        }
        for card in cards {
            XCTAssertTrue(nodeIDs.contains(try XCTUnwrap(card.sourceNodeID)))
            XCTAssertTrue(excerptIDs.contains(try XCTUnwrap(card.sourceExcerptID)))
            XCTAssertEqual(card.reps, 7)
            XCTAssertEqual(card.stability, 12.5)
            XCTAssertEqual(card.dueAt, Date(timeIntervalSince1970: 1_900_000_000))
            XCTAssertEqual(card.deckName, "Preserved deck")
        }
        for log in database.listReviewLogs(studySetID: target.id) { XCTAssertTrue(cardIDs.contains(log.cardID)) }
        XCTAssertEqual(database.listNodes(studySetID: first.id), originalNodes)
        XCTAssertEqual(database.listFlashcards(studySetID: first.id), originalCards)
        XCTAssertEqual(database.listReviewLogs(studySetID: first.id), originalLogs)
        XCTAssertEqual(database.getStudySet(id: first.id), first)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("merge-a.png")), Data([0xA1, 0xE0, 0x55]))
        let roots = nodes.filter { $0.childMindMapOwnerID == nil }.sorted { $0.y < $1.y }
        XCTAssertGreaterThanOrEqual(roots[1].y, roots[0].y + roots[0].height + 96)
    }

    func testSingleSourceCloneDeduplicatesInputAndPersistsReviewHistory() throws {
        let source = try seed("clone-source")
        let result = try MarginStudySetMergeService.merge(sourceStudySetIDs: [source.id, source.id], in: database)
        XCTAssertEqual(result.sourceStudySetIDs, [source.id])
        XCTAssertEqual(result.studySet.title, "clone-source 副本")
        XCTAssertEqual(result.nodeCount, 2)
        let reopened = try MarginDatabase(path: directory.appendingPathComponent("merge.sqlite").path)
        XCTAssertEqual(reopened.getStudySet(id: result.studySet.id), result.studySet)
        let card = try XCTUnwrap(reopened.listFlashcards(studySetID: result.studySet.id).first)
        let log = try XCTUnwrap(reopened.listReviewLogs(studySetID: result.studySet.id).first)
        XCTAssertEqual(log.cardID, card.id)
        XCTAssertEqual(card.lastReviewedAt, log.reviewedAt)
        XCTAssertEqual(card.reps, 7)
        XCTAssertNotEqual(log.id, "clone-source-log")
        XCTAssertEqual(reopened.listReviewLogs(studySetID: source.id).count, 1)
    }

    func testMissingOrTrashedSourceAndMissingDocumentLeaveNoTarget() throws {
        let valid = try seed("valid")
        var trashed = StudySet(id: "trashed", title: "Trashed", documentIDs: [document.id])
        trashed.isTrashed = true
        try database.upsertStudySet(trashed)
        let originalCount = database.listStudySets(includeTrashed: true).count
        for ids in [[valid.id, "missing"], [valid.id, trashed.id], []] {
            XCTAssertThrowsError(try MarginStudySetMergeService.merge(sourceStudySetIDs: ids, in: database))
            XCTAssertEqual(database.listStudySets(includeTrashed: true).count, originalCount)
        }
        XCTAssertThrowsError(try MarginStudySetMergeService.merge(sourceStudySetIDs: [valid.id], title: " \n", in: database))
        let broken = StudySet(id: "broken", title: "Broken", documentIDs: ["missing-document"])
        try database.upsertStudySet(broken)
        XCTAssertThrowsError(try MarginStudySetMergeService.merge(sourceStudySetIDs: [valid.id, broken.id], in: database))
        XCTAssertEqual(database.listStudySets(includeTrashed: true).count, originalCount + 1)
    }

    func testClonePreservesCoverPreferenceButMultiSourceMergeKeepsDefault() throws {
        let first = try seed("cover-first")
        let second = try seed("cover-second")
        let prefix = "mn4.studySet.coverPaletteIndex."
        database.setSetting("3", forKey: prefix + first.id)
        database.setSetting("1", forKey: prefix + second.id)
        let clone = try MarginStudySetMergeService.merge(sourceStudySetIDs: [first.id], in: database)
        XCTAssertEqual(database.getSetting(forKey: prefix + clone.studySet.id), "3")
        XCTAssertEqual(database.getSetting(forKey: prefix + first.id), "3")
        let merged = try MarginStudySetMergeService.merge(sourceStudySetIDs: [first.id, second.id], in: database)
        XCTAssertNil(database.getSetting(forKey: prefix + merged.studySet.id))
        let reopened = try MarginDatabase(path: directory.appendingPathComponent("merge.sqlite").path)
        XCTAssertEqual(reopened.getSetting(forKey: prefix + clone.studySet.id), "3")
        XCTAssertNil(reopened.getSetting(forKey: prefix + merged.studySet.id))
    }

    func testRejectedCloneCoverPreferenceRollsBackDestination() throws {
        let source = try seed("cover-rollback")
        let sourceKey = "mn4.studySet.coverPaletteIndex." + source.id
        database.setSetting("4", forKey: sourceKey)
        try database.executeRaw("""
            CREATE TRIGGER v15_reject_clone_cover BEFORE INSERT ON app_kv
            WHEN NEW.key LIKE 'mn4.studySet.coverPaletteIndex.%'
            AND NEW.key != 'mn4.studySet.coverPaletteIndex.cover-rollback'
            BEGIN SELECT RAISE(ABORT, 'v15 cover preference rejection'); END;
            """)
        XCTAssertThrowsError(try MarginStudySetMergeService.merge(sourceStudySetIDs: [source.id], in: database)) { error in
            guard case MarginStudySetMergeError.coverPreferencePersistenceFailed = error else {
                return XCTFail("Expected preference persistence failure, got \(error)")
            }
        }
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [source.id])
        XCTAssertEqual(database.listFlashcards().map(\.id), ["cover-rollback-card"])
        XCTAssertEqual(database.getSetting(forKey: sourceKey), "4")
    }

    func testLateSQLiteFailureRollsBackNewStudyAndCopiedRecords() throws {
        let source = try seed("rollback-source")
        try database.executeRaw("""
            CREATE TRIGGER v15_reject_merge_card BEFORE INSERT ON flashcards
            WHEN NEW.study_set_id != 'rollback-source'
            BEGIN SELECT RAISE(ABORT, 'v15 merge rollback'); END;
            """)
        XCTAssertThrowsError(try MarginStudySetMergeService.merge(sourceStudySetIDs: [source.id], in: database))
        XCTAssertEqual(database.listStudySets(includeTrashed: true).map(\.id), [source.id])
        XCTAssertEqual(database.listFlashcards().map(\.id), ["rollback-source-card"])
        XCTAssertEqual(database.listReviewLogs().map(\.id), ["rollback-source-log"])
        XCTAssertEqual(database.listNodes(studySetID: source.id).count, 2)
        XCTAssertEqual(database.listExcerpts(studySetID: source.id).count, 1)
    }

    func testOrphanReferencesAreOmittedAndParentCycleIsBroken() throws {
        let source = StudySet(id: "orphan-source", title: "Orphan source", documentIDs: [document.id])
        try database.upsertStudySet(source)
        try database.upsertNode(MindMapNode(id: "cycle-a", studySetID: source.id, parentID: "cycle-b", title: "A"))
        try database.upsertNode(MindMapNode(id: "cycle-b", studySetID: source.id, parentID: "cycle-a", title: "B"))
        try database.upsertNode(MindMapNode(id: "orphan-node", studySetID: source.id, parentID: "deleted-parent", title: "Orphan", linkedNodeIDs: ["deleted-node"]))
        try database.upsertCrossLink(CrossLink(studySetID: source.id, sourceNodeID: "cycle-a", targetNodeID: "deleted-node"))
        try database.insertReviewLog(ReviewLog(
            cardID: "deleted-card", studySetID: source.id, rating: .good, stateBefore: .review,
            stabilityBefore: 1, stabilityAfter: 2, difficultyBefore: 5, difficultyAfter: 5, scheduledDays: 2
        ))
        let result = try MarginStudySetMergeService.merge(sourceStudySetIDs: [source.id], in: database)
        XCTAssertEqual(result.nodeCount, 3)
        XCTAssertEqual(result.crossLinkCount, 0)
        XCTAssertEqual(result.reviewLogCount, 0)
        XCTAssertGreaterThanOrEqual(result.omittedInvalidReferenceCount, 5)
        let nodes = database.listNodes(studySetID: result.studySet.id)
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for node in nodes {
            var visited = Set<String>()
            var current: MindMapNode? = node
            while let item = current {
                guard visited.insert(item.id).inserted else { XCTFail("Copied graph contains a parent cycle"); break }
                if let parent = item.parentID { XCTAssertNotNil(byID[parent]) }
                current = item.parentID.flatMap { byID[$0] }
            }
            XCTAssertTrue(node.linkedNodeIDs.isEmpty)
        }
        XCTAssertEqual(database.getNode(id: "orphan-node")?.parentID, "deleted-parent", "Source data must remain unchanged.")
    }
}
