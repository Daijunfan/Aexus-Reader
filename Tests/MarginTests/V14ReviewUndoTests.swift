import Foundation
import XCTest
@testable import MarginCore
@testable import ReviewEngine

/// Uses isolated SQLite connections to exercise grading undo across external writes.
final class V14ReviewUndoTests: XCTestCase {
    private var directory: URL!
    private var database: MarginDatabase!
    private let scheduler = FSRSv5Scheduler()
    private let studyID = "v14-review-undo-study"
    private let nodeID = "v14-review-undo-node"
    private let cardID = "v14-review-undo-card"
    private let reviewTime = Date(timeIntervalSince1970: 1_800_000_000.123456)

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-review-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
        try database.upsertStudySet(StudySet(id: studyID, title: "Review undo fixture"))
        try database.upsertNode(MindMapNode(
            id: nodeID,
            studySetID: studyID,
            title: "Original question",
            bodyText: "Original source answer",
            tags: ["original"]
        ))
        let card = Flashcard(
            id: cardID,
            studySetID: studyID,
            deckName: "Undo fixture",
            sourceNodeID: nodeID,
            questionMode: .titleToContent,
            frontTitle: "Original question",
            frontPrompt: "Original question",
            backContent: "Original source answer",
            tags: ["original"],
            stability: 12.5,
            difficulty: 4.25,
            elapsedDays: 3,
            scheduledDays: 7.25,
            reps: 8,
            lapses: 1,
            state: .review,
            sm2EaseFactor: 2.65,
            sm2Interval: 7.25,
            dueAt: reviewTime.addingTimeInterval(-120.234567),
            lastReviewedAt: reviewTime.addingTimeInterval(-3 * 86_400),
            createdAt: reviewTime.addingTimeInterval(-30 * 86_400)
        )
        try database.upsertFlashcard(card)
        try database.insertReviewLog(ReviewLog(
            id: "v14-review-undo-history",
            cardID: cardID,
            studySetID: studyID,
            rating: .good,
            stateBefore: .review,
            stabilityBefore: 10,
            stabilityAfter: card.stability,
            difficultyBefore: 4.5,
            difficultyAfter: card.difficulty,
            scheduledDays: card.scheduledDays,
            durationMs: 1200,
            reviewedAt: reviewTime.addingTimeInterval(-3 * 86_400)
        ))
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try FileManager.default.removeItem(at: directory)
        }
        directory = nil
        try super.tearDownWithError()
    }

    func testImmediateUndoWithFractionalDatesRestoresPreviousCardAndHistory() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let result = try scheduler.applyReview(
            card: previousCard,
            rating: .good,
            durationMs: 875,
            now: reviewTime,
            in: database
        )
        XCTAssertEqual(result.undo.insertedLog.reviewedAt, reviewTime)
        XCTAssertEqual(storedLogs().count, previousLogs.count + 1)
        XCTAssertNotEqual(try storedCard(), previousCard)

        try scheduler.undoReview(result.undo, in: database)

        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    func testPersistedUndoSnapshotWithFractionalDatesRestoresPreviousState() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let snapshot = try grade()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let persistedSnapshot = try decoder.decode(
            ReviewUndoSnapshot.self,
            from: encoder.encode(snapshot)
        )

        try scheduler.undoReview(persistedSnapshot, in: database)

        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    func testExternalSourceRefreshRejectsStaleUndoWithoutOverwritingContentOrHistory() throws {
        let snapshot = try grade()
        let gradedCard = try storedCard()
        let gradedLogs = storedLogs()
        let external = try externalConnection()
        var source = try XCTUnwrap(external.getNode(id: nodeID))
        source.title = "Updated source question"
        source.bodyText = "Updated source answer from another connection"
        source.tags = ["refreshed"]
        try external.upsertNode(source)
        let refreshed = try FlashcardDeckGenerator.refreshExistingCards(
            cardIDs: [cardID],
            in: external
        )
        XCTAssertEqual(refreshed.updatedCardIDs, [cardID])
        let refreshedCard = try storedCard()
        XCTAssertEqual(refreshedCard.frontTitle, source.title)
        XCTAssertEqual(refreshedCard.backContent, source.bodyText)
        XCTAssertEqual(refreshedCard.dueAt, gradedCard.dueAt)
        XCTAssertEqual(refreshedCard.lastReviewedAt, gradedCard.lastReviewedAt)
        XCTAssertEqual(refreshedCard.reps, gradedCard.reps)
        XCTAssertEqual(refreshedCard.stability, gradedCard.stability)
        XCTAssertEqual(storedLogs(), gradedLogs)

        XCTAssertThrowsError(try scheduler.undoReview(snapshot, in: database))

        XCTAssertEqual(try storedCard(), refreshedCard)
        XCTAssertEqual(storedLogs(), gradedLogs)
        XCTAssertEqual(database.listFlashcards(studySetID: studyID).map(\.id), [cardID])
        XCTAssertEqual(external.getNode(id: nodeID)?.bodyText, source.bodyText)
    }

    func testDeletedCardRejectsUndoWithoutResurrectionOrLogDeletion() throws {
        let snapshot = try grade()
        let external = try externalConnection()
        try external.deleteFlashcard(id: cardID)
        let logsAfterDeletion = storedLogs()
        XCTAssertNil(database.getFlashcard(id: cardID))

        XCTAssertThrowsError(try scheduler.undoReview(snapshot, in: database))

        XCTAssertNil(database.getFlashcard(id: cardID))
        XCTAssertEqual(storedLogs(), logsAfterDeletion)
        XCTAssertNotNil(external.getNode(id: nodeID))
    }

    func testLaterGradeRejectsOlderUndoWithoutConsumingEitherReview() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let first = try grade()
        let afterFirstCard = try storedCard()
        let afterFirstLogs = storedLogs()
        let external = try externalConnection()
        let second = try scheduler.applyReview(
            card: XCTUnwrap(external.getFlashcard(id: cardID)),
            rating: .hard,
            durationMs: 1600,
            now: reviewTime.addingTimeInterval(3600.345678),
            in: external
        )
        let afterSecondCard = try storedCard()
        let afterSecondLogs = storedLogs()

        XCTAssertThrowsError(try scheduler.undoReview(first, in: database))
        XCTAssertEqual(try storedCard(), afterSecondCard)
        XCTAssertEqual(storedLogs(), afterSecondLogs)

        // Rejection leaves both review records usable in their valid undo order.
        try scheduler.undoReview(second.undo, in: database)
        XCTAssertEqual(try storedCard(), afterFirstCard)
        XCTAssertEqual(storedLogs(), afterFirstLogs)
        try scheduler.undoReview(first, in: database)
        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    func testChangedInsertedLogRejectsUndoAndCanBeRetriedAfterConflictIsResolved() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let snapshot = try grade()
        let gradedCard = try storedCard()
        let insertedLog = try XCTUnwrap(storedLogs().first { $0.id == snapshot.insertedLog.id })
        var changedLog = insertedLog
        changedLog.durationMs += 250
        let external = try externalConnection()
        try external.insertReviewLog(changedLog)
        let changedLogs = storedLogs()

        XCTAssertThrowsError(try scheduler.undoReview(snapshot, in: database))
        XCTAssertEqual(try storedCard(), gradedCard)
        XCTAssertEqual(storedLogs(), changedLogs)

        try external.insertReviewLog(insertedLog)
        try scheduler.undoReview(snapshot, in: database)
        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    func testMissingInsertedLogRejectsUndoWithoutChangingCardOrRemainingHistory() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let snapshot = try grade()
        let gradedCard = try storedCard()
        let insertedLog = try XCTUnwrap(storedLogs().first { $0.id == snapshot.insertedLog.id })
        let external = try externalConnection()
        let escapedLogID = insertedLog.id.replacingOccurrences(of: "'", with: "''")
        try external.executeRaw("DELETE FROM review_logs WHERE id = '\(escapedLogID)';")
        let remainingLogs = storedLogs()
        XCTAssertEqual(remainingLogs, previousLogs)

        XCTAssertThrowsError(try scheduler.undoReview(snapshot, in: database))
        XCTAssertEqual(try storedCard(), gradedCard)
        XCTAssertEqual(storedLogs(), remainingLogs)

        try external.insertReviewLog(insertedLog)
        try scheduler.undoReview(snapshot, in: database)
        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    func testSecondUndoRejectsWithoutChangingRestoredState() throws {
        let previousCard = try storedCard()
        let previousLogs = storedLogs()
        let snapshot = try grade()
        try scheduler.undoReview(snapshot, in: database)
        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)

        XCTAssertThrowsError(try scheduler.undoReview(snapshot, in: database))

        XCTAssertEqual(try storedCard(), previousCard)
        XCTAssertEqual(storedLogs(), previousLogs)
    }

    private func storedCard() throws -> Flashcard {
        try XCTUnwrap(database.getFlashcard(id: cardID))
    }

    private func storedLogs() -> [ReviewLog] {
        database.listReviewLogs(studySetID: studyID).sorted { $0.id < $1.id }
    }

    private func externalConnection() throws -> MarginDatabase {
        try MarginDatabase(path: database.databasePath)
    }

    private func grade() throws -> ReviewUndoSnapshot {
        let result = try scheduler.applyReview(
            card: storedCard(),
            rating: .good,
            durationMs: 875,
            now: reviewTime,
            in: database
        )
        return result.undo
    }
}
