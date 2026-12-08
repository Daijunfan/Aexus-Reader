import CoreGraphics
import AexusCore
import ReviewEngine
import XCTest
import MindMapCore

final class NativeExcerptReviewIdentityTests: XCTestCase {
    func testRegenerationRetainsNativeCaptureIdentityProgressLogsAndManualQuestion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("paper.pdf")
        var box = CGRect(x: 0, y: 0, width: 180, height: 240)
        let pdf = try XCTUnwrap(CGContext(path as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.stroke(CGRect(x: 30, y: 40, width: 70, height: 30))
        pdf.endPDFPage()
        pdf.closePDF()

        let db = try AexusDatabase(path: folder.appendingPathComponent("library.sqlite").path)
        let document = AexusDocument(title: "Paper", filePath: path.path, format: .pdf)
        try db.upsertDocument(document)
        let study = StudySet(title: "Native review", documentIDs: [document.id])
        try db.upsertStudySet(study)
        _ = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db)
        let topicID = UUID()
        var excerpt = Excerpt(studySetID: study.id, documentID: document.id, pageIndex: 0, text: "A useful fact",
                              clozeSpans: [.init(clozeIndex: 1, location: 2, length: 6, answerText: "useful")],
                              linkedNodeID: topicID.uuidString)
        try db.upsertExcerpt(excerpt)
        var native = try StudyMindMapMigration.openWorkbook(studyID: study.id, database: db)
        XCTAssertEqual(StudyMindMapMigration.excerptIDs(for: try XCTUnwrap(native.workbook.sheets[0].find(topicID))), [excerpt.id])
        native.workbook.sheets[0].root.children.append(Topic(title: "A manual topic outside the review deck"))
        try StudyMindMapMigration.saveCommandWorkbook(native.workbook, studyID: study.id, expectedRevision: native.revision, database: db)
        XCTAssertNil(db.getNode(id: topicID.uuidString))

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let options = DeckGenerationOptions(studySetID: study.id, deckName: "Stable", preferredModeForPlainCards: .cloze,
                                            splitMultiClozeIntoSeparateCards: true, onlyEmphasisOrCloze: true)
        func generate(_ offset: Double) throws -> DeckGenerationSummary {
            try FlashcardDeckGenerator.generateDeck(options: options, in: db, now: start.addingTimeInterval(offset))
        }
        let first = try generate(0)
        XCTAssertEqual(first.createdCount, 1)
        let original = try XCTUnwrap(first.generatedCards.first)
        XCTAssertEqual(original.sourceExcerptID, excerpt.id)
        XCTAssertEqual(original.sourceNodeID, topicID.uuidString)
        XCTAssertEqual(try generate(1).generatedCards.map(\.id), [original.id])
        XCTAssertEqual(db.listFlashcards(studySetID: study.id).count, 1)

        let scheduler = FSRSv5Scheduler.load(from: db)
        func grade(_ card: Flashcard, offset: Double) throws -> Flashcard {
            let result = scheduler.schedule(card: card, rating: .good, now: start.addingTimeInterval(offset))
            try db.upsertFlashcard(result.updatedCard)
            try db.insertReviewLog(result.reviewLog)
            return result.updatedCard
        }
        _ = try grade(grade(original, offset: 5), offset: 86_400)
        let progressed = try XCTUnwrap(db.getFlashcard(id: original.id))
        // A library from the affected release may have two separately reviewed copies.
        var duplicate = original
        duplicate.id = UUID().uuidString
        _ = try grade(duplicate, offset: 9)
        let historyIDs = Set(db.listReviewLogs(studySetID: study.id).map(\.id))
        XCTAssertEqual(historyIDs.count, 3)

        excerpt.tags = ["updated source"]
        try db.upsertExcerpt(excerpt)
        let refreshed = try generate(100_000)
        XCTAssertEqual(refreshed.createdCount, 0)
        XCTAssertEqual(refreshed.generatedCards.map(\.id), [original.id])
        XCTAssertEqual(db.listFlashcards(studySetID: study.id).count, 1)
        var card = try XCTUnwrap(db.getFlashcard(id: original.id))
        XCTAssertEqual(card.tags, excerpt.tags)
        XCTAssertEqual(card.dueAt, progressed.dueAt)
        XCTAssertEqual(card.reps, progressed.reps)
        XCTAssertEqual(card.stability, progressed.stability)
        XCTAssertEqual(card.difficulty, progressed.difficulty)
        XCTAssertNil(db.getFlashcard(id: duplicate.id))
        let logs = db.listReviewLogs(studySetID: study.id)
        XCTAssertEqual(Set(logs.map(\.id)), historyIDs)
        XCTAssertEqual(Set(logs.map(\.cardID)), [original.id])

        card.frontTitle = "My question"
        card.frontPrompt = "Keep my wording"
        card.isQuestionManuallyEdited = true
        try db.upsertFlashcard(card)
        _ = try generate(200_000)
        let kept = try XCTUnwrap(db.getFlashcard(id: original.id))
        XCTAssertEqual(kept.frontTitle, card.frontTitle)
        XCTAssertEqual(kept.frontPrompt, card.frontPrompt)
        XCTAssertEqual(kept.dueAt, card.dueAt)
        XCTAssertEqual(Set(db.listReviewLogs(studySetID: study.id).map(\.id)), historyIDs)
        XCTAssertEqual(db.listFlashcards(studySetID: study.id).map(\.id), [original.id])
        let ordinary = try FlashcardDeckGenerator.generateDeck(options: .init(studySetID: study.id, deckName: "Ordinary"), in: db)
        XCTAssertEqual(ordinary.generatedCards.map(\.sourceExcerptID), [excerpt.id])
    }
}
