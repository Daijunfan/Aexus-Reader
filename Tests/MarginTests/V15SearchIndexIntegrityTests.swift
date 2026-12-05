import Foundation
import XCTest
@testable import MarginCore

/// Real owner records distinguish searchable user content from stale index rows.
final class V15SearchIndexIntegrityTests: XCTestCase {
    private func withDatabase(_ body: (MarginDatabase) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v15-search-integrity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
            try withExtendedLifetime(database) { try body(database) }
        }
    }

    private func plans() throws -> [MarginSearchQueryPlan] {
        [try MarginSearchQueryPlan(query: "needle"),
         try MarginSearchQueryPlan(literalText: "文")]
    }

    func testMissingAndTrashedDocumentsCannotConsumeEitherSearchLimit() throws {
        try withDatabase { database in
            let active = MarginDocument(id: "zz-active", title: "Owner fixture", filePath: "/fixture/live.pdf", pageCount: 1)
            var trashed = MarginDocument(id: "00-trash", title: "Owner fixture", filePath: "/fixture/trash.pdf", pageCount: 8)
            try database.upsertDocument(active)
            try database.upsertDocument(trashed)
            for page in 0..<8 {
                try database.upsertDocumentPageText(documentID: trashed.id, documentTitle: trashed.title,
                                                    pageIndex: page, rawText: "needle 前缀中文阅读")
                try database.indexFTS(kind: .documentPage, entityID: "00-orphan-\(page)",
                                      documentID: "missing-source", pageIndex: page,
                                      title: "Owner fixture", body: "needle 前缀中文阅读")
            }
            trashed.isTrashed = true
            try database.upsertDocument(trashed)
            try database.upsertDocumentPageText(documentID: active.id, documentTitle: active.title,
                                                pageIndex: 0, rawText: "needle 前缀中文阅读")
            for plan in try plans() {
                let hits = try database.searchFTSValidated(plan: plan, kinds: [.documentPage], limit: 1)
                XCTAssertEqual(hits.map(\.documentID), [active.id])
            }
        }
    }

    func testGraphAndCardsRequireAnActiveStudyButNotTheirOldSourceDocument() throws {
        try withDatabase { database in
            let active = StudySet(id: "active-study", title: "Live study")
            var trashed = StudySet(id: "trash-study", title: "Trashed study")
            trashed.isTrashed = true
            try database.upsertStudySet(active)
            try database.upsertStudySet(trashed)
            for kind in [SearchHitKind.mindMapNode, .comment, .flashcard] {
                for owner in ["missing-study", trashed.id, ""] {
                    try database.indexFTS(kind: kind, entityID: "00-\(kind.rawValue)-\(owner)",
                                          studySetID: owner, documentID: "missing-source",
                                          title: "Same", body: "needle 前缀中文阅读")
                }
                let visibleID = "zz-\(kind.rawValue)"
                try database.indexFTS(kind: kind, entityID: visibleID,
                                      studySetID: active.id, documentID: "missing-source",
                                      title: "Same", body: "needle 前缀中文阅读")
                for plan in try plans() {
                    let hits = try database.searchFTSValidated(plan: plan, kinds: [kind], limit: 1)
                    XCTAssertEqual(hits.map(\.entityID), [visibleID], kind.rawValue)
                }
            }
        }
    }

    func testDocumentLocalNotesRemainSearchableAndOrphanStudyNotesDoNot() throws {
        try withDatabase { database in
            let document = MarginDocument(id: "document", title: "Owner", filePath: "/fixture/document.pdf")
            try database.upsertDocument(document)
            for owner in ["", "missing-study"] {
                try database.upsertExcerpt(Excerpt(
                    id: owner.isEmpty ? "zz-document-note" : "00-orphan-study-note",
                    studySetID: owner, documentID: document.id, pageIndex: 0,
                    text: "needle 前缀中文阅读"
                ))
            }
            for plan in try plans() {
                let hits = try database.searchFTSValidated(plan: plan, kinds: [.excerpt], limit: 1)
                XCTAssertEqual(hits.map(\.entityID), ["zz-document-note"])
            }
        }
    }

    func testRenameRetitlesPagesBeyondTwoHundredWithoutRetitlingOCRNotes() throws {
        try withDatabase { database in
            var document = MarginDocument(id: "book", title: "OldTitle", filePath: "/fixture/book.pdf", pageCount: 600)
            try database.upsertDocument(document)
            for page in [0, 450, 599] {
                try database.upsertDocumentPageText(documentID: document.id, documentTitle: document.title,
                                                    pageIndex: page, rawText: "rawneedle", ocrText: "ocrneedle")
            }
            let note = Excerpt(id: "ocr-note", studySetID: "", documentID: document.id, pageIndex: 450,
                               kind: .ocrText, text: "Personal OCR note", ocrText: "ocrneedle")
            try database.upsertExcerpt(note)
            let persistedNote = try XCTUnwrap(database.getExcerpt(id: note.id))
            document.title = "NewTitle"
            try database.upsertDocument(document)
            let hits = try database.searchFTSValidated(query: "rawneedle OR ocrneedle", limit: 20)
            let titles = Dictionary(uniqueKeysWithValues: hits.map { ($0.entityID, $0.title) })
            for page in [0, 450, 599] {
                XCTAssertEqual(titles["book#p\(page)"], "NewTitle · P.\(page + 1)")
                XCTAssertEqual(titles["book#ocr\(page)"], "NewTitle · OCR P.\(page + 1)")
            }
            XCTAssertEqual(titles[note.id], "Personal OCR note")
            XCTAssertEqual(database.getExcerpt(id: note.id), persistedNote)
            XCTAssertTrue(try database.searchFTSValidated(query: "OldTitle").isEmpty)
        }
    }

    func testLateIndexerCannotRestoreTheTitleFromBeforeRename() throws {
        try withDatabase { database in
            var document = MarginDocument(id: "book", title: "OldTitle", filePath: "/fixture/book.pdf", pageCount: 600)
            try database.upsertDocument(document)
            document.title = "NewTitle"
            try database.upsertDocument(document)
            try database.upsertDocumentPageText(documentID: document.id, documentTitle: "OldTitle",
                                                pageIndex: 499, rawText: "lateindexneedle", ocrText: "lateocrneedle")
            let hits = try database.searchFTSValidated(query: "lateindexneedle OR lateocrneedle", limit: 10)
            XCTAssertEqual(Set(hits.map(\.title)), ["NewTitle · P.500", "NewTitle · OCR P.500"])
        }
    }

    func testCompleteReplacementClearsEmptyAndStalePagesButKeepsOCRNotes() throws {
        try withDatabase { database in
            let document = MarginDocument(id: "book", title: "Reader", filePath: "/fixture/book.md", pageCount: 4)
            try database.upsertDocument(document)
            for page in [0, 3] {
                try database.upsertDocumentPageText(documentID: document.id, documentTitle: document.title,
                                                    pageIndex: page, rawText: "stalerawneedle", ocrText: "staleocrneedle")
            }
            let note = Excerpt(id: "ocr-note", studySetID: "", documentID: document.id, pageIndex: 0,
                               kind: .ocrText, text: "Personal note", ocrText: "notekeepneedle")
            try database.upsertExcerpt(note)
            let persistedNote = try XCTUnwrap(database.getExcerpt(id: note.id))
            try database.replaceDocumentPageTexts(documentID: document.id,
                                                   pageTexts: [(pageIndex: 0, rawText: "", ocrText: "")])
            XCTAssertEqual(database.getDocumentPageText(documentID: document.id, pageIndex: 0)?.rawText, "")
            XCTAssertEqual(database.getDocumentPageText(documentID: document.id, pageIndex: 0)?.ocrText, "")
            XCTAssertNil(database.getDocumentPageText(documentID: document.id, pageIndex: 3))
            XCTAssertTrue(try database.searchFTSValidated(query: "stalerawneedle OR staleocrneedle").isEmpty)
            XCTAssertEqual(try database.searchFTSValidated(query: "notekeepneedle").map(\.entityID), [note.id])
            XCTAssertEqual(database.getExcerpt(id: note.id), persistedNote)
        }
    }

    func testInvalidReplacementLeavesCurrentTextAndIndexesIntact() throws {
        try withDatabase { database in
            let document = MarginDocument(id: "book", title: "Reader", filePath: "/fixture/book.md", pageCount: 2)
            try database.upsertDocument(document)
            try database.upsertDocumentPageText(documentID: document.id, documentTitle: document.title,
                                                pageIndex: 0, rawText: "originalneedle", ocrText: "originalocrneedle")
            for pages in [[(pageIndex: 0, rawText: "replacement", ocrText: ""),
                           (pageIndex: 0, rawText: "duplicate", ocrText: "")],
                          [(pageIndex: 2, rawText: "outside", ocrText: "")]] {
                XCTAssertThrowsError(try database.replaceDocumentPageTexts(documentID: document.id, pageTexts: pages))
                XCTAssertEqual(database.getDocumentPageText(documentID: document.id, pageIndex: 0)?.rawText, "originalneedle")
                XCTAssertEqual(database.getDocumentPageText(documentID: document.id, pageIndex: 0)?.ocrText, "originalocrneedle")
                XCTAssertEqual(try database.searchFTSValidated(query: "originalneedle").map(\.entityID), ["book#p0"])
            }
        }
    }

    func testRolledBackRenameRestoresBothDocumentAndPageIndexTitle() throws {
        enum Rollback: Error { case expected }
        try withDatabase { database in
            var document = MarginDocument(id: "book", title: "OriginalTitle", filePath: "/fixture/book.pdf", pageCount: 500)
            try database.upsertDocument(document)
            try database.upsertDocumentPageText(documentID: document.id, documentTitle: document.title,
                                                pageIndex: 499, rawText: "rollbackneedle")
            document.title = "RolledBackTitle"
            XCTAssertThrowsError(try database.inTransaction { () throws -> Void in
                try database.upsertDocument(document)
                throw Rollback.expected
            })
            XCTAssertEqual(database.getDocument(id: document.id)?.title, "OriginalTitle")
            XCTAssertEqual(try database.searchFTSValidated(query: "rollbackneedle").map(\.title), ["OriginalTitle · P.500"])
        }
    }
}
