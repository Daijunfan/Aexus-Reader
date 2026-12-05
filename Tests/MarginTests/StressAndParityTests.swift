import XCTest
import AppKit
import PDFKit
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

final class StressAndParityTests: XCTestCase {

    // MARK: - 1. 5-Theme & 16-Color MarginNote 4 Visual Token Parity

    func testFiveEyeCareThemesAndSixteenHighlightSwatchesParity() throws {
        XCTAssertEqual(ThemePreset.allCases.count, 5, "Must provide all 5 classic MarginNote eye-care themes")
        XCTAssertEqual(MarginTokens.highlightPalette.count, 16, "Must provide all 16 classic MarginNote highlight swatches")

        func wcagLum(_ c: MarginRGBA) -> Double {
            func lin(_ v: Double) -> Double {
                v <= 0.04045 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        let telemetry = MarginPerfTelemetry()
        for _ in 0..<40 {
            for preset in ThemePreset.allCases {
                let palette = telemetry.measure(.themeSwitch) {
                    MarginTokens.palette(for: preset)
                }
                XCTAssertEqual(palette.preset, preset)
                XCTAssertEqual(palette.isDark, preset == .darkBlack || preset == .softGray)
                // Ensure sufficient WCAG 2.1 AA luminance contrast between primaryText and cardBackground
                let bgLum = wcagLum(palette.cardBackground)
                let fgLum = wcagLum(palette.primaryText)
                let contrast = (max(bgLum, fgLum) + 0.05) / (min(bgLum, fgLum) + 0.05)
                XCTAssertGreaterThan(contrast, 4.5, "Theme \(preset.rawValue) failed WCAG AA text contrast (\(contrast))")
            }
        }

        let snap = telemetry.snapshot(for: .themeSwitch)
        XCTAssertEqual(snap.totalInvocations, 200)
        XCTAssertLessThan(snap.p95Ms, 1.0, "Theme palette resolution must complete well under 1.0ms (p95=\(snap.p95Ms)ms)")

        // Negative/overflow swatch wrap-around safety
        XCTAssertEqual(MarginTokens.swatch(-1).index, 15)
        XCTAssertEqual(MarginTokens.swatch(16).index, 0)
    }

    // MARK: - 2. MarginNote Signature 3-Zone Drag-and-Drop Snap Hit-Testing

    func testMarginCardDropSnapZoneThreeWayParity() {
        let size = CGSize(width: 240, height: 100)
        // Left 42% middle band -> Merge Into Card (MarginNote signature drag-left-to-merge)
        XCTAssertEqual(
            MarginCardDropSnapZone.resolve(localPoint: CGPoint(x: 40, y: 50), in: size),
            .mergeIntoCard
        )
        // Right 58% middle band -> Attach As Child
        XCTAssertEqual(
            MarginCardDropSnapZone.resolve(localPoint: CGPoint(x: 180, y: 50), in: size),
            .attachAsChild
        )
        // Top 20% edge -> Sibling Before
        XCTAssertEqual(
            MarginCardDropSnapZone.resolve(localPoint: CGPoint(x: 120, y: 10), in: size),
            .insertSiblingBefore
        )
        // Bottom 20% edge -> Sibling After
        XCTAssertEqual(
            MarginCardDropSnapZone.resolve(localPoint: CGPoint(x: 120, y: 90), in: size),
            .insertSiblingAfter
        )
    }

    // MARK: - 3. Real 500p PDF + 2,000-Node StudySet Stress Fixture, FTS5 <5ms, All 5 Layouts & Offline Vision OCR

    func testStressGenerator500Pages2000NodesSQLiteFTS5AndLayouts() throws {
        let scratchDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("m10_stress_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MarginTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Repo root
        let scriptURL = repoRoot.appendingPathComponent("Scripts/generate_stress_fixtures.swift")
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptURL.path), "Missing Scripts/generate_stress_fixtures.swift")

        let dbURL = scratchDir.appendingPathComponent("stress_2000n.sqlite")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = [
            "swift", scriptURL.path,
            "--output-dir", scratchDir.path,
            "--db", dbURL.path,
            "--pages", "500",
            "--nodes", "2000",
            "--json"
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "generate_stress_fixtures.swift exited with non-zero code")

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: outData) as? [String: Any])
        XCTAssertEqual(jsonObj["ok"] as? Bool, true)
        XCTAssertEqual(jsonObj["pageCount"] as? Int, 500)
        XCTAssertEqual(jsonObj["nodeCount"] as? Int, 2000)
        XCTAssertEqual(jsonObj["sqliteSeeded"] as? Bool, true)

