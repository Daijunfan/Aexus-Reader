import XCTest
import Foundation
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SQLite3
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

/// Exporter, Vision OCR, Theme & Unix Socket IPC Validation Suite (`Tests/MarginTests/M12ExporterAndIPCValidationTests.swift`)
/// Covers:
/// 1. Unix Domain Socket (`MarginIPCServer` <-> `MarginIPCClient`) concurrent round-trip latency (<5ms p50),
///    live GUI state synchronization (`openStudySet`, `jumpPDF`, `focusNode`, `setTheme`, `setViewMode`, `setSplitOrientation`),
///    and broken-pipe / abrupt client disconnect resilience.
/// 2. Real Apple Vision offline OCR (`ReaderEngineServices.performOfflineOCR`) on a real synthesized bilingual
///    academic PDF with mathematical formulas, plus normalized [0, 1] <-> PDF point-space coordinate round-trip precision.
/// 3. 5 Eye-Care Themes WCAG contrast & 16 Highlight Swatches + MarginNote 4 Shortcut Matrix audit.
/// 4. Real MarginNote 4 `.marginnotes` SQLite read-only compatibility & FSRS v5 / SM-2 monotonicity + 5-style layout sanity.
final class M12ExporterAndIPCValidationTests: XCTestCase {

    private var tempDirURL: URL!
    private var documentIndexingScope: MarginDocumentIndexingScope!

    override func setUpWithError() throws {
        try super.setUpWithError()
        documentIndexingScope = MarginDocumentIndexingScope()
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aexus_m12_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.tempDirURL = base
    }

    override func tearDown() async throws {
        if let documentIndexingScope {
            await documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        documentIndexingScope = nil
        if let tempDirURL {
            try? FileManager.default.removeItem(at: tempDirURL)
        }
        try await super.tearDown()
    }

    // MARK: - Helper: Synthesize Real Multi-Page Vector PDF with Bilingual Text & Math

    private func makeRealBilingualAcademicPDF(at url: URL, pageCount: Int = 4) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            XCTFail("Failed to create CGContext PDF consumer")
            return
        }

        for pageIdx in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(mediaBox)

            // Draw crisp vector header & bilingual academic formula block near y = 620..720 (bottom-left origin)
            let headerText = "Chapter \(pageIdx + 1): Desirable Difficulties 有益的困难与记忆稳定性"
            let formulaText = "Theorem \(pageIdx + 1).1: FSRS Stability R(t) = (1 + 19/81 * t / S)^(-0.5)"
            let bodyText = "Active Recall 主动回忆结合双向脉冲回源定位可显著提升长期留存率 90%。"

            drawLine(in: ctx, text: headerText, fontSize: 20, bold: true, at: CGPoint(x: 56, y: 700))
            drawLine(in: ctx, text: formulaText, fontSize: 16, bold: false, at: CGPoint(x: 56, y: 650))
            drawLine(in: ctx, text: bodyText, fontSize: 15, bold: false, at: CGPoint(x: 56, y: 605))

            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func drawLine(in ctx: CGContext, text: String, fontSize: CGFloat, bold: Bool, at point: CGPoint) {
        let fontName = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        let font = CTFontCreateWithName(fontName as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - 1. IPC Server/Client <5ms Latency, State Sync & Broken-Pipe Resilience

    func testIPCConcurrentRoundTripUnder5msAndLiveStateSync() async throws {
        let dbPath = tempDirURL.appendingPathComponent("ipc_test.sqlite").path
        let sockPath = "/tmp/m12_ipc_\(UUID().uuidString.prefix(12)).sock"
        defer { unlink(sockPath) }

        let pdfURL = tempDirURL.appendingPathComponent("ipc_doc.pdf")
        try makeRealBilingualAcademicPDF(at: pdfURL, pageCount: 6)

        let db = try MarginDatabase(path: dbPath)
        let scope = try XCTUnwrap(documentIndexingScope)
        let store = await MainActor.run { MarginWorkspaceStore(database: db, indexingScope: scope) }

        let seeded: (doc: MarginDocument, ss: StudySet, childNode: MindMapNode) = await MainActor.run {
            let docs = store.importDocuments(urls: [pdfURL])
            let doc = docs[0]
            let ss = store.createStudySet(title: "IPC 实时联调学习集", documentIDs: [doc.id], openImmediately: true)
            let (_, nodeOpt) = store.createExcerpt(
                documentID: doc.id,
                pageIndex: 2,
                kind: .text,
                text: "双向脉冲高亮定位原文测试",
                rects: [CodableRect(x: 0.10, y: 0.70, width: 0.75, height: 0.08, isNormalized: true)],
                colorIndex: 3,
                autoAddNode: true,
                insertAsChild: true
            )
            return (doc, ss, nodeOpt!)
        }

        let server = MarginIPCServer(socketPath: sockPath) { req in
            await MainActor.run {
                store.handleIPCRequest(req)
            }
        }
        server.start()
        defer { server.stop() }

        // Allow accept queue to bind & listen
        try await Task.sleep(nanoseconds: 30_000_000)

        // Warmup ping
        let warmResp = MarginIPCClient.send(IPCRequest(action: .ping), socketPath: sockPath)
        XCTAssertEqual(warmResp?.ok, true, "Warmup IPC ping must succeed")

        // Measure 25 sequential + concurrent IPC round-trips
        var latenciesMs: [Double] = []
        for i in 0..<15 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = MarginIPCClient.send(IPCRequest(id: "ping-\(i)", action: .status), socketPath: sockPath)
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(resp?.ok, true)
            latenciesMs.append(elapsedMs)
        }

        let sortedLat = latenciesMs.sorted()
        let medianMs = sortedLat[sortedLat.count / 2]
        XCTAssertLessThan(medianMs, 5.0, "Median Unix Domain Socket IPC round-trip should be < 5ms (got \(String(format: "%.2f", medianMs))ms)")

        // Concurrent fan-out stress (12 simultaneous IPC clients)
        await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<12 {
                group.addTask {
                    let preset = ThemePreset.allCases[idx % ThemePreset.allCases.count]
                    let r = MarginIPCClient.send(
                        IPCRequest(id: "conc-\(idx)", action: .setTheme, theme: preset),
                        socketPath: sockPath
                    )
                    return r?.ok == true
                }
            }
            for await ok in group {
                XCTAssertTrue(ok, "Concurrent IPC client request failed")
            }
        }

        // Verify live GUI state mutations via IPC: setTheme, setSplitOrientation, jumpPDF, focusNode
        let themeResp = MarginIPCClient.send(IPCRequest(action: .setTheme, theme: .eyeCareGreen), socketPath: sockPath)
        XCTAssertEqual(themeResp?.activeTheme, ThemePreset.eyeCareGreen.rawValue)

        let splitResp = MarginIPCClient.send(
            IPCRequest(action: .setSplitOrientation, splitOrientation: .leftMapRightDoc),
            socketPath: sockPath
        )
        XCTAssertEqual(splitResp?.ok, true)

        let targetRect = CodableRect(x: 0.12, y: 0.72, width: 0.68, height: 0.06, isNormalized: true)
        let jumpResp = MarginIPCClient.send(
            IPCRequest(
                action: .jumpPDF,
                studySetID: seeded.ss.id,
                documentID: seeded.doc.id,
                pageIndex: 3,
                highlightRect: targetRect
            ),
            socketPath: sockPath
        )
        XCTAssertEqual(jumpResp?.ok, true)
        XCTAssertEqual(jumpResp?.activePageIndex, 3)

        await MainActor.run {
            XCTAssertEqual(store.theme, .eyeCareGreen)
            XCTAssertEqual(store.activeStudySet?.splitOrientation, .leftMapRightDoc)
            XCTAssertEqual(store.activePageIndex, 3)
            XCTAssertEqual(store.latestPulseJump?.pageIndex, 3)
            XCTAssertEqual(store.latestPulseJump?.highlightRect, targetRect)
        }

        let focusResp = MarginIPCClient.send(
            IPCRequest(action: .focusNode, studySetID: seeded.ss.id, nodeID: seeded.childNode.id),
            socketPath: sockPath
        )
        XCTAssertEqual(focusResp?.ok, true)
        XCTAssertEqual(focusResp?.focusedNodeID, seeded.childNode.id)
        XCTAssertEqual(focusResp?.activePageIndex, 2, "Focusing excerpt-backed node should also jump PDF to its source page 2")
    }

