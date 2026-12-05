#!/usr/bin/env swift
import Foundation
import CoreGraphics
import CoreText
import AppKit
import PDFKit
import SQLite3

// MARK: - CLI Configuration

struct StressGeneratorConfig {
    var outputDir: String = "/tmp/aexus-margin-stress"
    var dbPath: String? = nil
    var pageCount: Int = 500
    var nodeCount: Int = 2000
    var jsonOutput: Bool = false

    static func parse(_ args: [String]) -> StressGeneratorConfig {
        var cfg = StressGeneratorConfig()
        var idx = 1
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--output-dir", "-o":
                if idx + 1 < args.count { cfg.outputDir = args[idx + 1]; idx += 2 } else { idx += 1 }
            case "--db":
                if idx + 1 < args.count { cfg.dbPath = args[idx + 1]; idx += 2 } else { idx += 1 }
            case "--pages":
                if idx + 1 < args.count, let v = Int(args[idx + 1]), v > 0 { cfg.pageCount = v; idx += 2 } else { idx += 1 }
            case "--nodes":
                if idx + 1 < args.count, let v = Int(args[idx + 1]), v >= 20 { cfg.nodeCount = v; idx += 2 } else { idx += 1 }
            case "--json":
                cfg.jsonOutput = true
                idx += 1
            default:
                if arg.hasPrefix("--output-dir=") {
                    cfg.outputDir = String(arg.dropFirst("--output-dir=".count))
                } else if arg.hasPrefix("--db=") {
                    cfg.dbPath = String(arg.dropFirst("--db=".count))
                } else if arg.hasPrefix("--pages="), let v = Int(arg.dropFirst("--pages=".count)), v > 0 {
                    cfg.pageCount = v
                } else if arg.hasPrefix("--nodes="), let v = Int(arg.dropFirst("--nodes=".count)), v >= 20 {
                    cfg.nodeCount = v
                }
                idx += 1
            }
        }
        return cfg
    }
}

// MARK: - Wire-Compatible MarginCore Codable DTOs (ISO8601 / Standard JSON)

struct FixturePoint: Codable {
    var x: Double
    var y: Double
}

struct FixtureRect: Codable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var isNormalized: Bool
}

struct FixtureTOCItem: Codable {
    var id: String
    var title: String
    var pageIndex: Int
    var level: Int
    var children: [FixtureTOCItem]
}

struct FixtureDocument: Codable {
    var id: String
    var title: String
    var filePath: String
    var coverImagePath: String?
    var format: String
    var pageCount: Int
    var currentPage: Int
    var readingProgress: Double
    var fileSize: Int64
    var folderID: String?
    var tags: [String]
    var bookmarks: [Int]
    var smartCropEnabled: Bool
    var isPinned: Bool
    var isTrashed: Bool
    var createdAt: Date
    var updatedAt: Date
    var lastOpenedAt: Date?
}

struct FixtureClozeSpan: Codable {
    var id: String
    var clozeIndex: Int
    var location: Int
    var length: Int
    var answerText: String
    var hint: String?
}

struct FixtureExcerpt: Codable {
    var id: String
    var studySetID: String
    var documentID: String
    var pageIndex: Int
    var kind: String
    var text: String
    var ocrText: String?
    var imagePath: String?
    var rects: [FixtureRect]
    var colorIndex: Int
    var clozeSpans: [FixtureClozeSpan]
    var linkedNodeID: String?
    var tags: [String]
    var isEmphasis: Bool
    var createdAt: Date
    var updatedAt: Date
}

struct FixturePageAnnotation: Codable {
    var id: String
    var studySetID: String
    var documentID: String
    var pageIndex: Int
    var kind: String
    var points: [FixturePoint]
    var rect: FixtureRect
    var colorIndex: Int
    var lineWidth: Double
    var opacity: Double
    var linkedNodeID: String?
    var createdAt: Date
}

struct FixtureCommentBlock: Codable {
    var id: String
    var kind: String
    var content: String
    var imagePath: String?
    var drawingStrokes: [[FixturePoint]]
    var createdAt: Date
}

struct FixtureMindMapNode: Codable {
    var id: String
    var studySetID: String
    var parentID: String?
    var childMindMapOwnerID: String?
    var hasChildMindMap: Bool
    var title: String
    var bodyText: String
    var excerptID: String?
    var mergedExcerptIDs: [String]
    var documentID: String?
    var pageIndex: Int?
    var highlightRect: FixtureRect?
    var imagePath: String?
    var comments: [FixtureCommentBlock]
    var tags: [String]
    var colorIndex: Int
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var isCollapsed: Bool
    var sortOrder: Int
    var linkedNodeIDs: [String]
    var createdAt: Date
    var updatedAt: Date
}

struct FixtureMindMapFrame: Codable {
    var id: String
    var studySetID: String
    var title: String
    var nodeIDs: [String]
    var rect: FixtureRect
    var colorIndex: Int
    var createdAt: Date
}

struct FixtureCrossLink: Codable {
    var id: String
    var studySetID: String
    var sourceNodeID: String
    var targetNodeID: String
    var label: String
    var colorIndex: Int
    var style: String
    var controlOffset: FixturePoint
    var createdAt: Date
}

struct FixtureStudySet: Codable {
    var id: String
    var title: String
    var documentIDs: [String]
    var activeDocumentID: String?
    var layoutStyle: String
    var splitOrientation: String
    var splitRatio: Double
    var viewMode: String
    var autoAddToMindMap: Bool
    var autoInsertAsChild: Bool
    var autoOCR: Bool
    var folderID: String?
    var tags: [String]
    var isPinned: Bool
    var isTrashed: Bool
    var createdAt: Date
    var updatedAt: Date
}

struct FixtureFlashcard: Codable {
    var id: String
    var studySetID: String
    var deckName: String
    var sourceNodeID: String?
    var sourceExcerptID: String?
    var documentID: String?
    var pageIndex: Int?
    var highlightRect: FixtureRect?
    var questionMode: String
    var frontTitle: String
    var frontPrompt: String
    var backContent: String
    var clozeMarkup: String
    var imagePath: String?
    var tags: [String]
    var colorIndex: Int
    var stability: Double
    var difficulty: Double
    var elapsedDays: Double
    var scheduledDays: Double
    var reps: Int
    var lapses: Int
    var state: Int
    var sm2EaseFactor: Double
    var sm2Interval: Double
    var dueAt: Date
    var lastReviewedAt: Date?
    var createdAt: Date
}

struct FixtureReviewLog: Codable {
    var id: String
    var cardID: String
    var studySetID: String
    var rating: Int
    var algorithm: String
    var stateBefore: Int
    var stabilityBefore: Double
    var stabilityAfter: Double
    var difficultyBefore: Double
    var difficultyAfter: Double
    var scheduledDays: Double
    var durationMs: Int
    var reviewedAt: Date
}

struct FixturePackageBundle: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var appVersion: String
    var studySet: FixtureStudySet
    var documents: [FixtureDocument]
    var excerpts: [FixtureExcerpt]
    var annotations: [FixturePageAnnotation]
    var nodes: [FixtureMindMapNode]
    var frames: [FixtureMindMapFrame]
    var crossLinks: [FixtureCrossLink]
    var flashcards: [FixtureFlashcard]
    var reviewLogs: [FixtureReviewLog]
}

struct StressSummaryReport: Codable {
    let ok: Bool
    let pdfPath: String
    let pdfBytes: Int64
    let pageCount: Int
    let tocPartCount: Int
    let tocChapterCount: Int
    let bundleJsonPath: String
    let mediaSnapshotPath: String
    let studySetID: String
    let documentID: String
    let nodeCount: Int
    let excerptCount: Int
    let clozeExcerptCount: Int
    let mergedNodeCount: Int
    let childMindMapCount: Int
    let frameCount: Int
    let crossLinkCount: Int
    let commentBlockCount: Int
    let annotationCount: Int
    let flashcardCount: Int
    let reviewLogCount: Int
    let pdfGenerationMs: Double
    let bundleGenerationMs: Double
    let sqliteSeeded: Bool
    let sqliteSeedMs: Double
}

// MARK: - Domain Content Corpus (Bilingual Academic + Math + Systems)

let partTitles: [(zh: String, en: String)] = [
    ("第一卷：高帧率渲染与空间索引系统", "Part I: 120Hz Rendering & Spatial Indexing"),
    ("第二卷：记忆动力学与 FSRS v5 调度理论", "Part II: Memory Dynamics & FSRS v5 Theory"),
    ("第三卷：离线视觉感知与多模态文档解析", "Part III: Offline Vision OCR & Document Parsing"),
    ("第四卷：知识图谱拓扑与树状图同构变换", "Part IV: Knowledge Graph & Tree Isomorphism"),
    ("第五卷：嵌入式列存储、WAL 并发与全文检索", "Part V: SQLite WAL Concurrency & FTS5 Indexing"),
    ("第六卷：符号数学排版与几何贝塞尔曲线算法", "Part VI: Symbolic Math Typesetting & Bezier Geometry"),
    ("第七卷：主动回忆闭环与认知负荷量化实验", "Part VII: Active Recall & Cognitive Load Quantification"),
    ("第八卷：跨进程 IPC 自动机与确定性状态机", "Part VIII: Cross-Process IPC & Deterministic State"),
    ("第九卷：开放文档交换协议与压缩归档验证", "Part IX: Open Interchange Formats & Archive Integrity"),
    ("第十卷：大规模精读工作流端到端基准测试", "Part X: End-to-End Large-Scale Reading Benchmarks")
]