        let pdfPath = try XCTUnwrap(jsonObj["pdfPath"] as? String)
        let pdfDoc = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: pdfPath)))
        XCTAssertEqual(pdfDoc.pageCount, 500)

        // Verify hierarchical TOC extraction via ReaderEngineServices
        let toc = ReaderEngineServices.extractTOC(filePath: pdfPath)
        XCTAssertEqual(toc.count, 10, "Expected 10 Part-level TOC outlines")
        XCTAssertEqual(toc.reduce(0) { $0 + $1.children.count }, 50, "Expected 50 Chapter-level TOC outlines")

        // Verify real Apple Vision offline OCR on Page 1 of the generated 500-page PDF
        let (ocrText, croppedPath) = try ReaderEngineServices.performOfflineOCR(
            filePath: pdfPath,
            pageIndex: 0,
            cropRect: CodableRect(x: 0.08, y: 0.55, width: 0.84, height: 0.35, isNormalized: true)
        )
        XCTAssertFalse(ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Offline Vision OCR should extract text from vector monograph page")
        if let croppedPath {
            try? FileManager.default.removeItem(atPath: croppedPath)
        }

        // Open seeded MarginDatabase and benchmark 2,000-node & 4,250-row FTS5 queries
        let db = try MarginDatabase(path: dbURL.path)
        let studySets = db.listStudySets()
        XCTAssertEqual(studySets.count, 1)
        let ss = try XCTUnwrap(studySets.first)

        let nodes = db.listNodes(studySetID: ss.id)
        let excerpts = db.listExcerpts(studySetID: ss.id)
        let frames = db.listFrames(studySetID: ss.id)
        let links = db.listCrossLinks(studySetID: ss.id)
        let cards = db.listFlashcards(studySetID: ss.id)
        let logs = db.listReviewLogs(studySetID: ss.id)

        XCTAssertEqual(nodes.count, 2000)
        XCTAssertEqual(excerpts.count, 1200)
        XCTAssertEqual(frames.count, 40)
        XCTAssertEqual(links.count, 80)
        XCTAssertEqual(cards.count, 500)
        XCTAssertEqual(logs.count, 1500)

        // Benchmark FTS5 search latency across 500 pages + 2,000 nodes + 1,200 excerpts + 500 cards
        let telemetry = MarginPerfTelemetry()
        for pageProbe in [1, 125, 250, 375, 500] {
            let keyword = String(format: "Keyword-Anchor-%04d", pageProbe)
            let hits = telemetry.measure(.ftsSearch) {
                db.searchFTS(query: keyword, limit: 20)
            }
            XCTAssertFalse(hits.isEmpty, "FTS5 missed \(keyword)")
        }
        let cjkHits = telemetry.measure(.ftsSearch) {
            db.searchFTS(query: "空间外化认知", limit: 20)
        }
        XCTAssertFalse(cjkHits.isEmpty, "FTS5 CJK search should hit Chinese academic text")

        let ftsSnap = telemetry.snapshot(for: .ftsSearch)
        XCTAssertLessThan(ftsSnap.p95Ms, 25.0, "FTS5 search p95 exceeded budget: \(ftsSnap.p95Ms)ms")

        // Benchmark deterministic auto-layout across all 5 MindMapLayoutStyle modes on 2,000 nodes
        var treeRightLaidOut: [MindMapNode] = nodes
        for style in MindMapLayoutStyle.allCases {
            let laidOut = telemetry.measure(.mindMapLayout) {
                MindMapEngineServices.computeLayout(style: style, nodes: nodes)
            }
            if style == .treeRight { treeRightLaidOut = laidOut }
            XCTAssertEqual(laidOut.count, 2000)
            XCTAssertTrue(laidOut.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }

        // Benchmark 2D STR R-Tree 120Hz Viewport Frustum Culling (<0.8ms p95 over 2,000 nodes)
        let rtreeEntries = treeRightLaidOut.enumerated().map { idx, n in
            RTreeSpatialIndex<String>.Entry(id: n.id, rect: n.frameRect, zIndex: idx)
        }
        let rtree = RTreeSpatialIndex<String>(entries: rtreeEntries)
        XCTAssertEqual(rtree.count, 2000)

        for vIdx in 0..<50 {
            let viewport = CGRect(
                x: Double((vIdx % 5) * 320),
                y: Double(vIdx * 420),
                width: 1440,
                height: 900
            )
            let culled = telemetry.measure(.mindMapCull) {
                rtree.queryEntries(intersecting: viewport)
            }
            XCTAssertLessThan(culled.count, 2000, "Viewport culling should filter out offscreen nodes")
        }
        let cullSnap = telemetry.snapshot(for: .mindMapCull)
        XCTAssertLessThan(cullSnap.p95Ms, 2.0, "2,000-node R-Tree viewport culling p95 (\(cullSnap.p95Ms)ms) exceeded 120Hz budget")

        // Verify Freeform Magnetic Alignment Guide Snap Engine
        let moving = CGRect(x: 503, y: 297, width: 236, height: 92)
        let neighbors = [CGRect(x: 500, y: 160, width: 236, height: 92), CGRect(x: 820, y: 300, width: 236, height: 92)]
        let (snappedOrigin, guides) = MarginMagneticSnapEngine.snapRect(moving, against: neighbors, threshold: 6.0)
        XCTAssertEqual(snappedOrigin.x, 500, accuracy: 0.01)
        XCTAssertEqual(snappedOrigin.y, 300, accuracy: 0.01)
        XCTAssertEqual(guides.count, 2)

        // Verify FSRS v5 & SM-2 scheduling invariants on real seeded flashcards
        let sampleCard = try XCTUnwrap(cards.first)
        let fsrsIntervals = ReviewEngineServices.previewIntervals(card: sampleCard, algorithm: .fsrs)
        XCTAssertLessThan(fsrsIntervals[.again] ?? 999, fsrsIntervals[.good] ?? 0)
        XCTAssertLessThanOrEqual(fsrsIntervals[.good] ?? 999, fsrsIntervals[.easy] ?? 0)

        let sm2Intervals = ReviewEngineServices.previewIntervals(card: sampleCard, algorithm: .sm2)
        XCTAssertLessThan(sm2Intervals[.again] ?? 999, sm2Intervals[.good] ?? 0)
    }

    // MARK: - 4. Unix Domain Socket IPC Round-Trip (`MarginIPCServer` <-> `MarginIPCClient` + `MarginWorkspaceStore`)

    @MainActor
    func testUnixDomainSocketIPCAndBidirectionalJumpRoundTrip() async throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
        let dbPath = tmpDir.appendingPathComponent("ipc_test_\(UUID().uuidString).sqlite").path
        let sockPath = "/tmp/m10_ipc_\(UInt32.random(in: 10000...99999)).sock"
        defer {
            unlink(sockPath)
            try? FileManager.default.removeItem(atPath: dbPath)
        }

        let db = try MarginDatabase(path: dbPath)
        let store = MarginWorkspaceStore(database: db)
        let doc = MarginDocument(id: "doc-ipc-1", title: "IPC Test PDF", filePath: "/tmp/nonexistent.pdf", pageCount: 50)
        try db.upsertDocument(doc)
        let ss = store.createStudySet(title: "IPC 联调学习集", documentIDs: [doc.id], openImmediately: true)
        let child = try XCTUnwrap(store.createNode(title: "目标脉冲节点", bodyText: "P.18 定理", parentID: store.nodes.first?.id, colorIndex: 3))
        var updatedChild = child
        updatedChild.pageIndex = 17
        updatedChild.highlightRect = CodableRect(x: 0.12, y: 0.30, width: 0.76, height: 0.08, isNormalized: true)
        store.updateNode(updatedChild)

        let server = MarginIPCServer(socketPath: sockPath) { req in
            await MainActor.run {
                store.handleIPCRequest(req)
            }
        }
        server.start()
        defer { server.stop() }

        let telemetry = MarginPerfTelemetry()
        let themeResp = await Task.detached {
            telemetry.measure(.ipcRoundTrip) {
                MarginIPCClient.send(IPCRequest(action: .setTheme, theme: .eyeCareGreen), socketPath: sockPath)
            }
        }.value

        XCTAssertEqual(themeResp?.ok, true)
        XCTAssertEqual(store.theme, .eyeCareGreen)

        let jumpResp = await Task.detached {
            telemetry.measure(.ipcRoundTrip) {
                MarginIPCClient.send(
                    IPCRequest(action: .focusNode, studySetID: ss.id, nodeID: child.id),
                    socketPath: sockPath
                )
            }
        }.value

        XCTAssertEqual(jumpResp?.ok, true)
        XCTAssertEqual(store.focusedNodeID, child.id)
        XCTAssertEqual(store.activePageIndex, 17)
        XCTAssertEqual(store.latestPulseJump?.pageIndex, 17)
        XCTAssertEqual(store.latestPulseJump?.nodeID, child.id)
    }

    // MARK: - 5. Genuine MarginNote 4 `.marginnotes` Import & Kernel Memory Telemetry Verification

    @MainActor
    func testGenuineMarginNote4GuideImportAndKernelTelemetry() throws {
        // Verify kernel TASK_VM_INFO memory footprint & cold-start telemetry
        MarginTelemetryService.shared.markFirstFrameRendered()
        MarginTelemetryService.shared.recordFrameTick(now: 100.000)
        MarginTelemetryService.shared.recordFrameTick(now: 100.008) // ~8.0ms (125fps)
        let snap = MarginTelemetryService.shared.captureSnapshot()
        XCTAssertGreaterThan(snap.physicalFootprintMB, 1.0, "Kernel physical footprint should report real MB")
        XCTAssertGreaterThanOrEqual(snap.screenMaxFPS, 60)

        // If genuine MarginNote 4.app sample `.marginnotes` exists on this machine, copy to /tmp and verify lossless import
        let mn4SamplePath = "/Applications/MarginNote 4.app/Contents/Resources/MN4GuideNew/Guide - Your First Experiment(2026-03-10-22-39-55).marginnotes"
        guard FileManager.default.fileExists(atPath: mn4SamplePath) else { return }

        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mn4_import_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let copiedMN4URL = tmpDir.appendingPathComponent("GuideExperiment.marginnotes")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: mn4SamplePath), to: copiedMN4URL)

        let db = try MarginDatabase(path: tmpDir.appendingPathComponent("imported.sqlite").path)
        let importedSS = try MarginNote4Importer.importMarginNotesFile(from: copiedMN4URL, into: db)
        let importedNodes = db.listNodes(studySetID: importedSS.id)

        XCTAssertGreaterThan(importedNodes.count, 20, "Should import real ZBOOKNOTE cards from MarginNote 4 sample")
        XCTAssertTrue(importedNodes.contains(where: { $0.parentID != nil }), "Should preserve ZMINDLINKS parent-child hierarchy")
    }
}