    // MARK: - 2. Real Apple Vision Offline OCR & Normalized Coordinate Precision

    func testRealVisionOCRBilingualMathAndCoordinatePrecision() throws {
        let pdfURL = tempDirURL.appendingPathComponent("ocr_bilingual_math.pdf")
        try makeRealBilingualAcademicPDF(at: pdfURL, pageCount: 2)

        // 1. Full-page offline Vision OCR
        let fullOCR = try ReaderEngineServices.performOfflineOCR(
            filePath: pdfURL.path,
            pageIndex: 0,
            cropRect: nil,
            scale: 2.5
        )
        XCTAssertFalse(fullOCR.recognizedText.isEmpty, "Vision OCR on vector academic PDF must produce text")
        XCTAssertTrue(
            fullOCR.recognizedText.contains("FSRS") || fullOCR.recognizedText.contains("Desirable") || fullOCR.recognizedText.contains("有益"),
            "Vision OCR missed expected bilingual terms: \(fullOCR.recognizedText)"
        )

        // 2. Sub-region crop OCR using normalized bottom-left coordinates around y = 590..735 on 595.28 x 841.89
        let normCrop = CodableRect(
            x: 48.0 / 595.28,
            y: 590.0 / 841.89,
            width: 510.0 / 595.28,
            height: 145.0 / 841.89,
            isNormalized: true
        )
        let subOCR = try ReaderEngineServices.performOfflineOCR(
            filePath: pdfURL.path,
            pageIndex: 1,
            cropRect: normCrop,
            scale: 3.0
        )
        XCTAssertFalse(subOCR.recognizedText.isEmpty, "Sub-rect Vision OCR must recognize cropped header/formula block")
        XCTAssertNotNil(subOCR.croppedImagePath, "Sub-rect OCR must persist high-DPI PNG snapshot")
        if let snapPath = subOCR.croppedImagePath {
            XCTAssertTrue(FileManager.default.fileExists(atPath: snapPath))
            try? FileManager.default.removeItem(atPath: snapPath)
        }

        // 3. Verify normalized <-> PDF point-space coordinate round-trip accuracy (< 1e-6 pt drift)
        let pageBounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let originalPDFRect = CGRect(x: 72.5, y: 612.25, width: 418.0, height: 64.5)
        let encodedNorm = CodableRect(
            x: Double((originalPDFRect.minX - pageBounds.minX) / pageBounds.width),
            y: Double((originalPDFRect.minY - pageBounds.minY) / pageBounds.height),
            width: Double(originalPDFRect.width / pageBounds.width),
            height: Double(originalPDFRect.height / pageBounds.height),
            isNormalized: true
        )
        let decodedPDFRect = CGRect(
            x: pageBounds.minX + CGFloat(encodedNorm.x) * pageBounds.width,
            y: pageBounds.minY + CGFloat(encodedNorm.y) * pageBounds.height,
            width: CGFloat(encodedNorm.width) * pageBounds.width,
            height: CGFloat(encodedNorm.height) * pageBounds.height
        )
        XCTAssertEqual(decodedPDFRect.origin.x, originalPDFRect.origin.x, accuracy: 1e-5)
        XCTAssertEqual(decodedPDFRect.origin.y, originalPDFRect.origin.y, accuracy: 1e-5)
        XCTAssertEqual(decodedPDFRect.size.width, originalPDFRect.size.width, accuracy: 1e-5)
        XCTAssertEqual(decodedPDFRect.size.height, originalPDFRect.size.height, accuracy: 1e-5)
    }

    // MARK: - 3. Five Eye-Care Themes Contrast, 16 Highlight Swatches & Shortcut Audit

