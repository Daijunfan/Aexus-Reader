import Foundation
import XCTest
@testable import AexusCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
import MindMapCore
import MindMapCodec

/// Reproducible multi-subsystem performance benchmark suite.
/// Skipped by default in CI; set `AEXUS_RUN_PERF_BENCH=1` (and optionally `AEXUS_PERF_OUT=/path/to/out.json`) to run.
@MainActor
final class ArchitecturePerformanceBenchmarkTests: XCTestCase {

    private func measureMs(_ iterations: Int = 1, _ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<iterations {
            try body()
        }
        let elapsed = start.duration(to: clock.now)
        return Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    func testRunComprehensivePerformanceBenchmarks() throws {
        guard ProcessInfo.processInfo.environment["AEXUS_RUN_PERF_BENCH"] == "1" else {
            throw XCTSkip("Set AEXUS_RUN_PERF_BENCH=1 to execute comprehensive benchmarks")
        }

        var metrics: [String: Double] = [:]

        // 1. MindMap 2,000-node layout (cold + warm 5x)
        let studyID = UUID().uuidString
        var nodes: [MindMapNode] = []
        nodes.reserveCapacity(2000)
        let root = MindMapNode(studySetID: studyID, parentID: nil, title: "Root Knowledge Architecture", colorIndex: 2, sortOrder: 0)
        nodes.append(root)
        var level1IDs: [String] = []
        for i in 0..<20 {
            let n = MindMapNode(
                studySetID: studyID,
                parentID: root.id,
                title: "Chapter \(i + 1): Cognitive Systems & Algorithms",
                bodyText: "Key summary excerpt explaining how retrieval practice strengthens long-term stability S.",
                tags: ["cognitive", "ch\(i + 1)"],
                colorIndex: i % 16,
                sortOrder: i
            )
            nodes.append(n)
            level1IDs.append(n.id)
        }
        for i in 0..<1979 {
            let parentID = level1IDs[i % level1IDs.count]
            let n = MindMapNode(
                studySetID: studyID,
                parentID: parentID,
                title: "Topic \(i + 1): Memory Consolidation & Indexing",
                bodyText: (i % 3 == 0) ? "Detailed body note with {{c1::active recall}} and formula $R(t,S)=(1+19/81 \\cdot t/S)^{-0.5}$." : "",
                tags: (i % 4 == 0) ? ["fsrs", "important"] : [],
                colorIndex: i % 16,
                sortOrder: i
            )
            nodes.append(n)
        }

        let layoutColdMs = measureMs(1) {
            _ = AdvancedMindMapLayoutEngine.computeBuiltinLayout(style: .treeRight, nodes: nodes)
        }
        let layoutWarmTotalMs = measureMs(5) {
            _ = AdvancedMindMapLayoutEngine.computeBuiltinLayout(style: .treeRight, nodes: nodes)
        }
        metrics["mindmap_2000_layout_cold_ms"] = layoutColdMs
        metrics["mindmap_2000_layout_warm_avg_ms"] = layoutWarmTotalMs / 5.0

        // 2. Database + Workspace Store (200 docs, 2,000 nodes, 3,000 excerpts, 500 flashcards)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aexus-perf-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let db = try AexusDatabase(path: tmpDir.appendingPathComponent("bench.sqlite").path)
        var docs: [AexusDocument] = []
        docs.reserveCapacity(200)
        for i in 0..<200 {
            docs.append(AexusDocument(
                title: "Paper \(i + 1) — Distributed Systems & Memory",
                filePath: tmpDir.appendingPathComponent("paper_\(i).pdf").path,
                format: .pdf,
                pageCount: 50,
                tags: ["paper", "topic-\(i % 12)"]
            ))
        }
        let studySet = StudySet(
            id: studyID,
            title: "Benchmark Study Set",
            documentIDs: Array(docs.prefix(20).map(\.id)),
            activeDocumentID: docs.first?.id,
            tags: ["benchmark", "fsrs"]
        )
        var excerpts: [Excerpt] = []
        excerpts.reserveCapacity(3000)
        for i in 0..<3000 {
            let docID = docs[i % 20].id
            let nodeID = nodes[i % nodes.count].id
            excerpts.append(Excerpt(
                studySetID: studyID,
                documentID: docID,
                pageIndex: i % 50,
                kind: .text,
                text: "Excerpt #\(i): Active recall with {{c1::spaced repetition}} improves stability $S_{n+1}$ over interval $t$.",
                colorIndex: i % 16,
                linkedNodeID: nodeID,
                tags: ["ex-\(i % 10)"]
            ))
        }
        var cards: [Flashcard] = []
        cards.reserveCapacity(500)
        for i in 0..<500 {
            let n = nodes[i + 1]
            cards.append(Flashcard(
                studySetID: studyID,
                nodeID: n.id,
                front: n.title,
                back: "Answer with {{c1::active recall}} and math $$R(t, S) = (1 + 19/81 \\cdot t/S)^{-0.5}$$",
                deckName: "BenchDeck"
            ))
        }

        try db.inTransaction {
            for d in docs { try db.upsertDocument(d) }
            try db.upsertStudySet(studySet)
            for n in nodes { try db.upsertNode(n) }
            for e in excerpts { try db.upsertExcerpt(e) }
            for c in cards { try db.upsertFlashcard(c) }
        }

        // 2a. Workspace full repository read (10x)
        let repoReadTotalMs = try measureMs(10) {
            _ = try AexusWorkspaceRepository.readWorkspace(database: db, activeStudySetID: studyID)
        }
        metrics["db_read_workspace_avg_ms"] = repoReadTotalMs / 10.0

        // 2b. Directory URL access + statement pool churn (2,000x)
        let dirAndGetDocMs = measureMs(1) {
            for i in 0..<2000 {
                _ = db.mediaDirectoryURL
                _ = db.managedDocumentsDirectory
                _ = db.getDocument(id: docs[i % docs.count].id)
            }
        }
        metrics["db_2000_dir_and_get_doc_ms"] = dirAndGetDocMs

        // 2c. Store computed hot properties (`visibleMindMapNodes` + `allUniqueTags`) 200x
        let store = AexusWorkspaceStore(
            database: db,
            indexingScope: AexusDocumentIndexingScope(executionPolicy: .synchronous),
            preferencePersistencePolicy: .synchronous
        )
        store.reloadAll()
        store.openStudySet(studySet)

        var sinkCount = 0
        let storeVisibleTagsMs = measureMs(200) {
            sinkCount &+= store.visibleMindMapNodes.count
            sinkCount &+= store.allUniqueTags.count
        }
        metrics["store_200x_visible_nodes_and_tags_ms"] = storeVisibleTagsMs

        // 2d. Store snapshot re-application no-op check (20x)
        let snapReadMs = measureMs(20) {
            store.reloadAll()
        }
        metrics["store_reload_all_avg_ms"] = snapReadMs / 20.0

        // 3. EPUB 80-chapter XHTML parse
        let chapterHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter Sample</title>
        <style>.hidden { display: none; } .note { color: #555; }</style>
        <script>console.log("strip me");</script></head>
        <body><!-- XML comment to strip -->
        <h1>Chapter Heading: Cognitive Architecture &amp; Memory</h1>
        """ + (0..<24).map { p in
            "<p id=\"p\(p)\">Paragraph \(p): <strong>Active recall</strong> &mdash; &ldquo;testing effect&rdquo; strengthens <em>long-term retention</em> across intervals &amp; reduces fluency illusion. <code>R(t,S)</code>.</p>"
        }.joined(separator: "\n") + "</body></html>"

        let epub80Ms = measureMs(80) {
            let parsed = NativeEPUBParser.parseXHTMLSection(html: chapterHTML, sectionArchivePath: "OEBPS/ch.xhtml")
            sinkCount &+= parsed.blocks.count
        }
        metrics["epub_80_chapters_parse_ms"] = epub80Ms

        // 4. Anki .apkg export of 500 rich Cloze + LaTeX cards
        let apkgURL = tmpDir.appendingPathComponent("bench_500.apkg")
        let ankiMs = try measureMs(1) {
            let summary = try AnkiApkgExporter.exportPackage(
                studySet: studySet,
                documents: Array(docs.prefix(20)),
                nodes: Array(nodes.prefix(505)),
                excerpts: Array(excerpts.prefix(505)),
                flashcards: cards,
                to: apkgURL
            )
            sinkCount &+= summary.cardCount
        }
        metrics["anki_export_500_cards_ms"] = ankiMs

        // 5. Cloze parsing & deck generation over 1,000 texts
        let clozeMs = measureMs(1) {
            for i in 0..<1000 {
                let p = ProgressiveClozeEngine.parse(excerpts[i].text)
                sinkCount &+= p.orderedGroupIndices.count
                _ = ProgressiveClozeEngine.maskedPlainPreview(excerpts[i].text, activeTargetGroup: 1)
            }
        }
        metrics["cloze_1000_parse_and_mask_ms"] = clozeMs

        // 6. mind-map 1,000-node MindCodeDSL Markdown + Mermaid serialize & parse roundtrip
        var xRoot = Topic(title: "Aexus Architecture Root")
        for b in 0..<20 {
            var branch = Topic(title: "Domain \(b + 1)")
            for c in 0..<49 {
                var child = Topic(title: "Component \(b + 1).\(c + 1)")
                child.notes = "Specs & invariants"
                child.labels = ["core"]
                branch.children.append(child)
            }
            xRoot.children.append(branch)
        }
        let xSheet = Sheet(root: xRoot)
        let xmindCodeMs = measureMs(5) {
            let md = MindCodeDSL.serialize(xSheet, language: .markdown)
            let parsed = MindCodeDSL.parse(md, language: .markdown)
            sinkCount &+= parsed.sheet.root.children.count
        }
        metrics["xmind_1000_mindcode_roundtrip_avg_ms"] = xmindCodeMs / 5.0

        // 7. mind-map 2,000-topic Layout
        var xRoot2k = Topic(title: "Root 2K")
        for b in 0..<25 {
            var branch = Topic(title: "Branch \(b + 1)")
            for c in 0..<79 {
                branch.children.append(Topic(title: "Leaf \(b + 1).\(c + 1)"))
            }
            xRoot2k.children.append(branch)
        }
        let xSheet2k = Sheet(root: xRoot2k)
        let xLayoutMs = measureMs(5) {
            let res = MindLayout.compute(xSheet2k)
            sinkCount &+= res.frames.count
        }
        metrics["xmind_2000_layout_avg_ms"] = xLayoutMs / 5.0

        XCTAssertGreaterThan(sinkCount, 0)

        let sortedKeys = metrics.keys.sorted()
        print("\n=== AEXUS PERFORMANCE BENCHMARK RESULTS ===")
        for k in sortedKeys {
            print(String(format: "  %-42s %10.3f ms", (k as NSString).utf8String!, metrics[k]!))
        }
        if let outPath = ProcessInfo.processInfo.environment["AEXUS_PERF_OUT"], !outPath.isEmpty {
            let data = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: outPath))
        }
    }
}
