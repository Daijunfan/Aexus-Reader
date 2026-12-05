import Foundation
import XCTest
@testable import MarginCore

/// Search contracts use isolated databases and synthetic index rows only.
final class V14SearchQueryTests: XCTestCase {
    private func withDatabase(_ body: (MarginDatabase) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-v14-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let database = try MarginDatabase(path: directory.appendingPathComponent("fixture.sqlite").path)
            try withExtendedLifetime(database) { try body(database) }
        }
    }

    private func put(
        _ database: MarginDatabase, _ id: String, _ body: String,
        kind: SearchHitKind = .documentPage, studySetID: String? = nil,
        documentID: String? = nil, title: String = "", tags: [String] = []
    ) throws {
        // Query/parser fixtures still exercise synthetic content, but their
        // routing owners are real records as required by production search.
        let sourceID = documentID ?? "fixture-search-document"
        if database.getDocument(id: sourceID) == nil {
            try database.upsertDocument(MarginDocument(
                id: sourceID, title: "Search fixture", filePath: "/fixture/\(sourceID).pdf"
            ))
        }
        let needsStudy = kind == .mindMapNode || kind == .comment || kind == .flashcard
        let ownerID = studySetID ?? (needsStudy ? "fixture-search-study" : nil)
        if let ownerID, !ownerID.isEmpty, database.getStudySet(id: ownerID) == nil {
            try database.upsertStudySet(StudySet(id: ownerID, title: "Search fixture study"))
        }
        try database.indexFTS(
            kind: kind, entityID: id, studySetID: ownerID,
            documentID: sourceID, title: title, body: body, tags: tags
        )
    }

    private func queryIDs(_ database: MarginDatabase, _ query: String) throws -> Set<String> {
        Set(try database.searchFTSValidated(query: query, limit: 200).map(\.entityID))
    }

    private func literalIDs(_ database: MarginDatabase, _ text: String) throws -> Set<String> {
        Set(try database.searchFTSValidated(
            plan: MarginSearchQueryPlan(literalText: text), limit: 200
        ).map(\.entityID))
    }

    func testBooleanPrecedenceAndParenthesizedSets() throws {
        try withDatabase { database in
            for (id, body) in [
                ("only-first", "alpha"), ("only-second", "beta"),
                ("both", "alpha beta"), ("all", "alpha beta gamma"), ("only-third", "gamma")
            ] {
                try put(database, id, body)
            }
            let cases: [(String, Set<String>)] = [
                ("alpha AND beta", ["both", "all"]),
                ("alpha OR beta", ["only-first", "only-second", "both", "all"]),
                ("alpha NOT beta", ["only-first"]),
                ("(alpha OR beta) AND gamma", ["all"]),
                ("(alpha OR beta) gamma", ["all"]),
                ("alpha OR beta AND gamma", ["only-first", "both", "all"]),
                ("alpha NOT beta gamma", ["only-first", "both"]),
                ("alpha AND beta NOT gamma", ["both"])
            ]
            for (query, expected) in cases {
                XCTAssertEqual(try queryIDs(database, query), expected, query)
            }
        }
    }

    func testNearDistanceBoundariesAndPhraseOperands() throws {
        try withDatabase { database in
            for gap in [0, 1, 2, 3, 10, 11] {
                let words = ["alpha"] + Array(repeating: "spacer", count: gap) + ["beta"]
                try put(database, "gap-\(gap)", words.joined(separator: " "))
            }
            try put(database, "reverse", "beta alpha")
            XCTAssertEqual(try queryIDs(database, "alpha NEAR/0 beta"), ["gap-0", "reverse"])
            XCTAssertEqual(
                try queryIDs(database, "alpha NEAR/2 beta"),
                ["gap-0", "gap-1", "gap-2", "reverse"]
            )
            XCTAssertEqual(
                try queryIDs(database, "alpha NEAR beta"),
                ["gap-0", "gap-1", "gap-2", "gap-3", "gap-10", "reverse"]
            )
            try put(database, "phrase-near", "red blue green")
            try put(database, "phrase-gap", "red blue spacer green")
            XCTAssertEqual(
                try queryIDs(database, "\"red blue\" NEAR/0 green"), ["phrase-near"]
            )
        }
    }

    func testUppercaseWholeWordsPrefixesAndQuotedPhrases() throws {
        try withDatabase { database in
            for (id, body) in [
                ("whole", "cat"), ("longer", "catalogue"),
                ("phrase", "red blue"), ("gap", "red spacer blue"), ("reverse", "blue red"),
                ("escaped", "say \"yes\""), ("escaped-gap", "say emphatic yes"),
                ("operator-prefix", "oracle"), ("literal-lowercase", "and android")
            ] {
                try put(database, id, body)
            }
            XCTAssertEqual(try queryIDs(database, "cat"), ["whole", "longer"])
            XCTAssertEqual(try queryIDs(database, "CAT"), ["whole"])
            XCTAssertEqual(try queryIDs(database, "\"red blue\""), ["phrase"])
            XCTAssertEqual(try queryIDs(database, "\"say \"\"yes\"\"\""), ["escaped"])
            XCTAssertEqual(try queryIDs(database, "ORACLE"), ["operator-prefix"])
            XCTAssertEqual(try queryIDs(database, "and"), ["literal-lowercase"])
            let plan = try MarginSearchQueryPlan(query: "red NOT blue")
            XCTAssertEqual(Set(plan.positiveHighlightTerms), ["red"])
            XCTAssertFalse(plan.allowsLiteralSupplement)
        }
    }

    func testFileTitlePathOriginalPathAndLiteralWildcardFilters() throws {
        try withDatabase { database in
            let documents = [
                MarginDocument(id: "doc-first", title: "Native Atlas",
                               filePath: "/fixture/cache/first.pdf",
                               originalFilePath: "/fixture/source/Origin Copy.md"),
                MarginDocument(id: "doc-second", title: "Other Reader",
                               filePath: "/fixture/path/under_score.pdf"),
                MarginDocument(id: "doc-wild", title: "Literal Symbols",
                               filePath: "/fixture/cache/third.pdf",
                               originalFilePath: "/fixture/raw/rate%_^.md"),
                MarginDocument(id: "doc-decoy", title: "Wildcard Decoy",
                               filePath: "/fixture/raw/rateZZQ.md")
            ]
            for document in documents {
                try database.upsertDocument(document)
                try put(database, document.id, "anchor", documentID: document.id)
            }
            let cases: [(String, Set<String>)] = [
                ("file:Native", ["doc-first"]),
                ("file:\"Origin Copy\"", ["doc-first"]),
                ("file:first.pdf", ["doc-first"]),
                ("file:%", ["doc-wild"]),
                ("file:_", ["doc-second", "doc-wild"]),
                ("file:^", ["doc-wild"]),
                ("file:\"rate%_^.md\"", ["doc-wild"]),
                ("file:Native AND file:Origin", ["doc-first"]),
                ("file:Native AND file:Other", []),
                ("file:missing", []),
                ("anchor file:Native", ["doc-first"])
            ]
            for (query, expected) in cases {
                XCTAssertEqual(try queryIDs(database, query), expected, query)
            }
            let plan = try MarginSearchQueryPlan(query: "file:Native")
            XCTAssertNil(plan.ftsExpression)
            XCTAssertEqual(plan.substringFallbackTerms, [])
            XCTAssertFalse(plan.allowsLiteralSupplement)
            XCTAssertEqual(plan.fileFilters, ["Native"])
        }
    }

    func testDocumentStudySetKindAndFileScopesIntersectForBothSearchPaths() throws {
        try withDatabase { database in
            for (id, title) in [("doc-scoped", "Scoped Reader"), ("doc-other", "Other Reader")] {
                try database.upsertDocument(MarginDocument(
                    id: id, title: title, filePath: "/fixture/\(id).pdf"
                ))
            }
            try database.upsertStudySet(StudySet(
                id: "set-main", title: "Main", documentIDs: ["doc-scoped"]
            ))
            try database.upsertStudySet(StudySet(id: "set-empty", title: "Empty"))
            let body = "anchor 前缀中文阅读"
            try put(database, "owned", body, kind: .excerpt,
                    studySetID: "set-main", documentID: "doc-scoped")
            try put(database, "mounted", body, documentID: "doc-scoped")
            try put(database, "foreign", body, kind: .excerpt,
                    studySetID: "set-other", documentID: "doc-scoped")
            try put(database, "other-document", body, kind: .excerpt,
                    studySetID: "set-main", documentID: "doc-other")
            try put(database, "unmounted", body, documentID: "doc-other")
            let plans = [
                try MarginSearchQueryPlan(query: "anchor"),
                try MarginSearchQueryPlan(literalText: "anchor 中文"),
                try MarginSearchQueryPlan(query: "anchor 中文 file:Scoped"),
                try MarginSearchQueryPlan(query: "file:Scoped")
            ]
            for plan in plans {
                let excerpts = try database.searchFTSValidated(
                    plan: plan, studySetID: "set-main", documentID: "doc-scoped", kinds: [.excerpt]
                )
                XCTAssertEqual(Set(excerpts.map(\.entityID)), ["owned"])
                let pages = try database.searchFTSValidated(
                    plan: plan, studySetID: "set-main", documentID: "doc-scoped", kinds: [.documentPage]
                )
                XCTAssertEqual(Set(pages.map(\.entityID)), ["mounted"])
                XCTAssertTrue(try database.searchFTSValidated(
                    plan: plan, studySetID: "set-empty"
                ).isEmpty)
                XCTAssertTrue(try database.searchFTSValidated(
                    plan: plan, studySetID: "set-main", documentID: "missing"
                ).isEmpty)
            }
        }
    }

    func testLiteralOperatorsAreTextAndExactWordsSurviveSymbolFallback() throws {
        try withDatabase { database in
            try put(database, "all-words", "alpha OR beta")
            try put(database, "missing-word", "alpha beta")
            try put(database, "longer-word", "alpha orbit beta")
            XCTAssertEqual(try literalIDs(database, "a OR b"), ["all-words"])
            XCTAssertEqual(
                try queryIDs(database, "a OR b"), ["all-words", "missing-word", "longer-word"]
            )
            try put(database, "exact-symbol", "and %")
            try put(database, "prefix-symbol", "android %")
            try put(database, "missing-symbol", "and plain")
            XCTAssertEqual(try literalIDs(database, "AND %"), ["exact-symbol"])
            let plan = try MarginSearchQueryPlan(literalText: "AND %")
            XCTAssertTrue(plan.matchesLiteralSupplement(in: "and %"))
            XCTAssertFalse(plan.matchesLiteralSupplement(in: "android %"))
            XCTAssertFalse(plan.matchesLiteralSupplement(in: "and plain"))
            XCTAssertEqual(Set(plan.positiveHighlightTerms), ["AND", "%"])
            let splitExact = try MarginSearchQueryPlan(literalText: "A/B %")
            XCTAssertTrue(splitExact.matchesLiteralSupplement(in: "a b %"))
            XCTAssertFalse(splitExact.matchesLiteralSupplement(in: "xa/bx %"))
        }
    }

    func testLiteralPunctuationAndUnclosedSyntaxRemainValidText() throws {
        try withDatabase { database in
            let symbols = ["%", "_", "\\", "^", "(", ")", "\""]
            for (offset, symbol) in symbols.enumerated() {
                try put(database, "symbol-\(offset)", "mark \(symbol) end")
            }
            try put(database, "symbol-decoy", "mark word end")
            for (offset, symbol) in symbols.enumerated() {
                XCTAssertEqual(try literalIDs(database, symbol), ["symbol-\(offset)"], symbol)
                let plan = try MarginSearchQueryPlan(literalText: symbol)
                XCTAssertEqual(plan.substringFallbackTerms, [symbol])
                XCTAssertEqual(plan.positiveHighlightTerms, [symbol])
            }
            for text in ["\"unterminated", "(alpha", "a OR", "file:", "NEAR/-1", "a\u{200B}b"] {
                XCTAssertNoThrow(try MarginSearchQueryPlan(literalText: text), text)
            }
        }
    }

    func testLiteralFileTextAndMixedLanguageResidualPrefixes() throws {
        try withDatabase { database in
            try database.upsertDocument(MarginDocument(
                id: "doc-metadata", title: "Report", filePath: "/fixture/report.pdf"
            ))
            try database.upsertDocument(MarginDocument(
                id: "doc-content", title: "Other", filePath: "/fixture/other.pdf"
            ))
            try put(database, "metadata-only", "unrelated", documentID: "doc-metadata")
            try put(database, "content-only", "file report", documentID: "doc-content")
            XCTAssertEqual(try queryIDs(database, "file:Report"), ["metadata-only"])
            XCTAssertEqual(try literalIDs(database, "file:Report"), ["content-only"])
            XCTAssertTrue(try MarginSearchQueryPlan(literalText: "file:Report").fileFilters.isEmpty)
            try put(database, "middle", "甲中文阅读乙")
            try put(database, "prefix-good", "alpha 中文阅读")
            try put(database, "prefix-bad", "cat 中文阅读")
            try put(database, "routing-prefix", "cat 中文阅读", documentID: "a")
            XCTAssertEqual(
                try literalIDs(database, "文"), ["middle", "prefix-good", "prefix-bad", "routing-prefix"]
            )
            XCTAssertEqual(try literalIDs(database, "a 中"), ["prefix-good"])
            XCTAssertEqual(try queryIDs(database, "a 中"), ["prefix-good"])
            let plan = try MarginSearchQueryPlan(literalText: "a 中")
            XCTAssertEqual(plan.substringFallbackTerms, ["中"])
            XCTAssertTrue(plan.matchesLiteralSupplement(in: "alpha 中文阅读"))
            XCTAssertFalse(plan.matchesLiteralSupplement(in: "cat 中文阅读"))
        }
    }

    func testOnlyVisibleContentColumnsParticipateInMatching() throws {
        try withDatabase { database in
            try put(database, "entityrouteonly", "visible narrative", kind: .comment,
                    studySetID: "studyrouteonly", documentID: "docrouteonly",
                    title: "titleonlysignal", tags: ["tagonlysignal"])
            for word in ["entityrouteonly", "studyrouteonly", "docrouteonly", "comment"] {
                XCTAssertTrue(try queryIDs(database, word).isEmpty, word)
                XCTAssertTrue(try literalIDs(database, word).isEmpty, word)
            }
            for word in ["visible", "titleonlysignal", "tagonlysignal"] {
                XCTAssertEqual(try queryIDs(database, word), ["entityrouteonly"], word)
            }
        }
    }

    func testInvalidStructuredQueriesThrowInsteadOfBroadeningScopes() throws {
        try withDatabase { database in
            try put(database, "inside", "anchor", documentID: "allowed")
            try put(database, "outside", "anchor", documentID: "other")
            let invalid = [
                "a OR", "AND a", "NOT a", "a NOT", "a OR OR b", "()", "(a", "a)",
                "\"unterminated", "\"\"", "\"%\"", "a AND %", "a OR %",
                "a NEAR/2 (b c)", "(a b) NEAR c", "a NEAR b NEAR c",
                "a NEAR/-1 b", "a NEAR/1000001 b", "a NEAR/ b",
                "file:", "file:\"\"", "file:\"   \"",
                "file:One OR a", "a NOT file:One", "file:One NEAR a",
                "a OR (file:One AND b)", "a\u{0000}b"
            ]
            for query in invalid {
                XCTAssertThrowsError(try MarginSearchQueryPlan(query: query), query) { error in
                    XCTAssertTrue(error is MarginSearchQueryError)
                }
                XCTAssertThrowsError(try database.searchFTSValidated(
                    query: query, documentID: "allowed", kinds: [.documentPage]
                ), query) { error in
                    XCTAssertTrue(error is MarginSearchQueryError)
                }
            }
            XCTAssertTrue(try database.searchFTSValidated(query: " \n ").isEmpty)
        }
    }

    func testInputBudgetsAndLiteralEmptyTextAreRejected() throws {
        let sharedInvalid = [
            "", " \n\t ", "a\u{0000}b", String(repeating: "x", count: 16_385),
            Array(repeating: "x", count: 257).joined(separator: " "),
            Array(repeating: "x", count: 512).joined(separator: "-")
        ]
        for (offset, text) in sharedInvalid.enumerated() {
            XCTAssertThrowsError(try MarginSearchQueryPlan(query: text), "query input \(offset)")
            XCTAssertThrowsError(try MarginSearchQueryPlan(literalText: text), "literal input \(offset)")
        }
        let deep = String(repeating: "(", count: 33) + "x" + String(repeating: ")", count: 33)
        XCTAssertThrowsError(try MarginSearchQueryPlan(query: deep))
        let files = (0..<9).map { "file:scope\($0)" }.joined(separator: " ")
        XCTAssertThrowsError(try MarginSearchQueryPlan(query: files))
    }
}