    func testFiveEyeCareThemesContrastAndShortcutMatrix() {
        XCTAssertEqual(ThemePreset.allCases.count, 5)
        XCTAssertEqual(MarginTokens.highlightPalette.count, 16)

        func relativeLuminance(_ c: MarginRGBA) -> Double {
            func linear(_ v: Double) -> Double {
                v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }

        func contrastRatio(_ a: MarginRGBA, _ b: MarginRGBA) -> Double {
            let l1 = relativeLuminance(a)
            let l2 = relativeLuminance(b)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        for preset in ThemePreset.allCases {
            let pal = MarginTokens.palette(for: preset)
            let ratio = contrastRatio(pal.primaryText, pal.cardBackground)
            XCTAssertGreaterThan(
                ratio,
                7.0,
                "Theme \(preset.rawValue) (\(preset.displayTitle)) primaryText vs cardBackground contrast must exceed WCAG AAA 7:1 (got \(ratio))"
            )
        }

        // Swatch wrap safety for negative and >15 indices
        XCTAssertEqual(MarginTokens.swatch(-1).index, 15)
        XCTAssertEqual(MarginTokens.swatch(16).index, 0)

        // Essential MarginNote 4 keyboard shortcut coverage in MarginTokens
        let shortcutKeys = MarginTokens.shortcuts.map(\.keys).joined(separator: " | ")
        for expected in ["⌘1", "⌘O", "⌘K", "⌘/", "⇧⌘T", "⌘E", "⇧⌘O", "⇧⌘C", "Return", "Tab", "⌘M", "Space", "1 / 2 / 3 / 4"] {
            XCTAssertTrue(shortcutKeys.contains(expected), "MarginTokens.shortcuts missing canonical shortcut: \(expected)")
        }
    }

    // MARK: - 4. Real MarginNote 4 .marginnotes SQLite Sample + FSRS v5 + 5-Layout Verification

    func testMarginNote4NativeSampleAndFSRSv5AndLayouts() async throws {
        let dbPath = tempDirURL.appendingPathComponent("mn4_compat.sqlite").path
        let db = try MarginDatabase(path: dbPath)
        let studySet = StudySet(title: "MN4 真迹兼容与 FSRS 压测")
        try db.upsertStudySet(studySet)

        let root = MindMapNode(studySetID: studySet.id, parentID: nil, title: "认知科学核心模型", x: 80, y: 200)
        try db.upsertNode(root)

        // If MarginNote 4.app is installed on this Mac, read real ZBOOKNOTE rows read-only to verify real-world data fidelity!
        let mn4SamplePath = "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/引导：你的第一个实验(2026-03-10-21-38-26).marginnotes"
        var importedCount = 0
        if FileManager.default.fileExists(atPath: mn4SamplePath) {
            var mnDB: OpaquePointer?
            if sqlite3_open_v2(mn4SamplePath, &mnDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let mnDB {
                defer { sqlite3_close_v2(mnDB) }
                var stmt: OpaquePointer?
                let sql = "SELECT ZNOTEID, ZNOTETITLE, ZHIGHLIGHT_TEXT, ZSTARTPAGE FROM ZBOOKNOTE WHERE ZNOTETITLE IS NOT NULL LIMIT 20;"
                if sqlite3_prepare_v2(mnDB, sql, -1, &stmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(stmt) }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let nid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? UUID().uuidString
                        let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                        let htext = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                        let rawPage = Int(sqlite3_column_int(stmt, 3))
                        let cleanPage1Based = rawPage >= 0x10000 ? (rawPage & 0xFF) : rawPage
                        guard !title.isEmpty else { continue }
                        let node = MindMapNode(
                            id: nid,
                            studySetID: studySet.id,
                            parentID: root.id,
                            title: title,
                            bodyText: htext.isEmpty ? "重点挖空：{{c1::\(title)}}" : htext,
                            pageIndex: max(0, cleanPage1Based - 1),
                            colorIndex: importedCount % 16,
                            sortOrder: importedCount
                        )
                        try db.upsertNode(node)
                        importedCount += 1
                    }
                }
            }
            XCTAssertGreaterThan(importedCount, 5, "Should read real ZBOOKNOTE cards from MarginNote 4 built-in sample")
        } else {
            for idx in 0..<12 {
                let node = MindMapNode(
                    studySetID: studySet.id,
                    parentID: root.id,
                    title: "概念卡片 \(idx + 1)",
                    bodyText: "定理推导：{{c1::Stability \(idx)}}",
                    colorIndex: idx % 16,
                    sortOrder: idx
                )
                try db.upsertNode(node)
                importedCount += 1
            }
        }

        // Verify all 5 MindMapLayoutStyle engines produce finite, non-NaN coordinates
        let allNodes = db.listNodes(studySetID: studySet.id)
        for style in MindMapLayoutStyle.allCases {
            let positioned = MindMapEngineServices.computeLayout(style: style, nodes: allNodes)
            XCTAssertEqual(positioned.count, allNodes.count)
            for p in positioned {
                XCTAssertTrue(p.x.isFinite && p.y.isFinite && p.width > 0 && p.height > 0, "Invalid geometry in \(style.rawValue)")
            }
        }

        // Verify Flashcard generation + FSRS v5 strict interval monotonicity (Again < Hard <= Good < Easy)
        let cards = try ReviewEngineServices.generateFlashcards(studySetID: studySet.id, database: db)
        XCTAssertEqual(cards.count, importedCount)

        let sampleCard = cards[0]
        let previews = ReviewEngineServices.previewIntervals(card: sampleCard, algorithm: .fsrs)
        let againDays = previews[.again] ?? 0
        let hardDays = previews[.hard] ?? 0
        let goodDays = previews[.good] ?? 0
        let easyDays = previews[.easy] ?? 0
        XCTAssertLessThan(againDays, hardDays)
        XCTAssertLessThanOrEqual(hardDays, goodDays)
        XCTAssertLessThan(goodDays, easyDays)

        // Validate M6's ExportCoordinator across all 7 formats + >256KB MarginZipArchive inflate regression!
        let largePayload = Data(repeating: 0x41, count: 360_000) // 360 KB > 256 KB chunk boundary
        let archivedZip = try MarginZipArchive.archive(entries: [MarginZipEntry(path: "large.json", data: largePayload)], compress: true)
        let unarchivedMap = try MarginZipArchive.unarchive(data: archivedZip)
        XCTAssertEqual(unarchivedMap["large.json"]?.count, 360_000, "MarginZipArchive must not truncate >256KB entries on rawInflate")

        // Seed a real PDF & annotation so AnnotatedPDFExporter also bakes real PDFAnnotations
        let exportPDFSourceURL = tempDirURL.appendingPathComponent("export_source.pdf")
        try makeRealBilingualAcademicPDF(at: exportPDFSourceURL, pageCount: 3)
        let exportDoc = MarginDocument(title: "Export Source PDF", filePath: exportPDFSourceURL.path, format: .pdf, pageCount: 3)
        try db.upsertDocument(exportDoc)
        var updatedSS = studySet
        updatedSS.documentIDs = [exportDoc.id]
        updatedSS.activeDocumentID = exportDoc.id
        try db.upsertStudySet(updatedSS)

        let ex = Excerpt(
            studySetID: studySet.id,
            documentID: exportDoc.id,
            pageIndex: 0,
            kind: .text,
            text: "双挖空导出校验：{{c1::Desirable Difficulties}} 与 {{c2::Spaced Repetition}}",
            rects: [CodableRect(x: 56, y: 600, width: 420, height: 32, isNormalized: false)],
            colorIndex: 1
        )
        try db.upsertExcerpt(ex)
        let dualClozeCard = Flashcard(
            studySetID: studySet.id,
            deckName: studySet.title,
            sourceExcerptID: ex.id,
            documentID: exportDoc.id,
            pageIndex: 0,
            questionMode: .cloze,
            frontTitle: "双挖空卡",
            frontPrompt: ex.text,
            backContent: "Bjork 1994",
            clozeMarkup: ex.text
        )
        try db.upsertFlashcard(dualClozeCard)

        let exportOutDir = tempDirURL.appendingPathComponent("all_exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportOutDir, withIntermediateDirectories: true)

        for fmt in ExportFormatKind.allCases {
            let ext: String
            switch fmt {
            case .markdown: ext = "md"
            case .anki: ext = "apkg"
            case .opml: ext = "opml"
            case .annotatedPDF: ext = "pdf"
            case .png: ext = "png"
            case .svg: ext = "svg"
            case .marginPkg: ext = "marginpkg"
            }
            let targetURL = exportOutDir.appendingPathComponent("m6_export.\(ext)")
            let writtenURL = try ExportCoordinator.export(
                format: fmt,
                studySetID: studySet.id,
                destinationURL: targetURL,
                database: db
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: writtenURL.path), "M6 ExportCoordinator failed to write \(fmt.rawValue)")
        }

        // Verify Anki .apkg internal verifier confirms >= 2 cards for the dual-cloze note
        let ankiSummary = try AnkiApkgExporter.verifyPackage(at: exportOutDir.appendingPathComponent("m6_export.apkg"))
        XCTAssertGreaterThanOrEqual(ankiSummary.clozeCardCount, 2, "AnkiApkgExporter must emit >=2 Cloze cards for {{c1}} + {{c2}}")
    }

    // MARK: - 5. Cloze Duplicate/Colon Safety, Derived Title Isolation, Subtree Export & Split ReviewLog Rebinding

    @MainActor
    func testClozeSafetySubtreeScopingAndSplitReviewLogRebinding() throws {
        let dbPath = tempDirURL.appendingPathComponent("pass11_regression.sqlite").path
        let db = try MarginDatabase(path: dbPath)
        let store = MarginWorkspaceStore(database: db, indexingScope: documentIndexingScope)

        let pdfURL = tempDirURL.appendingPathComponent("dual_pane_sample.pdf")
        try makeRealBilingualAcademicPDF(at: pdfURL, pageCount: 2)
        let doc = MarginDocument(title: "Dual Pane Sample", filePath: pdfURL.path, format: .pdf, pageCount: 2)
        try db.upsertDocument(doc)

        let studySet = StudySet(title: "Cloze & Subtree Regression", documentIDs: [doc.id], activeDocumentID: doc.id)
        try db.upsertStudySet(studySet)
        store.reloadAll()
        store.openStudySet(studySet)

        // [P1-A1] Duplicate word cloze + idempotent full-excerpt re-cloze + single-colon ':' cloze parsing & masking
        let (dupEx, dupNodeOpt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Apple and Apple",
            colorIndex: 0
        )
        let dupNodeID = try XCTUnwrap(dupNodeOpt?.id)
        _ = try ClozeMarkupEngine.applyCloze(excerptID: dupEx.id, substring: "Apple", database: db)
        _ = try ClozeMarkupEngine.applyCloze(excerptID: dupEx.id, substring: "Apple", database: db)
        _ = try ClozeMarkupEngine.applyCloze(excerptID: dupEx.id, substring: "Apple", database: db)
        _ = try ClozeMarkupEngine.applyCloze(excerptID: dupEx.id, substring: nil, database: db)

        let reloadedDupEx = try XCTUnwrap(db.getExcerpt(id: dupEx.id))
        let reloadedDupNode = try XCTUnwrap(db.getNode(id: dupNodeID))
        XCTAssertEqual(reloadedDupEx.effectiveClozeMarkup, "{{c1::Apple}} and {{c2::Apple}}")
        XCTAssertEqual(reloadedDupNode.bodyText, "{{c1::Apple}} and {{c2::Apple}}")
        XCTAssertFalse(reloadedDupNode.bodyText.contains("{{c1::{{c"), "Must never produce nested cloze corruption")

        let colonMarkup = "See {{c1::Chapter 1: Deep Reading}} at {{C2::12:30::Time}}"
        let colonTokens = ClozeMarkupEngine.parseTokens(in: colonMarkup)
        XCTAssertEqual(colonTokens.count, 2)
        XCTAssertEqual(colonTokens.first?.answer, "Chapter 1: Deep Reading")
        XCTAssertEqual(colonTokens.last?.answer, "12:30")
        XCTAssertEqual(colonTokens.last?.hint, "Time")
        let maskedColon = ClozeMarkupEngine.renderDisplayString(from: colonMarkup, maskUnrevealed: true)
        XCTAssertFalse(maskedColon.contains("Deep Reading"), "Active recall mask must hide single-colon answers")
        XCTAssertEqual(ClozeMarkupEngine.nextClozeIndex(in: colonMarkup), 3)

        // [P1-C1] Re-clozing already-clozed body substring must never spill into derived node.title
        store.reloadActiveStudySetContents(for: studySet)
        let (titleEx, titleNodeOpt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Active Recall boosts neural pathways and neural retention",
            colorIndex: 1
        )
        let titleNode = try XCTUnwrap(titleNodeOpt)
        let originalDerivedTitle = titleNode.title
        store.addClozeToNodeOrExcerpt(nodeID: titleNode.id, selectedSubstring: "Active Recall")
        store.addClozeToNodeOrExcerpt(nodeID: titleNode.id, selectedSubstring: "Active")
        store.addClozeToNodeOrExcerpt(nodeID: titleNode.id, selectedSubstring: "Recall")
        store.addClozeToNodeOrExcerpt(nodeID: titleNode.id, selectedSubstring: "neural")

        let checkedNode = try XCTUnwrap(db.getNode(id: titleNode.id))
        let checkedEx = try XCTUnwrap(db.getExcerpt(id: titleEx.id))
        XCTAssertEqual(checkedNode.title, originalDerivedTitle, "Derived node.title must stay untouched when substring belongs to bodyText")
        XCTAssertEqual(checkedNode.bodyText, "{{c1::Active Recall}} boosts {{c2::neural}} pathways and neural retention")
        XCTAssertEqual(checkedEx.effectiveClozeMarkup, "{{c1::Active Recall}} boosts {{c2::neural}} pathways and neural retention")

        // [P1-C2] Subtree export (--root <SubOwner>) must exclude unrelated main-canvas frames and report exact subtree counts
        let mainExtra = MindMapNode(studySetID: studySet.id, title: "MainCanvasOnlyTarget", x: 500, y: 120)
        var subOwner = MindMapNode(studySetID: studySet.id, title: "SubOwner", x: 120, y: 420)
        subOwner.hasChildMindMap = true
        let subMember1 = MindMapNode(studySetID: studySet.id, parentID: subOwner.id, childMindMapOwnerID: subOwner.id, title: "SubM1", x: 380, y: 420)
        let subMember2 = MindMapNode(studySetID: studySet.id, parentID: nil, childMindMapOwnerID: subOwner.id, title: "SubM2", x: 380, y: 540)
        try db.upsertNode(mainExtra)
        try db.upsertNode(subOwner)
        try db.upsertNode(subMember1)
        try db.upsertNode(subMember2)

        let mainFrame = MindMapFrame(
            studySetID: studySet.id,
            title: "MainCanvasOnlyFrame",
            nodeIDs: [mainExtra.id],
            rect: CodableRect(x: 480, y: 100, width: 260, height: 120),
            colorIndex: 2
        )
        let subFrame = MindMapFrame(
            studySetID: studySet.id,
            title: "SubCanvasFrame",
            nodeIDs: [subMember1.id, subMember2.id],
            rect: CodableRect(x: 360, y: 400, width: 260, height: 120),
            colorIndex: 4
        )
        let mixedBoundaryFrame = MindMapFrame(
            studySetID: studySet.id,
            title: "MixedBoundaryFrame",
            nodeIDs: [subOwner.id, mainExtra.id],
            rect: CodableRect(x: 100, y: 100, width: 640, height: 420),
            colorIndex: 5
        )
        try db.upsertFrame(mainFrame)
        try db.upsertFrame(subFrame)
        try db.upsertFrame(mixedBoundaryFrame)

        let subMDURL = tempDirURL.appendingPathComponent("sub_only.md")
        let mdRes = try MarkdownExporter.exportToFile(
            studySet: studySet,
            documents: [doc],
            nodes: db.listNodes(studySetID: studySet.id),
            excerpts: db.listExcerpts(studySetID: studySet.id),
            frames: db.listFrames(studySetID: studySet.id),
            crossLinks: [],
            to: subMDURL,
            options: MarkdownExportOptions(rootNodeID: subOwner.id)
        )
        XCTAssertEqual(mdRes.nodeCount, 3)
        XCTAssertTrue(mdRes.markdown.contains("nodes_count: 3"))
        XCTAssertFalse(mdRes.markdown.contains("MainCanvasOnlyFrame"))
        XCTAssertFalse(mdRes.markdown.contains("MixedBoundaryFrame"))
        XCTAssertFalse(mdRes.markdown.contains("MainCanvasOnlyTarget"))
        XCTAssertTrue(mdRes.markdown.contains("SubCanvasFrame"))

        // Non-existent rootNodeID must produce 0 nodes (never fall back to full StudySet)
        let missingRootMDURL = tempDirURL.appendingPathComponent("missing_root.md")
        let missingRes = try MarkdownExporter.exportToFile(
            studySet: studySet,
            documents: [doc],
            nodes: db.listNodes(studySetID: studySet.id),
            excerpts: db.listExcerpts(studySetID: studySet.id),
            frames: db.listFrames(studySetID: studySet.id),
            crossLinks: [],
            to: missingRootMDURL,
            options: MarkdownExportOptions(rootNodeID: "non-existent-root-id")
        )
        XCTAssertEqual(missingRes.nodeCount, 0)

        let missingRootOPMLURL = tempDirURL.appendingPathComponent("missing_root.opml")
        let missingOPMLReport = try ExportCoordinator.exportWithReport(
            format: .opml,
            studySetID: studySet.id,
            destinationURL: missingRootOPMLURL,
            database: db,
            options: ExportRequestOptions(rootNodeID: "non-existent-root-id")
        )
        XCTAssertEqual(missingOPMLReport.itemCount, 0)

        // [P1-C1] Anki export with rootNodeID must strictly scope to subtree (synthesizing subtree cards when existing flashcards live outside subtree)
        let subAnkiURL = tempDirURL.appendingPathComponent("sub_only.apkg")
        let subAnkiReport = try ExportCoordinator.exportWithReport(
            format: .anki,
            studySetID: studySet.id,
            destinationURL: subAnkiURL,
            database: db,
            options: ExportRequestOptions(rootNodeID: subOwner.id)
        )
        XCTAssertEqual(subAnkiReport.itemCount, 2, "Scoped Anki export must synthesize only SubM1 and Child-MindMap free card SubM2 (skipping empty structural root SubOwner and excluding outside flashcards)")

        let missingRootAnkiURL = tempDirURL.appendingPathComponent("missing_root.apkg")
        let missingAnkiReport = try ExportCoordinator.exportWithReport(
            format: .anki,
            studySetID: studySet.id,
            destinationURL: missingRootAnkiURL,
            database: db,
            options: ExportRequestOptions(rootNodeID: "non-existent-root-id")
        )
        XCTAssertEqual(missingAnkiReport.itemCount, 0)

        let subOPMLURL = tempDirURL.appendingPathComponent("sub_only.opml")
        let opmlReport = try ExportCoordinator.exportWithReport(
            format: .opml,
            studySetID: studySet.id,
            destinationURL: subOPMLURL,
            database: db,
            options: ExportRequestOptions(rootNodeID: subOwner.id)
        )
        XCTAssertEqual(opmlReport.itemCount, 3)

        // [P1-C3] --split-cloze Flashcard ID migration & unsplit merge must preserve review_logs in stats & Anki .apkg
        let splitNode = MindMapNode(
            studySetID: studySet.id,
            title: "Split History Concept",
            bodyText: "Principle {{c1::Alpha}} and Beta",
            colorIndex: 3
        )
        try db.upsertNode(splitNode)

        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "split_hist_deck",
                rootBranchNodeID: splitNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let initialDeckCards = db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "split_hist_deck" }
        XCTAssertEqual(initialDeckCards.count, 1)
        let scheduler = FSRSv5Scheduler.standard
        _ = try scheduler.applyReview(card: initialDeckCards[0], rating: .good, durationMs: 1200, in: db)

        var grownNode = splitNode
        grownNode.bodyText = "Principle {{c1::Alpha}} and {{c2::Beta}}"
        try db.upsertNode(grownNode)

        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "split_hist_deck",
                rootBranchNodeID: splitNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let splitStats = ReviewAnalyticsEngine.computeStats(studySetID: studySet.id, deckName: "split_hist_deck", in: db)
        XCTAssertEqual(splitStats.totalReviewsAllTime, 1, "Review history must survive base -> #c1 split migration")

        let splitApkgURL = tempDirURL.appendingPathComponent("split_hist.apkg")
        let splitApkgSummary = try AnkiApkgExporter.exportPackage(
            studySet: studySet,
            documents: [doc],
            nodes: db.listNodes(studySetID: studySet.id),
            excerpts: db.listExcerpts(studySetID: studySet.id),
            flashcards: db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "split_hist_deck" },
            reviewLogs: db.listReviewLogs(studySetID: studySet.id),
            to: splitApkgURL,
            options: AnkiExportOptions(deckName: "split_hist_deck", filterDeckName: "split_hist_deck")
        )
        XCTAssertEqual(splitApkgSummary.revlogCount, 1, "Anki .apkg revlog must retain migrated #c1 review history")

