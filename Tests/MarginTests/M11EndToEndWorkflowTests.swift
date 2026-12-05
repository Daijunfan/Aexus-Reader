import XCTest
import Foundation
import SwiftUI
import AppKit
import PDFKit
import CoreGraphics
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

final class M11EndToEndWorkflowTests: XCTestCase {

    private var tempDir: URL!
    private var dbPath: String!
    private var database: MarginDatabase!
    private var documentIndexingScope: MarginDocumentIndexingScope!

    override func setUpWithError() throws {
        try super.setUpWithError()
        documentIndexingScope = MarginDocumentIndexingScope()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aexus_m11_e2e_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbPath = tempDir.appendingPathComponent("test_margin.sqlite").path
        database = try MarginDatabase(path: dbPath)
        try ensureMultiFormatSamplesExist()
    }

    override func tearDown() async throws {
        if let documentIndexingScope {
            await documentIndexingScope.closeAndJoin(cancelPending: true)
        }
        documentIndexingScope = nil
        database = nil
        if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try await super.tearDown()
    }

    private func ensureMultiFormatSamplesExist() throws {
        let sampleDir = URL(fileURLWithPath: "/tmp/aexus_margin_samples", isDirectory: true)
        let epubURL = sampleDir.appendingPathComponent("quantum_computing_guide.epub")
        let mdURL = sampleDir.appendingPathComponent("category_theory_notes.md")
        let pngURL = sampleDir.appendingPathComponent("ocr_formula_page.png")
        let pdfURL = sampleDir.appendingPathComponent("ocr_formula_scan.pdf")

        if FileManager.default.fileExists(atPath: epubURL.path),
           FileManager.default.fileExists(atPath: mdURL.path),
           FileManager.default.fileExists(atPath: pngURL.path),
           FileManager.default.fileExists(atPath: pdfURL.path) {
            return
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = repoRoot.appendingPathComponent("Scripts/generate_multiformat_samples.py")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            XCTFail("Missing sample generator at \(scriptURL.path)")
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptURL.path, "--output-dir", sampleDir.path]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "Sample generator must exit cleanly")
    }

    @MainActor
    func testDocumentIndexingDrainCompletesSearchablePDFText() async throws {
        let marker = "AexusDrainRegressionText"
        let pdfURL = tempDir.appendingPathComponent("drain_fixture.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let consumer = try XCTUnwrap(CGDataConsumer(url: pdfURL as CFURL))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (marker as NSString).draw(
            at: NSPoint(x: 72, y: 720),
            withAttributes: [.font: NSFont.systemFont(ofSize: 18)]
        )
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()

        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let imported = store.importDocuments(urls: [pdfURL])
        XCTAssertEqual(imported.count, 1)
        let document = try XCTUnwrap(imported.first)

        // This must await the real worker. A successful drain alone does not
        // prove that PDF extraction and the durable search index succeeded.
        await documentIndexingScope.closeAndJoin(cancelPending: false)
        let pageText = try XCTUnwrap(database.getDocumentPageText(documentID: document.id, pageIndex: 0))
        XCTAssertTrue(pageText.rawText.contains(marker))
        let hits = database.searchFTS(
            query: marker,
            documentID: document.id,
            kinds: [.documentPage]
        )
        XCTAssertTrue(hits.contains {
            $0.documentID == document.id && $0.pageIndex == 0 && $0.kind == .documentPage
        })
    }

    // MARK: - 1. Multi-Format Import (PDF / EPUB 3 / Markdown / PNG) & Multi-Doc StudySet

    @MainActor
    func testMultiFormatImportAndDualStudySetMounting() throws {
        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let folder = store.createFolder(name: "量子信息与范畴论精读")
        XCTAssertEqual(store.folders.count, 1)

        let sampleDir = URL(fileURLWithPath: "/tmp/aexus_margin_samples", isDirectory: true)
        let pdfURL = sampleDir.appendingPathComponent("ocr_formula_scan.pdf")
        let epubURL = sampleDir.appendingPathComponent("quantum_computing_guide.epub")
        let mdURL = sampleDir.appendingPathComponent("category_theory_notes.md")
        let pngURL = sampleDir.appendingPathComponent("ocr_formula_page.png")

        var importURLs: [URL] = [pdfURL, epubURL, mdURL, pngURL]
        let mn4SamplePath = "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/01_样本文档_为什么看懂了不等于学会.pdf"
        if FileManager.default.fileExists(atPath: mn4SamplePath) {
            let copiedMN4 = tempDir.appendingPathComponent("mn4_guide_01.pdf")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: mn4SamplePath), to: copiedMN4)
            importURLs.append(copiedMN4)
        }

        let imported = store.importDocuments(urls: importURLs, intoFolderID: folder.id)
        XCTAssertEqual(imported.count, importURLs.count)

        let formats = Set(imported.map(\.format))
        XCTAssertTrue(formats.contains(.pdf))
        XCTAssertTrue(formats.contains(.epub))
        XCTAssertTrue(formats.contains(.markdown))
        XCTAssertTrue(formats.contains(.image))

        guard let pdfDoc = imported.first(where: { $0.originalFilePath == pdfURL.path || $0.filePath == pdfURL.path }),
              let epubDoc = imported.first(where: { $0.format == .epub }),
              let mdDoc = imported.first(where: { $0.format == .markdown }) else {
            XCTFail("Expected PDF, EPUB, and Markdown documents")
            return
        }

        XCTAssertEqual(pdfDoc.pageCount, 2)
        if let cover = pdfDoc.coverImagePath {
            XCTAssertTrue(FileManager.default.fileExists(atPath: cover))
        }

        let epubBytes = try Data(contentsOf: epubURL)
        let asciiWindow = String(decoding: epubBytes.prefix(80), as: UTF8.self)
        XCTAssertTrue(asciiWindow.contains("mimetypeapplication/epub+zip"))

        let studySet = store.createStudySet(
            title: "跨学科联合学习集",
            documentIDs: [pdfDoc.id],
            folderID: folder.id,
            openImmediately: true
        )
        XCTAssertEqual(store.activeStudySet?.id, studySet.id)
        XCTAssertEqual(store.mountedDocuments.count, 1)
        XCTAssertEqual(store.nodes.count, 1)

        store.attachDocument(epubDoc.id, toStudySetID: studySet.id)
        store.attachDocument(mdDoc.id, toStudySetID: studySet.id)
        XCTAssertEqual(store.mountedDocuments.count, 3)

        store.selectMountedDocument(pdfDoc.id)
        XCTAssertEqual(store.activeDocument?.id, pdfDoc.id)

        store.updateDocumentProgress(documentID: pdfDoc.id, pageIndex: 1)
        XCTAssertEqual(store.activeDocument?.currentPage, 1)
        XCTAssertEqual(store.activeDocument?.readingProgress ?? 0, 1.0, accuracy: 0.001)

        store.toggleBookmark(documentID: pdfDoc.id, pageIndex: 1)
        XCTAssertEqual(store.activeDocument?.bookmarks, [1])
        store.toggleBookmark(documentID: pdfDoc.id, pageIndex: 1)
        XCTAssertTrue(store.activeDocument?.bookmarks.isEmpty == true)
    }

    // MARK: - 2. Real Offline Apple Vision OCR on Scanned Chinese + English + Formula Page

    func testRealOfflineVisionOCROnScannedPDFAndRectCrop() throws {
        let pdfPath = "/tmp/aexus_margin_samples/ocr_formula_scan.pdf"
        _ = ReaderEngineServices.extractTOC(filePath: pdfPath)

        let fullPageOCR = try VisionOCREngine.performOfflineOCR(
            filePath: pdfPath,
            pageIndex: 1,
            cropRect: nil,
            scale: 2.5
        )
        let recognized = fullPageOCR.recognizedText
        XCTAssertFalse(recognized.isEmpty, "Offline Vision OCR must extract text from pure raster page")
        XCTAssertTrue(
            recognized.contains("薛定谔") || recognized.contains("演化") || recognized.contains("间隔重复") || recognized.contains("光学字符"),
            "Expected Chinese academic keywords in OCR output, got: \(recognized)"
        )
        XCTAssertTrue(
            recognized.contains("FSRS") || recognized.contains("120Hz") || recognized.contains("Vision") || recognized.contains("Unitary"),
            "Expected technical English tokens in OCR output, got: \(recognized)"
        )

        // Sub-rectangle normalized crop (bottom-left PDF origin: y=0.35..0.92 covers upper-middle content)
        let subCrop = CodableRect(x: 0.05, y: 0.35, width: 0.90, height: 0.58, isNormalized: true)
        let croppedOCR = try VisionOCREngine.performOfflineOCR(
            filePath: pdfPath,
            pageIndex: 1,
            cropRect: subCrop,
            scale: 2.5
        )
        XCTAssertFalse(croppedOCR.recognizedText.isEmpty)
        if let savedCrop = croppedOCR.croppedImagePath {
            XCTAssertTrue(FileManager.default.fileExists(atPath: savedCrop))
            try? FileManager.default.removeItem(atPath: savedCrop)
        }
    }

    // MARK: - 3. Excerpt -> MindMap -> Left-Drag Merge -> Child MindMap -> Outline -> 5 Layouts

    @MainActor
    func testExcerptMergeChildMindMapOutlineAndFiveLayouts() throws {
        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let docs = store.importDocuments(urls: [URL(fileURLWithPath: "/tmp/aexus_margin_samples/ocr_formula_scan.pdf")])
        let doc = try XCTUnwrap(docs.first)
        let ss = store.createStudySet(title: "脑图与大纲全链路验证", documentIDs: [doc.id], openImmediately: true)

        let rootID = try XCTUnwrap(store.nodes.first?.id)
        store.focusedNodeID = rootID

        let (ex1, n1Opt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 0,
            kind: .text,
            text: "被动阅读会产生流利性错觉，主动回忆才能重构神经突触连接。",
            rects: [CodableRect(x: 52, y: 610, width: 420, height: 32)],
            colorIndex: 0,
            autoAddNode: true,
            insertAsChild: true
        )
        let n1 = try XCTUnwrap(n1Opt)
        XCTAssertEqual(n1.parentID, rootID)
        XCTAssertEqual(ex1.linkedNodeID, n1.id)

        store.focusedNodeID = n1.id
        let (ex2, n2Opt) = store.createExcerpt(
            documentID: doc.id,
            pageIndex: 1,
            kind: .ocrText,
            text: "FSRS v5 记忆稳定性公式",
            ocrText: "R(t, S) = (1 + 19/81 * t / S)^(-0.5)",
            rects: [CodableRect(x: 0.1, y: 0.4, width: 0.8, height: 0.12, isNormalized: true)],
            colorIndex: 8,
            autoAddNode: true,
            insertAsChild: false
        )
        var n2 = try XCTUnwrap(n2Opt)
        XCTAssertEqual(n2.parentID, rootID)

        n2.comments.append(CommentBlock(kind: .latex, content: #"R(t, S) = \left(1 + \frac{19}{81}\frac{t}{S}\right)^{-1/2}"#))
        n2.tags = ["FSRS", "公式"]
        store.updateNode(n2)

        let n2Child = try XCTUnwrap(store.createNode(title: "FSRS 推导子卡片", bodyText: "幂律遗忘核", parentID: n2.id, colorIndex: 10))

        store.mergeNodes(sourceIDs: [n2.id], intoTargetID: n1.id)
        let mergedN1 = try XCTUnwrap(store.nodes.first(where: { $0.id == n1.id }))
        XCTAssertNil(store.nodes.first(where: { $0.id == n2.id }))
        XCTAssertTrue(mergedN1.mergedExcerptIDs.contains(ex2.id))
        XCTAssertTrue(mergedN1.tags.contains("FSRS"))
        XCTAssertEqual(mergedN1.comments.count, 1)
        let reparentedChild = try XCTUnwrap(store.nodes.first(where: { $0.id == n2Child.id }))
        XCTAssertEqual(reparentedChild.parentID, n1.id)

        let sibA = try XCTUnwrap(store.createNode(title: "章节 A", parentID: rootID))
        let sibB = try XCTUnwrap(store.createNode(title: "章节 B", parentID: rootID))
        store.indentNodeInOutline(sibB.id)
        XCTAssertEqual(store.nodes.first(where: { $0.id == sibB.id })?.parentID, sibA.id)
        store.outdentNodeInOutline(sibB.id)
        XCTAssertEqual(store.nodes.first(where: { $0.id == sibB.id })?.parentID, rootID)

        store.createFrame(title: "核心理论区", nodeIDs: [n1.id, sibA.id], colorIndex: 7)
        XCTAssertEqual(store.frames.count, 1)
        store.createCrossLink(sourceNodeID: n1.id, targetNodeID: sibB.id, label: "因果支撑", style: .curvedArrow)
        XCTAssertEqual(store.crossLinks.count, 1)

        let subLeaf = try XCTUnwrap(store.createNode(title: "子脑图内部节点", parentID: sibA.id))
        store.convertBranchToChildMindMap(nodeID: sibA.id)
        XCTAssertEqual(store.activeChildMindMapOwnerID, sibA.id)
        let childVisibleIDs = Set(store.visibleMindMapNodes.map(\.id))
        XCTAssertTrue(childVisibleIDs.contains(sibA.id))
        XCTAssertTrue(childVisibleIDs.contains(subLeaf.id))
        XCTAssertFalse(childVisibleIDs.contains(n1.id))

        store.activeChildMindMapOwnerID = nil
        let mainVisibleIDs = Set(store.visibleMindMapNodes.map(\.id))
        XCTAssertTrue(mainVisibleIDs.contains(sibA.id))
        XCTAssertFalse(mainVisibleIDs.contains(subLeaf.id))

        for style in MindMapLayoutStyle.allCases {
            let laidOut = MindMapEngineServices.computeLayout(style: style, nodes: store.visibleMindMapNodes)
            XCTAssertEqual(laidOut.count, store.visibleMindMapNodes.count)
            for item in laidOut {
                XCTAssertTrue(item.x.isFinite && item.y.isFinite)
            }
        }
        XCTAssertEqual(ss.id, store.activeStudySet?.id)
    }

    // MARK: - 4. Cloze Markup + Flashcard Deck Generation + FSRS v5 & SM-2 Monotonicity

    @MainActor
    func testClozeGenerationAndFSRSv5SM2Scheduling() throws {
        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let ss = store.createStudySet(title: "FSRS 间隔重复测试集", documentIDs: [], openImmediately: true)
        let rootID = try XCTUnwrap(store.nodes.first?.id)

        let cardNode = try XCTUnwrap(store.createNode(
            title: "米田引理核心同构",
            bodyText: "自然变换集合 Nat(Hom(-, A), F) 与对象求值 F(A) 存在自然双射同构。",
            parentID: rootID,
            colorIndex: 5
        ))
        store.addClozeToNodeOrExcerpt(nodeID: cardNode.id, selectedSubstring: "Nat(Hom(-, A), F)")
        store.addClozeToNodeOrExcerpt(nodeID: cardNode.id, selectedSubstring: "F(A)")

        let updatedNode = try XCTUnwrap(store.nodes.first(where: { $0.id == cardNode.id }))
        XCTAssertTrue(updatedNode.bodyText.contains("{{c1::Nat(Hom(-, A), F)}}"))
        XCTAssertTrue(updatedNode.bodyText.contains("{{c2::F(A)}}"))

        let clozeFilter = MindMapFilterCriteria(onlyWithCloze: true)
        XCTAssertTrue(clozeFilter.matches(node: updatedNode))

        let generated = try ReviewEngineServices.generateFlashcards(studySetID: ss.id, deckName: "范畴论闪卡", database: database)
        XCTAssertEqual(generated.count, 1)
        let flashcard = try XCTUnwrap(generated.first)
        XCTAssertEqual(flashcard.questionMode, .cloze)

        let now = Date()
        let (cAgain, _) = ReviewEngineServices.scheduleReview(card: flashcard, rating: .again, algorithm: .fsrs, now: now)
        let (cHard, _) = ReviewEngineServices.scheduleReview(card: flashcard, rating: .hard, algorithm: .fsrs, now: now)
        let (afterGood, log1) = ReviewEngineServices.scheduleReview(card: flashcard, rating: .good, algorithm: .fsrs, now: now)
        let (cEasy, _) = ReviewEngineServices.scheduleReview(card: flashcard, rating: .easy, algorithm: .fsrs, now: now)

        XCTAssertLessThan(cAgain.dueAt, cHard.dueAt)
        XCTAssertLessThanOrEqual(cHard.dueAt, afterGood.dueAt)
        XCTAssertLessThan(afterGood.dueAt, cEasy.dueAt)
        XCTAssertTrue(afterGood.state == .learning || afterGood.state == .review)
        XCTAssertEqual(cEasy.state, .review)
        XCTAssertGreaterThan(afterGood.stability, 0.5)
        try database.upsertFlashcard(afterGood)
        try database.insertReviewLog(log1)

        let fiveDaysLater = now.addingTimeInterval(5 * 86400)
        let (afterEasy, log2) = ReviewEngineServices.scheduleReview(card: afterGood, rating: .easy, algorithm: .fsrs, now: fiveDaysLater)
        XCTAssertEqual(afterEasy.state, .review)
        XCTAssertGreaterThan(afterEasy.stability, afterGood.stability)
        try database.upsertFlashcard(afterEasy)
        try database.insertReviewLog(log2)

        let (sm2Step1, _) = ReviewEngineServices.scheduleReview(card: flashcard, rating: .easy, algorithm: .sm2, now: now)
        XCTAssertTrue(sm2Step1.state == .review || sm2Step1.state == .learning)
        XCTAssertGreaterThan(sm2Step1.dueAt, now)
        XCTAssertEqual(database.listReviewLogs(studySetID: ss.id).count, 2)
    }

    // MARK: - 5. Cross-Language FTS5 Search + Bidirectional Jump + Live Unix Socket IPC

    @MainActor
    func testCrossLanguageFTS5BidirectionalJumpAndLiveSocketIPC() async throws {
        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let docs = store.importDocuments(urls: [
            URL(fileURLWithPath: "/tmp/aexus_margin_samples/category_theory_notes.md"),
            URL(fileURLWithPath: "/tmp/aexus_margin_samples/ocr_formula_scan.pdf")
        ])
        XCTAssertEqual(docs.count, 2)
        let mdDoc = try XCTUnwrap(docs.first(where: { $0.format == .markdown }))
        let pdfDoc = try XCTUnwrap(docs.first(where: { $0.format == .pdf }))

        let ss = store.createStudySet(title: "IPC 与跨语种检索测试", documentIDs: [pdfDoc.id, mdDoc.id], openImmediately: true)
        let (_, createdNodeOpt) = store.createExcerpt(
            documentID: pdfDoc.id,
            pageIndex: 1,
            kind: .ocrText,
            text: "量子表面码容错阈值定理 Surface Code Threshold",
            ocrText: "二维拓扑表面码容错阈值高达 1.0%",
            rects: [CodableRect(x: 0.12, y: 0.25, width: 0.76, height: 0.14, isNormalized: true)],
            colorIndex: 2
        )
        let createdNode = try XCTUnwrap(createdNodeOpt)

        XCTAssertFalse(database.searchFTS(query: "伴随函子").isEmpty)
        XCTAssertFalse(database.searchFTS(query: "KleisliArrow").isEmpty)
        XCTAssertFalse(database.searchFTS(query: "表面码", studySetID: ss.id).isEmpty)
        XCTAssertFalse(database.searchFTS(query: "表面码", studySetID: ss.id, kinds: [.mindMapNode]).isEmpty)

        store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
        store.jumpToPDFSource(ofNodeID: createdNode.id)
        XCTAssertEqual(store.activeStudySet?.viewMode, .splitDocAndMindMap)
        XCTAssertEqual(store.activeDocument?.id, pdfDoc.id)
        XCTAssertEqual(store.activePageIndex, 1)
        XCTAssertEqual(store.latestPulseJump?.nodeID, createdNode.id)

        let sockPath = "/tmp/aexus_m11_\(UUID().uuidString.prefix(8)).sock"
        let server = MarginIPCServer(socketPath: sockPath) { req in
            await MainActor.run {
                store.handleIPCRequest(req)
            }
        }
        server.start()
        defer { server.stop() }

        let pingResp = await Task.detached {
            MarginIPCClient.send(IPCRequest(action: .status), socketPath: sockPath)
        }.value
        let unwrappedPing = try XCTUnwrap(pingResp)
        XCTAssertTrue(unwrappedPing.ok)
        XCTAssertEqual(unwrappedPing.activeStudySetID, ss.id)

        for preset in ThemePreset.allCases {
            let resp = await Task.detached {
                MarginIPCClient.send(IPCRequest(action: .setTheme, theme: preset), socketPath: sockPath)
            }.value
            XCTAssertEqual(resp?.ok, true)
            XCTAssertEqual(store.theme, preset)
        }

        let focusResp = await Task.detached {
            MarginIPCClient.send(
                IPCRequest(action: .focusNode, studySetID: ss.id, nodeID: createdNode.id),
                socketPath: sockPath
            )
        }.value
        XCTAssertEqual(focusResp?.ok, true)
        XCTAssertEqual(store.focusedNodeID, createdNode.id)
    }

    // MARK: - 6. Genuine MarginNote 4 `.marginnotes` Import & 2,500-Node R-Tree 120Hz Culling

    func testGenuineMarginNote4ImportAnd2500NodeRTree120HzBudget() throws {
        let mn4NotebookPath = "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/Guide - Your First Experiment(2026-03-10-22-39-55).marginnotes"
        if FileManager.default.fileExists(atPath: mn4NotebookPath) {
            let copiedNotebook = tempDir.appendingPathComponent("guide_experiment.marginnotes")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: mn4NotebookPath), to: copiedNotebook)
            let importedSS = try MarginNote4Importer.importMarginNotesFile(from: copiedNotebook, into: database)
            let importedNodes = database.listNodes(studySetID: importedSS.id)
            let importedExcerpts = database.listExcerpts(studySetID: importedSS.id)
            XCTAssertGreaterThanOrEqual(importedNodes.count, 30, "Should import all genuine MindMap canvas cards without dumping document-only notes")
            XCTAssertGreaterThanOrEqual(importedExcerpts.count, 50, "Should preserve 50+ genuine ZBOOKNOTE PDF excerpts across main & document layers")
            let hits = database.searchFTS(query: "Excerpt", studySetID: importedSS.id)
            XCTAssertFalse(hits.isEmpty)
        }

        var entries: [RTreeSpatialIndex<String>.Entry] = []
        entries.reserveCapacity(2500)
        for i in 0..<2500 {
            let col = Double(i % 50)
            let row = Double(i / 50)
            let rect = CGRect(x: col * 320.0, y: row * 140.0, width: 248.0, height: 96.0)
            entries.append(.init(id: "node_\(i)", rect: rect, zIndex: i))
        }

        let buildStart = CFAbsoluteTimeGetCurrent()
        let rtree = RTreeSpatialIndex(entries: entries)
        let buildMs = (CFAbsoluteTimeGetCurrent() - buildStart) * 1000.0
        XCTAssertEqual(rtree.count, 2500)
        // Debug (-Onone) build check; per-frame query must strictly stay far below 8.33ms (120Hz)
        XCTAssertLessThan(buildMs, 250.0)

        let viewport = CGRect(x: 1600, y: 700, width: 1440, height: 900)
        let queryStart = CFAbsoluteTimeGetCurrent()
        let visibleEntries = rtree.query(intersecting: viewport)
        let queryMs = (CFAbsoluteTimeGetCurrent() - queryStart) * 1000.0

        let bruteForceCount = entries.filter { $0.rect.intersects(viewport) }.count
        XCTAssertEqual(visibleEntries.count, bruteForceCount)
        XCTAssertLessThan(queryMs, 4.0, "Per-frame 120Hz viewport query must take <4ms even in Debug mode, took \(queryMs)ms")
    }

    // MARK: - 7. Native Zero-WebView EPUB 3 Parser & Native CoreGraphics LaTeX Math Renderer

    func testNativeEPUB3ParserAndNativeMathRenderer() throws {
        let epubURL = URL(fileURLWithPath: "/tmp/aexus_margin_samples/quantum_computing_guide.epub")
        let book = try XCTUnwrap(NativeEPUBParser.parseBook(at: epubURL), "NativeEPUBParser must parse EPUB 3 archive")
        XCTAssertTrue(book.title.contains("量子计算") || book.title.contains("Quantum"))
        XCTAssertGreaterThanOrEqual(book.sections.count, 5, "Expected 5 spine chapters in EPUB 3")
        XCTAssertGreaterThanOrEqual(book.toc.count, 5, "Expected 5 TOC entries from nav.xhtml / toc.ncx")

        let allText = book.sections.map(\.plainText).joined(separator: "\n")
        XCTAssertTrue(allText.contains("希尔伯特空间") && allText.contains("Solovay-Kitaev") && allText.contains("表面码"))

        // Verify embedded PNG extraction from EPUB archive
        let blochImg = book.archive.extractImage(at: "OEBPS/images/bloch_sphere.png")
        XCTAssertNotNil(blochImg, "Must decode embedded PNG figure from EPUB 3")

        // Verify zero-WebView CoreGraphics/CoreText LaTeX math rendering
        let formulas = [
            #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
            #"\mathrm{QFT}|x\rangle = \frac{1}{\sqrt{N}} \sum_{k=0}^{N-1} e^{2\pi i x k / N} |k\rangle"#,
            #"\sigma_y = \begin{pmatrix} 0 & -i \\ i & 0 \end{pmatrix}"#
        ]
        for latex in formulas {
            let ast = NativeMathRenderer.parseAST(latex)
            XCTAssertNotEqual(ast, .empty)
            let rendered = NativeMathRenderer.renderImage(
                latex: latex,
                fontSize: 16,
                rgba: MarginRGBA(hex: 0x1A1D21),
                displayMode: true
            )
            XCTAssertGreaterThan(rendered.size.width, 24)
            XCTAssertGreaterThan(rendered.size.height, 12)
        }
    }

    // MARK: - 8. All 7 Open Format Exporters + Lossless `.marginpkg` Round-Trip

    @MainActor
    func testAllSevenOpenFormatExportersAndMarginPkgRoundTrip() throws {
        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let imported = store.importDocuments(urls: [URL(fileURLWithPath: "/tmp/aexus_margin_samples/ocr_formula_scan.pdf")])
        let pdfDoc = try XCTUnwrap(imported.first)
        let ss = store.createStudySet(title: "七大开放格式导出实测", documentIDs: [pdfDoc.id], openImmediately: true)
        let (_, nodeOpt) = store.createExcerpt(
            documentID: pdfDoc.id,
            pageIndex: 0,
            kind: .text,
            text: "主动检索强化长期突触可塑性 {{c1::Active Recall}}",
            rects: [CodableRect(x: 52, y: 610, width: 420, height: 32)],
            colorIndex: 1
        )
        let node = try XCTUnwrap(nodeOpt)
        _ = try ReviewEngineServices.generateFlashcards(studySetID: ss.id, database: database)
        store.createFrame(title: "导出分组框", nodeIDs: [node.id], colorIndex: 4)

        for format in ExportFormatKind.allCases {
            let ext = ExportCoordinator.defaultExtension(for: format)
            let outURL = tempDir.appendingPathComponent("export_test.\(ext)")
            let finalURL = try ExportCoordinator.export(
                format: format,
                studySetID: ss.id,
                destinationURL: outURL,
                database: database
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: finalURL.path), "Missing output for \(format.rawValue)")
            let size = (try FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            XCTAssertGreaterThan(size, 64, "Exported \(format.rawValue) file must be non-empty")
        }

        // Lossless `.marginpkg` round-trip import into a clean second database
        let pkgURL = tempDir.appendingPathComponent("export_test.\(ExportCoordinator.defaultExtension(for: .marginPkg))")
        let targetDB = try MarginDatabase(path: tempDir.appendingPathComponent("roundtrip.sqlite").path)
        let restoredSS = try ExportCoordinator.importPackage(from: pkgURL, database: targetDB)
        XCTAssertEqual(restoredSS.title, "七大开放格式导出实测")
        XCTAssertGreaterThanOrEqual(targetDB.listNodes(studySetID: restoredSS.id).count, 2)
        XCTAssertEqual(targetDB.listExcerpts(studySetID: restoredSS.id).count, 1)
    }

    // MARK: - 9. Full Bridge Registration & Live AppKit NSHostingView Layout Across All 5 Themes

    @MainActor
    func testFullBridgeRegistrationAndLiveHostingViewAcrossAllThemes() throws {
        ReaderAnnotationsBootstrap.installAll()
        ReaderEngineBridgeRegistry.shared.makeMainReaderView = { s in
            AnyView(ReaderAnnotationWorkbenchView(store: s))
        }
        MindMapCanvasBootstrap.register()
        MindMapEditorOutlineBootstrap.registerIfNeeded()
        ReviewStudioView.registerIntoFacade()
        ExportCoordinator.installBridgeHandlers()
        MarginLibraryBootstrap.register()
        MarginWorkspaceBootstrap.register()

        XCTAssertNotNil(MarginUIBridgeRegistry.shared.makeMainLibraryView)
        XCTAssertNotNil(MarginUIBridgeRegistry.shared.makeStudyWorkspaceView)
        XCTAssertNotNil(ReaderEngineBridgeRegistry.shared.makeMainReaderView)
        XCTAssertNotNil(ReaderEngineBridgeRegistry.shared.makeSideDrawerView)
        XCTAssertNotNil(MindMapEngineBridgeRegistry.shared.makeCanvasView)
        XCTAssertNotNil(MindMapEngineBridgeRegistry.shared.makeOutlineView)
        XCTAssertNotNil(MindMapEngineBridgeRegistry.shared.makeCardInspectorView)
        XCTAssertNotNil(MindMapEngineBridgeRegistry.shared.makeFilterAndBreadcrumbBar)
        XCTAssertNotNil(ReviewEngineBridgeRegistry.shared.makeReviewStudioView)
        XCTAssertNotNil(ReviewEngineBridgeRegistry.shared.customExportHandler)
        XCTAssertNotNil(ReviewEngineBridgeRegistry.shared.customImportPkgHandler)

        let store = MarginWorkspaceStore(database: database, indexingScope: documentIndexingScope)
        let docs = store.importDocuments(urls: [
            URL(fileURLWithPath: "/tmp/aexus_margin_samples/ocr_formula_scan.pdf"),
            URL(fileURLWithPath: "/tmp/aexus_margin_samples/quantum_computing_guide.epub")
        ])
        let host = NSHostingView(rootView: MarginRootWindowView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        host.layoutSubtreeIfNeeded()

        // Switch into Study Mode and exercise every StudyViewMode + ThemePreset in real AppKit hosting
        _ = store.createStudySet(title: "真实视图树挂载压测", documentIDs: docs.map(\.id), openImmediately: true)
        for mode in StudyViewMode.allCases {
            store.updateActiveStudySet { $0.viewMode = mode }
            host.layoutSubtreeIfNeeded()
        }
        for preset in ThemePreset.allCases {
            store.theme = preset
            host.layoutSubtreeIfNeeded()
        }
    }
}