let formulaTemplates: [(label: String, latex: String, plain: String)] = [
    ("FSRS v5 Power-Law Forgetting Curve", #"R(t, S) = \left(1 + \frac{19}{81} \cdot \frac{t}{S}\right)^{-0.5}"#, "R(t, S) = (1 + 19/81 * t / S)^(-0.5)"),
    ("Scaled Dot-Product Attention", #"\mathrm{Attention}(Q,K,V) = \mathrm{softmax}\left(\frac{QK^\top}{\sqrt{d_k}}\right)V"#, "Attention(Q,K,V) = softmax(QK^T / sqrt(d_k)) V"),
    ("R-Tree Quadratic Split Dead-Space Metric", #"\Delta A(B_1, B_2) = \mathrm{Area}(B_1 \cup B_2) - \mathrm{Area}(B_1) - \mathrm{Area}(B_2)"#, "dA = Area(B1 U B2) - Area(B1) - Area(B2)"),
    ("Cubic Bezier Connector Tangency", #"B(u) = (1-u)^3 P_0 + 3(1-u)^2 u P_1 + 3(1-u)u^2 P_2 + u^3 P_3"#, "B(u) = (1-u)^3 P0 + 3(1-u)^2 u P1 + 3(1-u)u^2 P2 + u^3 P3"),
    ("Post-Recall Stability Gain", #"S'_r(D, S, R, G) = S \cdot \left(e^{w_8} (11 - D) S^{-w_9} (e^{w_{10}(1-R)} - 1) + 1\right)"#, "S'_r = S * (exp(w8)*(11-D)*S^(-w9)*(exp(w10*(1-R))-1) + 1)"),
    ("BM25F Document-Card Ranking Score", #"\mathrm{Score}(D, Q) = \sum_{i=1}^{n} \mathrm{IDF}(q_i) \cdot \frac{f(q_i, D)\cdot(k_1 + 1)}{f(q_i, D) + k_1(1 - b + b \cdot |D|/\mathrm{avgdl})}"#, "BM25(D,Q) = sum IDF(q_i) * f*(k1+1)/(f + k1*(1-b+b*|D|/avgdl))")
]

let tagPool = [
    "120Hz", "FSRS-v5", "R-Tree", "Vision-OCR", "SQLite-WAL",
    "FTS5", "CoreGraphics", "MindMap", "Cloze", "Theorem",
    "Architecture", "Benchmark", "MemoryModel", "CrossLink", "KeyInsight"
]

// MARK: - Fast CoreText + CoreGraphics 500-Page Vector PDF + TOC Generator

func drawCTText(_ text: String, in ctx: CGContext, rect: CGRect, font: CTFont, color: CGColor, alignment: CTTextAlignment = .left, lineSpacing: CGFloat = 3.5) {
    var align = alignment
    var spacing = lineSpacing
    let paraStyle: CTParagraphStyle = withUnsafePointer(to: &align) { alignPtr in
        withUnsafePointer(to: &spacing) { spacingPtr in
            let settings: [CTParagraphStyleSetting] = [
                CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: UnsafeRawPointer(alignPtr)),
                CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: UnsafeRawPointer(spacingPtr))
            ]
            return CTParagraphStyleCreate(settings, settings.count)
        }
    }
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paraStyle
    ]
    let attrStr = NSAttributedString(string: text, attributes: attrs)
    let framesetter = CTFramesetterCreateWithAttributedString(attrStr as CFAttributedString)
    let path = CGPath(rect: rect, transform: nil)
    let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrStr.length), path, nil)
    ctx.saveGState()
    ctx.textMatrix = .identity
    CTFrameDraw(frame, ctx)
    ctx.restoreGState()
}

func generateVectorMonographPDF(at pdfURL: URL, mediaSnapshotURL: URL, pageCount: Int) throws -> (tocParts: Int, tocChapters: Int) {
    let fm = FileManager.default
    try fm.createDirectory(at: pdfURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createDirectory(at: mediaSnapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792) // Standard US Letter
    guard let consumer = CGDataConsumer(url: pdfURL as CFURL),
          let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        throw NSError(domain: "MarginStressGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PDF CGContext"])
    }

    let headerFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 8.5, nil)
    let titleFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 18.0, nil)
    let subtitleFont = CTFontCreateWithName("PingFangSC-Medium" as CFString, 12.0, nil)
    let bodyFont = CTFontCreateWithName("PingFangSC-Regular" as CFString, 10.5, nil)
    let mathFont = CTFontCreateWithName("TimesNewRomanPS-ItalicMT" as CFString, 12.5, nil)
    let monoFont = CTFontCreateWithName("Menlo-Regular" as CFString, 9.0, nil)

    let paperBg = CGColor(srgbRed: 0.996, green: 0.996, blue: 0.992, alpha: 1.0)
    let primaryInk = CGColor(srgbRed: 0.11, green: 0.13, blue: 0.16, alpha: 1.0)
    let secondaryInk = CGColor(srgbRed: 0.35, green: 0.39, blue: 0.45, alpha: 1.0)
    let ruleGray = CGColor(srgbRed: 0.84, green: 0.86, blue: 0.90, alpha: 1.0)
    let calloutBg = CGColor(srgbRed: 0.95, green: 0.97, blue: 1.00, alpha: 1.0)
    let calloutBorder = CGColor(srgbRed: 0.23, green: 0.48, blue: 0.92, alpha: 1.0)
    let formulaBg = CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1.0)

    let pagesPerChapter = max(1, pageCount / 50)
    let pagesPerPart = max(1, pageCount / 10)

    for pageIdx in 0..<pageCount {
        ctx.beginPDFPage(nil)

        // Page paper fill (leave generous 56pt margins so SmartCrop has real whitespace to detect!)
        ctx.setFillColor(paperBg)
        ctx.fill(mediaBox)

        let marginX: CGFloat = 56
        let contentW: CGFloat = mediaBox.width - marginX * 2
        let partIdx = min(9, pageIdx / pagesPerPart)
        let chapterIdx = min(49, pageIdx / pagesPerChapter)
        let partInfo = partTitles[partIdx]
        let formula = formulaTemplates[(pageIdx + chapterIdx) % formulaTemplates.count]

        // Running header + rule
        drawCTText(
            "AEXUS MARGINREADER BENCHMARK MONOGRAPH · \(partInfo.en.uppercased())",
            in: ctx,
            rect: CGRect(x: marginX, y: 742, width: contentW * 0.78, height: 16),
            font: headerFont,
            color: secondaryInk
        )
        drawCTText(
            "Ch.\(chapterIdx + 1) · P.\(pageIdx + 1)/\(pageCount)",
            in: ctx,
            rect: CGRect(x: marginX + contentW * 0.72, y: 742, width: contentW * 0.28, height: 16),
            font: monoFont,
            color: secondaryInk,
            alignment: .right
        )
        ctx.setStrokeColor(ruleGray)
        ctx.setLineWidth(0.6)
        ctx.move(to: CGPoint(x: marginX, y: 736))
        ctx.addLine(to: CGPoint(x: mediaBox.width - marginX, y: 736))
        ctx.strokePath()

        var cursorTop: CGFloat = 720

        // Chapter / Section Banner
        if pageIdx % pagesPerChapter == 0 {
            ctx.setFillColor(calloutBg)
            let bannerRect = CGRect(x: marginX, y: cursorTop - 58, width: contentW, height: 54)
            ctx.fill(bannerRect)
            ctx.setFillColor(calloutBorder)
            ctx.fill(CGRect(x: marginX, y: cursorTop - 58, width: 4, height: 54))

            drawCTText(
                "\(partInfo.zh) — 第 \(chapterIdx + 1) 章：深度精读与结构化推演",
                in: ctx,
                rect: CGRect(x: marginX + 14, y: cursorTop - 30, width: contentW - 24, height: 24),
                font: titleFont,
                color: primaryInk
            )
            drawCTText(
                "Chapter \(chapterIdx + 1): Deterministic Spatial Synthesis, Active Recall & Native 120Hz Pipeline",
                in: ctx,
                rect: CGRect(x: marginX + 14, y: cursorTop - 52, width: contentW - 24, height: 18),
                font: subtitleFont,
                color: secondaryInk
            )
            cursorTop -= 72
        } else {
            drawCTText(
                "§\(chapterIdx + 1).\((pageIdx % pagesPerChapter) + 1) 关键定理与系统实证分析 (Key Proposition & Empirical Verification — Page \(pageIdx + 1))",
                in: ctx,
                rect: CGRect(x: marginX, y: cursorTop - 24, width: contentW, height: 22),
                font: subtitleFont,
                color: primaryInk
            )
            cursorTop -= 34
        }

        // Paragraph 1 (Deterministic Excerpt Slot A: y normalized ~0.18..0.30 from top)
        let p1 = """
        【命题 \(pageIdx + 1).A · 空间外化认知】在大规模文献精读场景中（第 \(pageIdx + 1) 页），将跨页推理论点锚定为带精确归一化坐标 [0, 1] 的结构化摘录卡片，能够显著消除跨章节回溯时的视觉搜索熵。Experimental measurements on 120Hz ProMotion displays confirm that decoupling CGPDFPage rasterization from vector highlight overlays maintains sub-8.33ms frame pacing across \(pageCount)-page monographs.
        """
        drawCTText(
            p1,
            in: ctx,
            rect: CGRect(x: marginX, y: cursorTop - 88, width: contentW, height: 86),
            font: bodyFont,
            color: primaryInk
        )
        cursorTop -= 98

        // Vector Mathematical Formula Callout Box (Slot B)
        let eqRect = CGRect(x: marginX, y: cursorTop - 64, width: contentW, height: 58)
        ctx.setFillColor(formulaBg)
        ctx.fill(eqRect)
        ctx.setStrokeColor(ruleGray)
        ctx.setLineWidth(0.75)
        ctx.stroke(eqRect)

        drawCTText(
            "Equation (\(chapterIdx + 1).\(pageIdx + 1)) — \(formula.label):",
            in: ctx,
            rect: CGRect(x: marginX + 12, y: eqRect.maxY - 22, width: contentW - 24, height: 16),
            font: monoFont,
            color: secondaryInk
        )
        drawCTText(
            "\(formula.plain)    [LaTeX: \(formula.latex)]",
            in: ctx,
            rect: CGRect(x: marginX + 16, y: eqRect.minY + 8, width: contentW - 32, height: 24),
            font: mathFont,
            color: primaryInk
        )
        // Vector fraction/integral ornament on right of formula box
        ctx.saveGState()
        ctx.setStrokeColor(calloutBorder)
        ctx.setLineWidth(1.2)
        let symX = eqRect.maxX - 58
        let symY = eqRect.minY + 14
        ctx.move(to: CGPoint(x: symX, y: symY))
        ctx.addCurve(to: CGPoint(x: symX + 10, y: symY + 28), control1: CGPoint(x: symX + 2, y: symY + 18), control2: CGPoint(x: symX + 8, y: symY + 10))
        ctx.move(to: CGPoint(x: symX + 16, y: symY + 14))
        ctx.addLine(to: CGPoint(x: symX + 42, y: symY + 14))
        ctx.strokePath()
        ctx.restoreGState()
        cursorTop -= 76

        // Paragraph 2 (Deterministic Excerpt Slot C: Cloze & FTS5 Bilingual Keywords)
        let p2 = """
        【推论 \(pageIdx + 1).B · 检索与间隔重复】结合 SQLite WAL 无锁读池与 FTS5 倒排索引，千级卡片与五百页正文可在 2ms 内完成联合召回；同时通过 FSRS v5 幂律遗忘方程动态更新记忆稳定性 S 与难度 D，使每次主动回忆恰好落在 90% 目标保留率临界点。Keyword-Anchor-\(String(format: "%04d", pageIdx + 1)) verifies exact page-and-rect bidirectional pulse navigation.
        """
        drawCTText(
            p2,
            in: ctx,
            rect: CGRect(x: marginX, y: cursorTop - 88, width: contentW, height: 86),
            font: bodyFont,
            color: primaryInk
        )
        cursorTop -= 100

        // Vector Figure / Spatial Diagram + Latency Bar Chart (for Rect/Lasso Excerpt & Vision OCR testing)
        let figRect = CGRect(x: marginX, y: max(76, cursorTop - 165), width: contentW, height: 156)
        ctx.setFillColor(CGColor(srgbRed: 0.985, green: 0.988, blue: 0.995, alpha: 1.0))
        ctx.fill(figRect)
        ctx.setStrokeColor(ruleGray)
        ctx.setLineWidth(0.8)
        ctx.stroke(figRect)

        drawCTText(
            "Figure \(chapterIdx + 1).\((pageIdx % pagesPerChapter) + 1) — R-Tree Viewport Culling & 120Hz Frame Budget Telemetry (8.33ms Target)",
            in: ctx,
            rect: CGRect(x: figRect.minX + 12, y: figRect.maxY - 22, width: figRect.width - 24, height: 16),
            font: monoFont,
            color: primaryInk
        )

        // Draw 5 colorful latency bars & node boxes inside Figure
        let barColors: [CGColor] = [
            CGColor(srgbRed: 0.24, green: 0.49, blue: 0.92, alpha: 0.85),
            CGColor(srgbRed: 0.16, green: 0.68, blue: 0.42, alpha: 0.85),
            CGColor(srgbRed: 0.95, green: 0.62, blue: 0.11, alpha: 0.85),
            CGColor(srgbRed: 0.62, green: 0.36, blue: 0.88, alpha: 0.85),
            CGColor(srgbRed: 0.92, green: 0.34, blue: 0.38, alpha: 0.85)
        ]
        for b in 0..<5 {
            let bx = figRect.minX + 22 + CGFloat(b) * 52
            let bh = CGFloat(28 + ((pageIdx * 13 + b * 23) % 72))
            let by = figRect.minY + 24
            ctx.setFillColor(barColors[b])
            ctx.fill(CGRect(x: bx, y: by, width: 32, height: bh))
        }

        // Right half of Figure: mini connected tree diagram
        let rootBox = CGRect(x: figRect.midX + 20, y: figRect.midY - 14, width: 68, height: 24)
        ctx.setFillColor(CGColor(srgbRed: 0.22, green: 0.44, blue: 0.88, alpha: 0.16))
        ctx.fill(rootBox)
        ctx.setStrokeColor(calloutBorder)
        ctx.setLineWidth(1.1)
        ctx.stroke(rootBox)
        drawCTText("Root #\(chapterIdx + 1)", in: ctx, rect: rootBox.insetBy(dx: 6, dy: 4), font: monoFont, color: primaryInk)

        for childIdx in 0..<3 {
            let cy = figRect.minY + 22 + CGFloat(childIdx) * 38
            let childBox = CGRect(x: figRect.maxX - 102, y: cy, width: 84, height: 22)
            ctx.setStrokeColor(barColors[childIdx])
            ctx.stroke(childBox)
            ctx.move(to: CGPoint(x: rootBox.maxX, y: rootBox.midY))
            ctx.addCurve(
                to: CGPoint(x: childBox.minX, y: childBox.midY),
                control1: CGPoint(x: rootBox.maxX + 26, y: rootBox.midY),
                control2: CGPoint(x: childBox.minX - 26, y: childBox.midY)
            )
            ctx.strokePath()
            drawCTText("Node \(pageIdx + 1).\(childIdx + 1)", in: ctx, rect: childBox.insetBy(dx: 6, dy: 3), font: monoFont, color: secondaryInk)
        }

        // Bottom footer
        ctx.setStrokeColor(ruleGray)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: marginX, y: 46))
        ctx.addLine(to: CGPoint(x: mediaBox.width - marginX, y: 46))
        ctx.strokePath()
        drawCTText(
            "Aexus MarginReader Open-Source Local-First Stress Corpus · Zero Cloud · 120Hz Native macOS",
            in: ctx,
            rect: CGRect(x: marginX, y: 26, width: contentW * 0.78, height: 14),
            font: headerFont,
            color: secondaryInk
        )
        drawCTText(
            "— \(pageIdx + 1) —",
            in: ctx,
            rect: CGRect(x: marginX + contentW * 0.78, y: 26, width: contentW * 0.22, height: 14),
            font: monoFont,
            color: primaryInk,
            alignment: .right
        )

        ctx.endPDFPage()
    }
    ctx.closePDF()

    // Inject real hierarchical PDFOutline (10 Parts -> 50 Chapters) using PDFKit
    var partCount = 0
    var chapterCount = 0
    if let pdfDoc = PDFDocument(url: pdfURL) {
        let outlineRoot = PDFOutline()
        let totalParts = min(10, pageCount)
        let totalChapters = min(50, pageCount)

        var partOutlines: [PDFOutline] = []
        for p in 0..<totalParts {
            let pPageIdx = min(pageCount - 1, p * pagesPerPart)
            let pOutline = PDFOutline()
            pOutline.label = partTitles[p].zh
            if let page = pdfDoc.page(at: pPageIdx) {
                pOutline.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 760))
            }
            outlineRoot.insertChild(pOutline, at: outlineRoot.numberOfChildren)
            partOutlines.append(pOutline)
            partCount += 1
        }

        for c in 0..<totalChapters {
            let cPageIdx = min(pageCount - 1, c * pagesPerChapter)
            let ownerPart = min(partOutlines.count - 1, c / 5)
            let cOutline = PDFOutline()
            cOutline.label = "第 \(c + 1) 章：深度精读与结构化推演 (P.\(cPageIdx + 1))"
            if let page = pdfDoc.page(at: cPageIdx) {
                cOutline.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 740))
            }
            partOutlines[ownerPart].insertChild(cOutline, at: partOutlines[ownerPart].numberOfChildren)
            chapterCount += 1
        }

        pdfDoc.outlineRoot = outlineRoot
        pdfDoc.write(to: pdfURL)

        // Render crisp PNG figure snapshot from Page 1 for rectImage excerpts & cards
        if let firstPage = pdfDoc.page(at: 0) {
            let thumb = firstPage.thumbnail(of: CGSize(width: 640, height: 360), for: .mediaBox)
            if let tiff = thumb.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: mediaSnapshotURL, options: .atomic)
            }
        }
    }

    return (partCount, chapterCount)
}