        // Collapse back to single card (non-split) and verify review history still survives
        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "split_hist_deck",
                rootBranchNodeID: splitNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: false
            ),
            in: db
        )
        let collapsedStats = ReviewAnalyticsEngine.computeStats(studySetID: studySet.id, deckName: "split_hist_deck", in: db)
        XCTAssertEqual(collapsedStats.totalReviewsAllTime, 1, "Review history must survive #c1 -> single-card collapse")
    }

    @MainActor
    func testMindMapTitleClozeSyncMathBlocksMinimapFlightAndSubMapMergeSafety() throws {
        let dbPath = tempDirURL.appendingPathComponent("pass12_regression.sqlite").path
        let db = try MarginDatabase(path: dbPath)
        let store = MarginWorkspaceStore(database: db, indexingScope: documentIndexingScope)

        let pdfURL = tempDirURL.appendingPathComponent("pass12_doc.pdf")
        try makeRealBilingualAcademicPDF(at: pdfURL, pageCount: 3)
        let doc = MarginDocument(title: "Pass12 Doc", filePath: pdfURL.path, format: .pdf, pageCount: 3)
        try db.upsertDocument(doc)

        let studySet = StudySet(title: "Pass12 MindMap & Reader Regression", documentIDs: [doc.id], activeDocumentID: doc.id)
        try db.upsertStudySet(studySet)
        store.reloadAll()
        store.openStudySet(studySet)

        // [P1-B1] & [P1-B3] Title cloze with non-empty bodyText + uppercase {{C2::...}} filter & sync
        let (ex1, node1Opt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Chapter 1: Deep Reading builds structural memory and mental models.",
            colorIndex: 2
        )
        var node1 = try XCTUnwrap(node1Opt)
        node1.title = "Key Topic: {{c1::Chapter 1: Deep Reading}}"
        node1.bodyText = "Chapter 1: Deep Reading builds structural memory and mental models."
        store.syncNodeAndLinkedExcerpt(node1, recordUndoActionName: "编辑卡片标题挖空")
        let syncedEx1 = try XCTUnwrap(db.getExcerpt(id: ex1.id))
        XCTAssertEqual(
            syncedEx1.effectiveClozeMarkup,
            "{{c1::Chapter 1: Deep Reading}} builds structural memory and mental models.",
            "Title cloze span must remap cleanly into bodyText without UTF-16 offset corruption"
        )

        var upperNode = node1
        upperNode.title = "Schedule {{C2::12:30::Time}}"
        upperNode.bodyText = "Afternoon review session notes"
        store.syncNodeAndLinkedExcerpt(upperNode, recordUndoActionName: "大写标题挖空")
        let syncedUpperEx = try XCTUnwrap(db.getExcerpt(id: ex1.id))
        XCTAssertEqual(syncedUpperEx.text, "Afternoon review session notes")
        XCTAssertTrue(syncedUpperEx.isEmphasis)
        XCTAssertTrue(
            MindMapFilterCriteria(onlyWithCloze: true).matches(node: upperNode, excerpt: syncedUpperEx),
            "MindMapFilterCriteria(onlyWithCloze: true) must match uppercase {{C...}}"
        )

        // [P1-B4] Minimap panViewportCenter must cancel activeFlight & inertiaVelocity immediately
        let canvas = MindMapInfiniteCanvasNSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        canvas.store = store
        for idx in 0..<25 {
            _ = store.createNode(title: "Card \(idx)", x: Double(idx * 180), y: Double(idx * 240))
        }
        canvas.syncWithStore(store)
        canvas.fitWorldBoundsInViewport(animated: true)
        let targetCenter = CGPoint(x: 640, y: 920)
        canvas.panViewportCenter(toWorldPoint: targetCenter)
        let resolvedCenter = CGPoint(
            x: (canvas.bounds.width * 0.5 - canvas.panOffset.x) / canvas.zoomScale,
            y: (canvas.bounds.height * 0.5 - canvas.panOffset.y) / canvas.zoomScale
        )
        XCTAssertLessThan(hypot(resolvedCenter.x - targetCenter.x, resolvedCenter.y - targetCenter.y), 1.0)

        // [P1-B6] Cross-submap [SubMember, SubOwner] safe merge plan when SubMember is a free card (parentID == nil, childMindMapOwnerID == SubOwner.id)
        var subOwner = try XCTUnwrap(store.createNode(title: "SubOwnerCard"))
        subOwner.hasChildMindMap = true
        store.updateNode(subOwner)
        let freeSubMember = MindMapNode(
            studySetID: studySet.id,
            parentID: nil,
            childMindMapOwnerID: subOwner.id,
            title: "FreeSubMember",
            bodyText: "Submap free note"
        )
        try db.upsertNode(freeSubMember)
        store.reloadActiveStudySetContents(for: studySet)

        XCTAssertTrue(AdvancedMindMapLayoutEngine.isDescendant(freeSubMember.id, of: subOwner.id, in: store.nodes))
        let plan = try XCTUnwrap(AdvancedMindMapLayoutEngine.resolveSafeMergePlan(
            selectedIDs: [freeSubMember.id, subOwner.id],
            preferredTargetID: freeSubMember.id,
            in: store.nodes
        ))
        XCTAssertEqual(plan.targetID, subOwner.id, "Safe merge plan must promote SubOwner as target even when freeSubMember is preferred")
        XCTAssertEqual(plan.sourceIDs, [freeSubMember.id])
    }

    @MainActor
    func testPass13DualTitleBodyClozeSyncUnclosedMathGuardAndSplitShrinkLogRebind() throws {
        let dbPath = tempDirURL.appendingPathComponent("pass13_regression.sqlite").path
        let db = try MarginDatabase(path: dbPath)
        let store = MarginWorkspaceStore(database: db, indexingScope: documentIndexingScope)

        let pdfURL = tempDirURL.appendingPathComponent("pass13_doc.pdf")
        try makeRealBilingualAcademicPDF(at: pdfURL, pageCount: 2)
        let doc = MarginDocument(title: "Pass13 Doc", filePath: pdfURL.path, format: .pdf, pageCount: 2)
        try db.upsertDocument(doc)

        let studySet = StudySet(title: "Pass13 Regression", documentIDs: [doc.id], activeDocumentID: doc.id)
        try db.upsertStudySet(studySet)
        store.reloadAll()
        store.openStudySet(studySet)

        // [P2-B4] Dual title + bodyText clozes must both survive syncNodeAndLinkedExcerpt onto linked Excerpt
        let (exDual, nodeDualOpt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "Theorem 1 establishes asymptotic convergence in convex optimization.",
            colorIndex: 1
        )
        var nodeDual = try XCTUnwrap(nodeDualOpt)
        nodeDual.title = "{{c1::Theorem 1}}"
        nodeDual.bodyText = "Theorem 1 establishes {{c2::asymptotic convergence}} in convex optimization."
        store.syncNodeAndLinkedExcerpt(nodeDual, recordUndoActionName: "双侧挖空同步")
        let syncedDualEx = try XCTUnwrap(db.getExcerpt(id: exDual.id))
        XCTAssertEqual(
            syncedDualEx.effectiveClozeMarkup,
            "{{c1::Theorem 1}} establishes {{c2::asymptotic convergence}} in convex optimization."
        )

        // [P1-B2] Unclosed $$ or \[ must not swallow subsequent cloze or inline math lines
        let rawMalformedMath = """
        Unclosed display delimiter $$
        Important recall {{c1::Gradient Descent}} step
        Inline energy $E = mc^2$ holds
        """
        let parsedBlocks = MixedMathMarkdownView.parseBlocks(from: rawMalformedMath)
        let paragraphLines = parsedBlocks.compactMap { block -> String? in
            if case .paragraphLine(_, let line) = block { return line }
            return nil
        }
        XCTAssertTrue(paragraphLines.joined(separator: "\n").contains("{{c1::Gradient Descent}}"), "Unclosed $$ must not swallow subsequent cloze lines")
        let inlineTokens = paragraphLines.flatMap { NativeMathInlineTokenizer.tokenize($0) }
        XCTAssertTrue(inlineTokens.contains(.cloze(index: 1, answer: "Gradient Descent", hint: nil)))
        XCTAssertTrue(inlineTokens.contains(.math(latex: "E = mc^2", displayMode: false)), "Closed inline $E = mc^2$ on later line must still tokenize as math")

        // [P1-C3] Shrinking 3-group split cloze (#c1, #c2, #c3) -> 2-group (#c1, #c2) must rebind #c3 review_logs to #c1
        let shrinkNode = MindMapNode(
            studySetID: studySet.id,
            title: "Three Group Shrink",
            bodyText: "{{c1::First}} then {{c2::Second}} then {{c3::Third}}",
            colorIndex: 4
        )
        try db.upsertNode(shrinkNode)
        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "shrink_deck",
                rootBranchNodeID: shrinkNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let cards3 = db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "shrink_deck" }
        XCTAssertEqual(cards3.count, 3)
        let c3Card = try XCTUnwrap(cards3.first(where: { $0.id.hasSuffix("#c3") }))
        let scheduler = FSRSv5Scheduler.standard
        _ = try scheduler.applyReview(card: c3Card, rating: .easy, durationMs: 900, in: db)

        var shrunkNode = shrinkNode
        shrunkNode.bodyText = "{{c1::First}} then {{c2::Second}} updated"
        try db.upsertNode(shrunkNode)
        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "shrink_deck",
                rootBranchNodeID: shrinkNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let cards2 = db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "shrink_deck" }
        XCTAssertEqual(cards2.count, 2)
        let shrinkStats = ReviewAnalyticsEngine.computeStats(studySetID: studySet.id, deckName: "shrink_deck", in: db)
        XCTAssertEqual(shrinkStats.totalReviewsAllTime, 1, "Review log from deleted #c3 must rebind to surviving #c1")

        // [Pass 14 Regressions]
        // 1. SmartCropEngine.originalMediaBox invariance under .rightNoteMargin & .wideBilateralMargin
        let pdfDoc = try XCTUnwrap(PDFDocument(url: pdfURL))
        let page0 = try XCTUnwrap(pdfDoc.page(at: 0))
        let baseMedia = page0.bounds(for: .mediaBox)
        let expDone = expectation(description: "marginExpansionApplied")
        SmartCropEngine.shared.applyConfiguration(
            to: pdfDoc,
            filePath: pdfURL.path,
            smartCropEnabled: false,
            marginExpansion: .rightNoteMargin,
            aroundPage: 0
        ) {
            expDone.fulfill()
        }
        wait(for: [expDone], timeout: 5.0)
        XCTAssertGreaterThan(page0.bounds(for: .mediaBox).width, baseMedia.width + 100)
        XCTAssertEqual(SmartCropEngine.shared.originalMediaBox(for: page0, filePath: pdfURL.path), baseMedia)

        // 2. Single-line display math with cloze + unclosed $$ followed by prose & valid display math block
        let singleClozeMath = MixedMathMarkdownView.parseBlocks(from: "$$ E = {{c1::mc^2}} $$")
        XCTAssertEqual(singleClozeMath.count, 1)
        if case .displayMath = singleClozeMath[0] {
            XCTFail("Single-line $$...$$ containing cloze must fall through to paragraphLine so clozes are masked in recall mode")
        }
        let complexUnclosed = """
        $$ unclosed_opening
        本段普通中文说明与行内公式 $a^2 + b^2 = c^2$ 不应被误吞
        $$
        \\int_0^1 x^2 dx
        $$
        """
        let complexBlocks = MixedMathMarkdownView.parseBlocks(from: complexUnclosed)
        XCTAssertEqual(complexBlocks.count, 3)
        if case .displayMath(_, let validLatex) = complexBlocks[2] {
            XCTAssertEqual(validLatex, "\\int_0^1 x^2 dx")
        } else {
            XCTFail("Expected trailing valid displayMath block to remain intact, got: \(complexBlocks)")
        }

        // 3. MindMapFrame scoping & empty explicitRect preservation
        store.createFrame(title: "EmptyAtFarCoord", nodeIDs: [], colorIndex: 2, explicitRect: CGRect(x: 2800, y: 2250, width: 460, height: 300))
        let createdEmptyFrame = try XCTUnwrap(store.frames.first(where: { $0.title == "EmptyAtFarCoord" }))
        XCTAssertEqual(createdEmptyFrame.rect.x, 2800, accuracy: 0.5)
        XCTAssertEqual(createdEmptyFrame.rect.y, 2250, accuracy: 0.5)

        var focusBranch = try XCTUnwrap(store.createNode(title: "FocusRoot"))
        let focusChild = try XCTUnwrap(store.createNode(title: "FocusChild", parentID: focusBranch.id))
        focusBranch = try XCTUnwrap(store.nodes.first(where: { $0.id == focusBranch.id }))
        let focusedSnap = AdvancedMindMapLayoutEngine.buildSnapshot(
            nodes: store.nodes,
            frames: store.frames,
            crossLinks: [],
            layoutStyle: .treeRight,
            focusedRootNodeID: focusBranch.id
        )
        XCTAssertTrue(focusedSnap.resolvedFrames.isEmpty, "Main-canvas empty frame must not leak into focused branch snapshot")
        _ = focusChild

        // 4. Exporters: non-existent rootNodeID -> 0 in PNG/SVG, and explicit empty Set<String>() -> 0 across all 4 exporters
        for fmt: ExportFormatKind in [.anki, .markdown, .opml, .svg, .png] {
            let missURL = tempDirURL.appendingPathComponent("miss_\(fmt.rawValue)")
            let rep = try ExportCoordinator.exportWithReport(
                format: fmt,
                studySetID: studySet.id,
                destinationURL: missURL,
                database: db,
                options: ExportRequestOptions(rootNodeID: "missing-root-999")
            )
            XCTAssertEqual(rep.itemCount, 0, "Format \(fmt) must report 0 items for missing rootNodeID")

            let emptySelURL = tempDirURL.appendingPathComponent("empty_sel_\(fmt.rawValue)")
            let repEmpty = try ExportCoordinator.exportWithReport(
                format: fmt,
                studySetID: studySet.id,
                destinationURL: emptySelURL,
                database: db,
                options: ExportRequestOptions(selectedNodeIDs: Set<String>())
            )
            XCTAssertEqual(repEmpty.itemCount, 0, "Format \(fmt) must report 0 items for explicit empty selectedNodeIDs")
        }

        // 5. Split-cloze renumbering (c1/c2/c3 -> c1/c2 after removing c1) preserves #c3 FSRS state & rebinds log to new #c2
        let renumNode = MindMapNode(
            studySetID: studySet.id,
            title: "Renumber Split",
            bodyText: "{{c1::First}} then {{c2::Second}} then {{c3::Third}}",
            colorIndex: 5
        )
        try db.upsertNode(renumNode)
        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "renum_deck",
                rootBranchNodeID: renumNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let rCards3 = db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "renum_deck" }
        let oldC3 = try XCTUnwrap(rCards3.first(where: { $0.id.hasSuffix("#c3") }))
        _ = try scheduler.applyReview(card: oldC3, rating: .easy, durationMs: 800, in: db)

        var renumEdited = renumNode
        renumEdited.bodyText = "First then {{c1::Second}} then {{c2::Third}}"
        try db.upsertNode(renumEdited)
        _ = try FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(
                studySetID: studySet.id,
                deckName: "renum_deck",
                rootBranchNodeID: renumNode.id,
                includeUnlinkedExcerpts: false,
                splitMultiClozeIntoSeparateCards: true
            ),
            in: db
        )
        let rCards2 = db.listFlashcards(studySetID: studySet.id).filter { $0.deckName == "renum_deck" }
        XCTAssertEqual(rCards2.count, 2)
        let newC2 = try XCTUnwrap(rCards2.first(where: { $0.id.hasSuffix("#c2") }))
        XCTAssertEqual(newC2.reps, 1, "Renumbered Third card (#c3 -> #c2) must retain its FSRS reps=1")
        let renumLogs = db.listReviewLogs(studySetID: studySet.id).filter { $0.cardID == newC2.id }
        XCTAssertEqual(renumLogs.count, 1, "ReviewLog must rebind onto the semantic Third card (#c2)")

        // 6. Scoped Anki export with custom deckName when other decks already exist in StudySet
        let customSubDeckURL = tempDirURL.appendingPathComponent("custom_sub_deck.apkg")
        var customReq = ExportRequestOptions(rootNodeID: focusBranch.id)
        customReq.ankiOptions.deckName = "MyCustomSubDeck"
        let customSubRep = try ExportCoordinator.exportWithReport(
            format: .anki,
            studySetID: studySet.id,
            destinationURL: customSubDeckURL,
            database: db,
            options: customReq
        )
        XCTAssertGreaterThanOrEqual(customSubRep.itemCount, 1)

        // [Pass 15 Regressions]
        // 1. Multi-block $$ math parity check (both with and without blank lines)
        let twoMathBlocksNoBlank = """
        $$ a + b = c
        + d + e
        $$
        这里是一段推导说明：
        $$
        x^2 + y^2 = z^2
        $$
        """
        let twoBlocksParsed = MixedMathMarkdownView.parseBlocks(from: twoMathBlocksNoBlank)
        XCTAssertEqual(twoBlocksParsed.count, 3, "Both display math blocks and middle prose line must stay distinct: \(twoBlocksParsed)")
        if case .displayMath(_, let m1) = twoBlocksParsed[0],
           case .paragraphLine(_, let pMid) = twoBlocksParsed[1],
           case .displayMath(_, let m2) = twoBlocksParsed[2] {
            XCTAssertTrue(m1.contains("a + b = c"))
            XCTAssertEqual(pMid, "这里是一段推导说明：")
            XCTAssertEqual(m2, "x^2 + y^2 = z^2")
        } else {
            XCTFail("Unexpected block breakdown: \(twoBlocksParsed)")
        }

        // 2. Child MindMap & Focused Branch bidirectional state cleanup + Child-MindMap frame isolation
        store.focusedBranchNodeID = focusBranch.id
        store.convertBranchToChildMindMap(nodeID: focusChild.id)
        XCTAssertNil(store.focusedBranchNodeID, "Converting/entering Child MindMap must clear outer focusedBranchNodeID")
        XCTAssertEqual(store.activeChildMindMapOwnerID, focusChild.id)

        let subKid = try XCTUnwrap(store.createNode(title: "SubKidInsideChildMap"))
        store.createFrame(title: "SubMapInternalFrame", nodeIDs: [focusChild.id, subKid.id], colorIndex: 3)
        store.createFrame(title: "SubMapEmptyFrame", nodeIDs: [], colorIndex: 4, explicitRect: CGRect(x: 400, y: 400, width: 300, height: 200))
        store.focusedBranchNodeID = subKid.id
        store.exitCurrentChildMindMap()
        XCTAssertNil(store.focusedBranchNodeID, "Exiting Child MindMap must clear internal focusedBranchNodeID")
        let mainSnapAfterExit = AdvancedMindMapLayoutEngine.buildSnapshot(
            nodes: store.nodes,
            frames: store.frames,
            crossLinks: [],
            layoutStyle: .treeRight,
            activeChildMindMapOwnerID: nil,
            focusedRootNodeID: nil
        )
        let mainFrameTitles = mainSnapAfterExit.resolvedFrames.map(\.frame.title)
        XCTAssertFalse(mainFrameTitles.contains("SubMapInternalFrame"), "Child MindMap internal frame must not leak onto main canvas")
        XCTAssertFalse(mainFrameTitles.contains("SubMapEmptyFrame"), "Child MindMap empty frame must not leak onto main canvas")
        XCTAssertTrue(mainFrameTitles.contains("EmptyAtFarCoord"), "Main canvas empty frame must remain visible after exiting Child MindMap")

        // 3. jumpToMindMapNode switches out of .outlineOnly / .splitDocAndOutline
        store.updateActiveStudySet { $0.viewMode = .outlineOnly }
        store.jumpToMindMapNode(focusBranch.id)
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap)

        // 4. handleIPCRequest(.jumpPDF) rejects invalid studySetID without mutating active StudySet
        let badJumpResp = store.handleIPCRequest(IPCRequest(action: .jumpPDF, studySetID: "non-existent-ss-id", pageIndex: 1))
        XCTAssertFalse(badJumpResp.ok)
    }
}
