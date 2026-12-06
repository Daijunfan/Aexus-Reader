import Foundation
import SQLite3
import XCTest
@testable import MarginCore
@testable import MindMapEngine
@testable import ReviewEngine

final class Round1ReviewCLIPolishTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!
    private var db: MarginDatabase!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("round1-review-cli-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appendingPathComponent("test.sqlite")
        db = try MarginDatabase(path: dbURL.path)
    }

    override func tearDownWithError() throws {
        db = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func locateCLIBinary() throws -> URL {
        let productsDir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let direct = productsDir.appendingPathComponent("aexus-margin")
        if FileManager.default.isExecutableFile(atPath: direct.path) {
            return direct
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for rel in [".build/arm64-apple-macosx/debug/aexus-margin", ".build/debug/aexus-margin"] {
            let candidate = repoRoot.appendingPathComponent(rel)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        throw XCTSkip("aexus-margin binary not found next to test bundle")
    }

    @discardableResult
    private func runCLI(_ args: [String]) throws -> String {
        let binary = try locateCLIBinary()
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = ["--db", dbURL.path, "--sock", tempDir.appendingPathComponent("no.sock").path] + args
        var env = ProcessInfo.processInfo.environment
        env["AEXUS_HEADLESS_TEST"] = "1"
        env["AEXUS_MARGIN_CLI"] = "1"
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, "CLI failed (\(args.joined(separator: " "))):\nSTDOUT:\(out)\nSTDERR:\(err)")
        return out
    }

    // MARK: - Item 1: Cloze generation deduplication & newline preservation

    func testClozeGenerationDoesNotDuplicateTruncatedTitleAndBody() throws {
        let ss = StudySet(title: "FSRS 复习测试")
        try db.upsertStudySet(ss)

        let fullText = "FSRS v5 通过 {{c1::记忆稳定性 S}}、{{c2::难度 D}} 与 {{c3::可提取性 R}} 预测最佳复习间隔。\n第二行包含 {{c4::间隔调度}}。"
        let truncatedTitle = "FSRS v5 通过 {{c1::记忆稳定性 S}}…"
        let node = MindMapNode(
            studySetID: ss.id,
            title: truncatedTitle,
            bodyText: fullText,
            colorIndex: 1
        )
        try db.upsertNode(node)

        let summary = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(studySetID: ss.id, deckName: "FSRS 复习测试"),
            in: db
        )
        XCTAssertEqual(summary.generatedCards.count, 1)
        let card = try XCTUnwrap(summary.generatedCards.first)
        XCTAssertEqual(card.questionMode, .cloze)
        XCTAssertFalse(card.clozeMarkup.contains("…"), "clozeMarkup must not contain truncated ellipsis title prefix")
        XCTAssertTrue(card.clozeMarkup.contains("\n第二行包含"), "clozeMarkup must preserve original newline structure")
        let occurrences = card.clozeMarkup.components(separatedBy: "FSRS v5 通过").count - 1
        XCTAssertEqual(occurrences, 1, "clozeMarkup must contain the sentence exactly once, got: \(card.clozeMarkup)")

        let splitSummary = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: ss.id,
                deckName: "Split Deck",
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        XCTAssertEqual(splitSummary.generatedCards.count, 4)
        for splitCard in splitSummary.generatedCards {
            XCTAssertFalse(splitCard.clozeMarkup.contains("…"))
            XCTAssertEqual(
                splitCard.clozeMarkup.components(separatedBy: "FSRS v5 通过").count - 1,
                1,
                "split cloze card must not duplicate sentence"
            )
            XCTAssertTrue(splitCard.clozeMarkup.contains("\n第二行包含"))
        }
    }

    // MARK: - Item 6: Math & Cloze boundary-safe truncation

    @MainActor
    func testSmartTruncateNeverCutsInsideDisplayOrInlineMathOrCloze() {
        let blockMath = "欧拉公式与遗忘曲线 $$R(t, S) = (1 + 19/81 \\cdot t / S)^{-0.5}$$ 展示幂律衰减"
        let truncatedBlock = MarginWorkspaceStore.smartTruncateTitle(blockMath, limit: 24)
        let dollarPairCount = truncatedBlock.components(separatedBy: "$$").count - 1
        XCTAssertEqual(dollarPairCount % 2, 0, "Block math $$ must remain balanced: \(truncatedBlock)")
        XCTAssertFalse(truncatedBlock.contains("$$R(t"), "Should back off before $$ when cut falls inside block math")

        let inlineMath = "核心恒等式为 $e^{i\\pi} + 1 = 0$ 在复分析中具有重要意义"
        let truncatedInline = MarginWorkspaceStore.smartTruncateTitle(inlineMath, limit: 14)
        let singleDollarCount = truncatedInline.filter { $0 == "$" }.count
        XCTAssertEqual(singleDollarCount % 2, 0, "Inline math $ must remain balanced: \(truncatedInline)")

        let clozeText = "主动回忆通过 {{c1::提取练习效应}} 显著提升长期记忆保留率"
        let truncatedCloze = FlashcardDeckGenerator.smartTruncateTitle(clozeText, limit: 12)
        XCTAssertEqual(
            truncatedCloze.components(separatedBy: "{{").count,
            truncatedCloze.components(separatedBy: "}}").count,
            "Cloze braces must remain balanced: \(truncatedCloze)"
        )
    }

    // MARK: - Item 7a: Auto-cloze preserves decimal points like 1.3

    func testAutoClozePreservesDecimalNumbers() {
        let sentence = "SM-2 algorithm uses ease factor (EF >= 1.3) and repetition count."
        let clauses = FlashcardDeckGenerator.splitClausesPreservingDecimals(sentence)
        XCTAssertEqual(clauses.count, 1, "Decimal 1.3 must not split sentence into clauses: \(clauses)")
        XCTAssertTrue(clauses[0].contains("1.3"))
    }

    // MARK: - Item 7b & 7c: Anki .apkg MathJax in .mn-title & real deckName in verifyPackage

    func testAnkiExportConvertsTitleMathJaxAndVerifyReadsRealDeckName() throws {
        let ss = StudySet(title: "高等数学精读")
        try db.upsertStudySet(ss)

        let card = Flashcard(
            studySetID: ss.id,
            deckName: "微积分核心公式",
            questionMode: .titleToContent,
            frontTitle: "欧拉恒等式 $e^{i\\pi} + 1 = 0$",
            frontPrompt: "欧拉恒等式 $e^{i\\pi} + 1 = 0$",
            backContent: "展开形式 $$\\cos(\\pi) + i\\sin(\\pi) + 1 = 0$$"
        )
        try db.upsertFlashcard(card)

        let apkgURL = tempDir.appendingPathComponent("math_test.apkg")
        _ = try AnkiApkgExporter.exportPackage(
            studySet: ss,
            documents: [],
            nodes: [],
            excerpts: [],
            flashcards: [card],
            reviewLogs: [],
            to: apkgURL,
            options: AnkiExportOptions(deckName: "微积分核心公式")
        )

        let verified = try AnkiApkgExporter.verifyPackage(at: apkgURL)
        XCTAssertEqual(verified.deckName, "微积分核心公式")
        XCTAssertEqual(verified.cardCount, 1)

        let unpacked = try MarginZipArchive.unarchive(data: try Data(contentsOf: apkgURL))
        let colData = try XCTUnwrap(unpacked["collection.anki2"])
        let sqlURL = tempDir.appendingPathComponent("check.anki2")
        try colData.write(to: sqlURL)

        var sqlDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(sqlURL.path, &sqlDB, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(sqlDB) }
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(sqlDB, "SELECT flds FROM notes LIMIT 1;", -1, &stmt, nil), SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        let flds = String(cString: sqlite3_column_text(stmt, 0))
        XCTAssertTrue(flds.contains(#"\(e^{i\pi} + 1 = 0\)"#), "Expected MathJax in .mn-title, got: \(flds)")
        XCTAssertFalse(flds.contains("$e^{i\\pi}"), "Raw $ delimiter must not leak in .mn-title")
    }

    // MARK: - Item 7d & 4: .opkg verify cardCount matches import-opkg & review next uses unified Chinese labels

    func testOPKGVerifyCardCountAndReviewNextLabelsViaCLI() throws {
        let ss = StudySet(title: "OPKG 一致性测试")
        try db.upsertStudySet(ss)

        let multiClozeCard = Flashcard(
            studySetID: ss.id,
            deckName: ss.title,
            questionMode: .cloze,
            frontTitle: "FSRS 参数",
            frontPrompt: "FSRS 使用 […] 与 […] 与 […]",
            backContent: "FSRS 使用 S 与 D 与 R",
            clozeMarkup: "FSRS 使用 {{c1::S}} 与 {{c2::D}} 与 {{c3::R}}"
        )
        let basicCard = Flashcard(
            studySetID: ss.id,
            deckName: ss.title,
            questionMode: .titleToContent,
            frontTitle: "基础卡",
            frontPrompt: "基础卡",
            backContent: "答案"
        )
        try db.upsertFlashcard(multiClozeCard)
        try db.upsertFlashcard(basicCard)

        // Check unified rating labels in scheduler
        XCTAssertEqual(ReviewRating.again.mn4Title, "重来")
        XCTAssertEqual(ReviewRating.hard.mn4Title, "困难")
        XCTAssertEqual(ReviewRating.good.mn4Title, "良好")
        XCTAssertEqual(ReviewRating.easy.mn4Title, "简单")

        // Check review next CLI output labels
        let nextJSON = try runCLI(["review", "next", "--studyset", ss.id, "--json"])
        let nextObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(nextJSON.utf8)) as? [String: Any])
        let intervals = try XCTUnwrap(nextObj["intervals"] as? [String: Any])
        XCTAssertEqual((intervals["again"] as? [String: Any])?["label"] as? String, "重来")
        XCTAssertEqual((intervals["hard"] as? [String: Any])?["label"] as? String, "困难")
        XCTAssertEqual((intervals["good"] as? [String: Any])?["label"] as? String, "良好")
        XCTAssertEqual((intervals["easy"] as? [String: Any])?["label"] as? String, "简单")

        // Check OPKG export + verify + re-import flashcard count consistency
        let opkgURL = tempDir.appendingPathComponent("consistency.opkg")
        _ = try ExportCoordinator.exportOPKG(studySetID: ss.id, destinationURL: opkgURL, database: db)

        let verifyJSON = try runCLI(["export", "verify", opkgURL.path, "--json"])
        let verifyObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(verifyJSON.utf8)) as? [String: Any])
        XCTAssertEqual(verifyObj["cardCount"] as? Int, 2, "OPKG verify cardCount must match native flashcard count (2)")

        let importDB = try MarginDatabase(path: tempDir.appendingPathComponent("reimport.sqlite").path)
        let importedSS = try ExportCoordinator.importPackage(from: opkgURL, database: importDB)
        XCTAssertEqual(importDB.listFlashcards(studySetID: importedSS.id).count, 2)
    }

    // MARK: - Item 11: excerpt merge syncs absorbed excerpt colorIndex & packaging scripts have aexus-xmind symlink

    func testExcerptMergeSyncsColorIndexToTargetNodeViaCLI() throws {
        let ss = StudySet(title: "颜色合并测试")
        try db.upsertStudySet(ss)
        let doc = MarginDocument(title: "Sample.pdf", filePath: tempDir.appendingPathComponent("sample.pdf").path, format: .pdf, pageCount: 3)
        try db.upsertDocument(doc)

        let ex1 = Excerpt(studySetID: ss.id, documentID: doc.id, pageIndex: 0, text: "第一段摘录", colorIndex: 2)
        let ex2 = Excerpt(studySetID: ss.id, documentID: doc.id, pageIndex: 0, text: "第二段摘录", colorIndex: 7)
        try db.upsertExcerpt(ex1)
        try db.upsertExcerpt(ex2)

        _ = try runCLI(["excerpt", "merge", ex1.id, ex2.id, "--studyset", ss.id, "--offline", "--json"])

        let mergedEx1 = try XCTUnwrap(db.getExcerpt(id: ex1.id))
        let mergedEx2 = try XCTUnwrap(db.getExcerpt(id: ex2.id))
        XCTAssertEqual(mergedEx1.linkedNodeID, mergedEx2.linkedNodeID)
        let targetNodeID = try XCTUnwrap(mergedEx1.linkedNodeID)
        let targetNode = try XCTUnwrap(db.getNode(id: targetNodeID))
        XCTAssertEqual(mergedEx1.colorIndex, targetNode.colorIndex)
        XCTAssertEqual(mergedEx2.colorIndex, targetNode.colorIndex, "Absorbed excerpt colorIndex must match target node colorIndex")
    }

    func testPackagingScriptsIncludeXmindBinSymlinkAndCheck() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let packageSh = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/package_app.sh"), encoding: .utf8)
        let installPy = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/install_margin_bundle.py"), encoding: .utf8)

        XCTAssertTrue(
            packageSh.contains(#"ln -s "../../MacOS/aexus-xmind" "${APP_BUNDLE}/Contents/Resources/bin/aexus-xmind""#),
            "package_app.sh must create Contents/Resources/bin/aexus-xmind symlink"
        )
        XCTAssertTrue(
            installPy.contains(#"XMIND_CLI = Path("Contents/Resources/bin/aexus-xmind")"#),
            "install_margin_bundle.py must define XMIND_CLI"
        )
        XCTAssertTrue(
            installPy.contains("(bundle / XMIND_CLI).is_symlink()"),
            "install_margin_bundle.py must verify XMIND_CLI symlink"
        )
    }

    // MARK: - Round 2 Polish: V-06 Excerpt Auto-Title Formula Boundary & V-01 Multi-Line Cloze Splitting

    func testDeriveExcerptCardTitleNeverSlicesInsideLatexDelimiters() throws {
        let sample = "欧拉恒等式 $e^{i\\pi} + 1 = 0$ 与遗忘曲线 $$R(t, S) = (1 + 19/81 \\cdot t / S)^{-0.5}$$ 共同刻画了关键数学关系。"
        let derived = MarginTokens.deriveExcerptCardTitle(from: sample, pageIndex: 0)
        // Must never leave an unclosed `$$` or `$`
        let displayCount = derived.components(separatedBy: "$$").count - 1
        XCTAssertEqual(displayCount % 2, 0, "Derived title must never cut inside $$...$$: \(derived)")
        let withoutDisplay = derived.replacingOccurrences(of: "$$", with: "")
        let inlineCount = withoutDisplay.components(separatedBy: "$").count - 1
        XCTAssertEqual(inlineCount % 2, 0, "Derived title must never cut inside $...$: \(derived)")
        XCTAssertTrue(derived.contains("$e^{i\\pi} + 1 = 0$"))

        // Verify via CLI `excerpt create-text --auto-node`
        let ss = StudySet(title: "公式截断复审集")
        try db.upsertStudySet(ss)
        let doc = MarginDocument(title: "Formula.pdf", filePath: tempDir.appendingPathComponent("f.pdf").path, format: .pdf, pageCount: 2)
        try db.upsertDocument(doc)
        _ = try runCLI([
            "excerpt", "create-text",
            "--doc", doc.id,
            "--studyset", ss.id,
            "--page", "1",
            "--text", sample,
            "--auto-node",
            "--offline", "--json"
        ])
        let nodes = db.listNodes(studySetID: ss.id)
        XCTAssertEqual(nodes.count, 1)
        let nodeTitle = nodes[0].title
        XCTAssertEqual((nodeTitle.components(separatedBy: "$$").count - 1) % 2, 0, "Auto-node title must never slice $$...$$: \(nodeTitle)")
        let strippedNode = nodeTitle.replacingOccurrences(of: "$$", with: "")
        XCTAssertEqual((strippedNode.components(separatedBy: "$").count - 1) % 2, 0, "Auto-node title must never slice $...$: \(nodeTitle)")
    }

    func testProgressiveClozeSplitSegmentsIntoLinesPreservesExplicitNewlines() {
        let markup = "第一行：FSRS v5 通过 {{c1::记忆稳定性 S}} 与 {{c2::难度 D}} 建模。\n第二行：预测 {{c3::可提取性 R}} 与最优间隔。"
        let parsed = ProgressiveClozeEngine.parse(markup)
        let segments = ProgressiveClozeEngine.buildSegments(from: parsed, mode: .hideAllRevealOne, revealAll: false)
        let lines = ProgressiveClozeEngine.splitSegmentsIntoLines(segments)
        XCTAssertEqual(lines.count, 2, "Two-line cloze markup must split into 2 distinct visual lines")
        let line1Blanks = lines[0].filter { if case .blank = $0 { return true }; return false }
        let line2Blanks = lines[1].filter { if case .blank = $0 { return true }; return false }
        XCTAssertEqual(line1Blanks.count, 2)
        XCTAssertEqual(line2Blanks.count, 1)
    }
}