// MARK: - 2,000-Node Multi-Branch MindMap + Excerpts + Frames + CrossLinks + FSRS Generator

func buildStressBundle(
    pdfURL: URL,
    mediaSnapshotURL: URL,
    pageCount: Int,
    targetNodeCount: Int
) throws -> FixturePackageBundle {
    let now = Date()
    let docID = "doc-stress-500p"
    let studySetID = "studyset-stress-2000n"
    let fileSize = (try? FileManager.default.attributesOfItem(atPath: pdfURL.path)[.size] as? Int64) ?? 0

    let doc = FixtureDocument(
        id: docID,
        title: "Aexus 500页精读与120Hz性能基准专著 (500p Stress Monograph)",
        filePath: pdfURL.path,
        coverImagePath: mediaSnapshotURL.path,
        format: "pdf",
        pageCount: pageCount,
        currentPage: 0,
        readingProgress: 0.42,
        fileSize: fileSize,
        folderID: nil,
        tags: ["120Hz", "Benchmark", "Monograph", "FSRS-v5"],
        bookmarks: stride(from: 0, to: pageCount, by: 25).map { $0 },
        smartCropEnabled: true,
        isPinned: true,
        isTrashed: false,
        createdAt: now.addingTimeInterval(-86400 * 30),
        updatedAt: now,
        lastOpenedAt: now
    )

    let studySet = FixtureStudySet(
        id: studySetID,
        title: "千节点全功能压测学习集 (500p PDF + \(targetNodeCount) Nodes)",
        documentIDs: [docID],
        activeDocumentID: docID,
        layoutStyle: "treeRight",
        splitOrientation: "leftDocRightMap",
        splitRatio: 0.48,
        viewMode: "splitDocAndMindMap",
        autoAddToMindMap: true,
        autoInsertAsChild: true,
        autoOCR: true,
        folderID: nil,
        tags: ["StressTest", "2000Nodes", "MarginNoteParity"],
        isPinned: true,
        isTrashed: false,
        createdAt: now.addingTimeInterval(-86400 * 30),
        updatedAt: now
    )

    var nodes: [FixtureMindMapNode] = []
    var excerpts: [FixtureExcerpt] = []
    var annotations: [FixturePageAnnotation] = []
    var frames: [FixtureMindMapFrame] = []
    var crossLinks: [FixtureCrossLink] = []
    var flashcards: [FixtureFlashcard] = []
    var reviewLogs: [FixtureReviewLog] = []

    nodes.reserveCapacity(targetNodeCount)
    excerpts.reserveCapacity(1250)
    frames.reserveCapacity(50)
    crossLinks.reserveCapacity(100)
    flashcards.reserveCapacity(520)
    reviewLogs.reserveCapacity(1600)

    // 1. Root Node (Index 0)
    let rootID = "node-root-0000"
    nodes.append(FixtureMindMapNode(
        id: rootID,
        studySetID: studySetID,
        parentID: nil,
        childMindMapOwnerID: nil,
        hasChildMindMap: false,
        title: "Aexus MarginReader 500页×\(targetNodeCount)节点核心知识总图",
        bodyText: "涵盖 120Hz 瓦片渲染、2D R-Tree 视口裁剪、离线 Vision OCR、FSRS v5 记忆动力学与全量 CLI 自动化。",
        excerptID: nil,
        mergedExcerptIDs: [],
        documentID: docID,
        pageIndex: 0,
        highlightRect: FixtureRect(x: 0.09, y: 0.09, width: 0.82, height: 0.08, isNormalized: true),
        imagePath: nil,
        comments: [
            FixtureCommentBlock(
                id: "cmt-root-1",
                kind: "markdown",
                content: "**压测总纲**：支持 `0.1x ~ 4.0x` 连续缩放、三级 LOD 切换与 `<8.33ms` 帧预算验证。",
                imagePath: nil,
                drawingStrokes: [],
                createdAt: now
            )
        ],
        tags: ["120Hz", "Architecture"],
        colorIndex: 7,
        x: 120,
        y: 6200,
        width: 280,
        height: 108,
        isCollapsed: false,
        sortOrder: 0,
        linkedNodeIDs: [],
        createdAt: now,
        updatedAt: now
    ))

    // 2. 10 Part Nodes (Level 1)
    let partCount = min(10, max(2, targetNodeCount / 40))
    var partNodeIDs: [String] = []
    for p in 0..<partCount {
        let pID = String(format: "node-part-%02d", p + 1)
        partNodeIDs.append(pID)
        let pPage = min(pageCount - 1, p * max(1, pageCount / partCount))
        let py = Double(p) * 1320.0 + 400.0
        nodes.append(FixtureMindMapNode(
            id: pID,
            studySetID: studySetID,
            parentID: rootID,
            childMindMapOwnerID: nil,
            hasChildMindMap: false,
            title: partTitles[p % partTitles.count].zh,
            bodyText: partTitles[p % partTitles.count].en,
            excerptID: nil,
            mergedExcerptIDs: [],
            documentID: docID,
            pageIndex: pPage,
            highlightRect: FixtureRect(x: 0.09, y: 0.10, width: 0.82, height: 0.07, isNormalized: true),
            imagePath: nil,
            comments: [],
            tags: [tagPool[p % tagPool.count]],
            colorIndex: p % 16,
            x: 500,
            y: py,
            width: 256,
            height: 92,
            isCollapsed: false,
            sortOrder: p,
            linkedNodeIDs: [],
            createdAt: now,
            updatedAt: now
        ))
    }

    // 3. 50 Chapter Nodes (Level 2 — 12 with dedicated Child MindMaps, 40 enclosed by MindMapFrames)
    let chapterCount = min(50, max(partCount, (targetNodeCount - 1 - partCount) / 8))
    var chapterNodeIDs: [String] = []
    var chapterBuckets: [[String]] = Array(repeating: [], count: chapterCount)

    for c in 0..<chapterCount {
        let cID = String(format: "node-chap-%03d", c + 1)
        chapterNodeIDs.append(cID)
        let ownerPartIdx = c % partCount
        let cPage = min(pageCount - 1, c * max(1, pageCount / chapterCount))
        let hasSubMap = (c % 4 == 0 && c / 4 < 12)
        let cx = 880.0
        let cy = Double(c) * 265.0 + 180.0
        let colorIdx = (c * 3) % 16

        let exID = String(format: "exc-chap-%03d", c + 1)
        let hRect = FixtureRect(x: 0.09, y: 0.12, width: 0.82, height: 0.08, isNormalized: true)
        excerpts.append(FixtureExcerpt(
            id: exID,
            studySetID: studySetID,
            documentID: docID,
            pageIndex: cPage,
            kind: "text",
            text: "第 \(c + 1) 章核心导论：在 \(pageCount) 页规模下实现原书坐标回源与脑图增量重排的零延迟闭环 (P.\(cPage + 1))。",
            ocrText: nil,
            imagePath: nil,
            rects: [hRect],
            colorIndex: colorIdx,
            clozeSpans: [],
            linkedNodeID: cID,
            tags: [tagPool[c % tagPool.count]],
            isEmphasis: false,
            createdAt: now,
            updatedAt: now
        ))

        let formula = formulaTemplates[c % formulaTemplates.count]
        nodes.append(FixtureMindMapNode(
            id: cID,
            studySetID: studySetID,
            parentID: partNodeIDs[ownerPartIdx],
            childMindMapOwnerID: nil,
            hasChildMindMap: hasSubMap,
            title: "第 \(c + 1) 章：精读结构与形式化推演 (P.\(cPage + 1))",
            bodyText: "关联页码 P.\(cPage + 1) · 核心方程 \(formula.label)",
            excerptID: exID,
            mergedExcerptIDs: [],
            documentID: docID,
            pageIndex: cPage,
            highlightRect: hRect,
            imagePath: nil,
            comments: [
                FixtureCommentBlock(
                    id: "cmt-chap-latex-\(c + 1)",
                    kind: "latex",
                    content: formula.latex,
                    imagePath: nil,
                    drawingStrokes: [],
                    createdAt: now
                )
            ],
            tags: [tagPool[c % tagPool.count], tagPool[(c + 5) % tagPool.count]],
            colorIndex: colorIdx,
            x: cx,
            y: cy,
            width: 248,
            height: 98,
            isCollapsed: false,
            sortOrder: c / partCount,
            linkedNodeIDs: [],
            createdAt: now,
            updatedAt: now
        ))
        chapterBuckets[c].append(cID)
    }

    // 4. Fill Remaining Leaf & Level-3/4 Concept Nodes up to exact `targetNodeCount`
    let remaining = max(0, targetNodeCount - nodes.count)
    var level3ByChapter: [Int: [String]] = [:]

    for i in 0..<remaining {
        let nID = String(format: "node-leaf-%04d", i + 1)
        let chapIdx = i % chapterCount
        let chapID = chapterNodeIDs[chapIdx]
        let isSubMapChild = (chapIdx % 4 == 0 && chapIdx / 4 < 12 && i % 5 == 0)

        // Mix Level 3 (attached to Chapter) and Level 4 (attached to Level 3)
        let parentID: String
        let depthCol: Int
        if let existingL3 = level3ByChapter[chapIdx], !existingL3.isEmpty, i % 3 != 0 {
            parentID = existingL3[existingL3.count - 1]
            depthCol = 1
        } else {
            parentID = chapID
            level3ByChapter[chapIdx, default: []].append(nID)
            depthCol = 0
        }

        let pageIdx = (chapIdx * max(1, pageCount / chapterCount) + (i / chapterCount)) % pageCount
        let colorIdx = (i + chapIdx) % 16
        let slotYNorm = 0.22 + Double(i % 5) * 0.13
        let hRect = FixtureRect(x: 0.09, y: slotYNorm, width: 0.82, height: 0.085, isNormalized: true)

        // Create primary + merged excerpts for rich realism
        var primaryExcerptID: String? = nil
        var mergedIDs: [String] = []
        var clozeMarkupForCard = ""
        let useSnapshot = (i % 24 == 0)
        let useCloze = (i % 4 == 0)

        if excerpts.count < 1200 {
            let exID = String(format: "exc-leaf-%04d", i + 1)
            primaryExcerptID = exID
            let rawText: String
            var spans: [FixtureClozeSpan] = []

            if useCloze {
                let answer1 = "8.33ms 帧预算"
                let answer2 = "R-Tree 视口裁剪"
                rawText = "命题 \(pageIdx + 1).\(i + 1)：在 120Hz ProMotion 屏幕下维持 {{c1::\(answer1)::ProMotion 单帧上限}} 必须依赖 {{c2::\(answer2)::空间索引结构}} 与异步瓦片缓存。Keyword-Anchor-\(String(format: "%04d", pageIdx + 1))."
                clozeMarkupForCard = rawText
                spans.append(FixtureClozeSpan(id: "clz-\(i)-1", clozeIndex: 1, location: 28, length: answer1.count, answerText: answer1, hint: "ProMotion 单帧上限"))
                spans.append(FixtureClozeSpan(id: "clz-\(i)-2", clozeIndex: 2, location: 45, length: answer2.count, answerText: answer2, hint: "空间索引结构"))
            } else {
                rawText = "实证要点 #\(i + 1) (P.\(pageIdx + 1))：结合 SQLite WAL 读写分离与 CoreGraphics 矢量批处理，消除跨页批注与千节点缩放卡顿。Keyword-Anchor-\(String(format: "%04d", pageIdx + 1))."
            }

            excerpts.append(FixtureExcerpt(
                id: exID,
                studySetID: studySetID,
                documentID: docID,
                pageIndex: pageIdx,
                kind: useSnapshot ? "rectImage" : (i % 15 == 0 ? "ocrText" : "text"),
                text: rawText,
                ocrText: (i % 15 == 0) ? "Apple Vision (.accurate zh-Hans/en-US) 识别结果：\(formulaTemplates[i % formulaTemplates.count].plain)" : nil,
                imagePath: useSnapshot ? mediaSnapshotURL.path : nil,
                rects: [hRect],
                colorIndex: colorIdx,
                clozeSpans: spans,
                linkedNodeID: nID,
                tags: [tagPool[i % tagPool.count]],
                isEmphasis: useCloze,
                createdAt: now,
                updatedAt: now
            ))

            // Add secondary merged excerpt for 60 merged cards
            if i < 60 {
                let mergeExID = String(format: "exc-merged-%04d", i + 1)
                let nextP = (pageIdx + 1) % pageCount
                excerpts.append(FixtureExcerpt(
                    id: mergeExID,
                    studySetID: studySetID,
                    documentID: docID,
                    pageIndex: nextP,
                    kind: "text",
                    text: "【合并补充论据 P.\(nextP + 1)】跨页佐证数据表明，拖拽卡片至目标左侧合并后仍完整保留多源跳转锚点。",
                    ocrText: nil,
                    imagePath: nil,
                    rects: [FixtureRect(x: 0.09, y: 0.48, width: 0.82, height: 0.07, isNormalized: true)],
                    colorIndex: colorIdx,
                    clozeSpans: [],
                    linkedNodeID: nID,
                    tags: ["MergedCard"],
                    isEmphasis: false,
                    createdAt: now,
                    updatedAt: now
                ))
                mergedIDs.append(mergeExID)
            }
        }

        // Rich comments on ~35% of nodes
        var nodeComments: [FixtureCommentBlock] = []
        if i % 3 == 0 {
            let f = formulaTemplates[i % formulaTemplates.count]
            let cKind = (i % 9 == 0) ? "latex" : ((i % 18 == 0) ? "drawing" : ((i % 6 == 0) ? "markdown" : "plainText"))
            let strokes: [[FixturePoint]] = (cKind == "drawing") ? [
                [FixturePoint(x: 12, y: 28), FixturePoint(x: 48, y: 14), FixturePoint(x: 92, y: 34), FixturePoint(x: 136, y: 18)]
            ] : []
            nodeComments.append(FixtureCommentBlock(
                id: "cmt-leaf-\(i + 1)",
                kind: cKind,
                content: cKind == "latex" ? f.latex : "精读批注 #\(i + 1)：验证 `P.\(pageIdx + 1)` 推导成立，关键复杂度上界受控。",
                imagePath: nil,
                drawingStrokes: strokes,
                createdAt: now
            ))
        }

        let localRow = i / chapterCount
        let nx = 1260.0 + Double(depthCol) * 320.0 + Double((localRow / 4) * 290)
        let ny = Double(chapIdx) * 265.0 + 140.0 + Double(localRow % 4) * 62.0

        nodes.append(FixtureMindMapNode(
            id: nID,
            studySetID: studySetID,
            parentID: parentID,
            childMindMapOwnerID: isSubMapChild ? chapID : nil,
            hasChildMindMap: false,
            title: useCloze ? "考点挖空 #\(i + 1) · P.\(pageIdx + 1)" : "核心概念卡 #\(i + 1) · P.\(pageIdx + 1)",
            bodyText: useCloze
                ? clozeMarkupForCard
                : "摘自第 \(pageIdx + 1) 页：结构化知识节点，支持双向脉冲回源、大纲同步与 FSRS 间隔复习。",
            excerptID: primaryExcerptID,
            mergedExcerptIDs: mergedIDs,
            documentID: docID,
            pageIndex: pageIdx,
            highlightRect: hRect,
            imagePath: useSnapshot ? mediaSnapshotURL.path : nil,
            comments: nodeComments,
            tags: [tagPool[i % tagPool.count], tagPool[(i * 7 + 3) % tagPool.count]],
            colorIndex: colorIdx,
            x: nx,
            y: ny,
            width: 236,
            height: nodeComments.isEmpty ? 88 : 112,
            isCollapsed: false,
            sortOrder: localRow,
            linkedNodeIDs: [],
            createdAt: now,
            updatedAt: now
        ))
        chapterBuckets[chapIdx].append(nID)

        // Seed 500 Flashcards + 365-Day ReviewLogs
        if flashcards.count < 500 && (useCloze || i % 3 == 0) {
            let cardIdx = flashcards.count
            let cardID = String(format: "card-stress-%04d", cardIdx + 1)
            let qMode = useCloze ? "cloze" : (cardIdx % 3 == 0 ? "titleToContent" : (cardIdx % 3 == 1 ? "excerptToComment" : "frontBack"))
            let isDueNow = (cardIdx < 160)
            let stab = Double(2 + (cardIdx % 28))
            let diff = 3.5 + Double(cardIdx % 60) * 0.08
            let dueDate = isDueNow
                ? now.addingTimeInterval(-Double((cardIdx % 48) * 1800))
                : now.addingTimeInterval(Double(((cardIdx % 20) + 1) * 86400))

            flashcards.append(FixtureFlashcard(
                id: cardID,
                studySetID: studySetID,
                deckName: "500页专著核心考点卡组",
                sourceNodeID: nID,
                sourceExcerptID: primaryExcerptID,
                documentID: docID,
                pageIndex: pageIdx,
                highlightRect: hRect,
                questionMode: qMode,
                frontTitle: "考点 #\(cardIdx + 1) (P.\(pageIdx + 1))",
                frontPrompt: "阐述第 \(pageIdx + 1) 页核心机制及其 120Hz 工程约束？",
                backContent: "采用 R-Tree 视口裁剪 + 多分辨率异步瓦片缓存 + SQLite WAL 读写隔离，确保单帧耗时 < 8.33ms。",
                clozeMarkup: useCloze ? clozeMarkupForCard : "{{c1::R-Tree 视口裁剪}} 与 {{c2::SQLite WAL}} 协同保障 120Hz 响应。",
                imagePath: useSnapshot ? mediaSnapshotURL.path : nil,
                tags: [tagPool[cardIdx % tagPool.count]],
                colorIndex: colorIdx,
                stability: stab,
                difficulty: diff,
                elapsedDays: Double(cardIdx % 14),
                scheduledDays: stab,
                reps: 1 + (cardIdx % 6),
                lapses: cardIdx % 5 == 0 ? 1 : 0,
                state: isDueNow ? 2 : 1,
                sm2EaseFactor: 2.5,
                sm2Interval: stab,
                dueAt: dueDate,
                lastReviewedAt: now.addingTimeInterval(-86400 * Double(1 + (cardIdx % 10))),
                createdAt: now.addingTimeInterval(-86400 * 30)
            ))

            // 3 logs per card spread across 365 days -> 1,500 ReviewLogs covering full year heatmap!
            for r in 0..<3 {
                let dayOffset = (cardIdx * 3 + r * 37) % 365
                let rating = 1 + ((cardIdx + r) % 4)
                reviewLogs.append(FixtureReviewLog(
                    id: "revlog-\(cardIdx + 1)-\(r + 1)",
                    cardID: cardID,
                    studySetID: studySetID,
                    rating: rating,
                    algorithm: "fsrs",
                    stateBefore: r == 0 ? 0 : 2,
                    stabilityBefore: max(0.5, stab - 2.0),
                    stabilityAfter: stab,
                    difficultyBefore: diff,
                    difficultyAfter: diff,
                    scheduledDays: stab,
                    durationMs: 1200 + ((cardIdx * 113) % 3400),
                    reviewedAt: now.addingTimeInterval(-Double(dayOffset) * 86400.0)
                ))
            }
        }
    }

    // 5. 40 MindMapFrames enclosing first 40 Chapter clusters
    let frameTotal = min(40, chapterCount)
    for f in 0..<frameTotal {
        let memberIDs = chapterBuckets[f]
        let fy = Double(f) * 265.0 + 120.0
        frames.append(FixtureMindMapFrame(
            id: String(format: "frame-stress-%02d", f + 1),
            studySetID: studySetID,
            title: "专题模块框 #\(f + 1)（含 \(memberIDs.count) 卡片）",
            nodeIDs: memberIDs,
            rect: FixtureRect(x: 850, y: fy, width: 1380, height: 244, isNormalized: false),
            colorIndex: f % 16,
            createdAt: now
        ))
    }

    // 6. 80 CrossLinks across distinct branches
    let linkLabels = ["形式化推导", "实验互证", "复杂度同构", "反例边界", "跨章引用", "性能瓶颈消解", "定理依赖", "记忆锚点"]
    let linkStyles = ["curvedArrow", "bidirectional", "dashed"]
    let leafStartIdx = 1 + partCount + chapterCount
    let availableLeafCount = max(1, nodes.count - leafStartIdx)
    let linkTotal = min(80, availableLeafCount / 2)
    for l in 0..<linkTotal {
        let srcNodeIdx = leafStartIdx + (l * 7) % availableLeafCount
        let dstNodeIdx = leafStartIdx + (l * 7 + 19) % availableLeafCount
        guard srcNodeIdx != dstNodeIdx else { continue }
        let srcID = nodes[srcNodeIdx].id
        let dstID = nodes[dstNodeIdx].id
        nodes[srcNodeIdx].linkedNodeIDs.append(dstID)
        nodes[dstNodeIdx].linkedNodeIDs.append(srcID)

        crossLinks.append(FixtureCrossLink(
            id: String(format: "xlink-stress-%03d", l + 1),
            studySetID: studySetID,
            sourceNodeID: srcID,
            targetNodeID: dstID,
            label: linkLabels[l % linkLabels.count],
            colorIndex: (l * 2) % 16,
            style: linkStyles[l % linkStyles.count],
            controlOffset: FixturePoint(x: 60.0, y: (l % 2 == 0) ? -55.0 : 55.0),
            createdAt: now
        ))
    }

    // 7. 120 Vector PageAnnotations (Ink + Highlighter + Rect + Arrow) across pages
    let annKinds = ["inkPen", "highlighterStroke", "rect", "arrow"]
    for a in 0..<120 {
        let p = (a * 4) % pageCount
        annotations.append(FixturePageAnnotation(
            id: String(format: "ann-stress-%03d", a + 1),
            studySetID: studySetID,
            documentID: docID,
            pageIndex: p,
            kind: annKinds[a % annKinds.count],
            points: [
                FixturePoint(x: 0.12, y: 0.62),
                FixturePoint(x: 0.28, y: 0.60),
                FixturePoint(x: 0.44, y: 0.63)
            ],
            rect: FixtureRect(x: 0.10, y: 0.58, width: 0.38, height: 0.08, isNormalized: true),
            colorIndex: a % 16,
            lineWidth: 2.2,
            opacity: a % 4 == 1 ? 0.35 : 0.92,
            linkedNodeID: nil,
            createdAt: now
        ))
    }

    return FixturePackageBundle(
        formatVersion: 1,
        exportedAt: now,
        appVersion: "1.0.0",
        studySet: studySet,
        documents: [doc],
        excerpts: excerpts,
        annotations: annotations,
        nodes: nodes,
        frames: frames,
        crossLinks: crossLinks,
        flashcards: flashcards,
        reviewLogs: reviewLogs
    )
}

// MARK: - Full 1:1 MarginDatabase SQLite WAL + FTS5 Seeder (When --db <path> Is Provided)

import Darwin
import notify

private let SQLITE_TRANSIENT_FN = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func bindSQLText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
    sqlite3_bind_text(stmt, idx, (value as NSString).utf8String, -1, SQLITE_TRANSIENT_FN)
}

private func bindSQLOptText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
    if let value {
        bindSQLText(stmt, idx, value)
    } else {
        sqlite3_bind_null(stmt, idx)
    }
}

func seedIntoSQLiteIfPossible(dbPath: String, bundle: FixturePackageBundle, pageCount: Int) throws -> Bool {
    let expandedPath = (dbPath as NSString).expandingTildeInPath
    try FileManager.default.createDirectory(
        at: URL(fileURLWithPath: expandedPath).deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    var db: OpaquePointer? = nil
    guard sqlite3_open_v2(expandedPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
          let conn = db else {
        return false
    }
    defer { sqlite3_close_v2(conn) }

    sqlite3_busy_timeout(conn, 5000)

    let schemaSQL = """
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    PRAGMA temp_store = MEMORY;
    PRAGMA mmap_size = 268435456;
    PRAGMA cache_size = -64000;
    PRAGMA foreign_keys = ON;

    CREATE TABLE IF NOT EXISTS folders (
        id TEXT PRIMARY KEY,
        parent_id TEXT,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        payload_json TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS documents (
        id TEXT PRIMARY KEY,
        folder_id TEXT,
        title TEXT NOT NULL,
        file_path TEXT NOT NULL,
        format TEXT NOT NULL,
        is_trashed INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS document_pages (
        document_id TEXT NOT NULL,
        page_index INTEGER NOT NULL,
        raw_text TEXT NOT NULL DEFAULT '',
        ocr_text TEXT NOT NULL DEFAULT '',
        PRIMARY KEY (document_id, page_index)
    );
    CREATE TABLE IF NOT EXISTS study_sets (
        id TEXT PRIMARY KEY,
        folder_id TEXT,
        title TEXT NOT NULL,
        is_trashed INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS excerpts (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        document_id TEXT NOT NULL,
        page_index INTEGER NOT NULL,
        color_index INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_excerpts_studyset ON excerpts(study_set_id);
    CREATE INDEX IF NOT EXISTS idx_excerpts_doc_page ON excerpts(document_id, page_index);
    CREATE TABLE IF NOT EXISTS page_annotations (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        document_id TEXT NOT NULL,
        page_index INTEGER NOT NULL,
        created_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_annotations_doc_page ON page_annotations(study_set_id, document_id, page_index);
    CREATE TABLE IF NOT EXISTS mindmap_nodes (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        parent_id TEXT,
        sort_order INTEGER NOT NULL DEFAULT 0,
        x REAL NOT NULL DEFAULT 0,
        y REAL NOT NULL DEFAULT 0,
        width REAL NOT NULL DEFAULT 236,
        height REAL NOT NULL DEFAULT 92,
        updated_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_nodes_studyset ON mindmap_nodes(study_set_id, sort_order);
    CREATE INDEX IF NOT EXISTS idx_nodes_parent ON mindmap_nodes(study_set_id, parent_id);
    CREATE TABLE IF NOT EXISTS mindmap_frames (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_frames_studyset ON mindmap_frames(study_set_id);
    CREATE TABLE IF NOT EXISTS cross_links (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        source_node_id TEXT NOT NULL,
        target_node_id TEXT NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_links_studyset ON cross_links(study_set_id);
    CREATE TABLE IF NOT EXISTS flashcards (
        id TEXT PRIMARY KEY,
        study_set_id TEXT NOT NULL,
        deck_name TEXT NOT NULL,
        due_at REAL NOT NULL,
        state INTEGER NOT NULL DEFAULT 0,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_flashcards_due ON flashcards(study_set_id, due_at);
    CREATE TABLE IF NOT EXISTS review_logs (
        id TEXT PRIMARY KEY,
        card_id TEXT NOT NULL,
        study_set_id TEXT NOT NULL,
        reviewed_at REAL NOT NULL,
        payload_json TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_review_logs_date ON review_logs(reviewed_at);
    CREATE TABLE IF NOT EXISTS app_kv (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    CREATE VIRTUAL TABLE IF NOT EXISTS margin_fts USING fts5(
        entity_kind,
        entity_id,
        study_set_id,
        document_id,
        page_index UNINDEXED,
        title,
        body,
        tags,
        tokenize='unicode61'
    );
    """
    sqlite3_exec(conn, schemaSQL, nil, nil, nil)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .millisecondsSince1970
    func toJSON<T: Encodable>(_ val: T) throws -> String {
        String(data: try encoder.encode(val), encoding: .utf8) ?? "{}"
    }

    sqlite3_exec(conn, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
    do {
        // Clear previous stress rows idempotently
        let ssID = bundle.studySet.id
        let docID = bundle.documents.first?.id ?? "doc-stress-500p"
        sqlite3_exec(conn, "DELETE FROM study_sets WHERE id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM excerpts WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM page_annotations WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM mindmap_nodes WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM mindmap_frames WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM cross_links WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM flashcards WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM review_logs WHERE study_set_id = '\(ssID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM margin_fts WHERE study_set_id = '\(ssID)' OR document_id = '\(docID)';", nil, nil, nil)
        sqlite3_exec(conn, "DELETE FROM document_pages WHERE document_id = '\(docID)';", nil, nil, nil)

        var ftsStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT INTO margin_fts (entity_kind, entity_id, study_set_id, document_id, page_index, title, body, tags) VALUES (?, ?, ?, ?, ?, ?, ?, ?);", -1, &ftsStmt, nil)
        defer { sqlite3_finalize(ftsStmt) }

        func insertFTS(kind: String, entityID: String, studySetID: String?, documentID: String?, pageIndex: Int?, title: String, body: String, tags: [String]) {
            guard let s = ftsStmt else { return }
            sqlite3_reset(s)
            sqlite3_clear_bindings(s)
            bindSQLText(s, 1, kind)
            bindSQLText(s, 2, entityID)
            bindSQLOptText(s, 3, studySetID)
            bindSQLOptText(s, 4, documentID)
            if let pageIndex { sqlite3_bind_int(s, 5, Int32(pageIndex)) } else { sqlite3_bind_null(s, 5) }
            bindSQLText(s, 6, title)
            bindSQLText(s, 7, body)
            bindSQLText(s, 8, tags.joined(separator: " "))
            _ = sqlite3_step(s)
        }

        // 1. Documents & Document Pages
        var docStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO documents (id, folder_id, title, file_path, format, is_trashed, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?);", -1, &docStmt, nil)
        defer { sqlite3_finalize(docStmt) }
        for d in bundle.documents {
            sqlite3_reset(docStmt)
            bindSQLText(docStmt, 1, d.id)
            bindSQLOptText(docStmt, 2, d.folderID)
            bindSQLText(docStmt, 3, d.title)
            bindSQLText(docStmt, 4, d.filePath)
            bindSQLText(docStmt, 5, d.format)
            sqlite3_bind_int(docStmt, 6, d.isTrashed ? 1 : 0)
            sqlite3_bind_double(docStmt, 7, d.updatedAt.timeIntervalSince1970)
            bindSQLText(docStmt, 8, try toJSON(d))
            _ = sqlite3_step(docStmt)

            var pageStmt: OpaquePointer? = nil
            sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO document_pages (document_id, page_index, raw_text, ocr_text) VALUES (?, ?, ?, ?);", -1, &pageStmt, nil)
            for p in 0..<pageCount {
                let f = formulaTemplates[p % formulaTemplates.count]
                let raw = "第 \(p + 1) 页 空间外化认知与 120Hz 瓦片缓存推导 \(f.plain) Keyword-Anchor-\(String(format: "%04d", p + 1))"
                let ocr = (p % 10 == 0) ? "Vision OCR P.\(p + 1): \(f.label)" : ""
                sqlite3_reset(pageStmt)
                bindSQLText(pageStmt, 1, d.id)
                sqlite3_bind_int(pageStmt, 2, Int32(p))
                bindSQLText(pageStmt, 3, raw)
                bindSQLText(pageStmt, 4, ocr)
                _ = sqlite3_step(pageStmt)

                insertFTS(kind: "documentPage", entityID: "\(d.id)#p\(p)", studySetID: nil, documentID: d.id, pageIndex: p, title: "\(d.title) · P.\(p + 1)", body: raw, tags: d.tags)
                if !ocr.isEmpty {
                    insertFTS(kind: "ocrText", entityID: "\(d.id)#ocr\(p)", studySetID: nil, documentID: d.id, pageIndex: p, title: "\(d.title) · OCR P.\(p + 1)", body: ocr, tags: ["OCR"])
                }
            }
            sqlite3_finalize(pageStmt)
        }

        // 2. StudySet
        var ssStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO study_sets (id, folder_id, title, is_trashed, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?);", -1, &ssStmt, nil)
        bindSQLText(ssStmt, 1, bundle.studySet.id)
        bindSQLOptText(ssStmt, 2, bundle.studySet.folderID)
        bindSQLText(ssStmt, 3, bundle.studySet.title)
        sqlite3_bind_int(ssStmt, 4, bundle.studySet.isTrashed ? 1 : 0)
        sqlite3_bind_double(ssStmt, 5, bundle.studySet.updatedAt.timeIntervalSince1970)
        bindSQLText(ssStmt, 6, try toJSON(bundle.studySet))
        _ = sqlite3_step(ssStmt)
        sqlite3_finalize(ssStmt)

        // 3. Excerpts
        var exStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO excerpts (id, study_set_id, document_id, page_index, color_index, created_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?);", -1, &exStmt, nil)
        for ex in bundle.excerpts {
            sqlite3_reset(exStmt)
            bindSQLText(exStmt, 1, ex.id)
            bindSQLText(exStmt, 2, ex.studySetID)
            bindSQLText(exStmt, 3, ex.documentID)
            sqlite3_bind_int(exStmt, 4, Int32(ex.pageIndex))
            sqlite3_bind_int(exStmt, 5, Int32(ex.colorIndex))
            sqlite3_bind_double(exStmt, 6, ex.createdAt.timeIntervalSince1970)
            bindSQLText(exStmt, 7, try toJSON(ex))
            _ = sqlite3_step(exStmt)
            insertFTS(kind: ex.kind == "ocrText" ? "ocrText" : "excerpt", entityID: ex.id, studySetID: ex.studySetID, documentID: ex.documentID, pageIndex: ex.pageIndex, title: String(ex.text.prefix(48)), body: [ex.text, ex.ocrText ?? ""].joined(separator: "\n"), tags: ex.tags)
        }
        sqlite3_finalize(exStmt)

        // 4. Annotations
        var annStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO page_annotations (id, study_set_id, document_id, page_index, created_at, payload_json) VALUES (?, ?, ?, ?, ?, ?);", -1, &annStmt, nil)
        for a in bundle.annotations {
            sqlite3_reset(annStmt)
            bindSQLText(annStmt, 1, a.id)
            bindSQLText(annStmt, 2, a.studySetID)
            bindSQLText(annStmt, 3, a.documentID)
            sqlite3_bind_int(annStmt, 4, Int32(a.pageIndex))
            sqlite3_bind_double(annStmt, 5, a.createdAt.timeIntervalSince1970)
            bindSQLText(annStmt, 6, try toJSON(a))
            _ = sqlite3_step(annStmt)
        }
        sqlite3_finalize(annStmt)

        // 5. MindMap Nodes
        var nodeStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO mindmap_nodes (id, study_set_id, parent_id, sort_order, x, y, width, height, updated_at, payload_json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);", -1, &nodeStmt, nil)
        for n in bundle.nodes {
            sqlite3_reset(nodeStmt)
            bindSQLText(nodeStmt, 1, n.id)
            bindSQLText(nodeStmt, 2, n.studySetID)
            bindSQLOptText(nodeStmt, 3, n.parentID)
            sqlite3_bind_int(nodeStmt, 4, Int32(n.sortOrder))
            sqlite3_bind_double(nodeStmt, 5, n.x)
            sqlite3_bind_double(nodeStmt, 6, n.y)
            sqlite3_bind_double(nodeStmt, 7, n.width)
            sqlite3_bind_double(nodeStmt, 8, n.height)
            sqlite3_bind_double(nodeStmt, 9, n.updatedAt.timeIntervalSince1970)
            bindSQLText(nodeStmt, 10, try toJSON(n))
            _ = sqlite3_step(nodeStmt)
            let cBody = n.comments.map(\.content).joined(separator: "\n")
            insertFTS(kind: "mindMapNode", entityID: n.id, studySetID: n.studySetID, documentID: n.documentID, pageIndex: n.pageIndex, title: n.title, body: [n.bodyText, cBody].filter { !$0.isEmpty }.joined(separator: "\n"), tags: n.tags)
        }
        sqlite3_finalize(nodeStmt)

        // 6. Frames & CrossLinks
        var frameStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO mindmap_frames (id, study_set_id, payload_json) VALUES (?, ?, ?);", -1, &frameStmt, nil)
        for f in bundle.frames {
            sqlite3_reset(frameStmt)
            bindSQLText(frameStmt, 1, f.id)
            bindSQLText(frameStmt, 2, f.studySetID)
            bindSQLText(frameStmt, 3, try toJSON(f))
            _ = sqlite3_step(frameStmt)
        }
        sqlite3_finalize(frameStmt)

        var linkStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO cross_links (id, study_set_id, source_node_id, target_node_id, payload_json) VALUES (?, ?, ?, ?, ?);", -1, &linkStmt, nil)
        for l in bundle.crossLinks {
            sqlite3_reset(linkStmt)
            bindSQLText(linkStmt, 1, l.id)
            bindSQLText(linkStmt, 2, l.studySetID)
            bindSQLText(linkStmt, 3, l.sourceNodeID)
            bindSQLText(linkStmt, 4, l.targetNodeID)
            bindSQLText(linkStmt, 5, try toJSON(l))
            _ = sqlite3_step(linkStmt)
        }
        sqlite3_finalize(linkStmt)

        // 7. Flashcards & ReviewLogs
        var cardStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO flashcards (id, study_set_id, deck_name, due_at, state, payload_json) VALUES (?, ?, ?, ?, ?, ?);", -1, &cardStmt, nil)
        for c in bundle.flashcards {
            sqlite3_reset(cardStmt)
            bindSQLText(cardStmt, 1, c.id)
            bindSQLText(cardStmt, 2, c.studySetID)
            bindSQLText(cardStmt, 3, c.deckName)
            sqlite3_bind_double(cardStmt, 4, c.dueAt.timeIntervalSince1970)
            sqlite3_bind_int(cardStmt, 5, Int32(c.state))
            bindSQLText(cardStmt, 6, try toJSON(c))
            _ = sqlite3_step(cardStmt)
            insertFTS(kind: "flashcard", entityID: c.id, studySetID: c.studySetID, documentID: c.documentID, pageIndex: c.pageIndex, title: c.frontTitle, body: [c.frontPrompt, c.backContent, c.clozeMarkup].joined(separator: "\n"), tags: c.tags)
        }
        sqlite3_finalize(cardStmt)

        var logStmt: OpaquePointer? = nil
        sqlite3_prepare_v2(conn, "INSERT OR REPLACE INTO review_logs (id, card_id, study_set_id, reviewed_at, payload_json) VALUES (?, ?, ?, ?, ?);", -1, &logStmt, nil)
        for lg in bundle.reviewLogs {
            sqlite3_reset(logStmt)
            bindSQLText(logStmt, 1, lg.id)
            bindSQLText(logStmt, 2, lg.cardID)
            bindSQLText(logStmt, 3, lg.studySetID)
            sqlite3_bind_double(logStmt, 4, lg.reviewedAt.timeIntervalSince1970)
            bindSQLText(logStmt, 5, try toJSON(lg))
            _ = sqlite3_step(logStmt)
        }
        sqlite3_finalize(logStmt)

        sqlite3_exec(conn, "COMMIT;", nil, nil, nil)
        notify_post("com.aexus.marginreader.changed")
        return true
    } catch {
        sqlite3_exec(conn, "ROLLBACK;", nil, nil, nil)
        throw error
    }
}

// MARK: - Main Execution

let cfg = StressGeneratorConfig.parse(CommandLine.arguments)
let outDirURL = URL(fileURLWithPath: cfg.outputDir, isDirectory: true)
let pdfURL = outDirURL.appendingPathComponent("Aexus_Stress_\(cfg.pageCount)p_Monograph.pdf")
let mediaURL = outDirURL.appendingPathComponent("Media/fig_rtree_120hz_snapshot.png")
let bundleURL = outDirURL.appendingPathComponent("Aexus_Stress_\(cfg.nodeCount)n_Bundle.marginpkg.json")

do {
    let t0 = DispatchTime.now().uptimeNanoseconds
    let tocCounts = try generateVectorMonographPDF(at: pdfURL, mediaSnapshotURL: mediaURL, pageCount: cfg.pageCount)
    let t1 = DispatchTime.now().uptimeNanoseconds
    let pdfMs = Double(t1 - t0) / 1_000_000.0

    let bundle = try buildStressBundle(
        pdfURL: pdfURL,
        mediaSnapshotURL: mediaURL,
        pageCount: cfg.pageCount,
        targetNodeCount: cfg.nodeCount
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .millisecondsSince1970
    let data = try encoder.encode(bundle)
    try data.write(to: bundleURL, options: .atomic)
    let t2 = DispatchTime.now().uptimeNanoseconds
    let bundleMs = Double(t2 - t1) / 1_000_000.0

    var seeded = false
    var seedMs = 0.0
    if let dbPath = cfg.dbPath {
        let ts0 = DispatchTime.now().uptimeNanoseconds
        seeded = try seedIntoSQLiteIfPossible(dbPath: dbPath, bundle: bundle, pageCount: cfg.pageCount)
        let ts1 = DispatchTime.now().uptimeNanoseconds
        seedMs = Double(ts1 - ts0) / 1_000_000.0
    }

    let pdfBytes = (try? FileManager.default.attributesOfItem(atPath: pdfURL.path)[.size] as? Int64) ?? 0
    let clozeCount = bundle.excerpts.filter { !$0.clozeSpans.isEmpty || $0.text.contains("{{c") }.count
    let mergedCount = bundle.nodes.filter { !$0.mergedExcerptIDs.isEmpty }.count
    let subMapCount = bundle.nodes.filter { $0.hasChildMindMap }.count
    let totalComments = bundle.nodes.reduce(0) { $0 + $1.comments.count }

    let report = StressSummaryReport(
        ok: true,
        pdfPath: pdfURL.path,
        pdfBytes: pdfBytes,
        pageCount: cfg.pageCount,
        tocPartCount: tocCounts.tocParts,
        tocChapterCount: tocCounts.tocChapters,
        bundleJsonPath: bundleURL.path,
        mediaSnapshotPath: mediaURL.path,
        studySetID: bundle.studySet.id,
        documentID: bundle.documents.first?.id ?? "",
        nodeCount: bundle.nodes.count,
        excerptCount: bundle.excerpts.count,
        clozeExcerptCount: clozeCount,
        mergedNodeCount: mergedCount,
        childMindMapCount: subMapCount,
        frameCount: bundle.frames.count,
        crossLinkCount: bundle.crossLinks.count,
        commentBlockCount: totalComments,
        annotationCount: bundle.annotations.count,
        flashcardCount: bundle.flashcards.count,
        reviewLogCount: bundle.reviewLogs.count,
        pdfGenerationMs: (pdfMs * 100).rounded() / 100,
        bundleGenerationMs: (bundleMs * 100).rounded() / 100,
        sqliteSeeded: seeded,
        sqliteSeedMs: (seedMs * 100).rounded() / 100
    )

    if cfg.jsonOutput {
        let repEncoder = JSONEncoder()
        repEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let repData = try repEncoder.encode(report)
        print(String(data: repData, encoding: .utf8) ?? "{}")
    } else {
        print("✅ Aexus MarginReader Stress Fixtures Generated:")
        print("   PDF Path       : \(report.pdfPath) (\(report.pageCount) pages, \(report.pdfBytes / 1024) KB, TOC: \(report.tocPartCount) parts / \(report.tocChapterCount) chapters) in \(report.pdfGenerationMs) ms")
        print("   Bundle Path    : \(report.bundleJsonPath) in \(report.bundleGenerationMs) ms")
        print("   MindMap Nodes  : \(report.nodeCount) (Merged: \(report.mergedNodeCount), SubMaps: \(report.childMindMapCount), Frames: \(report.frameCount), CrossLinks: \(report.crossLinkCount))")
        print("   Excerpts & Rev : \(report.excerptCount) excerpts (\(report.clozeExcerptCount) Cloze), \(report.commentBlockCount) comments, \(report.flashcardCount) flashcards, \(report.reviewLogCount) review logs")
    }
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
